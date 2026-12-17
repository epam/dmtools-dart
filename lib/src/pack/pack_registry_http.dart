/// Authenticated HTTP transport and GitHub Releases resolver for the Agent Pack
/// Registry (`DMTOOLS_PACK_REGISTRY`) — 1:1 parity with Java `PackRegistryHttp`.
library;

import 'dart:convert';
import 'dart:io';

import '../config/property_names.dart';
import '../config/property_names_pack_registry.dart';
import '../config/property_reader.dart';
import '../js/sync_http_client.dart';
import 'agent_pack_resolver.dart' show AgentPackException;

const int _maxRedirects = 10;

final RegExp _githubSchemeBase = RegExp(
  r'^github://([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:@([^/]+))?/?$',
);

final RegExp _githubSchemeAsset = RegExp(
  r'^github://([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:@([^/]+))?/([^/]+)$',
);

final RegExp _githubBrowserLatestAsset = RegExp(
  r'^(https?://[^/]+)/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/releases/latest/download/([^/?#]+)$',
);

final RegExp _githubBrowserTagAsset = RegExp(
  r'^(https?://[^/]+)/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/releases/download/([^/]+)/([^/?#]+)$',
);

final RegExp _githubApiLatestAsset = RegExp(
  r'^(https?://[^/]+(?:/api/v3)?)/repos/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/releases/latest/([^/?#]+)$',
);

final RegExp _githubApiTagAsset = RegExp(
  r'^(https?://[^/]+(?:/api/v3)?)/repos/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/releases/tags/([^/]+)/([^/?#]+)$',
);

final RegExp _githubBareLatest = RegExp(
  r'^https?://[^/]+/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/releases/latest$',
);

final RegExp _githubTagPage = RegExp(
  r'^(https?://[^/]+/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/releases/tag/([^/?#]+)$',
);

/// Parsed GitHub Release asset coordinates.
class GitHubReleaseAsset {
  /// Creates release asset coordinates.
  const GitHubReleaseAsset({
    required this.webOrigin,
    required this.apiBase,
    required this.owner,
    required this.repo,
    required this.tag,
    required this.assetName,
  });

  /// Browser origin (`https://github.com` or GHE host).
  final String webOrigin;

  /// REST API base (`https://api.github.com` or GHE API base).
  final String apiBase;

  /// Repository owner/org.
  final String owner;

  /// Repository name.
  final String repo;

  /// Release tag, or `null` when targeting `/releases/latest`.
  final String? tag;

  /// Asset file name (e.g. `catalog.json` or `pr_review-1.0.0.zip`).
  final String assetName;

  /// GitHub REST endpoint returning the release JSON object.
  String get releaseEndpoint {
    final isLatest = tag == null || tag!.isEmpty || tag == 'latest';
    final suffix = isLatest ? '/releases/latest' : '/releases/tags/$tag';
    return '$apiBase/repos/$owner/$repo$suffix';
  }
}

/// Property lookup function for [PackRegistryHttp].
typedef PackPropertyLookup = String? Function(String key);

/// Single-hop HTTP GET function for [PackRegistryHttp].
typedef SingleHopGet = SyncHttpResponse Function(
  String url,
  Map<String, String> headers,
);

/// Authenticated HTTP helper and GitHub Releases asset resolver for packs.
class PackRegistryHttp {
  /// Creates a pack HTTP helper with optional test seams.
  PackRegistryHttp({
    PackPropertyLookup? propLookup,
    SingleHopGet? singleHopGet,
  })  : _propLookup = propLookup ?? defaultPropertyLookup,
        _singleHopGet = singleHopGet ?? _defaultSingleHopGet;

  final PackPropertyLookup _propLookup;
  final SingleHopGet _singleHopGet;
  final Map<String, Map<String, dynamic>> _releaseCache = {};

  /// Default lookup via [PropertyReader] (overrides, `config.properties`,
  /// `dmtools.env`, and `Platform.environment`).
  static String? defaultPropertyLookup(String key) {
    final val = PropertyReader().getValue(key);
    if (val != null && val.trim().isNotEmpty) return val;
    return Platform.environment[key];
  }

  static SyncHttpResponse _defaultSingleHopGet(
    String url,
    Map<String, String> headers,
  ) =>
      SyncHttpClient.get(url, headers: headers, followRedirects: false);

  /// Returns trimmed non-empty property value or `null`.
  String? lookup(String key) {
    final raw = _propLookup(key)?.trim();
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  /// Normalizes a configured `DMTOOLS_PACK_REGISTRY` base URL or `github://` ref.
  static String? normalizeRegistryBase(String? raw) {
    if (raw == null) return null;
    var url = raw.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (url.isEmpty) return null;
    final gh = _githubSchemeBase.firstMatch(url);
    if (gh != null) {
      return _formatGithubSchemeBase(gh.group(1)!, gh.group(2)!, gh.group(3));
    }
    if (_githubBareLatest.hasMatch(url)) return '$url/download';
    final tagPage = _githubTagPage.firstMatch(url);
    if (tagPage != null) {
      return '${tagPage.group(1)}/releases/download/${tagPage.group(2)}';
    }
    return url;
  }

  static String _formatGithubSchemeBase(
    String owner,
    String repo,
    String? tag,
  ) {
    if (tag == null || tag.isEmpty || tag == 'latest') {
      return 'https://github.com/$owner/$repo/releases/latest/download';
    }
    return 'https://github.com/$owner/$repo/releases/download/$tag';
  }

  /// Parses `DMTOOLS_PACK_REGISTRY_HEADERS` (JSON object or `Header: Value` list).
  static Map<String, String> parseCustomHeaders(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return const {};
    if (trimmed.startsWith('{')) return _parseJsonHeaders(trimmed);
    return _parseLineHeaders(trimmed);
  }

  static Map<String, String> _parseJsonHeaders(String trimmed) {
    final decoded = _decodeJsonHeaderMap(trimmed);
    final out = <String, String>{};
    for (final entry in decoded.entries) {
      final name = '${entry.key ?? ''}'.trim();
      final val = entry.value == null ? '' : '${entry.value}'.trim();
      if (_isAcceptableHeader(name, val)) {
        out[name] = val;
      }
    }
    return out;
  }

  static Map<Object?, Object?> _decodeJsonHeaderMap(String trimmed) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) return decoded;
    } on FormatException {
      // handled below
    }
    throw const AgentPackException(
      'Invalid JSON in DMTOOLS_PACK_REGISTRY_HEADERS',
    );
  }

  static bool _isAcceptableHeader(String name, String val) =>
      val.isNotEmpty && _isValidHeaderName(name) && _isValidHeaderValue(val);

  static Map<String, String> _parseLineHeaders(String trimmed) {
    final out = <String, String>{};
    final parts = trimmed.contains('\n')
        ? trimmed.split(RegExp(r'\r?\n'))
        : trimmed.split(';');
    for (final rawLine in parts) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final colon = line.indexOf(':');
      if (colon <= 0) {
        throw const AgentPackException(
          'Malformed header entry in DMTOOLS_PACK_REGISTRY_HEADERS '
          "(expected 'Header: Value')",
        );
      }
      final name = line.substring(0, colon).trim();
      final val = line.substring(colon + 1).trim();
      if (!_isValidHeaderName(name) || !_isValidHeaderValue(val)) {
        throw const AgentPackException(
          'Invalid header name or value in DMTOOLS_PACK_REGISTRY_HEADERS',
        );
      }
      if (val.isNotEmpty) out[name] = val;
    }
    return out;
  }

  static bool _isValidHeaderName(String name) {
    if (name.isEmpty) return false;
    for (var i = 0; i < name.length; i++) {
      final c = name.codeUnitAt(i);
      if (c <= 0x20 || c >= 0x7F || c == 0x3A) return false;
    }
    return true;
  }

  static bool _isValidHeaderValue(String v) =>
      !v.contains('\r') && !v.contains('\n');

  /// Parses [url] as a GitHub Release asset reference, or returns `null`.
  static GitHubReleaseAsset? parseGitHubReleaseAsset(String? url) {
    if (url == null) return null;
    return _matchSchemeAsset(url) ??
        _matchBrowserAsset(url) ??
        _matchApiAsset(url);
  }

  static GitHubReleaseAsset? _matchSchemeAsset(String url) {
    final m = _githubSchemeAsset.firstMatch(url);
    if (m == null) return null;
    return GitHubReleaseAsset(
      webOrigin: 'https://github.com',
      apiBase: 'https://api.github.com',
      owner: m.group(1)!,
      repo: m.group(2)!,
      tag: m.group(3),
      assetName: m.group(4)!,
    );
  }

  static GitHubReleaseAsset? _matchBrowserAsset(String url) {
    final latest = _githubBrowserLatestAsset.firstMatch(url);
    if (latest != null) {
      final origin = latest.group(1)!;
      return GitHubReleaseAsset(
        webOrigin: origin,
        apiBase: _apiBaseForWebOrigin(origin),
        owner: latest.group(2)!,
        repo: latest.group(3)!,
        tag: null,
        assetName: latest.group(4)!,
      );
    }
    final tagged = _githubBrowserTagAsset.firstMatch(url);
    if (tagged == null) return null;
    final origin = tagged.group(1)!;
    return GitHubReleaseAsset(
      webOrigin: origin,
      apiBase: _apiBaseForWebOrigin(origin),
      owner: tagged.group(2)!,
      repo: tagged.group(3)!,
      tag: tagged.group(4),
      assetName: tagged.group(5)!,
    );
  }

  static GitHubReleaseAsset? _matchApiAsset(String url) {
    final latest = _githubApiLatestAsset.firstMatch(url);
    if (latest != null) {
      final apiBase = latest.group(1)!;
      return GitHubReleaseAsset(
        webOrigin: _webOriginForApiBase(apiBase),
        apiBase: apiBase,
        owner: latest.group(2)!,
        repo: latest.group(3)!,
        tag: null,
        assetName: latest.group(4)!,
      );
    }
    final tagged = _githubApiTagAsset.firstMatch(url);
    if (tagged == null) return null;
    final apiBase = tagged.group(1)!;
    return GitHubReleaseAsset(
      webOrigin: _webOriginForApiBase(apiBase),
      apiBase: apiBase,
      owner: tagged.group(2)!,
      repo: tagged.group(3)!,
      tag: tagged.group(4),
      assetName: tagged.group(5)!,
    );
  }

  static String _apiBaseForWebOrigin(String origin) =>
      origin.toLowerCase() == 'https://github.com'
          ? 'https://api.github.com'
          : origin;

  static String _webOriginForApiBase(String apiBase) {
    final lower = apiBase.toLowerCase();
    if (lower == 'https://api.github.com') return 'https://github.com';
    if (lower.endsWith('/api/v3')) {
      return apiBase.substring(0, apiBase.length - '/api/v3'.length);
    }
    return apiBase;
  }

  /// True when [url] targets `github.com`, `api.github.com`, or `github://`.
  static bool isGitHubUrl(String? url) {
    if (url == null) return false;
    if (url.startsWith('github://')) return true;
    final host = hostOf(url)?.toLowerCase();
    return host == 'github.com' || host == 'api.github.com';
  }

  /// Resolves the effective auth token for [targetUrl].
  String? resolveToken(
    String targetUrl,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final inRegistry = isWithinRegistry(targetUrl, configuredRegistry);
    final regToken =
        inRegistry ? lookup(dmtoolsPackRegistryTokenProperty) : null;
    if (regToken != null) return regToken;
    if (_targetsGitHub(targetUrl, configuredRegistry, inRegistry)) {
      return _resolveGitHubFallbackToken(explicitGithubToken);
    }
    return _resolveNonGitHubFallback(
      targetUrl,
      configuredRegistry,
      explicitGithubToken,
      inRegistry: inRegistry,
    );
  }

  bool _targetsGitHub(
    String targetUrl,
    String? configuredRegistry,
    bool inRegistry,
  ) =>
      isGitHubUrl(targetUrl) || (inRegistry && isGitHubUrl(configuredRegistry));

  String? _resolveNonGitHubFallback(
    String targetUrl,
    String? configuredRegistry,
    String? explicitGithubToken, {
    required bool inRegistry,
  }) {
    final trimmedGh = explicitGithubToken?.trim() ?? '';
    if (trimmedGh.isNotEmpty && parseGitHubReleaseAsset(targetUrl) != null) {
      return trimmedGh;
    }
    if (!inRegistry && configuredRegistry == null && !isGitHubUrl(targetUrl)) {
      return lookup(dmtoolsPackRegistryTokenProperty);
    }
    return null;
  }

  String? _resolveGitHubFallbackToken(String? explicitGithubToken) {
    if (explicitGithubToken != null && explicitGithubToken.trim().isNotEmpty) {
      return explicitGithubToken.trim();
    }
    for (final key in const [
      PropertyNames.SOURCE_GITHUB_TOKEN,
      PropertyNames.GH_TOKEN,
      githubTokenEnvProperty,
    ]) {
      final val = lookup(key);
      if (val != null) return val;
    }
    return null;
  }

  /// True when [targetUrl] belongs to [configuredRegistry].
  bool isWithinRegistry(String? targetUrl, String? configuredRegistry) {
    if (targetUrl == null ||
        configuredRegistry == null ||
        configuredRegistry.isEmpty) {
      return false;
    }
    final norm = normalizeRegistryBase(configuredRegistry);
    if (norm == null) return false;
    if (targetUrl == norm || targetUrl.startsWith('$norm/')) return true;
    return sameOrigin(targetUrl, norm);
  }

  /// Formats `Authorization` header value using `DMTOOLS_PACK_REGISTRY_AUTH_SCHEME`.
  String formatAuthorizationValue(
    String token, {
    required bool hasExplicitRegistryToken,
  }) {
    var scheme = hasExplicitRegistryToken
        ? lookup(dmtoolsPackRegistryAuthSchemeProperty)
        : null;
    if (scheme == null || scheme.isEmpty) scheme = 'Bearer';
    final lowerScheme = scheme.toLowerCase();
    if (lowerScheme == 'none' || lowerScheme == 'raw') return token;
    if (token.toLowerCase().startsWith('$lowerScheme ')) return token;
    return '$scheme $token';
  }

  /// Builds origin-scoped headers (`Accept` + custom headers + `Authorization`).
  Map<String, String> buildHeaders(
    String targetUrl,
    String accept,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final headers = <String, String>{};
    if (accept.isNotEmpty) headers['Accept'] = accept;
    final inRegistry = isWithinRegistry(targetUrl, configuredRegistry);
    if (inRegistry) {
      headers.addAll(
          parseCustomHeaders(lookup(dmtoolsPackRegistryHeadersProperty)));
    }
    final hasAuth = headers.keys.any((k) => k.toLowerCase() == 'authorization');
    if (!hasAuth) {
      final explicitReg =
          inRegistry && lookup(dmtoolsPackRegistryTokenProperty) != null;
      final token =
          resolveToken(targetUrl, configuredRegistry, explicitGithubToken);
      if (token != null) {
        headers['Authorization'] = formatAuthorizationValue(
          token,
          hasExplicitRegistryToken: explicitReg,
        );
      }
    }
    return headers;
  }

  /// Fetches an asset (`catalog.json`, `.zip`, or `.sha256`), resolving private
  /// GitHub Release assets via the REST API when authenticated.
  SyncHttpResponse fetchAsset(
    String url,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final ghAsset = parseGitHubReleaseAsset(url);
    final token = resolveToken(url, configuredRegistry, explicitGithubToken);
    final apiStyle = url.startsWith('github://') || url.contains('/repos/');
    if (ghAsset != null && (token != null || apiStyle)) {
      final viaApi = _fetchViaGitHubReleasesApi(
        ghAsset,
        configuredRegistry,
        explicitGithubToken,
      );
      if (viaApi != null) return viaApi;
      if (apiStyle) return SyncHttpResponse(404, '');
    }
    final headers = buildHeaders(
      url,
      'application/octet-stream',
      configuredRegistry,
      explicitGithubToken,
    );
    return getFollowingRedirects(url, headers);
  }

  /// Performs a JSON GET (e.g. GitHub Releases listing) with safe redirects.
  SyncHttpResponse fetchJson(
    String url,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final headers = buildHeaders(
      url,
      'application/vnd.github+json',
      configuredRegistry,
      explicitGithubToken,
    );
    return getFollowingRedirects(url, headers);
  }

  /// Searches earlier GitHub releases when a pinned pack asset (`.zip` or
  /// `.sha256`) 404s on the current release.
  SyncHttpResponse? fetchFromEarlierGitHubReleases(
    String url,
    String? configuredRegistry,
    String? explicitGithubToken, {
    bool logFound = true,
  }) {
    final ghAsset = parseGitHubReleaseAsset(url);
    if (ghAsset == null) return null;
    final foundUrl = findAssetUrlInEarlierReleases(
      ghAsset,
      configuredRegistry,
      explicitGithubToken,
    );
    if (foundUrl == null) return null;
    final headers = _headersForGitHubAssetUrl(
      foundUrl,
      ghAsset,
      configuredRegistry,
      explicitGithubToken,
      accept: 'application/octet-stream',
    );
    final res = getFollowingRedirects(foundUrl, headers);
    if (res.statusCode == 200) {
      if (logFound) {
        stderr.writeln(
          'Resolved pinned pack asset from earlier release -> '
          '${ghAsset.owner}/${ghAsset.repo}/${ghAsset.assetName}',
        );
      }
      return res;
    }
    return null;
  }

  /// Finds [ghAsset] across up to 3 pages of `/repos/<owner>/<repo>/releases`.
  String? findAssetUrlInEarlierReleases(
    GitHubReleaseAsset ghAsset,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    for (var page = 1; page <= 3; page++) {
      final apiUrl = '${ghAsset.apiBase}/repos/${ghAsset.owner}/${ghAsset.repo}'
          '/releases?per_page=100&page=$page';
      final res = fetchJson(apiUrl, configuredRegistry, explicitGithubToken);
      if (res.statusCode != 200) return null;
      final match = _searchReleasePage(res.body, ghAsset);
      if (match == '') return null;
      if (match != null) return match;
    }
    return null;
  }

  String? _searchReleasePage(String body, GitHubReleaseAsset ghAsset) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List || decoded.isEmpty) return '';
      for (final rel in decoded.whereType<Map>()) {
        final match = _matchAssetDownloadUrl(rel, ghAsset);
        if (match != null) return match;
      }
      return null;
    } on Object {
      return '';
    }
  }

  SyncHttpResponse? _fetchViaGitHubReleasesApi(
    GitHubReleaseAsset ghAsset,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final release = _loadReleaseMetadata(
      ghAsset,
      configuredRegistry,
      explicitGithubToken,
    );
    if (release == null) return null;
    final assetUrl = _matchAssetDownloadUrl(release, ghAsset);
    if (assetUrl == null) return SyncHttpResponse(404, '');
    final headers = _headersForGitHubAssetUrl(
      assetUrl,
      ghAsset,
      configuredRegistry,
      explicitGithubToken,
      accept: 'application/octet-stream',
    );
    return getFollowingRedirects(assetUrl, headers);
  }

  Map<String, dynamic>? _loadReleaseMetadata(
    GitHubReleaseAsset ghAsset,
    String? configuredRegistry,
    String? explicitGithubToken,
  ) {
    final endpoint = ghAsset.releaseEndpoint;
    final cached = _releaseCache[endpoint];
    if (cached != null) return cached;
    final headers = _headersForGitHubAssetUrl(
      endpoint,
      ghAsset,
      configuredRegistry,
      explicitGithubToken,
      accept: 'application/vnd.github+json',
    );
    final res = getFollowingRedirects(endpoint, headers);
    if (res.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) return null;
      _releaseCache[endpoint] = decoded;
      return decoded;
    } on Object {
      return null;
    }
  }

  Map<String, String> _headersForGitHubAssetUrl(
    String targetUrl,
    GitHubReleaseAsset ghAsset,
    String? configuredRegistry,
    String? explicitGithubToken, {
    required String accept,
  }) {
    final headers = buildHeaders(
      targetUrl,
      accept,
      configuredRegistry,
      explicitGithubToken,
    );
    final hasAuth = headers.keys.any((k) => k.toLowerCase() == 'authorization');
    final sameApi =
        sameOrigin(ghAsset.apiBase, targetUrl) || isGitHubUrl(targetUrl);
    if (!hasAuth && sameApi) {
      final repoUrl = '${ghAsset.webOrigin}/${ghAsset.owner}/${ghAsset.repo}';
      final token =
          resolveToken(repoUrl, configuredRegistry, explicitGithubToken);
      if (token != null) {
        headers['Authorization'] = formatAuthorizationValue(
          token,
          hasExplicitRegistryToken:
              lookup(dmtoolsPackRegistryTokenProperty) != null,
        );
      }
    }
    return headers;
  }

  static String? _matchAssetDownloadUrl(
    Map<dynamic, dynamic> release,
    GitHubReleaseAsset ghAsset,
  ) {
    final assets = release['assets'];
    if (assets is! List) return null;
    final tag = '${release['tag_name'] ?? ''}'.trim();
    for (final a in assets.whereType<Map>()) {
      if ('${a['name'] ?? ''}' != ghAsset.assetName) continue;
      final apiUrl = '${a['url'] ?? ''}'.trim();
      if (apiUrl.isNotEmpty) return apiUrl;
      final browserUrl = '${a['browser_download_url'] ?? ''}'.trim();
      if (browserUrl.isNotEmpty) return browserUrl;
      if (tag.isNotEmpty) {
        return '${ghAsset.webOrigin}/${ghAsset.owner}/${ghAsset.repo}'
            '/releases/download/$tag/${ghAsset.assetName}';
      }
    }
    return null;
  }

  /// Executes a GET request, manually following up to 10 HTTP redirects and
  /// stripping `Authorization` plus all custom headers on cross-origin hops.
  SyncHttpResponse getFollowingRedirects(
    String initialUrl,
    Map<String, String> initialHeaders,
  ) {
    var currentUrl = initialUrl;
    var currentHeaders = Map<String, String>.from(initialHeaders);
    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final resp = _singleHopGet(currentUrl, currentHeaders);
      final location = _headerCaseInsensitive(resp.headers, 'location');
      if (!_isRedirect(resp.statusCode) ||
          location == null ||
          location.isEmpty ||
          hop >= _maxRedirects) {
        return resp;
      }
      final nextUrl = _resolveRedirectUrl(currentUrl, location);
      if (!sameOrigin(currentUrl, nextUrl)) {
        currentHeaders = stripSensitiveHeadersForCrossOrigin(currentHeaders);
      }
      currentUrl = nextUrl;
    }
    return SyncHttpResponse(0, 'Too many redirects');
  }

  static String? _headerCaseInsensitive(
    Map<String, String> headers,
    String targetLower,
  ) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == targetLower) return entry.value;
    }
    return null;
  }

  static bool _isRedirect(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  static String _resolveRedirectUrl(String baseUrl, String location) {
    try {
      return Uri.parse(baseUrl).resolve(location).toString();
    } on FormatException {
      return location;
    }
  }

  /// Strips `Authorization` and all custom registry headers on cross-origin redirects.
  static Map<String, String> stripSensitiveHeadersForCrossOrigin(
    Map<String, String> headers,
  ) {
    final clean = <String, String>{};
    final accept = _headerCaseInsensitive(headers, 'accept');
    if (accept != null &&
        accept.toLowerCase() != 'application/vnd.github+json') {
      clean['Accept'] = accept;
    }
    return clean;
  }

  /// True when [urlA] and [urlB] share scheme, host, and effective port.
  static bool sameOrigin(String urlA, String urlB) {
    final a = _parseOriginUri(urlA);
    final b = _parseOriginUri(urlB);
    if (a == null || b == null) return false;
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        _effectivePort(a) == _effectivePort(b);
  }

  static Uri? _parseOriginUri(String url) {
    final u = Uri.tryParse(url);
    if (u == null || !u.hasScheme || u.host.isEmpty) return null;
    return u;
  }

  static int _effectivePort(Uri u) {
    if (u.hasPort) return u.port;
    if (u.scheme.toLowerCase() == 'https') return 443;
    if (u.scheme.toLowerCase() == 'http') return 80;
    return -1;
  }

  /// Extracts host of [url], or `null` on invalid URI.
  static String? hostOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return null;
    return u.host;
  }

  /// Strips query parameters and userinfo before logging a URL.
  static String safeUrlForLog(String url) {
    final u = _parseOriginUri(url);
    if (u == null) return _stripQuery(url);
    final portPart = u.hasPort ? ':${u.port}' : '';
    return '${u.scheme}://${u.host}$portPart${u.path}';
  }

  static String _stripQuery(String url) {
    final q = url.indexOf('?');
    return q >= 0 ? url.substring(0, q) : url;
  }
}

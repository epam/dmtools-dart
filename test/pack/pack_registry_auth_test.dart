import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dmtools/src/config/property_names_pack_registry.dart';
import 'package:dmtools/src/config/property_reader.dart';
import 'package:dmtools/src/config/property_reader_getters.dart';
import 'package:dmtools/src/env/js_env_policy.dart';
import 'package:dmtools/src/js/sync_http_client.dart';
import 'package:dmtools/src/pack/agent_pack_resolver.dart';
import 'package:dmtools/src/pack/pack_registry_http.dart';
import 'package:test/test.dart';

import 'pack_fixtures.dart';

late Directory packsRoot;

void main() {
  setUp(() {
    agentRoot = Directory.systemTemp.createTempSync('agents_auth_');
    packsRoot = Directory.systemTemp.createTempSync('packs_auth_');
  });

  tearDown(() {
    agentRoot.deleteSync(recursive: true);
    packsRoot.deleteSync(recursive: true);
  });

  group('PackRegistryHttp & AgentPackResolver auth', () {
    _customAuthAndHeadersTests();
    _privateGitHubReleasesAndS3RedirectTests();
    _githubUrlNormalizationTests();
    _githubTokenFallbackTests();
    _headerParsingAndRedactionTests();
    _propertyReaderAndEnvPolicyParityTests();
  });
}

void _customAuthAndHeadersTests() {
  test('sends custom auth scheme and JSON headers to private registry', () {
    final zipBytes = buildPack('pr_review', '1.4.0').readAsBytesSync();
    final shaText = '${sha256.convert(zipBytes)}  pr_review-1.4.0.zip\n';
    final recorded = <String, Map<String, String>>{};

    final props = <String, String>{
      'DMTOOLS_PACK_REGISTRY': 'https://artifactory.corp.internal/packs',
      'DMTOOLS_PACK_REGISTRY_TOKEN': 'reg-secret-123',
      'DMTOOLS_PACK_REGISTRY_AUTH_SCHEME': 'Token',
      'DMTOOLS_PACK_REGISTRY_HEADERS': jsonEncode({
        'X-JFrog-Art-Api': 'artifactory-key-999',
        'X-Tenant': 'postnl',
      }),
    };

    final http = PackRegistryHttp(
      propLookup: (k) => props[k],
      singleHopGet: (url, headers) => _mockArtifactoryGet(
        url,
        headers,
        recorded: recorded,
        zipBytes: zipBytes,
        shaText: shaText,
      ),
    );

    final resolver = AgentPackResolver(
      packsRoot: packsRoot,
      registryHttp: http,
    );
    final pack = resolver.resolve('pr_review@latest');
    expect(pack.agent, 'pr_review');
    expect(pack.version, '1.4.0');
    expect(pack.entryFile.existsSync(), isTrue);
    expect(
      recorded['https://artifactory.corp.internal/packs/catalog.json']
          ?['Authorization'],
      'Token reg-secret-123',
    );
    expect(
      recorded['https://artifactory.corp.internal/packs/pr_review-1.4.0.zip']
          ?['X-Tenant'],
      'postnl',
    );
  });
}

SyncHttpResponse _mockArtifactoryGet(
  String url,
  Map<String, String> headers, {
  required Map<String, Map<String, String>> recorded,
  required List<int> zipBytes,
  required String shaText,
}) {
  recorded[url] = Map<String, String>.from(headers);
  if (headers['Authorization'] != 'Token reg-secret-123' ||
      headers['X-JFrog-Art-Api'] != 'artifactory-key-999') {
    return SyncHttpResponse(401, 'Unauthorized');
  }
  if (url.endsWith('/catalog.json')) {
    return SyncHttpResponse(200, jsonEncode({'pr_review': '1.4.0'}));
  }
  if (url.endsWith('/pr_review-1.4.0.zip')) {
    return SyncHttpResponse(200, '', const {}, zipBytes);
  }
  if (url.endsWith('/pr_review-1.4.0.zip.sha256')) {
    return SyncHttpResponse(200, shaText);
  }
  return SyncHttpResponse(404, '');
}

void _privateGitHubReleasesAndS3RedirectTests() {
  test(
      'resolves private GitHub Releases via asset API and strips auth on S3 302',
      () {
    final zipBytes = buildPack('pr_review', '2.1.0').readAsBytesSync();
    final shaText = '${sha256.convert(zipBytes)}  pr_review-2.1.0.zip\n';
    final fixture = _PrivateGitHubFixture(zipBytes: zipBytes, shaText: shaText);
    final props = <String, String>{
      'DMTOOLS_PACK_REGISTRY':
          'https://github.com/PostNL-BitDigital/PostNL-commercial-ai-agents/releases/latest/download',
      'DMTOOLS_PACK_REGISTRY_TOKEN': 'ghp-private-secret',
      'DMTOOLS_PACK_REGISTRY_HEADERS': 'X-Custom-Secret: top-secret-header',
    };
    final resolver = AgentPackResolver(
      packsRoot: packsRoot,
      registryHttp: PackRegistryHttp(
        propLookup: (k) => props[k],
        singleHopGet: fixture.handle,
      ),
    );
    final pack = resolver.resolve('pr_review@latest');
    expect(pack.agent, 'pr_review');
    expect(pack.version, '2.1.0');
    expect(fixture.releaseApiCalls, 1);
    final s3ZipHeaders = fixture.s3Recorded[
        'https://objects.githubusercontent.com/s3/pr_review-2.1.0.zip?X-Amz-Signature=sig']!;
    expect(s3ZipHeaders.containsKey('Authorization'), isFalse);
    expect(s3ZipHeaders.containsKey('X-Custom-Secret'), isFalse);
  });
}

class _PrivateGitHubFixture {
  _PrivateGitHubFixture({required this.zipBytes, required this.shaText});

  final List<int> zipBytes;
  final String shaText;
  final Map<String, Map<String, String>> s3Recorded = {};
  int releaseApiCalls = 0;

  static const _repoPrefix =
      'https://api.github.com/repos/PostNL-BitDigital/PostNL-commercial-ai-agents';

  String get _releasePayload => jsonEncode({
        'tag_name': 'v2.1.0',
        'assets': [
          {'name': 'catalog.json', 'url': '$_repoPrefix/releases/assets/101'},
          {
            'name': 'pr_review-2.1.0.zip',
            'url': '$_repoPrefix/releases/assets/102'
          },
          {
            'name': 'pr_review-2.1.0.zip.sha256',
            'url': '$_repoPrefix/releases/assets/103'
          },
        ],
      });

  SyncHttpResponse handle(String url, Map<String, String> headers) {
    if (url == '$_repoPrefix/releases/latest') {
      return _handleReleaseEndpoint(headers);
    }
    if (url.startsWith('$_repoPrefix/releases/assets/')) {
      return _handleAssetEndpoint(url, headers);
    }
    if (url.startsWith('https://objects.githubusercontent.com/s3/')) {
      return _handleS3Endpoint(url, headers);
    }
    return SyncHttpResponse(404, '');
  }

  SyncHttpResponse _handleReleaseEndpoint(Map<String, String> headers) {
    releaseApiCalls++;
    if (headers['Authorization'] != 'Bearer ghp-private-secret') {
      return SyncHttpResponse(404, '');
    }
    return SyncHttpResponse(200, _releasePayload);
  }

  SyncHttpResponse _handleAssetEndpoint(
    String url,
    Map<String, String> headers,
  ) {
    if (headers['Authorization'] != 'Bearer ghp-private-secret' ||
        headers['Accept'] != 'application/octet-stream') {
      return SyncHttpResponse(404, '');
    }
    final target = url.endsWith('/101')
        ? 'catalog.json'
        : (url.endsWith('/102')
            ? 'pr_review-2.1.0.zip'
            : 'pr_review-2.1.0.zip.sha256');
    return SyncHttpResponse(302, '', {
      'Location':
          'https://objects.githubusercontent.com/s3/$target?X-Amz-Signature=sig',
    });
  }

  SyncHttpResponse _handleS3Endpoint(String url, Map<String, String> headers) {
    s3Recorded[url] = Map<String, String>.from(headers);
    if (headers.containsKey('Authorization') ||
        headers.containsKey('X-Custom-Secret')) {
      return SyncHttpResponse(400, 'Unsupported Authorization');
    }
    if (url.contains('catalog.json')) {
      return SyncHttpResponse(200, jsonEncode({'pr_review': '2.1.0'}));
    }
    if (url.contains('.zip.sha256')) {
      return SyncHttpResponse(200, shaText);
    }
    return SyncHttpResponse(200, '', const {}, zipBytes);
  }
}

void _githubUrlNormalizationTests() {
  test('normalizes github:// and tag URLs', () {
    expect(
      PackRegistryHttp.normalizeRegistryBase(
        'github://PostNL-BitDigital/PostNL-commercial-ai-agents',
      ),
      'https://github.com/PostNL-BitDigital/PostNL-commercial-ai-agents/releases/latest/download',
    );
    expect(
      PackRegistryHttp.normalizeRegistryBase(
        'github://PostNL-BitDigital/PostNL-commercial-ai-agents@v1.2.3',
      ),
      'https://github.com/PostNL-BitDigital/PostNL-commercial-ai-agents/releases/download/v1.2.3',
    );
    expect(
      PackRegistryHttp.normalizeRegistryBase(
        'https://github.com/org/repo/releases/latest/',
      ),
      'https://github.com/org/repo/releases/latest/download',
    );
    expect(
      PackRegistryHttp.normalizeRegistryBase(
        'https://github.com/org/repo/releases/tag/v2.0',
      ),
      'https://github.com/org/repo/releases/download/v2.0',
    );
    final schemeAsset = PackRegistryHttp.parseGitHubReleaseAsset(
      'github://org/repo@v1/catalog.json',
    )!;
    expect(schemeAsset.owner, 'org');
    expect(schemeAsset.tag, 'v1');
    final apiLatest = PackRegistryHttp.parseGitHubReleaseAsset(
      'https://api.github.com/repos/org/repo/releases/latest/catalog.json',
    )!;
    expect(apiLatest.webOrigin, 'https://github.com');
    final gheTag = PackRegistryHttp.parseGitHubReleaseAsset(
      'https://ghe.example.com/api/v3/repos/org/repo/releases/tags/v2/p.zip',
    )!;
    expect(gheTag.webOrigin, 'https://ghe.example.com');
    expect(gheTag.tag, 'v2');
  });
}

void _githubTokenFallbackTests() {
  test(
      'falls back to GH_TOKEN only for GitHub registries and supports raw scheme',
      () {
    final http = PackRegistryHttp(
      propLookup: (k) => k == 'GH_TOKEN' ? 'gho-fallback-token' : null,
    );
    const reg = 'github://PostNL-BitDigital/PostNL-commercial-ai-agents';
    final norm = PackRegistryHttp.normalizeRegistryBase(reg)!;
    expect(
      http.buildHeaders('$norm/catalog.json', 'application/octet-stream', reg,
          null)['Authorization'],
      'Bearer gho-fallback-token',
    );
    expect(
      http.buildHeaders(
        'https://artifactory.corp.internal/packs/catalog.json',
        'application/octet-stream',
        'https://artifactory.corp.internal/packs',
        null,
      )['Authorization'],
      isNull,
    );
    final rawHttp = PackRegistryHttp(
      propLookup: (k) =>
          k == dmtoolsPackRegistryAuthSchemeProperty ? 'raw' : null,
    );
    expect(
      rawHttp.formatAuthorizationValue(
        'Basic YWRtaW46c2VjcmV0',
        hasExplicitRegistryToken: true,
      ),
      'Basic YWRtaW46c2VjcmV0',
    );
  });
}

void _headerParsingAndRedactionTests() {
  test('parses newline/semicolon headers and never leaks values in errors/logs',
      () {
    final parsed = PackRegistryHttp.parseCustomHeaders(
      'PRIVATE-TOKEN: glpat-secret\nX-Extra: val:with:colons',
    );
    expect(parsed['PRIVATE-TOKEN'], 'glpat-secret');
    expect(parsed['X-Extra'], 'val:with:colons');

    final semi = PackRegistryHttp.parseCustomHeaders('X-One: 1; X-Two: 2');
    expect(semi, {'X-One': '1', 'X-Two': '2'});

    expect(
      () => PackRegistryHttp.parseCustomHeaders('missing-colon-secret-xyz'),
      throwsA(
        isA<AgentPackException>().having(
          (e) => e.message.contains('secret-xyz'),
          'leaks secret',
          isFalse,
        ),
      ),
    );
    expect(
      PackRegistryHttp.safeUrlForLog(
        'https://objects.githubusercontent.com/asset/1?X-Amz-Signature=secret',
      ),
      'https://objects.githubusercontent.com/asset/1',
    );
    expect(
      PackRegistryHttp.safeUrlForLog('http://127.0.0.1:8080/a?tok=1'),
      'http://127.0.0.1:8080/a',
    );
    expect(
      PackRegistryHttp.safeUrlForLog('relative/path?secret=1'),
      'relative/path',
    );
    expect(
      PackRegistryHttp.sameOrigin(
          'http://a.example:80/x', 'http://a.example/y'),
      isTrue,
    );
    expect(
        PackRegistryHttp.sameOrigin('not a uri', 'https://a.example'), isFalse);
    expect(
      () => PackRegistryHttp.parseCustomHeaders('[1, 2, 3]'),
      throwsA(isA<AgentPackException>()),
    );
    expect(
      () => PackRegistryHttp.parseCustomHeaders('{bad'),
      throwsA(isA<AgentPackException>()),
    );
  });
}

void _propertyReaderAndEnvPolicyParityTests() {
  test('PropertyReader getters and JsEnvPolicy classify pack registry props',
      () async {
    expect(JsEnvPolicy.looksSecret(dmtoolsPackRegistryProperty), isFalse);
    expect(JsEnvPolicy.looksSecret(dmtoolsPackRegistryTokenProperty), isTrue);
    expect(
      JsEnvPolicy.looksSecret(dmtoolsPackRegistryAuthSchemeProperty),
      isTrue,
    );
    expect(JsEnvPolicy.looksSecret(dmtoolsPackRegistryHeadersProperty), isTrue);

    await PropertyReader.runWithOverrides(
      {
        dmtoolsPackRegistryProperty: 'https://reg.example/packs',
        dmtoolsPackRegistryTokenProperty: 'tok',
        dmtoolsPackRegistryAuthSchemeProperty: 'Bearer',
        dmtoolsPackRegistryHeadersProperty: 'X-A: 1',
      },
      () async {
        final reader = PropertyReader();
        expect(reader.getPackRegistry(), 'https://reg.example/packs');
        expect(reader.getPackRegistryToken(), 'tok');
        expect(reader.getPackRegistryAuthScheme(), 'Bearer');
        expect(reader.getPackRegistryHeaders(), 'X-A: 1');
      },
    );
  });
}

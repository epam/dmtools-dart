/// HTTP client for the Figma REST API.
///
/// Ports the transport layer used by the Java DMTools Figma integration:
/// token auth assembled from `FIGMA_TOKEN` (`X-Figma-Token`, or `Bearer` in
/// OAuth2 mode), the base URL from `FIGMA_BASE_PATH` (default
/// `https://api.figma.com/v1`).
library;

import 'package:dio/dio.dart';

import '../../config/property_reader.dart';
import '../../config/property_reader_getters.dart';
import '../base_http_client.dart';
import '../bearer_http_client.dart';

/// Default Figma REST API base path.
const String figmaDefaultBasePath = 'https://api.figma.com/v1';

/// Whether OAuth2 credentials are configured — Java `isOAuth2Mode()`:
/// client id, client secret and refresh token all present.
bool figmaOAuth2Mode(PropertyReader reader) =>
    _isSet(reader.getFigmaClientId()) &&
    _isSet(reader.getFigmaClientSecret()) &&
    _isSet(reader.getFigmaOAuth2RefreshToken());

bool _isSet(String? value) => value != null && value.trim().isNotEmpty;

/// Auth headers for the Figma REST API, routed by credential mode like Java
/// `FigmaClient.sign()`: `Authorization: Bearer` in OAuth2 mode, otherwise
/// `X-Figma-Token` (personal access tokens are rejected on `Authorization`
/// with HTTP 401).
Map<String, String> figmaAuthHeaders(String token, {required bool oauth2}) =>
    oauth2 ? {'Authorization': 'Bearer $token'} : {'X-Figma-Token': token};

/// Low-level Figma HTTP transport used by [FigmaClient].
///
/// Token storage, auth headers, and URL building come from
/// [BearerHttpClient]; this class only resolves its configuration.
class FigmaHttpClient extends BearerHttpClient {
  /// Creates a client from [reader]'s Figma configuration.
  ///
  /// Pass [dio] to inject a custom HTTP transport (tests); production code
  /// omits it and gets a default [Dio] with 60s timeouts.
  ///
  /// Throws [StateError] when `FIGMA_TOKEN` is missing or empty.
  factory FigmaHttpClient(PropertyReader reader, {Dio? dio}) {
    final token = reader.getFigmaApiKey();
    final basePath = reader.getFigmaBasePath() ?? figmaDefaultBasePath;
    if (token == null || token.isEmpty) {
      throw StateError(
        'Figma auth not configured (FIGMA_TOKEN is required)',
      );
    }
    return FigmaHttpClient._(
      dio: dio ?? BaseHttpClient.createDefaultDio(),
      basePath: basePath,
      token: token,
      oauth2: figmaOAuth2Mode(reader),
    );
  }

  const FigmaHttpClient._({
    required super.dio,
    required super.basePath,
    required super.token,
    required bool oauth2,
  }) : _oauth2 = oauth2;

  final bool _oauth2;

  @override
  Map<String, String> get authHeaders =>
      figmaAuthHeaders(token, oauth2: _oauth2);

  /// GETs an absolute URL (image CDNs, SVG exports) with no auth headers
  /// and no base-path prefix — Java `downloadImage`'s direct OkHttp call.
  Future<String> getAbsolute(String url) async {
    final response = await dio.get<String>(url);
    return response.data ?? '';
  }

  /// GETs an absolute URL returning the raw response bytes — binary
  /// image downloads must bypass text decoding: dio's default
  /// transformer decodes bodies as UTF-8 with `allowMalformed`, so a
  /// String round trip replaces every non-UTF-8 byte sequence (starting
  /// with the `0x89` PNG magic header) with U+FFFD and corrupts the file.
  Future<List<int>> getAbsoluteBytes(String url) async {
    final response = await dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    return response.data ?? const [];
  }
}

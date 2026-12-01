/// HTTP client for the Figma REST API.
///
/// Ports the transport layer used by the Java DMTools Figma integration:
/// Bearer-token auth assembled from `FIGMA_TOKEN`, the base URL from
/// `FIGMA_BASE_PATH` (default `https://api.figma.com/v1`).
library;

import 'package:dio/dio.dart';

import '../../config/property_reader.dart';
import '../../config/property_reader_getters.dart';
import '../base_http_client.dart';
import '../bearer_http_client.dart';

/// Default Figma REST API base path.
const String figmaDefaultBasePath = 'https://api.figma.com/v1';

/// Prefix of Figma personal access tokens.
const String _figmaPersonalTokenPrefix = 'figd_';

/// Auth headers for the Figma REST API.
///
/// Personal access tokens (`figd_…`) are rejected on `Authorization` (HTTP
/// 401) and must be sent as `X-Figma-Token`; OAuth2 tokens use `Bearer`.
Map<String, String> figmaAuthHeaders(String token) =>
    token.startsWith(_figmaPersonalTokenPrefix)
        ? {'X-Figma-Token': token}
        : {'Authorization': 'Bearer $token'};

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
    );
  }

  const FigmaHttpClient._({
    required super.dio,
    required super.basePath,
    required String token,
  })  : _figmaToken = token,
        super(token: token);

  final String _figmaToken;

  @override
  Map<String, String> get authHeaders => figmaAuthHeaders(_figmaToken);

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

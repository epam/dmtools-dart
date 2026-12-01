/// Async DMTools client for the loopback Figma Plugin API bridge.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'figma_export_files.dart';
import 'figma_plugin_bridge.dart';

/// Default bridge base URL: loopback on the default port.
String get figmaPluginBridgeDefaultUrl =>
    'http://${InternetAddress.loopbackIPv4.address}:$figmaPluginBridgePort';

/// Normalizes a configured bridge URL: trims, drops trailing slashes, falls
/// back to [figmaPluginBridgeDefaultUrl] when unset or blank.
String normalizePluginBridgeUrl(String? configured) {
  final value = (configured ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
  return value.isEmpty ? figmaPluginBridgeDefaultUrl : value;
}

/// Sends authenticated Figma edit and status requests to the bridge.
class FigmaPluginBridgeClient {
  /// Creates a client.
  FigmaPluginBridgeClient({
    required this.token,
    String? baseUrl,
    this.timeout = const Duration(seconds: 50),
  }) : baseUrl = baseUrl ?? figmaPluginBridgeDefaultUrl;

  /// Bridge bearer token.
  final String? token;

  /// Bridge base URL (injectable for tests).
  final String baseUrl;

  /// Request deadline, longer than the bridge's action timeout so the
  /// bridge's own timeout response (with `requestId`) arrives first
  /// instead of a local `TimeoutException`.
  final Duration timeout;

  /// Runs validated actions in the currently open document.
  Future<String> executeActions({
    required String expectedFileName,
    required List<dynamic> actions,
  }) {
    if (expectedFileName.trim().isEmpty) {
      return Future.value(_error('expectedFileName is required'));
    }
    if (actions.isEmpty ||
        actions.length > 100 ||
        actions.any((action) => action is! Map)) {
      return Future.value(_error('actions must contain 1–100 action objects'));
    }
    return _request(
      'POST',
      '/v1/execute',
      body: jsonEncode({
        'expectedFileName': expectedFileName,
        'actions': actions,
      }),
    ).then(persistExportedImages);
  }

  /// Returns the active page selection.
  Future<String> getSelection(String expectedFileName) => executeActions(
        expectedFileName: expectedFileName,
        actions: [
          {'type': 'get_selection'},
        ],
      );

  /// Checks the bridge and plugin heartbeat.
  Future<String> status() => _request('GET', '/v1/status');

  Future<String> _request(
    String method,
    String path, {
    String? body,
  }) async {
    final authToken = token;
    if (authToken == null || authToken.length < 32) {
      return _error(
        'FIGMA_PLUGIN_BRIDGE_TOKEN must be configured with at least 32 '
        'characters',
      );
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await _openRequest(client, method, path);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close().timeout(timeout);
      final responseBody =
          await response.transform(utf8.decoder).join().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpError(response.statusCode, responseBody);
      }
      return responseBody;
    } on TimeoutException {
      return _error('Figma plugin bridge request timed out');
    } on SocketException catch (error) {
      return _error('Cannot reach Figma plugin bridge: $error');
    } finally {
      client.close(force: true);
    }
  }

  String _httpError(int statusCode, String body) {
    final decoded = _decodeObject(body);
    final detail = decoded?['error'] ?? decoded?['message'] ?? body;
    return _error('HTTP $statusCode: $detail');
  }

  Future<HttpClientRequest> _openRequest(
    HttpClient client,
    String method,
    String path,
  ) {
    final uri = Uri.parse('$baseUrl$path');
    return method == 'GET' ? client.getUrl(uri) : client.postUrl(uri);
  }

  Map<String, dynamic>? _decodeObject(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  String _error(String message) => jsonEncode({'error': message});
}

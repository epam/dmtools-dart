/// HTTP bridge between DMTools and the Figma development plugin.
///
/// Binds to loopback by default; pass [bindHost] to listen on another
/// interface (VPN/Tailscale address, reverse-proxied host) so a remote
/// DMTools runner can reach a Figma desktop that is not on the same machine.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Default local port used by the Figma plugin and its manifest.
const figmaPluginBridgePort = 39518;

/// Default bind address: loopback only.
const figmaPluginBridgeDefaultHost = '127.0.0.1';

/// Resolves a configured bridge host into a bindable [InternetAddress].
///
/// Accepts an IPv4/IPv6 literal or a hostname (`0.0.0.0`, `tailscale0` DNS
/// name). An empty or blank value falls back to loopback. Throws
/// [ArgumentError] for an unresolvable name so the CLI can report it instead
/// of silently binding elsewhere.
Future<InternetAddress> resolveFigmaPluginBridgeHost(String? host) async {
  final value = (host ?? '').trim();
  if (value.isEmpty) return InternetAddress.loopbackIPv4;
  try {
    return InternetAddress(value);
  } on ArgumentError {
    final List<InternetAddress> lookup;
    try {
      lookup = await InternetAddress.lookup(value);
    } on SocketException catch (error) {
      throw ArgumentError.value(
          host, 'host', 'did not resolve: ${error.message}');
    }
    if (lookup.isEmpty) {
      throw ArgumentError.value(host, 'host', 'did not resolve to an address');
    }
    return lookup.first;
  }
}

/// HTTP server that queues DMTools actions for the open Figma plugin.
class FigmaPluginBridgeServer {
  FigmaPluginBridgeServer._(
    this._server,
    this._token,
    this._actionTimeout,
    this._bindAddress,
  ) {
    _server.listen(_handleRequest);
  }

  final HttpServer _server;
  final String _token;
  final InternetAddress _bindAddress;
  final Duration _actionTimeout;
  final Queue<_FigmaPluginActionRequest> _queue =
      Queue<_FigmaPluginActionRequest>();
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};
  final Completer<void> _closed = Completer<void>();
  DateTime? _lastPluginPoll;
  String? _activeRequestId;
  var _nextId = 0;

  /// Address the listener is bound to (`127.0.0.1` unless overridden).
  InternetAddress get bindAddress => _bindAddress;

  /// URL at which this server is listening.
  Uri get uri => Uri(
        scheme: 'http',
        host: _bindAddress.address,
        port: _server.port,
      );

  /// Completes when the underlying HTTP listener closes.
  Future<void> get done => _closed.future;

  /// Starts the bridge. Tokens must be at least 32 characters.
  ///
  /// [host] is optional and loopback by default; [port] 0 picks a free port.
  static Future<FigmaPluginBridgeServer> bind({
    required String token,
    int port = figmaPluginBridgePort,
    Duration actionTimeout = const Duration(seconds: 45),
    String? host,
  }) async {
    if (token.length < 32) {
      throw ArgumentError.value(token.length, 'token.length', 'must be >= 32');
    }
    final address = await resolveFigmaPluginBridgeHost(host);
    final server = await HttpServer.bind(address, port);
    return FigmaPluginBridgeServer._(server, token, actionTimeout, address);
  }

  /// Stops the listener and fails outstanding operations.
  Future<void> close() async {
    for (final request in _pending.values) {
      if (!request.isCompleted) {
        request.complete({'success': false, 'error': 'Bridge stopped'});
      }
    }
    _pending.clear();
    await _server.close(force: true);
    if (!_closed.isCompleted) _closed.complete();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    _addCorsHeaders(request.response);
    if (request.method == 'OPTIONS') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }
    if (!_isAuthorized(request)) {
      await _writeJson(request.response, HttpStatus.unauthorized, {
        'error': 'Invalid bridge token',
      });
      return;
    }
    switch ('${request.method} ${request.uri.path}') {
      case 'GET /v1/status':
        await _status(request.response);
      case 'GET /v1/next':
        await _next(request.response);
      case 'POST /v1/execute':
        await _execute(request);
      case 'POST /v1/complete':
        await _complete(request);
      default:
        await _writeJson(request.response, HttpStatus.notFound, {
          'error': 'Unknown Figma plugin bridge endpoint',
        });
    }
  }

  bool _isAuthorized(HttpRequest request) =>
      request.headers.value(HttpHeaders.authorizationHeader) ==
      'Bearer $_token';

  void _addCorsHeaders(HttpResponse response) {
    response.headers
      ..set(HttpHeaders.accessControlAllowOriginHeader, '*')
      ..set(
        HttpHeaders.accessControlAllowHeadersHeader,
        'Authorization, Content-Type',
      )
      ..set(
        HttpHeaders.accessControlAllowMethodsHeader,
        'GET, POST, OPTIONS',
      )
      ..set('Access-Control-Allow-Private-Network', 'true')
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
  }

  Future<void> _status(HttpResponse response) async {
    final lastPoll = _lastPluginPoll;
    final connected = lastPoll != null &&
        DateTime.now().difference(lastPoll) < const Duration(seconds: 10);
    await _writeJson(response, HttpStatus.ok, {
      'running': true,
      'pluginConnected': connected,
      if (lastPoll != null)
        'lastPluginPoll': lastPoll.toUtc().toIso8601String(),
      if (_activeRequestId != null) 'busy': true,
    });
  }

  Future<void> _next(HttpResponse response) async {
    _lastPluginPoll = DateTime.now();
    if (_activeRequestId != null || _queue.isEmpty) {
      response.statusCode = HttpStatus.noContent;
      await response.close();
      return;
    }
    final command = _queue.removeFirst();
    _activeRequestId = command.id;
    await _writeJson(response, HttpStatus.ok, command.toJson());
  }

  Future<void> _execute(HttpRequest request) async {
    final body = await _readJson(request);
    final validationError = _validateActionRequest(body);
    if (validationError != null) {
      await _writeJson(request.response, HttpStatus.badRequest, {
        'error': validationError,
      });
      return;
    }
    if (!_pluginIsConnected) {
      await _writeJson(request.response, HttpStatus.serviceUnavailable, {
        'error': 'Figma development plugin is not connected',
      });
      return;
    }
    if (_pending.length >= 10) {
      await _writeJson(request.response, HttpStatus.tooManyRequests, {
        'error': 'Too many Figma edit requests are pending',
      });
      return;
    }
    final validBody = body!;
    final action = _FigmaPluginActionRequest(
      id: 'figma-${DateTime.now().microsecondsSinceEpoch}-${_nextId++}',
      expectedFileName: validBody['expectedFileName'] as String,
      actions: (validBody['actions'] as List).cast<Map<String, dynamic>>(),
    );
    final completer = Completer<Map<String, dynamic>>();
    _pending[action.id] = completer;
    _queue.addLast(action);
    try {
      final result = await completer.future.timeout(_actionTimeout);
      final failed = result['success'] != true;
      await _writeJson(
        request.response,
        failed ? HttpStatus.unprocessableEntity : HttpStatus.ok,
        {'requestId': action.id, ...result},
      );
    } on TimeoutException {
      _queue.removeWhere((queued) => queued.id == action.id);
      if (_activeRequestId == action.id) _activeRequestId = null;
      await _writeJson(request.response, HttpStatus.gatewayTimeout, {
        'error': 'Figma plugin did not complete the action before timeout',
        'requestId': action.id,
      });
    } finally {
      _pending.remove(action.id);
    }
  }

  String? _validateActionRequest(Map<String, dynamic>? body) {
    if (body == null) return 'Expected a JSON object';
    final fileName = body['expectedFileName'];
    if (fileName is! String || fileName.trim().isEmpty) {
      return 'expectedFileName is required';
    }
    final actions = body['actions'];
    if (actions is! List || actions.isEmpty || actions.length > 100) {
      return 'actions must contain between 1 and 100 operations';
    }
    if (actions.any((action) => action is! Map<String, dynamic>)) {
      return 'Each action must be a JSON object';
    }
    return null;
  }

  bool get _pluginIsConnected {
    final lastPoll = _lastPluginPoll;
    return lastPoll != null &&
        DateTime.now().difference(lastPoll) < const Duration(seconds: 10);
  }

  Future<void> _complete(HttpRequest request) async {
    final body = await _readJson(request);
    final requestId = body?['requestId'];
    final success = body?['success'];
    if (requestId is! String || success is! bool) {
      await _writeJson(request.response, HttpStatus.badRequest, {
        'error': 'requestId and boolean success are required',
      });
      return;
    }
    final completer = _pending[requestId];
    if (completer == null || requestId != _activeRequestId) {
      await _writeJson(request.response, HttpStatus.notFound, {
        'error': 'No active action request with id $requestId',
      });
      return;
    }
    _activeRequestId = null;
    final completion = body!;
    completer.complete({
      'success': success,
      if (completion.containsKey('results')) 'result': completion['results'],
      if (completion.containsKey('result')) 'result': completion['result'],
      if (completion.containsKey('error')) 'error': completion['error'],
    });
    await _writeJson(request.response, HttpStatus.ok, {'accepted': true});
  }

  Future<Map<String, dynamic>?> _readJson(HttpRequest request) async {
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in request) {
      length += chunk.length;
      if (length > 2 * 1024 * 1024) return null;
      bytes.add(chunk);
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _writeJson(
    HttpResponse response,
    int status,
    Map<String, dynamic> body,
  ) async {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await response.close();
  }
}

class _FigmaPluginActionRequest {
  const _FigmaPluginActionRequest({
    required this.id,
    required this.expectedFileName,
    required this.actions,
  });

  final String id;
  final String expectedFileName;
  final List<Map<String, dynamic>> actions;

  Map<String, dynamic> toJson() => {
        'requestId': id,
        'expectedFileName': expectedFileName,
        'actions': actions,
      };
}

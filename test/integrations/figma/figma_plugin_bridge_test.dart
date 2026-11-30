import 'dart:convert';
import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:test/test.dart';

const _token = '0123456789abcdef0123456789abcdef';
late FigmaPluginBridgeServer _bridge;
late HttpClient _client;

void main() {
  group('Figma plugin bridge', () {
    setUp(() async {
      _bridge = await FigmaPluginBridgeServer.bind(token: _token, port: 0);
      _client = HttpClient();
    });

    tearDown(() async {
      _client.close(force: true);
      await _bridge.close();
    });

    _registerTokenTests();
    _registerQueueTest();
    _registerStatusTests();
    _registerDisconnectedTest();
    _registerAsyncClientTest();
    _registerClientStatusTest();
    _registerClientHttpErrorTest();
    _registerClientValidationTest();
    _registerClientTransportTests();
    _registerHostTests();
    _registerUrlConfigTests();
  });
}

void _registerHostTests() {
  test('binds to an explicit host and reports it in uri', () async {
    final host = await resolveFigmaPluginBridgeHost('0.0.0.0');
    final bridge = await FigmaPluginBridgeServer.bind(
      token: _token,
      port: 0,
      host: '0.0.0.0',
    );
    try {
      expect(bridge.bindAddress, host);
      expect(bridge.uri.host, '0.0.0.0');
      expect(bridge.uri.port, greaterThan(0));
    } finally {
      await bridge.close();
    }
  });

  test('blank host falls back to loopback', () async {
    expect(
      await resolveFigmaPluginBridgeHost('  '),
      InternetAddress.loopbackIPv4,
    );
    expect(
      await resolveFigmaPluginBridgeHost(null),
      InternetAddress.loopbackIPv4,
    );
  });

  test('unresolvable host name is an ArgumentError', () async {
    await expectLater(
      resolveFigmaPluginBridgeHost('no-such-host.invalid.'),
      throwsArgumentError,
    );
  });
}

void _registerUrlConfigTests() {
  test('normalizes FIGMA_PLUGIN_BRIDGE_URL', () {
    expect(normalizePluginBridgeUrl(null), figmaPluginBridgeDefaultUrl);
    expect(normalizePluginBridgeUrl('  '), figmaPluginBridgeDefaultUrl);
    expect(
      normalizePluginBridgeUrl(' https://bridge.example.com:8443/ '),
      'https://bridge.example.com:8443',
    );
    expect(figmaPluginBridgeDefaultUrl, 'http://127.0.0.1:39518');
  });

  test('async client reaches a bound host through its configured baseUrl',
      () async {
    final bridge = await FigmaPluginBridgeServer.bind(
      token: _token,
      port: 0,
      host: '0.0.0.0',
    );
    try {
      final client = FigmaPluginBridgeClient(
        token: _token,
        baseUrl: normalizePluginBridgeUrl(
          'http://127.0.0.1:${bridge.uri.port}/',
        ),
      );
      final status = jsonDecode(await client.status()) as Map<String, dynamic>;
      expect(status['running'], true);
      expect(status['pluginConnected'], false);
    } finally {
      await bridge.close();
    }
  });
}

void _registerTokenTests() {
  test('requires a long bearer token', () async {
    await expectLater(
      FigmaPluginBridgeServer.bind(token: 'short', port: 0),
      throwsArgumentError,
    );
  });

  test('rejects unauthenticated callers', () async {
    final response = await _request(_client, _bridge.uri, 'GET', '/v1/status');
    expect(response.statusCode, HttpStatus.unauthorized);
  });

  test('answers preflight and unknown endpoint requests', () async {
    final preflight = await _request(
      _client,
      _bridge.uri,
      'OPTIONS',
      '/v1/status',
    );
    final unknown = await _request(
      _client,
      _bridge.uri,
      'GET',
      '/unknown',
      token: _token,
    );
    expect(preflight.statusCode, HttpStatus.noContent);
    expect(unknown.statusCode, HttpStatus.notFound);
  });
}

void _registerQueueTest() {
  test('passes queued actions to the plugin and returns its result', () async {
    await _markPluginConnected(_client, _bridge.uri, _token);
    final execution = _request(
      _client,
      _bridge.uri,
      'POST',
      '/v1/execute',
      token: _token,
      body: {
        'expectedFileName': 'Design.fig',
        'actions': [
          {'type': 'get_selection'},
        ],
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final command = await _request(
      _client,
      _bridge.uri,
      'GET',
      '/v1/next',
      token: _token,
    );
    final payload = jsonDecode(command.body) as Map<String, dynamic>;
    expect(payload['expectedFileName'], 'Design.fig');
    expect(payload['actions'], [
      {'type': 'get_selection'},
    ]);
    await _complete(payload['requestId'], 'result', [
      {'id': '1:2', 'name': 'Button'},
    ]);
    final result = await execution;
    expect(result.statusCode, HttpStatus.ok);
    expect(jsonDecode(result.body), {
      'requestId': payload['requestId'],
      'success': true,
      'result': [
        {'id': '1:2', 'name': 'Button'},
      ],
    });
  });
}

void _registerStatusTests() {
  test('reports disconnected plugin health until it polls', () async {
    final response = await _request(
      _client,
      _bridge.uri,
      'GET',
      '/v1/status',
      token: _token,
    );
    expect(jsonDecode(response.body), {
      'running': true,
      'pluginConnected': false,
    });
  });
}

void _registerDisconnectedTest() {
  test('rejects edits immediately when the plugin is disconnected', () async {
    final response = await _request(
      _client,
      _bridge.uri,
      'POST',
      '/v1/execute',
      token: _token,
      body: {
        'expectedFileName': 'Design',
        'actions': [
          {'type': 'get_selection'},
        ],
      },
    );
    expect(response.statusCode, HttpStatus.serviceUnavailable);
  });
}

void _registerAsyncClientTest() {
  test('async client queues edits and surfaces plugin results', () async {
    await _markPluginConnected(_client, _bridge.uri, _token);
    final bridgeClient = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: _bridge.uri.toString(),
    );
    final execution = bridgeClient.executeActions(
      expectedFileName: 'Design',
      actions: [
        {'type': 'get_selection'},
      ],
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final command = await _request(
      _client,
      _bridge.uri,
      'GET',
      '/v1/next',
      token: _token,
    );
    final payload = jsonDecode(command.body) as Map<String, dynamic>;
    await _complete(payload['requestId'], 'results', [
      {'id': '1:2', 'name': 'Button'},
    ]);
    final result = jsonDecode(await execution) as Map<String, dynamic>;
    expect(result['success'], isTrue);
    expect(result['result'], [
      {'id': '1:2', 'name': 'Button'},
    ]);
  });
}

void _registerClientStatusTest() {
  test('async client reads bridge status', () async {
    final bridgeClient = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: _bridge.uri.toString(),
    );
    final status = jsonDecode(await bridgeClient.status());
    expect(status, {'running': true, 'pluginConnected': false});
  });
}

void _registerClientHttpErrorTest() {
  test('async client surfaces plugin action errors', () async {
    await _markPluginConnected(_client, _bridge.uri, _token);
    final bridgeClient = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: _bridge.uri.toString(),
    );
    final execution = bridgeClient.executeActions(
      expectedFileName: 'Design',
      actions: [
        {'type': 'unsupported'},
      ],
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final command = await _request(
      _client,
      _bridge.uri,
      'GET',
      '/v1/next',
      token: _token,
    );
    final payload = jsonDecode(command.body) as Map<String, dynamic>;
    await _request(
      _client,
      _bridge.uri,
      'POST',
      '/v1/complete',
      token: _token,
      body: {
        'requestId': payload['requestId'],
        'success': false,
        'error': 'Action 0 (unsupported): unsupported action',
      },
    );
    expect(jsonDecode(await execution), {
      'error': 'HTTP 422: Action 0 (unsupported): unsupported action',
    });
  });
}

void _registerClientValidationTest() {
  test('async client rejects malformed requests without a bridge call',
      () async {
    final bridgeClient = FigmaPluginBridgeClient(token: null);
    expect(
      jsonDecode(await bridgeClient.executeActions(
        expectedFileName: ' ',
        actions: [],
      )),
      {'error': 'expectedFileName is required'},
    );
    expect(
      jsonDecode(await bridgeClient.executeActions(
        expectedFileName: 'Design',
        actions: [],
      )),
      {'error': 'actions must contain 1–100 action objects'},
    );
    expect(
      jsonDecode(await bridgeClient.status())['error'],
      contains('FIGMA_PLUGIN_BRIDGE_TOKEN'),
    );
  });
}

void _registerClientTransportTests() {
  test('preserves non-JSON HTTP error bodies', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('invalid JSON');
      request.response.close();
    });
    final bridgeClient = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: 'http://127.0.0.1:${server.port}',
    );
    expect(jsonDecode(await bridgeClient.status()), {
      'error': 'HTTP 400: invalid JSON',
    });
    await server.close(force: true);
  });

  test('reports unreachable and timed-out bridge requests', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final uri = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
    );
    await server.close(force: true);
    final unreachable = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: uri.toString(),
    );
    expect(
      jsonDecode(await unreachable.status())['error'],
      contains('Cannot reach Figma plugin bridge'),
    );

    final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    slowServer.listen((_) {});
    final timed = FigmaPluginBridgeClient(
      token: _token,
      baseUrl: 'http://127.0.0.1:${slowServer.port}',
      timeout: const Duration(milliseconds: 20),
    );
    expect(
      jsonDecode(await timed.status()),
      {'error': 'Figma plugin bridge request timed out'},
    );
    await slowServer.close(force: true);
  });
}

Future<void> _complete(
    String? requestId, String resultKey, Object result) async {
  await _request(
    _client,
    _bridge.uri,
    'POST',
    '/v1/complete',
    token: _token,
    body: {
      'requestId': requestId,
      'success': true,
      resultKey: result,
    },
  );
}

Future<void> _markPluginConnected(
  HttpClient client,
  Uri base,
  String token,
) async {
  final response = await _request(
    client,
    base,
    'GET',
    '/v1/next',
    token: token,
  );
  expect(response.statusCode, HttpStatus.noContent);
}

Future<_Response> _request(
  HttpClient client,
  Uri base,
  String method,
  String path, {
  String? token,
  Map<String, dynamic>? body,
}) async {
  final request = await client.openUrl(method, base.resolve(path));
  if (token != null)
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
  }
  final response = await request.close();
  return _Response(
    response.statusCode,
    await utf8.decoder.bind(response).join(),
  );
}

class _Response {
  const _Response(this.statusCode, this.body);

  final int statusCode;
  final String body;
}

import 'dart:async';
import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:dmtools/src/cli/figma_plugin_bridge_command.dart';
import 'package:test/test.dart';

const _token = '0123456789abcdef0123456789abcdef';

void main() {
  setUpAll(() => PropertyReader.testIsolation = true);
  tearDownAll(() {
    PropertyReader.testIsolation = false;
    PropertyReader.testEnvironment.clear();
  });
  tearDown(PropertyReader.clearOverrides);
  _registerCliDispatchTest();
  _registerInvalidCommandTests();
  _registerOptionsParsingTests();
  _registerHostForwardingTest();
  _registerUnresolvableHostTest();
  _registerNonLoopbackWarningTest();
  _registerLifecycleTest();
}

void _registerCliDispatchTest() {
  test('CLI dispatch validates token and prints command usage', () async {
    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': ''});
    final lines = <String>[];
    final dispatcher = CliDispatcher(
      writer: lines.add,
      propertyReader: PropertyReader(),
      isTty: () => false,
    );
    expect(await dispatcher.dispatch(['figma-plugin-bridge']), 1);
    expect(lines.single, contains('FIGMA_PLUGIN_BRIDGE_TOKEN'));
    lines.clear();
    expect(await dispatcher.dispatch(['figma-plugin-bridge', '--help']), 0);
    expect(lines.first, startsWith('Usage: dmtools figma-plugin-bridge'));
  });
}

void _registerInvalidCommandTests() {
  test('rejects unexpected arguments and reports bind failures', () async {
    final lines = <String>[];
    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: lines.add,
      bindBridge: ({required token, host, port}) async =>
          throw const SocketException('address already in use'),
    );
    expect(await command.run(['extra']), 1);
    expect(lines.first, contains('unknown argument: extra'));

    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': _token});
    lines.clear();
    expect(await command.run([]), 1);
    expect(lines.single, contains('cannot start Figma plugin bridge'));
  });
}

void _registerOptionsParsingTests() {
  test('parses --host/--port with config fallback and validation', () {
    final none = FigmaPluginBridgeOptions.parse([]);
    expect((none.host, none.port, none.error), (null, null, null));

    final fromConfig = FigmaPluginBridgeOptions.parse(
      [],
      bindFromConfig: ' 100.64.0.12 ',
    );
    expect(fromConfig.host, '100.64.0.12');
    expect(fromConfig.port, isNull);

    final explicit = FigmaPluginBridgeOptions.parse([
      '--host',
      '0.0.0.0',
      '--port',
      '0',
    ], bindFromConfig: '127.0.0.1');
    expect(explicit.host, '0.0.0.0');
    expect(explicit.port, 0);

    expect(
      FigmaPluginBridgeOptions.parse(['--host']).error,
      contains('--host requires a value'),
    );
    expect(
      FigmaPluginBridgeOptions.parse(['--port', 'abc']).error,
      contains('--port expects a number'),
    );
    expect(
      FigmaPluginBridgeOptions.parse(['--port', '70000']).error,
      contains('--port expects a number'),
    );
    expect(
      FigmaPluginBridgeOptions.parse(['--host', 'x', 'y']).error,
      contains('unknown argument: y'),
    );
  });
}

void _registerHostForwardingTest() {
  test('forwards host/port to bind (config, then flags)', () async {
    PropertyReader.setOverrides({
      'FIGMA_PLUGIN_BRIDGE_TOKEN': _token,
      'FIGMA_PLUGIN_BRIDGE_BIND': '10.0.0.5',
    });
    final seen = <Map<String, Object?>>[];
    Future<FigmaPluginBridgeServer> failAfterCapture({
      required String token,
      String? host,
      int? port,
    }) async {
      seen.add({'token': token, 'host': host, 'port': port});
      throw const SocketException('stop here');
    }

    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: (_) {},
      bindBridge: failAfterCapture,
    );
    expect(await command.run([]), 1);
    expect(seen.last, {'token': _token, 'host': '10.0.0.5', 'port': null});
    expect(await command.run(['--host', '0.0.0.0', '--port', '0']), 1);
    expect(seen.last, {'token': _token, 'host': '0.0.0.0', 'port': 0});
  });
}

void _registerUnresolvableHostTest() {
  test('reports an unresolvable --host and exits 1', () async {
    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': _token});
    final lines = <String>[];
    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: lines.add,
    );
    expect(
      await command.run(['--host', 'no-such-host.invalid.']),
      1,
    );
    expect(lines.single, contains('cannot start Figma plugin bridge'));
    expect(lines.single, contains('did not resolve'));
  });
}

void _registerNonLoopbackWarningTest() {
  test('warns when bound to a non-loopback address', () async {
    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': _token});
    final lines = <String>[];
    late FigmaPluginBridgeServer bridge;
    final listening = Completer<void>();
    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: (line) {
        lines.add(line);
        if (line.startsWith('Figma plugin bridge listening')) {
          listening.complete();
        }
      },
      bindBridge: ({required token, host, port}) async =>
          bridge = await FigmaPluginBridgeServer.bind(
        token: token,
        host: host,
        port: port ?? 0,
      ),
    );
    final running = command.run(['--host', '0.0.0.0', '--port', '0']);
    await listening.future;
    await bridge.close();
    expect(await running, 0);
    expect(
      lines.any((l) =>
          l.startsWith('Warning: bound to a non-loopback address') &&
          l.contains('FIGMA_PLUGIN_BRIDGE_URL')),
      isTrue,
    );
  });
}

void _registerLifecycleTest() {
  test('runs until the bridge is closed', () async {
    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': _token});
    late FigmaPluginBridgeServer bridge;
    final lines = <String>[];
    final listening = Completer<void>();
    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: (line) {
        lines.add(line);
        if (line.startsWith('Figma plugin bridge listening')) {
          listening.complete();
        }
      },
      bindBridge: ({required token, host, port}) async {
        bridge = await FigmaPluginBridgeServer.bind(
          token: token,
          host: host,
          port: port ?? 0,
        );
        return bridge;
      },
    );
    final running = command.run([]);
    await listening.future;
    await bridge.close();
    expect(await running, 0);
  });
}

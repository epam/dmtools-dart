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
    expect(lines.first, 'Usage: dmtools figma-plugin-bridge');
  });
}

void _registerInvalidCommandTests() {
  test('rejects unexpected arguments and reports bind failures', () async {
    final lines = <String>[];
    final command = FigmaPluginBridgeCommand(
      reader: PropertyReader(),
      writer: lines.add,
      bindBridge: ({required token}) async =>
          throw const SocketException('address already in use'),
    );
    expect(await command.run(['extra']), 1);
    expect(lines.first, contains('accepts no arguments'));

    PropertyReader.setOverrides({'FIGMA_PLUGIN_BRIDGE_TOKEN': _token});
    lines.clear();
    expect(await command.run([]), 1);
    expect(lines.single, contains('cannot start Figma plugin bridge'));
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
      bindBridge: ({required token}) async {
        bridge = await FigmaPluginBridgeServer.bind(token: token, port: 0);
        return bridge;
      },
    );
    final running = command.run([]);
    await listening.future;
    await bridge.close();
    expect(await running, 0);
  });
}

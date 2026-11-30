/// Starts the loopback bridge consumed by the Figma development plugin.
library;

import 'dart:io';

import '../config/property_reader.dart';
import '../config/property_reader_getters.dart';
import '../integrations/figma/figma_plugin_bridge.dart';

/// CLI command for running the local Figma plugin bridge.
class FigmaPluginBridgeCommand {
  /// Creates the command.
  FigmaPluginBridgeCommand({
    PropertyReader? reader,
    void Function(String line)? writer,
    Future<FigmaPluginBridgeServer> Function({required String token})?
        bindBridge,
  })  : _reader = reader ?? PropertyReader(),
        _writer = writer ?? print,
        _bindBridge = bindBridge ?? FigmaPluginBridgeServer.bind;

  final PropertyReader _reader;
  final void Function(String line) _writer;
  final Future<FigmaPluginBridgeServer> Function({required String token})
      _bindBridge;

  /// Starts serving until the process is stopped.
  Future<int> run(List<String> args) async {
    if (args.contains('--help') || args.contains('-h')) {
      _printUsage();
      return 0;
    }
    if (args.isNotEmpty) {
      _writer('Error: figma-plugin-bridge accepts no arguments.');
      _printUsage();
      return 1;
    }
    final token = _reader.getFigmaPluginBridgeToken();
    if (token == null || token.length < 32) {
      _writer(
        'Error: set FIGMA_PLUGIN_BRIDGE_TOKEN to a random value of at least '
        '32 characters in dmtools.env.',
      );
      return 1;
    }
    final FigmaPluginBridgeServer bridge;
    try {
      bridge = await _bindBridge(token: token);
    } on SocketException catch (error) {
      _writer('Error: cannot start Figma plugin bridge: $error');
      return 1;
    }
    _writer('Figma plugin bridge listening on ${bridge.uri}');
    _writer('Keep this process running while editing through Figma.');
    await bridge.done;
    return 0;
  }

  void _printUsage() {
    _writer('Usage: dmtools figma-plugin-bridge');
    _writer('Requires FIGMA_PLUGIN_BRIDGE_TOKEN (32+ characters).');
  }
}

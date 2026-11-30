/// Starts the HTTP bridge consumed by the Figma development plugin.
///
/// `dmtools figma-plugin-bridge [--host <addr>] [--port <n>]`
///
/// Defaults: `--host` = `FIGMA_PLUGIN_BRIDGE_BIND` or `127.0.0.1` (loopback);
/// `--port` = `39518`. Bind to a VPN/LAN address to let a Figma desktop on
/// another machine connect; pair it with `FIGMA_PLUGIN_BRIDGE_URL` on the
/// DMTools side and keep the bridge behind TLS or a tunnel.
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
    Future<FigmaPluginBridgeServer> Function({
      required String token,
      String? host,
      int? port,
    })? bindBridge,
  })  : _reader = reader ?? PropertyReader(),
        _writer = writer ?? print,
        _bindBridge = bindBridge ?? _defaultBind;

  final PropertyReader _reader;
  final void Function(String line) _writer;
  final Future<FigmaPluginBridgeServer> Function({
    required String token,
    String? host,
    int? port,
  }) _bindBridge;

  static Future<FigmaPluginBridgeServer> _defaultBind({
    required String token,
    String? host,
    int? port,
  }) =>
      FigmaPluginBridgeServer.bind(
        token: token,
        host: host,
        port: port ?? figmaPluginBridgePort,
      );

  /// Starts serving until the process is stopped.
  Future<int> run(List<String> args) async {
    if (args.contains('--help') || args.contains('-h')) {
      _printUsage();
      return 0;
    }
    final options = FigmaPluginBridgeOptions.parse(
      args,
      bindFromConfig: _reader.getFigmaPluginBridgeBind(),
    );
    if (options.error != null) {
      _writer('Error: ${options.error}');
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
      bridge = await _bindBridge(
          token: token, host: options.host, port: options.port);
    } on SocketException catch (error) {
      _writer('Error: cannot start Figma plugin bridge: $error');
      return 1;
    } on ArgumentError catch (error) {
      _writer('Error: cannot start Figma plugin bridge: $error');
      return 1;
    }
    _reportListening(bridge);
    await bridge.done;
    return 0;
  }

  /// Prints the listening line and a warning for non-loopback binds.
  void _reportListening(FigmaPluginBridgeServer bridge) {
    _writer('Figma plugin bridge listening on ${bridge.uri}');
    if (bridge.bindAddress.address != InternetAddress.loopbackIPv4.address) {
      _writer(
        'Warning: bound to a non-loopback address. Keep it on a trusted '
        'network (VPN/TLS tunnel) and set FIGMA_PLUGIN_BRIDGE_URL on the '
        'DMTools side to ${bridge.uri}.',
      );
    }
    _writer('Keep this process running while editing through Figma.');
  }

  void _printUsage() {
    _writer('Usage: dmtools figma-plugin-bridge [--host <addr>] [--port <n>]');
    _writer(
      '  --host  address to listen on (default: FIGMA_PLUGIN_BRIDGE_BIND '
      'or 127.0.0.1)',
    );
    _writer('  --port  port to listen on (default: $figmaPluginBridgePort)');
    _writer('Requires FIGMA_PLUGIN_BRIDGE_TOKEN (32+ characters).');
  }
}

/// Parsed `figma-plugin-bridge` arguments.
class FigmaPluginBridgeOptions {
  const FigmaPluginBridgeOptions({this.host, this.port, this.error});

  /// Bind host: `--host`, else [bindFromConfig], else null (server default).
  final String? host;

  /// Bind port: `--port`, else null (server default).
  final int? port;

  /// First usage error, or null when the arguments are valid.
  final String? error;

  /// Parses [args]; [bindFromConfig] is the `FIGMA_PLUGIN_BRIDGE_BIND` value.
  factory FigmaPluginBridgeOptions.parse(
    List<String> args, {
    String? bindFromConfig,
  }) {
    String? host = (bindFromConfig ?? '').trim();
    if (host.isEmpty) host = null;
    int? port;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--host' || arg == '--port') {
        if (i + 1 >= args.length) {
          return FigmaPluginBridgeOptions(error: '$arg requires a value');
        }
        final value = args[++i];
        if (arg == '--host') {
          host = value.trim().isEmpty ? null : value.trim();
        } else {
          port = int.tryParse(value);
          if (port == null || port < 0 || port > 65535) {
            return FigmaPluginBridgeOptions(
              error: '--port expects a number between 0 and 65535',
            );
          }
        }
        continue;
      }
      return FigmaPluginBridgeOptions(error: 'unknown argument: $arg');
    }
    return FigmaPluginBridgeOptions(host: host, port: port);
  }
}

/// Figma plugin bridge configuration property names.
///
/// Kept out of `property_names.dart` only because that file sits at the
/// `crap4dart` loc gate limit; semantically these belong to the same
/// "every configuration name" family and are read through [PropertyReader].
library;

/// `FIGMA_PLUGIN_BRIDGE_BIND`: address the bridge server listens on.
/// Default loopback; set to a VPN/Tailscale or LAN address so a Figma desktop
/// on another machine can reach the bridge (`dmtools figma-plugin-bridge
/// --host`).
const String figmaPluginBridgeBindProperty = 'FIGMA_PLUGIN_BRIDGE_BIND';

/// `FIGMA_PLUGIN_BRIDGE_URL`: base URL DMTools clients use to reach the
/// bridge. Default `http://127.0.0.1:39518`; set on a remote runner to the
/// address the bridge is bound to (keep it behind TLS or a tunnel).
const String figmaPluginBridgeUrlProperty = 'FIGMA_PLUGIN_BRIDGE_URL';

/// Both names, for the JS `env_get` allowlist and parity checks.
const List<String> figmaPluginBridgeProperties = [
  figmaPluginBridgeBindProperty,
  figmaPluginBridgeUrlProperty,
];

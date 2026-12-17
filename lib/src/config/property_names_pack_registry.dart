/// Agent Pack Registry (`DMTOOLS_PACK_REGISTRY*`) configuration property names.
///
/// Kept in a companion file so `property_names.dart` stays within the
/// `crap4dart` 800-line `loc` gate; included in `PropertyNames.all` so
/// `JsEnvPolicy.defaultAllowed` and `PropertyReader` stay in 1:1 parity with
/// Java `PropertyReader`.
library;

/// `DMTOOLS_PACK_REGISTRY`: base URL (or `github://<owner>/<repo>[@<tag>]`) of
/// the agent pack registry.
const String dmtoolsPackRegistryProperty = 'DMTOOLS_PACK_REGISTRY';

/// `DMTOOLS_PACK_REGISTRY_TOKEN`: auth token for private agent pack registries.
const String dmtoolsPackRegistryTokenProperty = 'DMTOOLS_PACK_REGISTRY_TOKEN';

/// `DMTOOLS_PACK_REGISTRY_AUTH_SCHEME`: `Authorization` header scheme for
/// `DMTOOLS_PACK_REGISTRY_TOKEN` (default `Bearer`; `none`/`raw` sends token
/// verbatim).
const String dmtoolsPackRegistryAuthSchemeProperty =
    'DMTOOLS_PACK_REGISTRY_AUTH_SCHEME';

/// `DMTOOLS_PACK_REGISTRY_HEADERS`: custom HTTP headers for the pack registry
/// (JSON object `{"Header":"Value"}` or newline/semicolon `Header: Value` list).
const String dmtoolsPackRegistryHeadersProperty =
    'DMTOOLS_PACK_REGISTRY_HEADERS';

/// `GITHUB_TOKEN`: GitHub Actions standard token (fallback for GitHub pack
/// registries alongside `SOURCE_GITHUB_TOKEN` and `GH_TOKEN`).
const String githubTokenEnvProperty = 'GITHUB_TOKEN';

/// All pack-registry property names for `PropertyNames.all`.
const List<String> packRegistryProperties = [
  dmtoolsPackRegistryProperty,
  dmtoolsPackRegistryTokenProperty,
  dmtoolsPackRegistryAuthSchemeProperty,
  dmtoolsPackRegistryHeadersProperty,
  githubTokenEnvProperty,
];

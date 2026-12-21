/// Global user-level `.env` fallback loader (`~/.dmtools/dmtools.env` and
/// `~/.dmtools/env`), mirroring Java `PropertyReader.loadGlobalEnvVariables`.
///
/// Precedence contract:
/// - Project-local `dmtools.env` and OS environment variables ALWAYS take
///   precedence over global defaults.
/// - Between the two global filenames, `~/.dmtools/dmtools.env` takes
///   precedence over `~/.dmtools/env` when both exist.
/// - Setting `DMTOOLS_INSTALL_DIR` redirects `~/.dmtools` to that directory.
library;

import 'dart:io';

import 'env_file_parser.dart';

/// Resolves the global DMTools configuration directory from [env].
///
/// Checks `DMTOOLS_INSTALL_DIR` first; otherwise joins `HOME` (or
/// `USERPROFILE` on Windows) with `.dmtools`. Returns `null` when neither
/// variable is set, or under [testIsolation] unless `DMTOOLS_INSTALL_DIR`
/// was explicitly supplied in [env] (keeps L1 tests hermetic against a
/// developer's real `~/.dmtools`).
String? resolveGlobalDmtoolsDir({
  required Map<String, String> env,
  required bool testIsolation,
}) {
  final custom = env['DMTOOLS_INSTALL_DIR']?.trim();
  if (custom != null && custom.isNotEmpty) {
    return custom;
  }
  if (testIsolation) {
    return null;
  }
  final home = (env['HOME'] ?? env['USERPROFILE'])?.trim();
  if (home == null || home.isEmpty) {
    return null;
  }
  return '$home/.dmtools';
}

/// Loads global user-level properties from `<globalDir>/env` and
/// `<globalDir>/dmtools.env`, with `dmtools.env` overriding `env` on
/// duplicate keys.
Map<String, String> loadGlobalEnvFiles({
  Map<String, String>? env,
  bool testIsolation = false,
}) {
  final effectiveEnv = env ?? Platform.environment;
  final globalDir = resolveGlobalDmtoolsDir(
    env: effectiveEnv,
    testIsolation: testIsolation,
  );
  if (globalDir == null) {
    return const <String, String>{};
  }
  final merged = <String, String>{};
  for (final name in const ['env', 'dmtools.env']) {
    final path = '$globalDir/$name';
    if (FileStat.statSync(path).type != FileSystemEntityType.file) {
      continue;
    }
    try {
      merged.addAll(parseEnvFile(path));
    } catch (e) {
      stderr.writeln('PropertyReader: failed to read $path, continuing: $e');
    }
  }
  return merged;
}

/// Seeds keys from [globalEnv] into [targetEnv] ONLY when the key is absent
/// or empty in [targetEnv], preserving OS environment precedence.
void seedGlobalEnvDefaults(
  Map<String, String> targetEnv,
  Map<String, String> globalEnv,
) {
  for (final entry in globalEnv.entries) {
    final existing = targetEnv[entry.key];
    if (existing == null || existing.isEmpty) {
      targetEnv[entry.key] = entry.value;
    }
  }
}

/// Copies `Platform.environment` and seeds `~/.dmtools/{env,dmtools.env}`
/// defaults for keys absent or empty in the OS environment, respecting
/// [testIsolation] and [isolatedEnv].
Map<String, String> platformEnvironmentWithGlobalDefaults({
  required bool testIsolation,
  required Map<String, String> isolatedEnv,
}) {
  final baseEnv = Map<String, String>.from(Platform.environment);
  seedGlobalEnvDefaults(
    baseEnv,
    loadGlobalEnvFiles(
      env: testIsolation ? isolatedEnv : Platform.environment,
      testIsolation: testIsolation,
    ),
  );
  return baseEnv;
}

/// Resolves [key] across [env] first (returning any non-empty value), else
/// non-empty [globalEnv] fallback, else [env]'s raw entry if present.
String? resolveEnvOrGlobalValue(
  String key,
  Map<String, String> env,
  Map<String, String> globalEnv,
) {
  final osValue = env[key];
  if (osValue != null && osValue.isNotEmpty) {
    return osValue;
  }
  final globalValue = globalEnv[key];
  if (globalValue != null && globalValue.isNotEmpty) {
    return globalValue;
  }
  return env[key];
}

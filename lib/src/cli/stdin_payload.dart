import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Reads a JSON payload piped or heredoc'd into the CLI and forwards it as
/// `--stdin-data`, so the documented form keeps working:
///
/// ```sh
/// dmtools figma_execute_actions <<EOF
/// { "expectedFileName": "Design", "actions": [...] }
/// EOF
/// ```
///
/// The Java launcher (`dmtools.sh`, "Check if STDIN has data") has always done
/// this; the Dart launcher used to (`stdin.transform(utf8.decoder)`), then
/// dropped it together with the "Dart-only deviations" in the Java-exact
/// argument-parsing pass — which silently broke every agent prompt that feeds
/// a tool through a heredoc. The dispatcher already merges `--stdin-data` like
/// `--data`, so this only restores the plumbing in front of it.
///
/// Mirrors the Java wrapper exactly: when stdin is not a terminal, read it;
/// when non-empty, append `--stdin-data <payload>` to the argument list.
/// Nothing is read on a TTY, so interactive use never blocks.
Future<List<String>> stdinPayloadArgs({
  required bool stdinIsTerminal,
  required Future<String> Function() readStdin,
}) async {
  if (stdinIsTerminal) return const [];
  final payload = (await readStdin()).trim();
  if (payload.isEmpty) return const [];
  return ['--stdin-data', payload];
}

/// Convenience for the entry point: reads [Stdin] when it is piped.
Future<List<String>> readStdinPayloadArgs() => stdinPayloadArgs(
      stdinIsTerminal: stdin.hasTerminal,
      readStdin: () => stdin.transform(utf8.decoder).join(),
    );

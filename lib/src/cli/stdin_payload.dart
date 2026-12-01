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
/// The Java launcher (`dmtools.sh`, "Check if STDIN has data") forwards stdin
/// only for direct tool invocations. The caller must gate this on the
/// dispatcher's direct-tool path; a TTY is never read.
Future<List<String>> stdinPayloadArgs({
  required bool stdinIsTerminal,
  required Future<String> Function() readStdin,
}) async {
  if (stdinIsTerminal) return const [];
  final payload = (await readStdin()).trim();
  if (payload.isEmpty) return const [];
  return ['--stdin-data', payload];
}

/// Inserts stdin arguments immediately after the tool name, before explicit
/// `--data` and named arguments so those command-line values take precedence.
List<String> insertStdinPayloadArgs(
  List<String> args,
  List<String> stdinArgs, {
  required int commandIndex,
}) {
  if (stdinArgs.isEmpty) return args;
  return [
    ...args.take(commandIndex + 1),
    ...stdinArgs,
    ...args.skip(commandIndex + 1),
  ];
}

/// Convenience for the entry point: reads [Stdin] when it is piped.
Future<List<String>> readStdinPayloadArgs() => stdinPayloadArgs(
      stdinIsTerminal: stdin.hasTerminal,
      readStdin: () => stdin.transform(utf8.decoder).join(),
    );

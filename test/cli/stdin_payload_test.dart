import 'dart:convert';
import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:test/test.dart';

/// The Java launcher forwards a heredoc/pipe payload as `--stdin-data`; the
/// Dart launcher must keep doing so, or every agent prompt of the form
/// `dmtools tool <<EOF {json} EOF` fails with "required parameter is missing".
void main() {
  _stdinPayloadArgsTests();
  _dispatcherClassificationTests();
  _directToolEndToEndTests();
  _nonToolStdinEndToEndTests();
  _openPipeDoesNotBlockTest();
}

void _stdinPayloadArgsTests() {
  group('stdinPayloadArgs', () {
    test('does not touch a terminal stdin', () async {
      var read = false;
      final args = await stdinPayloadArgs(
        stdinIsTerminal: true,
        readStdin: () async {
          read = true;
          return '{"k":"v"}';
        },
      );
      expect(args, isEmpty);
      expect(read, isFalse, reason: 'a TTY must never be read');
    });

    test('forwards a piped JSON payload as --stdin-data', () async {
      final args = await stdinPayloadArgs(
        stdinIsTerminal: false,
        readStdin: () async => '{"expectedFileName":"Design"}\n',
      );
      expect(args, ['--stdin-data', '{"expectedFileName":"Design"}']);
    });

    test('ignores an empty or whitespace-only payload', () async {
      for (final payload in ['', '\n', '  \n\t\n']) {
        final args = await stdinPayloadArgs(
          stdinIsTerminal: false,
          readStdin: () async => payload,
        );
        expect(args, isEmpty, reason: 'payload: ${jsonEncode(payload)}');
      }
    });
  });
}

void _dispatcherClassificationTests() {
  group('direct tool invocation detection', () {
    final dispatcher = CliDispatcher();

    test('built-in commands do not consume piped stdin', () {
      for (final command in [
        '--version',
        '--help',
        'help',
        '--list-jobs',
        'doctor',
        'figma-plugin-bridge',
        'run',
        'compile',
        'upgrade',
        'update',
        'mcp',
        'list',
        'interactive',
        'i',
      ]) {
        expect(
          dispatcher.directToolInvocationIndex([command]),
          isNull,
          reason: command,
        );
      }
    });

    test('direct tool detection skips leading verbosity flags', () {
      expect(
        dispatcher.directToolInvocationIndex(
          ['--debug', '--quiet', 'file_read', '--path', 'note.txt'],
        ),
        2,
      );
    });
  });
}

void _directToolEndToEndTests() {
  group('dmtools <tool> <<EOF (end to end)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('dmtools_stdin_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('a heredoc payload reaches the tool like --data does', () async {
      final file = File('${tmp.path}/note.txt')
        ..writeAsStringSync('stdin payload content');
      final process = await _startCli(['file_read']);
      process.stdin.writeln(jsonEncode({'path': file.path}));
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();
      final code = await process.exitCode;
      expect(code, 0, reason: output);
      expect(output, contains('stdin payload content'));
    });

    test('explicit --data takes precedence over the piped payload', () async {
      final stdinFile = File('${tmp.path}/stdin.txt')
        ..writeAsStringSync('stdin content');
      final dataFile = File('${tmp.path}/data.txt')
        ..writeAsStringSync('explicit data content');
      final process = await _startCli([
        'file_read',
        '--data',
        jsonEncode({'path': dataFile.path}),
      ]);
      process.stdin.writeln(jsonEncode({'path': stdinFile.path}));
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();

      expect(await process.exitCode, 0, reason: output);
      expect(output, contains('explicit data content'));
      expect(output, isNot(contains('stdin content')));
    });

    test(
      'no payload on a closed empty stdin leaves the tool untouched',
      () async {
        // A closed-but-empty pipe must not inject `--stdin-data` (an empty
        // payload would otherwise shadow a named argument).
        final file = File('${tmp.path}/note.txt')
          ..writeAsStringSync('named args');
        final process = await _startCli(['file_read', '--path', file.path]);
        await process.stdin.close();
        final output = await process.stdout.transform(utf8.decoder).join();
        expect(await process.exitCode, 0, reason: output);
        expect(output, contains('named args'));
      },
    );
  });
}

void _nonToolStdinEndToEndTests() {
  group('built-in commands leave piped stdin untouched', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('dmtools_stdin_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('run does not turn piped JSON into a jobParam', () async {
      final script = File('${tmp.path}/params.js')
        ..writeAsStringSync(
          'function action(params) { return params.jobParams; }',
        );
      final process = await _startCli(['run', script.path]);
      process.stdin.writeln('{"v":1}');
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();

      expect(await process.exitCode, 0, reason: output);
      expect(jsonDecode(output.trim()), isEmpty);
    });

    test('upgrade ignores piped JSON instead of parsing it as a version',
        () async {
      final process = await _startCli(
        ['upgrade'],
        environment: {
          ...Platform.environment,
          'DMTOOLS_UPGRADE_DRY_RUN': 'true',
        },
      );
      process.stdin.writeln('{"v":1}');
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();

      expect(await process.exitCode, 0, reason: output);
      expect(output, contains('Dry run:'));
      expect(output, isNot(contains('Invalid version')));
    });
  });
}

void _openPipeDoesNotBlockTest() {
  test('built-in commands return without waiting for stdin EOF', () async {
    final process = await _startCli(['--version']);
    // `dart run` compiles first; a loaded CI shard needs far more than 5s.
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    await process.stdin.close();
    final output = await process.stdout.transform(utf8.decoder).join();

    expect(exitCode, 0, reason: output);
    expect(output, contains('DMTools'));
  }, timeout: const Timeout(Duration(seconds: 90)));
}

Future<Process> _startCli(
  List<String> args, {
  Map<String, String>? environment,
}) =>
    Process.start(
      Platform.resolvedExecutable,
      ['run', 'bin/dmtools.dart', ...args],
      workingDirectory: Directory.current.path,
      environment: environment,
    );

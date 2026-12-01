import 'dart:convert';
import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:test/test.dart';

/// The Java launcher forwards a heredoc/pipe payload as `--stdin-data`; the
/// Dart launcher must keep doing so, or every agent prompt of the form
/// `dmtools tool <<EOF {json} EOF` fails with "required parameter is missing".
void main() {
  _stdinPayloadArgsTests();
  _heredocEndToEndTests();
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

void _heredocEndToEndTests() {
  group('dmtools <tool> <<EOF (end to end)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('dmtools_stdin_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('a heredoc payload reaches the tool like --data does', () async {
      final file = File('${tmp.path}/note.txt')
        ..writeAsStringSync('stdin payload content');
      final process = await Process.start(
          Platform.resolvedExecutable,
          [
            'run',
            'bin/dmtools.dart',
            'file_read',
          ],
          workingDirectory: Directory.current.path);
      process.stdin.writeln(jsonEncode({'path': file.path}));
      await process.stdin.close();
      final output = await process.stdout.transform(utf8.decoder).join();
      final code = await process.exitCode;
      expect(code, 0, reason: output);
      expect(output, contains('stdin payload content'));
    });

    test(
      'no payload on a closed empty stdin leaves the tool untouched',
      () async {
        // A closed-but-empty pipe must not inject `--stdin-data` (an empty
        // payload would otherwise shadow a named argument).
        final file = File('${tmp.path}/note.txt')
          ..writeAsStringSync('named args');
        final process = await Process.start(
            Platform.resolvedExecutable,
            [
              'run',
              'bin/dmtools.dart',
              'file_read',
              '--path',
              file.path,
            ],
            workingDirectory: Directory.current.path);
        await process.stdin.close();
        final output = await process.stdout.transform(utf8.decoder).join();
        expect(await process.exitCode, 0, reason: output);
        expect(output, contains('named args'));
      },
    );
  });
}

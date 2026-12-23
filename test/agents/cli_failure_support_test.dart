import 'dart:convert';
import 'dart:io';

import 'package:dmtools/dmtools.dart';
import 'package:test/test.dart';

late Directory _tmpDir;

const _sampleTicket = <String, dynamic>{
  'key': 'PROJ-9',
  'fields': {'summary': 'Sample ticket', 'description': 'Details'},
};

void main() {
  setUp(() {
    _tmpDir = Directory.systemTemp.createTempSync('cli_failure_support_');
    PropertyReader.testIsolation = true;
    PropertyReader.testEnvironment.clear();
  });

  tearDown(() {
    PropertyReader.clearOverrides();
    PropertyReader.testIsolation = false;
    PropertyReader.testEnvironment.clear();
    if (_tmpDir.existsSync()) {
      _tmpDir.deleteSync(recursive: true);
    }
  });

  _testPostJsCliOutcomeBindings();
  _testUnhandledCliFailureInTeammate();
  _testHandledByPostJsAction();
  _testPreparedSingleTicketFailure();
}

void _testPostJsCliOutcomeBindings() {
  group('CliAgent postJSAction CLI outcome bindings', () {
    test('binds currentCliHasFatalError and currentCliErrorMessage into JS',
        () async {
      final outJson = File('${_tmpDir.path}/captured.json');
      final postJs = File('${_tmpDir.path}/post.js')
        ..writeAsStringSync(
          'function action(params) {\n'
          '  file_write({path: "${outJson.path}", content: JSON.stringify({\n'
          '    fatal: params.currentCliHasFatalError,\n'
          '    msg: params.currentCliErrorMessage\n'
          '  })});\n'
          '}\n',
        );
      final agent = CliAgent(
        params: CliAgentParams()
          ..cliCommands = ['echo "boom: missing binary" >&2 && exit 127']
          ..postJSAction = postJs.path
          ..cleanupInputFolder = false,
        workingDirectory: _tmpDir.path,
      );
      await agent.run();
      final captured =
          jsonDecode(outJson.readAsStringSync()) as Map<String, dynamic>;
      expect(captured['fatal'], isTrue);
      expect(captured['msg'] as String, contains('boom: missing binary'));
    });

    test('binds currentCliHasFatalError=false on clean CLI exit', () async {
      final outJson = File('${_tmpDir.path}/clean.json');
      final postJs = File('${_tmpDir.path}/post_ok.js')
        ..writeAsStringSync(
          'function action(params) {\n'
          '  file_write({path: "${outJson.path}", content: JSON.stringify({\n'
          '    fatal: params.currentCliHasFatalError,\n'
          '    msg: params.currentCliErrorMessage || null\n'
          '  })});\n'
          '}\n',
        );
      final agent = CliAgent(
        params: CliAgentParams()
          ..cliCommands = ['echo ok']
          ..postJSAction = postJs.path
          ..cleanupInputFolder = false,
        workingDirectory: _tmpDir.path,
      );
      await agent.run();
      final captured =
          jsonDecode(outJson.readAsStringSync()) as Map<String, dynamic>;
      expect(captured['fatal'], isFalse);
      expect(captured['msg'], isNull);
    });
  });
}

void _testUnhandledCliFailureInTeammate() {
  group('TeammateJob unhandled CLI failure reporting', () {
    test(
        'posts failure comment instead of completion, applies opt-in errorLabel, and fails job',
        () async {
      final comments = <String>[];
      final labels = <String>[];
      final job = TeammateJob(
        params: {
          'inputJql': 'key in (PROJ-9)',
          'cliCommands': ['echo "missing cursor-agent" >&2 && exit 127'],
          'outputType': 'none',
          'alwaysPostComments': true,
          'initiator': 'acc-42',
          'ciRunUrl': 'https://ci.example/runs/99',
          'errorLabel': 'custom_cli_error',
        },
        workingDirectory: _tmpDir.path,
        ticketSource: (_) async => [_sampleTicket],
        commentPoster: (_, body) async => comments.add(body),
        labelAdder: (_, label) async => labels.add(label),
      );
      final result = await job.run();
      expect(result['success'], isFalse);
      expect(result['error'], contains('PROJ-9'));
      expect(
        comments.any((c) =>
            c.contains('❌ Teammate run failed') &&
            c.contains('Exit code: 127') &&
            c.contains('[~accountid:acc-42]')),
        isTrue,
      );
      expect(
        comments.any((c) => c.contains('✅ Teammate run completed')),
        isFalse,
      );
      expect(labels, ['custom_cli_error']);
    });

    test('does not apply any label when errorLabel is omitted', () async {
      final labels = <String>[];
      final job = TeammateJob(
        params: {
          'inputJql': 'key in (PROJ-9)',
          'cliCommands': ['exit 2'],
          'outputType': 'none',
        },
        workingDirectory: _tmpDir.path,
        ticketSource: (_) async => [_sampleTicket],
        labelAdder: (_, label) async => labels.add(label),
      );
      final result = await job.run();
      expect(result['success'], isFalse);
      expect(labels, isEmpty);
    });
  });
}

void _testHandledByPostJsAction() {
  group('TeammateJob preserves postJSAction recovery on CLI failure', () {
    test(
        'does not fail job or post duplicate failure comment when postJSAction runs without throwing',
        () async {
      final comments = <String>[];
      final postJs = File('${_tmpDir.path}/recover.js')
        ..writeAsStringSync('function action(params) { return "parked"; }\n');
      final job = TeammateJob(
        params: {
          'inputJql': 'key in (PROJ-9)',
          'cliCommands': ['exit 75'],
          'outputType': 'none',
          'alwaysPostComments': true,
          'initiator': 'acc-42',
          'ciRunUrl': 'https://ci.example/runs/100',
          'postJSAction': postJs.path,
        },
        workingDirectory: _tmpDir.path,
        ticketSource: (_) async => [_sampleTicket],
        commentPoster: (_, body) async => comments.add(body),
      );
      final result = await job.run();
      expect(result['success'], isTrue);
      expect(
        comments.any((c) => c.contains('❌ Teammate run failed')),
        isFalse,
      );
      expect(
        comments.any((c) => c.contains('✅ Teammate run completed')),
        isFalse,
      );
    });
  });
}

void _testPreparedSingleTicketFailure() {
  group('TeammateJob prepared input/ticket.md unhandled CLI failure', () {
    test('fails _runSingle when CLI exits non-zero without postJSAction',
        () async {
      Directory('${_tmpDir.path}/input').createSync(recursive: true);
      File('${_tmpDir.path}/input/ticket.md')
          .writeAsStringSync('Title\nBody text');
      final job = TeammateJob(
        params: {
          'cliCommands': ['exit 127'],
          'outputType': 'none',
        },
        workingDirectory: _tmpDir.path,
      );
      final result = await job.run();
      expect(result['success'], isFalse);
      expect(result['error'], contains('CLI step failed'));
    });
  });
}

/// JS context builder & CLI failure reporting helpers shared by [CliAgent]
/// and [TeammateJob] (Java `Teammate.java` parity).
library;

import 'cli_agent_params.dart';
import 'cli_execution_helper.dart';

/// Builds the `params.jobParams` map injected into JS actions.
Map<String, dynamic> buildCliAgentJobParams({
  required CliAgentParams params,
  String? response,
  String? inputFolderPath,
}) {
  return {
    'cliCommands': params.cliCommands,
    if (params.cliPrompt != null) 'cliPrompt': params.cliPrompt,
    if (params.contextId.isNotEmpty) 'contextId': params.contextId,
    if (params.customParams != null) 'customParams': params.customParams,
    if (params.metadata != null) 'metadata': params.metadata,
    if (params.initiator != null) 'initiator': params.initiator,
    if (params.outputType != null) 'outputType': params.outputType,
    if (response != null) 'response': response,
    if (inputFolderPath != null) 'inputFolderPath': inputFolderPath,
  };
}

/// Builds the top-level JS globals and `params` bindings for a JS action,
/// including `currentCliHasFatalError` and `currentCliErrorMessage` when
/// [includeCliOutcome] is true (`postJSAction` — Java `Teammate.java` parity).
Map<String, dynamic> buildCliAgentExtraGlobals({
  required CliAgentParams params,
  required String workDir,
  String? response,
  String? inputFolderPath,
  CliExecutionResult? cliResult,
  bool includeCliOutcome = false,
}) {
  return {
    if (response != null) 'response': response,
    if (inputFolderPath != null) 'inputFolderPath': inputFolderPath,
    'workingDirectory': workDir,
    if (params.customParams != null) 'customParams': params.customParams,
    if (includeCliOutcome)
      'currentCliHasFatalError': cliResult?.hasFatalError ?? false,
    if (includeCliOutcome)
      'currentCliErrorMessage': cliResult?.lastErrorMessage,
  };
}

/// Builds the result map returned by [CliAgent.run], attaching unhandled CLI
/// failure metadata so [TeammateJob] can report and fail when no `postJSAction`
/// ran to handle a fatal CLI crash.
Map<String, dynamic> buildCliAgentRunResult({
  required String contextId,
  required String? response,
  required bool preCliSetupThrew,
  required bool postJsRan,
  CliExecutionResult? cliResult,
}) {
  final hasFatal = cliResult?.hasFatalError ?? false;
  return {
    'success': true,
    'contextId': contextId,
    'response': response,
    if (preCliSetupThrew) 'unexpectedSetupFailure': true,
    if (hasFatal) 'cliHasFatalError': true,
    if (hasFatal && !postJsRan) 'cliFailedUnhandled': true,
    if (cliResult?.lastExitCode != null) 'cliExitCode': cliResult!.lastExitCode,
    if (cliResult?.lastErrorMessage != null)
      'cliErrorMessage': cliResult!.lastErrorMessage,
  };
}

/// Builds the tracker comment posted by [TeammateJob] when a CLI step fails
/// with a non-zero exit and no `postJSAction` ran to handle it.
String buildTeammateCliFailureComment({
  String? taggedInitiator,
  required List<String> cliCommands,
  int? exitCode,
  String? errorMessage,
  String? detail,
  String? ciRunUrl,
}) {
  final header = _nonEmpty(taggedInitiator) != null
      ? '$taggedInitiator, \n\n❌ Teammate run failed: CLI step did not succeed.'
      : '❌ Teammate run failed: CLI step did not succeed.';
  final reason = _nonEmpty(errorMessage) ?? _nonEmpty(detail);
  final runUrl = _nonEmpty(ciRunUrl);
  final lines = <String>[
    header,
    if (cliCommands.isNotEmpty)
      'Command: ${_truncate(cliCommands.join(' && '), 300)}',
    if (exitCode != null) 'Exit code: $exitCode',
    if (reason != null) 'Reason: ${_truncate(reason, 1000)}',
    if (runUrl != null) 'CI Run: $runUrl',
  ];
  return lines.join('\n');
}

String? _nonEmpty(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

String _truncate(String value, int max) =>
    value.length <= max ? value : '${value.substring(0, max)}…';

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
  final sb = StringBuffer();
  if (taggedInitiator != null && taggedInitiator.isNotEmpty) {
    sb.write('$taggedInitiator, \n\n');
  }
  sb.write('❌ Teammate run failed: CLI step did not succeed.');
  if (cliCommands.isNotEmpty) {
    sb.write('\nCommand: ${_truncate(cliCommands.join(' && '), 300)}');
  }
  if (exitCode != null) {
    sb.write('\nExit code: $exitCode');
  }
  final reason = (errorMessage != null && errorMessage.trim().isNotEmpty)
      ? errorMessage
      : detail;
  if (reason != null && reason.trim().isNotEmpty) {
    sb.write('\nReason: ${_truncate(reason.trim(), 1000)}');
  }
  if (ciRunUrl != null && ciRunUrl.trim().isNotEmpty) {
    sb.write('\nCI Run: ${ciRunUrl.trim()}');
  }
  return sb.toString();
}

String _truncate(String value, int max) =>
    value.length <= max ? value : '${value.substring(0, max)}…';

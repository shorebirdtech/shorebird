// cspell:words symbolicated

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_api_client.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_formatting.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_models.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

const _jsonExample = 'shorebird crashes view 42 --app-id <id> --json';

/// {@template crashes_view_command}
/// `shorebird crashes view <group-id>`
/// Displays a crash group's symbolicated stack trace and recent events.
/// {@endtemplate}
class CrashesViewCommand extends ShorebirdCommand with AppScopedCommand {
  /// {@macro crashes_view_command}
  CrashesViewCommand() {
    addAppScopeOptions();
    argParser.addOption(
      'events-limit',
      help: 'Maximum recent crash events to include, 1 to 100.',
    );
  }

  @override
  String get name => 'view';

  @override
  bool get usesPinnedFlutter => false;

  @override
  bool get takesPositionalArguments => true;

  @override
  String get invocation => 'shorebird crashes view <group-id>';

  @override
  String get description =>
      'Show symbolicated stack traces and recent events for a crash group.\n\n'
      '${ShorebirdCommand.jsonHint(_jsonExample)}';

  @override
  Future<int> run() async {
    if (results.rest.length != 1) {
      return reportError(
        message: 'Expected a single crash group ID.',
        hint: 'Usage: shorebird crashes view <group-id>',
      );
    }

    final rawGroupId = results.rest.first;
    final groupId = int.tryParse(rawGroupId);
    if (groupId == null || groupId < 1) {
      return reportError(
        message:
            'Invalid crash group ID "$rawGroupId". '
            'Expected a positive integer.',
      );
    }

    final rawEventsLimit = results['events-limit'] as String?;
    final eventsLimit = rawEventsLimit == null
        ? null
        : int.tryParse(rawEventsLimit);
    if (rawEventsLimit != null &&
        (eventsLimit == null || eventsLimit < 1 || eventsLimit > 100)) {
      return reportError(
        message:
            '--events-limit must be an integer 1 to 100 '
            '(got "$rawEventsLimit").',
      );
    }

    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    late final CrashGroupDetail detail;
    try {
      detail = await crashApiClient.getGroup(
        appId: appId,
        groupId: groupId,
        eventsLimit: eventsLimit,
      );
    } on CodePushException catch (error) {
      return reportApiError(
        error,
        message: 'Failed to fetch crash group $groupId.',
      );
    }

    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': appId,
        ...detail.toJson(),
      });
      return ExitCode.success.code;
    }

    final group = detail.group;
    logger
      ..info('Group #${group.id}: ${lightCyan.wrap(group.title)}')
      ..info(
        'Release: ${group.releaseVersion} (id: ${group.releaseId})  '
        'Platform: ${group.platform}  '
        'Patch: ${formatPatchLabel(group.patchNumber)}',
      )
      ..info(
        'Events: ${group.eventCount}  '
        'First seen: ${formatCrashTimestamp(group.firstSeenAt)}  '
        'Last seen: ${formatCrashTimestamp(group.lastSeenAt)}',
      )
      ..info('Signature: ${group.signature}');

    if (group.frames.isNotEmpty) {
      logger.info('Stack trace:');
      for (var i = 0; i < group.frames.length; i++) {
        logger.info(formatStackFrame(i, group.frames[i]));
      }
    }

    if (detail.recentEvents.isEmpty) {
      logger.info('No recent events.');
      return ExitCode.success.code;
    }

    logger.info('Recent events (${detail.recentEvents.length}):');
    for (final event in detail.recentEvents) {
      final details = <String>[
        formatCrashTimestamp(event.occurredAt),
        event.arch,
        formatPatchLabel(event.patchNumber),
        if (event.signal case final signal?)
          'signal: ${formatPosixSignal(signal, platform: event.platform)}',
        if (event.exceptionClassId case final classId?)
          'exception_class_id: $classId',
      ].join('  ');
      logger.info('Event #${event.id}  $details');
      final frames =
          event.symbolicatedFrames != null &&
              event.symbolicatedFrames!.isNotEmpty
          ? event.symbolicatedFrames!
          : event.rawFrames;
      for (var i = 0; i < frames.length; i++) {
        logger.info(formatStackFrame(i, frames[i]));
      }
    }

    return ExitCode.success.code;
  }
}

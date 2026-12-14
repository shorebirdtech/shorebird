// cspell:words symbolicated

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_api_client.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_formatting.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_models.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

const _jsonExample = 'shorebird crashes list --app-id <id> --json';
const _previewFrameLimit = 3;

/// {@template crashes_list_command}
/// `shorebird crashes list`
/// Lists crash groups and summary metrics for an app.
/// {@endtemplate}
class CrashesListCommand extends ShorebirdCommand with AppScopedCommand {
  /// {@macro crashes_list_command}
  CrashesListCommand() {
    addAppScopeOptions();
    argParser
      ..addOption(
        'platform',
        allowed: ReleasePlatform.values.map((p) => p.value),
        help: 'Filter crashes to the specified platform.',
      )
      ..addOption(
        'release-id',
        help: 'Filter crashes to a specific release ID.',
      )
      ..addOption(
        'patch-number',
        help: 'Filter crashes to a specific patch number (0 for base release).',
      )
      ..addOption(
        'limit',
        help: 'Maximum crash groups per page, 1 to 100.',
      )
      ..addOption(
        'cursor',
        help: 'Pagination cursor printed by a previous run.',
      );
  }

  @override
  String get name => 'list';

  @override
  bool get usesPinnedFlutter => false;

  @override
  String get description =>
      'List crash groups and summary metrics for an app.\n\n'
      '${ShorebirdCommand.jsonHint(_jsonExample)}';

  @override
  Future<int> run() async {
    final releaseId = _parseIntOption('release-id', min: 1);
    if (releaseId.error != null) return reportError(message: releaseId.error!);

    final patchNumber = _parseIntOption('patch-number', min: 0);
    if (patchNumber.error != null) {
      return reportError(message: patchNumber.error!);
    }

    final limit = _parseIntOption('limit', min: 1, max: 100);
    if (limit.error != null) return reportError(message: limit.error!);

    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    final platform = results['platform'] as String?;
    final cursor = results['cursor'] as String?;

    late final CrashSummary summary;
    late final CrashGroupsPage page;
    try {
      summary = await crashApiClient.getSummary(
        appId: appId,
        releaseId: releaseId.value,
        platform: platform,
      );
      page = await crashApiClient.getGroups(
        appId: appId,
        releaseId: releaseId.value,
        platform: platform,
        patchNumber: patchNumber.value,
        perPage: limit.value,
        cursor: cursor,
      );
    } on CodePushException catch (error) {
      return reportApiError(error, message: 'Failed to fetch crashes.');
    }

    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': appId,
        'summary': summary.toJson(),
        'groups': page.groups.map((g) => g.toJson()).toList(),
        'next_cursor': page.nextCursor,
      });
      return ExitCode.success.code;
    }

    logger.info(
      'Crashes: ${summary.totalEvents} events across ${summary.groupCount} '
      'groups (rate: ${formatCrashRate(summary.crashRateBasisPoints)}, '
      'launches: ${summary.launchCount}, '
      'symbolicated: ${summary.symbolicatedEvents})',
    );
    if (summary.capStatus case final cap?) {
      final capNote = cap.isCapReached ? ' (cap reached)' : '';
      logger.info(
        'Quota: ${cap.dailyCount}/${cap.dailyCap} today, '
        '${cap.monthlyCount}/${cap.monthlyCap} this month$capNote',
      );
    }

    if (page.groups.isEmpty) {
      logger.info('No crash groups found.');
      return ExitCode.success.code;
    }

    for (final group in page.groups) {
      logger.info(
        '#${group.id}  ${lightCyan.wrap(group.title)}  '
        '(${group.eventCount} events, ${group.platform} '
        '${group.releaseVersion} ${formatPatchLabel(group.patchNumber)}, '
        'last ${formatCrashTimestamp(group.lastSeenAt)})',
      );
      for (var i = 0; i < group.frames.length && i < _previewFrameLimit; i++) {
        logger.info(formatStackFrame(i, group.frames[i]));
      }
    }

    if (page.nextCursor case final nextCursor? when page.groups.isNotEmpty) {
      logger.info('Next page: shorebird crashes list --cursor $nextCursor');
    }

    return ExitCode.success.code;
  }

  ({int? value, String? error}) _parseIntOption(
    String name, {
    required int min,
    int? max,
  }) {
    final raw = results[name] as String?;
    if (raw == null) return (value: null, error: null);
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed < min || (max != null && parsed > max)) {
      final range = max == null ? '>= $min' : '$min to $max';
      return (
        value: null,
        error: '--$name must be an integer $range (got "$raw").',
      );
    }
    return (value: parsed, error: null);
  }
}

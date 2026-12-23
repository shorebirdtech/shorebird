import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// Lists patch groups for an app.
class PatchGroupsListCommand extends ShorebirdCommand with AppScopedCommand {
  /// Creates the patch groups list command.
  PatchGroupsListCommand() {
    addAppScopeOptions();
  }

  @override
  String get name => 'list';

  @override
  String get description =>
      'List patch groups for an app.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird patch-groups list --app-id <id> --json',
      )}';

  @override
  Future<int> run() async {
    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    late final List<PatchGroup> groups;
    final fetchError = await guardApiCall(
      () async => groups = await codePushClientWrapper.getPatchGroups(
        appId: appId,
      ),
      code: JsonErrorCode.fetchFailed,
      message: 'Failed to fetch patch groups.',
    );
    if (fetchError != null) return fetchError;

    if (isJsonMode) {
      emitJsonSuccess({
        'patch_groups': groups.map((group) => group.toJson()).toList(),
      });
    } else if (groups.isEmpty) {
      logger.info('No patch groups found.');
    } else {
      for (final group in groups) {
        logger.info('${group.name}  ${group.releases.length} releases');
      }
    }
    return ExitCode.success.code;
  }
}

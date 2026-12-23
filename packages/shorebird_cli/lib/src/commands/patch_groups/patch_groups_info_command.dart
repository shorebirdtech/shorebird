import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// Shows details for a patch group.
class PatchGroupsInfoCommand extends ShorebirdCommand with AppScopedCommand {
  /// Creates the patch groups info command.
  PatchGroupsInfoCommand() {
    argParser.addOption('name', mandatory: true, help: 'The patch group name.');
    addAppScopeOptions();
  }

  @override
  String get name => 'info';

  @override
  String get description =>
      'Show details for a patch group.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird patch-groups info --name <name> --app-id <id> --json',
      )}';

  @override
  Future<int> run() async {
    final name = (results['name'] as String).trim();
    if (name.isEmpty) {
      usageException('Option --name must not be blank.');
    }

    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    late final PatchGroup group;
    final fetchError = await guardApiCall(
      () async => group = await codePushClientWrapper.getPatchGroup(
        appId: appId,
        groupName: name,
      ),
      code: JsonErrorCode.fetchFailed,
      message: 'Failed to fetch patch group "$name".',
    );
    if (fetchError != null) return fetchError;

    if (isJsonMode) {
      emitJsonSuccess({'patch_group': group.toJson()});
      return ExitCode.success.code;
    }

    logger
      ..info('Name:      ${group.name}')
      ..info('ID:        ${group.id}')
      ..info('Created:   ${group.createdAt.toIso8601String().split('T').first}')
      ..info('Releases:  ${group.releases.length}');
    if (group.notes != null) logger.info('Notes:     ${group.notes}');
    for (final release in group.releases) {
      logger.info('  ${release.version}');
    }
    return ExitCode.success.code;
  }
}

import 'package:collection/collection.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// Removes a release from a patch group.
class PatchGroupsRemoveCommand extends ShorebirdCommand with AppScopedCommand {
  /// Creates the patch groups remove command.
  PatchGroupsRemoveCommand() {
    argParser
      ..addOption('name', mandatory: true, help: 'The patch group name.')
      ..addOption(
        CommonArguments.releaseVersionArg.name,
        mandatory: true,
        help:
            'The release version to remove from the patch group '
            '(e.g. "$releaseVersionExample").',
      );
    addAppScopeOptions();
  }

  @override
  String get name => 'remove';

  @override
  String get description =>
      'Remove a release from a patch group.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird patch-groups remove --name <name> '
        '--release-version $releaseVersionExample --app-id <id> --json',
      )}';

  @override
  Future<int> run() async {
    final name = (results['name'] as String).trim();
    if (name.isEmpty) {
      usageException('Option --name must not be blank.');
    }

    final releaseVersion =
        (results[CommonArguments.releaseVersionArg.name] as String).trim();
    if (releaseVersion.isEmpty) {
      usageException(
        'Option --${CommonArguments.releaseVersionArg.name} must not be blank.',
      );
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

    final release = group.releases.firstWhereOrNull(
      (r) => r.version == releaseVersion,
    );
    if (release == null) {
      final hint = group.releases.isEmpty
          ? 'Patch group "${group.name}" has no releases.'
          : 'Releases in "${group.name}": '
                '${group.releases.map((r) => r.version).join(', ')}.';
      return reportError(
        message: 'Release "$releaseVersion" is not in patch group "$name".',
        hint: hint,
      );
    }

    final removeError = await guardApiCall(
      () => codePushClientWrapper.removeReleaseFromPatchGroup(
        appId: appId,
        groupName: name,
        releaseId: release.id,
      ),
      code: JsonErrorCode.softwareError,
      message:
          'Failed to remove release "$releaseVersion" from patch group '
          '"$name".',
    );
    if (removeError != null) return removeError;

    if (isJsonMode) {
      emitJsonSuccess({
        'patch_group': group.name,
        'release_id': release.id,
        'release_version': release.version,
      });
      return ExitCode.success.code;
    }

    logger.success(
      'Removed release ${release.version} from patch group "${group.name}".',
    );
    return ExitCode.success.code;
  }
}

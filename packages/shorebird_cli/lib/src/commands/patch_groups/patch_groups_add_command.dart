import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// Adds one or more releases to a patch group.
class PatchGroupsAddCommand extends ShorebirdCommand with AppScopedCommand {
  /// Creates the patch groups add command.
  PatchGroupsAddCommand() {
    argParser
      ..addOption('name', mandatory: true, help: 'The patch group name.')
      ..addMultiOption(
        CommonArguments.releaseVersionArg.name,
        help:
            'Release version(s) to add to the patch group '
            '(e.g. "$releaseVersionExample"). Repeatable.',
      );
    addAppScopeOptions();
  }

  @override
  String get name => 'add';

  @override
  String get description =>
      'Add one or more releases to a patch group.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird patch-groups add --name <name> '
        '--release-version $releaseVersionExample --app-id <id> --json',
      )}';

  @override
  Future<int> run() async {
    final name = (results['name'] as String).trim();
    if (name.isEmpty) {
      usageException('Option --name must not be blank.');
    }

    final rawVersions =
        results[CommonArguments.releaseVersionArg.name] as List<String>;
    if (rawVersions.isEmpty) {
      usageException(
        'At least one --${CommonArguments.releaseVersionArg.name} is required.',
      );
    }

    final releaseVersions = <String>[];
    for (final raw in rawVersions) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        usageException(
          'Option --${CommonArguments.releaseVersionArg.name} '
          'must not be blank.',
        );
      }
      if (!releaseVersions.contains(trimmed)) {
        releaseVersions.add(trimmed);
      }
    }

    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    late final PatchGroup group;
    final updateError = await guardApiCall(
      () async => group = await codePushClientWrapper.addReleasesToPatchGroup(
        appId: appId,
        groupName: name,
        releaseVersions: releaseVersions,
      ),
      code: JsonErrorCode.softwareError,
      message: 'Failed to add releases to patch group "$name".',
    );
    if (updateError != null) return updateError;

    if (isJsonMode) {
      emitJsonSuccess({'patch_group': group.toJson()});
      return ExitCode.success.code;
    }

    final count = releaseVersions.length;
    final releaseLabel = count == 1 ? '1 release' : '$count releases';
    logger.success(
      'Added $releaseLabel to patch group "${group.name}" '
      '(${group.releases.length} total).',
    );
    return ExitCode.success.code;
  }
}

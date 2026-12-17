import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// Shared `--patch-group` option, XOR validation against single-release flags,
/// and API call helper for `patches` lifecycle subcommands.
mixin PatchGroupTarget on ShorebirdCommand {
  /// Option name for targeting a patch group.
  static const patchGroupArgName = 'patch-group';

  /// Adds `--patch-group`, which targets the latest patch of each member
  /// release in the group. [action] completes "The patch group whose member
  /// releases' latest patches to ...".
  void addPatchGroupOption({required String action}) {
    argParser.addOption(
      patchGroupArgName,
      help:
          "The patch group whose member releases' latest patches to $action. "
          'Cannot be used with --${CommonArguments.releaseVersionArg.name} '
          'or --${CommonArguments.patchNumberArg.name}.',
      valueHelp: 'name',
    );
  }

  /// Resolves whether the command targets a patch group or a single release.
  ///
  /// Enforces `--patch-group` XOR (`--release-version` + `--patch-number`).
  /// Returns either `patchGroup` or `releaseVersion` on success, or
  /// `errorCode` after reporting a usage error.
  ({String? patchGroup, String? releaseVersion, int? errorCode})
  resolvePatchTarget() {
    const releaseArg = CommonArguments.releaseVersionArg;
    const patchArg = CommonArguments.patchNumberArg;
    final patchGroup = results[patchGroupArgName] as String?;
    final releaseVersion = results[releaseArg.name] as String?;
    final patchNumber = results[patchArg.name] as String?;

    if (patchGroup != null) {
      if (releaseVersion != null || patchNumber != null) {
        return (
          patchGroup: null,
          releaseVersion: null,
          errorCode: reportError(
            message:
                '--$patchGroupArgName cannot be used with '
                '--${releaseArg.name} or --${patchArg.name}.',
            hint:
                'Pass either --$patchGroupArgName <name> or both '
                '--${releaseArg.name} and --${patchArg.name}.',
          ),
        );
      }
      if (patchGroup.trim().isEmpty) {
        return (
          patchGroup: null,
          releaseVersion: null,
          errorCode: reportError(
            message: 'Option --$patchGroupArgName must not be blank.',
          ),
        );
      }
      return (patchGroup: patchGroup, releaseVersion: null, errorCode: null);
    }

    if (releaseVersion == null && patchNumber == null) {
      return (
        patchGroup: null,
        releaseVersion: null,
        errorCode: reportError(
          message:
              'Pass either --$patchGroupArgName <name> or both '
              '--${releaseArg.name} and --${patchArg.name}.',
        ),
      );
    }
    if (releaseVersion == null) {
      return (
        patchGroup: null,
        releaseVersion: null,
        errorCode: reportError(
          message:
              'Option --${releaseArg.name} is required unless '
              '--$patchGroupArgName is specified.',
        ),
      );
    }
    if (patchNumber == null) {
      return (
        patchGroup: null,
        releaseVersion: null,
        errorCode: reportError(
          message:
              'Option --${patchArg.name} is required unless '
              '--$patchGroupArgName is specified.',
        ),
      );
    }
    return (patchGroup: null, releaseVersion: releaseVersion, errorCode: null);
  }

  /// Runs a patch-group API [request] with a progress spinner in human mode
  /// and structured [CodePushException] reporting in both human and `--json`
  /// modes.
  Future<({T? result, int? errorCode})> runPatchGroupCall<T>(
    Future<T> Function() request, {
    required String progressMessage,
    required String failureMessage,
  }) async {
    final progress = isJsonMode ? null : logger.progress(progressMessage);
    try {
      final result = await request();
      progress?.complete();
      return (result: result, errorCode: null);
    } on CodePushException catch (error) {
      progress?.fail();
      return (
        result: null,
        errorCode: reportApiError(
          error,
          message: failureMessage,
          code: JsonErrorCode.softwareError,
        ),
      );
    } catch (_) {
      progress?.fail();
      rethrow;
    }
  }

  /// Formats [releaseVersions] as `"(<v1>, <v2>) "` when non-empty, or `""`.
  String formatReleaseVersionsSuffix(List<String> releaseVersions) =>
      releaseVersions.isEmpty ? '' : '(${releaseVersions.join(', ')}) ';

  /// Warns when the server committed the group change but failed to refresh
  /// one or more releases' patch-check caches.
  void logCacheRefreshWarning(List<String>? failed) {
    if (failed == null || failed.isEmpty) return;
    logger.warn(
      'Patch-check cache refresh failed for: ${failed.join(', ')}. '
      'Devices on those releases may see stale results briefly.',
    );
  }
}

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/validators/validators.dart';

/// Checks the preconditions every release and patch shares: the user is
/// logged in and the project is initialized with Shorebird. Also runs the
/// platform's doctor [validators] and, when given, requires the host to be one
/// of [supportedOperatingSystems].
///
/// Exits with the failing check's exit code, by throwing a
/// [PreconditionFailedExit].
Future<void> assertBuildPreconditions({
  List<Validator> validators = const [],
  Set<String>? supportedOperatingSystems,
}) async {
  try {
    await shorebirdValidator.validatePreconditions(
      checkUserIsAuthenticated: true,
      checkShorebirdInitialized: true,
      validators: validators,
      supportedOperatingSystems: supportedOperatingSystems,
    );
  } on PreconditionFailedException catch (e) {
    throw PreconditionFailedExit(e);
  }
}

/// Runs [check] for each of [releaseTypes], the platforms one command was
/// asked for, before any is built, so one that fails stops the command before
/// another is published.
///
/// With several platforms, a failure also says which one it was: the checks'
/// own errors speak of "this command" or "this platform".
Future<void> checkEveryPlatform(
  Iterable<ReleaseType> releaseTypes,
  Future<void> Function(ReleaseType releaseType) check,
) async {
  for (final releaseType in releaseTypes) {
    try {
      await check(releaseType);
    } on ProcessExit {
      if (releaseTypes.length > 1) {
        logger.info(
          'Stopped while checking ${releaseType.cliName}. '
          'Nothing was built or published.',
        );
      }
      rethrow;
    }
  }
}

/// Exits with a config error if [flavor] doesn't match the project's flavors
/// for [releaseType]'s platform.
Future<void> assertFlavorIsValid({
  required String? flavor,
  required ReleaseType releaseType,
}) async {
  try {
    await shorebirdValidator.validateFlavors(
      flavorArg: flavor,
      releasePlatform: releaseType.releasePlatform,
    );
  } on ValidationFailedException catch (e) {
    throw PreconditionFailedExit(e);
  }
}

/// Exits with a config error unless pubspec.yaml declares the
/// `androidPackage` that Android archive (aar) releases and patches need.
void assertAndroidPackageNameConfigured() {
  if (shorebirdEnv.androidPackageName == null) {
    throw CommandError(
      message: 'Could not find androidPackage in pubspec.yaml.',
      hint:
          'Add it under flutter: module: in pubspec.yaml, such as '
          'androidPackage: com.example.my_module',
      exitCode: ExitCode.config,
    );
  }
}

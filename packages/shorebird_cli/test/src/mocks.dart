import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:shorebird_cli/src/abi.dart';
import 'package:shorebird_cli/src/android_sdk.dart';
import 'package:shorebird_cli/src/android_studio.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_differ.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/auth/app_access.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/cache.dart' show Cache;
import 'package:shorebird_cli/src/checksum_checker.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/commands/release/releaser.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/executables/devicectl/apple_device.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/network_checker.dart';
import 'package:shorebird_cli/src/os/os.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/pubspec_editor.dart';
import 'package:shorebird_cli/src/release_build_check.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/shorebird_version.dart';
import 'package:shorebird_cli/src/symbols/symbol_extractor.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

class MockAbi extends Mock implements LocalAbi {}

class MockAdb extends Mock implements Adb {}

class MockAndroidSdk extends Mock implements AndroidSdk {}

class MockAndroidStudio extends Mock implements AndroidStudio {}

class MockAotTools extends Mock implements AotTools {}

class MockApple extends Mock implements Apple {}

class MockAppMetadata extends Mock implements AppMetadata {}

class MockAppleDevice extends Mock implements AppleDevice {}

class MockArchiveDiffer extends Mock implements ArchiveDiffer {}

class MockArgParser extends Mock implements ArgParser {}

class MockArgResults extends Mock implements ArgResults {}

/// A runner mock stubbed just enough for [Command.usageException] to build
/// its usage text.
MockShorebirdCliCommandRunner usageRunner({
  Map<String, Command<int>> commands = const {},
}) {
  final runner = MockShorebirdCliCommandRunner();
  when(() => runner.executableName).thenReturn('shorebird');
  when(() => runner.commands).thenReturn(commands);
  return runner;
}

class MockArtifactBuildException extends Mock
    implements ArtifactBuildException {}

class MockArtifactBuilder extends Mock implements ArtifactBuilder {}

class MockArtifactManager extends Mock implements ArtifactManager {}

class MockAppAccess extends Mock implements AppAccess {}

class MockAuth extends Mock implements Auth {}

class MockBundleTool extends Mock implements Bundletool {}

class MockCache extends Mock implements Cache {}

class MockChecksumChecker extends Mock implements ChecksumChecker {}

class MockCodePushClient extends Mock implements CodePushClient {}

class MockCodePushClientWrapper extends Mock implements CodePushClientWrapper {}

class MockCodeSigner extends Mock implements CodeSigner {}

class MockCommand extends Mock implements Command<int> {}

class MockDevicectl extends Mock implements Devicectl {}

class MockDiff extends Mock implements Diff {}

class MockDitto extends Mock implements Ditto {}

class MockDirectory extends Mock implements Directory {}

class MockDoctor extends Mock implements Doctor {}

class MockEngineConfig extends Mock implements EngineConfig {}

class MockFile extends Mock implements File {}

class MockFileSetDiff extends Mock implements FileSetDiff {}

class MockFlavorValidator extends Mock implements FlavorValidator {}

class MockFlutterDownloadAccess extends Mock implements FlutterDownloadAccess {}

class MockGit extends Mock implements Git {}

class MockGradlew extends Mock implements Gradlew {}

class MockHttpClient extends Mock implements http.Client {}

class MockIDeviceSysLog extends Mock implements IDeviceSysLog {}

class MockIOSDeploy extends Mock implements IOSDeploy {}

class MockIOSink extends Mock implements IOSink {}

class MockJava extends Mock implements Java {}

class MockLinux extends Mock implements Linux {}

class MockNetworkChecker extends Mock implements NetworkChecker {}

class MockBrowser extends Mock implements Browser {}

class MockOpen extends Mock implements Open {}

class MockOperatingSystemInterface extends Mock
    implements OperatingSystemInterface {}

class MockPatchDiffChecker extends Mock implements PatchDiffChecker {}

class MockPatchExecutable extends Mock implements PatchExecutable {}

class MockPatcher extends Mock implements Patcher {}

class MockPowershell extends Mock implements Powershell {}

class MockProcessResult extends Mock implements ShorebirdProcessResult {}

class MockProcessSignal extends Mock implements ProcessSignal {}

class MockProcessWrapper extends Mock implements ProcessWrapper {}

class MockProcess extends Mock implements Process {}

class MockProgress extends Mock implements Progress {}

class MockPubspec extends Mock implements Pubspec {}

class MockPubspecEditor extends Mock implements PubspecEditor {}

class MockRelease extends Mock implements Release {}

class MockReleaseBuildCheck extends Mock implements ReleaseBuildCheck {}

class MockReleaser extends Mock implements Releaser {}

class MockReleaseArtifact extends Mock implements ReleaseArtifact {}

class MockShorebirdAndroidArtifacts extends Mock
    implements ShorebirdAndroidArtifacts {}

class MockShorebirdArtifacts extends Mock implements ShorebirdArtifacts {}

class MockShorebirdCliCommandRunner extends Mock
    implements ShorebirdCliCommandRunner {}

class MockShorebirdEnv extends Mock implements ShorebirdEnv {}

class MockShorebirdFlutter extends Mock implements ShorebirdFlutter {}

class MockShorebirdLogger extends Mock implements ShorebirdLogger {}

class MockShorebirdProcess extends Mock implements ShorebirdProcess {}

class MockShorebirdProcessResult extends Mock
    implements ShorebirdProcessResult {}

class MockShorebirdValidator extends Mock implements ShorebirdValidator {}

/// Stubs [validator] to pass every precondition check, or to throw [throws].
///
/// Matches whichever checks the command asks for, so use `verify` where the
/// exact ones matter. With [signInOnly], matches only a call that checks the
/// user is signed in and nothing else, for commands that run outside an app
/// directory.
void stubValidatePreconditions(
  ShorebirdValidator validator, {
  bool signInOnly = false,
  PreconditionFailedException? throws,
}) {
  final call = signInOnly
      ? () => validator.validatePreconditions(checkUserIsAuthenticated: true)
      : () => validator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
          checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
          validators: any(named: 'validators'),
          supportedOperatingSystems: any(named: 'supportedOperatingSystems'),
        );
  // Fails through the future, as the real validator does, so a caller that
  // doesn't await it fails its test.
  when(call).thenAnswer((_) async {
    if (throws != null) throw throws;
  });
}

class MockShorebirdVersion extends Mock implements ShorebirdVersion {}

class MockShorebirdYaml extends Mock implements ShorebirdYaml {}

class MockStdin extends Mock implements Stdin {}

class MockStdout extends Mock implements Stdout {}

class MockSymbolExtractor extends Mock implements SymbolExtractor {}

class MockValidator extends Mock implements Validator {}

class MockWindows extends Mock implements Windows {}

class MockXcodeBuild extends Mock implements XcodeBuild {}

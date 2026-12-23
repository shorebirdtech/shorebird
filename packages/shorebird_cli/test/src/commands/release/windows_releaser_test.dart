import 'dart:io';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/abi.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/commands.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(WindowsReleaser, () {
    late LocalAbi abi;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Directory releaseDirectory;
    late Doctor doctor;
    late ShorebirdLogger logger;
    late FlavorValidator flavorValidator;
    late Directory projectRoot;
    late Powershell powershell;
    late Progress progress;
    late ShorebirdProcess shorebirdProcess;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late Windows windows;
    late WindowsReleaser releaser;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          abiRef.overrideWith(() => abi),
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          doctorRef.overrideWith(() => doctor),
          loggerRef.overrideWith(() => logger),
          powershellRef.overrideWith(() => powershell),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          windowsRef.overrideWith(() => windows),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.windows);
    });

    setUp(() {
      abi = MockAbi();
      when(() => abi.hostArchitecture).thenReturn('x64');
      argResults = MockArgResults();
      // Managed signing, the default, is covered in releaser_test.dart.
      when(() => argResults['patch-signing']).thenReturn(false);
      artifactBuilder = MockArtifactBuilder();
      artifactManager = MockArtifactManager();
      codePushClientWrapper = MockCodePushClientWrapper();
      codeSigner = MockCodeSigner();
      when(
        () => codeSigner.canonicalPublicKeyPem(any()),
      ).thenAnswer(
        (invocation) => invocation.positionalArguments.single as String,
      );
      doctor = MockDoctor();
      flavorValidator = MockFlavorValidator();
      powershell = MockPowershell();
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
      shorebirdProcess = MockShorebirdProcess();
      shorebirdEnv = MockShorebirdEnv();
      when(
        () => shorebirdEnv.flutterDirectory,
      ).thenReturn(Directory.systemTemp.createTempSync());
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();
      windows = MockWindows();

      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults['flutter-version']).thenReturn('latest');

      releaseDirectory = Directory(
        p.join(
          projectRoot.path,
          'build',
          'windows',
          'x64',
          'runner',
          'Release',
        ),
      )..createSync(recursive: true);

      when(
        () => artifactManager.getWindowsReleaseDirectory(),
      ).thenReturn(releaseDirectory);

      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);

      releaser = WindowsReleaser(
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('releaseType', () {
      test('is windows', () {
        expect(releaser.releaseType, ReleaseType.windows);
      });
    });

    group('minimumFlutterVersion', () {
      test('is 3.32.6', () {
        expect(
          runWithOverrides(() => releaser.minimumFlutterVersion),
          Version(3, 32, 6),
        );
      });

      test('is 3.47.9 on an arm64 machine', () {
        when(() => abi.hostArchitecture).thenReturn('arm64');
        expect(
          runWithOverrides(() => releaser.minimumFlutterVersion),
          Version(3, 47, 9),
        );
      });
    });

    group('manifestNameSuffix', () {
      test('is x64 on an x64 machine', () {
        expect(runWithOverrides(() => releaser.manifestNameSuffix), 'x64');
      });

      test('is arm64 on an arm64 machine', () {
        when(() => abi.hostArchitecture).thenReturn('arm64');
        expect(runWithOverrides(() => releaser.manifestNameSuffix), 'arm64');
      });
    });

    group('addsToActiveRelease', () {
      final release = Release(
        id: 3,
        appId: 'app-id',
        version: '1.0.0+1',
        flutterRevision: 'rev',
        flutterVersion: '3.47.9',
        platforms: const {},
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );

      setUp(() {
        when(() => abi.hostArchitecture).thenReturn('arm64');
      });

      test('is true when the release has no build for this arch', () async {
        when(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: 'app-id',
            releaseId: 3,
            arch: 'win_archive_arm64',
            platform: ReleasePlatform.windows,
          ),
        ).thenAnswer((_) async => null);

        expect(
          await runWithOverrides(() => releaser.addsToActiveRelease(release)),
          isTrue,
        );
      });

      test('is false when the release has this arch already', () async {
        when(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: 'app-id',
            releaseId: 3,
            arch: 'win_archive_arm64',
            platform: ReleasePlatform.windows,
          ),
        ).thenAnswer((_) async => MockReleaseArtifact());

        expect(
          await runWithOverrides(() => releaser.addsToActiveRelease(release)),
          isFalse,
        );
      });
    });

    group('artifactDisplayName', () {
      test('has expected value', () {
        expect(releaser.artifactDisplayName, 'Windows app');
      });
    });

    group('supplement', () {
      test('uploads under the platform supplement names', () {
        expect(releaser.supplementPlatformSubdir, equals('windows'));
        expect(
          runWithOverrides(() => releaser.supplementArtifactArch),
          equals('windows_supplement'),
        );
      });

      test('uploads under the arm64 name on an arm64 machine', () {
        when(() => abi.hostArchitecture).thenReturn('arm64');
        expect(
          runWithOverrides(() => releaser.supplementArtifactArch),
          equals('windows_supplement_arm64'),
        );
      });
    });

    group('assertArgsAreValid', () {
      group('when release-version is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('release-version')).thenReturn(true);
        });

        test('exits with an error saying the flag is unsupported', () async {
          await expectLater(
            () => runWithOverrides(releaser.assertArgsAreValid),
            exitsWithError(
              message:
                  '--release-version is only supported for aar and '
                  'ios-framework releases.',
              hint:
                  'Remove --release-version. This release takes its version '
                  'from your pubspec.yaml.',
            ),
          );
        });
      });

      group('when --obfuscate is not passed', () {
        test('returns normally', () async {
          await expectLater(
            runWithOverrides(releaser.assertArgsAreValid),
            completes,
          );
        });
      });
    });

    group('assertPreconditions', () {
      setUp(() {
        when(
          () => doctor.windowsCommandValidators,
        ).thenReturn([flavorValidator]);
        when(flavorValidator.validate).thenAnswer((_) async => []);
      });

      group('when validation fails', () {
        final exception = ValidationFailedException();

        setUp(() {
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
              supportedOperatingSystems: any(
                named: 'supportedOperatingSystems',
              ),
            ),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          await expectLater(
            () => runWithOverrides(releaser.assertPreconditions),
            exitsWithCode(exception.exitCode),
          );
          verify(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: true,
              checkShorebirdInitialized: true,
              validators: [flavorValidator],
              supportedOperatingSystems: {NativePlatform.windows},
            ),
          ).called(1);
        });
      });
    });

    group('buildReleaseArtifacts', () {
      setUp(() {
        when(
          () => artifactBuilder.buildWindowsApp(
            target: any(named: 'target'),
            args: any(named: 'args'),
          ),
        ).thenAnswer((_) async => projectRoot);
      });

      test('returns path to release directory', () async {
        final releaseDir = await runWithOverrides(
          releaser.buildReleaseArtifacts,
        );
        expect(releaseDir, projectRoot);
      });

      group('when target and flavor are specified', () {
        const flavor = 'my-flavor';
        const target = 'my-target';

        setUp(() {
          releaser = WindowsReleaser(
            argResults: argResults,
            flavor: flavor,
            target: target,
          );
        });

        test('builds correct artifacts', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);
          verify(
            () => artifactBuilder.buildWindowsApp(target: target, args: []),
          ).called(1);
        });
      });

      group('when public key is passed as an arg', () {
        setUp(() {
          final publicKeyFile = File(
            p.join(
              Directory.systemTemp.createTempSync().path,
              'public-key.pem',
            ),
          )..createSync(recursive: true);
          when(
            () => artifactBuilder.buildWindowsApp(
              target: any(named: 'target'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async => projectRoot);
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(publicKeyFile.path);
          when(
            () => codeSigner.base64PublicKeyFromPem(any()),
          ).thenReturn('encoded_public_key');
        });

        test('passes public key to buildWindowsApp', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);
          verify(
            () => artifactBuilder.buildWindowsApp(
              base64PublicKey: 'encoded_public_key',
              target: any(named: 'target'),
              args: any(named: 'args'),
            ),
          ).called(1);
        });
      });

      group('when --obfuscate is passed', () {
        setUp(() {
          when(() => argResults['obfuscate']).thenReturn(true);
          when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
          when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
          // Non-Android pipelines always pre-strip in gen_snapshot.
          when(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: any(named: 'platform'),
              flutterRevision: any(named: 'flutterRevision'),
            ),
          ).thenAnswer((_) async => true);
          // Simulate the build creating the obfuscation map.
          when(
            () => artifactBuilder.buildWindowsApp(
              target: any(named: 'target'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async {
            final mapPath = p.join(
              projectRoot.path,
              'build',
              'shorebird',
              'obfuscation_map.json',
            );
            File(mapPath)
              ..createSync(recursive: true)
              ..writeAsStringSync('{}');
            return projectRoot;
          });
        });

        test('injects --save-obfuscation-map into build args', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          final captured = verify(
            () => artifactBuilder.buildWindowsApp(
              target: any(named: 'target'),
              args: captureAny(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).captured;

          final args = captured.last as List<String>;
          expect(
            args.any(
              (a) => a.startsWith(
                '--extra-gen-snapshot-options=--save-obfuscation-map=',
              ),
            ),
            isTrue,
          );
        });

        test('logs detail about map location', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          verify(
            () => logger.detail(
              any(that: startsWith('Obfuscation map saved to')),
            ),
          ).called(1);
        });
      });
    });

    group('getReleaseVersion', () {
      const projectName = 'my_app';

      late Pubspec pubspec;

      setUp(() {
        pubspec = MockPubspec();

        when(
          () => windows.findExecutable(
            releaseDirectory: any(named: 'releaseDirectory'),
            projectName: any(named: 'projectName'),
          ),
        ).thenThrow(Exception('No .exe found in release artifact'));
        when(() => shorebirdEnv.getPubspecYaml()).thenReturn(pubspec);
        when(() => pubspec.name).thenReturn(projectName);
      });

      group('when an executable does not exist', () {
        test('reports it, with a hint', () async {
          await expectLater(
            () => runWithOverrides(
              () =>
                  releaser.getReleaseVersion(releaseArtifactRoot: projectRoot),
            ),
            throwsA(
              isA<CommandError>()
                  .having(
                    (e) => e.message,
                    'message',
                    contains('No .exe found in release artifact'),
                  )
                  .having((e) => e.hint, 'hint', contains('--verbose')),
            ),
          );
        });
      });

      group('when an executable exists', () {
        const productVersion = '1.2.3';
        late File executable;

        setUp(() {
          executable = File(p.join(projectRoot.path, 'app.exe'));
          when(
            () => windows.findExecutable(
              releaseDirectory: any(named: 'releaseDirectory'),
              projectName: any(named: 'projectName'),
            ),
          ).thenReturn(executable);
          when(
            () => powershell.getProductVersion(any()),
          ).thenAnswer((_) async => productVersion);
        });

        test('returns result of powershell.getProductVersion', () async {
          await expectLater(
            runWithOverrides(
              () => releaser.getReleaseVersion(
                releaseArtifactRoot: projectRoot,
              ),
            ),
            completion(equals(productVersion)),
          );
          verify(
            () => windows.findExecutable(
              releaseDirectory: projectRoot,
              projectName: projectName,
            ),
          ).called(1);
          verify(() => powershell.getProductVersion(executable)).called(1);
        });

        test('reports a powershell failure, with a hint', () async {
          when(() => powershell.getProductVersion(any())).thenAnswer(
            (_) async => throw const ProcessException('powershell.exe', []),
          );
          await expectLater(
            runWithOverrides(
              () => releaser.getReleaseVersion(
                releaseArtifactRoot: projectRoot,
              ),
            ),
            throwsA(
              isA<CommandError>()
                  .having((e) => e.message, 'message', contains('powershell'))
                  .having((e) => e.hint, 'hint', contains('--verbose')),
            ),
          );
        });
      });
    });

    group('releaseArtifactSources', () {
      group('when release directory does not exist', () {
        setUp(() {
          releaseDirectory.deleteSync();
        });

        test('fails progress, exits', () async {
          await expectLater(
            () => runWithOverrides(
              () => releaser.releaseArtifactSources(),
            ),
            exitsWithError(
              message: startsWith('No release directory found at'),
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when release directory exists', () {
        test('returns the release directory, to be zipped', () async {
          final result = await runWithOverrides(
            () => releaser.releaseArtifactSources(),
          );

          expect(
            result,
            equals([
              ReleaseArtifactSource(
                path: releaseDirectory.absolute.path,
                packaging: ReleaseArtifactPackaging.zip,
                name: 'Windows release (exe)',
                arch: 'win_archive',
                platform: ReleasePlatform.windows,
                canSideload: true,
              ),
            ]),
          );
        });

        test('uses the arm64 name on an arm64 machine', () async {
          when(() => abi.hostArchitecture).thenReturn('arm64');
          final result = await runWithOverrides(
            () => releaser.releaseArtifactSources(),
          );
          expect(result.single.arch, equals('win_archive_arm64'));
        });
      });
    });

    group('postReleaseInstructions', () {
      test('returns nonempty instructions', () {
        final instructions = runWithOverrides(
          () => releaser.postReleaseInstructions,
        );
        expect(
          instructions,
          equals('''

Windows executable created at ${artifactManager.getWindowsReleaseDirectory().path}.
'''),
        );
      });
    });
  });
}

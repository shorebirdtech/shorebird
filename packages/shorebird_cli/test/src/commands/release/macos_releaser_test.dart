import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/release/release.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/executables/xcodebuild.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(MacosReleaser, () {
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Directory projectRoot;
    late Doctor doctor;
    late FlavorValidator flavorValidator;
    late Progress progress;
    late ShorebirdLogger logger;
    late ShorebirdArtifacts shorebirdArtifacts;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late XcodeBuild xcodeBuild;

    late MacosReleaser releaser;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          doctorRef.overrideWith(() => doctor),
          loggerRef.overrideWith(() => logger),
          shorebirdArtifactsRef.overrideWith(() => shorebirdArtifacts),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          xcodeBuildRef.overrideWith(() => xcodeBuild),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(ReleasePlatform.macos);
    });

    setUp(() {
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
      projectRoot = Directory.systemTemp.createTempSync();
      progress = MockProgress();
      logger = MockShorebirdLogger();
      shorebirdArtifacts = MockShorebirdArtifacts();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();
      xcodeBuild = MockXcodeBuild();

      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults['flutter-version']).thenReturn('latest');

      when(() => logger.progress(any())).thenReturn(progress);

      releaser = MacosReleaser(
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('releaseType', () {
      test('is macos', () {
        expect(releaser.releaseType, ReleaseType.macos);
      });
    });

    group('minimumFlutterVersion', () {
      test('is 3.27.4', () {
        expect(releaser.minimumFlutterVersion, Version(3, 27, 4));
      });
    });

    group('artifactDisplayName', () {
      test('has expected value', () {
        expect(releaser.artifactDisplayName, 'macOS app');
      });
    });

    group('debugInfoFileNames', () {
      test('names one file per architecture the macOS build writes', () {
        expect(
          releaser.debugInfoFileNames,
          equals({
            Arch.arm64: 'app.darwin-arm64.symbols',
            Arch.x86_64: 'app.darwin-x86_64.symbols',
          }),
        );
      });
    });

    group('supplement', () {
      test('uploads under the platform supplement names', () {
        expect(releaser.supplementPlatformSubdir, equals('macos'));
        expect(releaser.supplementArtifactArch, equals('macos_supplement'));
      });
    });

    group('assertPreconditions', () {
      final flutterVersion = Version(3, 0, 0);

      setUp(() {
        when(() => doctor.macosCommandValidators).thenReturn([flavorValidator]);
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => flutterVersion);
        when(flavorValidator.validate).thenAnswer((_) async => []);
      });

      test('leaves the executable memory entitlement to the build', () async {
        when(() => doctor.macosCommandValidators).thenReturn([
          MacosEntitlementsValidator(),
          flavorValidator,
        ]);
        when(
          () => shorebirdValidator.validatePreconditions(
            checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
            checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
            validators: any(named: 'validators'),
            supportedOperatingSystems: any(named: 'supportedOperatingSystems'),
          ),
        ).thenAnswer((_) async {});
        await runWithOverrides(releaser.assertPreconditions);
        final validators =
            verify(
                  () => shorebirdValidator.validatePreconditions(
                    checkUserIsAuthenticated: true,
                    checkShorebirdInitialized: true,
                    validators: captureAny(named: 'validators'),
                    supportedOperatingSystems: {NativePlatform.macOS},
                  ),
                ).captured.single
                as List<Validator>;
        expect(validators, hasLength(2));
        expect(
          validators.first,
          isA<MacosEntitlementsValidator>().having(
            (v) => v.checkExecutableMemory,
            'checkExecutableMemory',
            isFalse,
          ),
        );
        expect(validators.last, flavorValidator);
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
              supportedOperatingSystems: {NativePlatform.macOS},
            ),
          ).called(1);
        });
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

      group('when --no-codesign is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('codesign')).thenReturn(true);
          when(() => argResults['codesign']).thenReturn(false);
        });

        test('exits with an error saying the flag is unsupported', () async {
          await expectLater(
            () => runWithOverrides(releaser.assertArgsAreValid),
            exitsWithError(
              message: '--no-codesign is not supported for macOS.',
              hint:
                  'Remove --no-codesign. A macOS app is signed by the signing '
                  "settings in your Xcode project's Runner target.",
            ),
          );
        });
      });

      group('when --codesign is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('codesign')).thenReturn(true);
          when(() => argResults['codesign']).thenReturn(true);
        });

        test('completes', () async {
          await expectLater(
            runWithOverrides(releaser.assertArgsAreValid),
            completes,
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

    group('buildReleaseArtifacts', () {
      const flutterVersionAndRevision = '3.10.6 (83305b5088)';

      late Directory appDirectory;

      setUp(() {
        when(() => argResults['codesign']).thenReturn(true);

        when(
          () => artifactBuilder.buildMacos(
            flavor: any(named: 'flavor'),
            target: any(named: 'target'),
            args: any(named: 'args'),
            base64PublicKey: any(named: 'base64PublicKey'),
          ),
        ).thenAnswer(
          (_) async => AppleBuildResult(kernelFile: File('/path/to/app.dill')),
        );

        appDirectory = Directory.systemTemp.createTempSync();
        when(
          () => artifactManager.getMacOSAppDirectory(),
        ).thenReturn(appDirectory);

        when(
          () => shorebirdEnv.getShorebirdProjectRoot(),
        ).thenReturn(projectRoot);
        when(
          () => shorebirdFlutter.getVersionAndRevision(),
        ).thenAnswer((_) async => flutterVersionAndRevision);
      });

      group('when the executable memory entitlement is missing', () {
        setUp(() {
          when(
            () => shorebirdEnv.getFlutterProjectRoot(),
          ).thenReturn(projectRoot);
          when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
          when(() => shorebirdEnv.getPubspecYaml()).thenReturn(null);
          when(() => shorebirdFlutter.getConfig()).thenReturn({
            'enable-macos-arm64-only': 'true',
          });
          File(
              p.join(
                projectRoot.path,
                'macos',
                'Runner',
                'Release.entitlements',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.network.client</key>
	<true/>
</dict>
</plist>
''');
        });

        test('fails before building with the target Flutter '
            'before 3.50.1', () async {
          when(
            () => shorebirdFlutter.getVersion(),
          ).thenAnswer((_) async => Version(3, 50, 0));
          await expectLater(
            () => runWithOverrides(releaser.buildReleaseArtifacts),
            throwsA(
              isA<CommandError>().having(
                (e) => e.message,
                'message',
                contains(
                  MacosEntitlementsValidator.allowUnsignedExecutableMemoryKey,
                ),
              ),
            ),
          );
          verifyNever(
            () => artifactBuilder.buildMacos(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          );
        });

        test('fails before building a universal app with the target '
            'Flutter 3.50.2', () async {
          when(
            () => shorebirdFlutter.getVersion(),
          ).thenAnswer((_) async => Version(3, 50, 2));
          when(() => shorebirdFlutter.getConfig()).thenReturn({});
          await expectLater(
            () => runWithOverrides(releaser.buildReleaseArtifacts),
            throwsA(isA<CommandError>()),
          );
          verifyNever(
            () => artifactBuilder.buildMacos(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          );
        });

        group('with the target Flutter 3.50.2, arm64 only', () {
          late Directory supplementDirectory;

          void writeAppBinary({required int cpuType}) {
            final header = Uint8List(32);
            ByteData.sublistView(header)
              ..setUint32(0, 0xfeedfacf, Endian.little)
              ..setUint32(4, cpuType, Endian.little);
            File(
                p.join(
                  appDirectory.path,
                  'Contents',
                  'Frameworks',
                  'App.framework',
                  'App',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsBytesSync(header);
          }

          setUp(() {
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => Version(3, 50, 2));
            supplementDirectory = Directory.systemTemp.createTempSync();
            when(
              () => shorebirdEnv.macosSupplementDirectory,
            ).thenReturn(supplementDirectory);
          });

          test('builds an app that runs arm64 patches through the '
              'interpreter', () async {
            writeAppBinary(cpuType: 0x0100000c);
            File(
              p.join(supplementDirectory.path, 'App.ref.link'),
            ).createSync();
            await runWithOverrides(releaser.buildReleaseArtifacts);
            expect(releaser.builtArchitectures, equals({Arch.arm64}));
          });

          test('fails after the build when the app has an x86_64 '
              'slice', () async {
            writeAppBinary(cpuType: 0x01000007);
            File(
              p.join(supplementDirectory.path, 'App.ref.link'),
            ).createSync();
            await expectLater(
              () => runWithOverrides(releaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>().having(
                  (e) => e.message,
                  'message',
                  contains('the app includes x86_64'),
                ),
              ),
            );
          });

          test('fails after the build when the arm64 snapshot was not '
              'linked for the interpreter', () async {
            writeAppBinary(cpuType: 0x0100000c);
            await expectLater(
              () => runWithOverrides(releaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>().having(
                  (e) => e.message,
                  'message',
                  contains('loads arm64 patches as machine code'),
                ),
              ),
            );
          });

          test('with an unknown Flutter version, builds and fails after the '
              'build when the arm64 snapshot was not linked for the '
              'interpreter', () async {
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => null);
            writeAppBinary(cpuType: 0x0100000c);
            await expectLater(
              () => runWithOverrides(releaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>().having(
                  (e) => e.message,
                  'message',
                  contains('loads arm64 patches as machine code'),
                ),
              ),
            );
            verify(
              () => artifactBuilder.buildMacos(
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                args: any(named: 'args'),
                base64PublicKey: any(named: 'base64PublicKey'),
              ),
            ).called(1);
          });
        });
      });

      group('when flavor is provided', () {
        const flavor = 'myFlavor';

        setUp(() {
          releaser = MacosReleaser(
            argResults: argResults,
            flavor: flavor,
            target: null,
          );

          when(
            () => artifactManager.getMacOSAppDirectory(flavor: flavor),
          ).thenReturn(appDirectory);
        });

        test('forwards flavor to artifact builder', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          verify(
            () => artifactBuilder.buildMacos(
              flavor: flavor,
              args: any(named: 'args'),
            ),
          ).called(1);
          verify(
            () => artifactManager.getMacOSAppDirectory(flavor: flavor),
          ).called(1);
        });
      });

      group('when platform was specified via arg results rest', () {
        setUp(() {
          when(() => argResults.rest).thenReturn(['macos', '--verbose']);
        });

        test('verifies artifacts exist and returns xcarchive path', () async {
          expect(
            await runWithOverrides(releaser.buildReleaseArtifacts),
            equals(appDirectory),
          );

          verify(() => artifactManager.getMacOSAppDirectory()).called(1);
          verify(
            () => artifactBuilder.buildMacos(args: ['--verbose']),
          ).called(1);
        });
      });

      group('when a public-key-cmd is provided', () {
        setUp(() {
          when(
            () => argResults[CommonArguments.publicKeyCmd.name],
          ).thenReturn('get-key-cmd');
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyCmd.name),
          ).thenReturn(true);

          when(
            () => codeSigner.runPublicKeyCmd(any()),
          ).thenAnswer((_) async => 'pem-public-key');
          when(
            () => codeSigner.base64PublicKeyFromPem(any()),
          ).thenReturn('base64PublicKeyFromCmd');
        });

        test('runs public key cmd and forwards encoded key', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          verify(
            () => codeSigner.runPublicKeyCmd('get-key-cmd'),
          ).called(1);
          verify(
            () => codeSigner.base64PublicKeyFromPem('pem-public-key'),
          ).called(1);
          verify(
            () => artifactBuilder.buildMacos(
              base64PublicKey: 'base64PublicKeyFromCmd',
              args: any(named: 'args'),
            ),
          ).called(1);
        });
      });

      test('verifies artifacts exist and returns app path', () async {
        expect(
          await runWithOverrides(releaser.buildReleaseArtifacts),
          equals(appDirectory),
        );

        verify(() => artifactManager.getMacOSAppDirectory()).called(1);
      });

      test(
        'records the slices in App.framework/App as builtArchitectures',
        () async {
          final binary = File(
            p.join(
              appDirectory.path,
              'Contents',
              'Frameworks',
              'App.framework',
              'App',
            ),
          )..createSync(recursive: true);
          final header = Uint8List(32);
          ByteData.sublistView(header)
            ..setUint32(0, 0xfeedfacf, Endian.little)
            ..setUint32(4, 0x0100000c, Endian.little);
          binary.writeAsBytesSync(header);

          await runWithOverrides(releaser.buildReleaseArtifacts);

          expect(releaser.builtArchitectures, equals({Arch.arm64}));
        },
      );

      group('when app not found after build', () {
        setUp(() {
          when(() => artifactManager.getMacOSAppDirectory()).thenReturn(null);
        });

        test('exits with an error saying the .app was not found', () async {
          await expectLater(
            () => runWithOverrides(releaser.buildReleaseArtifacts),
            exitsWithError(
              message:
                  'Unable to find the .app directory in the macOS build '
                  'output.',
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );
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
          // By default, simulate the build creating the obfuscation map.
          when(
            () => artifactBuilder.buildMacos(
              flavor: any(named: 'flavor'),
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
            return AppleBuildResult(
              kernelFile: File('/path/to/app.dill'),
            );
          });
        });

        test('injects --save-obfuscation-map into build args', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          final captured = verify(
            () => artifactBuilder.buildMacos(
              flavor: any(named: 'flavor'),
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

        test('auto-defaults --split-debug-info when not provided', () async {
          await runWithOverrides(releaser.buildReleaseArtifacts);

          final captured = verify(
            () => artifactBuilder.buildMacos(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: captureAny(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).captured;

          final args = captured.last as List<String>;
          expect(
            args.any(
              (a) => a.startsWith('--split-debug-info='),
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
      late Directory appDirectory;

      setUp(() {
        appDirectory = Directory.systemTemp.createTempSync();
        // The Info.plist file is expected to be in the app directory at
        // Contents/Info.plist
        Directory(
          p.join(appDirectory.path, 'Contents'),
        ).createSync(recursive: true);
      });

      group('when plist does not exist', () {
        test('exits with an error naming the missing file', () async {
          await expectLater(
            () => runWithOverrides(
              () =>
                  releaser.getReleaseVersion(releaseArtifactRoot: appDirectory),
            ),
            exitsWithError(
              message:
                  'No Info.plist file found at '
                  '${p.join(appDirectory.path, 'Contents', 'Info.plist')}',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when plist contains version number', () {
        setUp(() {
          File(p.join(appDirectory.path, 'Contents', 'Info.plist'))
            ..createSync()
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>ApplicationProperties</key>
	<dict>
		<key>ApplicationPath</key>
		<string>Applications/Runner.app</string>
		<key>Architectures</key>
		<array>
			<string>arm64</string>
		</array>
		<key>CFBundleIdentifier</key>
		<string>com.shorebird.timeShift</string>
		<key>CFBundleShortVersionString</key>
		<string>1.2.3</string>
		<key>CFBundleVersion</key>
		<string>1</string>
	</dict>
	<key>ArchiveVersion</key>
	<integer>2</integer>
	<key>Name</key>
	<string>Runner</string>
	<key>SchemeName</key>
	<string>Runner</string>
</dict>
</plist>''');
        });

        test('returns version number from plist', () async {
          expect(
            await runWithOverrides(
              () =>
                  releaser.getReleaseVersion(releaseArtifactRoot: appDirectory),
            ),
            equals('1.2.3+1'),
          );
        });
      });
    });

    group('uploadReleaseArtifacts', () {
      const appId = 'appId';
      const releaseVersion = '1.0.0';
      const flutterRevision = 'deadbeef';
      const flutterVersion = '3.22.0';
      const codesign = true;
      const podfileLockContent = 'podfile-lock';

      final release = Release(
        id: 42,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        displayName: '1.2.3+1',
        platforms: const {},
        createdAt: DateTime(2023),
        updatedAt: DateTime(2023),
      );

      late Directory appDirectory;

      setUp(() {
        when(() => argResults['codesign']).thenReturn(codesign);
        when(
          () => shorebirdEnv.getShorebirdProjectRoot(),
        ).thenReturn(projectRoot);

        appDirectory = Directory.systemTemp.createTempSync();

        when(
          () => artifactManager.getMacOSAppDirectory(),
        ).thenReturn(appDirectory);
        when(
          () => codePushClientWrapper.createMacosReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            appPath: any(named: 'appPath'),
            podfileLockHash: any(named: 'podfileLockHash'),
          ),
        ).thenAnswer((_) async => {});

        when(
          () => shorebirdEnv.macosPodfileLockHash,
        ).thenReturn('${sha256.convert(utf8.encode(podfileLockContent))}');
      });

      group('when app directory does not exist', () {
        setUp(() {
          when(() => artifactManager.getMacOSAppDirectory()).thenReturn(null);
        });

        test('exits with an error saying the .app was not found', () async {
          await expectLater(
            () => runWithOverrides(
              () => releaser.uploadReleaseArtifacts(
                release: release,
                appId: appId,
              ),
            ),
            exitsWithError(
              message:
                  'Unable to find the .app directory in the macOS build '
                  'output.',
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      test('forwards call to codePushClientWrapper', () async {
        await runWithOverrides(
          () => releaser.uploadReleaseArtifacts(release: release, appId: appId),
        );

        verify(
          () => codePushClientWrapper.createMacosReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            appPath: appDirectory.path,
            podfileLockHash:
                '${sha256.convert(utf8.encode(podfileLockContent))}',
          ),
        ).called(1);
      });

      group('when obfuscation map exists', () {
        setUp(() {
          // Create the obfuscation map file at the expected path.
          File(
              p.join(
                projectRoot.path,
                'build',
                'shorebird',
                'obfuscation_map.json',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('{"key": "value"}');
        });

        test('passes obfuscation map path to wrapper', () async {
          await runWithOverrides(
            () => releaser.uploadReleaseArtifacts(
              release: release,
              appId: appId,
            ),
          );

          verify(
            () => codePushClientWrapper.createMacosReleaseArtifacts(
              appId: appId,
              releaseId: release.id,
              appPath: appDirectory.path,
              podfileLockHash:
                  '${sha256.convert(utf8.encode(podfileLockContent))}',
            ),
          ).called(1);
        });
      });
    });

    group('updatedReleaseMetadata', () {
      const flutterRevision = '853d13d954df3b6e9c2f07b72062f33c52a9a64b';
      const operatingSystem = 'macOS';
      const operatingSystemVersion = '11.0.0';
      const xcodeVersion = '123';
      const flutterVersionOverride = '1.2.3';
      const metadata = UpdateReleaseMetadata(
        releasePlatform: ReleasePlatform.macos,
        flutterVersionOverride: flutterVersionOverride,
        includesPublicKey: false,
        environment: BuildEnvironmentMetadata(
          flutterRevision: flutterRevision,
          operatingSystem: operatingSystem,
          operatingSystemVersion: operatingSystemVersion,
          shorebirdVersion: packageVersion,
          shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
          usesShorebirdCodePushPackage: false,
        ),
      );

      setUp(() {
        when(() => xcodeBuild.version()).thenAnswer((_) async => xcodeVersion);
      });

      test('returns expected metadata', () async {
        expect(
          runWithOverrides(() => releaser.updatedReleaseMetadata(metadata)),
          completion(
            const UpdateReleaseMetadata(
              releasePlatform: ReleasePlatform.macos,
              flutterVersionOverride: flutterVersionOverride,
              includesPublicKey: false,
              environment: BuildEnvironmentMetadata(
                flutterRevision: flutterRevision,
                operatingSystem: operatingSystem,
                operatingSystemVersion: operatingSystemVersion,
                shorebirdVersion: packageVersion,
                shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                usesShorebirdCodePushPackage: false,
                xcodeVersion: xcodeVersion,
              ),
            ),
          ),
        );
      });
    });

    group('postReleaseInstructions', () {
      const analyzeSnapshotArtifacts = [
        ShorebirdArtifact.analyzeSnapshotMacosArm64,
        ShorebirdArtifact.analyzeSnapshotMacosX64,
      ];
      late Directory appDirectory;
      late Directory artifactsDirectory;

      setUp(() {
        appDirectory = Directory.systemTemp.createTempSync();
        artifactsDirectory = Directory.systemTemp.createTempSync();
        when(
          () => artifactManager.getMacOSAppDirectory(),
        ).thenReturn(appDirectory);
        for (final artifact in analyzeSnapshotArtifacts) {
          when(
            () => shorebirdArtifacts.getArtifactPath(artifact: artifact),
          ).thenReturn(p.join(artifactsDirectory.path, artifact.name));
        }
      });

      test('prints xcarchive upload steps', () {
        expect(
          runWithOverrides(() => releaser.postReleaseInstructions),
          contains('macOS app created at ${appDirectory.path}.'),
        );
      });

      test('links to the notarization docs', () {
        expect(
          runWithOverrides(() => releaser.postReleaseInstructions),
          contains(
            'https://docs.shorebird.dev/code-push/release/#notarize-a-macos-app',
          ),
        );
      });

      group(
        'when the engine publishes the macOS analyze_snapshot artifacts',
        () {
          setUp(() {
            for (final artifact in analyzeSnapshotArtifacts) {
              File(p.join(artifactsDirectory.path, artifact.name)).createSync();
            }
          });

          test('does not print the re-signing note', () {
            expect(
              runWithOverrides(() => releaser.postReleaseInstructions),
              isNot(contains('re-signed')),
            );
          });
        },
      );

      group('when the engine does not publish the macOS analyze_snapshot '
          'artifacts', () {
        test('prints the re-signing note', () {
          expect(
            runWithOverrides(() => releaser.postReleaseInstructions),
            allOf(
              contains('may fail to install after the app is re-signed'),
              contains('Flutter 3.47.7 or newer'),
              contains(
                'https://github.com/shorebirdtech/shorebird/issues/3223',
              ),
            ),
          );
        });
      });
    });
  }, testOn: 'mac-os');
}

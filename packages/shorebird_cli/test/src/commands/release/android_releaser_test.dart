import 'dart:io';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/commands/release/android_releaser.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/os/operating_system_interface.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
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
  group(AndroidReleaser, () {
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Doctor doctor;
    late Directory projectRoot;
    late FlavorValidator flavorValidator;
    late ShorebirdLogger logger;
    late OperatingSystemInterface operatingSystemInterface;
    late Progress progress;
    late ShorebirdProcess shorebirdProcess;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late ShorebirdAndroidArtifacts shorebirdAndroidArtifacts;
    late AndroidReleaser androidReleaser;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          doctorRef.overrideWith(() => doctor),
          engineConfigRef.overrideWith(() => const EngineConfig.empty()),
          loggerRef.overrideWith(() => logger),
          osInterfaceRef.overrideWith(() => operatingSystemInterface),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          shorebirdAndroidArtifactsRef.overrideWith(
            () => shorebirdAndroidArtifacts,
          ),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(
        const ArtifactSigningRequest(mode: ReleaseSigningMode.unsigned),
      );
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
      operatingSystemInterface = MockOperatingSystemInterface();
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
      shorebirdProcess = MockShorebirdProcess();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      when(
        () => shorebirdFlutter.patchPublicKeyEncoding(),
      ).thenAnswer((_) async => PatchPublicKeyEncoding.pkcs1);
      shorebirdValidator = MockShorebirdValidator();
      shorebirdAndroidArtifacts = MockShorebirdAndroidArtifacts();

      when(
        () => argResults['target-platform'],
      ).thenReturn(Arch.values.map((a) => a.targetPlatformCliArg).toList());
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);

      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);

      androidReleaser = AndroidReleaser(
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('releaseType', () {
      test('is android', () {
        expect(androidReleaser.releaseType, ReleaseType.android);
      });
    });

    group('minimumFlutterVersion', () {
      test('is 3.24.0', () {
        expect(androidReleaser.minimumFlutterVersion, Version(3, 24, 0));
      });
    });

    group('artifactDisplayName', () {
      test('has expected value', () {
        expect(androidReleaser.artifactDisplayName, 'Android app bundle');
      });
    });

    group('supplement', () {
      test('uploads under the platform supplement names', () {
        expect(androidReleaser.supplementPlatformSubdir, equals('android'));
        expect(
          androidReleaser.supplementArtifactArch,
          equals('android_supplement'),
        );
      });
    });

    group('debugInfoFileNames', () {
      test("names one file per architecture, as Flutter's build does", () {
        expect(
          runWithOverrides(() => androidReleaser.debugInfoFileNames),
          equals({
            Arch.arm32: 'app.android-arm.symbols',
            Arch.arm64: 'app.android-arm64.symbols',
            Arch.x86_64: 'app.android-x64.symbols',
          }),
        );
      });
    });

    group('architectures', () {
      test('returns all architectures by default', () {
        final architectures = runWithOverrides(
          () => androidReleaser.architectures,
        );
        expect(architectures, equals(Arch.values.toSet()));
      });

      test('throws exception when unknown platform is provided', () {
        when(
          () => argResults['target-platform'],
        ).thenReturn(['android-arm', 'unknown-platform']);
        expect(
          () => runWithOverrides(() => androidReleaser.architectures),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'toString',
              contains('Unknown target platform: unknown-platform'),
            ),
          ),
        );
      });
    });

    group('assertPreconditions', () {
      setUp(() {
        when(
          () => doctor.androidCommandValidators,
        ).thenReturn([flavorValidator]);
        when(flavorValidator.validate).thenAnswer((_) async => []);
      });

      group('when validation fails', () {
        setUp(() {
          final exception = ValidationFailedException();
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
            ),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final exception = ValidationFailedException();
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
            ),
          ).thenThrow(exception);
          await expectLater(
            () => runWithOverrides(androidReleaser.assertPreconditions),
            exitsWithCode(exception.exitCode),
          );
          verify(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: true,
              checkShorebirdInitialized: true,
              validators: [flavorValidator],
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
            () => runWithOverrides(androidReleaser.assertArgsAreValid),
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

      group('when split-per-abi is true', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
          when(() => argResults['split-per-abi']).thenReturn(true);
        });

        test(
          'exits with an error saying split-per-abi is unsupported',
          () async {
            await expectLater(
              () => runWithOverrides(androidReleaser.assertArgsAreValid),
              exitsWithError(
                message: startsWith(
                  'Shorebird does not support --split-per-abi',
                ),
                hint: startsWith('Re-run without --split-per-abi.'),
                exitCode: ExitCode.unavailable,
              ),
            );
          },
        );
      });

      group('when arguments are valid', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
          when(() => argResults['split-per-abi']).thenReturn(false);
        });

        test('returns normally', () {
          expect(
            () => runWithOverrides(androidReleaser.assertArgsAreValid),
            returnsNormally,
          );
        });
      });

      group('when building an aab', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('aab');
          when(() => argResults['split-per-abi']).thenReturn(false);
        });

        test('returns normally', () async {
          await expectLater(
            runWithOverrides(androidReleaser.assertArgsAreValid),
            completes,
          );
        });
      });
    });

    group('buildReleaseArtifacts', () {
      late File aabFile;

      setUp(() {
        aabFile = File('');
        when(() => argResults['artifact']).thenReturn('aab');
        when(
          () => artifactBuilder.buildAppBundle(
            flavor: any(named: 'flavor'),
            target: any(named: 'target'),
            targetPlatforms: any(named: 'targetPlatforms'),
            args: any(named: 'args'),
          ),
        ).thenAnswer((_) async => aabFile);
        when(
          () => artifactBuilder.buildApk(
            flavor: any(named: 'flavor'),
            target: any(named: 'target'),
            targetPlatforms: any(named: 'targetPlatforms'),
            args: any(named: 'args'),
          ),
        ).thenAnswer((_) async => File(''));
        when(
          () => shorebirdAndroidArtifacts.findAab(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(aabFile);
      });

      group('when platform was specified via arg results rest', () {
        setUp(() {
          when(() => argResults.rest).thenReturn(['android', '--verbose']);
        });

        test('returns the path to the aab', () async {
          final result = await runWithOverrides(
            () => androidReleaser.buildReleaseArtifacts(),
          );
          expect(result, aabFile);
          verify(
            () => artifactBuilder.buildAppBundle(
              targetPlatforms: Arch.values,
              args: ['--verbose'],
            ),
          ).called(1);
        });
      });

      test('returns the path to the aab', () async {
        final result = await runWithOverrides(
          () => androidReleaser.buildReleaseArtifacts(),
        );
        expect(result, aabFile);
        verify(
          () => artifactBuilder.buildAppBundle(
            targetPlatforms: Arch.values,
            args: [],
          ),
        ).called(1);
      });

      test('does not built apk by default', () async {
        await runWithOverrides(() => androidReleaser.buildReleaseArtifacts());
        verifyNever(
          () => artifactBuilder.buildApk(
            flavor: any(named: 'flavor'),
            target: any(named: 'target'),
            targetPlatforms: any(named: 'targetPlatforms'),
            args: any(named: 'args'),
          ),
        );
      });

      group('when apk is requested', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
        });

        test('builds apk', () async {
          await runWithOverrides(() => androidReleaser.buildReleaseArtifacts());
          verify(() => logger.info('Building APK')).called(1);
          verify(
            () => artifactBuilder.buildApk(
              targetPlatforms: Arch.values,
              args: [],
            ),
          ).called(1);
        });
      });

      group('when --obfuscate is passed', () {
        setUp(() {
          when(() => argResults['obfuscate']).thenReturn(true);
          when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
          when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
          when(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: any(named: 'platform'),
              flutterRevision: any(named: 'flutterRevision'),
            ),
          ).thenAnswer((_) async => false);
          // Simulate the build creating the obfuscation map.
          when(
            () => artifactBuilder.buildAppBundle(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
            ),
          ).thenAnswer((_) async {
            File(
                p.join(
                  projectRoot.path,
                  'build',
                  'shorebird',
                  'obfuscation_map.json',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync('{}');
            return aabFile;
          });
        });

        test('injects --save-obfuscation-map into build args', () async {
          await runWithOverrides(androidReleaser.buildReleaseArtifacts);

          final args =
              verify(
                    () => artifactBuilder.buildAppBundle(
                      flavor: any(named: 'flavor'),
                      target: any(named: 'target'),
                      targetPlatforms: any(named: 'targetPlatforms'),
                      args: captureAny(named: 'args'),
                    ),
                  ).captured.single
                  as List<String>;
          expect(
            args,
            contains(
              startsWith(
                '--extra-gen-snapshot-options=--save-obfuscation-map=',
              ),
            ),
          );
          verify(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: ReleasePlatform.android,
              flutterRevision: 'deadbeef',
            ),
          ).called(1);
        });

        test('logs detail about map location', () async {
          await runWithOverrides(androidReleaser.buildReleaseArtifacts);

          verify(
            () => logger.detail(
              any(that: startsWith('Obfuscation map saved to')),
            ),
          ).called(1);
        });
      });

      group('with flavor and target', () {
        const flavor = 'my-flavor';
        const target = 'my-target';

        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
          androidReleaser = AndroidReleaser(
            argResults: argResults,
            flavor: flavor,
            target: target,
          );
        });

        test('builds artifacts with flavor and target', () async {
          await runWithOverrides(() => androidReleaser.buildReleaseArtifacts());
          verify(
            () => artifactBuilder.buildAppBundle(
              flavor: flavor,
              target: target,
              targetPlatforms: Arch.values,
              args: [],
            ),
          ).called(1);
          verify(
            () => artifactBuilder.buildApk(
              flavor: flavor,
              target: target,
              targetPlatforms: Arch.values,
              args: [],
            ),
          ).called(1);
        });
      });

      group('when a patch signing key path is provided', () {
        const base64PublicKey = 'base64PublicKey';

        setUp(() {
          final patchSigningPublicKeyFile = File(
            p.join(
              Directory.systemTemp.createTempSync().path,
              'patch-signing-public-key.pem',
            ),
          )..createSync(recursive: true);
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(patchSigningPublicKeyFile.path);
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);

          when(
            () => artifactBuilder.buildAppBundle(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async => aabFile);
          when(
            () => artifactBuilder.buildApk(
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async => File(''));

          when(
            () => codeSigner.base64PublicKeyFromPem(
              any(),
              encoding: PatchPublicKeyEncoding.pkcs1,
            ),
          ).thenReturn(base64PublicKey);
        });

        test(
          'encodes the patch signing public key and forward it to buildAab',
          () async {
            await runWithOverrides(
              () => androidReleaser.buildReleaseArtifacts(),
            );

            verify(
              () => artifactBuilder.buildAppBundle(
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                targetPlatforms: any(named: 'targetPlatforms'),
                args: any(named: 'args'),
                base64PublicKey: base64PublicKey,
              ),
            ).called(1);
          },
        );

        group('when building apk', () {
          setUp(() {
            when(() => argResults['artifact']).thenReturn('apk');
          });

          test(
            'encodes the patch signing public key and forward it to buildApk',
            () async {
              await runWithOverrides(
                () => androidReleaser.buildReleaseArtifacts(),
              );

              verify(
                () => artifactBuilder.buildAppBundle(
                  flavor: any(named: 'flavor'),
                  target: any(named: 'target'),
                  targetPlatforms: any(named: 'targetPlatforms'),
                  args: any(named: 'args'),
                  base64PublicKey: base64PublicKey,
                ),
              ).called(1);

              verify(
                () => artifactBuilder.buildApk(
                  flavor: any(named: 'flavor'),
                  target: any(named: 'target'),
                  targetPlatforms: any(named: 'targetPlatforms'),
                  args: any(named: 'args'),
                  base64PublicKey: base64PublicKey,
                ),
              ).called(1);
            },
          );
        });
      });
    });

    group('getReleaseVersion', () {
      const releaseVersion = '1.0.0';
      setUp(() {
        when(
          () => shorebirdAndroidArtifacts.extractReleaseVersionFromAppBundle(
            any(),
          ),
        ).thenAnswer((_) async => releaseVersion);
      });

      test('returns value from artifactManager', () async {
        final releaseArtifactRoot = Directory('');
        final result = await runWithOverrides(
          () => androidReleaser.getReleaseVersion(
            releaseArtifactRoot: releaseArtifactRoot,
          ),
        );
        expect(result, releaseVersion);
        verify(
          () => shorebirdAndroidArtifacts.extractReleaseVersionFromAppBundle(
            releaseArtifactRoot.path,
          ),
        ).called(1);
      });

      group('when the version name has characters iOS versions cannot', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.extractReleaseVersionFromAppBundle(
              any(),
            ),
          ).thenAnswer((_) async => '1.0.0-stage+1');
        });

        test('explains it when the app has an iOS project', () async {
          Directory(p.join(projectRoot.path, 'ios')).createSync();
          await runWithOverrides(
            () => androidReleaser.getReleaseVersion(
              releaseArtifactRoot: Directory(''),
            ),
          );
          verify(
            () => logger.info(
              any(
                that: contains(
                  "Android's version name 1.0.0-stage has characters iOS "
                  "versions can't",
                ),
              ),
            ),
          ).called(1);
        });

        test('explains nothing when the app has no iOS project', () async {
          await runWithOverrides(
            () => androidReleaser.getReleaseVersion(
              releaseArtifactRoot: Directory(''),
            ),
          );
          verifyNever(() => logger.info(any(that: contains('version name'))));
        });
      });

      group('when the version name is empty', () {
        test('explains nothing', () async {
          when(
            () => shorebirdAndroidArtifacts.extractReleaseVersionFromAppBundle(
              any(),
            ),
          ).thenAnswer((_) async => '+4280');
          Directory(p.join(projectRoot.path, 'ios')).createSync();
          await runWithOverrides(
            () => androidReleaser.getReleaseVersion(
              releaseArtifactRoot: Directory(''),
            ),
          );
          verifyNever(() => logger.info(any(that: contains('version name'))));
        });
      });

      group('when the version name is only digits and dots', () {
        test('explains nothing', () async {
          Directory(p.join(projectRoot.path, 'ios')).createSync();
          await runWithOverrides(
            () => androidReleaser.getReleaseVersion(
              releaseArtifactRoot: Directory(''),
            ),
          );
          verifyNever(() => logger.info(any(that: contains('version name'))));
        });
      });

      group('when artifactManager throws exception', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.extractReleaseVersionFromAppBundle(
              any(),
            ),
          ).thenThrow(Exception('oops'));
        });

        test('fails progress and exits with the error', () async {
          await expectLater(
            () => runWithOverrides(
              () => androidReleaser.getReleaseVersion(
                releaseArtifactRoot: Directory(''),
              ),
            ),
            exitsWithError(
              message:
                  'Unable to read the release version from the app bundle: '
                  'Exception: oops',
              exitCode: ExitCode.software,
            ),
          );
          verify(() => progress.fail()).called(1);
        });
      });
    });

    group('uploadReleaseArtifacts', () {
      const releaseVersion = '1.0.0';
      const appId = 'appId';
      const flutterRevision = 'deadbeef';
      const flutterVersion = '3.22.1';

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

      late File aabFile;

      setUp(() {
        aabFile = File(p.join(projectRoot.path, 'app.aab'))..createSync();

        when(
          () => codePushClientWrapper.createAndroidReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            projectRoot: any(named: 'projectRoot'),
            aabPath: any(named: 'aabPath'),
            platform: any(named: 'platform'),
            architectures: any(named: 'architectures'),
            flavor: any(named: 'flavor'),
            signing: any(named: 'signing'),
          ),
        ).thenAnswer((_) async => {Arch.arm64});
        when(
          () => shorebirdAndroidArtifacts.findAab(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(aabFile);
      });

      test('records how the build is signed on its artifacts', () async {
        const signing = ArtifactSigningRequest(
          mode: ReleaseSigningMode.managed,
          keyId: 7,
        );
        androidReleaser.signing = signing;
        await runWithOverrides(
          () => androidReleaser.uploadReleaseArtifacts(
            appId: appId,
            release: release,
          ),
        );
        verify(
          () => codePushClientWrapper.createAndroidReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            projectRoot: projectRoot.path,
            aabPath: aabFile.path,
            platform: ReleasePlatform.android,
            architectures: Arch.values,
            flavor: androidReleaser.flavor,
            signing: signing,
          ),
        ).called(1);
      });

      test(
        'calls codePushClientWrapper.createAndroidReleaseArtifacts',
        () async {
          await runWithOverrides(
            () => androidReleaser.uploadReleaseArtifacts(
              appId: appId,
              release: release,
            ),
          );
          verify(
            () => codePushClientWrapper.createAndroidReleaseArtifacts(
              appId: appId,
              releaseId: release.id,
              projectRoot: projectRoot.path,
              aabPath: aabFile.path,
              platform: ReleasePlatform.android,
              architectures: Arch.values,
              flavor: androidReleaser.flavor,
            ),
          ).called(1);
        },
      );

      test(
        'narrows builtArchitectures to the ABIs the bundle packaged',
        () async {
          when(
            () => argResults['target-platform'],
          ).thenReturn(
            Arch.values.map((a) => a.targetPlatformCliArg).toList(),
          );
          expect(
            runWithOverrides(() => androidReleaser.builtArchitectures),
            equals(Arch.values.toSet()),
          );

          await runWithOverrides(
            () => androidReleaser.uploadReleaseArtifacts(
              appId: appId,
              release: release,
            ),
          );

          expect(androidReleaser.builtArchitectures, equals({Arch.arm64}));
        },
      );
    });

    group('updatedReleaseMetadata', () {
      const flutterRevision = '853d13d954df3b6e9c2f07b72062f33c52a9a64b';
      const operatingSystem = 'macos';
      const operatingSystemVersion = '11.0.0';
      const metadata = UpdateReleaseMetadata(
        releasePlatform: ReleasePlatform.android,
        flutterVersionOverride: null,
        includesPublicKey: false,
        environment: BuildEnvironmentMetadata(
          flutterRevision: flutterRevision,
          operatingSystem: operatingSystem,
          operatingSystemVersion: operatingSystemVersion,
          shorebirdVersion: packageVersion,
          shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
          usesShorebirdCodePushPackage: true,
        ),
      );

      group('when an apk is generated', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
        });

        test('returns expected metadata', () async {
          expect(
            runWithOverrides(
              () => androidReleaser.updatedReleaseMetadata(metadata),
            ),
            completion(
              const UpdateReleaseMetadata(
                releasePlatform: ReleasePlatform.android,
                flutterVersionOverride: null,
                generatedApks: true,
                includesPublicKey: false,
                environment: BuildEnvironmentMetadata(
                  flutterRevision: flutterRevision,
                  operatingSystem: operatingSystem,
                  operatingSystemVersion: operatingSystemVersion,
                  shorebirdVersion: packageVersion,
                  shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                  usesShorebirdCodePushPackage: true,
                ),
              ),
            ),
          );
        });
      });

      group('when no apk is generated', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('aab');
        });

        test('returns expected metadata', () async {
          expect(
            runWithOverrides(
              () => androidReleaser.updatedReleaseMetadata(metadata),
            ),
            completion(
              const UpdateReleaseMetadata(
                releasePlatform: ReleasePlatform.android,
                flutterVersionOverride: null,
                generatedApks: false,
                includesPublicKey: false,
                environment: BuildEnvironmentMetadata(
                  flutterRevision: flutterRevision,
                  operatingSystem: operatingSystem,
                  operatingSystemVersion: operatingSystemVersion,
                  shorebirdVersion: packageVersion,
                  shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                  usesShorebirdCodePushPackage: true,
                ),
              ),
            ),
          );
        });
      });
    });

    group('postReleaseInstructions', () {
      const apkPath = 'path/to/app.apk';
      const aabPath = 'path/to/app.aab';

      setUp(() {
        when(
          () => shorebirdAndroidArtifacts.findApk(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(File(apkPath));
        when(
          () => shorebirdAndroidArtifacts.findAab(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(File(aabPath));
      });

      group('when an apk is generated', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('apk');
        });

        test('returns expected instructions', () {
          expect(
            runWithOverrides(() => androidReleaser.postReleaseInstructions),
            '''
Your next step is to upload the app bundle to the Play Store:
${lightCyan.wrap(File(aabPath).path)}

Or distribute the apk:
${lightCyan.wrap(File(apkPath).path)}

For information on uploading to the Play Store, see:
${link(uri: Uri.parse('https://support.google.com/googleplay/android-developer/answer/9859152?hl=en'))}
''',
          );
        });
      });

      group('when no apk is generated', () {
        setUp(() {
          when(() => argResults['artifact']).thenReturn('aab');
        });

        test('returns expected instructions', () {
          expect(
            runWithOverrides(() => androidReleaser.postReleaseInstructions),
            '''
Your next step is to upload the app bundle to the Play Store:
${lightCyan.wrap(File(aabPath).path)}

For information on uploading to the Play Store, see:
${link(uri: Uri.parse('https://support.google.com/googleplay/android-developer/answer/9859152?hl=en'))}
''',
          );
        });
      });
    });
  });
}

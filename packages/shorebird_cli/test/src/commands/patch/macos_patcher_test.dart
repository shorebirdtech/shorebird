import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/apple_build_helpers.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/os/operating_system_interface.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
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
  group(MacosPatcher, () {
    late AotTools aotTools;
    late Apple apple;
    late ArgParser argParser;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Ditto ditto;
    late Doctor doctor;
    late EngineConfig engineConfig;
    late Directory projectRoot;
    late Directory appDirectory;
    late FlavorValidator flavorValidator;
    late ShorebirdLogger logger;
    late OperatingSystemInterface operatingSystemInterface;
    late PatchDiffChecker patchDiffChecker;
    late Progress progress;
    late ShorebirdArtifacts shorebirdArtifacts;
    late ShorebirdProcess shorebirdProcess;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late XcodeBuild xcodeBuild;
    late MacosPatcher patcher;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          aotToolsRef.overrideWith(() => aotTools),
          appleRef.overrideWith(() => apple),
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          dittoRef.overrideWith(() => ditto),
          doctorRef.overrideWith(() => doctor),
          engineConfigRef.overrideWith(() => engineConfig),
          loggerRef.overrideWith(() => logger),
          osInterfaceRef.overrideWith(() => operatingSystemInterface),
          patchDiffCheckerRef.overrideWith(() => patchDiffChecker),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdArtifactsRef.overrideWith(() => shorebirdArtifacts),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          xcodeBuildRef.overrideWith(() => xcodeBuild),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(ShorebirdArtifact.analyzeSnapshotMacosArm64);
      registerFallbackValue(const AppleArchiveDiffer());
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.macos);
      registerFallbackValue(ShorebirdArtifact.genSnapshotMacosArm64);
      registerFallbackValue(Uri.parse('https://example.com'));
    });

    setUp(() {
      aotTools = MockAotTools();
      apple = MockApple();
      argParser = MockArgParser();
      argResults = MockArgResults();
      artifactBuilder = MockArtifactBuilder();
      artifactManager = MockArtifactManager();
      codePushClientWrapper = MockCodePushClientWrapper();
      ditto = MockDitto();
      codeSigner = MockCodeSigner();
      when(
        () => codeSigner.canonicalPublicKeyPem(any()),
      ).thenAnswer(
        (invocation) => invocation.positionalArguments.single as String,
      );
      doctor = MockDoctor();
      engineConfig = MockEngineConfig();
      flavorValidator = MockFlavorValidator();
      operatingSystemInterface = MockOperatingSystemInterface();
      patchDiffChecker = MockPatchDiffChecker();
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
      shorebirdArtifacts = MockShorebirdArtifacts();
      shorebirdProcess = MockShorebirdProcess();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();
      xcodeBuild = MockXcodeBuild();

      when(() => argParser.options).thenReturn({});

      when(() => argResults.options).thenReturn([]);
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);

      when(
        () => ditto.archive(
          source: any(named: 'source'),
          destination: any(named: 'destination'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => ditto.extract(
          source: any(named: 'source'),
          destination: any(named: 'destination'),
        ),
      ).thenAnswer((_) async {});

      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);
      when(
        () => shorebirdEnv.buildDirectory,
      ).thenReturn(Directory(p.join(projectRoot.path, 'build')));
      when(
        () => shorebirdEnv.flutterRevision,
      ).thenReturn('5c1dcc19ebcee3565c65262dd95970186e4d81cc');
      when(() => shorebirdEnv.macosPodfileLockHash).thenReturn(null);
      when(
        () => shorebirdEnv.macosPackageResolvedHash,
      ).thenReturn(ShorebirdEnv.noFileHash);
      when(
        () => shorebirdEnv.macosNativePluginsHash,
      ).thenReturn(ShorebirdEnv.noFileHash);

      appDirectory = Directory(
        p.join(
          projectRoot.path,
          'build',
          'macos',
          'Build',
          'Products',
          'Release',
          'my.app',
        ),
      )..createSync(recursive: true);
      when(
        () => artifactManager.getMacOSAppDirectory(),
      ).thenReturn(appDirectory);

      patcher = MacosPatcher(
        argParser: argParser,
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('primaryReleaseArtifactArch', () {
      test('is "app"', () {
        expect(patcher.primaryReleaseArtifactArch, 'app');
      });
    });

    group('supplementaryReleaseArtifactArch', () {
      test('is "macos_supplement"', () {
        expect(
          patcher.supplementaryReleaseArtifactArch,
          'macos_supplement',
        );
      });
    });

    group('debugInfoFileNames', () {
      test('names one file per architecture the patch build writes', () {
        expect(
          patcher.debugInfoFileNames,
          equals({
            Arch.arm64: 'app.darwin-arm64.symbols',
            Arch.x86_64: 'app.darwin-x86_64.symbols',
          }),
        );
      });
    });

    group('releaseType', () {
      test('is ReleaseType.macos', () {
        expect(patcher.releaseType, ReleaseType.macos);
      });
    });

    group('minimumFlutterVersion', () {
      test('is minimumSupportedMacosFlutterVersion', () {
        expect(
          patcher.minimumFlutterVersion,
          minimumSupportedMacosFlutterVersion,
        );
      });
    });

    group('assertArgsAreValid', () {
      group('when --no-codesign is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('codesign')).thenReturn(true);
          when(() => argResults['codesign']).thenReturn(false);
        });

        test('exits with an error saying the flag is unsupported', () async {
          await expectLater(
            () => runWithOverrides(patcher.assertArgsAreValid),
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
            runWithOverrides(patcher.assertArgsAreValid),
            completes,
          );
        });
      });
    });

    group('assertPreconditions', () {
      setUp(() {
        when(() => doctor.macosCommandValidators).thenReturn([flavorValidator]);
      });

      test('leaves the executable memory entitlement to the build', () {
        when(() => doctor.macosCommandValidators).thenReturn([
          MacosEntitlementsValidator(),
          flavorValidator,
        ]);
        final validators = runWithOverrides(
          () => patcher.applePlatformValidators,
        );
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

      group('when validation succeeds', () {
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
          ).thenAnswer((_) async {});
        });

        test('returns normally', () async {
          await expectLater(
            () => runWithOverrides(patcher.assertPreconditions),
            returnsNormally,
          );
        });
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
              supportedOperatingSystems: any(
                named: 'supportedOperatingSystems',
              ),
            ),
          ).thenThrow(exception);
          await expectLater(
            () => runWithOverrides(patcher.assertPreconditions),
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

    group('assertUnpatchableDiffs', () {
      const podfileLockHash = 'podfile-lock-hash';

      setUp(() {
        when(
          () => shorebirdEnv.macosPodfileLockHash,
        ).thenReturn(podfileLockHash);
      });

      group('when no native changes are detected', () {
        const noChangeDiffStatus = DiffStatus(
          hasAssetChanges: false,
          hasNativeChanges: false,
        );

        setUp(() {
          when(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: any(named: 'localArchive'),
              releaseArchive: any(named: 'releaseArchive'),
              archiveDiffer: any(named: 'archiveDiffer'),
              allowAssetChanges: any(named: 'allowAssetChanges'),
              allowNativeChanges: any(named: 'allowNativeChanges'),
              bundleAssets: any(named: 'bundleAssets'),
              confirmAssetChanges: any(named: 'confirmAssetChanges'),
              warnOnlyOnNativeDiffsInCi: any(
                named: 'warnOnlyOnNativeDiffsInCi',
              ),
              nativeChangeWarning: any(named: 'nativeChangeWarning'),
            ),
          ).thenAnswer((_) async => noChangeDiffStatus);
        });

        test(
          'returns diff status without warning when Podfile.lock matches',
          () async {
            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.macos,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: podfileLockHash,
              canSideload: true,
            );

            final diffStatus = await runWithOverrides(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: File(''),
                patchArchive: File(''),
              ),
            );
            expect(diffStatus, equals(noChangeDiffStatus));
            verifyNever(() => logger.warn(any()));
            verifyNever(() => logger.info(any()));
          },
        );

        test(
          'logs informational note and does not fail when Podfile.lock changed '
          'but compiled native binaries are identical',
          () async {
            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.macos,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: 'non-matching podfile-lock-hash',
              canSideload: true,
            );

            final diffStatus = await runWithOverrides(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: File(''),
                patchArchive: File(''),
              ),
            );
            expect(diffStatus, equals(noChangeDiffStatus));
            verify(
              () => logger.info(
                'Your macos/Podfile.lock changed from the release, but all '
                'compiled native binaries are identical.',
              ),
            ).called(1);
            verifyNever(() => logger.warn(any()));
          },
        );

        test('names every dependency that changed in the note', () async {
          when(
            () => shorebirdEnv.macosPackageResolvedHash,
          ).thenReturn('new-package-resolved-hash');
          when(
            () => shorebirdEnv.macosNativePluginsHash,
          ).thenReturn('new-native-plugins-hash');

          await runWithOverrides(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: const ReleaseArtifact(
                id: 0,
                releaseId: 0,
                arch: 'aarch64',
                platform: ReleasePlatform.macos,
                hash: '#',
                size: 42,
                url: 'https://example.com',
                podfileLockHash: podfileLockHash,
                packageResolvedHash: 'package-resolved-hash',
                nativePluginsHash: 'native-plugins-hash',
                canSideload: true,
              ),
              releaseArchive: File(''),
              patchArchive: File(''),
            ),
          );

          verify(
            () => logger.info(
              'Your '
              'macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved '
              'and Flutter plugins with native code changed from the release, '
              'but all compiled native binaries are identical.',
            ),
          ).called(1);
          verifyNever(() => logger.warn(any()));
        });

        test('forwards bundleAssets and confirmAssetChanges', () async {
          patcher
            ..bundleAssets = true
            ..confirmAssetChanges = false;

          const releaseArtifact = ReleaseArtifact(
            id: 0,
            releaseId: 0,
            arch: 'aarch64',
            platform: ReleasePlatform.macos,
            hash: '#',
            size: 42,
            url: 'https://example.com',
            podfileLockHash: podfileLockHash,
            canSideload: true,
          );

          await runWithOverrides(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: releaseArtifact,
              releaseArchive: File(''),
              patchArchive: File(''),
            ),
          );

          verify(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: any(named: 'localArchive'),
              releaseArchive: any(named: 'releaseArchive'),
              archiveDiffer: any(named: 'archiveDiffer'),
              allowAssetChanges: any(named: 'allowAssetChanges'),
              allowNativeChanges: any(named: 'allowNativeChanges'),
              bundleAssets: true,
              confirmAssetChanges: false,
              warnOnlyOnNativeDiffsInCi: true,
            ),
          ).called(1);
        });
      });

      group('when native changes are detected', () {
        const nativeChangeDiffStatus = DiffStatus(
          hasAssetChanges: false,
          hasNativeChanges: true,
        );

        setUp(() {
          when(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: any(named: 'localArchive'),
              releaseArchive: any(named: 'releaseArchive'),
              archiveDiffer: any(named: 'archiveDiffer'),
              allowAssetChanges: any(named: 'allowAssetChanges'),
              allowNativeChanges: any(named: 'allowNativeChanges'),
              bundleAssets: any(named: 'bundleAssets'),
              confirmAssetChanges: any(named: 'confirmAssetChanges'),
              warnOnlyOnNativeDiffsInCi: any(
                named: 'warnOnlyOnNativeDiffsInCi',
              ),
              nativeChangeWarning: any(named: 'nativeChangeWarning'),
            ),
          ).thenAnswer((_) async => nativeChangeDiffStatus);
        });

        test(
          'does not pass Podfile.lock warning when Podfile.lock matches',
          () async {
            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.macos,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: podfileLockHash,
              canSideload: true,
            );

            final diffStatus = await runWithOverrides(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: File(''),
                patchArchive: File(''),
              ),
            );
            expect(diffStatus, equals(nativeChangeDiffStatus));
            verify(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: any(named: 'localArchive'),
                releaseArchive: any(named: 'releaseArchive'),
                archiveDiffer: any(named: 'archiveDiffer'),
                allowAssetChanges: any(named: 'allowAssetChanges'),
                allowNativeChanges: any(named: 'allowNativeChanges'),
                bundleAssets: any(named: 'bundleAssets'),
                confirmAssetChanges: any(named: 'confirmAssetChanges'),
                warnOnlyOnNativeDiffsInCi: true,
              ),
            ).called(1);
            verifyNever(() => logger.warn(any()));
          },
        );

        test(
          'passes Podfile.lock nativeChangeWarning when Podfile.lock also '
          'differs',
          () async {
            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.macos,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: 'non-matching podfile-lock-hash',
              canSideload: true,
            );

            final diffStatus = await runWithOverrides(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: File(''),
                patchArchive: File(''),
              ),
            );
            expect(diffStatus, equals(nativeChangeDiffStatus));
            verify(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: any(named: 'localArchive'),
                releaseArchive: any(named: 'releaseArchive'),
                archiveDiffer: any(named: 'archiveDiffer'),
                allowAssetChanges: any(named: 'allowAssetChanges'),
                allowNativeChanges: any(named: 'allowNativeChanges'),
                bundleAssets: any(named: 'bundleAssets'),
                confirmAssetChanges: any(named: 'confirmAssetChanges'),
                nativeChangeWarning: '''
Your macos/Podfile.lock is different from the one used to build the release.
This may indicate that the patch contains native changes, which cannot be applied with a patch. Proceeding may result in unexpected behavior or crashes.''',
              ),
            ).called(1);
            verifyNever(() => logger.warn(any()));
          },
        );

        test(
          'does not pass Podfile.lock warning when release has no '
          'podfileLockHash',
          () async {
            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.macos,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              canSideload: true,
            );

            final diffStatus = await runWithOverrides(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: File(''),
                patchArchive: File(''),
              ),
            );
            expect(diffStatus, equals(nativeChangeDiffStatus));
            verify(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: any(named: 'localArchive'),
                releaseArchive: any(named: 'releaseArchive'),
                archiveDiffer: any(named: 'archiveDiffer'),
                allowAssetChanges: any(named: 'allowAssetChanges'),
                allowNativeChanges: any(named: 'allowNativeChanges'),
                bundleAssets: any(named: 'bundleAssets'),
                confirmAssetChanges: any(named: 'confirmAssetChanges'),
                warnOnlyOnNativeDiffsInCi: true,
              ),
            ).called(1);
            verifyNever(() => logger.warn(any()));
          },
        );

        group('when release has a Package.resolved hash', () {
          const packageResolvedHash = 'package-resolved-hash';
          const packageResolvedPath =
              'macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved';

          ReleaseArtifact releaseArtifact({
            String? releasePodfileLockHash = podfileLockHash,
            String? releasePackageResolvedHash = packageResolvedHash,
          }) => ReleaseArtifact(
            id: 0,
            releaseId: 0,
            arch: 'aarch64',
            platform: ReleasePlatform.macos,
            hash: '#',
            size: 42,
            url: 'https://example.com',
            podfileLockHash: releasePodfileLockHash,
            packageResolvedHash: releasePackageResolvedHash,
            canSideload: true,
          );

          setUp(() {
            when(() => argResults['allow-native-diffs']).thenReturn(true);
            when(
              () => shorebirdEnv.macosPackageResolvedHash,
            ).thenReturn(packageResolvedHash);
          });

          Future<void> assertUnpatchableDiffs(ReleaseArtifact artifact) =>
              runWithOverrides(
                () => patcher.assertUnpatchableDiffs(
                  releaseArtifact: artifact,
                  releaseArchive: File(''),
                  patchArchive: File(''),
                ),
              );

          void verifyNativeChangeWarning(String? warning) => verify(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: any(named: 'localArchive'),
              releaseArchive: any(named: 'releaseArchive'),
              archiveDiffer: any(named: 'archiveDiffer'),
              allowAssetChanges: any(named: 'allowAssetChanges'),
              allowNativeChanges: any(named: 'allowNativeChanges'),
              bundleAssets: any(named: 'bundleAssets'),
              confirmAssetChanges: any(named: 'confirmAssetChanges'),
              // A known dependency change still blocks the patch in CI.
              warnOnlyOnNativeDiffsInCi: warning == null,
              nativeChangeWarning: warning,
            ),
          ).called(1);

          void verifyWarned(String differences) => verifyNativeChangeWarning(
            '''
$differences
This may indicate that the patch contains native changes, which cannot be applied with a patch. Proceeding may result in unexpected behavior or crashes.''',
          );

          test('does not warn when both hashes match', () async {
            await assertUnpatchableDiffs(releaseArtifact());
            verifyNativeChangeWarning(null);
          });

          test('names Package.resolved when only it changed', () async {
            when(
              () => shorebirdEnv.macosPackageResolvedHash,
            ).thenReturn('changed-package-resolved-hash');
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'Your $packageResolvedPath is different from the one used to '
              'build the release.',
            );
          });

          test('names both in one warning when both changed', () async {
            when(
              () => shorebirdEnv.macosPackageResolvedHash,
            ).thenReturn('changed-package-resolved-hash');
            await assertUnpatchableDiffs(
              releaseArtifact(releasePodfileLockHash: 'old-podfile-lock-hash'),
            );
            verifyWarned(
              '''
Your macos/Podfile.lock is different from the one used to build the release.
Your $packageResolvedPath is different from the one used to build the release.''',
            );
          });

          test('says Package.resolved is gone', () async {
            when(
              () => shorebirdEnv.macosPackageResolvedHash,
            ).thenReturn(ShorebirdEnv.noFileHash);
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'This project has no $packageResolvedPath, but the release was '
              'built with one.',
            );
          });

          test('says Podfile.lock is gone', () async {
            when(() => shorebirdEnv.macosPodfileLockHash).thenReturn(null);
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'This project has no macos/Podfile.lock, but the release was '
              'built with one.',
            );
          });

          test('says Package.resolved is new', () async {
            await assertUnpatchableDiffs(
              releaseArtifact(
                releasePackageResolvedHash: ShorebirdEnv.noFileHash,
              ),
            );
            verifyWarned(
              'This project has a $packageResolvedPath, but the release was '
              'built without one.',
            );
          });

          test('says Podfile.lock is new', () async {
            await assertUnpatchableDiffs(
              releaseArtifact(releasePodfileLockHash: null),
            );
            verifyWarned(
              'This project has a macos/Podfile.lock, but the release was '
              'built without one.',
            );
          });

          test(
            'checks only Podfile.lock for a release made by an older CLI',
            () async {
              when(
                () => shorebirdEnv.macosPackageResolvedHash,
              ).thenReturn('changed-package-resolved-hash');
              await assertUnpatchableDiffs(
                releaseArtifact(releasePackageResolvedHash: null),
              );
              verifyNativeChangeWarning(null);
            },
          );

          group('when the release recorded its native plugins', () {
            const pluginHash = 'native-plugins-hash';

            ReleaseArtifact withPlugins(String hash) => ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: releaseArtifact().platform,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: podfileLockHash,
              packageResolvedHash: packageResolvedHash,
              nativePluginsHash: hash,
              canSideload: true,
            );

            setUp(() {
              when(
                () => shorebirdEnv.macosNativePluginsHash,
              ).thenReturn(pluginHash);
            });

            test('does not warn when the plugins match', () async {
              await assertUnpatchableDiffs(withPlugins(pluginHash));
              verifyNativeChangeWarning(null);
            });

            test('warns when the plugins changed', () async {
              await assertUnpatchableDiffs(withPlugins('old-plugin-hash'));
              verifyWarned(
                '''The Flutter plugins with native code in this project, or their versions, are different from the ones used to build the release.''',
              );
            });

            test('warns when the app no longer has any', () async {
              when(
                () => shorebirdEnv.macosNativePluginsHash,
              ).thenReturn(ShorebirdEnv.noFileHash);
              await assertUnpatchableDiffs(withPlugins(pluginHash));
              verifyWarned(
                '''This project has no Flutter plugins with native code, but the release was built with some.''',
              );
            });

            test('warns when the release had none', () async {
              await assertUnpatchableDiffs(
                withPlugins(ShorebirdEnv.noFileHash),
              );
              verifyWarned(
                '''This project has Flutter plugins with native code, but the release was built without any.''',
              );
            });

            test(
              'skips the check for a release that did not record it',
              () async {
                await assertUnpatchableDiffs(releaseArtifact());
                verifyNativeChangeWarning(null);
              },
            );
          });

          group('when the release had no Podfile.lock', () {
            test('checks Package.resolved alone', () async {
              when(() => shorebirdEnv.macosPodfileLockHash).thenReturn(null);
              when(
                () => shorebirdEnv.macosPackageResolvedHash,
              ).thenReturn('changed-package-resolved-hash');
              await assertUnpatchableDiffs(
                releaseArtifact(releasePodfileLockHash: null),
              );
              verifyWarned(
                'Your $packageResolvedPath is different from the one used to '
                'build the release.',
              );
            });
          });
        });
      });
    });

    group('buildPatchArtifact', () {
      setUp(() {
        when(
          () => ditto.archive(
            source: any(named: 'source'),
            destination: any(named: 'destination'),
          ),
        ).thenAnswer((invocation) async {
          File(
            invocation.namedArguments[#destination] as String,
          ).createSync(recursive: true);
        });
      });

      group('when the executable memory entitlement is missing', () {
        setUp(() {
          when(
            () => shorebirdEnv.getFlutterProjectRoot(),
          ).thenReturn(projectRoot);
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

        test("fails before building with the release's Flutter before "
            '3.50.1', () async {
          when(
            () => shorebirdFlutter.getVersion(),
          ).thenAnswer((_) async => Version(3, 50, 0));
          await expectLater(
            () => runWithOverrides(patcher.buildPatchArtifact),
            throwsA(isA<CommandError>()),
          );
          verifyNever(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          );
        });
      });

      group('when build fails with exception', () {
        final exception = Exception('Build failed');
        setUp(() {
          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          ).thenThrow(exception);
        });

        test('throws exception', () async {
          await expectLater(
            () => runWithOverrides(patcher.buildPatchArtifact),
            throwsA(exception),
          );
        });
      });

      group('when elf aot snapshot build fails', () {
        const exception = FileSystemException('error');
        setUp(() {
          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          ).thenAnswer(
            (_) async =>
                AppleBuildResult(kernelFile: File('/path/to/app.dill')),
          );
          when(
            () => artifactBuilder.buildElfAotSnapshot(
              appDillPath: any(named: 'appDillPath'),
              outFilePath: any(named: 'outFilePath'),
              genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              additionalArgs: any(named: 'additionalArgs'),
            ),
          ).thenThrow(exception);
        });

        test('throws exception', () async {
          await expectLater(
            () => runWithOverrides(patcher.buildPatchArtifact),
            throwsA(exception),
          );
        });
      });

      group('when build fails to produce arm64 aot snapshot', () {
        setUp(() {
          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          ).thenAnswer(
            (_) async =>
                AppleBuildResult(kernelFile: File('/path/to/app.dill')),
          );
          when(
            () => artifactBuilder.buildElfAotSnapshot(
              appDillPath: any(named: 'appDillPath'),
              outFilePath: any(named: 'outFilePath'),
              genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              additionalArgs: any(named: 'additionalArgs'),
            ),
          ).thenAnswer((invocation) async {
            final file = File(
              invocation.namedArguments[#outFilePath] as String,
            );
            if (!file.path.contains('arm64')) {
              file.createSync(recursive: true);
            }
            return file;
          });
        });

        test('exits with an error naming the snapshot', () async {
          await expectLater(
            runWithOverrides(patcher.buildPatchArtifact),
            throwsA(
              isCommandError(
                message: 'Failed to build the arm64 AOT snapshot.',
                hint: 'Re-run with --verbose to see the build output.',
                exitCode: ExitCode.software,
              ),
            ),
          );
        });
      });

      group('when build fails to produce x64 aot snapshot', () {
        setUp(() {
          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          ).thenAnswer(
            (_) async =>
                AppleBuildResult(kernelFile: File('/path/to/app.dill')),
          );
          when(
            () => artifactBuilder.buildElfAotSnapshot(
              appDillPath: any(named: 'appDillPath'),
              outFilePath: any(named: 'outFilePath'),
              genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              additionalArgs: any(named: 'additionalArgs'),
            ),
          ).thenAnswer((invocation) async {
            final file = File(
              invocation.namedArguments[#outFilePath] as String,
            );
            if (!file.path.contains('x64')) {
              file.createSync(recursive: true);
            }
            return file;
          });
        });

        test('exits with an error naming the snapshot', () async {
          await expectLater(
            runWithOverrides(patcher.buildPatchArtifact),
            throwsA(
              isCommandError(
                message: 'Failed to build the x64 AOT snapshot.',
                hint: 'Re-run with --verbose to see the build output.',
                exitCode: ExitCode.software,
              ),
            ),
          );
        });
      });

      group('when --split-debug-info is specified', () {
        late Directory splitDebugInfo;

        setUp(() {
          final tempDir = Directory.systemTemp.createTempSync();
          splitDebugInfo = Directory(p.join(tempDir.path, 'debug'));
          when(
            () => argResults.wasParsed(CommonArguments.splitDebugInfoArg.name),
          ).thenReturn(true);
          when(
            () => argResults[CommonArguments.splitDebugInfoArg.name],
          ).thenReturn(splitDebugInfo.path);

          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
            ),
          ).thenAnswer(
            (_) async =>
                AppleBuildResult(kernelFile: File('/path/to/app.dill')),
          );
          when(
            () => artifactBuilder.buildElfAotSnapshot(
              appDillPath: any(named: 'appDillPath'),
              outFilePath: any(named: 'outFilePath'),
              genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              additionalArgs: any(named: 'additionalArgs'),
            ),
          ).thenAnswer((invocation) async {
            final file = File(
              invocation.namedArguments[#outFilePath] as String,
            );
            if (!file.path.contains('x64')) {
              file.createSync(recursive: true);
            }
            return file;
          });
        });

        test('creates the directory', () async {
          expect(splitDebugInfo.existsSync(), isFalse);

          try {
            await runWithOverrides(patcher.buildPatchArtifact);
          } on Exception catch (_) {
            // swallow exception
          }

          expect(splitDebugInfo.existsSync(), isTrue);
        });

        test('writes each architecture its own symbols file', () async {
          try {
            await runWithOverrides(patcher.buildPatchArtifact);
          } on Exception catch (_) {
            // swallow exception
          }

          List<String> argsFor(ShorebirdArtifact artifact) =>
              verify(
                    () => artifactBuilder.buildElfAotSnapshot(
                      appDillPath: any(named: 'appDillPath'),
                      outFilePath: any(named: 'outFilePath'),
                      genSnapshotArtifact: artifact,
                      additionalArgs: captureAny(named: 'additionalArgs'),
                    ),
                  ).captured.single
                  as List<String>;

          expect(
            argsFor(ShorebirdArtifact.genSnapshotMacosArm64),
            contains(
              '--save-debugging-info=${p.join(
                splitDebugInfo.absolute.path,
                'app.darwin-arm64.symbols',
              )}',
            ),
          );
          expect(
            argsFor(ShorebirdArtifact.genSnapshotMacosX64),
            contains(
              '--save-debugging-info=${p.join(
                splitDebugInfo.absolute.path,
                'app.darwin-x86_64.symbols',
              )}',
            ),
          );
        });
      });

      group('when build succeeds', () {
        late File kernelFile;
        setUp(() {
          kernelFile = File(
            p.join(Directory.systemTemp.createTempSync().path, 'app.dill'),
          )..createSync(recursive: true);
          when(
            () => artifactBuilder.buildMacos(
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              base64PublicKey: any(named: 'base64PublicKey'),
              releaseSupplementDir: any(named: 'releaseSupplementDir'),
            ),
          ).thenAnswer((_) async => AppleBuildResult(kernelFile: kernelFile));
          when(
            () => artifactBuilder.buildElfAotSnapshot(
              appDillPath: any(named: 'appDillPath'),
              outFilePath: any(named: 'outFilePath'),
              genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              additionalArgs: any(named: 'additionalArgs'),
            ),
          ).thenAnswer(
            (invocation) async =>
                File(invocation.namedArguments[#outFilePath] as String)
                  ..createSync(recursive: true),
          );
        });

        group('when the release has TFA facts', () {
          setUp(() {
            final releaseSupplementDirectory = Directory.systemTemp
                .createTempSync();
            File(
              p.join(releaseSupplementDirectory.path, 'App.tfa_facts.json'),
            ).writeAsStringSync('facts');
            patcher.releaseSupplementDirectory = releaseSupplementDirectory;
          });

          test('builds against a stable copy of them', () async {
            try {
              await runWithOverrides(patcher.buildPatchArtifact);
            } on Exception {
              // ignore
            }
            final staged = p.join(
              projectRoot.path,
              'build',
              'macos',
              'shorebird_release',
            );
            verify(
              () => artifactBuilder.buildMacos(
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                releaseSupplementDir: staged,
              ),
            ).called(1);
            expect(
              File(p.join(staged, 'App.tfa_facts.json')).readAsStringSync(),
              'facts',
            );
          });
        });

        test('builds without the release supplement when it has no TFA '
            'facts', () async {
          patcher.releaseSupplementDirectory = Directory.systemTemp
              .createTempSync();
          final staged = Directory(
            p.join(projectRoot.path, 'build', 'macos', 'shorebird_release'),
          )..createSync(recursive: true);
          try {
            await runWithOverrides(patcher.buildPatchArtifact);
          } on Exception {
            // ignore
          }
          expect(
            verify(
              () => artifactBuilder.buildMacos(
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                releaseSupplementDir: captureAny(
                  named: 'releaseSupplementDir',
                ),
              ),
            ).captured.single,
            isNull,
          );
          expect(staged.existsSync(), isFalse);
        });

        group('when flavor is provided', () {
          const flavor = 'my-flavor';

          setUp(() {
            patcher = MacosPatcher(
              argParser: argParser,
              argResults: argResults,
              flavor: flavor,
              target: null,
            );

            when(
              () => artifactManager.getMacOSAppDirectory(flavor: flavor),
            ).thenReturn(appDirectory);
          });

          test('builds with flavor', () async {
            await runWithOverrides(patcher.buildPatchArtifact);
            verify(
              () => artifactBuilder.buildMacos(
                args: any(named: 'args'),
                flavor: flavor,
                target: any(named: 'target'),
              ),
            ).called(1);
            verify(
              () => artifactManager.getMacOSAppDirectory(flavor: flavor),
            ).called(1);
          });
        });

        group('when releaseVersion is provided', () {
          test('forwards --build-name and --build-number to builder', () async {
            await runWithOverrides(
              () => patcher.buildPatchArtifact(releaseVersion: '1.2.3+4'),
            );
            verify(
              () => artifactBuilder.buildMacos(
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                args: any(
                  named: 'args',
                  that: containsAll(['--build-name=1.2.3', '--build-number=4']),
                ),
              ),
            ).called(1);
          });
        });

        group('when the key pair is provided', () {
          setUp(() {
            when(
              () => codeSigner.base64PublicKeyFromPem(any()),
            ).thenReturn('public_key_encoded');
          });

          test('calls the buildMacos passing the key', () async {
            when(
              () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
            ).thenReturn(true);

            final key = createTempFile('public.pem')
              ..writeAsStringSync('public_key');

            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(key.path);
            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(key.path);
            await runWithOverrides(patcher.buildPatchArtifact);

            verify(
              () => artifactBuilder.buildMacos(
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });

          test('passes a key from --public-key-cmd to buildMacos', () async {
            when(
              () => argResults[CommonArguments.publicKeyCmd.name],
            ).thenReturn('print-key');
            when(
              () => argResults.wasParsed(CommonArguments.publicKeyCmd.name),
            ).thenReturn(true);
            when(
              () => codeSigner.runPublicKeyCmd('print-key'),
            ).thenAnswer((_) async => 'pem-from-cmd');
            await runWithOverrides(patcher.buildPatchArtifact);

            verify(
              () => codeSigner.base64PublicKeyFromPem('pem-from-cmd'),
            ).called(1);

            verify(
              () => artifactBuilder.buildMacos(
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });
        });

        group('when platform was specified via arg results rest', () {
          setUp(() {
            when(() => argResults.rest).thenReturn(['macos', '--verbose']);
          });

          test('returns app zip', () async {
            final artifact = await runWithOverrides(patcher.buildPatchArtifact);
            expect(p.basename(artifact.path), endsWith('.zip'));
            verify(
              () => artifactBuilder.buildMacos(
                args: ['--verbose'],
              ),
            ).called(1);
          });
        });

        test('returns app zip', () async {
          final artifact = await runWithOverrides(patcher.buildPatchArtifact);
          expect(p.basename(artifact.path), endsWith('.zip'));
        });

        test('copies app.dill to build directory', () async {
          final copiedKernelFile = File(
            p.join(projectRoot.path, 'build', 'app.dill'),
          );
          expect(copiedKernelFile.existsSync(), isFalse);
          await runWithOverrides(patcher.buildPatchArtifact);
          expect(copiedKernelFile.existsSync(), isTrue);
        });

        group('when extraBuildArgs has obfuscation flags', () {
          late File obfuscationMapFile;

          setUp(() {
            obfuscationMapFile =
                File(
                    p.join(
                      Directory.systemTemp.createTempSync().path,
                      'obfuscation_map.json',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('{"key": "value"}');
          });

          test('includes obfuscation flags in build args', () async {
            final loadMapOption =
                '--load-obfuscation-map=${obfuscationMapFile.path}';
            patcher
              ..obfuscate = true
              ..obfuscationMapPath = obfuscationMapFile.path
              ..extraBuildArgs = [
                '--obfuscate',
                '--extra-gen-snapshot-options=$loadMapOption',
                '--split-debug-info=build/shorebird/symbols',
              ];
            await runWithOverrides(patcher.buildPatchArtifact);

            final captured = verify(
              () => artifactBuilder.buildMacos(
                args: captureAny(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
              ),
            ).captured;

            final args = captured.last as List<String>;
            expect(args, contains('--obfuscate'));
            expect(
              args.any((a) => a.startsWith('--split-debug-info=')),
              isTrue,
            );
            expect(
              args,
              contains(
                '--extra-gen-snapshot-options='
                '--load-obfuscation-map=${obfuscationMapFile.path}',
              ),
            );
          });
        });

        group('when extraBuildArgs is empty', () {
          test('does not inject obfuscation flags', () async {
            await runWithOverrides(patcher.buildPatchArtifact);

            final captured = verify(
              () => artifactBuilder.buildMacos(
                args: captureAny(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
              ),
            ).captured;

            final args = captured.last as List<String>;
            expect(args, isNot(contains('--obfuscate')));
            expect(
              args.any(
                (a) => a.startsWith(
                  '--extra-gen-snapshot-options=--load-obfuscation-map',
                ),
              ),
              isFalse,
            );
          });
        });
      });
    });

    group('createPatchArtifacts', () {
      const appId = 'appId';
      const releaseId = 1;
      const arm64ElfAotSnapshotFileName = 'out.arm64.aot';
      const x64ElfAotSnapshotFileName = 'out.x64.aot';
      late File releaseArtifactFile;

      setUp(() {
        // This method assumes that the patch artifact has already been built.
        File(
          p.join(projectRoot.path, 'build', arm64ElfAotSnapshotFileName),
        ).createSync(recursive: true);
        File(
          p.join(projectRoot.path, 'build', x64ElfAotSnapshotFileName),
        ).createSync(recursive: true);

        releaseArtifactFile = File(
          p.join(Directory.systemTemp.createTempSync().path, 'release.app'),
        )..createSync(recursive: true);

        when(
          () => ditto.extract(
            source: any(named: 'source'),
            destination: any(named: 'destination'),
          ),
        ).thenAnswer((invocation) async {
          final releaseAppDirectory = Directory(
            invocation.namedArguments[#destination] as String,
          )..createSync(recursive: true);
          Directory(
            p.join(
              releaseAppDirectory.path,
              'Contents',
              'Frameworks',
              'App.framework',
              'App',
            ),
          ).createSync(recursive: true);
        });

        when(
          () => artifactManager.createDiff(
            releaseArtifactPath: any(named: 'releaseArtifactPath'),
            patchArtifactPath: any(named: 'patchArtifactPath'),
          ),
        ).thenAnswer((_) async {
          final tempDir = Directory.systemTemp.createTempSync();
          final diffPath = p.join(tempDir.path, 'diff');
          File(diffPath)
            ..createSync()
            ..writeAsStringSync('test');
          return diffPath;
        });

        when(() => engineConfig.localEngine).thenReturn(null);

        // Engines without the macOS analyze_snapshot executables.
        when(
          () => shorebirdArtifacts.getArtifactPath(
            artifact: any(named: 'artifact'),
          ),
        ).thenReturn(p.join(projectRoot.path, 'missing_analyze_snapshot'));
      });

      test('returns artifact bundles for x86_64 and aarch64 archs', () async {
        final artifacts = await runWithOverrides(
          () => patcher.createPatchArtifacts(
            appId: appId,
            releaseId: releaseId,
            releaseArtifact: releaseArtifactFile,
          ),
        );

        expect(artifacts, hasLength(2));
        expect(artifacts.keys, containsAll([Arch.x86_64, Arch.arm64]));
        expect(artifacts[Arch.x86_64]!.hashSignature, isNull);

        verifyNever(
          () => codeSigner.sign(
            message: any(named: 'message'),
            privateKeyPemFile: any(named: 'privateKeyPemFile'),
          ),
        );
      });

      test('diffs against the whole release binary', () async {
        await runWithOverrides(
          () => patcher.createPatchArtifacts(
            appId: appId,
            releaseId: releaseId,
            releaseArtifact: releaseArtifactFile,
          ),
        );

        final releaseArtifactPaths = verify(
          () => artifactManager.createDiff(
            releaseArtifactPath: captureAny(named: 'releaseArtifactPath'),
            patchArtifactPath: any(named: 'patchArtifactPath'),
          ),
        ).captured;
        expect(
          releaseArtifactPaths,
          everyElement(endsWith(p.join('App.framework', 'App'))),
        );
        verifyNever(
          () => aotTools.generatePatchDiffBase(
            releaseSnapshot: any(named: 'releaseSnapshot'),
            analyzeSnapshotPath: any(named: 'analyzeSnapshotPath'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        );
      });

      group('when creating diff fails', () {
        setUp(() {
          when(
            () => artifactManager.createDiff(
              releaseArtifactPath: any(named: 'releaseArtifactPath'),
              patchArtifactPath: any(named: 'patchArtifactPath'),
            ),
          ).thenThrow(Exception('Failed to create diff'));
        });

        test('fails progress and exits with software error code', () async {
          await expectLater(
            () => runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
              ),
            ),
            exitsWithError(
              message:
                  'Failed to create the patch diff: '
                  'Exception: Failed to create diff',
              exitCode: ExitCode.software,
            ),
          );
          verify(() => logger.progress('Creating patch artifacts')).called(1);
          verify(() => progress.fail()).called(1);
        });
      });

      group('when the engine publishes macOS analyze_snapshot', () {
        /// Checks that the directories createPatchArtifacts extracted the
        /// release into and wrote diff bases into no longer exist.
        void expectTemporaryDirectoriesDeleted() {
          final releaseAppPath =
              verify(
                    () => ditto.extract(
                      source: any(named: 'source'),
                      destination: captureAny(named: 'destination'),
                    ),
                  ).captured.single
                  as String;
          expect(Directory(releaseAppPath).existsSync(), isFalse);
          final diffBaseDirectories = verify(
            () => aotTools.generatePatchDiffBase(
              releaseSnapshot: any(named: 'releaseSnapshot'),
              analyzeSnapshotPath: any(named: 'analyzeSnapshotPath'),
              outputDirectory: captureAny(named: 'outputDirectory'),
            ),
          ).captured.cast<Directory>();
          expect(diffBaseDirectories, isNotEmpty);
          for (final directory in diffBaseDirectories) {
            expect(directory.parent.existsSync(), isFalse);
          }
        }

        late File arm64AnalyzeSnapshot;
        late File x64AnalyzeSnapshot;
        late File arm64DiffBase;
        late File x64DiffBase;

        setUp(() {
          arm64AnalyzeSnapshot = File(
            p.join(projectRoot.path, 'analyze-snapshot-macos-arm64'),
          )..createSync();
          x64AnalyzeSnapshot = File(
            p.join(projectRoot.path, 'analyze-snapshot-macos-x64'),
          )..createSync();
          arm64DiffBase = File(p.join(projectRoot.path, 'arm64_diff_base'))
            ..createSync();
          x64DiffBase = File(p.join(projectRoot.path, 'x64_diff_base'))
            ..createSync();

          when(
            () => shorebirdArtifacts.getArtifactPath(
              artifact: ShorebirdArtifact.analyzeSnapshotMacosArm64,
            ),
          ).thenReturn(arm64AnalyzeSnapshot.path);
          when(
            () => shorebirdArtifacts.getArtifactPath(
              artifact: ShorebirdArtifact.analyzeSnapshotMacosX64,
            ),
          ).thenReturn(x64AnalyzeSnapshot.path);
          when(
            () => aotTools.generatePatchDiffBase(
              releaseSnapshot: any(named: 'releaseSnapshot'),
              analyzeSnapshotPath: arm64AnalyzeSnapshot.path,
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((_) async => arm64DiffBase);
          when(
            () => aotTools.generatePatchDiffBase(
              releaseSnapshot: any(named: 'releaseSnapshot'),
              analyzeSnapshotPath: x64AnalyzeSnapshot.path,
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((_) async => x64DiffBase);
        });

        test('diffs each arch against its Dart snapshot regions', () async {
          await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          verify(
            () => artifactManager.createDiff(
              releaseArtifactPath: arm64DiffBase.path,
              patchArtifactPath: any(
                named: 'patchArtifactPath',
                that: endsWith(arm64ElfAotSnapshotFileName),
              ),
            ),
          ).called(1);
          verify(
            () => artifactManager.createDiff(
              releaseArtifactPath: x64DiffBase.path,
              patchArtifactPath: any(
                named: 'patchArtifactPath',
                that: endsWith(x64ElfAotSnapshotFileName),
              ),
            ),
          ).called(1);
          final releaseSnapshots = verify(
            () => aotTools.generatePatchDiffBase(
              releaseSnapshot: captureAny(named: 'releaseSnapshot'),
              analyzeSnapshotPath: any(named: 'analyzeSnapshotPath'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).captured;
          expect(
            releaseSnapshots.map((file) => (file as File).path),
            everyElement(endsWith(p.join('App.framework', 'App'))),
          );
        });

        test('deletes the extracted release and diff bases', () async {
          await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expectTemporaryDirectoriesDeleted();
        });

        /// Makes the extracted release's App a thin arm64 Mach-O, as an
        /// Apple Silicon-only app's is.
        void stubArm64OnlyRelease() {
          when(
            () => ditto.extract(
              source: any(named: 'source'),
              destination: any(named: 'destination'),
            ),
          ).thenAnswer((invocation) async {
            final releaseAppDirectory = Directory(
              invocation.namedArguments[#destination] as String,
            );
            // A thin 64-bit Mach-O header: magic, then the arm64 CPU type.
            File(
                p.join(
                  releaseAppDirectory.path,
                  'Contents',
                  'Frameworks',
                  'App.framework',
                  'App',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsBytesSync(
                (ByteData(8)
                      ..setUint32(0, 0xfeedfacf, Endian.little)
                      ..setUint32(4, 0x0100000c, Endian.little))
                    .buffer
                    .asUint8List(),
              );
          });
        }

        group('when the release has only an arm64 slice', () {
          setUp(stubArm64OnlyRelease);

          test('diffs and returns only the arm64 patch', () async {
            final artifacts = await runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
              ),
            );

            expect(artifacts.keys, equals([Arch.arm64]));
            verify(
              () => aotTools.generatePatchDiffBase(
                releaseSnapshot: any(named: 'releaseSnapshot'),
                analyzeSnapshotPath: arm64AnalyzeSnapshot.path,
                outputDirectory: any(named: 'outputDirectory'),
              ),
            ).called(1);
            verifyNever(
              () => aotTools.generatePatchDiffBase(
                releaseSnapshot: any(named: 'releaseSnapshot'),
                analyzeSnapshotPath: x64AnalyzeSnapshot.path,
                outputDirectory: any(named: 'outputDirectory'),
              ),
            );
            verify(
              () => artifactManager.createDiff(
                releaseArtifactPath: arm64DiffBase.path,
                patchArtifactPath: any(
                  named: 'patchArtifactPath',
                  that: endsWith(arm64ElfAotSnapshotFileName),
                ),
              ),
            ).called(1);
            verifyNever(
              () => artifactManager.createDiff(
                releaseArtifactPath: x64DiffBase.path,
                patchArtifactPath: any(named: 'patchArtifactPath'),
              ),
            );
          });
        });

        group('when the release links arm64', () {
          late Directory supplementDirectory;

          Future<Map<Arch, PatchArtifactBundle>> createPatchArtifacts() =>
              runWithOverrides(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: releaseId,
                  releaseArtifact: releaseArtifactFile,
                  supplementDirectory: supplementDirectory,
                ),
              );

          setUp(() {
            supplementDirectory = Directory.systemTemp.createTempSync();
            File(
              p.join(
                supplementDirectory.path,
                MacosPatcher.arm64LinkMarkerFileName,
              ),
            ).createSync();
            File(
              p.join(projectRoot.path, 'build', 'out.arm64.vmcode'),
            ).createSync(recursive: true);
            when(
              () => shorebirdEnv.macosSupplementDirectory,
            ).thenReturn(
              Directory(
                p.join(projectRoot.path, 'build', 'macos', 'shorebird'),
              ),
            );
            when(
              () => apple.runLinker(
                kernelFile: any(named: 'kernelFile'),
                releaseArtifact: any(named: 'releaseArtifact'),
                splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
                aotOutputFile: any(named: 'aotOutputFile'),
                vmCodeFile: any(named: 'vmCodeFile'),
                analyzeSnapshotArtifact: any(named: 'analyzeSnapshotArtifact'),
                genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              ),
            ).thenAnswer(
              (_) async => const LinkResult.success(
                linkPercentage: 99,
                linkMetadata: {'linked': true},
              ),
            );
          });

          test(
            'links and diffs only arm64 for an arm64-only release',
            () async {
              stubArm64OnlyRelease();

              final artifacts = await createPatchArtifacts();

              expect(artifacts.keys, equals([Arch.arm64]));
              verify(
                () => artifactManager.createDiff(
                  releaseArtifactPath: arm64DiffBase.path,
                  patchArtifactPath: any(
                    named: 'patchArtifactPath',
                    that: endsWith('out.arm64.vmcode'),
                  ),
                ),
              ).called(1);
              verifyNever(
                () => aotTools.generatePatchDiffBase(
                  releaseSnapshot: any(named: 'releaseSnapshot'),
                  analyzeSnapshotPath: x64AnalyzeSnapshot.path,
                  outputDirectory: any(named: 'outputDirectory'),
                ),
              );
            },
          );

          test('links arm64 with the macOS arm64 tools', () async {
            await createPatchArtifacts();

            final captured = verify(
              () => apple.runLinker(
                kernelFile: any(
                  named: 'kernelFile',
                  that: isA<File>().having(
                    (f) => f.path,
                    'path',
                    p.join(projectRoot.path, 'build', 'app.dill'),
                  ),
                ),
                releaseArtifact: captureAny(named: 'releaseArtifact'),
                splitDebugInfoArgs: captureAny(named: 'splitDebugInfoArgs'),
                aotOutputFile: captureAny(named: 'aotOutputFile'),
                vmCodeFile: captureAny(named: 'vmCodeFile'),
                analyzeSnapshotArtifact:
                    ShorebirdArtifact.analyzeSnapshotMacosArm64,
                genSnapshotArtifact: ShorebirdArtifact.genSnapshotMacosArm64,
              ),
            ).captured;
            expect(
              (captured[0] as File).path,
              endsWith(p.join('App.framework', 'App')),
            );
            expect(captured[1], contains('--strip'));
            expect((captured[2] as File).path, endsWith('out.arm64.aot'));
            expect((captured[3] as File).path, endsWith('out.arm64.vmcode'));
            expect(patcher.linkPercentage, equals(99));
            expect(patcher.linkMetadata, equals({'linked': true}));
          });

          test('writes the linked arm64 symbols to the arm64 file', () async {
            final splitDebugInfo = Directory.systemTemp.createTempSync();
            when(
              () =>
                  argResults.wasParsed(CommonArguments.splitDebugInfoArg.name),
            ).thenReturn(true);
            when(
              () => argResults[CommonArguments.splitDebugInfoArg.name],
            ).thenReturn(splitDebugInfo.path);

            await createPatchArtifacts();

            final args =
                verify(
                      () => apple.runLinker(
                        kernelFile: any(named: 'kernelFile'),
                        releaseArtifact: any(named: 'releaseArtifact'),
                        splitDebugInfoArgs: captureAny(
                          named: 'splitDebugInfoArgs',
                        ),
                        aotOutputFile: any(named: 'aotOutputFile'),
                        vmCodeFile: any(named: 'vmCodeFile'),
                        analyzeSnapshotArtifact: any(
                          named: 'analyzeSnapshotArtifact',
                        ),
                        genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
                      ),
                    ).captured.single
                    as List<String>;
            final symbolsPath = p.join(
              splitDebugInfo.path,
              MacosPatcher.arm64SplitDebugInfoFileName,
            );
            expect(args, contains('--save-debugging-info=$symbolsPath'));
          });

          test('copies the link files for the arm64 snapshots', () async {
            await createPatchArtifacts();

            verify(
              () => apple.copySupplementFilesToSnapshotDirs(
                releaseSupplementDir: supplementDirectory,
                releaseSnapshotDir: any(
                  named: 'releaseSnapshotDir',
                  that: isA<Directory>().having(
                    (d) => d.path,
                    'path',
                    endsWith('App.framework'),
                  ),
                ),
                patchSupplementDir: any(
                  named: 'patchSupplementDir',
                  that: isA<Directory>().having(
                    (d) => d.path,
                    'path',
                    p.join(projectRoot.path, 'build', 'macos', 'shorebird'),
                  ),
                ),
                patchSnapshotDir: any(named: 'patchSnapshotDir'),
                patchSnapshotBaseName: 'out.arm64',
              ),
            ).called(1);
          });

          test(
            'diffs the linked arm64 patch and the x86_64 snapshot',
            () async {
              final artifacts = await createPatchArtifacts();

              expect(artifacts.keys, containsAll([Arch.x86_64, Arch.arm64]));
              verify(
                () => artifactManager.createDiff(
                  releaseArtifactPath: arm64DiffBase.path,
                  patchArtifactPath: any(
                    named: 'patchArtifactPath',
                    that: endsWith('out.arm64.vmcode'),
                  ),
                ),
              ).called(1);
              verify(
                () => artifactManager.createDiff(
                  releaseArtifactPath: x64DiffBase.path,
                  patchArtifactPath: any(
                    named: 'patchArtifactPath',
                    that: endsWith(x64ElfAotSnapshotFileName),
                  ),
                ),
              ).called(1);
            },
          );

          group('when linking fails', () {
            setUp(() {
              when(
                () => apple.runLinker(
                  kernelFile: any(named: 'kernelFile'),
                  releaseArtifact: any(named: 'releaseArtifact'),
                  splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
                  aotOutputFile: any(named: 'aotOutputFile'),
                  vmCodeFile: any(named: 'vmCodeFile'),
                  analyzeSnapshotArtifact: any(
                    named: 'analyzeSnapshotArtifact',
                  ),
                  genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
                ),
              ).thenAnswer((_) async => const LinkResult.failure());
            });

            test('exits without creating a patch', () async {
              await expectLater(
                createPatchArtifacts,
                exitsWithCode(ExitCode.software),
              );
              verifyNever(
                () => artifactManager.createDiff(
                  releaseArtifactPath: any(named: 'releaseArtifactPath'),
                  patchArtifactPath: any(named: 'patchArtifactPath'),
                ),
              );
            });
          });
        });

        group('when the release does not link arm64', () {
          test('diffs the arm64 snapshot without linking', () async {
            final supplementDirectory = Directory.systemTemp.createTempSync();
            File(
              p.join(supplementDirectory.path, 'App.ct.link'),
            ).createSync();

            await runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
                supplementDirectory: supplementDirectory,
              ),
            );

            verifyNever(
              () => apple.runLinker(
                kernelFile: any(named: 'kernelFile'),
                releaseArtifact: any(named: 'releaseArtifact'),
                splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
                aotOutputFile: any(named: 'aotOutputFile'),
                vmCodeFile: any(named: 'vmCodeFile'),
                analyzeSnapshotArtifact: any(named: 'analyzeSnapshotArtifact'),
                genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
              ),
            );
            verify(
              () => artifactManager.createDiff(
                releaseArtifactPath: arm64DiffBase.path,
                patchArtifactPath: any(
                  named: 'patchArtifactPath',
                  that: endsWith(arm64ElfAotSnapshotFileName),
                ),
              ),
            ).called(1);
            expect(patcher.linkPercentage, isNull);
          });
        });

        group('when generating the diff base fails', () {
          setUp(() {
            when(
              () => aotTools.generatePatchDiffBase(
                releaseSnapshot: any(named: 'releaseSnapshot'),
                analyzeSnapshotPath: any(named: 'analyzeSnapshotPath'),
                outputDirectory: any(named: 'outputDirectory'),
              ),
            ).thenThrow(Exception('oops'));
          });

          test('fails progress and exits with the error', () async {
            await expectLater(
              () => runWithOverrides(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: releaseId,
                  releaseArtifact: releaseArtifactFile,
                ),
              ),
              exitsWithError(
                message:
                    'Failed to generate the patch diff base: Exception: oops',
                exitCode: ExitCode.software,
              ),
            );
            verify(() => progress.fail()).called(1);
          });

          test('deletes the extracted release and diff bases', () async {
            await expectLater(
              () => runWithOverrides(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: releaseId,
                  releaseArtifact: releaseArtifactFile,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );

            expectTemporaryDirectoriesDeleted();
          });
        });
      });

      group('when generating a signed patch', () {
        setUp(() {
          when(
            () => argResults[CommonArguments.privateKeyArg.name],
          ).thenReturn(createTempFile('private.pem').path);
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(
            (createTempFile(
              'public.pem',
            )..writeAsStringSync('public-key-pem')).path,
          );

          when(
            () => codeSigner.sign(
              message: any(named: 'message'),
              privateKeyPemFile: any(named: 'privateKeyPemFile'),
            ),
          ).thenReturn('my-signature');
          when(
            () => codeSigner.verify(
              message: any(named: 'message'),
              signature: any(named: 'signature'),
              publicKeyPem: any(named: 'publicKeyPem'),
            ),
          ).thenReturn(true);
        });

        test('returns artifact bundles with non-null hash signature', () async {
          final artifacts = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(artifacts, hasLength(2));
          expect(artifacts.keys, containsAll([Arch.x86_64, Arch.arm64]));
          expect(artifacts[Arch.x86_64]!.hashSignature, 'my-signature');
        });
      });

      group('when podfile lock hash is not null', () {
        setUp(() {
          when(
            () => shorebirdEnv.macosPodfileLockHash,
          ).thenReturn('podfile-lock-hash');
        });

        test('returns artifact bundles with podfile lock hash', () async {
          final artifacts = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(artifacts, hasLength(2));
          expect(artifacts.keys, containsAll([Arch.x86_64, Arch.arm64]));
          expect(artifacts[Arch.x86_64]!.podfileLockHash, 'podfile-lock-hash');
          expect(artifacts[Arch.arm64]!.podfileLockHash, 'podfile-lock-hash');
        });
      });

      group('when there are a Package.resolved and native plugins', () {
        setUp(() {
          when(
            () => shorebirdEnv.macosPackageResolvedHash,
          ).thenReturn('package-resolved-hash');
          when(
            () => shorebirdEnv.macosNativePluginsHash,
          ).thenReturn('native-plugins-hash');
        });

        test('returns artifact bundles with their hashes', () async {
          final artifacts = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(
            artifacts[Arch.x86_64]!.packageResolvedHash,
            'package-resolved-hash',
          );
          expect(
            artifacts[Arch.arm64]!.packageResolvedHash,
            'package-resolved-hash',
          );
          expect(
            artifacts[Arch.x86_64]!.nativePluginsHash,
            'native-plugins-hash',
          );
          expect(
            artifacts[Arch.arm64]!.nativePluginsHash,
            'native-plugins-hash',
          );
        });
      });

      group('when podfile lock hash is null', () {
        setUp(() {
          when(() => shorebirdEnv.macosPodfileLockHash).thenReturn(null);
        });

        test('returns artifact bundles without podfile lock hash', () async {
          final artifacts = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(artifacts, hasLength(2));
          expect(artifacts.keys, containsAll([Arch.x86_64, Arch.arm64]));
          expect(artifacts[Arch.x86_64]!.podfileLockHash, isNull);
          expect(artifacts[Arch.arm64]!.podfileLockHash, isNull);
        });
      });
    });

    group('extractReleaseVersionFromArtifact', () {
      group('when app directory does not exist', () {
        setUp(() {
          when(() => artifactManager.getMacOSAppDirectory()).thenReturn(null);
        });

        test('exit with code 70', () async {
          await expectLater(
            () => runWithOverrides(
              () => patcher.extractReleaseVersionFromArtifact(File('')),
            ),
            exitsWithCode(ExitCode.software),
          );
        });
      });

      group('when Info.plist does not exist', () {
        test('exits with an error and the hint', () async {
          final infoPlist = File(
            p.join(appDirectory.path, 'Contents', 'Info.plist'),
          );
          expect(infoPlist.existsSync(), isFalse);

          await expectLater(
            () => runWithOverrides(
              () => patcher.extractReleaseVersionFromArtifact(File('')),
            ),
            exitsWithError(
              message: 'No Info.plist file found at ${infoPlist.path}',
              hint: passReleaseVersionHint,
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when empty Info.plist does exist', () {
        setUp(() {
          File(p.join(appDirectory.path, 'Contents', 'Info.plist'))
            ..createSync(recursive: true)
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict></dict>
</plist>
''');
        });

        test('exits with an error and the hint', () async {
          await expectLater(
            runWithOverrides(
              () => patcher.extractReleaseVersionFromArtifact(File('')),
            ),
            exitsWithError(
              message: startsWith('Failed to determine release version'),
              hint: passReleaseVersionHint,
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when Info.plist does exist', () {
        setUp(() {
          File(p.join(appDirectory.path, 'Contents', 'Info.plist'))
            ..createSync(recursive: true)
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
</plist>
''');
        });

        test('returns correct version', () async {
          await expectLater(
            runWithOverrides(
              () => patcher.extractReleaseVersionFromArtifact(File('')),
            ),
            completion('1.2.3+1'),
          );
        });

        group('when flavor is provided', () {
          const flavor = 'my-flavor';

          setUp(() {
            patcher = MacosPatcher(
              argParser: argParser,
              argResults: argResults,
              flavor: flavor,
              target: null,
            );
            when(
              () => artifactManager.getMacOSAppDirectory(flavor: flavor),
            ).thenReturn(appDirectory);
          });

          test('reads the version from the flavored app', () async {
            await expectLater(
              runWithOverrides(
                () => patcher.extractReleaseVersionFromArtifact(File('')),
              ),
              completion('1.2.3+1'),
            );
            verify(
              () => artifactManager.getMacOSAppDirectory(flavor: flavor),
            ).called(1);
          });
        });
      });
    });

    group('updatedCreatePatchMetadata', () {
      const allowAssetDiffs = false;
      const allowNativeDiffs = true;
      const flutterRevision = '853d13d954df3b6e9c2f07b72062f33c52a9a64b';
      const operatingSystem = 'Mac OS X';
      const operatingSystemVersion = '10.15.7';
      const xcodeVersion = '11';

      setUp(() {
        when(() => xcodeBuild.version()).thenAnswer((_) async => xcodeVersion);
      });

      test('returns correct metadata', () async {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.macos,
          usedIgnoreAssetChangesFlag: allowAssetDiffs,
          hasAssetChanges: true,
          usedIgnoreNativeChangesFlag: allowNativeDiffs,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          isSigned: true,
          environment: BuildEnvironmentMetadata(
            flutterRevision: flutterRevision,
            operatingSystem: operatingSystem,
            operatingSystemVersion: operatingSystemVersion,
            shorebirdVersion: packageVersion,
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: false,
          ),
        );

        expect(
          runWithOverrides(() => patcher.updatedCreatePatchMetadata(metadata)),
          completion(
            const CreatePatchMetadata(
              releasePlatform: ReleasePlatform.macos,
              usedIgnoreAssetChangesFlag: allowAssetDiffs,
              hasAssetChanges: true,
              usedIgnoreNativeChangesFlag: allowNativeDiffs,
              hasNativeChanges: false,
              inferredReleaseVersion: false,
              isSigned: true,
              environment: BuildEnvironmentMetadata(
                flutterRevision: flutterRevision,
                operatingSystem: operatingSystem,
                operatingSystemVersion: operatingSystemVersion,
                shorebirdVersion: packageVersion,
                xcodeVersion: xcodeVersion,
                shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                usesShorebirdCodePushPackage: false,
              ),
            ),
          ),
        );
      });
    });
  }, testOn: 'mac-os');
}

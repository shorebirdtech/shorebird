// cspell:words chkstk movz posthog
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:args/args.dart';
import 'package:macho/macho.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/apple_archive_differ.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/commands/apple_build_helpers.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/executables/aot_tools.dart';
import 'package:shorebird_cli/src/executables/xcodebuild.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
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
import 'package:shorebird_cli/src/split_debug_info.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(IosPatcher, () {
    late AotTools aotTools;
    late Apple apple;
    late ArgParser argParser;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Doctor doctor;
    late Directory projectRoot;
    late EngineConfig engineConfig;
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
    late IosPatcher patcher;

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
      registerFallbackValue(FakeArgResults());
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(const AppleArchiveDiffer());
      registerFallbackValue(ReleasePlatform.ios);
      registerFallbackValue(ShorebirdArtifact.genSnapshotIos);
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

      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);

      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);
      when(
        () => shorebirdEnv.buildDirectory,
      ).thenReturn(Directory(p.join(projectRoot.path, 'build')));
      when(() => shorebirdEnv.iosSupplementDirectory).thenReturn(
        Directory(p.join(projectRoot.path, 'build', 'shorebird', 'ios')),
      );
      when(() => shorebirdEnv.iosPodfileLockHash).thenReturn(null);
      when(
        () => shorebirdEnv.iosPackageResolvedHash,
      ).thenReturn(ShorebirdEnv.noFileHash);
      when(
        () => shorebirdEnv.iosNativePluginsHash,
      ).thenReturn(ShorebirdEnv.noFileHash);

      when(aotTools.isLinkDebugInfoSupported).thenAnswer((_) async => false);

      patcher = IosPatcher(
        argParser: argParser,
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('primaryReleaseArtifactArch', () {
      test('is "xcarchive"', () {
        expect(patcher.primaryReleaseArtifactArch, 'xcarchive');
      });
    });

    group('supplementaryReleaseArtifactArch', () {
      test('is "ios_supplement"', () {
        expect(patcher.supplementaryReleaseArtifactArch, 'ios_supplement');
      });
    });

    group('debugInfoFileNames', () {
      test('names the arm64 file the patch build writes', () {
        expect(
          patcher.debugInfoFileNames,
          equals({Arch.arm64: 'app.ios-arm64.symbols'}),
        );
      });
    });

    group('releaseType', () {
      test('is ReleaseType.ios', () {
        expect(patcher.releaseType, ReleaseType.ios);
      });
    });

    group('minimumFlutterVersion', () {
      test('is minimumPatchableIosFlutterVersion', () {
        expect(
          patcher.minimumFlutterVersion,
          minimumPatchableIosFlutterVersion,
        );
      });
    });

    group('assertPreconditions', () {
      setUp(() {
        when(() => doctor.iosCommandValidators).thenReturn([flavorValidator]);
      });

      group('when validation succeeds', () {
        setUp(() {
          stubValidatePreconditions(shorebirdValidator);
        });

        test('returns normally', () async {
          await expectLater(
            () => runWithOverrides(patcher.assertPreconditions),
            returnsNormally,
          );
        });
      });

      group('when validation fails', () {
        final exception = ValidationFailedException();

        setUp(() {
          stubValidatePreconditions(shorebirdValidator, throws: exception);
        });

        test('exits with code 70', () async {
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

    group('assertArgsAreValid', () {
      test('returns normally when --export-options-plist is absent', () async {
        await expectLater(
          runWithOverrides(patcher.assertArgsAreValid),
          completes,
        );
      });

      group('when --export-options-plist is provided', () {
        late Directory tempDir;

        setUp(() {
          tempDir = Directory.systemTemp.createTempSync(
            'export_options_patcher_',
          );
        });

        tearDown(() {
          tempDir.deleteSync(recursive: true);
        });

        File writePlist(String body) {
          return File(p.join(tempDir.path, 'ExportOptions.plist'))
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
$body
</dict>
</plist>
''');
        }

        test(
          '''logs error and exits with usage when manageAppVersionAndBuildNumber is true''',
          () async {
            final file = writePlist(
              '<key>manageAppVersionAndBuildNumber</key><true/>',
            );
            when(
              () => argResults[CommonArguments.exportOptionsPlistArg.name],
            ).thenReturn(file.path);

            await expectLater(
              () => runWithOverrides(patcher.assertArgsAreValid),
              exitsWithCode(ExitCode.usage),
            );
            verify(
              () => logger.err(
                any(that: contains('manageAppVersionAndBuildNumber')),
              ),
            ).called(1);
          },
        );
      });
    });

    group('assertUnpatchableDiffs', () {
      const podfileLockHash = 'podfile-lock-hash';

      setUp(() {
        when(
          () => shorebirdEnv.iosPodfileLockHash,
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
              platform: ReleasePlatform.ios,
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
              platform: ReleasePlatform.ios,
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
                'Your ios/Podfile.lock changed from the release, but all '
                'compiled native binaries are identical.',
              ),
            ).called(1);
            verifyNever(() => logger.warn(any()));
          },
        );

        test('names every dependency that changed in the note', () async {
          when(
            () => shorebirdEnv.iosPackageResolvedHash,
          ).thenReturn('new-package-resolved-hash');
          when(
            () => shorebirdEnv.iosNativePluginsHash,
          ).thenReturn('new-native-plugins-hash');

          await runWithOverrides(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: const ReleaseArtifact(
                id: 0,
                releaseId: 0,
                arch: 'aarch64',
                platform: ReleasePlatform.ios,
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
              'ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved '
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
            platform: ReleasePlatform.ios,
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
              platform: ReleasePlatform.ios,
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
              platform: ReleasePlatform.ios,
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
Your ios/Podfile.lock is different from the one used to build the release.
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
              platform: ReleasePlatform.ios,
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
              'ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved';

          ReleaseArtifact releaseArtifact({
            String? releasePodfileLockHash = podfileLockHash,
            String? releasePackageResolvedHash = packageResolvedHash,
          }) => ReleaseArtifact(
            id: 0,
            releaseId: 0,
            arch: 'aarch64',
            platform: ReleasePlatform.ios,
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
              () => shorebirdEnv.iosPackageResolvedHash,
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
              () => shorebirdEnv.iosPackageResolvedHash,
            ).thenReturn('changed-package-resolved-hash');
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'Your $packageResolvedPath is different from the one used to '
              'build the release.',
            );
          });

          test('names both in one warning when both changed', () async {
            when(
              () => shorebirdEnv.iosPackageResolvedHash,
            ).thenReturn('changed-package-resolved-hash');
            await assertUnpatchableDiffs(
              releaseArtifact(releasePodfileLockHash: 'old-podfile-lock-hash'),
            );
            verifyWarned(
              '''
Your ios/Podfile.lock is different from the one used to build the release.
Your $packageResolvedPath is different from the one used to build the release.''',
            );
          });

          test('says Package.resolved is gone', () async {
            when(
              () => shorebirdEnv.iosPackageResolvedHash,
            ).thenReturn(ShorebirdEnv.noFileHash);
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'This project has no $packageResolvedPath, but the release was '
              'built with one.',
            );
          });

          test('says Podfile.lock is gone', () async {
            when(() => shorebirdEnv.iosPodfileLockHash).thenReturn(null);
            await assertUnpatchableDiffs(releaseArtifact());
            verifyWarned(
              'This project has no ios/Podfile.lock, but the release was '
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
              'This project has a ios/Podfile.lock, but the release was built '
              'without one.',
            );
          });

          test(
            'checks only Podfile.lock for a release made by an older CLI',
            () async {
              when(
                () => shorebirdEnv.iosPackageResolvedHash,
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
                () => shorebirdEnv.iosNativePluginsHash,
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
                () => shorebirdEnv.iosNativePluginsHash,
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
              when(() => shorebirdEnv.iosPodfileLockHash).thenReturn(null);
              when(
                () => shorebirdEnv.iosPackageResolvedHash,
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

      group('end-to-end with real PatchDiffChecker and synthetic archives', () {
        late Directory tempDir;

        setUp(() {
          tempDir = Directory.systemTemp.createTempSync('ios_patch_diff_e2e_');
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
        });

        tearDown(() {
          tempDir.deleteSync(recursive: true);
        });

        File writeSyntheticArchive(
          String fileName,
          Map<String, List<int>> files,
        ) {
          final archive = Archive();
          for (final entry in files.entries) {
            archive.addFile(
              ArchiveFile(entry.key, entry.value.length, entry.value),
            );
          }
          final file = File(p.join(tempDir.path, fileName))
            ..writeAsBytesSync(ZipEncoder().encode(archive));
          return file;
        }

        Uint8List xmlPlist(String version) => Uint8List.fromList(
          utf8.encode('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
</dict>
</plist>
'''),
        );

        R runWithRealPatchDiffChecker<R>(R Function() body) {
          return runWithOverrides(
            () => runScoped(
              body,
              values: {
                patchDiffCheckerRef.overrideWith(PatchDiffChecker.new),
              },
            ),
          );
        }

        test(
          'safe mock: Podfile.lock header bump with LC_UUID and unused '
          '___chkstk_darwin on Runner logs informational note and succeeds',
          () async {
            const runnerPath = 'Products/Applications/Runner.app/Runner';
            const posthogBinPath =
                'Products/Applications/Runner.app/Frameworks/PostHog.framework/PostHog';
            const posthogPlistPath =
                'Products/Applications/Runner.app/Frameworks/PostHog.framework/Info.plist';

            final releaseRunner = MachOBuilder.buildThin(
              uuid: MachOBuilder.defaultUuid,
              textInstructions: [Arm64Encoder.movz(0, 1), Arm64Encoder.ret()],
              symbols: const [MachOSymbolSpec(name: '_main')],
            );
            final patchRunner = MachOBuilder.buildThin(
              uuid: MachOBuilder.alternateUuid,
              textInstructions: [Arm64Encoder.movz(0, 1), Arm64Encoder.ret()],
              symbols: const [
                MachOSymbolSpec(name: '_main'),
                MachOSymbolSpec.undefined('___chkstk_darwin'),
              ],
            );
            final posthogBin = MachOBuilder.buildThin(
              fileType: MachOFileType.dylib,
              textInstructions: [Arm64Encoder.movz(0, 7), Arm64Encoder.ret()],
            );

            final releaseZip = writeSyntheticArchive('release.zip', {
              runnerPath: releaseRunner,
              posthogBinPath: posthogBin,
              posthogPlistPath: xmlPlist('3.71.6'),
            });
            final patchZip = writeSyntheticArchive('patch.zip', {
              runnerPath: patchRunner,
              posthogBinPath: posthogBin,
              posthogPlistPath: xmlPlist('3.71.6'),
            });

            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.ios,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: 'cocoapods-1.15.2-hash',
              canSideload: true,
            );

            final status = await runWithRealPatchDiffChecker(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: releaseZip,
                patchArchive: patchZip,
              ),
            );

            expect(status.hasNativeChanges, isFalse);
            verify(
              () => logger.info(
                'Your ios/Podfile.lock changed from the release, but all '
                'compiled native binaries are identical.',
              ),
            ).called(1);
          },
        );

        test(
          'adversarial mock: unchanged Podfile.lock with local Swift/SPM '
          'instruction change warns and continues in CI while printing symbol '
          'diff',
          () async {
            const runnerPath = 'Products/Applications/Runner.app/Runner';

            final releaseRunner = MachOBuilder.buildThin(
              textInstructions: [Arm64Encoder.movz(0, 1), Arm64Encoder.ret()],
              symbols: const [MachOSymbolSpec(name: '_AppDelegate_init')],
              functionStartOffsets: const [0],
            );
            final patchRunner = MachOBuilder.buildThin(
              textInstructions: [Arm64Encoder.movz(0, 2), Arm64Encoder.ret()],
              symbols: const [MachOSymbolSpec(name: '_AppDelegate_init')],
              functionStartOffsets: const [0],
            );

            final releaseZip = writeSyntheticArchive('release_local.zip', {
              runnerPath: releaseRunner,
            });
            final patchZip = writeSyntheticArchive('patch_local.zip', {
              runnerPath: patchRunner,
            });

            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.ios,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: podfileLockHash,
              canSideload: true,
            );

            final status = await runWithRealPatchDiffChecker(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: releaseArtifact,
                releaseArchive: releaseZip,
                patchArchive: patchZip,
              ),
            );

            expect(status.hasNativeChanges, isTrue);
            verify(
              () => logger.warn(
                'Continuing without prompting because Apple native diffs are '
                'currently warn-only in non-interactive environments. '
                'Verify that your Dart code does not rely on these native '
                'changes.',
              ),
            ).called(1);
            verify(
              () => logger.info(any(that: contains('_AppDelegate_init'))),
            ).called(1);
          },
        );

        test(
          'adversarial mock: Podfile.lock and embedded PostHog.framework '
          'selector + Info.plist version change blocks patch and prints '
          'framework version and selector diff',
          () async {
            const posthogBinPath =
                'Products/Applications/Runner.app/Frameworks/PostHog.framework/PostHog';
            const posthogPlistPath =
                'Products/Applications/Runner.app/Frameworks/PostHog.framework/Info.plist';

            final releasePosthog = MachOBuilder.buildThin(
              fileType: MachOFileType.dylib,
              objcSelectors: const ['setupWithConfig:'],
            );
            final patchPosthog = MachOBuilder.buildThin(
              fileType: MachOFileType.dylib,
              objcSelectors: const [
                'setupWithConfig:',
                'captureEvent:properties:',
              ],
            );

            final releaseZip = writeSyntheticArchive('release_pod.zip', {
              posthogBinPath: releasePosthog,
              posthogPlistPath: xmlPlist('3.71.6'),
            });
            final patchZip = writeSyntheticArchive('patch_pod.zip', {
              posthogBinPath: patchPosthog,
              posthogPlistPath: xmlPlist('3.71.7'),
            });

            const releaseArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.ios,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: 'old-podfile-lock-hash',
              canSideload: true,
            );

            await expectLater(
              () => runWithRealPatchDiffChecker(
                () => patcher.assertUnpatchableDiffs(
                  releaseArtifact: releaseArtifact,
                  releaseArchive: releaseZip,
                  patchArchive: patchZip,
                ),
              ),
              throwsA(
                isA<UnpatchableChangeException>().having(
                  (e) => e.changes,
                  'changes',
                  {UnpatchableChange.native},
                ),
              ),
            );

            verify(
              () => logger.info(
                any(
                  that: contains(
                    'Objective-C selector added: captureEvent:properties:',
                  ),
                ),
              ),
            ).called(1);
            verify(
              () => logger.info(
                any(
                  that: allOf(
                    contains('Framework versions differ from the release:'),
                    contains('  PostHog.framework 3.71.6+1 -> 3.71.7+1'),
                  ),
                ),
              ),
            ).called(1);
            verify(
              () => logger.warn(
                '''
Your ios/Podfile.lock is different from the one used to build the release.
This may indicate that the patch contains native changes, which cannot be applied with a patch. Proceeding may result in unexpected behavior or crashes.''',
              ),
            ).called(1);
          },
        );

        test(
          'unchanged Podfile.lock warns and continues in CI for both '
          '__DATA,__const and added __swift5_types, while changed '
          'Podfile.lock blocks',
          () async {
            const runnerPath = 'Products/Applications/Runner.app/Runner';
            final releaseRunner = MachOBuilder.buildThin(
              constSections: {
                '__const': Uint8List.fromList([1, 2, 3, 4]),
              },
            );
            final layoutNoiseRunner = MachOBuilder.buildThin(
              constSections: {
                '__const': Uint8List.fromList([1, 2, 3, 5]),
              },
            );
            final swiftSectionAddedRunner = MachOBuilder.buildThin(
              constSections: {
                '__const': Uint8List.fromList([1, 2, 3, 4]),
              },
              swiftSections: {
                '__swift5_types': Uint8List.fromList([9, 8, 7, 6]),
              },
            );
            const matchingLockArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.ios,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: podfileLockHash,
              canSideload: true,
            );
            const changedLockArtifact = ReleaseArtifact(
              id: 0,
              releaseId: 0,
              arch: 'aarch64',
              platform: ReleasePlatform.ios,
              hash: '#',
              size: 42,
              url: 'https://example.com',
              podfileLockHash: 'different-podfile-lock-hash',
              canSideload: true,
            );

            final releaseZip = writeSyntheticArchive('release_layout.zip', {
              runnerPath: releaseRunner,
            });
            final layoutZip = writeSyntheticArchive('patch_layout.zip', {
              runnerPath: layoutNoiseRunner,
            });
            final swiftAddZip = writeSyntheticArchive('patch_swift_add.zip', {
              runnerPath: swiftSectionAddedRunner,
            });

            final layoutStatus = await runWithRealPatchDiffChecker(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: matchingLockArtifact,
                releaseArchive: releaseZip,
                patchArchive: layoutZip,
              ),
            );
            expect(layoutStatus.hasNativeChanges, isTrue);

            final swiftStatus = await runWithRealPatchDiffChecker(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: matchingLockArtifact,
                releaseArchive: releaseZip,
                patchArchive: swiftAddZip,
              ),
            );
            expect(swiftStatus.hasNativeChanges, isTrue);
            verifyNever(() => logger.err(any()));

            await expectLater(
              () => runWithRealPatchDiffChecker(
                () => patcher.assertUnpatchableDiffs(
                  releaseArtifact: changedLockArtifact,
                  releaseArchive: releaseZip,
                  patchArchive: layoutZip,
                ),
              ),
              throwsA(isA<UnpatchableChangeException>()),
            );
          },
        );
      });
    });

    group('buildPatchArtifact', () {
      group('when build fails with ProcessException', () {
        const exception = ProcessException('flutter', [
          'build',
          'ipa',
        ], 'Build failed');

        setUp(() {
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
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

      group('when build fails with ArtifactBuildException', () {
        final exception = ArtifactBuildException('Build failed');
        setUp(() {
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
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
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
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

      group('when build succeeds', () {
        late File kernelFile;
        setUp(() {
          kernelFile = File(
            p.join(Directory.systemTemp.createTempSync().path, 'app.dill'),
          )..createSync(recursive: true);
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              args: any(named: 'args'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              base64PublicKey: any(named: 'base64PublicKey'),
              ddMaxBytes: any(named: 'ddMaxBytes'),
              releaseSupplementDir: any(named: 'releaseSupplementDir'),
            ),
          ).thenAnswer((_) async => AppleBuildResult(kernelFile: kernelFile));
          when(() => artifactManager.getXcarchiveDirectory()).thenReturn(
            Directory(
              p.join(
                projectRoot.path,
                'build',
                'ios',
                'framework',
                'Release',
                'App.xcframework',
              ),
            )..createSync(recursive: true),
          );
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
              'ios',
              'shorebird_release',
            );
            verify(
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                ddMaxBytes: any(named: 'ddMaxBytes'),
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
            p.join(projectRoot.path, 'build', 'ios', 'shorebird_release'),
          )..createSync(recursive: true);
          try {
            await runWithOverrides(patcher.buildPatchArtifact);
          } on Exception {
            // ignore
          }
          expect(
            verify(
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                ddMaxBytes: any(named: 'ddMaxBytes'),
                releaseSupplementDir: captureAny(
                  named: 'releaseSupplementDir',
                ),
              ),
            ).captured.single,
            isNull,
          );
          expect(staged.existsSync(), isFalse);
        });

        group('when --split-debug-info is provided', () {
          final tempDir = Directory.systemTemp.createTempSync();
          final splitDebugInfoPath = p.join(tempDir.path, 'symbols');
          final splitDebugInfoFile = File(
            p.join(splitDebugInfoPath, 'app.ios-arm64.symbols'),
          );
          setUp(() {
            when(
              () =>
                  argResults.wasParsed(CommonArguments.splitDebugInfoArg.name),
            ).thenReturn(true);
            when(
              () => argResults[CommonArguments.splitDebugInfoArg.name],
            ).thenReturn(splitDebugInfoPath);
          });

          test('forwards --split-debug-info to builder', () async {
            try {
              await runWithOverrides(patcher.buildPatchArtifact);
            } on Exception {
              // ignore
            }
            verify(
              () => artifactBuilder.buildElfAotSnapshot(
                appDillPath: any(named: 'appDillPath'),
                outFilePath: any(named: 'outFilePath'),
                genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
                additionalArgs: [
                  '--dwarf-stack-traces',
                  '--resolve-dwarf-paths',
                  '--save-debugging-info=${splitDebugInfoFile.path}',
                  '--strip',
                ],
              ),
            ).called(1);
          });
        });

        group('when the default --split-debug-info is added', () {
          test('saves the patch snapshot symbols there', () async {
            patcher.extraBuildArgs = [
              '--split-debug-info=$defaultSplitDebugInfoPath',
            ];
            try {
              await runWithOverrides(patcher.buildPatchArtifact);
            } on Exception {
              // ignore
            }
            final symbolsPath = p.join(
              p.absolute(defaultSplitDebugInfoPath),
              'app.ios-arm64.symbols',
            );
            verify(
              () => artifactBuilder.buildElfAotSnapshot(
                appDillPath: any(named: 'appDillPath'),
                outFilePath: any(named: 'outFilePath'),
                genSnapshotArtifact: any(named: 'genSnapshotArtifact'),
                additionalArgs: [
                  '--dwarf-stack-traces',
                  '--resolve-dwarf-paths',
                  '--save-debugging-info=$symbolsPath',
                  '--strip',
                ],
              ),
            ).called(1);
          });
        });

        group('when releaseVersion is provided', () {
          void writeXcodeProject(String buildNumber) {
            File(
                p.join(
                  projectRoot.path,
                  'ios',
                  'Runner.xcodeproj',
                  'project.pbxproj',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync(
                '\t\t\t\tCURRENT_PROJECT_VERSION = $buildNumber;\n',
              );
          }

          setUp(() => writeXcodeProject(r'"$(FLUTTER_BUILD_NUMBER)"'));

          /// A release whose Runner executable Xcode compiled with
          /// [buildNumber].
          File releaseCompiledWith(
            String buildNumber, {
            String path = 'Products/Applications/Runner.app/Runner',
          }) {
            final executable = latin1.encode(
              'code\x00@(#)PROGRAM:Runner  PROJECT:Runner-$buildNumber\n\x00',
            );
            final archive = Archive()
              ..addFile(
                ArchiveFile.bytes(
                  path,
                  executable,
                ),
              );
            return File(p.join(projectRoot.path, 'release.xcarchive.zip'))
              ..writeAsBytesSync(ZipEncoder().encode(archive));
          }

          // The real parser: its --build-number has a default, which must not
          // read as the user's choice.
          Future<List<String>> buildArgs({
            required File? releaseArchive,
            String releaseVersion = '1.2.3+4',
            List<String> args = const ['ios'],
          }) async {
            final argParser = PatchCommand().argParser;
            patcher = IosPatcher(
              argParser: argParser,
              argResults: argParser.parse(args),
              flavor: null,
              target: null,
            )..releaseArchive = releaseArchive;
            await runWithOverrides(
              () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
            );
            return verify(
                  () => artifactBuilder.buildIpa(
                    flavor: any(named: 'flavor'),
                    codesign: any(named: 'codesign'),
                    target: any(named: 'target'),
                    args: captureAny(named: 'args'),
                  ),
                ).captured.single
                as List<String>;
          }

          test('builds with the build number of the release', () async {
            expect(
              await buildArgs(releaseArchive: releaseCompiledWith('4')),
              ['--build-number=4'],
            );
          });

          test('passes nothing when Info.plist has another number than '
              'the one compiled in', () async {
            // 40 also starts with the release version's number.
            for (final compiledIn in ['2', '40', '14']) {
              expect(
                await buildArgs(
                  releaseArchive: releaseCompiledWith(compiledIn),
                ),
                isEmpty,
                reason: compiledIn,
              );
            }
          });

          test('passes nothing when the Xcode project fixes the build '
              'number', () async {
            writeXcodeProject('4');
            expect(
              await buildArgs(releaseArchive: releaseCompiledWith('4')),
              isEmpty,
            );
          });

          test('passes nothing when there is no Xcode project', () async {
            Directory(
              p.join(projectRoot.path, 'ios', 'Runner.xcodeproj'),
            ).deleteSync(recursive: true);
            expect(
              await buildArgs(releaseArchive: releaseCompiledWith('4')),
              isEmpty,
            );
          });

          test('reads the build number only from the app executable', () async {
            expect(
              await buildArgs(
                releaseArchive: releaseCompiledWith(
                  '4',
                  path:
                      'Products/Applications/Runner.app/Frameworks/'
                      'Other.framework/Other',
                ),
              ),
              isEmpty,
            );
          });

          test('passes nothing when the release had no build number', () async {
            expect(
              await buildArgs(
                releaseArchive: releaseCompiledWith('1.2.3'),
                releaseVersion: '1.2.3+1.2.3',
              ),
              isEmpty,
            );
            expect(
              await buildArgs(
                releaseArchive: releaseCompiledWith('4'),
                releaseVersion: '1.2.3',
              ),
              isEmpty,
            );
          });

          test("keeps the user's own build number", () async {
            for (final args in [
              ['ios', '--build-number=9'],
              ['ios', '--', '--build-number=9'],
            ]) {
              expect(
                await buildArgs(
                  releaseArchive: releaseCompiledWith('4'),
                  args: args,
                ),
                ['--build-number=9'],
              );
            }
          });

          test('adds the build number to a build name the user '
              'passed', () async {
            expect(
              await buildArgs(
                releaseArchive: releaseCompiledWith('4'),
                args: ['ios', '--build-name=1.2.3'],
              ),
              ['--build-name=1.2.3', '--build-number=4'],
            );
          });

          test('passes nothing when guessing the release', () async {
            expect(await buildArgs(releaseArchive: null), isEmpty);
          });

          test('passes nothing when the release is damaged', () async {
            final archive = File(p.join(projectRoot.path, 'release.zip'))
              ..writeAsStringSync('not a zip');
            expect(await buildArgs(releaseArchive: archive), isEmpty);
          });
        });

        group('when platform was specified via arg results rest', () {
          setUp(() {
            when(() => argResults.rest).thenReturn(['ios', '--verbose']);
          });

          test('returns xcarchive zip', () async {
            final artifact = await runWithOverrides(patcher.buildPatchArtifact);
            expect(p.basename(artifact.path), endsWith('.zip'));
            verify(
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: ['--verbose'],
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

          test('calls the buildIpa passing the key', () async {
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
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });

          test('passes a key from --public-key-cmd to buildIpa', () async {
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
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: any(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });
        });

        test('returns xcarchive zip', () async {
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
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: captureAny(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                ddMaxBytes: any(named: 'ddMaxBytes'),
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
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                args: captureAny(named: 'args'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                base64PublicKey: any(named: 'base64PublicKey'),
                ddMaxBytes: any(named: 'ddMaxBytes'),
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
      const postLinkerFlutterRevision = // cspell: disable-next-line
          'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef';
      const appId = 'appId';
      const arch = 'aarch64';
      const releaseId = 1;
      const linkFileName = 'out.vmcode';
      const elfAotSnapshotFileName = 'out.aot';
      const releaseArtifact = ReleaseArtifact(
        id: 0,
        releaseId: releaseId,
        arch: arch,
        platform: ReleasePlatform.ios,
        hash: '#',
        size: 42,
        url: 'https://example.com',
        podfileLockHash: 'podfile-lock-hash',
        canSideload: true,
      );
      late File releaseArtifactFile;
      late Directory supplementDirectory;

      void setUpProjectRootArtifacts() {
        File(
          p.join(projectRoot.path, 'build', elfAotSnapshotFileName),
        ).createSync(recursive: true);
        Directory(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'framework',
            'Release',
            'App.xcframework',
          ),
        ).createSync(recursive: true);
        File(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'framework',
            'Release',
            'App.xcframework',
            'Products',
            'Applications',
            'Runner.app',
            'Frameworks',
            'App.framework',
            'App',
          ),
        ).createSync(recursive: true);
        File(
          p.join(projectRoot.path, 'build', 'ios', 'shorebird', 'App.ct.link'),
        ).createSync(recursive: true);
        File(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'shorebird',
            'App.class_table.json',
          ),
        ).createSync(recursive: true);
        File(
          p.join(projectRoot.path, 'build', linkFileName),
        ).createSync(recursive: true);
      }

      setUp(() {
        releaseArtifactFile = File(
          p.join(
            Directory.systemTemp.createTempSync().path,
            'release.xcarchive',
          ),
        )..createSync(recursive: true);
        supplementDirectory = Directory.systemTemp.createTempSync();

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => releaseArtifact);
        when(() => artifactManager.downloadFile(any())).thenAnswer((_) async {
          final tempDirectory = Directory.systemTemp.createTempSync();
          final file = File(p.join(tempDirectory.path, 'libapp.so'))
            ..createSync();
          return file;
        });
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer((invocation) async {
          final zipFile = invocation.namedArguments[#zipFile] as File;
          final outDir =
              invocation.namedArguments[#outputDirectory] as Directory;
          File(
            p.join(outDir.path, '${p.basename(zipFile.path)}.zip'),
          ).createSync();
        });
        when(() => artifactManager.getXcarchiveDirectory()).thenReturn(
          Directory(
            p.join(
              projectRoot.path,
              'build',
              'ios',
              'framework',
              'Release',
              'App.xcframework',
            ),
          ),
        );
        when(
          () => artifactManager.getIosAppDirectory(
            xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
          ),
        ).thenReturn(projectRoot);
        when(() => engineConfig.localEngine).thenReturn(null);
      });

      group('when patch .xcarchive does not exist', () {
        setUp(() {
          when(() => artifactManager.getXcarchiveDirectory()).thenReturn(null);
        });

        test('logs error and exits with code 70', () async {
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
        });
      });

      group('when linking', () {
        late Directory appDirectory;

        setUp(() {
          appDirectory = Directory(
            p.join(
              projectRoot.path,
              'build',
              'ios',
              'framework',
              'Release',
              'App.xcframework',
              'Products',
              'Applications',
              'Runner.app',
            ),
          );
          when(
            () => artifactManager.getIosAppDirectory(
              xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
            ),
          ).thenReturn(appDirectory);
          when(
            () => shorebirdEnv.flutterRevision,
          ).thenReturn(postLinkerFlutterRevision);
          when(
            () => apple.runLinker(
              kernelFile: any(named: 'kernelFile'),
              aotOutputFile: any(named: 'aotOutputFile'),
              releaseArtifact: any(named: 'releaseArtifact'),
              splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
              vmCodeFile: any(named: 'vmCodeFile'),
              ddMaxBytes: any(named: 'ddMaxBytes'),
            ),
          ).thenAnswer(
            (_) async => const LinkResult.success(linkPercentage: 100),
          );
          when(
            () => shorebirdArtifacts.getArtifactPath(
              artifact: ShorebirdArtifact.analyzeSnapshotIos,
            ),
          ).thenReturn('path/to/analyze_snapshot');
          when(
            aotTools.isGeneratePatchDiffBaseSupported,
          ).thenAnswer((_) async => true);
          when(
            () => aotTools.generatePatchDiffBase(
              analyzeSnapshotPath: any(named: 'analyzeSnapshotPath'),
              releaseSnapshot: any(named: 'releaseSnapshot'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((invocation) async {
            final outputDirectory =
                invocation.namedArguments[#outputDirectory] as Directory;
            return File(p.join(outputDirectory.path, 'diff_base'))
              ..createSync();
          });
          when(
            () => artifactManager.createDiff(
              releaseArtifactPath: any(named: 'releaseArtifactPath'),
              patchArtifactPath: any(named: 'patchArtifactPath'),
            ),
          ).thenAnswer((_) async => 'path/to/diff');
          setUpProjectRootArtifacts();
        });

        // The link, diff and bundle steps themselves are tested once in
        // apple_patcher_mixin_test.dart; these cover the iOS wiring.
        test(
          'links against the App binary in the release .app, using the '
          'release supplement',
          () async {
            await runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
                supplementDirectory: supplementDirectory,
              ),
            );

            verify(
              () => apple.runLinker(
                kernelFile: any(named: 'kernelFile'),
                aotOutputFile: any(named: 'aotOutputFile'),
                releaseArtifact: any(
                  named: 'releaseArtifact',
                  that: isA<File>().having(
                    (f) => f.path,
                    'path',
                    p.join(
                      appDirectory.path,
                      'Frameworks',
                      'App.framework',
                      'App',
                    ),
                  ),
                ),
                splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
                vmCodeFile: any(named: 'vmCodeFile'),
                ddMaxBytes: any(named: 'ddMaxBytes'),
              ),
            ).called(1);
            verify(
              () => apple.copySupplementFilesToSnapshotDirs(
                releaseSupplementDir: supplementDirectory,
                releaseSnapshotDir: any(named: 'releaseSnapshotDir'),
                patchSupplementDir: any(named: 'patchSupplementDir'),
                patchSnapshotDir: any(named: 'patchSnapshotDir'),
              ),
            ).called(1);
          },
        );

        test('passes --dd-max-bytes to the linker', () async {
          when(
            () => argResults[CommonArguments.ddMaxBytesArg.name],
          ).thenReturn('8192');

          await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          verify(
            () => apple.runLinker(
              kernelFile: any(named: 'kernelFile'),
              aotOutputFile: any(named: 'aotOutputFile'),
              releaseArtifact: any(named: 'releaseArtifact'),
              splitDebugInfoArgs: any(named: 'splitDebugInfoArgs'),
              vmCodeFile: any(named: 'vmCodeFile'),
              ddMaxBytes: 8192,
            ),
          ).called(1);
        });

        test('bundles the local lockfile hashes', () async {
          when(
            () => shorebirdEnv.iosPodfileLockHash,
          ).thenReturn('podfile-lock-hash');
          when(
            () => shorebirdEnv.iosPackageResolvedHash,
          ).thenReturn('package-resolved-hash');
          when(
            () => shorebirdEnv.iosNativePluginsHash,
          ).thenReturn('native-plugins-hash');

          final patchBundle = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(
            patchBundle[Arch.arm64]!.podfileLockHash,
            equals('podfile-lock-hash'),
          );
          expect(
            patchBundle[Arch.arm64]!.packageResolvedHash,
            equals('package-resolved-hash'),
          );
          expect(
            patchBundle[Arch.arm64]!.nativePluginsHash,
            equals('native-plugins-hash'),
          );
        });

        test('leaves no temporary files behind', () async {
          final systemTemp = createSystemTemp();
          await runWithSystemTemp(
            systemTemp,
            () => runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
              ),
            ),
          );

          expect(systemTemp.listSync(), isEmpty);
        });

        test('keeps a supplement directory it was given', () async {
          await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
              supplementDirectory: supplementDirectory,
            ),
          );

          expect(supplementDirectory.existsSync(), isTrue);
        });

        group('when the release .app does not exist', () {
          setUp(() {
            when(
              () => artifactManager.getIosAppDirectory(
                xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
              ),
            ).thenReturn(null);
          });

          test('exits with an error saying the .app is missing', () async {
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
                    'The release .xcarchive downloaded from Shorebird has no '
                    'Products/Applications/*.app directory.',
                hint: allOf(
                  startsWith('Re-run to download it again.'),
                  endsWith('Run: shorebird release ios'),
                ),
                exitCode: ExitCode.software,
              ),
            );
          });
        });

        group('when the release artifact is damaged', () {
          setUp(() {
            when(
              () => artifactManager.extractZip(
                zipFile: any(named: 'zipFile'),
                outputDirectory: any(named: 'outputDirectory'),
              ),
            ).thenThrow(
              ArchiveException('zip: end of central directory not found'),
            );
          });

          test('fails progress and exits naming the fix', () async {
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
                    'The release artifact downloaded from Shorebird is '
                    'damaged: zip: end of central directory not found',
                hint: allOf(
                  startsWith('Re-run to download it again.'),
                  endsWith('Run: shorebird release ios'),
                ),
                exitCode: ExitCode.software,
              ),
            );
            verify(() => progress.fail()).called(1);
          });
        });
      });
    });

    group('extractReleaseVersionFromArtifact', () {
      late File infoPlist;

      setUp(() {
        final xcarchiveDirectory = Directory(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'archive',
            'Runner.xcarchive',
          ),
        );
        infoPlist = File(p.join(xcarchiveDirectory.path, 'Info.plist'));
        when(
          () => artifactManager.getXcarchiveDirectory(),
        ).thenReturn(xcarchiveDirectory);
      });

      group('when xcarchive directory does not exist', () {
        setUp(() {
          when(() => artifactManager.getXcarchiveDirectory()).thenReturn(null);
        });

        test('exits with an error naming the expected archive path', () async {
          await expectLater(
            () => runWithOverrides(
              () => patcher.extractReleaseVersionFromArtifact(File('')),
            ),
            exitsWithError(
              message:
                  'No .xcarchive found in '
                  '${p.join(projectRoot.path, 'build', 'ios', 'archive')}, '
                  'where `flutter build ipa` writes it.',
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when Info.plist does not exist', () {
        test('exits with an error and the hint', () async {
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
          infoPlist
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
          infoPlist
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

      group('when linker is not enabled', () {
        test('returns correct metadata', () async {
          const metadata = CreatePatchMetadata(
            releasePlatform: ReleasePlatform.ios,
            usedIgnoreAssetChangesFlag: allowAssetDiffs,
            hasAssetChanges: false,
            usedIgnoreNativeChangesFlag: allowNativeDiffs,
            hasNativeChanges: true,
            inferredReleaseVersion: false,
            isSigned: false,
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
            runWithOverrides(
              () => patcher.updatedCreatePatchMetadata(metadata),
            ),
            completion(
              const CreatePatchMetadata(
                releasePlatform: ReleasePlatform.ios,
                usedIgnoreAssetChangesFlag: allowAssetDiffs,
                hasAssetChanges: false,
                usedIgnoreNativeChangesFlag: allowNativeDiffs,
                hasNativeChanges: true,
                inferredReleaseVersion: false,
                isSigned: false,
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

      group('when linker is enabled', () {
        const linkPercentage = 100.0;
        const linkMetadata = {'link': 'metadata'};

        setUp(() {
          patcher
            ..lastBuildLinkPercentage = linkPercentage
            ..lastBuildLinkMetadata = linkMetadata;
        });

        test('returns correct metadata', () async {
          const metadata = CreatePatchMetadata(
            releasePlatform: ReleasePlatform.ios,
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
            runWithOverrides(
              () => patcher.updatedCreatePatchMetadata(metadata),
            ),
            completion(
              const CreatePatchMetadata(
                releasePlatform: ReleasePlatform.ios,
                usedIgnoreAssetChangesFlag: allowAssetDiffs,
                hasAssetChanges: true,
                usedIgnoreNativeChangesFlag: allowNativeDiffs,
                hasNativeChanges: false,
                inferredReleaseVersion: false,
                linkPercentage: linkPercentage,
                linkMetadata: linkMetadata,
                isSigned: true,
                environment: BuildEnvironmentMetadata(
                  flutterRevision: flutterRevision,
                  operatingSystem: operatingSystem,
                  operatingSystemVersion: operatingSystemVersion,
                  shorebirdVersion: packageVersion,
                  xcodeVersion: xcodeVersion,
                  usesShorebirdCodePushPackage: false,
                  shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                ),
              ),
            ),
          );
        });
      });
    });
  }, testOn: 'mac-os');
}

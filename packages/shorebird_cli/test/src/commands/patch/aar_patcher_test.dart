import 'dart:io';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/android_archive_differ.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(AarPatcher, () {
    const packageName = 'com.example.my_flutter_module';
    const buildNumber = '1.0';

    late ArgParser argParser;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Directory projectRoot;
    late ShorebirdLogger logger;
    late PatchDiffChecker patchDiffChecker;
    late Progress progress;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late ShorebirdAndroidArtifacts shorebirdAndroidArtifacts;

    late AarPatcher patcher;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          engineConfigRef.overrideWith(() => const EngineConfig.empty()),
          loggerRef.overrideWith(() => logger),
          patchDiffCheckerRef.overrideWith(() => patchDiffChecker),
          platformRef.overrideWith(() => platform),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          shorebirdAndroidArtifactsRef.overrideWith(
            () => shorebirdAndroidArtifacts,
          ),
        },
      );
    }

    File patchArtifactForArch(Directory root, Arch arch, {String? flavor}) {
      return File(p.join(root.path, 'jni', arch.androidBuildPath, 'libapp.so'));
    }

    void setUpExtractedAarDirectory(Directory root) {
      for (final arch in Arch.values) {
        patchArtifactForArch(root, arch)
          ..createSync(recursive: true)
          ..writeAsStringSync(arch.arch);
      }
    }

    setUpAll(() {
      registerFallbackValue(const AndroidArchiveDiffer());
      registerFallbackValue(Directory(''));
      registerFallbackValue(FakeReleaseArtifact());
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(Uri.parse('https://example.com'));
    });

    setUp(() {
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
      patchDiffChecker = MockPatchDiffChecker();
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      when(
        () => shorebirdFlutter.patchPublicKeyEncoding(),
      ).thenAnswer((_) async => PatchPublicKeyEncoding.pkcs1);
      shorebirdValidator = MockShorebirdValidator();
      shorebirdAndroidArtifacts = MockShorebirdAndroidArtifacts();

      when(() => argResults['build-number']).thenReturn('1.0');
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);

      when(() => logger.progress(any())).thenReturn(progress);

      when(() => shorebirdEnv.androidPackageName).thenReturn(packageName);
      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);

      patcher = AarPatcher(
        argParser: argParser,
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('buildNumber', () {
      setUp(() {
        when(() => argResults['build-number']).thenReturn(buildNumber);
      });

      test('is the value of the build-number argument', () {
        expect(patcher.buildNumber, buildNumber);
      });
    });

    group('releaseType', () {
      test('is aar', () {
        expect(patcher.releaseType, ReleaseType.aar);
      });
    });

    group('minimumFlutterVersion', () {
      test('is null', () {
        // Patches of existing releases on any Flutter version are allowed.
        expect(patcher.minimumFlutterVersion, isNull);
      });
    });

    group('primaryReleaseArtifactArch', () {
      test('is aar', () {
        expect(patcher.primaryReleaseArtifactArch, equals('aar'));
      });
    });

    test('requires --release-version', () {
      expect(patcher.requiresReleaseVersionArg, isTrue);
    });

    group('assertPreconditions', () {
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

        group('when androidPackageName is null', () {
          setUp(() {
            when(() => shorebirdEnv.androidPackageName).thenReturn(null);
          });

          test('exits with a config error naming the fix', () async {
            await expectLater(
              () => runWithOverrides(patcher.assertPreconditions),
              exitsWithError(
                message: 'Could not find androidPackage in pubspec.yaml.',
                hint: contains('androidPackage:'),
                exitCode: ExitCode.config,
              ),
            );
          });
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
            ),
          ).called(1);
        });
      });
    });

    group('assertUnpatchableDiffs', () {
      const diffStatus = DiffStatus(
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
            showDexDiff: any(named: 'showDexDiff'),
          ),
        ).thenAnswer((_) async => diffStatus);
      });

      test('passes --show-dex-diff through to the checker', () async {
        when(() => argResults['show-dex-diff']).thenReturn(true);

        await runWithOverrides(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: FakeReleaseArtifact(),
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
            showDexDiff: true,
          ),
        ).called(1);
      });

      test('forwards result from patchDiffChecker', () async {
        final result = await runWithOverrides(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: FakeReleaseArtifact(),
            releaseArchive: File(''),
            patchArchive: File(''),
          ),
        );
        expect(result, equals(diffStatus));
        verify(
          () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
            localArchive: any(named: 'localArchive'),
            releaseArchive: any(named: 'releaseArchive'),
            archiveDiffer: any(named: 'archiveDiffer'),
            allowAssetChanges: any(named: 'allowAssetChanges'),
            allowNativeChanges: any(named: 'allowNativeChanges'),
            showDexDiff: any(named: 'showDexDiff'),
          ),
        ).called(1);
      });

      test('forwards bundleAssets and confirmAssetChanges', () async {
        patcher
          ..bundleAssets = true
          ..confirmAssetChanges = false;

        await runWithOverrides(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: FakeReleaseArtifact(),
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
            showDexDiff: any(named: 'showDexDiff'),
          ),
        ).called(1);
      });
    });

    group('buildPatchArtifact', () {
      const flutterVersionAndRevision = '3.10.6 (83305b5088)';

      setUp(() {
        when(
          () => shorebirdFlutter.getVersionAndRevision(),
        ).thenAnswer((_) async => flutterVersionAndRevision);
      });

      group('when build fails', () {
        final exception = ArtifactBuildException('error');

        setUp(() {
          when(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: any(named: 'buildNumber'),
              args: any(named: 'args'),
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
        setUp(() {
          when(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: any(named: 'buildNumber'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
              releaseSupplementDir: any(named: 'releaseSupplementDir'),
            ),
          ).thenAnswer((_) async => {});
        });

        test('builds against the release supplement', () async {
          final releaseSupplementDirectory = Directory.systemTemp
              .createTempSync();
          final abiDir = p.join(releaseSupplementDirectory.path, 'arm64-v8a');
          File(p.join(abiDir, 'App.ref.link')).createSync(recursive: true);
          patcher.releaseSupplementDirectory = releaseSupplementDirectory;

          await runWithOverrides(patcher.buildPatchArtifact);

          verify(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: any(named: 'buildNumber'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
              releaseSupplementDir: p.join(
                projectRoot.path,
                'build',
                'android',
                'shorebird_release',
              ),
            ),
          ).called(1);
        });

        group('when platform was specified via arg results rest', () {
          setUp(() {
            when(() => argResults.rest).thenReturn(['android', '--verbose']);
          });

          test('returns the aar artifact file', () async {
            final artifact = await runWithOverrides(patcher.buildPatchArtifact);

            expect(artifact, isA<File>());
            expect(
              artifact.path,
              endsWith(
                p.join(
                  'build',
                  'host',
                  'outputs',
                  'repo',
                  'com',
                  'example',
                  'my_flutter_module',
                  'flutter_release',
                  buildNumber,
                  'flutter_release-$buildNumber.aar',
                ),
              ),
            );

            verify(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: buildNumber,
                args: ['--verbose'],
              ),
            ).called(1);
          });
        });

        test('builds a flavored module with the flavor app ID', () async {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: 'default-app-id',
              flavors: {'internal': 'internal-app-id'},
            ),
          );
          when(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              appId: any(named: 'appId'),
              buildNumber: any(named: 'buildNumber'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async {});
          patcher = AarPatcher(
            argParser: argParser,
            argResults: argResults,
            flavor: 'internal',
            target: null,
          );

          await runWithOverrides(patcher.buildPatchArtifact);

          verify(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              appId: 'internal-app-id',
              buildNumber: buildNumber,
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).called(1);
        });

        test('builds only the architectures the release has', () async {
          final release = MockRelease();
          when(() => release.id).thenReturn(42);
          when(
            () => codePushClientWrapper.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              architectures: any(named: 'architectures'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => {Arch.arm64: FakeReleaseArtifact()});
          when(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: any(named: 'buildNumber'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(() async {
            await patcher.prepareForRelease(appId: 'app-id', release: release);
            await patcher.buildPatchArtifact(releaseVersion: '1.0.0+1');
          });

          verify(
            () => artifactBuilder.buildAar(
              releaseVersion: '1.0.0+1',
              buildNumber: buildNumber,
              targetPlatforms: [Arch.arm64],
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
            ),
          ).called(1);
        });

        group('when the key pair is provided', () {
          setUp(() {
            when(
              () => codeSigner.base64PublicKeyFromPem(
                any(),
                encoding: PatchPublicKeyEncoding.pkcs1,
              ),
            ).thenReturn('public_key_encoded');
          });

          test('calls buildIpa with the provided key', () async {
            when(
              () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
            ).thenReturn(true);

            final key = createTempFile('public.der')
              ..writeAsStringSync('public_key');

            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(key.path);
            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(key.path);
            await runWithOverrides(patcher.buildPatchArtifact);

            verify(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: buildNumber,
                args: any(named: 'args'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });

          test('passes a key from --public-key-cmd to buildAar', () async {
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
              () => codeSigner.base64PublicKeyFromPem(
                'pem-from-cmd',
                encoding: PatchPublicKeyEncoding.pkcs1,
              ),
            ).called(1);

            verify(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: buildNumber,
                args: any(named: 'args'),
                base64PublicKey: 'public_key_encoded',
              ),
            ).called(1);
          });
        });

        test('returns the aar artifact file', () async {
          final artifact = await runWithOverrides(patcher.buildPatchArtifact);

          expect(artifact, isA<File>());
          expect(
            artifact.path,
            endsWith(
              p.join(
                'build',
                'host',
                'outputs',
                'repo',
                'com',
                'example',
                'my_flutter_module',
                'flutter_release',
                buildNumber,
                'flutter_release-$buildNumber.aar',
              ),
            ),
          );

          verify(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: buildNumber,
              args: any(named: 'args'),
            ),
          ).called(1);
        });
      });
    });

    group('createPatchArtifacts', () {
      const appId = 'appId';
      const arch = 'aarch64';
      const releaseId = 1;
      const releaseArtifact = ReleaseArtifact(
        id: 0,
        releaseId: releaseId,
        arch: arch,
        platform: ReleasePlatform.android,
        hash: '#',
        size: 42,
        url: 'https://example.com',
        canSideload: true,
      );

      late File releaseArtifactFile;
      late Directory extractedAarDirectory;

      setUp(() {
        releaseArtifactFile = File('');
        when(
          () => artifactManager.downloadReleaseArtifact(
            any(),
            message: any(named: 'message'),
          ),
        ).thenAnswer((_) async => releaseArtifactFile);

        when(
          () => codePushClientWrapper.getReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            architectures: any(named: 'architectures'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer(
          (_) async => {
            Arch.arm32: releaseArtifact,
            Arch.arm64: releaseArtifact,
            Arch.x86_64: releaseArtifact,
          },
        );

        extractedAarDirectory = Directory.systemTemp.createTempSync();
        setUpExtractedAarDirectory(extractedAarDirectory);
        when(
          () => shorebirdAndroidArtifacts.extractAar(
            packageName: any(named: 'packageName'),
            buildNumber: any(named: 'buildNumber'),
            unzipFn: any(named: 'unzipFn'),
          ),
        ).thenAnswer((_) async => extractedAarDirectory);

        when(
          () => artifactManager.createDiff(
            patchArtifactPath: any(named: 'patchArtifactPath'),
            releaseArtifactPath: any(named: 'releaseArtifactPath'),
          ),
        ).thenAnswer((_) async {
          final diffPath = File(
            p.join(Directory.systemTemp.createTempSync().path, 'diff'),
          )..createSync();
          return diffPath.path;
        });
      });

      test('extracts the patch aar checking each entry', () async {
        await runWithOverrides(
          () => patcher.createPatchArtifacts(
            appId: appId,
            releaseId: releaseId,
            releaseArtifact: releaseArtifactFile,
          ),
        );

        verify(
          () => shorebirdAndroidArtifacts.extractAar(
            packageName: any(named: 'packageName'),
            buildNumber: any(named: 'buildNumber'),
            unzipFn: extractVerifiedZip,
          ),
        ).called(1);
      });

      group('when release artifact download fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadReleaseArtifact(
              any(),
              message: any(named: 'message'),
            ),
          ).thenThrow(Exception('error'));
        });

        test('exits naming the failed download', () async {
          await expectLater(
            () => runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
              ),
            ),
            exitsWithError(
              message: startsWith('Could not download the release artifact: '),
              hint: 'Run the command again once that is fixed.',
              exitCode: ExitCode.software,
            ),
          );

          verifyNever(
            () => shorebirdAndroidArtifacts.extractAar(
              packageName: any(named: 'packageName'),
              buildNumber: any(named: 'buildNumber'),
              unzipFn: any(named: 'unzipFn'),
            ),
          );
        });
      });

      group('when one arch is missing from the patch build', () {
        setUp(() {
          patchArtifactForArch(extractedAarDirectory, Arch.arm32).deleteSync();
        });

        test('skips missing arch and returns bundles for the rest', () async {
          final result = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(result.keys, unorderedEquals([Arch.arm64, Arch.x86_64]));
          verifyNever(() => progress.fail(any()));
          verify(
            () => logger.warn(
              any(
                that: allOf(
                  contains(
                    'This patch does not cover every architecture in the '
                    'release.',
                  ),
                  contains('Skipped: ${Arch.arm32.androidBuildPath}'),
                ),
              ),
            ),
          ).called(1);
        });
      });

      group('when every arch is missing from the patch build', () {
        setUp(() {
          for (final arch in Arch.values) {
            patchArtifactForArch(extractedAarDirectory, arch).deleteSync();
          }
        });

        test('fails progress and exits with an error', () async {
          await expectLater(
            () => runWithOverrides(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: releaseId,
                releaseArtifact: releaseArtifactFile,
              ),
            ),
            exitsWithError(
              message: startsWith('No patch artifacts produced'),
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );

          verify(() => progress.fail()).called(1);
        });
      });

      group('when diff creation fails', () {
        setUp(() {
          when(
            () => artifactManager.createDiff(
              releaseArtifactPath: any(named: 'releaseArtifactPath'),
              patchArtifactPath: any(named: 'patchArtifactPath'),
            ),
          ).thenThrow(Exception('error'));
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
              message: 'Failed to create the patch diff: Exception: error',
              exitCode: ExitCode.software,
            ),
          );

          verify(() => progress.fail()).called(1);
        });
      });

      group('when successful', () {
        test('returns map of archs to patch artifacts', () async {
          final patchArtifacts = await runWithOverrides(
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: releaseId,
              releaseArtifact: releaseArtifactFile,
            ),
          );

          expect(patchArtifacts, hasLength(3));
          expect(
            patchArtifacts.keys,
            containsAll([Arch.arm32, Arch.arm64, Arch.x86_64]),
          );
          expect(
            patchArtifacts.values,
            everyElement(isA<PatchArtifactBundle>()),
          );
        });

        group('when a private key is provided', () {
          setUp(() {
            final tempDir = Directory.systemTemp.createTempSync();
            final privateKey = File(p.join(tempDir.path, 'test-private.pem'))
              ..createSync();
            final publicKey = File(p.join(tempDir.path, 'test-public.pem'))
              ..writeAsStringSync('public-key-pem');

            when(
              () => argResults[CommonArguments.privateKeyArg.name],
            ).thenReturn(privateKey.path);
            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(publicKey.path);

            when(
              () => codeSigner.sign(
                message: any(named: 'message'),
                privateKeyPemFile: any(named: 'privateKeyPemFile'),
              ),
            ).thenAnswer((invocation) {
              final message = invocation.namedArguments[#message] as String;
              return '$message-signature';
            });
            when(
              () => codeSigner.verify(
                message: any(named: 'message'),
                signature: any(named: 'signature'),
                publicKeyPem: any(named: 'publicKeyPem'),
              ),
            ).thenReturn(true);
          });

          test(
            'returns patch artifact bundles with proper hash signatures',
            () async {
              final result = await runWithOverrides(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: releaseId,
                  releaseArtifact: releaseArtifactFile,
                ),
              );

              // Hash the patch artifacts and append '-signature' to get the
              // expected signatures, per the mock of [codeSigner.sign] above.
              final expectedSignatures = Arch.values
                  .map(
                    (arch) => patchArtifactForArch(extractedAarDirectory, arch),
                  )
                  .map((f) => sha256.convert(f.readAsBytesSync()).toString())
                  .map((hash) => '$hash-signature')
                  .toList();

              final signatures = result.values
                  .map((bundle) => bundle.hashSignature)
                  .toList();
              expect(signatures, equals(expectedSignatures));
            },
          );
        });
      });
    });

    group('extractReleaseVersionFromArtifact', () {
      test('throws UnimplementedError', () {
        expect(
          () => patcher.extractReleaseVersionFromArtifact(File('')),
          throwsUnimplementedError,
        );
      });
    });

    group('updatedCreatePatchMetadata', () {
      const allowAssetDiffs = false;
      const allowNativeDiffs = true;
      const flutterRevision = '853d13d954df3b6e9c2f07b72062f33c52a9a64b';
      const operatingSystem = 'Mac OS X';
      const operatingSystemVersion = '10.15.7';

      test('returns correct metadata', () async {
        const metadata = CreatePatchMetadata(
          releasePlatform: ReleasePlatform.android,
          usedIgnoreAssetChangesFlag: allowAssetDiffs,
          hasAssetChanges: false,
          usedIgnoreNativeChangesFlag: allowNativeDiffs,
          hasNativeChanges: false,
          inferredReleaseVersion: false,
          isSigned: false,
          environment: BuildEnvironmentMetadata(
            flutterRevision: flutterRevision,
            operatingSystem: operatingSystem,
            operatingSystemVersion: operatingSystemVersion,
            shorebirdVersion: packageVersion,
            shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
            usesShorebirdCodePushPackage: true,
          ),
        );

        expect(
          runWithOverrides(() => patcher.updatedCreatePatchMetadata(metadata)),
          completion(metadata),
        );
      });
    });
  });
}

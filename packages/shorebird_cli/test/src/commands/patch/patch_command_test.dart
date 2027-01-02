import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ArchiveException;
import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:equatable/equatable.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_summary.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/asset_patching/asset_extractor.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/build_flags.dart';
import 'package:shorebird_cli/src/build_history.dart';
import 'package:shorebird_cli/src/cache.dart' hide PatchArtifact;
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/deployment_track.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/interactive_mode.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/rollout_percentage.dart';
import 'package:shorebird_cli/src/rollout_schedule.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

class _FakeRelease extends Fake with Equatable implements Release {
  _FakeRelease({required this.updatedAt});

  @override
  final DateTime updatedAt;

  @override
  List<Object?> get props => [updatedAt];
}

class _MockAssetExtractor extends Mock implements AssetExtractor {}

void main() {
  useTempWorkingDirectory();
  group(PatchCommand, () {
    const appId = 'test-app-id';
    const appDisplayName = 'Test App';
    const arch = 'aarch64';
    const flutterRevision = '83305b5088e6fe327fb3334a73ff190828d85713';
    const flutterVersion = '3.22.0';
    const releasePlatform = ReleasePlatform.android;
    const releaseVersion = '1.2.3+1';
    const patchArtifactBundles = {
      Arch.arm32: PatchArtifactBundle(
        arch: 'arm32',
        hash: '#',
        size: 42,
        path: '',
      ),
    };
    const shorebirdYaml = ShorebirdYaml(appId: appId);
    const diffStatus = DiffStatus(
      hasAssetChanges: false,
      hasNativeChanges: false,
    );
    final patchMetadata = CreatePatchMetadata.forTest();

    final appMetadata = AppMetadata(
      appId: appId,
      displayName: appDisplayName,
      createdAt: DateTime(2023),
      updatedAt: DateTime(2023),
    );
    final release = Release(
      id: 0,
      appId: appId,
      version: releaseVersion,
      flutterRevision: flutterRevision,
      flutterVersion: flutterVersion,
      displayName: '1.2.3+1',
      platforms: const {
        releasePlatform: ReleasePlatformDetails(status: ReleaseStatus.active),
      },
      createdAt: DateTime(2023),
      updatedAt: DateTime(2023),
    );
    const releaseArtifact = ReleaseArtifact(
      id: 0,
      releaseId: 0,
      arch: arch,
      platform: releasePlatform,
      hash: '#',
      size: 42,
      url: 'https://example.com',
      canSideload: true,
    );
    const aabArtifact = ReleaseArtifact(
      id: 0,
      releaseId: 0,
      arch: arch,
      platform: releasePlatform,
      hash: '#',
      size: 42,
      url: 'https://example.com/release.aab',
      canSideload: true,
    );
    const supplementArtifact = ReleaseArtifact(
      id: 0,
      releaseId: 0,
      arch: arch,
      platform: releasePlatform,
      hash: '#',
      size: 422,
      url: 'https://example.com/supplement.zip',
      canSideload: false,
    );

    late AotTools aotTools;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late AssetExtractor assetExtractor;
    late Cache cache;
    late BuildHistory buildHistory;
    late CodePushClient codePushClient;
    late CodePushClientWrapper codePushClientWrapper;
    late Git git;
    late Auth auth;
    late ShorebirdLogger logger;
    late Patcher patcher;
    late Progress progress;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;

    late PatchCommand command;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          aotToolsRef.overrideWith(() => aotTools),
          authRef.overrideWith(() => auth),
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          assetExtractorRef.overrideWith(() => assetExtractor),
          assetPatchPlannerRef.overrideWith(AssetPatchPlanner.new),
          buildTraceSessionRef.overrideWith(
            () => BuildTraceSession(commandStartedAt: DateTime(2023)),
          ),
          cacheRef.overrideWith(() => cache),
          buildHistoryRef.overrideWith(() => buildHistory),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          gitRef.overrideWith(() => git),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdTracerRef.overrideWith(ShorebirdTracer.new),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(ExitCode.success);
      registerFallbackValue(FakeCreateBuildRunRequest());
      registerFallbackValue(CreatePatchMetadata.forTest());
      registerFallbackValue(const CreatePatchResponse(id: 1, number: 1));
      registerFallbackValue(DeploymentTrack.stable);
      registerFallbackValue(ReleaseType.android);
      registerFallbackValue(FakeDiffStatus());
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(FileSetDiff.empty());
      registerFallbackValue(release);
      registerFallbackValue(FakeReleaseArtifact());
      registerFallbackValue(<Arch>[]);
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(ReleaseType.android);
      registerFallbackValue(Uri.parse('https://example.com'));
    });

    void stubReleaseFlutterVersion(String version) {
      final versionedRelease = Release(
        id: release.id,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: version,
        displayName: release.displayName,
        platforms: const {
          ReleasePlatform.android: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        },
        createdAt: release.createdAt,
        updatedAt: release.updatedAt,
      );
      when(
        () => codePushClientWrapper.getRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
          notFoundExitCode: any(named: 'notFoundExitCode'),
        ),
      ).thenAnswer((_) async => versionedRelease);
      when(
        () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
      ).thenAnswer((_) async => [versionedRelease]);
    }

    setUp(() {
      auth = MockAuth();
      aotTools = MockAotTools();
      argResults = MockArgResults();
      artifactBuilder = MockArtifactBuilder();
      when(
        () => artifactBuilder.prepareBuildTrace(
          platform: any(named: 'platform'),
        ),
      ).thenAnswer((_) async {});
      when(artifactBuilder.writeBuildTraceSummary).thenReturn(null);
      artifactManager = MockArtifactManager();
      assetExtractor = _MockAssetExtractor();
      cache = MockCache();
      buildHistory = BuildHistory(runId: 'run-id');
      codePushClient = MockCodePushClient();
      codePushClientWrapper = MockCodePushClientWrapper();
      when(
        () => codePushClientWrapper.codePushClient,
      ).thenReturn(codePushClient);
      when(
        () => codePushClient.createBuildRun(
          appId: any(named: 'appId'),
          request: any(named: 'request'),
        ),
      ).thenAnswer((_) async => const CreateBuildRunResponse(id: 1));
      git = MockGit();
      logger = MockShorebirdLogger();
      progress = MockProgress();
      patcher = MockPatcher();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();
      final buildDirectory = Directory.systemTemp.createTempSync();
      addTearDown(() => buildDirectory.deleteSync(recursive: true));
      when(() => shorebirdEnv.buildDirectory).thenReturn(buildDirectory);

      when(() => argResults['dry-run']).thenReturn(false);
      when(() => argResults['platforms']).thenReturn(['android']);
      when(() => argResults['release-version']).thenReturn(releaseVersion);
      when(
        () => argResults[CommonArguments.minLinkPercentage.name],
      ).thenReturn(CommonArguments.minLinkPercentage.defaultValue);
      when(
        () => argResults['track'],
      ).thenReturn(DeploymentTrack.stable.channel);
      when(() => argResults.wasParsed(any())).thenReturn(true);
      when(() => argResults.wasParsed('staging')).thenReturn(false);
      when(
        () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
      ).thenReturn(false);
      when(
        () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
      ).thenReturn(false);
      when(
        () => argResults.wasParsed(CommonArguments.publicKeyCmd.name),
      ).thenReturn(false);
      when(
        () => argResults.wasParsed(CommonArguments.signCmd.name),
      ).thenReturn(false);
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.arguments).thenReturn([]);

      // Not a git checkout unless a test says otherwise.
      when(
        () => git.revParse(
          revision: any(named: 'revision'),
          directory: any(named: 'directory'),
        ),
      ).thenThrow(const ProcessException('git', ['rev-parse']));

      when(aotTools.isLinkDebugInfoSupported).thenAnswer((_) async => true);
      when(aotTools.isLinkMetadataSupported).thenAnswer((_) async => true);

      when(
        () => artifactManager.downloadReleaseArtifact(
          any(),
          message: any(named: 'message'),
        ),
      ).thenAnswer((_) async => File(''));
      when(
        () => artifactManager.extractZip(
          zipFile: any(named: 'zipFile'),
          outputDirectory: any(named: 'outputDirectory'),
        ),
      ).thenAnswer((_) async {});

      when(() => cache.updateAll()).thenAnswer((_) async => {});

      when(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      ).thenAnswer((_) async => appMetadata);
      when(
        () => codePushClientWrapper.getRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
          notFoundExitCode: any(named: 'notFoundExitCode'),
        ),
      ).thenAnswer((_) async => release);
      when(
        () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
      ).thenAnswer((_) async => [release]);
      when(
        () => patcher.uploadPatchArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          track: any(named: 'track'),
          artifacts: any(named: 'artifacts'),
          assetPlan: any(named: 'assetPlan'),
          metadata: any(named: 'metadata'),
          rolloutPercentage: any(named: 'rolloutPercentage'),
          rolloutSchedule: any(named: 'rolloutSchedule'),
          linkKey: any(named: 'linkKey'),
          gitSha: any(named: 'gitSha'),
          gitDirty: any(named: 'gitDirty'),
        ),
      ).thenAnswer((_) async => const CreatePatchResponse(id: 3, number: 2));
      when(
        () => patcher.uploadSymbolArtifacts(
          appId: any(named: 'appId'),
          patchId: any(named: 'patchId'),
          architectures: any(named: 'architectures'),
        ),
      ).thenAnswer((_) async {});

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
      when(
        () => codePushClientWrapper.getReleaseArtifact(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          arch: 'aab',
          platform: ReleasePlatform.android,
        ),
      ).thenAnswer((_) async => aabArtifact);
      when(
        () => codePushClientWrapper.maybeGetReleaseArtifact(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          arch: 'supplement',
          platform: ReleasePlatform.android,
        ),
      ).thenAnswer((_) async => supplementArtifact);

      when(
        () => logger.chooseOne<Release>(
          any(),
          choices: any(named: 'choices'),
          display: any(named: 'display'),
          hint: any(named: 'hint'),
        ),
      ).thenReturn(release);
      when(() => logger.progress(any())).thenReturn(progress);

      when(() => patcher.assertArgsAreValid()).thenAnswer((_) async {});
      when(() => patcher.assertPreconditions()).thenAnswer((_) async {});
      when(
        () => patcher.prepareForRelease(
          appId: any(named: 'appId'),
          release: any(named: 'release'),
        ),
      ).thenAnswer((_) async {});
      when(() => patcher.requiresReleaseVersionArg).thenReturn(false);
      when(
        () => patcher.extractReleaseVersionFromArtifact(any()),
      ).thenAnswer((_) async => releaseVersion);
      when(
        () => patcher.buildPatchArtifact(
          releaseVersion: any(named: 'releaseVersion'),
        ),
      ).thenAnswer((_) async => File(''));
      when(() => patcher.releaseType).thenReturn(ReleaseType.android);
      when(() => patcher.primaryReleaseArtifactArch).thenReturn('aab');
      when(
        () => patcher.createPatchArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          releaseArtifact: any(named: 'releaseArtifact'),
          supplementDirectory: any(named: 'supplementDirectory'),
        ),
      ).thenAnswer((_) async => patchArtifactBundles);
      when(
        () => patcher.updatedCreatePatchMetadata(any()),
      ).thenAnswer((_) async => patchMetadata);
      when(
        () => patcher.assertUnpatchableDiffs(
          releaseArtifact: any(named: 'releaseArtifact'),
          releaseArchive: any(named: 'releaseArchive'),
          patchArchive: any(named: 'patchArchive'),
        ),
      ).thenAnswer((_) async => diffStatus);

      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
      when(() => shorebirdEnv.flutterRevision).thenReturn(flutterRevision);
      when(
        () => shorebirdEnv.copyWith(
          flutterRevisionOverride: any(named: 'flutterRevisionOverride'),
        ),
      ).thenAnswer((invocation) {
        when(() => shorebirdEnv.flutterRevision).thenReturn(
          invocation.namedArguments[#flutterRevisionOverride] as String,
        );
        return shorebirdEnv;
      });
      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
      when(() => shorebirdEnv.usesShorebirdCodePushPackage).thenReturn(false);

      when(
        () => shorebirdFlutter.getVersionAndRevision(),
      ).thenAnswer((_) async => flutterRevision);
      when(
        () => shorebirdFlutter.installRevisionForBuild(
          revision: any(named: 'revision'),
          releaseType: any(named: 'releaseType'),
        ),
      ).thenAnswer((_) async => {});
      when(
        () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
      ).thenReturn(true);

      when(
        () => shorebirdValidator.validateFlavors(
          flavorArg: any(named: 'flavorArg'),
          releasePlatform: any(named: 'releasePlatform'),
        ),
      ).thenAnswer((_) async => {});

      command = PatchCommand(resolvePatcher: (_) => patcher)
        ..testArgResults = argResults
        ..testRunner = usageRunner();
    });

    test('has non-empty description', () {
      expect(command.description, isNotEmpty);
    });

    test('accepts a hidden --no-confirm and rejects --confirm', () {
      final parser = PatchCommand().argParser;
      expect(parser.options['no-confirm']!.hide, isTrue);
      expect(() => parser.parse(['--no-confirm']), returnsNormally);
      expect(
        () => parser.parse(['--confirm']),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts --channel as an alias of --track', () {
      final results = PatchCommand().argParser.parse(['--channel', 'beta']);
      expect(results['track'], equals('beta'));
    });

    test('accepts a hidden --dd-max-bytes option with no default', () {
      final option =
          PatchCommand().argParser.options[CommonArguments.ddMaxBytesArg.name]!;
      expect(option.hide, isTrue);
      expect(option.defaultsTo, isNull);
      expect(option.help, equals(CommonArguments.ddMaxBytesArg.description));
    });

    group('run', () {
      group('--dd-max-bytes', () {
        setUp(() {
          when(() => argResults['release-version']).thenReturn(releaseVersion);
        });

        void setDdMaxBytes(String value) {
          when(
            () => argResults[CommonArguments.ddMaxBytesArg.name],
          ).thenReturn(value);
        }

        for (final value in ['-1', 'lots', '1.5', '']) {
          test('rejects "$value" before building', () async {
            setDdMaxBytes(value);

            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  '--dd-max-bytes must be a non-negative integer '
                      '(got $value).',
                ),
              ),
            );
            verifyNever(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            );
          });
        }

        for (final value in ['0', '10000']) {
          test('accepts "$value"', () async {
            setDdMaxBytes(value);

            final exitCode = await runWithOverrides(command.run);

            expect(exitCode, equals(ExitCode.success.code));
          });
        }
      });

      group('when --staging is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('staging')).thenReturn(true);
        });

        test(
          'errors that --staging is unsupported and exits with usage code',
          () async {
            await expectLater(
              runWithOverrides(command.run),
              completion(equals(ExitCode.usage.code)),
            );
            verify(
              () => logger.err('--staging is no longer supported.'),
            ).called(1);
            verify(
              () => logger.info('Pass --track=staging instead.'),
            ).called(1);
          },
        );
      });

      group('when patching more than one platform', () {
        late Patcher iosPatcher;

        setUp(() {
          iosPatcher = MockPatcher();
          when(() => iosPatcher.releaseType).thenReturn(ReleaseType.ios);
          when(
            () => argResults['platforms'],
          ).thenReturn(['android', 'ios']);
          command =
              PatchCommand(
                  resolvePatcher: (type) =>
                      type == ReleaseType.ios ? iosPatcher : patcher,
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();
        });

        test(
          'checks every platform before building any of them',
          () async {
            when(
              () => iosPatcher.assertPreconditions(),
            ).thenThrow(ProcessExit(ExitCode.config.code));

            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithCode(ExitCode.config),
            );

            verify(() => patcher.assertPreconditions()).called(1);
            verify(
              () => logger.info(
                'Stopped while checking ios. Nothing was built or published.',
              ),
            ).called(1);
            verifyNever(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            );
            verifyNever(
              () => patcher.uploadPatchArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                metadata: any(named: 'metadata'),
                track: any(named: 'track'),
                artifacts: any(named: 'artifacts'),
                linkKey: any(named: 'linkKey'),
                gitSha: any(named: 'gitSha'),
                gitDirty: any(named: 'gitDirty'),
              ),
            );
          },
        );
      });
    });

    group('linking', () {
      const sha = 'abc1234def5678abc1234def5678abc1234def56';
      final twoPlatformRelease = Release(
        id: release.id,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        displayName: release.displayName,
        platforms: const {
          ReleasePlatform.android: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        },
        createdAt: release.createdAt,
        updatedAt: release.updatedAt,
      );

      late Patcher iosPatcher;

      void stubUpload(Patcher p, CreatePatchResponse response) {
        when(
          () => p.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            metadata: any(named: 'metadata'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        ).thenAnswer((_) async => response);
      }

      Patcher stubbedPatcher(ReleaseType type) {
        final p = MockPatcher();
        when(() => p.releaseType).thenReturn(type);
        when(p.assertArgsAreValid).thenAnswer((_) async {});
        when(p.assertPreconditions).thenAnswer((_) async {});
        when(
          () => p.prepareForRelease(
            appId: any(named: 'appId'),
            release: any(named: 'release'),
          ),
        ).thenAnswer((_) async {});
        when(() => p.requiresReleaseVersionArg).thenReturn(false);
        when(
          () => p.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => File(''));
        when(() => p.primaryReleaseArtifactArch).thenReturn('aab');
        when(
          () => p.createPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            releaseArtifact: any(named: 'releaseArtifact'),
            supplementDirectory: any(named: 'supplementDirectory'),
          ),
        ).thenAnswer((_) async => patchArtifactBundles);
        when(
          () => p.updatedCreatePatchMetadata(any()),
        ).thenAnswer((_) async => patchMetadata);
        when(
          () => p.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenAnswer((_) async => diffStatus);
        return p;
      }

      void stubCleanCheckout({String status = ''}) {
        when(
          () => git.revParse(
            revision: 'HEAD',
            directory: any(named: 'directory'),
          ),
        ).thenAnswer((_) async => sha);
        when(
          () => git.statusPorcelain(directory: any(named: 'directory')),
        ).thenAnswer((_) async => status);
      }

      void patchBothPlatforms() {
        when(() => argResults['platforms']).thenReturn(['android', 'ios']);
        command =
            PatchCommand(
                resolvePatcher: (type) =>
                    type == ReleaseType.ios ? iosPatcher : patcher,
              )
              ..testArgResults = argResults
              ..testRunner = usageRunner();
      }

      ReleasePatch publishedRow({
        required ReleasePlatform platform,
        required int number,
        String? linkKey = sha,
        String? channel = 'stable',
        bool hasArtifacts = true,
        bool isRolledBack = false,
        String hash = '#',
        double? rolloutPercentage,
      }) => ReleasePatch(
        id: number * 10,
        number: number,
        channel: channel,
        rolloutPercentage: rolloutPercentage,
        artifacts: [
          if (hasArtifacts)
            PatchArtifact(
              id: 1,
              patchId: number * 10,
              // The arch of patchArtifactBundles, which the patcher builds.
              arch: 'arm32',
              platform: platform,
              hash: hash,
              size: 1,
              createdAt: DateTime(2023),
            ),
        ],
        isRolledBack: isRolledBack,
        platform: platform,
        linkKey: linkKey,
      );

      void stubLinkedPatches(List<ReleasePatch> patches) {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async => patches);
      }

      setUp(() {
        iosPatcher = stubbedPatcher(ReleaseType.ios);
        stubUpload(patcher, const CreatePatchResponse(id: 3, number: 2));
        stubUpload(iosPatcher, const CreatePatchResponse(id: 4, number: 2));
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer((_) async => twoPlatformRelease);
        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => aabArtifact);
        stubLinkedPatches([]);
      });

      group('--patch-key', () {
        for (final value in ['', '  ']) {
          test('rejects "$value"', () async {
            when(() => argResults['patch-key']).thenReturn(value);

            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  '--patch-key cannot be empty.',
                ),
              ),
            );
          });
        }

        test('rejects a key longer than the server accepts', () async {
          when(() => argResults['patch-key']).thenReturn('k' * 256);

          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                '--patch-key must be at most 255 characters (got 256).',
              ),
            ),
          );
        });

        test('rejects --patch-key with --no-link', () async {
          when(() => argResults['patch-key']).thenReturn('key');
          when(() => argResults['no-link']).thenReturn(true);

          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                'Pass --patch-key or --no-link, not both.',
              ),
            ),
          );
        });

        test('sends the key given, trimmed', () async {
          when(() => argResults['patch-key']).thenReturn(' my-key ');

          await runWithOverrides(command.run);

          verify(
            () => patcher.uploadPatchArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              track: any(named: 'track'),
              artifacts: any(named: 'artifacts'),
              metadata: any(named: 'metadata'),
              linkKey: 'my-key',
            ),
          ).called(1);
        });
      });

      test('names the account when several are logged in', () async {
        when(() => auth.credentialKind).thenReturn(CredentialKind.login);
        when(() => auth.fetchEmail()).thenAnswer((_) async => 'sam@acme.com');
        when(() => auth.accounts).thenReturn([
          (path: 'a', email: 'sam@acme.com'),
          (path: 'b', email: 'sam@personal.dev'),
        ]);
        await runWithOverrides(command.run);
        verify(
          () => logger.info(any(that: contains('Using account'))),
        ).called(1);
      });

      test("sends HEAD's SHA as the key on a clean tree", () async {
        stubCleanCheckout();

        await runWithOverrides(command.run);

        verify(
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            metadata: any(named: 'metadata'),
            linkKey: sha,
            gitSha: sha,
            gitDirty: false,
          ),
        ).called(1);
      });

      test('sends the commit but no key with --no-link', () async {
        stubCleanCheckout();
        when(() => argResults['no-link']).thenReturn(true);

        await runWithOverrides(command.run);

        verify(
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            metadata: any(named: 'metadata'),
            gitSha: sha,
            gitDirty: false,
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        );
      });

      group('says what linking did', () {
        Future<void> publishWith(PatchLink link) async {
          stubCleanCheckout();
          stubUpload(
            patcher,
            CreatePatchResponse(id: 3, number: 7, link: link),
          );
          await runWithOverrides(command.run);
        }

        test('when linked', () async {
          await publishWith(
            const PatchLink(
              result: 'linked',
              platforms: ['ios'],
            ),
          );
          verify(
            () =>
                logger.info('Linked Android to patch 7 (iOS, commit abc1234).'),
          ).called(1);
        });

        test('when linked by --patch-key', () async {
          when(() => argResults['patch-key']).thenReturn('my-key');
          await publishWith(
            const PatchLink(
              result: 'linked',
              platforms: ['ios'],
            ),
          );
          verify(
            () => logger.info('Linked Android to patch 7 (iOS).'),
          ).called(1);
        });

        test('when linked without other platforms named', () async {
          when(() => argResults['patch-key']).thenReturn('my-key');
          await publishWith(const PatchLink(result: 'linked'));
          verify(() => logger.info('Linked Android to patch 7.')).called(1);
        });

        test('when an unfinished patch was resumed', () async {
          await publishWith(const PatchLink(result: 'reused'));
          verify(
            () => logger.info('Resumed the unfinished patch 7 for Android.'),
          ).called(1);
        });

        test('when the platform has a newer patch', () async {
          await publishWith(
            const PatchLink(
              result: 'not_linked',
              reason: 'platform_has_newer_patch',
              linkNumber: 5,
              platformPatchNumber: 6,
            ),
          );
          verify(
            () => logger.info(
              'Not linked: Android already has patch 6 on release '
              '$releaseVersion, so it cannot join patch 5. Android is '
              'patch 7.',
            ),
          ).called(1);
        });

        test('when the platform has a newer patch it does not name', () async {
          await publishWith(
            const PatchLink(
              result: 'not_linked',
              reason: 'platform_has_newer_patch',
              linkNumber: 5,
            ),
          );
          verify(
            () => logger.info(
              'Not linked: Android already has a newer patch on release '
              '$releaseVersion, so it cannot join patch 5. Android is '
              'patch 7.',
            ),
          ).called(1);
        });

        test('when the platform already published under the key', () async {
          await publishWith(
            const PatchLink(
              result: 'not_linked',
              reason: 'platform_already_patched',
              linkNumber: 5,
            ),
          );
          verify(
            () => logger.info(
              'Not linked: Android already published patch 5 under this '
              'key. Android is patch 7.',
            ),
          ).called(1);
        });

        test('names an unknown platform as the server sent it', () async {
          await publishWith(
            const PatchLink(result: 'linked', platforms: ['web']),
          );
          verify(
            () =>
                logger.info('Linked Android to patch 7 (web, commit abc1234).'),
          ).called(1);
        });

        test('when the number is rolled back', () async {
          await publishWith(
            const PatchLink(
              result: 'not_linked',
              reason: 'number_rolled_back',
              linkNumber: 5,
            ),
          );
          verify(
            () => logger.info(
              'Not linked: patch 5 is rolled back on a platform, so Android '
              'cannot join it. Android is patch 7.',
            ),
          ).called(1);
        });

        test('when the reason is one it does not know', () async {
          await publishWith(
            const PatchLink(result: 'not_linked', reason: 'something_new'),
          );
          verify(
            () => logger.info(
              'Not linked: Android could not join the patch for other '
              'platforms. Android is patch 7.',
            ),
          ).called(1);
        });

        test('nothing when there was nothing to link to', () async {
          await publishWith(const PatchLink(result: 'none'));
          verifyNever(
            () => logger.info(any(that: contains('inked'))),
          );
        });
      });

      group('when patching more than one platform', () {
        setUp(patchBothPlatforms);

        test('sends one key with every platform', () async {
          stubCleanCheckout();

          await runWithOverrides(command.run);

          for (final p in [patcher, iosPatcher]) {
            verify(
              () => p.uploadPatchArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                track: any(named: 'track'),
                artifacts: any(named: 'artifacts'),
                metadata: any(named: 'metadata'),
                linkKey: sha,
                gitSha: sha,
                gitDirty: false,
              ),
            ).called(1);
          }
          verify(
            () => git.statusPorcelain(directory: any(named: 'directory')),
          ).called(1);
        });

        test('sends one random key outside a git checkout', () async {
          final keys = <String?>[];
          for (final p in [patcher, iosPatcher]) {
            when(
              () => p.uploadPatchArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                track: any(named: 'track'),
                artifacts: any(named: 'artifacts'),
                metadata: any(named: 'metadata'),
                rolloutPercentage: any(named: 'rolloutPercentage'),
                linkKey: any(named: 'linkKey'),
                gitSha: any(named: 'gitSha'),
                gitDirty: any(named: 'gitDirty'),
              ),
            ).thenAnswer((invocation) async {
              keys.add(invocation.namedArguments[#linkKey] as String?);
              return const CreatePatchResponse(id: 3, number: 2);
            });
          }

          await runWithOverrides(command.run);

          expect(keys, hasLength(2));
          expect(keys.first, isNotNull);
          expect(keys.last, equals(keys.first));
        });

        test('says once how to raise the rollout of a shared number, for '
            'the platforms it published', () async {
          when(() => argResults['rollout']).thenReturn('10');

          await runWithOverrides(command.run);

          verify(
            () => logger.info(
              any(
                that: allOf(
                  startsWith('Patch 2 on release'),
                  contains(
                    '--patch-number 2 --percentage <percentage> '
                    '--platforms android,ios',
                  ),
                ),
              ),
            ),
          ).called(1);
        });

        test('says once which platforms got which number', () async {
          await runWithOverrides(command.run);

          verify(
            () => logger.success('\n✅ Published patch 2 (Android, iOS)!'),
          ).called(1);
        });

        test('names each number when platforms got different ones', () async {
          stubUpload(iosPatcher, const CreatePatchResponse(id: 4, number: 3));

          await runWithOverrides(command.run);

          verify(
            () => logger.success(
              '\n✅ Published patch 2 (Android) and patch 3 (iOS)!',
            ),
          ).called(1);
        });

        test('says platforms on different releases do not link', () async {
          stubCleanCheckout();
          final olderRelease = Release(
            id: 99,
            appId: appId,
            version: '1.0.0+1',
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: '1.0.0+1',
            platforms: twoPlatformRelease.platforms,
            createdAt: release.createdAt,
            updatedAt: release.updatedAt,
          );
          var calls = 0;
          when(
            () => codePushClientWrapper.getRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
              notFoundExitCode: any(named: 'notFoundExitCode'),
            ),
          ).thenAnswer(
            (_) async => calls++ == 0 ? twoPlatformRelease : olderRelease,
          );
          stubUpload(iosPatcher, const CreatePatchResponse(id: 4, number: 1));

          await runWithOverrides(command.run);

          verify(
            () => logger.success(
              '\n✅ Published patch 2 on release $releaseVersion (Android) and '
              'patch 1 on release 1.0.0+1 (iOS)!',
            ),
          ).called(1);
          verify(
            () => logger.info(
              'Not linked across releases: patches share a number only '
              'within one release, and these platforms patched different '
              'ones (Android $releaseVersion, iOS 1.0.0+1).',
            ),
          ).called(1);
        });

        group('when a platform fails after another was published', () {
          setUp(() {
            when(
              () => iosPatcher.uploadPatchArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                track: any(named: 'track'),
                artifacts: any(named: 'artifacts'),
                metadata: any(named: 'metadata'),
                rolloutPercentage: any(named: 'rolloutPercentage'),
                linkKey: any(named: 'linkKey'),
                gitSha: any(named: 'gitSha'),
                gitDirty: any(named: 'gitDirty'),
              ),
            ).thenThrow(ProcessExit(ExitCode.software.code));
          });

          test('prints the command that finishes a random key', () async {
            when(() => argResults.arguments).thenReturn([
              '--platforms=android,ios',
              '--release-version=$releaseVersion',
            ]);

            await expectLater(
              runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );

            final message =
                verify(
                      () => logger.info(
                        captureAny(
                          that: startsWith('To give the remaining platforms'),
                        ),
                      ),
                    ).captured.single
                    as String;
            expect(
              message,
              matches(
                RegExp(
                  '^To give the remaining platforms the same patch number, '
                  r'run:\n  .*shorebird patch --platforms=ios '
                  '--patch-key=[0-9a-f-]{36} '
                  '--release-version=${RegExp.escape(releaseVersion)}',
                ),
              ),
            );
          });

          test('keeps every other argument, quoted for a shell', () async {
            when(() => argResults.arguments).thenReturn([
              '-p',
              'android',
              '--platforms',
              'ios',
              '--rollout-steps=10,50,100',
              '--pause-weekends',
              '--dart-define=GREETING=hello world',
              '--',
              '--verbose',
            ]);

            await expectLater(
              runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );

            final message =
                verify(
                      () => logger.info(
                        captureAny(
                          that: startsWith('To give the remaining platforms'),
                        ),
                      ),
                    ).captured.single
                    as String;
            expect(
              message,
              matches(
                RegExp(
                  '--platforms=ios --patch-key=[0-9a-f-]{36} '
                  '--rollout-steps=10,50,100 --pause-weekends '
                  "'--dart-define=GREETING=hello world' -- --verbose",
                ),
              ),
            );
            expect(message, isNot(contains('android')));
          });

          test('with --json, puts the key and what published in the error '
              'envelope', () async {
            final tracker = JsonEnvelopeTracker();
            await expectLater(
              runScoped(
                () => runWithOverrides(command.run),
                values: {
                  isJsonModeRef.overrideWith(() => true),
                  jsonEnvelopeTrackerRef.overrideWith(() => tracker),
                },
              ),
              exitsWithCode(ExitCode.software),
            );

            final data = tracker.errorData!;
            expect(data['link_key'], matches(RegExp(r'^[0-9a-f-]{36}$')));
            expect(data['unfinished_platforms'], equals(['ios']));
            final patches = data['patches'] as List<Object?>;
            expect(patches, hasLength(1));
            verifyNever(
              () => logger.info(
                any(that: startsWith('To give the remaining platforms')),
              ),
            );
          });

          test('says what was published before the failure', () async {
            await expectLater(
              runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );

            verify(
              () => logger.success('\n✅ Published patch 2 (Android)!'),
            ).called(1);
          });

          test('prints nothing to resume a commit key', () async {
            stubCleanCheckout();

            await expectLater(
              runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );

            verifyNever(
              () => logger.info(
                any(that: startsWith('To give the remaining platforms')),
              ),
            );
          });

          test('a rerun on the same commit skips Android', () async {
            stubCleanCheckout();
            await expectLater(
              runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );
            verify(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ).called(1);

            clearInteractions(codePushClientWrapper);
            clearInteractions(logger);
            clearInteractions(patcher);
            // The server now has Android's patch under the commit.
            stubLinkedPatches([
              publishedRow(platform: ReleasePlatform.android, number: 2),
            ]);
            stubUpload(
              iosPatcher,
              const CreatePatchResponse(
                id: 4,
                number: 2,
                link: PatchLink(
                  result: 'linked',
                  platforms: ['android'],
                ),
              ),
            );
            patchBothPlatforms();

            await runWithOverrides(command.run);

            verifyNever(
              () => patcher.uploadPatchArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                track: any(named: 'track'),
                artifacts: any(named: 'artifacts'),
                metadata: any(named: 'metadata'),
                rolloutPercentage: any(named: 'rolloutPercentage'),
                linkKey: any(named: 'linkKey'),
                gitSha: any(named: 'gitSha'),
                gitDirty: any(named: 'gitDirty'),
              ),
            );
            verify(
              () => codePushClientWrapper.getReleasePatches(
                appId: appId,
                releaseId: twoPlatformRelease.id,
              ),
            ).called(1);
            verify(
              () => logger.info('Android already published as patch 2.'),
            ).called(1);
            verify(
              () => logger.info(
                'Linked iOS to patch 2 (Android, commit abc1234).',
              ),
            ).called(1);
            verify(
              () => logger.success('\n✅ Published patch 2 (iOS)!'),
            ).called(1);
          });
        });
      });

      group('skipping a platform published under the key', () {
        setUp(stubCleanCheckout);

        Future<void> upload() => patcher.uploadPatchArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          track: any(named: 'track'),
          artifacts: any(named: 'artifacts'),
          metadata: any(named: 'metadata'),
          rolloutPercentage: any(named: 'rolloutPercentage'),
          linkKey: any(named: 'linkKey'),
          gitSha: any(named: 'gitSha'),
          gitDirty: any(named: 'gitDirty'),
        );

        Future<void> expectPublished({required bool published}) async {
          await runWithOverrides(command.run);
          if (published) {
            verify(upload).called(1);
          } else {
            verifyNever(upload);
          }
        }

        test(
          'skips when its newest patch on the track is the same build',
          () async {
            stubLinkedPatches([
              publishedRow(platform: ReleasePlatform.android, number: 2),
            ]);
            await expectPublished(published: false);
            verify(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ).called(1);
            verify(
              () => logger.info('Android already published as patch 2.'),
            ).called(1);
            verifyNever(
              () => logger.info(any(that: contains('keeps its rollout'))),
            );
          },
        );

        test('publishes again when the build differs', () async {
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              hash: 'other',
            ),
          ]);
          await expectPublished(published: true);
          verify(
            () => logger.info(
              "Android's build differs from patch 2, built from this commit, "
              'so it is published again.',
            ),
          ).called(1);
        });

        test('publishes again when the build has another arch', () async {
          final row = publishedRow(
            platform: ReleasePlatform.android,
            number: 2,
          );
          stubLinkedPatches([
            row.copyWith(
              artifacts: [
                ...row.artifacts,
                PatchArtifact(
                  id: 2,
                  patchId: row.id,
                  arch: 'aarch64',
                  platform: ReleasePlatform.android,
                  hash: '#',
                  size: 1,
                  createdAt: DateTime(2023),
                ),
              ],
            ),
          ]);
          await expectPublished(published: true);
        });

        test('says how to change the rollout of a skipped patch', () async {
          when(() => argResults['rollout']).thenReturn('50');
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              rolloutPercentage: 10,
            ),
          ]);
          await expectPublished(published: false);
          verify(
            () => logger.info(
              'Patch 2 keeps its rollout. To change it, run:\n'
              '  shorebird patches rollout --release-version $releaseVersion '
              '--patch-number 2 --percentage <percentage>',
            ),
          ).called(1);
        });

        test('says nothing new was published', () async {
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.android, number: 2),
          ]);

          await runWithOverrides(command.run);

          verify(() => logger.info('\nNothing new to publish.')).called(1);
          verifyNever(() => logger.success(any(that: contains('Published'))));
        });

        test('reports the skipped platform in --json', () async {
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.android, number: 2),
          ]);
          final (:exitCode, :json) = await captureJson(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
          );
          expect(exitCode, equals(ExitCode.success.code));
          final data = json['data'] as Map<String, dynamic>;
          expect(data['link_key'], equals(sha));
          expect(
            (data['patches'] as List).single,
            containsPair('already_published', true),
          );
        });

        test('builds when the patch is on another track', () async {
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              channel: 'staging',
            ),
          ]);
          await expectPublished(published: true);
        });

        test('builds when the patch has no artifacts', () async {
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              hasArtifacts: false,
            ),
          ]);
          await expectPublished(published: true);
        });

        test('builds when a newer patch under the key is unfinished', () async {
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.android, number: 2),
            publishedRow(
              platform: ReleasePlatform.android,
              number: 3,
              channel: null,
            ),
          ]);
          await expectPublished(published: true);
        });

        test("builds when only another platform's patch has the key", () async {
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.ios, number: 2),
          ]);
          await expectPublished(published: true);
        });

        test('builds when the patch does not have the key', () async {
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              linkKey: null,
            ),
          ]);
          await expectPublished(published: true);
        });

        test('builds with --patch-key, which does not name a commit', () async {
          when(() => argResults['patch-key']).thenReturn('hotfix');
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              linkKey: 'hotfix',
            ),
          ]);
          await expectPublished(published: true);
        });

        test('builds when the platform has a newer patch', () async {
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.android, number: 2),
            publishedRow(
              platform: ReleasePlatform.android,
              number: 3,
              linkKey: 'other',
            ),
          ]);
          await expectPublished(published: true);
        });

        test('builds when the patch is rolled back', () async {
          stubLinkedPatches([
            publishedRow(
              platform: ReleasePlatform.android,
              number: 2,
              isRolledBack: true,
            ),
          ]);
          await expectPublished(published: true);
        });

        test('does not look on a dirty tree', () async {
          stubCleanCheckout(status: ' M lib/main.dart\n');
          when(() => shorebirdEnv.isRunningOnCI).thenReturn(true);
          stubLinkedPatches([
            publishedRow(platform: ReleasePlatform.android, number: 2),
          ]);
          await expectPublished(published: true);
          verifyNever(
            () => codePushClientWrapper.getReleasePatches(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          );
        });
      });
    });

    group('createPatch', () {
      test('checks the patcher once when run already checked it', () async {
        await runWithOverrides(command.run);

        verify(() => patcher.assertPreconditions()).called(1);
        verify(() => patcher.assertArgsAreValid()).called(1);
      });

      test('publishes the patch', () async {
        await runWithOverrides(() => command.createPatch(patcher));

        verify(
          () => patcher.uploadPatchArtifacts(
            appId: appId,
            releaseId: any(named: 'releaseId'),
            metadata: any(named: 'metadata'),
            track: any(named: 'track'),
            artifacts: patchArtifactBundles,
          ),
        ).called(1);
      });

      group('when the patcher has a minimum Flutter version', () {
        final minimumFlutterVersion = Version(3, 27, 4);

        setUp(() {
          when(
            () => patcher.minimumFlutterVersion,
          ).thenReturn(minimumFlutterVersion);
        });

        group('when the release Flutter version is older', () {
          setUp(() {
            when(() => patcher.releaseType).thenReturn(ReleaseType.ios);
            when(
              () => codePushClientWrapper.getRelease(
                appId: any(named: 'appId'),
                releaseVersion: any(named: 'releaseVersion'),
                notFoundExitCode: any(named: 'notFoundExitCode'),
              ),
            ).thenAnswer(
              (_) async => Release(
                id: release.id,
                appId: release.appId,
                version: release.version,
                flutterRevision: release.flutterRevision,
                flutterVersion: release.flutterVersion,
                displayName: release.displayName,
                platforms: const {
                  ReleasePlatform.ios: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: release.createdAt,
                updatedAt: release.updatedAt,
              ),
            );
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => Version(3, 0, 0));
          });

          test(
            'exits with an error saying a newer Flutter is needed',
            () async {
              await expectLater(
                () => runWithOverrides(() => command.createPatch(patcher)),
                exitsWithError(
                  message:
                      'Release ${release.version} was built with Flutter '
                      '$flutterRevision, but patching with `ios` needs at '
                      'least Flutter $minimumFlutterVersion (see '
                      '$supportedFlutterVersionsUrl).',
                  hint:
                      'A release cannot change Flutter versions, so create a '
                      'new release with the latest Flutter to patch. Run: '
                      'shorebird release ios',
                  exitCode: ExitCode.software,
                ),
              );

              verifyNever(
                () => codePushClientWrapper.getReleaseArtifact(
                  appId: any(named: 'appId'),
                  releaseId: any(named: 'releaseId'),
                  arch: any(named: 'arch'),
                  platform: any(named: 'platform'),
                ),
              );
              verifyNever(
                () => patcher.buildPatchArtifact(
                  releaseVersion: any(named: 'releaseVersion'),
                ),
              );
            },
          );
        });

        group('when the release Flutter version is a side version', () {
          setUp(() {
            when(() => shorebirdFlutter.getVersion()).thenAnswer(
              (_) async => Version.parse('$minimumFlutterVersion-sb.1'),
            );
          });

          test('builds the patch', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ).called(1);
          });
        });

        group('when the release Flutter version is supported', () {
          setUp(() {
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => minimumFlutterVersion);
          });

          test(
            "reads the release's Flutter version after installing it",
            () async {
              String? revisionWhenRead;
              when(() => shorebirdFlutter.getVersion()).thenAnswer((_) async {
                revisionWhenRead = shorebirdEnv.flutterRevision;
                return minimumFlutterVersion;
              });

              await runWithOverrides(() => command.createPatch(patcher));

              verifyInOrder([
                () => shorebirdFlutter.installRevisionForBuild(
                  revision: release.flutterRevision,
                  releaseType: any(named: 'releaseType'),
                ),
                () => shorebirdFlutter.getVersion(),
                () => codePushClientWrapper.getReleaseArtifact(
                  appId: appId,
                  releaseId: release.id,
                  arch: any(named: 'arch'),
                  platform: releasePlatform,
                ),
              ]);
              expect(revisionWhenRead, equals(release.flutterRevision));
            },
          );

          test('builds the patch', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ).called(1);
          });
        });

        group('when the release Flutter version is unknown', () {
          setUp(() {
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => null);
          });

          test('builds the patch', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ).called(1);
          });
        });
      });

      group('when shorebird.yaml sets patch_verification: install_only', () {
        const brokenEngine = '6eae37c3bd60906cfaa3b026b3271b896a76e46f';
        const releaseFlutterRevision = 'release-flutter-revision';
        const warning =
            '''
shorebird.yaml sets `patch_verification: install_only`, which does not check patch signatures with Flutter $flutterRevision, the Flutter release $releaseVersion was built with. If the release was built with this setting, devices on it will install this patch without checking its signature.
To have signatures checked, remove `patch_verification` from shorebird.yaml (or set it to `strict`) and create a new release, or release with a Flutter version that checks signatures in install_only mode, such as --flutter-version=3.41.8.''';

        late ShorebirdEnv releaseShorebirdEnv;

        void setUpYaml(PatchVerification patchVerification) {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            ShorebirdYaml(appId: appId, patchVerification: patchVerification),
          );
        }

        void setUpReleaseEngine(String engineRevision) {
          when(
            () => releaseShorebirdEnv.shorebirdEngineRevision,
          ).thenReturn(engineRevision);
        }

        Matcher isSignatureWarning() =>
            contains('does not check patch signatures');

        setUp(() {
          releaseShorebirdEnv = MockShorebirdEnv();
          // The current Flutter's engine checks signatures; only the
          // release's, in scope once its Flutter is installed, may not.
          when(
            () => shorebirdEnv.shorebirdEngineRevision,
          ).thenReturn('fixed-engine-revision');
          when(
            () => shorebirdEnv.copyWith(
              flutterRevisionOverride: releaseFlutterRevision,
            ),
          ).thenReturn(releaseShorebirdEnv);
          when(
            () => releaseShorebirdEnv.getShorebirdYaml(),
          ).thenAnswer((_) => shorebirdEnv.getShorebirdYaml());
          when(
            () => releaseShorebirdEnv.flutterRevision,
          ).thenReturn(releaseFlutterRevision);
          when(
            () => releaseShorebirdEnv.canAcceptUserInput,
          ).thenReturn(true);
          when(
            () => releaseShorebirdEnv.usesShorebirdCodePushPackage,
          ).thenReturn(false);
          when(
            () => codePushClientWrapper.getRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
              notFoundExitCode: any(named: 'notFoundExitCode'),
            ),
          ).thenAnswer(
            (_) async => Release(
              id: release.id,
              appId: release.appId,
              version: release.version,
              flutterRevision: releaseFlutterRevision,
              flutterVersion: release.flutterVersion,
              displayName: release.displayName,
              platforms: release.platforms,
              createdAt: release.createdAt,
              updatedAt: release.updatedAt,
            ),
          );
          setUpYaml(PatchVerification.installOnly);
        });

        group("when the release's engine skips the signature check", () {
          setUp(() => setUpReleaseEngine(brokenEngine));

          test('warns, then builds and publishes the patch', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(() => logger.warn(warning)).called(1);
            verify(
              () => patcher.uploadPatchArtifacts(
                appId: appId,
                releaseId: any(named: 'releaseId'),
                metadata: any(named: 'metadata'),
                track: any(named: 'track'),
                artifacts: patchArtifactBundles,
              ),
            ).called(1);
          });

          test('does not warn when patch_verification is strict', () async {
            setUpYaml(PatchVerification.strict);

            await runWithOverrides(() => command.createPatch(patcher));

            verifyNever(() => logger.warn(any(that: isSignatureWarning())));
          });
        });

        group("when the release's engine checks signatures", () {
          setUp(() => setUpReleaseEngine('fixed-engine-revision'));

          test('does not warn', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verifyNever(() => logger.warn(any(that: isSignatureWarning())));
          });
        });
      });

      group("when the release's Flutter revision has a known issue", () {
        const issue = FlutterRevisionIssue(
          summary: "Android patches don't install.",
          details: 'Patches download but never install.',
          platforms: [ReleasePlatform.android],
          fixedInRevision: '0cae2fc0a4b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5',
          fixedInVersion: '3.22.1',
        );

        void setUpIssue(
          FlutterRevisionIssue? issue, {
          String? releaseFlutterVersion = flutterVersion,
        }) {
          when(
            () => codePushClientWrapper.getRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
              notFoundExitCode: any(named: 'notFoundExitCode'),
            ),
          ).thenAnswer(
            (_) async => Release(
              id: release.id,
              appId: release.appId,
              version: release.version,
              flutterRevision: release.flutterRevision,
              flutterVersion: releaseFlutterVersion,
              displayName: release.displayName,
              platforms: release.platforms,
              createdAt: release.createdAt,
              updatedAt: release.updatedAt,
              flutterRevisionIssue: issue,
            ),
          );
        }

        const warning =
            '''
Release $releaseVersion was built with Flutter $flutterVersion (83305b5088), which has a known problem on Android: Android patches don't install.
Patches download but never install.
A patch cannot change the Flutter version a release was built with. To fix this, create a new release with Flutter 3.22.1 (0cae2fc0a4) or newer.''';

        Matcher isIssueWarning() => contains('has a known problem');

        test('warns, then builds and publishes the patch', () async {
          setUpIssue(issue);

          await runWithOverrides(() => command.createPatch(patcher));

          verify(() => logger.warn(warning)).called(1);
          verify(
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: any(named: 'releaseId'),
              metadata: any(named: 'metadata'),
              track: any(named: 'track'),
              artifacts: patchArtifactBundles,
            ),
          ).called(1);
        });

        test('warns on every platform when the mark names none', () async {
          setUpIssue(
            const FlutterRevisionIssue(summary: 'Known problem.'),
          );

          await runWithOverrides(() => command.createPatch(patcher));

          verify(
            () => logger.warn(
              any(
                that: allOf(
                  isIssueWarning(),
                  contains('a Flutter version without this problem'),
                ),
              ),
            ),
          ).called(1);
        });

        test('names the revision when the release has no version', () async {
          setUpIssue(
            const FlutterRevisionIssue(summary: 'Known problem.'),
            releaseFlutterVersion: null,
          );

          await runWithOverrides(() => command.createPatch(patcher));

          verify(
            () => logger.warn(
              any(
                that: contains(
                  'built with Flutter revision 83305b5088, which has a known',
                ),
              ),
            ),
          ).called(1);
        });

        test("does not warn for a platform the mark doesn't name", () async {
          setUpIssue(
            const FlutterRevisionIssue(
              summary: 'Known crashes on iOS.',
              platforms: [ReleasePlatform.ios],
            ),
          );

          await runWithOverrides(() => command.createPatch(patcher));

          verifyNever(() => logger.warn(any(that: isIssueWarning())));
        });
      });

      group('flavor validation', () {
        group('when no flavors are present', () {
          test('validates successfully', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => shorebirdValidator.validateFlavors(
                flavorArg: null,
                releasePlatform: ReleasePlatform.android,
              ),
            ).called(1);
          });
        });

        group('when flavors are present', () {
          const flavor = 'development';
          setUp(() {
            when(() => argResults['flavor']).thenReturn(flavor);
          });

          test('validates successfully', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => shorebirdValidator.validateFlavors(
                flavorArg: flavor,
                releasePlatform: ReleasePlatform.android,
              ),
            ).called(1);
          });
        });

        group('when flavor validation fails', () {
          setUp(() {
            when(
              () => shorebirdValidator.validateFlavors(
                flavorArg: any(named: 'flavorArg'),
                releasePlatform: any(named: 'releasePlatform'),
              ),
            ).thenThrow(
              ValidationFailedException(
                message: 'Flavors are not supported on this platform.',
              ),
            );
          });

          test('exits with code 78 (config)', () async {
            await expectLater(
              runWithOverrides(() => command.createPatch(patcher)),
              exitsWithCode(ExitCode.config),
            );
          });

          test('carries the flavor failure for the runner to report as '
              'precondition_failed', () async {
            await expectLater(
              runWithOverrides(() => command.createPatch(patcher)),
              throwsA(
                isA<PreconditionFailedExit>().having(
                  (e) => e.failure.message,
                  'failure.message',
                  'Flavors are not supported on this platform.',
                ),
              ),
            );
          });
        });
      });

      group("when the app's enterprise requires patch signing", () {
        Release releaseSignedWith(ReleaseSigningMode? mode) => Release(
          id: release.id,
          appId: release.appId,
          version: release.version,
          flutterRevision: release.flutterRevision,
          flutterVersion: release.flutterVersion,
          displayName: release.displayName,
          platforms: {
            releasePlatform: ReleasePlatformDetails(
              status: ReleaseStatus.active,
              signingMode: mode?.value,
            ),
          },
          createdAt: release.createdAt,
          updatedAt: release.updatedAt,
        );

        void releaseIs(Release release) {
          when(
            () => codePushClientWrapper.getRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
              notFoundExitCode: any(named: 'notFoundExitCode'),
            ),
          ).thenAnswer((_) async => release);
        }

        setUp(() {
          when(
            () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: appDisplayName,
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
              patchSigningRequired: true,
              enterpriseName: 'Acme Corp',
            ),
          );
        });

        for (final mode in [ReleaseSigningMode.unsigned, null]) {
          test('refuses a release with signing mode ${mode?.value} before '
              'building', () async {
            releaseIs(releaseSignedWith(mode));
            await expectLater(
              () => runWithOverrides(() => command.createPatch(patcher)),
              exitsWithError(
                message:
                    'Acme Corp requires patch signing, and release '
                    '${release.version} (${releasePlatform.displayName}) '
                    "wasn't built with signing, so its devices can't verify "
                    'a patch.',
                hint: 'Ship a new release and patch that.',
                exitCode: ExitCode.noPerm,
              ),
            );
            verifyNever(
              () => shorebirdFlutter.installRevisionForBuild(
                revision: any(named: 'revision'),
                releaseType: any(named: 'releaseType'),
              ),
            );
            verifyNever(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            );
          });
        }

        test('patches a release signed with a managed key', () async {
          releaseIs(releaseSignedWith(ReleaseSigningMode.managed));
          await runWithOverrides(() => command.createPatch(patcher));
          verify(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).called(1);
        });
      });

      group("when the release embeds the customer's key", () {
        final signedRelease = Release(
          id: release.id,
          appId: release.appId,
          version: release.version,
          flutterRevision: release.flutterRevision,
          flutterVersion: release.flutterVersion,
          displayName: release.displayName,
          platforms: {
            releasePlatform: ReleasePlatformDetails(
              status: ReleaseStatus.active,
              signingMode: ReleaseSigningMode.customer.value,
            ),
          },
          createdAt: release.createdAt,
          updatedAt: release.updatedAt,
        );

        setUp(() {
          when(
            () => codePushClientWrapper.getRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
              notFoundExitCode: any(named: 'notFoundExitCode'),
            ),
          ).thenAnswer((_) async => signedRelease);
        });

        test('exits before building when no key is passed', () async {
          await expectLater(
            runWithOverrides(() => command.createPatch(patcher)),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                'Release ${release.version} was signed with your own key, so '
                    'its patches must be too. Pass the same public key as the '
                    'release, with --public-key-path and --private-key-path, '
                    'or --public-key-cmd and --sign-cmd.',
              ),
            ),
          );
          verifyNever(
            () => shorebirdFlutter.installRevisionForBuild(
              revision: any(named: 'revision'),
              releaseType: any(named: 'releaseType'),
            ),
          );
          verifyNever(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          );
        });

        test('builds the patch when keys are passed', () async {
          when(
            () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults[CommonArguments.privateKeyArg.name],
          ).thenReturn(createTempFile('private.pem').path);
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(createTempFile('public.pem').path);

          await runWithOverrides(() => command.createPatch(patcher));

          verify(
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: any(named: 'releaseId'),
              metadata: any(named: 'metadata'),
              track: any(named: 'track'),
              artifacts: patchArtifactBundles,
            ),
          ).called(1);
        });
      });

      group('when the release embeds a managed key', () {
        const managedPem = 'managed-public-key-pem';

        void stubReleaseSigning(ArtifactSigning signing) {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'aab',
              platform: ReleasePlatform.android,
            ),
          ).thenAnswer(
            (_) async => ReleaseArtifact(
              id: aabArtifact.id,
              releaseId: aabArtifact.releaseId,
              arch: aabArtifact.arch,
              platform: aabArtifact.platform,
              hash: aabArtifact.hash,
              size: aabArtifact.size,
              url: aabArtifact.url,
              canSideload: aabArtifact.canSideload,
              signing: signing,
            ),
          );
        }

        setUp(() {
          stubReleaseSigning(
            const ArtifactSigning(
              mode: 'managed',
              keyId: 7,
              publicKeyPem: managedPem,
            ),
          );
        });

        test('builds the patch against the release key', () async {
          await runWithOverrides(() => command.createPatch(patcher));

          verify(() => patcher.releaseManagedPublicKeyPem = managedPem).called(
            1,
          );
        });

        test('rejects a key of your own', () async {
          when(
            () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults[CommonArguments.privateKeyArg.name],
          ).thenReturn(createTempFile('private.pem').path);
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(createTempFile('public.pem').path);

          await expectLater(
            runWithOverrides(() => command.createPatch(patcher)),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                'Release ${release.version} is signed with a Shorebird-managed '
                    'key, and Shorebird signs its patches. Remove '
                    '--public-key-path, --private-key-path.',
              ),
            ),
          );
        });

        test('exits when the server returns no key', () async {
          stubReleaseSigning(const ArtifactSigning(mode: 'managed', keyId: 7));

          await expectLater(
            runWithOverrides(() => command.createPatch(patcher)),
            exitsWithError(
              message: endsWith(
                'is signed with a Shorebird-managed key, but the server did '
                'not return it.',
              ),
              hint:
                  'Try again, and contact Shorebird support if this persists.',
              exitCode: ExitCode.software,
            ),
          );
          verifyNever(() => patcher.releaseManagedPublicKeyPem = any());
        });
      });

      group('when the release embeds no managed key', () {
        test('builds with the configured key', () async {
          await runWithOverrides(() => command.createPatch(patcher));

          verifyNever(() => patcher.releaseManagedPublicKeyPem = any());
        });
      });

      group('correctly validates key pair', () {
        group('when no key pair is provided', () {
          test('is valid', () async {
            await expectLater(
              runWithOverrides(() => command.createPatch(patcher)),
              completes,
            );
          });
        });

        group('when given existing private and public key files', () {
          test('is valid', () async {
            when(
              () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
            ).thenReturn(true);
            when(
              () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
            ).thenReturn(true);
            when(
              () => argResults[CommonArguments.privateKeyArg.name],
            ).thenReturn(createTempFile('private.pem').path);
            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(createTempFile('public.pem').path);

            await expectLater(
              runWithOverrides(() => command.createPatch(patcher)),
              completes,
            );
          });
        });

        group(
          'when given an existing private key and nonexistent public key',
          () {
            test('throws a usage exception naming the missing key', () async {
              when(
                () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
              ).thenReturn(true);
              when(
                () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
              ).thenReturn(false);
              when(
                () => argResults[CommonArguments.privateKeyArg.name],
              ).thenReturn(createTempFile('private.pem').path);

              await expectLater(
                runWithOverrides(() => command.createPatch(patcher)),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '--public-key-path and --private-key-path must be passed '
                        'together (missing --public-key-path).',
                  ),
                ),
              );
            });
          },
        );

        group(
          'when given an existing public key and nonexistent private key',
          () {
            test('throws a usage exception naming the missing key', () async {
              when(
                () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
              ).thenReturn(false);
              when(
                () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
              ).thenReturn(true);
              when(
                () => argResults[CommonArguments.publicKeyArg.name],
              ).thenReturn(createTempFile('public.pem').path);

              await expectLater(
                runWithOverrides(() => command.createPatch(patcher)),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '--public-key-path and --private-key-path must be passed '
                        'together (missing --private-key-path).',
                  ),
                ),
              );
            });
          },
        );

        group('crash reporting symbols', () {
          test('skips symbol upload when crash reporting is off', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(() => patcher.crashReportingEnabled = false).called(1);
            verifyNever(
              () => patcher.uploadSymbolArtifacts(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                architectures: any(named: 'architectures'),
              ),
            );
          });

          test(
            'uploads symbol artifacts for built architectures when opted in',
            () async {
              when(
                () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
              ).thenAnswer(
                (_) async => AppMetadata(
                  appId: appId,
                  displayName: appDisplayName,
                  crashReportingEnabled: true,
                  createdAt: DateTime(2023),
                  updatedAt: DateTime(2023),
                ),
              );

              await runWithOverrides(() => command.createPatch(patcher));

              verify(() => patcher.crashReportingEnabled = true).called(1);
              verify(
                () => patcher.uploadSymbolArtifacts(
                  appId: appId,
                  patchId: 3,
                  architectures: patchArtifactBundles.keys,
                ),
              ).called(1);
            },
          );
        });

        group('when a supplemental release artifact exists', () {
          setUp(() {
            when(
              () => patcher.supplementaryReleaseArtifactArch,
            ).thenReturn('supplement');
          });

          test('downloads the supplemental release artifact', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => codePushClientWrapper.maybeGetReleaseArtifact(
                appId: appId,
                releaseId: release.id,
                arch: 'supplement',
                platform: releasePlatform,
              ),
            ).called(1);
            verify(
              () => patcher.createPatchArtifacts(
                appId: appId,
                releaseId: release.id,
                releaseArtifact: any(named: 'releaseArtifact'),
                supplementDirectory: any(named: 'supplementDirectory'),
              ),
            ).called(1);
          });

          test('deletes the extracted supplement once patched', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            final supplementDirectory =
                verify(
                      () => patcher.createPatchArtifacts(
                        appId: appId,
                        releaseId: release.id,
                        releaseArtifact: any(named: 'releaseArtifact'),
                        supplementDirectory: captureAny(
                          named: 'supplementDirectory',
                        ),
                      ),
                    ).captured.single
                    as Directory;
            expect(supplementDirectory.existsSync(), isFalse);
          });

          test('gives the patch build the release artifact', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            final releaseArtifact =
                verify(
                      () => patcher.createPatchArtifacts(
                        appId: appId,
                        releaseId: release.id,
                        releaseArtifact: captureAny(named: 'releaseArtifact'),
                        supplementDirectory: any(named: 'supplementDirectory'),
                      ),
                    ).captured.single
                    as File;
            verifyInOrder([
              () => patcher.releaseArchive = releaseArtifact,
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            ]);
          });

          test('gives the patch build the extracted supplement', () async {
            await runWithOverrides(() => command.createPatch(patcher));

            final supplementDirectory =
                verify(
                      () => patcher.createPatchArtifacts(
                        appId: appId,
                        releaseId: release.id,
                        releaseArtifact: any(named: 'releaseArtifact'),
                        supplementDirectory: captureAny(
                          named: 'supplementDirectory',
                        ),
                      ),
                    ).captured.single
                    as Directory;
            verify(
              () => patcher.releaseSupplementDirectory = supplementDirectory,
            ).called(1);
          });

          group('when the supplement is damaged', () {
            setUp(() {
              when(
                () => artifactManager.extractZip(
                  zipFile: any(named: 'zipFile'),
                  outputDirectory: any(named: 'outputDirectory'),
                ),
              ).thenThrow(ArchiveException('zip: crc32 mismatch'));
            });

            test('exits naming the fix, without creating the patch', () async {
              await expectLater(
                () => runWithOverrides(() => command.createPatch(patcher)),
                exitsWithError(
                  message:
                      'The release artifact downloaded from Shorebird is '
                      'damaged: zip: crc32 mismatch',
                  hint: damagedReleaseArtifactHint(ReleaseType.android),
                  exitCode: ExitCode.software,
                ),
              );
              verifyNever(
                () => patcher.createPatchArtifacts(
                  appId: any(named: 'appId'),
                  releaseId: any(named: 'releaseId'),
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              );
            });
          });

          group('when the artifact is not found', () {
            setUp(() {
              when(
                () => codePushClientWrapper.getReleaseArtifact(
                  appId: appId,
                  releaseId: release.id,
                  arch: 'supplement',
                  platform: releasePlatform,
                ),
              ).thenThrow(CodePushNotFoundException(message: 'Not found'));
            });

            test('gracefully continues to create patch', () async {
              await runWithOverrides(() => command.createPatch(patcher));
              verify(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: release.id,
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              ).called(1);
            });
          });

          group('when the supplement records build flags', () {
            String recorded(List<String> defines, {String? target}) =>
                json.encode(
                  BuildFlags(
                    dartDefines: {
                      for (final define in defines)
                        define.split('=').first: sha256
                            .convert(utf8.encode(define.split('=').last))
                            .toString(),
                    },
                    target: target,
                  ).toJson(),
                );

            void releaseBuiltWith(List<String> defines) {
              when(
                () => artifactManager.extractZip(
                  zipFile: any(named: 'zipFile'),
                  outputDirectory: any(named: 'outputDirectory'),
                ),
              ).thenAnswer((invocation) async {
                final outputDirectory =
                    invocation.namedArguments[#outputDirectory] as Directory;
                File(
                  p.join(outputDirectory.path, BuildFlags.fileName),
                ).writeAsStringSync(recorded(defines));
              });
            }

            void patchBuiltWith(List<String> defines) {
              when(() => argResults['dart-define']).thenReturn(defines);
              when(() => argResults['dart-define-from-file']).thenReturn(
                <String>[],
              );
            }

            setUp(() {
              when(() => patcher.target).thenReturn(null);
              releaseBuiltWith(['API_URL=https://a', 'SENTRY_DSN=x']);
            });

            test('builds the patch when they match', () async {
              patchBuiltWith(['API_URL=https://a', 'SENTRY_DSN=x']);

              await runWithOverrides(() => command.createPatch(patcher));

              verify(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: release.id,
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              ).called(1);
            });

            test('stops without a terminal when they differ', () async {
              when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
              patchBuiltWith(['API_URL=https://b']);

              await expectLater(
                () => runWithOverrides(() => command.createPatch(patcher)),
                throwsA(
                  isA<CommandError>()
                      .having(
                        (e) => e.exitCode,
                        'exitCode',
                        ExitCode.usage.code,
                      )
                      .having(
                        (e) => e.code,
                        'code',
                        JsonErrorCode.interactivePromptRequired,
                      ),
                ),
              );
              verifyNever(() => logger.confirm(any()));
              verify(
                () => logger.warn(
                  any(
                    that: allOf(
                      contains('--dart-define missing: SENTRY_DSN'),
                      contains(
                        '--dart-define with a different value: API_URL',
                      ),
                      isNot(contains('https://')),
                    ),
                  ),
                ),
              ).called(1);
              verifyNever(
                () => patcher.createPatchArtifacts(
                  appId: any(named: 'appId'),
                  releaseId: any(named: 'releaseId'),
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              );
            });

            test('goes on with --allow-build-flag-diffs', () async {
              when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
              when(
                () => argResults['allow-build-flag-diffs'],
              ).thenReturn(true);
              patchBuiltWith(['API_URL=https://b', 'SENTRY_DSN=x']);

              await runWithOverrides(() => command.createPatch(patcher));

              verifyNever(() => logger.confirm(any()));
              verify(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: release.id,
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              ).called(1);
            });

            test('stops when the user declines', () async {
              when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
              when(() => logger.confirm('Continue anyway?')).thenReturn(false);
              patchBuiltWith(['API_URL=https://b', 'SENTRY_DSN=x']);

              await expectLater(
                () => runWithOverrides(() => command.createPatch(patcher)),
                throwsA(
                  isA<PromptDeclinedExit>().having(
                    (e) => e.exitCode,
                    'exitCode',
                    declinedExitCode,
                  ),
                ),
              );
              verify(() => logger.err('Aborting.')).called(1);
              verifyNever(
                () => patcher.createPatchArtifacts(
                  appId: any(named: 'appId'),
                  releaseId: any(named: 'releaseId'),
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              );
            });

            test('goes on when the user confirms', () async {
              when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
              when(() => logger.confirm('Continue anyway?')).thenReturn(true);
              patchBuiltWith(['API_URL=https://b', 'SENTRY_DSN=x']);

              await runWithOverrides(() => command.createPatch(patcher));

              verify(
                () => patcher.createPatchArtifacts(
                  appId: appId,
                  releaseId: release.id,
                  releaseArtifact: any(named: 'releaseArtifact'),
                  supplementDirectory: any(named: 'supplementDirectory'),
                ),
              ).called(1);
            });
          });

          group('when the supplement contains an obfuscation map', () {
            // Wire up extractZip to actually write the obfuscation_map.json
            // so PatchCommand's `if (obfuscationMapFile != null)` block
            // fires. The flutter-version gating that drops --strip on
            // Android 3.44+ depends on `release.flutterRevision` resolving
            // to a Version, so we mock that per-test.
            setUp(() {
              when(
                () => artifactManager.extractZip(
                  zipFile: any(named: 'zipFile'),
                  outputDirectory: any(named: 'outputDirectory'),
                ),
              ).thenAnswer((invocation) async {
                final outputDirectory =
                    invocation.namedArguments[#outputDirectory] as Directory;
                File(
                  p.join(outputDirectory.path, 'obfuscation_map.json'),
                ).writeAsStringSync('{}');
              });
            });

            test(
              '''on Android with Flutter < 3.44, passes --strip in extraBuildArgs''',
              () async {
                when(
                  () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                    platform: any(named: 'platform'),
                    flutterRevision: any(named: 'flutterRevision'),
                  ),
                ).thenAnswer((_) async => true);

                await runWithOverrides(() => command.createPatch(patcher));

                final captured =
                    verify(
                          () => patcher.extraBuildArgs = captureAny(),
                        ).captured.last
                        as List<String>;
                expect(
                  captured,
                  contains('--extra-gen-snapshot-options=--strip'),
                );
              },
            );

            test(
              '''on Android with Flutter 3.44+, omits --strip in extraBuildArgs''',
              () async {
                when(
                  () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                    platform: any(named: 'platform'),
                    flutterRevision: any(named: 'flutterRevision'),
                  ),
                ).thenAnswer((_) async => false);

                await runWithOverrides(() => command.createPatch(patcher));

                final captured =
                    verify(
                          () => patcher.extraBuildArgs = captureAny(),
                        ).captured.last
                        as List<String>;
                expect(
                  captured,
                  isNot(contains('--extra-gen-snapshot-options=--strip')),
                );
              },
            );

            group('when the release Flutter can load obfuscation maps', () {
              setUp(() {
                when(
                  () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                    platform: any(named: 'platform'),
                    flutterRevision: any(named: 'flutterRevision'),
                  ),
                ).thenAnswer((_) async => false);
                stubReleaseFlutterVersion('3.41.2');
              });

              test('loads the release obfuscation map', () async {
                await runWithOverrides(() => command.createPatch(patcher));

                final captured =
                    verify(
                          () => patcher.extraBuildArgs = captureAny(),
                        ).captured.last
                        as List<String>;
                expect(captured, contains('--obfuscate'));
                expect(
                  captured,
                  contains(
                    startsWith(
                      '--extra-gen-snapshot-options=--load-obfuscation-map=',
                    ),
                  ),
                );
                verify(
                  () => patcher.obfuscationMapPath = any(that: isNotNull),
                ).called(1);
              });
            });

            group('when the release Flutter is a side version', () {
              setUp(() {
                when(
                  () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                    platform: any(named: 'platform'),
                    flutterRevision: any(named: 'flutterRevision'),
                  ),
                ).thenAnswer((_) async => false);
                stubReleaseFlutterVersion('3.41.2-sb.1');
              });

              test('loads the release obfuscation map', () async {
                expect(
                  Version.parse('3.41.2-sb.1'),
                  lessThan(minimumObfuscationFlutterVersion),
                );

                await runWithOverrides(() => command.createPatch(patcher));

                verify(
                  () => patcher.obfuscationMapPath = any(that: isNotNull),
                ).called(1);
              });
            });

            group('when the release Flutter cannot load obfuscation maps', () {
              setUp(() {
                when(
                  () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                    platform: any(named: 'platform'),
                    flutterRevision: any(named: 'flutterRevision'),
                  ),
                ).thenAnswer((_) async => true);
                stubReleaseFlutterVersion('3.38.9');
              });

              test('obfuscates an Android patch without the map', () async {
                await runWithOverrides(() => command.createPatch(patcher));

                final captured =
                    verify(
                          () => patcher.extraBuildArgs = captureAny(),
                        ).captured.last
                        as List<String>;
                expect(captured, contains('--obfuscate'));
                expect(
                  captured,
                  isNot(
                    contains(
                      startsWith(
                        '--extra-gen-snapshot-options=--load-obfuscation-map',
                      ),
                    ),
                  ),
                );
                verify(() => patcher.obfuscationMapPath = null).called(1);
              });

              test(
                'exits for iOS, whose patches link against the release',
                () async {
                  when(() => patcher.releaseType).thenReturn(ReleaseType.ios);
                  when(
                    () => codePushClientWrapper.getReleaseArtifact(
                      appId: any(named: 'appId'),
                      releaseId: any(named: 'releaseId'),
                      arch: any(named: 'arch'),
                      platform: ReleasePlatform.ios,
                    ),
                  ).thenAnswer((_) async => aabArtifact);
                  when(
                    () => codePushClientWrapper.maybeGetReleaseArtifact(
                      appId: any(named: 'appId'),
                      releaseId: any(named: 'releaseId'),
                      arch: 'supplement',
                      platform: ReleasePlatform.ios,
                    ),
                  ).thenAnswer((_) async => supplementArtifact);

                  await expectLater(
                    () => runWithOverrides(() => command.createPatch(patcher)),
                    exitsWithError(
                      message:
                          'Release $releaseVersion was built with obfuscation '
                          'on Flutter 3.38.9, but patching an obfuscated iOS '
                          'release requires Flutter '
                          '$minimumObfuscationFlutterVersion or later.',
                      hint:
                          'Create a new release to patch. Run: shorebird '
                          'release ios --obfuscate '
                          '--flutter-version=$minimumObfuscationFlutterVersion',
                      exitCode: ExitCode.unavailable,
                    ),
                  );
                },
              );
            });
          });
        });

        group(
          'when --obfuscate is passed but release has no obfuscation map',
          () {
            setUp(() {
              when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
              when(() => argResults['obfuscate']).thenReturn(true);
            });

            test('throws a usage exception naming both ways out', () async {
              await expectLater(
                () => runWithOverrides(() => command.createPatch(patcher)),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '--obfuscate was passed, but release $releaseVersion was '
                        'not built with obfuscation. A patch cannot change the '
                        'obfuscation mode of a release: re-run without '
                        '--obfuscate to patch this release, or create a new '
                        'release with --obfuscate.',
                  ),
                ),
              );
            });
          },
        );
      });
    });

    group('build history', () {
      CreateBuildRunRequest sentRun() =>
          verify(
                () => codePushClient.createBuildRun(
                  appId: appId,
                  request: captureAny(named: 'request'),
                ),
              ).captured.single
              as CreateBuildRunRequest;

      void stubDiffs(Exception error) {
        when(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenThrow(error);
      }

      setUp(() {
        when(() => argResults['release-version']).thenReturn(releaseVersion);
      });

      test('records a published patch as succeeded', () async {
        await runWithOverrides(command.run);

        final run = sentRun();
        expect(run.runId, equals('run-id'));
        expect(run.command, equals(BuildRunCommand.patch));
        expect(run.platform, equals(releasePlatform));
        expect(run.outcome, equals(BuildRunOutcome.succeeded));
        expect(run.reason, isNull);
        expect(run.releaseId, equals(release.id));
        expect(run.patchId, equals(3));
        expect(run.dryRun, isFalse);
        expect(run.metadata, equals(patchMetadata.toJson()));
      });

      test('writes the build trace summary again after the upload', () async {
        await runWithOverrides(command.run);

        verifyInOrder([
          artifactBuilder.writeBuildTraceSummary,
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            metadata: any(named: 'metadata'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
          ),
          artifactBuilder.writeBuildTraceSummary,
          () => codePushClient.createBuildRun(
            appId: any(named: 'appId'),
            request: any(named: 'request'),
          ),
        ]);
      });

      test('records the summary that counts the upload', () async {
        final summaries = ['before upload', 'after upload'];
        when(artifactBuilder.writeBuildTraceSummary).thenAnswer((_) {
          buildTraceSession.summary = BuildTraceSummary.fromEvents(
            const [],
            platform: summaries.removeAt(0),
          );
        });
        when(
          () => patcher.updatedCreatePatchMetadata(any()),
        ).thenAnswer(
          (invocation) async =>
              invocation.positionalArguments.single as CreatePatchMetadata,
        );

        await runWithOverrides(command.run);

        final sentMetadata =
            verify(
                  () => patcher.uploadPatchArtifacts(
                    appId: any(named: 'appId'),
                    releaseId: any(named: 'releaseId'),
                    metadata: captureAny(named: 'metadata'),
                    track: any(named: 'track'),
                    artifacts: any(named: 'artifacts'),
                    rolloutPercentage: any(named: 'rolloutPercentage'),
                    rolloutSchedule: any(named: 'rolloutSchedule'),
                  ),
                ).captured.single
                as Json;
        expect(
          (sentMetadata['build_trace_summary'] as Json)['platform'],
          equals('before upload'),
        );
        final runSummary = sentRun().metadata!['build_trace_summary'] as Json;
        expect(runSummary['platform'], equals('after upload'));
      });

      test(
        'includes native_diff_summary in patch metadata and build history',
        () async {
          const summary = <String, dynamic>{
            'breaking_counts': {'functionCodeChanged': 2},
            'safe_counts': {'uuidChanged': 1},
            'is_layout_noise_only': false,
            'warned_only': true,
          };
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenAnswer(
            (_) async => const DiffStatus(
              hasAssetChanges: false,
              hasNativeChanges: true,
              nativeDiffSummary: summary,
            ),
          );
          when(
            () => patcher.updatedCreatePatchMetadata(any()),
          ).thenAnswer(
            (invocation) async =>
                invocation.positionalArguments.first as CreatePatchMetadata,
          );

          await runWithOverrides(command.run);

          final sentMetadata =
              verify(
                    () => patcher.uploadPatchArtifacts(
                      appId: any(named: 'appId'),
                      releaseId: any(named: 'releaseId'),
                      metadata: captureAny(named: 'metadata'),
                      track: any(named: 'track'),
                      artifacts: any(named: 'artifacts'),
                      rolloutPercentage: any(named: 'rolloutPercentage'),
                      rolloutSchedule: any(named: 'rolloutSchedule'),
                    ),
                  ).captured.single
                  as Json;
          expect(sentMetadata['native_diff_summary'], equals(summary));
          expect(sentRun().metadata!['native_diff_summary'], equals(summary));
        },
      );

      test('records a link percentage below the minimum', () async {
        when(() => argResults['dry-run']).thenReturn(true);
        when(() => patcher.linkPercentage).thenReturn(12.3);
        when(
          () => shorebirdEnv.buildDirectory,
        ).thenReturn(Directory.systemTemp.createTempSync());

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        final run = sentRun();
        expect(run.outcome, equals(BuildRunOutcome.failed));
        expect(run.reason, equals(BuildRunFailureReason.linkPercentage));
        expect(run.dryRun, isTrue);
        expect(run.patchId, isNull);
        expect(run.metadata, equals(patchMetadata.toJson()));
      });

      test('records native diffs over asset diffs when both stop it', () async {
        stubDiffs(
          const UnpatchableChangeException({
            UnpatchableChange.native,
            UnpatchableChange.asset,
          }),
        );

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        expect(sentRun().reason, equals(BuildRunFailureReason.nativeDiffs));
        final metadata =
            verify(
                  () => patcher.updatedCreatePatchMetadata(captureAny()),
                ).captured.single
                as CreatePatchMetadata;
        expect(metadata.hasNativeChanges, isTrue);
        expect(metadata.hasAssetChanges, isTrue);
      });

      test('records asset diffs the user declined', () async {
        stubDiffs(const UserCancelledException(UnpatchableChange.asset));

        await expectLater(runWithOverrides(command.run), exitsDeclined);

        expect(sentRun().reason, equals(BuildRunFailureReason.assetDiffs));
      });

      test('records a failed build', () async {
        when(
          () => patcher.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenThrow(Exception('gradle'));

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        expect(sentRun().reason, equals(BuildRunFailureReason.buildFailed));
      });

      test('records a failed upload', () async {
        when(
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            metadata: any(named: 'metadata'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        expect(sentRun().reason, equals(BuildRunFailureReason.uploadFailed));
      });

      test('records a request the server refused', () async {
        when(
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            metadata: any(named: 'metadata'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        ).thenThrow(
          ApiErrorExit(
            const CodePushException(message: 'quota'),
            ExitCode.software.code,
          ),
        );

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        expect(
          sentRun().reason,
          equals(BuildRunFailureReason.serverRejected),
        );
      });

      test('records a release that cannot be patched', () async {
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer(
          (_) async => Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: '1.2.3+1',
            platforms: const {
              releasePlatform: ReleasePlatformDetails(
                status: ReleaseStatus.draft,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          ),
        );

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        expect(
          sentRun().reason,
          equals(BuildRunFailureReason.releaseIncompatible),
        );
      });

      test("starts each platform with none of the last one's "
          'state', () async {
        when(() => argResults['platforms']).thenReturn(['android', 'ios']);
        command = PatchCommand(resolvePatcher: (_) => patcher)
          ..testArgResults = argResults
          ..testRunner = usageRunner();
        when(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenAnswer(
          (_) async =>
              const DiffStatus(hasAssetChanges: true, hasNativeChanges: false),
        );
        var builds = 0;
        late List<Object?> tracedBeforeSecondBuild;
        when(
          () => patcher.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async {
          if (++builds == 2) {
            tracedBeforeSecondBuild = [
              for (final event in shorebirdTracer.events) event['name'],
            ];
            throw Exception('gradle');
          }
          await shorebirdTracer.span(
            name: 'first platform build',
            category: 'shorebird',
            body: () async {},
          );
          return File('');
        });

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        final runs = verify(
          () => codePushClient.createBuildRun(
            appId: appId,
            request: captureAny(named: 'request'),
          ),
        ).captured.cast<CreateBuildRunRequest>();
        expect(runs, hasLength(2));
        expect(runs.first.outcome, equals(BuildRunOutcome.succeeded));
        expect(runs.first.runId, equals(runs.last.runId));
        expect(runs.last.outcome, equals(BuildRunOutcome.failed));
        expect(runs.last.reason, equals(BuildRunFailureReason.buildFailed));
        expect(runs.last.patchId, isNull);
        final described = verify(
          () => patcher.updatedCreatePatchMetadata(captureAny()),
        ).captured.cast<CreatePatchMetadata>();
        expect(described.first.hasAssetChanges, isTrue);
        // The failed platform never reached the diff check.
        expect(described.last.hasAssetChanges, isFalse);
        // The second platform's trace doesn't carry the first one's spans.
        expect(
          tracedBeforeSecondBuild,
          isNot(contains('first platform build')),
        );
      });

      test('records every change the diff check found', () async {
        stubDiffs(
          const UserCancelledException(
            UnpatchableChange.asset,
            status: DiffStatus(hasAssetChanges: true, hasNativeChanges: true),
          ),
        );

        await expectLater(runWithOverrides(command.run), exitsDeclined);

        expect(sentRun().reason, equals(BuildRunFailureReason.assetDiffs));
        final metadata =
            verify(
                  () => patcher.updatedCreatePatchMetadata(captureAny()),
                ).captured.single
                as CreatePatchMetadata;
        expect(metadata.hasNativeChanges, isTrue);
        expect(metadata.hasAssetChanges, isTrue);
      });

      test('records nothing when the release is not found', () async {
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        verifyNever(
          () => codePushClient.createBuildRun(
            appId: any(named: 'appId'),
            request: any(named: 'request'),
          ),
        );
      });
    });

    test('passes --share-debug-info to the run record', () async {
      when(() => argResults['share-debug-info']).thenReturn(true);

      await runWithOverrides(command.run);

      final request =
          verify(
                () => codePushClient.createBuildRun(
                  appId: appId,
                  request: captureAny(named: 'request'),
                ),
              ).captured.single
              as CreateBuildRunRequest;
      expect(request.shareDebugInfo, isTrue);
    });

    group('getPatcher', () {
      test('maps the correct platform to the patcher', () async {
        expect(command.getPatcher(ReleaseType.aar), isA<AarPatcher>());
        expect(command.getPatcher(ReleaseType.android), isA<AndroidPatcher>());
        expect(command.getPatcher(ReleaseType.ios), isA<IosPatcher>());
        expect(
          command.getPatcher(ReleaseType.iosFramework),
          isA<IosFrameworkPatcher>(),
        );
        expect(command.getPatcher(ReleaseType.linux), isA<LinuxPatcher>());
        expect(command.getPatcher(ReleaseType.macos), isA<MacosPatcher>());
        expect(command.getPatcher(ReleaseType.windows), isA<WindowsPatcher>());
      });
    });

    group('confirmCreatePatch', () {
      group('when using a custom deployment track', () {
        setUp(() {
          when(() => argResults['track']).thenReturn('custom-track');
        });

        test('logs correct summary', () async {
          final expectedSummary = [
            '''📱 App: ${lightCyan.wrap(appDisplayName)} ${lightCyan.wrap('($appId)')}''',
            '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
            '''🕹️  Platform: ${lightCyan.wrap(patcher.releaseType.releasePlatform.displayName)} ${lightCyan.wrap('[arm32 (42 B)]')}''',
            '⚪️ Track: ${lightCyan.wrap('custom-track')}',
          ];
          await expectLater(
            runWithOverrides(
              () => command.logPatchSummary(
                app: appMetadata,
                releaseVersion: releaseVersion,
                patcher: patcher,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            completes,
          );
          verify(
            () => logger.info(any(that: contains(expectedSummary.join('\n')))),
          ).called(1);
        });
      });

      group('when has flavors', () {
        const flavor = 'development';
        setUp(() {
          when(() => argResults['flavor']).thenReturn(flavor);
        });

        test('logs correct summary', () async {
          final expectedSummary = [
            '''📱 App: ${lightCyan.wrap(appDisplayName)} ${lightCyan.wrap('($appId)')}''',
            '🍧 Flavor: ${lightCyan.wrap(flavor)}',
            '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
            '''🕹️  Platform: ${lightCyan.wrap(patcher.releaseType.releasePlatform.displayName)} ${lightCyan.wrap('[arm32 (42 B)]')}''',
            '🟢 Track: ${lightCyan.wrap('Stable')}',
          ];
          await expectLater(
            runWithOverrides(
              () => command.logPatchSummary(
                app: appMetadata,
                releaseVersion: releaseVersion,
                patcher: patcher,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            completes,
          );
          verify(
            () => logger.info(any(that: contains(expectedSummary.join('\n')))),
          ).called(1);
        });
      });

      group('when is staging', () {
        setUp(() {
          when(
            () => argResults['track'],
          ).thenReturn(DeploymentTrack.staging.channel);
        });

        test('logs correct summary', () async {
          final expectedSummary = [
            '''📱 App: ${lightCyan.wrap(appDisplayName)} ${lightCyan.wrap('($appId)')}''',
            '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
            '''🕹️  Platform: ${lightCyan.wrap(patcher.releaseType.releasePlatform.displayName)} ${lightCyan.wrap('[arm32 (42 B)]')}''',
            '🟠 Track: ${lightCyan.wrap('Staging')}',
          ];
          await expectLater(
            runWithOverrides(
              () => command.logPatchSummary(
                app: appMetadata,
                releaseVersion: releaseVersion,
                patcher: patcher,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            completes,
          );
          verify(
            () => logger.info(any(that: contains(expectedSummary.join('\n')))),
          ).called(1);
        });
      });

      group('when is beta', () {
        setUp(() {
          when(
            () => argResults['track'],
          ).thenReturn(DeploymentTrack.beta.channel);
        });

        test('logs correct summary', () async {
          final expectedSummary = [
            '''📱 App: ${lightCyan.wrap(appDisplayName)} ${lightCyan.wrap('($appId)')}''',
            '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
            '''🕹️  Platform: ${lightCyan.wrap(patcher.releaseType.releasePlatform.displayName)} ${lightCyan.wrap('[arm32 (42 B)]')}''',
            '🔵 Track: ${lightCyan.wrap('Beta')}',
          ];
          await expectLater(
            runWithOverrides(
              () => command.logPatchSummary(
                app: appMetadata,
                releaseVersion: releaseVersion,
                patcher: patcher,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            completes,
          );
          verify(
            () => logger.info(any(that: contains(expectedSummary.join('\n')))),
          ).called(1);
        });
      });

      group('when has link percentage', () {
        const linkPercentage = 62.1337;
        late Directory buildDirectory;

        setUp(() {
          buildDirectory = Directory.systemTemp.createTempSync();
          when(() => shorebirdEnv.buildDirectory).thenReturn(buildDirectory);
          when(() => patcher.linkPercentage).thenReturn(linkPercentage);
        });

        test('logs correct summary', () async {
          final debugInfoFile = File(
            p.join(buildDirectory.path, 'patch-debug.zip'),
          );
          final expectedSummary = [
            '''📱 App: ${lightCyan.wrap(appDisplayName)} ${lightCyan.wrap('($appId)')}''',
            '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
            '''🕹️  Platform: ${lightCyan.wrap(patcher.releaseType.releasePlatform.displayName)} ${lightCyan.wrap('[arm32 (42 B)]')}''',
            '🟢 Track: ${lightCyan.wrap('Stable')}',
            '''🔍 Debug Info: ${lightCyan.wrap(debugInfoFile.path)}''',
          ];
          await expectLater(
            runWithOverrides(
              () => command.logPatchSummary(
                app: appMetadata,
                releaseVersion: releaseVersion,
                patcher: patcher,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            completes,
          );
          verify(
            () => logger.info(any(that: contains(expectedSummary.join('\n')))),
          ).called(1);
        });

        test('shows the link percentage to one decimal place', () async {
          when(() => patcher.linkPercentage).thenReturn(12.345678901234567);
          await expectLater(
            runWithOverrides(
              () => command.assertMinLinkPercentage(patcher),
            ),
            exitsWithError(
              message: contains('this patch (12.3%) is below'),
              exitCode: ExitCode.software,
            ),
          );
        });

        test('shows a value just under the threshold below it', () async {
          when(() => patcher.linkPercentage).thenReturn(19.97);
          await expectLater(
            runWithOverrides(
              () => command.assertMinLinkPercentage(patcher),
            ),
            exitsWithError(
              message: contains('this patch (19.9%) is below'),
              exitCode: ExitCode.software,
            ),
          );
        });

        group('when min-link-percentage is not specified', () {
          test('exits with an error below the default of 20%', () async {
            when(() => patcher.linkPercentage).thenReturn(12.3);
            await expectLater(
              runWithOverrides(
                () => command.assertMinLinkPercentage(patcher),
              ),
              exitsWithError(
                message:
                    'The link percentage of this patch (12.3%) '
                    'is below the minimum threshold (20%).',
                exitCode: ExitCode.software,
              ),
            );
          });
        });

        group('when min-link-percentage is specified', () {
          group('when link percentage is higher than min', () {
            const minLinkPercentageArg = '40';

            setUp(() {
              when(
                () => argResults[CommonArguments.minLinkPercentage.name],
              ).thenReturn(minLinkPercentageArg);
            });

            test('completes, does not print error message', () async {
              await expectLater(
                runWithOverrides(
                  () => command.assertMinLinkPercentage(patcher),
                ),
                completes,
              );
            });
          });

          group('when link percentage is lower than min', () {
            const minLinkPercentageArg = '70';

            setUp(() {
              when(
                () => argResults[CommonArguments.minLinkPercentage.name],
              ).thenReturn(minLinkPercentageArg);
            });

            test('exits with an error naming the threshold', () async {
              final debugInfoPath = runWithOverrides(
                () => Patcher.debugInfoFile.path,
              );
              await expectLater(
                runWithOverrides(
                  () => command.assertMinLinkPercentage(patcher),
                ),
                exitsWithError(
                  message:
                      'The link percentage of this patch (62.1%) '
                      'is below the minimum threshold (70%).',
                  hint:
                      'Not publishing. Lower --min-link-percentage to accept '
                      'this patch, or see $debugInfoPath for what could not '
                      'be linked.',
                  exitCode: ExitCode.software,
                ),
              );
            });
          });

          group('when min-link-percentage is invalid', () {
            void setMinLinkPercentage(String value) {
              when(
                () => argResults[CommonArguments.minLinkPercentage.name],
              ).thenReturn(value);
            }

            Future<void> expectUsageError(String value) async {
              setMinLinkPercentage(value);
              await expectLater(
                runWithOverrides(
                  () => command.assertMinLinkPercentage(patcher),
                ),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '--min-link-percentage must be an integer between 0 and '
                        '100 (got $value).',
                  ),
                ),
              );
            }

            test('above 100 prints error and exits', () async {
              await expectUsageError('101');
            });

            test('below 0 prints error and exits', () async {
              await expectUsageError('-1');
            });

            test('float prints error and exits', () async {
              await expectUsageError('50.5');
            });
          });

          group('when min-link-percentage is at boundary', () {
            test('0 is accepted', () async {
              when(
                () => argResults[CommonArguments.minLinkPercentage.name],
              ).thenReturn('0');
              when(() => patcher.linkPercentage).thenReturn(12.3);
              await expectLater(
                runWithOverrides(
                  () => command.assertMinLinkPercentage(patcher),
                ),
                completes,
              );
            });

            test('100 is accepted', () async {
              when(
                () => argResults[CommonArguments.minLinkPercentage.name],
              ).thenReturn('100');
              when(() => patcher.linkPercentage).thenReturn(100);
              await expectLater(
                runWithOverrides(
                  () => command.assertMinLinkPercentage(patcher),
                ),
                completes,
              );
            });
          });
        });
      });
    });

    group('when --track is blank', () {
      setUp(() {
        when(() => argResults['track']).thenReturn('   ');
      });

      test('is a usage error before building', () async {
        await expectLater(
          runWithOverrides(() => command.createPatch(patcher)),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              equals('Track name must not be blank.'),
            ),
          ),
        );
        verifyNever(
          () => patcher.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        );
      });
    });

    group('when --track is too long', () {
      setUp(() {
        when(() => argResults['track']).thenReturn('a' * 129);
      });

      test('is a usage error before building', () async {
        await expectLater(
          runWithOverrides(() => command.createPatch(patcher)),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              equals('Track name must be at most 128 characters (got 129).'),
            ),
          ),
        );
      });
    });

    group('when flutter install fails', () {
      final error = Exception('Failed to install Flutter revision.');

      setUp(() {
        when(
          () => shorebirdFlutter.installRevisionForBuild(
            revision: any(named: 'revision'),
            releaseType: any(named: 'releaseType'),
          ),
        ).thenThrow(error);
      });

      test('exits with code 70', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );
      });

      test('reports why an install was refused, as it was', () async {
        final refusal = CommandError(
          message: 'No access.',
          exitCode: ExitCode.noPerm,
        );
        when(
          () => shorebirdFlutter.installRevisionForBuild(
            revision: any(named: 'revision'),
            releaseType: any(named: 'releaseType'),
          ),
        ).thenThrow(refusal);
        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(same(refusal)),
        );
      });
    });

    group('when the patcher requires --release-version', () {
      setUp(() {
        when(() => patcher.requiresReleaseVersionArg).thenReturn(true);
      });

      group('when it is missing', () {
        setUp(() {
          when(
            () => argResults.wasParsed('release-version'),
          ).thenReturn(false);
        });

        test('prompts for the release when running interactively', () async {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);

          final exitCode = await runWithOverrides(command.run);

          expect(exitCode, equals(ExitCode.success.code));
          // The release comes from the release picker, not from guessing the
          // version out of a build.
          verify(
            () => codePushClientWrapper.getReleases(appId: appId),
          ).called(1);
          verifyNever(() => patcher.extractReleaseVersionFromArtifact(any()));
        });

        test(
          'is a usage error before building when not interactive',
          () async {
            when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

            await expectLater(
              runWithOverrides(() => command.createPatch(patcher)),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  startsWith('Missing required argument: --release-version.'),
                ),
              ),
            );
            verifyNever(
              () => patcher.buildPatchArtifact(
                releaseVersion: any(named: 'releaseVersion'),
              ),
            );
          },
        );
      });

      test('uses it when it is provided', () async {
        when(() => argResults.wasParsed('release-version')).thenReturn(true);
        when(() => argResults['release-version']).thenReturn(releaseVersion);

        final exitCode = await runWithOverrides(command.run);

        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.getRelease(
            appId: appId,
            releaseVersion: releaseVersion,
          ),
        ).called(1);
      });
    });

    group('when release version is specified', () {
      setUp(() {
        when(() => argResults['release-version']).thenReturn(releaseVersion);
      });

      test('executes commands in order, only builds app once', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verifyInOrder([
          () => patcher.assertPreconditions(),
          () => patcher.assertArgsAreValid(),
          () => shorebirdValidator.validateFlavors(
            flavorArg: null,
            releasePlatform: ReleasePlatform.android,
          ),
          () => codePushClientWrapper.getApp(appId: appId),
          () => codePushClientWrapper.getRelease(
            appId: appId,
            releaseVersion: releaseVersion,
          ),
          () => patcher.prepareForRelease(appId: appId, release: release),
          () => codePushClientWrapper.getReleaseArtifact(
            appId: appId,
            releaseId: release.id,
            arch: patcher.primaryReleaseArtifactArch,
            platform: releasePlatform,
          ),
          () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
          () => patcher.createPatchArtifacts(
            appId: appId,
            releaseId: release.id,
            releaseArtifact: any(named: 'releaseArtifact'),
          ),
          () => patcher.updatedCreatePatchMetadata(
            any(
              that: isA<CreatePatchMetadata>().having(
                (m) => m.inferredReleaseVersion,
                'inferredReleaseVersion',
                isFalse,
              ),
            ),
          ),
          () => patcher.uploadPatchArtifacts(
            appId: appId,
            releaseId: release.id,
            metadata: patchMetadata.toJson(),
            artifacts: any(named: 'artifacts'),
            track: DeploymentTrack.stable,
          ),
        ]);
      });

      group('when building artifact throws ArtifactBuildException', () {
        late ArtifactBuildException exception;

        setUp(() {
          exception = MockArtifactBuildException();
          when(() => exception.message).thenReturn('oops');
          when(() => exception.fixRecommendation).thenReturn('fix it');
          when(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).thenThrow(exception);
        });

        test('exits with the error and its fix as the hint', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message: 'oops',
              hint: 'fix it',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when building artifact throws generic Exception', () {
        late Exception exception;

        setUp(() {
          exception = Exception('oops');
          when(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).thenThrow(exception);
        });

        test('exits with an error saying the build failed', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message: 'Failed to build patch artifacts: $exception',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when building artifact throws ProcessExit', () {
        late ProcessExit error;

        setUp(() {
          // A build step that already reported why it stopped.
          error = ProcessExit(ExitCode.unavailable.code);
          when(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).thenThrow(error);
        });

        test('rethrows it as-is', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(same(error)),
          );
        });
      });
    });

    group('when release version is latest', () {
      setUp(() {
        when(() => argResults['release-version']).thenReturn('latest');
      });

      group('when no releases for the target platform exist', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => [
              Release(
                id: 0,
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                flutterVersion: flutterVersion,
                displayName: '1.0.0+1',
                platforms: const {
                  ReleasePlatform.windows: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            ],
          );
        });

        test('names the release command and exits', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'No ${releasePlatform.displayName} releases found for app '
                  '$appId.',
              hint:
                  'A patch needs a release to apply to (if this is the wrong '
                  'app, check app_id in shorebird.yaml or pass --flavor). Run: '
                  'shorebird release android',
            ),
          );

          verify(
            () => codePushClientWrapper.getReleases(appId: appId),
          ).called(1);
        });
      });

      group('when multiple releases for the target platform exist', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => [
              Release(
                id: 0,
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                flutterVersion: flutterVersion,
                displayName: releaseVersion,
                platforms: const {
                  releasePlatform: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2024),
                updatedAt: DateTime(2024),
              ),
              Release(
                id: 1,
                appId: appId,
                version: '99.99.99+99',
                flutterRevision: flutterRevision,
                flutterVersion: flutterVersion,
                displayName: '99.99.99+99',
                platforms: const {
                  releasePlatform: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            ],
          );
        });

        test('uses the latest version', () async {
          await expectLater(runWithOverrides(command.run), completes);
          verify(
            () => codePushClientWrapper.getReleases(appId: appId),
          ).called(1);
          verify(
            () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
          ).called(1);
        });
      });
    });

    group('when release version is not specified', () {
      setUp(() {
        when(() => argResults.wasParsed('release-version')).thenReturn(false);
        // Need 2+ releases so chooseRelease prompts instead of auto-selecting.
        final olderRelease = Release(
          id: 99,
          appId: appId,
          version: '0.0.1',
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersion,
          displayName: '0.0.1',
          platforms: const {
            releasePlatform: ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          },
          createdAt: DateTime(2022),
          updatedAt: DateTime(2022),
        );
        when(
          () => codePushClientWrapper.getReleases(
            appId: any(named: 'appId'),
          ),
        ).thenAnswer((_) async => [release, olderRelease]);
      });

      test(
        'executes commands in order, prompts to determine release version',
        () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          final verificationResult = verifyInOrder([
            () => patcher.assertPreconditions(),
            () => patcher.assertArgsAreValid(),
            () => shorebirdValidator.validateFlavors(
              flavorArg: null,
              releasePlatform: ReleasePlatform.android,
            ),
            () => codePushClientWrapper.getApp(appId: appId),
            () => codePushClientWrapper.getReleases(appId: appId),
            () => logger.chooseOne<Release>(
              'Which release would you like to patch?',
              choices: any(named: 'choices'),
              display: captureAny(named: 'display'),
              hint: any(named: 'hint'),
            ),
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: release.id,
              arch: patcher.primaryReleaseArtifactArch,
              platform: releasePlatform,
            ),
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
            () => patcher.createPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              releaseArtifact: any(named: 'releaseArtifact'),
            ),
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              metadata: any(named: 'metadata'),
              artifacts: any(named: 'artifacts'),
              track: DeploymentTrack.stable,
            ),
          ]);

          // Verify that the logger.chooseOne<Release> display function is
          // correct
          final displayFunctionCapture = verificationResult.captured.flattened
              .whereType<String Function(Release)>()
              .first;
          expect(
            displayFunctionCapture(release),
            equals('${release.version}  (Jan 1)'),
          );
        },
      );

      group('when prompting for releases, but there is none', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);
        });

        test('names the release command and exits', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'No ${releasePlatform.displayName} releases found for app '
                  '$appId.',
              hint:
                  'A patch needs a release to apply to (if this is the wrong '
                  'app, check app_id in shorebird.yaml or pass --flavor). Run: '
                  'shorebird release android',
            ),
          );
        });

        group('with a flavor', () {
          const flavor = 'development';
          const flavorAppId = 'development-app-id';

          setUp(() {
            when(() => argResults['flavor']).thenReturn(flavor);
            when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
              const ShorebirdYaml(
                appId: appId,
                flavors: {flavor: flavorAppId},
              ),
            );
          });

          test('points at the flavor and names its release command', () async {
            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithError(
                message:
                    'No ${releasePlatform.displayName} releases found for app '
                    '$flavorAppId.',
                hint:
                    'A patch needs a release to apply to (if this is the wrong '
                    'app, check flavors.$flavor in shorebird.yaml). Run: '
                    'shorebird release android --flavor=$flavor',
              ),
            );
          });
        });
      });

      group('when prompting for releases and multiple exist', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => [
              Release(
                id: 0,
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                flutterVersion: flutterVersion,
                displayName: releaseVersion,
                platforms: const {
                  releasePlatform: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
              Release(
                id: 1,
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                flutterVersion: flutterVersion,
                displayName: '2.0.0+1',
                platforms: const {
                  ReleasePlatform.macos: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                  ReleasePlatform.windows: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            ],
          );
        });

        test('only lists and uses releases '
            'for the specified platform', () async {
          await expectLater(runWithOverrides(command.run), completes);
          // Only one release matches the platform, so chooseRelease
          // auto-selects it without prompting.
          verifyNever(
            () => logger.chooseOne<Release>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
            ),
          );

          verify(
            () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
          ).called(1);
        });
      });

      group('when running on CI', () {
        setUp(() {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
        });

        test(
          'looks up the guessed version as one the user did not type',
          () async {
            await runWithOverrides(() => command.createPatch(patcher));

            verify(
              () => codePushClientWrapper.getRelease(
                appId: appId,
                releaseVersion: releaseVersion,
                notFoundExitCode: ExitCode.software,
              ),
            ).called(1);
          },
        );

        test('warns, then builds the patch again with the release settings '
            'even on the same Flutter', () async {
          await runWithOverrides(() => command.createPatch(patcher));

          verifyInOrder([
            () => logger.warn(
              any(
                that: allOf(
                  contains('removed in a release after 2027-01-01'),
                  contains('slower and less accurate'),
                  contains('shorebirdtech/shorebird/issues/4354'),
                  contains('--release-version=latest'),
                ),
              ),
            ),
            () => patcher.buildPatchArtifact(),
            () => patcher.extractReleaseVersionFromArtifact(any()),
            () => patcher.extraBuildArgs = any(),
            () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
          ]);
        });

        group('installing the pinned Flutter', () {
          test(
            'installs it for this platform before the guessing build',
            () async {
              await runWithOverrides(() => command.createPatch(patcher));

              verifyInOrder([
                () => shorebirdFlutter.installRevisionForBuild(
                  revision: flutterRevision,
                  releaseType: patcher.releaseType,
                ),
                () => shorebirdFlutter.getVersionAndRevision(),
                () => patcher.buildPatchArtifact(),
              ]);
            },
          );

          test('exits with a software error when the install fails', () async {
            when(
              () => shorebirdFlutter.installRevisionForBuild(
                revision: flutterRevision,
                releaseType: any(named: 'releaseType'),
              ),
            ).thenThrow(Exception('offline'));

            await expectLater(
              () => runWithOverrides(() => command.createPatch(patcher)),
              throwsA(
                isA<ProcessExit>().having(
                  (e) => e.exitCode,
                  'exitCode',
                  ExitCode.software.code,
                ),
              ),
            );
            verifyNever(() => patcher.buildPatchArtifact());
          });
        });

        test(
          "builds an obfuscated release's patch with its obfuscation map",
          () async {
            when(
              () => codePushClientWrapper.getRelease(
                appId: any(named: 'appId'),
                releaseVersion: any(named: 'releaseVersion'),
                notFoundExitCode: any(named: 'notFoundExitCode'),
              ),
            ).thenAnswer(
              (_) async => Release(
                id: 0,
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                flutterVersion: '3.41.2',
                displayName: releaseVersion,
                platforms: const {
                  releasePlatform: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            );
            when(
              () => patcher.supplementaryReleaseArtifactArch,
            ).thenReturn('supplement');
            when(
              () => artifactManager.extractZip(
                zipFile: any(named: 'zipFile'),
                outputDirectory: any(named: 'outputDirectory'),
              ),
            ).thenAnswer((invocation) async {
              final outputDirectory =
                  invocation.namedArguments[#outputDirectory] as Directory;
              File(
                p.join(outputDirectory.path, 'obfuscation_map.json'),
              ).writeAsStringSync('{}');
            });
            when(
              () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                platform: any(named: 'platform'),
                flutterRevision: any(named: 'flutterRevision'),
              ),
            ).thenAnswer((_) async => false);

            await runWithOverrides(() => command.createPatch(patcher));

            verifyInOrder([
              () => patcher.buildPatchArtifact(),
              () => patcher.obfuscationMapPath = any(that: isNotNull),
              () => patcher.extraBuildArgs = any(
                that: contains(
                  startsWith(
                    '--extra-gen-snapshot-options=--load-obfuscation-map=',
                  ),
                ),
              ),
              () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
            ]);
          },
        );

        test(
          'builds again with the key when the release embeds a managed key',
          () async {
            when(
              () => codePushClientWrapper.getReleaseArtifact(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                arch: 'aab',
                platform: ReleasePlatform.android,
              ),
            ).thenAnswer(
              (_) async => ReleaseArtifact(
                id: aabArtifact.id,
                releaseId: aabArtifact.releaseId,
                arch: aabArtifact.arch,
                platform: aabArtifact.platform,
                hash: aabArtifact.hash,
                size: aabArtifact.size,
                url: aabArtifact.url,
                canSideload: aabArtifact.canSideload,
                signing: const ArtifactSigning(
                  mode: 'managed',
                  keyId: 7,
                  publicKeyPem: 'managed-public-key-pem',
                ),
              ),
            );

            await runWithOverrides(() => command.createPatch(patcher));

            verifyInOrder([
              () => patcher.buildPatchArtifact(),
              () =>
                  patcher.releaseManagedPublicKeyPem = 'managed-public-key-pem',
              () => patcher.buildPatchArtifact(releaseVersion: releaseVersion),
            ]);
          },
        );

        group('when release Flutter version is not default', () {
          const releaseFlutterRevision = 'different-revision';

          setUp(() {
            when(
              () => codePushClientWrapper.getRelease(
                appId: any(named: 'appId'),
                releaseVersion: any(named: 'releaseVersion'),
                notFoundExitCode: any(named: 'notFoundExitCode'),
              ),
            ).thenAnswer(
              (_) async => Release(
                id: 0,
                appId: appId,
                version: releaseVersion,
                flutterRevision: releaseFlutterRevision,
                flutterVersion: flutterVersion,
                displayName: '1.2.3+1',
                platforms: const {
                  releasePlatform: ReleasePlatformDetails(
                    status: ReleaseStatus.active,
                  ),
                },
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            );
          });

          test(
            'builds the patch with the release flutter version',
            () async {
              final exitCode = await runWithOverrides(command.run);
              expect(exitCode, equals(ExitCode.success.code));

              verifyInOrder([
                () => logger.warn(
                  any(
                    that: startsWith(
                      'Guessing the release version is deprecated',
                    ),
                  ),
                ),
                () => patcher.buildPatchArtifact(),
                () => patcher.extractReleaseVersionFromArtifact(any()),
                () => shorebirdEnv.copyWith(
                  flutterRevisionOverride: releaseFlutterRevision,
                ),
                () => shorebirdFlutter.installRevisionForBuild(
                  revision: releaseFlutterRevision,
                  releaseType: any(named: 'releaseType'),
                ),
                () =>
                    patcher.buildPatchArtifact(releaseVersion: releaseVersion),
                () => patcher.updatedCreatePatchMetadata(
                  any(
                    that: isA<CreatePatchMetadata>().having(
                      (m) => m.inferredReleaseVersion,
                      'inferredReleaseVersion',
                      isTrue,
                    ),
                  ),
                ),
              ]);
            },
          );

          group("when the release's Flutter version is too old", () {
            setUp(() {
              when(
                () => patcher.minimumFlutterVersion,
              ).thenReturn(Version(3, 27, 4));
              // The CLI's own Flutter is new enough; the release's is not.
              when(() => shorebirdFlutter.getVersion()).thenAnswer(
                (_) async =>
                    shorebirdEnv.flutterRevision == releaseFlutterRevision
                    ? Version(3, 0, 0)
                    : Version(3, 27, 4),
              );
            });

            test(
              'exits with an error after the build that guesses the version',
              () async {
                await expectLater(
                  () => runWithOverrides(() => command.createPatch(patcher)),
                  exitsWithError(
                    message: contains('patching with `android` needs at least'),
                    hint: contains('Run: shorebird release android'),
                    exitCode: ExitCode.software,
                  ),
                );

                verify(() => patcher.buildPatchArtifact()).called(1);
                verifyNever(
                  () => patcher.buildPatchArtifact(
                    releaseVersion: releaseVersion,
                  ),
                );
              },
            );
          });

          test(
            'updates the cache only for the release Flutter revision',
            () async {
              await runWithOverrides(command.run);

              verifyInOrder([
                () => shorebirdEnv.copyWith(
                  flutterRevisionOverride: releaseFlutterRevision,
                ),
                cache.updateAll,
              ]);
            },
          );
        });
      });
    });

    group('--json', () {
      Future<T> runJson<T>(Future<T> Function() body) => runScoped(
        body,
        values: {isJsonModeRef.overrideWith(() => true)},
      );

      setUp(() {
        when(() => patcher.linkPercentage).thenReturn(97.5);
      });

      test('emits what was published', () async {
        final (:exitCode, :json) = await captureJson(
          () => runJson(() => runWithOverrides(command.run)),
        );

        expect(exitCode, equals(ExitCode.success.code));
        expect(json['status'], equals('success'));
        expect(
          json['data'],
          equals({
            'app_id': appId,
            'track': 'stable',
            'rollout_percentage': 100,
            'link_key': null,
            'patches': [
              {
                'platform': 'android',
                'release_id': release.id,
                'release_version': release.version,
                'patch_id': 3,
                'patch_number': 2,
                'link_percentage': 97.5,
                'already_published': false,
                'link_result': null,
              },
            ],
          }),
        );
      });

      test('emits the rollout percentage given', () async {
        when(() => argResults['rollout']).thenReturn('12.5');

        final (:exitCode, :json) = await captureJson(
          () => runJson(() => runWithOverrides(command.run)),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map<String, dynamic>;
        expect(data['rollout_percentage'], equals(12.5));
        verifyNever(() => logger.info(rolloutOlderDevicesNote));
      });

      test('emits the rollout schedule given', () async {
        when(
          () => argResults[rolloutStepsArgName],
        ).thenReturn('1:4h,10:12h,100');
        when(() => argResults[pauseWeekendsArgName]).thenReturn(true);
        when(
          () => argResults[timezoneArgName],
        ).thenReturn('America/New_York');

        final (:exitCode, :json) = await captureJson(
          () => runJson(() => runWithOverrides(command.run)),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map<String, dynamic>;
        expect(data['rollout_percentage'], equals(1));
        expect(
          data['rollout_steps'],
          equals([
            {'percentage': 1, 'duration_minutes': 240},
            {'percentage': 10, 'duration_minutes': 720},
            {'percentage': 100},
          ]),
        );
        expect(data['rollout_pause_weekends'], isTrue);
        expect(data['rollout_timezone'], equals('America/New_York'));
      });

      group('with --dry-run', () {
        setUp(() {
          when(() => argResults['dry-run']).thenReturn(true);
        });

        test('emits what would have been patched', () async {
          final captured = <String>[];
          final exitCode = await captureStdout(
            () => runJson(() => runWithOverrides(command.run)),
            captured: captured,
          );
          expect(exitCode, equals(ExitCode.success.code));

          expect(captured, hasLength(1));
          final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
          expect(
            envelope['data'],
            equals({
              'dry_run': true,
              'app_id': appId,
              'platform': 'android',
              'release_id': release.id,
              'release_version': release.version,
              'link_percentage': 97.5,
            }),
          );
          verifyNever(() => logger.info('No issues detected.'));
        });
      });
    });

    group('--add-to-patch', () {
      const patchToAddTo = CreatePatchResponse(id: 7, number: 3);
      final windowsRelease = Release(
        id: 0,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        displayName: '1.2.3+1',
        platforms: const {
          ReleasePlatform.windows: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        },
        createdAt: DateTime(2023),
        updatedAt: DateTime(2023),
      );

      ReleasePatch existingPatch({
        int number = 3,
        String? channel = 'beta',
        bool isRolledBack = false,
        List<(ReleasePlatform, String)> artifacts = const [
          (ReleasePlatform.windows, 'x86_64'),
        ],
        double? rolloutPercentage,
      }) => ReleasePatch(
        id: 7,
        number: number,
        channel: channel,
        isRolledBack: isRolledBack,
        rolloutPercentage: rolloutPercentage,
        artifacts: [
          for (final (platform, arch) in artifacts)
            PatchArtifact(
              id: 1,
              patchId: 7,
              arch: arch,
              platform: platform,
              hash: '#',
              size: 42,
              createdAt: DateTime(2023),
            ),
        ],
      );

      void stubPatches(List<ReleasePatch> patches) {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async => patches);
      }

      setUpAll(() {
        registerFallbackValue(ReleasePlatform.windows);
      });

      setUp(() {
        when(() => argResults['add-to-patch']).thenReturn('3');
        when(() => argResults['platforms']).thenReturn(['windows']);
        when(() => argResults['track']).thenReturn(null);
        for (final arg in [
          'track',
          rolloutArgName,
          rolloutStepsArgName,
          pauseWeekendsArgName,
          timezoneArgName,
          PatchCommand.patchKeyArgName,
          PatchCommand.noLinkArgName,
        ]) {
          when(() => argResults.wasParsed(arg)).thenReturn(false);
        }
        when(() => patcher.releaseType).thenReturn(ReleaseType.windows);
        when(() => patcher.patchArch).thenReturn(Arch.arm64);
        when(
          () => patcher.primaryReleaseArtifactArch,
        ).thenReturn('win_archive_arm64');
        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: 'win_archive_arm64',
            platform: ReleasePlatform.windows,
          ),
        ).thenAnswer((_) async => releaseArtifact);
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer((_) async => windowsRelease);
        stubPatches([existingPatch()]);
        when(
          () => codePushClientWrapper.addPatchArtifacts(
            appId: any(named: 'appId'),
            patch: any(named: 'patch'),
            platform: any(named: 'platform'),
            patchArtifactBundles: any(named: 'patchArtifactBundles'),
          ),
        ).thenAnswer((_) async => patchToAddTo);
      });

      test('adds the build to the patch instead of a new one', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verify(
          () => codePushClientWrapper.addPatchArtifacts(
            appId: appId,
            patch: any(
              named: 'patch',
              that: isA<CreatePatchResponse>()
                  .having((p) => p.id, 'id', 7)
                  .having((p) => p.number, 'number', 3),
            ),
            platform: ReleasePlatform.windows,
            patchArtifactBundles: patchArtifactBundles,
          ),
        ).called(1);
        verifyNever(
          () => patcher.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            metadata: any(named: 'metadata'),
            artifacts: any(named: 'artifacts'),
            track: any(named: 'track'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        );
        verifyNever(
          () => logger.chooseOne<DeploymentTrack>(
            any(),
            choices: any(named: 'choices'),
            defaultValue: any(named: 'defaultValue'),
            display: any(named: 'display'),
          ),
        );
        // Its track is the patch's: no prompt, no stable default.
        verify(
          () => logger.info(
            any(
              that: allOf(
                contains('Ready to add to patch 3!'),
                contains("Track: ${lightCyan.wrap('Beta')}"),
              ),
            ),
          ),
        ).called(1);
      });

      test('reports the patch, its track and rollout in --json', () async {
        when(() => patcher.linkPercentage).thenReturn(null);
        stubPatches([existingPatch(rolloutPercentage: 25)]);
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => true)},
          ),
        );
        expect(exitCode, equals(ExitCode.success.code));
        expect(json['data'], containsPair('track', 'beta'));
        expect(json['data'], containsPair('rollout_percentage', 25));
        expect(
          (json['data'] as Map)['patches'],
          equals([
            {
              'platform': 'windows',
              'release_id': windowsRelease.id,
              'release_version': releaseVersion,
              'patch_id': 7,
              'patch_number': 3,
              'link_percentage': null,
              'already_published': false,
              'link_result': null,
            },
          ]),
        );
      });

      test('rejects a value that is not a patch number', () async {
        when(() => argResults['add-to-patch']).thenReturn('latest');
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--add-to-patch must be a patch number (got "latest").',
            ),
          ),
        );
      });

      test('rejects platforms other than windows', () async {
        when(() => argResults['platforms']).thenReturn(['android']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('only works with `shorebird patch windows`'),
            ),
          ),
        );
      });

      for (final arg in [
        'track',
        rolloutArgName,
        rolloutStepsArgName,
        pauseWeekendsArgName,
        timezoneArgName,
        PatchCommand.patchKeyArgName,
      ]) {
        test('rejects --$arg', () async {
          when(() => argResults.wasParsed(arg)).thenReturn(true);
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                'Patch 3 keeps its own track, rollout and link. Remove --$arg.',
              ),
            ),
          );
        });
      }

      test("shows the patch's partial rollout and how to raise it", () async {
        stubPatches([existingPatch(rolloutPercentage: 25)]);
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => logger.info(
            any(that: contains("Track: ${lightCyan.wrap('Beta')}")),
          ),
        ).called(1);
        verify(
          () => logger.info(
            any(
              that: contains(
                'Patch 3 on release $releaseVersion is rolling out to 25%',
              ),
            ),
          ),
        );
      });

      test("reports the patch's rollout schedule in --json", () async {
        when(() => patcher.linkPercentage).thenReturn(null);
        stubPatches([
          ReleasePatch(
            id: 7,
            number: 3,
            channel: 'beta',
            isRolledBack: false,
            rolloutPercentage: 10,
            rolloutSteps: const [
              RolloutStep(percentage: 1, durationMinutes: 60),
              RolloutStep(percentage: 10, durationMinutes: 60),
              RolloutStep(percentage: 100),
            ],
            rolloutPauseWeekends: true,
            rolloutTimezone: 'Europe/Berlin',
            artifacts: existingPatch().artifacts,
          ),
        ]);
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => true)},
          ),
        );
        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map;
        expect(data['rollout_percentage'], equals(10));
        expect(data['rollout_steps'], hasLength(3));
        expect(data['rollout_pause_weekends'], isTrue);
        expect(data['rollout_timezone'], equals('Europe/Berlin'));
      });

      test('names the patch in a --json dry run', () async {
        when(() => argResults['dry-run']).thenReturn(true);
        when(() => patcher.linkPercentage).thenReturn(null);
        final captured = <String>[];
        final exitCode = await captureStdout(
          () => runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => true)},
          ),
          captured: captured,
        );
        expect(exitCode, equals(ExitCode.success.code));
        final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
        expect(envelope['data'], containsPair('add_to_patch', 3));
        verifyNever(
          () => codePushClientWrapper.addPatchArtifacts(
            appId: any(named: 'appId'),
            patch: any(named: 'patch'),
            platform: any(named: 'platform'),
            patchArtifactBundles: any(named: 'patchArtifactBundles'),
          ),
        );
      });

      group('fails before building when the patch', () {
        Future<void> expectFails(String message) async {
          await expectLater(
            runWithOverrides(command.run),
            exitsWithError(message: message),
          );
          verifyNever(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          );
        }

        test('does not exist', () async {
          stubPatches([existingPatch(number: 1), existingPatch(number: 2)]);
          await expectFails('Release $releaseVersion has no patch 3.');
        });

        test('is rolled back', () async {
          stubPatches([existingPatch(isRolledBack: true)]);
          await expectFails(
            'Patch 3 of release $releaseVersion is rolled back.',
          );
        });

        test('is on no track', () async {
          stubPatches([existingPatch(channel: null)]);
          await expectFails(
            'Patch 3 of release $releaseVersion is not on a track.',
          );
        });

        test('has no build for this platform', () async {
          stubPatches([
            existingPatch(artifacts: [(ReleasePlatform.android, 'aarch64')]),
          ]);
          await expectFails(
            'Patch 3 of release $releaseVersion has no Windows build to add '
            'to.',
          );
        });

        test('is older than a live patch with this build', () async {
          stubPatches([
            existingPatch(),
            existingPatch(
              number: 4,
              artifacts: [(ReleasePlatform.windows, 'aarch64')],
            ),
          ]);
          await expectFails(
            'Windows arm64 devices on beta take patch 4 of release '
            '$releaseVersion, which is newer than patch 3, so they would '
            'never get this build.',
          );
        });

        test('is older than a patch with this build elsewhere', () async {
          stubPatches([
            existingPatch(),
            existingPatch(
              number: 4,
              channel: 'staging',
              artifacts: [(ReleasePlatform.windows, 'aarch64')],
            ),
            existingPatch(
              number: 5,
              isRolledBack: true,
              artifacts: [(ReleasePlatform.windows, 'aarch64')],
            ),
          ]);
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
        });

        test('already has a build for this architecture', () async {
          stubPatches([
            existingPatch(artifacts: [(ReleasePlatform.windows, 'aarch64')]),
          ]);
          await expectFails(
            'Patch 3 of release $releaseVersion already has a Windows arm64 '
            'build.',
          );
        });
      });
    });

    group('when dry-run is specified', () {
      setUp(() {
        when(() => argResults['dry-run']).thenReturn(true);
      });

      test('fails when the link percentage is below the minimum', () async {
        when(() => patcher.linkPercentage).thenReturn(12.3);
        when(
          () => shorebirdEnv.buildDirectory,
        ).thenReturn(Directory.systemTemp.createTempSync());
        await expectLater(
          runWithOverrides(command.run),
          exitsWithError(
            message: contains('below the minimum threshold (20%)'),
            exitCode: ExitCode.software,
          ),
        );
        verifyNever(() => logger.info('No issues detected.'));
      });

      test('does not publish patch', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verify(() => logger.info('No issues detected.')).called(1);

        verifyNever(
          () => logger.confirm(
            any(),
            defaultValue: any(named: 'defaultValue'),
            hint: any(named: 'hint'),
          ),
        );
        verifyNever(
          () => patcher.uploadPatchArtifacts(
            appId: appId,
            releaseId: release.id,
            metadata: any(named: 'metadata'),
            artifacts: any(named: 'artifacts'),
            track: DeploymentTrack.stable,
          ),
        );
      });
    });

    group('when running on CI', () {
      test('does not prompt for confirmation', () async {
        when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verifyNever(
          () => logger.confirm(
            any(),
            defaultValue: any(named: 'defaultValue'),
            hint: any(named: 'hint'),
          ),
        );
      });
    });

    group('when the target release is in a draft state', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer(
          (_) async => Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: '1.2.3+1',
            platforms: const {
              releasePlatform: ReleasePlatformDetails(
                status: ReleaseStatus.draft,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          ),
        );
      });

      test('exits with an error saying the release is incomplete', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message:
                'Release ${release.version} is incomplete: the release '
                'command that created it was stopped or failed.',
            hint:
                'Re-run the release for this version, or create a new one. '
                'Run: shorebird release android',
            exitCode: ExitCode.software,
          ),
        );
      });
    });

    group('when the target release does not contain the provided platform', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer(
          (_) async => Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: '1.2.3+1',
            platforms: const {
              ReleasePlatform.ios: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          ),
        );
      });

      test('exits with an error saying the release has no build', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: 'Release ${release.version} has no Android build.',
            hint: 'Run: shorebird release android',
            exitCode: ExitCode.software,
          ),
        );
      });

      test('names the release version for an add-to-app patch', () {
        final aarPatcher = MockPatcher();
        when(() => aarPatcher.releaseType).thenReturn(ReleaseType.aar);
        final iosOnlyRelease = Release(
          id: 0,
          appId: appId,
          version: '2.0.0+3',
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersion,
          displayName: '2.0.0+3',
          platforms: const {
            ReleasePlatform.ios: ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          },
          createdAt: DateTime(2023),
          updatedAt: DateTime(2023),
        );

        expect(
          () => command.assertReleaseContainsPlatform(
            release: iosOnlyRelease,
            patcher: aarPatcher,
          ),
          exitsWithError(
            message: 'Release 2.0.0+3 has no Android build.',
            hint: 'Run: shorebird release aar --release-version=2.0.0+3',
            exitCode: ExitCode.software,
          ),
        );
      });
    });

    group('when primary release artifact fails to download', () {
      final error = Exception('Failed to download primary release artifact.');

      setUp(() {
        when(
          () => artifactManager.downloadReleaseArtifact(
            any(),
            message: any(named: 'message'),
          ),
        ).thenThrow(error);
      });

      test('exits naming the failed download', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: startsWith('Could not download the release artifact: '),
            hint: 'Run the command again once that is fixed.',
            exitCode: ExitCode.software,
          ),
        );
      });
    });

    group('when unpatchable diffs exist', () {
      group('when user cancels', () {
        setUp(() {
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenThrow(const UserCancelledException(UnpatchableChange.native));
        });

        test('exits 1 and prints Aborting. to stderr', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsDeclined,
          );
          verify(() => logger.err('Aborting.')).called(1);
        });
      });

      group('when an archive cannot be read', () {
        setUp(() {
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenThrow(
            ArchiveException('zip: end of central directory not found'),
          );
        });

        test('exits naming the fix', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'Could not compare the patch with the release: '
                  'zip: end of central directory not found',
              hint: damagedReleaseArtifactHint(ReleaseType.android),
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when UnpatchableChangeException is thrown', () {
        void throwsChanges(Set<UnpatchableChange> changes) {
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenThrow(UnpatchableChangeException(changes));
        }

        test('for assets, exits naming the release and the flag', () async {
          throwsChanges({UnpatchableChange.asset});
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'Not publishing: assets changed since the release, and a '
                  "patch can't include those changes.",
              hint:
                  'To ship these changes, create a new release. '
                  'Run: shorebird release android\n'
                  'To publish the patch without them, pass '
                  '--allow-asset-diffs.',
              exitCode: ExitCode.software,
            ),
          );
        });

        test('for native code and assets, names both flags and warns of '
            'crashes', () async {
          throwsChanges({UnpatchableChange.native, UnpatchableChange.asset});
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'Not publishing: native code and assets changed since the '
                  "release, and a patch can't include those changes.",
              hint:
                  'To ship these changes, create a new release. '
                  'Run: shorebird release android\n'
                  'To publish the patch without them, pass '
                  '--allow-native-diffs --allow-asset-diffs.\n'
                  "Only do this if your Dart code doesn't depend on the "
                  'native changes: a mismatch between your Dart code and the '
                  "release's native code can crash your app.",
              exitCode: ExitCode.software,
            ),
          );
        });

        test('for an add-to-app release, asks for a new version', () async {
          when(() => patcher.releaseType).thenReturn(ReleaseType.aar);
          throwsChanges({UnpatchableChange.asset});
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message: anything,
              hint: contains(
                'Run: shorebird release aar --release-version=<new version>',
              ),
              exitCode: ExitCode.software,
            ),
          );
        });
      });
    });

    group('when patching to the staging track', () {
      setUp(() {
        when(
          () => argResults['track'],
        ).thenReturn(DeploymentTrack.staging.channel);
      });

      test('publishes to the staging track', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verify(
          () => patcher.uploadPatchArtifacts(
            appId: appId,
            releaseId: release.id,
            metadata: any(named: 'metadata'),
            artifacts: any(named: 'artifacts'),
            track: DeploymentTrack.staging,
          ),
        ).called(1);
      });
    });

    group('when --track=stable is given', () {
      test('does not record that it used the default', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verify(
          () => patcher.updatedCreatePatchMetadata(
            any(
              that: isA<CreatePatchMetadata>().having(
                (m) => m.usedDefaultTrack,
                'usedDefaultTrack',
                isFalse,
              ),
            ),
          ),
        ).called(1);
      });
    });

    group('when --track is not given', () {
      setUp(() {
        when(() => argResults['track']).thenReturn(null);
      });

      group('when it can ask', () {
        setUp(() {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
          when(
            () => logger.chooseOne<DeploymentTrack>(
              any(),
              choices: any(named: 'choices'),
              defaultValue: any(named: 'defaultValue'),
              display: any(named: 'display'),
            ),
          ).thenReturn(DeploymentTrack.beta);
        });

        test('asks for the track, defaulting to staging, before building '
            'and publishes to the chosen one', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verifyInOrder([
            () => logger.chooseOne<DeploymentTrack>(
              'Which track should this patch be published to?',
              choices: const [
                DeploymentTrack.staging,
                DeploymentTrack.beta,
                DeploymentTrack.stable,
              ],
              defaultValue: DeploymentTrack.staging,
              display: any(named: 'display'),
            ),
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
            () => patcher.updatedCreatePatchMetadata(
              any(
                that: isA<CreatePatchMetadata>().having(
                  (m) => m.usedDefaultTrack,
                  'usedDefaultTrack',
                  isFalse,
                ),
              ),
            ),
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              metadata: any(named: 'metadata'),
              artifacts: any(named: 'artifacts'),
              track: DeploymentTrack.beta,
            ),
          ]);
        });

        test('does not ask on a dry run', () async {
          when(() => argResults['dry-run']).thenReturn(true);

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verifyNever(
            () => logger.chooseOne<DeploymentTrack>(
              any(),
              choices: any(named: 'choices'),
              defaultValue: any(named: 'defaultValue'),
              display: any(named: 'display'),
            ),
          );
        });
      });

      group('when it cannot ask', () {
        setUp(() {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
        });

        test('warns, publishes to stable and records that it used the '
            'default', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verify(
            () => patcher.updatedCreatePatchMetadata(
              any(
                that: isA<CreatePatchMetadata>().having(
                  (m) => m.usedDefaultTrack,
                  'usedDefaultTrack',
                  isTrue,
                ),
              ),
            ),
          ).called(1);

          verify(
            () => logger.warn(
              'No --track given, so this patch is published to the stable '
              'track, which reaches all users. A future release will require '
              '--track when it cannot ask. Pass --track=stable to keep '
              'publishing to stable, or --track=staging to test the patch '
              'before promoting it.',
            ),
          ).called(1);
          verify(
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              metadata: any(named: 'metadata'),
              artifacts: any(named: 'artifacts'),
              track: DeploymentTrack.stable,
            ),
          ).called(1);
          verifyNever(
            () => logger.chooseOne<DeploymentTrack>(
              any(),
              choices: any(named: 'choices'),
              defaultValue: any(named: 'defaultValue'),
              display: any(named: 'display'),
            ),
          );
        });
      });
    });

    group('--rollout', () {
      void setRollout(String value) {
        when(() => argResults['rollout']).thenReturn(value);
      }

      for (final value in ['0', '100.01', '101', '-5', 'ten', '10.555', '']) {
        test('rejects "$value" before building', () async {
          setRollout(value);

          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                '--rollout must be a percentage greater than 0 and at most '
                    '100, with at most two decimal places, such as 10 or 0.5 '
                    '(got "$value").',
              ),
            ),
          );
          verifyNever(
            () => patcher.buildPatchArtifact(
              releaseVersion: any(named: 'releaseVersion'),
            ),
          );
        });
      }

      group('below 100', () {
        setUp(() => setRollout('10'));

        test('publishes the patch at that percentage', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verify(
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              metadata: any(named: 'metadata'),
              artifacts: any(named: 'artifacts'),
              track: DeploymentTrack.stable,
              rolloutPercentage: 10,
            ),
          ).called(1);
        });

        test('shows the percentage in the summary', () async {
          await runWithOverrides(command.run);

          verify(
            () => logger.info(
              any(
                that: contains(
                  '🟢 Track: ${lightCyan.wrap('Stable')} '
                  '${lightCyan.wrap('(10%)')}',
                ),
              ),
            ),
          ).called(1);
        });

        test('says how to raise it and which devices count', () async {
          await runWithOverrides(command.run);

          final raiseCommand =
              'shorebird patches rollout --release-version ${release.version} '
              '--patch-number 2 --percentage <percentage>';
          verifyInOrder([
            () => logger.info(
              'Patch 2 on release ${release.version} is rolling out to 10% '
              'of devices on stable. To raise it, run:\n'
              '  ${lightCyan.wrap(raiseCommand)}',
            ),
            () => logger.info(rolloutOlderDevicesNote),
          ]);
        });

        test('passes --flavor through to the raise command', () async {
          when(() => argResults['flavor']).thenReturn('development');

          await runWithOverrides(command.run);

          verify(
            () => logger.info(
              any(
                that: contains(
                  '--patch-number 2 --flavor development --percentage',
                ),
              ),
            ),
          ).called(1);
        });
      });

      group('at 100', () {
        setUp(() => setRollout('100'));

        test('publishes at 100 and says nothing more', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verify(
            () => patcher.uploadPatchArtifacts(
              appId: appId,
              releaseId: release.id,
              metadata: any(named: 'metadata'),
              artifacts: any(named: 'artifacts'),
              track: DeploymentTrack.stable,
              rolloutPercentage: 100,
            ),
          ).called(1);
          verifyNever(() => logger.info(rolloutOlderDevicesNote));
        });
      });
    });

    group('--$rolloutStepsArgName', () {
      const schedule = RolloutSchedule(
        steps: [
          RolloutStep(percentage: 1, durationMinutes: 240),
          RolloutStep(percentage: 10, durationMinutes: 720),
          RolloutStep(percentage: 100),
        ],
      );

      setUp(() {
        when(
          () => argResults[rolloutStepsArgName],
        ).thenReturn('1:4h,10:12h,100');
      });

      test('rejects a schedule that does not parse before building', () async {
        when(() => argResults[rolloutStepsArgName]).thenReturn('1:4h,10,100');

        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--$rolloutStepsArgName needs a duration on every step but the '
                  'last, such as "$rolloutStepsExample" (got "10").',
            ),
          ),
        );
        verifyNever(
          () => patcher.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        );
      });

      test('rejects --$rolloutArgName alongside it', () async {
        when(() => argResults['rollout']).thenReturn('10');

        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--$rolloutArgName and --$rolloutStepsArgName are mutually '
                  'exclusive: a rollout is either a fixed percentage or a '
                  'schedule.',
            ),
          ),
        );
      });

      test('rejects --$timezoneArgName without it', () async {
        when(() => argResults[rolloutStepsArgName]).thenReturn(null);
        when(
          () => argResults[timezoneArgName],
        ).thenReturn('America/New_York');

        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--$timezoneArgName only applies to a timed rollout schedule, '
                  'which --$rolloutStepsArgName sets (e.g. '
                  '--$rolloutStepsArgName=$rolloutStepsExample).',
            ),
          ),
        );
      });

      test('publishes the patch on the schedule', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verify(
          () => patcher.uploadPatchArtifacts(
            appId: appId,
            releaseId: release.id,
            metadata: any(named: 'metadata'),
            artifacts: any(named: 'artifacts'),
            track: DeploymentTrack.stable,
            rolloutSchedule: schedule,
          ),
        ).called(1);
      });

      test('shows the schedule in the summary', () async {
        await runWithOverrides(command.run);

        verify(
          () => logger.info(
            any(
              that: contains(
                '🟢 Track: ${lightCyan.wrap('Stable')} '
                '${lightCyan.wrap('(1% for 4h, then 10% for 12h, then 100%)')}',
              ),
            ),
          ),
        ).called(1);
      });

      test('says what the schedule does and how to raise it', () async {
        await runWithOverrides(command.run);

        final raiseCommand =
            'shorebird patches rollout --release-version ${release.version} '
            '--patch-number 2 --percentage <percentage>';
        verifyInOrder([
          () => logger.info(
            'Patch 2 on release ${release.version} is rolling out to stable '
            'on a schedule: 1% for 4h, then 10% for 12h, then 100%. '
            'To raise it sooner, run:\n'
            '  ${lightCyan.wrap(raiseCommand)}',
          ),
          () => logger.info(rolloutOlderDevicesNote),
        ]);
      });
    });

    group('when no platform argument is provided', () {
      setUp(() {
        when(() => argResults['platforms']).thenReturn(const <String>[]);
        command.testRunner = usageRunner();
      });

      test('throws a usage exception listing the valid platforms', () async {
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
No platform was provided.
Valid platforms: aar, android, ios, ios-framework, linux, macos, windows''',
            ),
          ),
        );
      });
    });

    group('when the platform argument is invalid', () {
      late MockShorebirdCliCommandRunner runner;
      late MockCommand patchesCommand;

      setUp(() {
        runner = usageRunner();
        patchesCommand = MockCommand();
        when(() => argResults.wasParsed('platforms')).thenReturn(false);
        when(() => argResults.arguments).thenReturn(['rollback']);
        when(() => argResults.rest).thenReturn(['rollback']);
        when(() => runner.commands).thenReturn({'patches': patchesCommand});
        when(
          () => patchesCommand.subcommands,
        ).thenReturn({'rollback': MockCommand()});
        command.testRunner = runner;
      });

      test('points at the patches subcommand of the same name', () async {
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Invalid platform: "rollback".
Valid platforms: aar, android, ios, ios-framework, linux, macos, windows
Did you mean "shorebird patches rollback"?''',
            ),
          ),
        );
      });

      test('reports the invalid platform when no subcommand matches', () async {
        when(() => argResults.arguments).thenReturn(['web']);
        when(() => argResults.rest).thenReturn(['web']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Invalid platform: "web".
Valid platforms: aar, android, ios, ios-framework, linux, macos, windows''',
            ),
          ),
        );
      });
    });

    group('reported patch metadata', () {
      group('when signing keys are provided', () {
        setUp(() {
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);
          when(
            () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
          ).thenReturn(true);
        });

        test('sets isSigned to true in PatchMetadata', () async {
          await runWithOverrides(command.run);
          verify(
            () => patcher.updatedCreatePatchMetadata(
              any(
                that: isA<CreatePatchMetadata>().having(
                  (m) => m.isSigned,
                  'isSigned',
                  isTrue,
                ),
              ),
            ),
          );
        });
      });

      group('when no signing keys are provided', () {
        setUp(() {
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(false);
          when(
            () => argResults.wasParsed(CommonArguments.privateKeyArg.name),
          ).thenReturn(false);
        });

        test('sets isSigned to false in PatchMetadata', () async {
          await runWithOverrides(command.run);
          verify(
            () => patcher.updatedCreatePatchMetadata(
              any(
                that: isA<CreatePatchMetadata>().having(
                  (m) => m.isSigned,
                  'isSigned',
                  isFalse,
                ),
              ),
            ),
          );
        });
      });
    });

    group('asset patching', () {
      Release releaseWithAssets({
        required ReleasePlatform platform,
        bool supportsAssets = true,
      }) => Release(
        id: release.id,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        displayName: release.displayName,
        platforms: {
          platform: const ReleasePlatformDetails(status: ReleaseStatus.active),
        },
        createdAt: release.createdAt,
        updatedAt: release.updatedAt,
        supportsAssets: supportsAssets,
      );

      void stubRelease(Release r) {
        when(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
            notFoundExitCode: any(named: 'notFoundExitCode'),
          ),
        ).thenAnswer((_) async => r);
        when(
          () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
        ).thenAnswer((_) async => [r]);
        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => aabArtifact);
      }

      void stubAssets({
        required Map<String, Uint8List> releaseAssets,
        required Map<String, Uint8List> patchAssets,
      }) {
        var call = 0;
        when(
          () => assetExtractor.extractFlutterAssets(
            archive: any(named: 'archive'),
            releaseType: any(named: 'releaseType'),
          ),
        ).thenAnswer((_) async => call++ == 0 ? releaseAssets : patchAssets);
      }

      for (final type in [
        ReleaseType.android,
        ReleaseType.ios,
        ReleaseType.macos,
      ]) {
        test(
          'bundles changed flutter_assets and uploads dlc.vmcode on '
          '${type.cliName} when release.supportsAssets is true',
          () async {
            stubRelease(releaseWithAssets(platform: type.releasePlatform));
            when(() => argResults['platforms']).thenReturn([type.cliName]);
            when(() => patcher.releaseType).thenReturn(type);
            when(
              () => patcher.assertUnpatchableDiffs(
                releaseArtifact: any(named: 'releaseArtifact'),
                releaseArchive: any(named: 'releaseArchive'),
                patchArchive: any(named: 'patchArchive'),
              ),
            ).thenAnswer(
              (_) async => const DiffStatus(
                hasAssetChanges: true,
                hasNativeChanges: false,
              ),
            );
            stubAssets(
              releaseAssets: {
                'assets/logo.png': Uint8List.fromList([1, 2]),
                'AssetManifest.json': Uint8List.fromList([1]),
              },
              patchAssets: {
                'assets/logo.png': Uint8List.fromList([1, 2, 3, 4]),
                'AssetManifest.json': Uint8List.fromList([2]),
              },
            );

            await runWithOverrides(command.run);

            verify(() => patcher.bundleAssets = true).called(1);
            verify(
              () => logger.warn(
                any(that: contains('AssetManifest.json')),
              ),
            ).called(1);
            verify(
              () => logger.info(any(that: contains('1 changed (4 B)'))),
            ).called(1);
            verify(
              () => patcher.updatedCreatePatchMetadata(
                any(
                  that: isA<CreatePatchMetadata>().having(
                    (m) => m.attemptedAssetBytes,
                    'attemptedAssetBytes',
                    4,
                  ),
                ),
              ),
            ).called(1);
            final capturedPlan =
                verify(
                      () => patcher.uploadPatchArtifacts(
                        appId: appId,
                        releaseId: release.id,
                        track: any(named: 'track'),
                        artifacts: patchArtifactBundles,
                        assetPlan: captureAny(named: 'assetPlan'),
                        metadata: any(named: 'metadata'),
                        rolloutPercentage: any(named: 'rolloutPercentage'),
                        rolloutSchedule: any(named: 'rolloutSchedule'),
                        linkKey: any(named: 'linkKey'),
                        gitSha: any(named: 'gitSha'),
                        gitDirty: any(named: 'gitDirty'),
                      ),
                    ).captured.single
                    as AssetPatchPlan;
            expect(capturedPlan.entries.keys, ['assets/logo.png']);
            expect(capturedPlan.totalBytes, 4);
          },
        );
      }

      for (final type in [
        ReleaseType.aar,
        ReleaseType.iosFramework,
        ReleaseType.linux,
        ReleaseType.windows,
      ]) {
        test(
          'keeps ${type.cliName} code-only even when release.supportsAssets '
          'is true',
          () async {
            stubRelease(releaseWithAssets(platform: type.releasePlatform));
            when(() => argResults['platforms']).thenReturn([type.cliName]);
            when(() => patcher.releaseType).thenReturn(type);

            await runWithOverrides(command.run);

            verify(() => patcher.bundleAssets = false).called(1);
            verifyNever(
              () => assetExtractor.extractFlutterAssets(
                archive: any(named: 'archive'),
                releaseType: any(named: 'releaseType'),
              ),
            );
            verify(
              () => patcher.uploadPatchArtifacts(
                appId: appId,
                releaseId: release.id,
                track: any(named: 'track'),
                artifacts: patchArtifactBundles,
                metadata: any(named: 'metadata'),
                rolloutPercentage: any(named: 'rolloutPercentage'),
                rolloutSchedule: any(named: 'rolloutSchedule'),
                linkKey: any(named: 'linkKey'),
                gitSha: any(named: 'gitSha'),
                gitDirty: any(named: 'gitDirty'),
              ),
            ).called(1);
          },
        );
      }

      test('returns null plan when no assets changed', () async {
        stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
        stubAssets(
          releaseAssets: {
            'assets/a.txt': Uint8List.fromList([1]),
          },
          patchAssets: {
            'assets/a.txt': Uint8List.fromList([1]),
          },
        );

        await runWithOverrides(command.run);

        verify(
          () => patcher.updatedCreatePatchMetadata(
            any(
              that: isA<CreatePatchMetadata>().having(
                (m) => m.attemptedAssetBytes,
                'attemptedAssetBytes',
                isNull,
              ),
            ),
          ),
        ).called(1);
      });

      test(
        'does not define --assets flag and rejects --no-assets',
        () {
          final parser = PatchCommand().argParser;
          expect(parser.options.containsKey('assets'), isFalse);
          expect(parser.usage, isNot(contains('--[no-]assets')));
          expect(
            () => parser.parse(['--no-assets']),
            throwsA(isA<ArgParserException>()),
          );
          expect(
            PatchCommand.allowAssetDiffsHelpText,
            allOf(
              contains('When asset patching is enabled for a release'),
              contains('non-flutter_assets'),
            ),
          );
        },
      );

      test('rejects --add-to-patch when asset diffs are detected', () async {
        stubRelease(releaseWithAssets(platform: ReleasePlatform.windows));
        when(() => argResults['platforms']).thenReturn(['windows']);
        when(() => argResults[PatchCommand.addToPatchArgName]).thenReturn('1');
        when(() => argResults.wasParsed(any())).thenReturn(false);
        when(() => argResults.wasParsed('platforms')).thenReturn(true);
        when(() => argResults.wasParsed('release-version')).thenReturn(true);
        when(() => patcher.releaseType).thenReturn(ReleaseType.windows);
        when(() => patcher.patchArch).thenReturn(Arch.arm64);
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [
            ReleasePatch(
              id: 10,
              number: 1,
              channel: 'stable',
              isRolledBack: false,
              artifacts: [
                PatchArtifact(
                  id: 1,
                  patchId: 10,
                  arch: 'x86_64',
                  platform: ReleasePlatform.windows,
                  hash: 'h',
                  size: 1,
                  createdAt: DateTime(2023),
                ),
              ],
            ),
          ],
        );
        when(
          () => patcher.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenAnswer(
          (_) async => const DiffStatus(
            hasAssetChanges: true,
            hasNativeChanges: false,
          ),
        );

        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(
            isA<CommandError>().having(
              (e) => e.message,
              'message',
              contains('Cannot add to patch 1 with asset changes'),
            ),
          ),
        );
        verify(() => patcher.confirmAssetChanges = false).called(1);
      });

      test(
        'allows --add-to-patch with asset diffs when release.supportsAssets '
        'is false',
        () async {
          stubRelease(
            releaseWithAssets(
              platform: ReleasePlatform.windows,
              supportsAssets: false,
            ),
          );
          when(() => argResults['platforms']).thenReturn(['windows']);
          when(() => argResults['allow-asset-diffs']).thenReturn(true);
          when(
            () => argResults[PatchCommand.addToPatchArgName],
          ).thenReturn('1');
          when(() => argResults.wasParsed(any())).thenReturn(false);
          when(() => argResults.wasParsed('platforms')).thenReturn(true);
          when(() => argResults.wasParsed('release-version')).thenReturn(true);
          when(() => patcher.releaseType).thenReturn(ReleaseType.windows);
          when(() => patcher.patchArch).thenReturn(Arch.arm64);
          when(
            () => codePushClientWrapper.getReleasePatches(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenAnswer(
            (_) async => [
              ReleasePatch(
                id: 10,
                number: 1,
                channel: 'stable',
                isRolledBack: false,
                artifacts: [
                  PatchArtifact(
                    id: 1,
                    patchId: 10,
                    arch: 'x86_64',
                    platform: ReleasePlatform.windows,
                    hash: 'h',
                    size: 1,
                    createdAt: DateTime(2023),
                  ),
                ],
              ),
            ],
          );
          when(
            () => codePushClientWrapper.addPatchArtifacts(
              appId: any(named: 'appId'),
              patch: any(named: 'patch'),
              platform: any(named: 'platform'),
              patchArtifactBundles: any(named: 'patchArtifactBundles'),
            ),
          ).thenAnswer(
            (_) async => const CreatePatchResponse(id: 10, number: 1),
          );
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenAnswer(
            (_) async => const DiffStatus(
              hasAssetChanges: true,
              hasNativeChanges: false,
            ),
          );

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          verify(() => patcher.confirmAssetChanges = true).called(1);
          verify(
            () => codePushClientWrapper.addPatchArtifacts(
              appId: appId,
              patch: const CreatePatchResponse(id: 10, number: 1),
              platform: ReleasePlatform.windows,
              patchArtifactBundles: patchArtifactBundles,
            ),
          ).called(1);
        },
      );

      test(
        'dry-run prints asset summary without reading _track (text and json)',
        () async {
          stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
          when(() => argResults['dry-run']).thenReturn(true);
          when(() => argResults['track']).thenReturn(null);
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
          stubAssets(
            releaseAssets: const {},
            patchAssets: {'assets/a.png': Uint8List(1024)},
          );

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verifyNever(
            () => logger.chooseOne<DeploymentTrack>(
              any(),
              choices: any(named: 'choices'),
              defaultValue: any(named: 'defaultValue'),
              display: any(named: 'display'),
            ),
          );
          verify(
            () => logger.info(any(that: contains('Assets: 1 changed'))),
          ).called(1);

          // JSON mode dry-run includes asset_count and asset_bytes.
          stubAssets(
            releaseAssets: const {},
            patchAssets: {'assets/a.png': Uint8List(1024)},
          );
          final captured = <String>[];
          final jsonExitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(jsonExitCode, equals(ExitCode.success.code));
          final decoded = jsonDecode(captured.single) as Map<String, dynamic>;
          final data = decoded['data'] as Map<String, dynamic>;
          expect(data['asset_count'], equals(1));
          expect(data['asset_bytes'], equals(1024));
        },
      );

      test(
        'dry-run cap hit prints exact bytes vs cap and contact@shorebird.dev '
        'and records build_history telemetry without reading _track',
        () async {
          const overCapBytes = defaultMaxAssetBytes + 1;
          stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
          when(() => argResults['dry-run']).thenReturn(true);
          when(() => argResults['track']).thenReturn(null);
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
          when(
            () => patcher.updatedCreatePatchMetadata(any()),
          ).thenAnswer(
            (invocation) async =>
                invocation.positionalArguments.single as CreatePatchMetadata,
          );
          stubAssets(
            releaseAssets: const {},
            patchAssets: {'assets/huge.bin': Uint8List(1)},
          );
          const overCapPlan = (
            entries: {
              'assets/huge.bin': (
                key: 'assets/huge.bin',
                sha256: 'deadbeef',
                size: overCapBytes,
              ),
            },
            blobs: <AssetUploadBlob>[],
            poisonKeys: <String>{},
            diffEntries: <AssetDiffEntry>[
              (
                key: 'assets/huge.bin',
                changeKind: AssetChangeKind.added,
                releaseSize: null,
                patchSize: overCapBytes,
                sizeDelta: overCapBytes,
              ),
            ],
            ignoredEntries: <IgnoredAssetEntry>[],
            totalBytes: overCapBytes,
            maxBytes: defaultMaxAssetBytes,
            exceedsMaxBytes: true,
          );

          await expectLater(
            () => runWithOverrides(
              () => runScoped(
                command.run,
                values: {
                  assetPatchPlannerRef.overrideWith(
                    () => const _FixedAssetPatchPlanner(overCapPlan),
                  ),
                },
              ),
            ),
            throwsA(
              isA<CommandError>()
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      contains('$overCapBytes bytes'),
                      contains('$defaultMaxAssetBytes bytes'),
                    ),
                  )
                  .having(
                    (e) => e.hint,
                    'hint',
                    allOf(
                      contains('contact@shorebird.dev'),
                      isNot(contains('--no-assets')),
                    ),
                  ),
            ),
          );

          verifyNever(
            () => logger.chooseOne<DeploymentTrack>(
              any(),
              choices: any(named: 'choices'),
              defaultValue: any(named: 'defaultValue'),
              display: any(named: 'display'),
            ),
          );
          final request =
              verify(
                    () => codePushClient.createBuildRun(
                      appId: appId,
                      request: captureAny(named: 'request'),
                    ),
                  ).captured.single
                  as CreateBuildRunRequest;
          expect(request.outcome, equals(BuildRunOutcome.failed));
          expect(
            request.reason,
            equals(BuildRunFailureReason.assetLimitExceeded),
          );
          expect(
            request.metadata?['attempted_asset_bytes'],
            equals(overCapBytes),
          );
        },
      );

      test(
        'applies assets.ignore and prints asset diff summary in publish and '
        '--dry-run (text and json)',
        () async {
          stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: appId,
              assets: AssetsConfig(ignore: ['assets/maps/**']),
            ),
          );
          void stubAssetFixture() => stubAssets(
            releaseAssets: {'assets/logo.png': Uint8List(100)},
            patchAssets: {
              'assets/logo.png': Uint8List(250),
              'assets/new.png': Uint8List(500),
              'assets/maps/world.map': Uint8List(2048),
            },
          );

          stubAssetFixture();
          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verify(
            () => logger.info(
              'Skipped 1 ignored asset (2 KB): assets/maps/world.map',
            ),
          ).called(1);
          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('2 changed (750 B), +650 B net'),
                  contains('+ assets/new.png (500 B, +500 B)'),
                  contains('~ assets/logo.png (250 B, +150 B)'),
                ),
              ),
            ),
          ).called(1);
          final capturedPlan =
              verify(
                    () => patcher.uploadPatchArtifacts(
                      appId: appId,
                      releaseId: release.id,
                      track: any(named: 'track'),
                      artifacts: patchArtifactBundles,
                      assetPlan: captureAny(named: 'assetPlan'),
                      metadata: any(named: 'metadata'),
                      rolloutPercentage: any(named: 'rolloutPercentage'),
                      rolloutSchedule: any(named: 'rolloutSchedule'),
                      linkKey: any(named: 'linkKey'),
                      gitSha: any(named: 'gitSha'),
                      gitDirty: any(named: 'gitDirty'),
                    ),
                  ).captured.single
                  as AssetPatchPlan;
          expect(
            capturedPlan.entries.keys,
            ['assets/logo.png', 'assets/new.png'],
          );

          when(() => argResults['dry-run']).thenReturn(true);
          stubAssetFixture();
          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('Assets: 2 changed'),
                  contains('+650 B net'),
                  contains('+ assets/new.png (500 B, +500 B)'),
                ),
              ),
            ),
          ).called(1);

          stubAssetFixture();
          final captured = <String>[];
          final jsonExitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(jsonExitCode, ExitCode.success.code);
          final data =
              (jsonDecode(captured.single) as Map<String, dynamic>)['data']
                  as Map<String, dynamic>;
          expect(data['asset_net_delta_bytes'], 650);
          expect(data['assets'], [
            {
              'key': 'assets/new.png',
              'change': 'added',
              'size': 500,
              'release_size': null,
              'size_delta': 500,
            },
            {
              'key': 'assets/logo.png',
              'change': 'modified',
              'size': 250,
              'release_size': 100,
              'size_delta': 150,
            },
          ]);
          expect(data['ignored_assets'], [
            {'key': 'assets/maps/world.map', 'size': 2048},
          ]);
        },
      );

      test(
        'hard-stops before uploading when assets exceed assets.max_size_bytes',
        () async {
          stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: appId,
              assets: AssetsConfig(maxSizeBytes: 500),
            ),
          );
          stubAssets(
            releaseAssets: const {},
            patchAssets: {'assets/huge.db': Uint8List(1024)},
          );

          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(
              isA<CommandError>()
                  .having((e) => e.exitCode, 'exitCode', ExitCode.software.code)
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      contains('assets.max_size_bytes'),
                      contains('assets/huge.db'),
                    ),
                  )
                  .having((e) => e.hint, 'hint', contains('assets.ignore')),
            ),
          );
          verifyNever(
            () => patcher.uploadPatchArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              track: any(named: 'track'),
              artifacts: any(named: 'artifacts'),
              assetPlan: any(named: 'assetPlan'),
              metadata: any(named: 'metadata'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              rolloutSchedule: any(named: 'rolloutSchedule'),
              linkKey: any(named: 'linkKey'),
              gitSha: any(named: 'gitSha'),
              gitDirty: any(named: 'gitDirty'),
            ),
          );
        },
      );

      test(
        'warns on warn_size_bytes: aborts if declined interactively, '
        'publishes without prompting when non-interactive or dry-run',
        () async {
          stubRelease(releaseWithAssets(platform: ReleasePlatform.android));
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: appId,
              assets: AssetsConfig(warnSizeBytes: 500),
            ),
          );
          void stubLarge() => stubAssets(
            releaseAssets: const {},
            patchAssets: {'assets/large.bin': Uint8List(1024)},
          );

          // Interactive decline aborts before upload.
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
          when(() => logger.confirm(any())).thenReturn(false);
          stubLarge();
          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(isA<PromptDeclinedExit>()),
          );
          verify(
            () => logger.warn(
              any(
                that: allOf(
                  contains('warning threshold'),
                  contains('assets/large.bin'),
                  contains('assets.ignore'),
                ),
              ),
            ),
          ).called(1);

          // Dry-run warns without prompting even when interactive.
          when(() => argResults['dry-run']).thenReturn(true);
          stubLarge();
          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verify(() => logger.confirm(any())).called(1);

          // Non-interactive (CI / no-TTY / --json) warns and publishes.
          when(() => argResults['dry-run']).thenReturn(false);
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
          stubLarge();
          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verifyNever(() => logger.confirm(any()));
          verify(
            () => patcher.uploadPatchArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              track: any(named: 'track'),
              artifacts: any(named: 'artifacts'),
              assetPlan: any(named: 'assetPlan'),
              metadata: any(named: 'metadata'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              rolloutSchedule: any(named: 'rolloutSchedule'),
              linkKey: any(named: 'linkKey'),
              gitSha: any(named: 'gitSha'),
              gitDirty: any(named: 'gitDirty'),
            ),
          ).called(1);
        },
      );

      test(
        'surfaces skipped native files in publish and --dry-run '
        '(text and json)',
        () async {
          const nativeDiff = FileSetDiff(
            addedPaths: {'base/dex/classes2.dex'},
            changedPaths: {'base/dex/classes.dex'},
            removedPaths: {'base/lib/arm64-v8a/libapp.so'},
          );
          when(
            () => patcher.assertUnpatchableDiffs(
              releaseArtifact: any(named: 'releaseArtifact'),
              releaseArchive: any(named: 'releaseArchive'),
              patchArchive: any(named: 'patchArchive'),
            ),
          ).thenAnswer(
            (_) async => const DiffStatus(
              hasAssetChanges: false,
              hasNativeChanges: true,
              nativeFileSetDiff: nativeDiff,
            ),
          );

          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('Native (skipped, waiting for next store build)'),
                  contains('Added: base/dex/classes2.dex'),
                  contains('Changed: base/dex/classes.dex'),
                  contains('Removed: base/lib/arm64-v8a/libapp.so'),
                ),
              ),
            ),
          ).called(1);

          when(() => argResults['dry-run']).thenReturn(true);
          expect(await runWithOverrides(command.run), ExitCode.success.code);
          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('Skipped native files'),
                  contains('waiting for next store build'),
                  contains('Changed: base/dex/classes.dex'),
                ),
              ),
            ),
          ).called(1);

          final captured = <String>[];
          final jsonExitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(jsonExitCode, ExitCode.success.code);
          final data =
              (jsonDecode(captured.single) as Map<String, dynamic>)['data']
                  as Map<String, dynamic>;
          expect(data['skipped_native_files'], {
            'added': ['base/dex/classes2.dex'],
            'changed': ['base/dex/classes.dex'],
            'removed': ['base/lib/arm64-v8a/libapp.so'],
          });
        },
      );
    });

    group('multi-Flutter build isolation', () {
      MockPatcher stubbedPatcher(
        ReleaseType type, {
        Future<File> Function()? onBuild,
        double? linkPercentage,
      }) {
        final mock = MockPatcher();
        when(() => mock.releaseType).thenReturn(type);
        when(mock.assertPreconditions).thenAnswer((_) async {});
        when(mock.assertArgsAreValid).thenAnswer((_) async {});
        when(
          () => mock.prepareForRelease(
            appId: any(named: 'appId'),
            release: any(named: 'release'),
          ),
        ).thenAnswer((_) async {});
        when(() => mock.primaryReleaseArtifactArch).thenReturn('aab');
        when(() => mock.supplementaryReleaseArtifactArch).thenReturn(null);
        when(
          () => mock.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer(
          (_) => onBuild != null ? onBuild() : Future.value(File('')),
        );
        when(
          () => mock.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenAnswer(
          (_) async => const DiffStatus(
            hasAssetChanges: false,
            hasNativeChanges: false,
          ),
        );
        when(
          () => mock.createPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            releaseArtifact: any(named: 'releaseArtifact'),
            supplementDirectory: any(named: 'supplementDirectory'),
          ),
        ).thenAnswer((_) async => patchArtifactBundles);
        when(() => mock.updatedCreatePatchMetadata(any())).thenAnswer(
          (inv) async => inv.positionalArguments.single as CreatePatchMetadata,
        );
        when(
          () => mock.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            metadata: any(named: 'metadata'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            assetPlan: any(named: 'assetPlan'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        ).thenAnswer((_) async => const CreatePatchResponse(id: 1, number: 1));
        when(() => mock.linkPercentage).thenReturn(linkPercentage);
        return mock;
      }

      setUp(() {
        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => releaseArtifact);
      });

      test(
        'cleanForFlutterRevisionSwitch removes stale intermediates only',
        () {
          final root = Directory.systemTemp.createTempSync();
          File(p.join(root.path, '.dart_tool', 'version'))
            ..createSync(recursive: true)
            ..writeAsStringSync('3.47.0');
          File(
            p.join(root.path, '.dart_tool', 'flutter_build', 'stamp'),
          ).createSync(recursive: true);
          File(
            p.join(root.path, 'build', 'ios', 'shorebird', 'App.ct.link'),
          ).createSync(recursive: true);
          File(
            p.join(root.path, 'build', 'ios', 'archive', 'Runner.xcarchive'),
          ).createSync(recursive: true);
          File(
            p.join(root.path, 'build', 'macos', 'shorebird', 'App.ct.link'),
          ).createSync(recursive: true);
          File(
            p.join(root.path, 'build', 'out.ct.link'),
          ).createSync(recursive: true);
          File(
            p.join(root.path, 'build', 'App.dd.link'),
          ).createSync(recursive: true);
          final kept = File(p.join(root.path, 'build', 'keep.txt'))
            ..createSync(recursive: true);

          PatchCommand.cleanForFlutterRevisionSwitch(root);

          expect(
            File(p.join(root.path, '.dart_tool', 'version')).existsSync(),
            isFalse,
          );
          expect(
            Directory(
              p.join(root.path, '.dart_tool', 'flutter_build'),
            ).existsSync(),
            isFalse,
          );
          expect(
            Directory(p.join(root.path, 'build', 'ios')).existsSync(),
            isFalse,
          );
          expect(
            Directory(
              p.join(root.path, 'build', 'macos', 'shorebird'),
            ).existsSync(),
            isFalse,
          );
          expect(
            File(p.join(root.path, 'build', 'out.ct.link')).existsSync(),
            isFalse,
          );
          expect(
            File(p.join(root.path, 'build', 'App.dd.link')).existsSync(),
            isFalse,
          );
          expect(kept.existsSync(), isTrue);
        },
      );

      test(
        'restores pubspec.lock, cleans intermediates on revision switch, and '
        'instantiates fresh Patcher per build',
        () async {
          final root = Directory.systemTemp.createTempSync();
          final lockFile = File(p.join(root.path, 'pubspec.lock'))
            ..writeAsStringSync('original lock');
          final staleIos = File(
            p.join(root.path, 'build', 'ios', 'Flutter', 'App.framework'),
          )..createSync(recursive: true);
          when(() => shorebirdEnv.getFlutterProjectRoot()).thenReturn(root);
          when(
            () => shorebirdEnv.getPubspecLockFile(cwd: root),
          ).thenReturn(lockFile);

          final androidRelease = Release(
            id: 1,
            appId: appId,
            version: '1.0.0+1',
            flutterRevision: 'rev-a',
            flutterVersion: '3.47.7',
            displayName: '1.0.0+1',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );
          final iosRelease = Release(
            id: 2,
            appId: appId,
            version: '1.0.0+2',
            flutterRevision: 'rev-b',
            flutterVersion: '3.50.0',
            displayName: '1.0.0+2',
            platforms: const {
              ReleasePlatform.ios: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );
          when(() => argResults['platforms']).thenReturn(['android', 'ios']);
          when(() => argResults['release-version']).thenReturn('latest');
          when(
            () => codePushClientWrapper.getReleases(appId: appId),
          ).thenAnswer((_) async => [androidRelease, iosRelease]);

          var sawCleanedBeforeSecondBuild = false;
          var sawRestoredLockBeforeSecondBuild = false;
          final resolved = <Patcher>[];

          command =
              PatchCommand(
                  resolvePatcher: (type) {
                    final mock = stubbedPatcher(
                      type,
                      onBuild: () async {
                        if (type == ReleaseType.android) {
                          lockFile.writeAsStringSync('mutated by rev-a');
                        } else {
                          sawCleanedBeforeSecondBuild = !staleIos.existsSync();
                          sawRestoredLockBeforeSecondBuild =
                              lockFile.readAsStringSync() == 'original lock';
                          lockFile.writeAsStringSync('mutated by rev-b');
                        }
                        return File('');
                      },
                    );
                    resolved.add(mock);
                    return mock;
                  },
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          expect(sawCleanedBeforeSecondBuild, isTrue);
          expect(sawRestoredLockBeforeSecondBuild, isTrue);
          expect(lockFile.readAsStringSync(), equals('original lock'));
          // 2 for precondition checks + 2 fresh instances for builds.
          expect(resolved, hasLength(4));
          expect(resolved[2], isNot(same(resolved[0])));
          expect(resolved[3], isNot(same(resolved[1])));
        },
      );

      test(
        'multi-platform --dry-run validates all platforms and emits one '
        'JSON envelope',
        () async {
          final twoPlatformRelease = Release(
            id: release.id,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: '1.2.3+1',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
              ReleasePlatform.ios: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );
          when(() => argResults['platforms']).thenReturn(['android', 'ios']);
          when(() => argResults['dry-run']).thenReturn(true);
          when(
            () => codePushClientWrapper.getRelease(
              appId: appId,
              releaseVersion: releaseVersion,
            ),
          ).thenAnswer((_) async => twoPlatformRelease);

          command =
              PatchCommand(
                  resolvePatcher: (type) => stubbedPatcher(
                    type,
                    linkPercentage: type == ReleaseType.ios ? 98.5 : null,
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final captured = <String>[];
          final exitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(captured, hasLength(1));
          final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
          final data = envelope['data'] as Map<String, dynamic>;
          expect(data['dry_run'], isTrue);
          expect(data['patches'], hasLength(2));
        },
      );
    });

    group('--patch-group', () {
      Release makeRelease({
        required int id,
        required String version,
        String revision = flutterRevision,
        Map<ReleasePlatform, ReleasePlatformDetails>? platforms,
      }) {
        return Release(
          id: id,
          appId: appId,
          version: version,
          flutterRevision: revision,
          flutterVersion: flutterVersion,
          displayName: version,
          platforms:
              platforms ??
              const {
                ReleasePlatform.android: ReleasePlatformDetails(
                  status: ReleaseStatus.active,
                ),
              },
          createdAt: DateTime(2023),
          updatedAt: DateTime(2023),
        );
      }

      PatchGroup makeGroup(List<Release> releases, {String name = 'train-a'}) {
        return PatchGroup(
          id: 42,
          appId: appId,
          name: name,
          createdAt: DateTime(2026),
          releases: releases,
        );
      }

      MockPatcher makeGroupPatcher(
        ReleaseType type, {
        Future<File> Function(String? releaseVersion)? onBuild,
        Future<Map<Arch, PatchArtifactBundle>> Function(int releaseId)?
        onCreateArtifacts,
        Map<Arch, File> Function(Iterable<Arch> architectures)?
        onDebugInfoFiles,
        Future<CreatePatchResponse> Function(
          int releaseId,
          Map<Arch, PatchArtifactBundle> artifacts,
        )?
        onUpload,
        Future<void> Function(
          int patchId,
          Map<Arch, File>? debugInfoFiles,
        )?
        onUploadSymbols,
      }) {
        final mock = MockPatcher();
        when(() => mock.releaseType).thenReturn(type);
        when(() => mock.primaryReleaseArtifactArch).thenReturn(arch);
        when(mock.assertPreconditions).thenAnswer((_) async {});
        when(mock.assertArgsAreValid).thenAnswer((_) async {});
        when(
          () => mock.prepareForRelease(
            appId: any(named: 'appId'),
            release: any(named: 'release'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => mock.buildPatchArtifact(
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((inv) {
          final ver = inv.namedArguments[#releaseVersion] as String?;
          return onBuild != null ? onBuild(ver) : Future.value(File(''));
        });
        when(
          () => mock.assertUnpatchableDiffs(
            releaseArtifact: any(named: 'releaseArtifact'),
            releaseArchive: any(named: 'releaseArchive'),
            patchArchive: any(named: 'patchArchive'),
          ),
        ).thenAnswer((_) async => diffStatus);
        when(
          () => mock.createPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            releaseArtifact: any(named: 'releaseArtifact'),
            supplementDirectory: any(named: 'supplementDirectory'),
          ),
        ).thenAnswer((inv) {
          final id = inv.namedArguments[#releaseId] as int;
          return onCreateArtifacts != null
              ? onCreateArtifacts(id)
              : Future.value(patchArtifactBundles);
        });
        when(
          () => mock.debugInfoFiles(
            architectures: any(named: 'architectures'),
          ),
        ).thenAnswer((inv) {
          final arches = inv.namedArguments[#architectures] as Iterable<Arch>;
          return onDebugInfoFiles != null ? onDebugInfoFiles(arches) : const {};
        });
        when(() => mock.updatedCreatePatchMetadata(any())).thenAnswer(
          (inv) async => inv.positionalArguments.single as CreatePatchMetadata,
        );
        when(
          () => mock.uploadPatchArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            metadata: any(named: 'metadata'),
            track: any(named: 'track'),
            artifacts: any(named: 'artifacts'),
            assetPlan: any(named: 'assetPlan'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
            linkKey: any(named: 'linkKey'),
            gitSha: any(named: 'gitSha'),
            gitDirty: any(named: 'gitDirty'),
          ),
        ).thenAnswer((inv) {
          final id = inv.namedArguments[#releaseId] as int;
          final bundles =
              inv.namedArguments[#artifacts] as Map<Arch, PatchArtifactBundle>;
          return onUpload != null
              ? onUpload(id, bundles)
              : Future.value(CreatePatchResponse(id: id * 10, number: 1));
        });
        when(
          () => mock.uploadSymbolArtifacts(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            architectures: any(named: 'architectures'),
            debugInfoFiles: any(named: 'debugInfoFiles'),
          ),
        ).thenAnswer((inv) {
          final patchId = inv.namedArguments[#patchId] as int;
          final debugInfoFiles =
              inv.namedArguments[#debugInfoFiles] as Map<Arch, File>?;
          return onUploadSymbols != null
              ? onUploadSymbols(patchId, debugInfoFiles)
              : Future.value();
        });
        when(() => mock.linkPercentage).thenReturn(null);
        return mock;
      }

      setUp(() {
        when(() => argResults['release-version']).thenReturn(null);
        when(
          () => argResults[PatchCommand.patchGroupArgName],
        ).thenReturn('train-a');
        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => releaseArtifact);
      });

      test('rejects empty --patch-group', () async {
        when(
          () => argResults[PatchCommand.patchGroupArgName],
        ).thenReturn('   ');
        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('--patch-group cannot be empty'),
            ),
          ),
        );
      });

      test('rejects --add-to-patch when combined with --patch-group', () async {
        when(() => argResults['platforms']).thenReturn(['windows']);
        when(() => argResults[PatchCommand.addToPatchArgName]).thenReturn('2');
        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('--add-to-patch cannot be used with --patch-group'),
            ),
          ),
        );
        verifyNever(
          () => codePushClient.getPatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
          ),
        );
      });

      test('looks for the app before the patch group', () async {
        final error = CommandError(message: 'no app');
        when(
          () => codePushClientWrapper.getApp(appId: appId),
        ).thenThrow(error);
        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(same(error)),
        );
        verifyNever(
          () => codePushClient.getPatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
          ),
        );
      });

      test('fails when patch group is not found', () async {
        when(
          () => codePushClient.getPatchGroup(
            appId: appId,
            groupName: 'train-a',
          ),
        ).thenThrow(CodePushNotFoundException(message: 'not found'));

        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(
            isA<CommandError>().having(
              (e) => e.message,
              'message',
              contains('Patch group "train-a" was not found'),
            ),
          ),
        );
      });

      test(
        'fails when patch group has no active releases for platform',
        () async {
          final draftOnly = makeRelease(
            id: 1,
            version: '1.0.0+1',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.draft,
              ),
            },
          );
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([draftOnly]));

          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(
              isA<CommandError>().having(
                (e) => e.message,
                'message',
                contains('has no active releases for Android'),
              ),
            ),
          );
        },
      );

      test(
        'builds and validates all active members before publishing any and '
        'stages artifacts against later build overwrites',
        () async {
          final r1 = makeRelease(
            id: 1,
            version: '1.0.0+1',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
          );
          final r2 = makeRelease(
            id: 2,
            version: '1.0.0+2',
            platforms: const {
              ReleasePlatform.ios: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
          );
          final draft = makeRelease(
            id: 3,
            version: '1.0.0+3',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.draft,
              ),
            },
          );
          when(() => argResults['platforms']).thenReturn(['android', 'ios']);
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2, draft]));

          final tempDir = Directory.systemTemp.createTempSync();
          addTearDown(() => tempDir.deleteSync(recursive: true));
          final sharedOutput = File(p.join(tempDir.path, 'out.vmcode'));

          final events = <String>[];
          final uploadedContents = <int, String>{};
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onBuild: (ver) async {
                      events.add('build:$ver:${type.cliName}');
                      return File('');
                    },
                    onCreateArtifacts: (releaseId) async {
                      sharedOutput.writeAsStringSync('bytes-for-$releaseId');
                      return {
                        Arch.arm64: PatchArtifactBundle(
                          arch: 'aarch64',
                          path: sharedOutput.path,
                          hash: 'hash-$releaseId',
                          size: sharedOutput.lengthSync(),
                        ),
                      };
                    },
                    onUpload: (releaseId, bundles) async {
                      events.add('upload:$releaseId:${type.cliName}');
                      uploadedContents[releaseId] = File(
                        bundles[Arch.arm64]!.path,
                      ).readAsStringSync();
                      return CreatePatchResponse(id: releaseId * 10, number: 1);
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final captured = <String>[];
          final exitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(
            events,
            equals([
              'build:1.0.0+1:android',
              'build:1.0.0+2:ios',
              'upload:1:android',
              'upload:2:ios',
            ]),
          );
          // Even though r2 overwrote sharedOutput, r1 uploaded its staged copy.
          expect(uploadedContents[1], equals('bytes-for-1'));
          expect(uploadedContents[2], equals('bytes-for-2'));

          final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
          final data = envelope['data'] as Map<String, dynamic>;
          expect(data['patch_group'], equals('train-a'));
          expect(data['patches'], hasLength(2));
        },
      );

      test(
        'publishes zero patches when a later member fails Phase 1',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          final r2 = makeRelease(id: 2, version: '2.0.0+1');
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2]));

          var uploadCount = 0;
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onBuild: (ver) async {
                      if (ver == '2.0.0+1') {
                        throw ArtifactBuildException('build broke');
                      }
                      return File('');
                    },
                    onUpload: (releaseId, _) async {
                      uploadCount++;
                      return CreatePatchResponse(id: releaseId, number: 1);
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(isA<CommandError>()),
          );
          expect(uploadCount, equals(0));
        },
      );

      test(
        'validates --release-version membership and patches only that member',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          final r2 = makeRelease(id: 2, version: '2.0.0+1');
          when(() => argResults['release-version']).thenReturn('2.0.0+1');
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2]));

          final builtVersions = <String?>[];
          final uploadedReleaseIds = <int>[];
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onBuild: (ver) async {
                      builtVersions.add(ver);
                      return File('');
                    },
                    onUpload: (releaseId, _) async {
                      uploadedReleaseIds.add(releaseId);
                      return CreatePatchResponse(id: releaseId, number: 1);
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          expect(builtVersions, equals(['2.0.0+1']));
          expect(uploadedReleaseIds, equals([2]));
        },
      );

      test(
        'fails before building when --release-version is not in patch group',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          when(() => argResults['release-version']).thenReturn('9.9.9+9');
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1]));

          var buildCount = 0;
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onBuild: (_) async {
                      buildCount++;
                      return File('');
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(
              isA<CommandError>().having(
                (e) => e.message,
                'message',
                contains(
                  'Release 9.9.9+9 is not a member of patch group "train-a"',
                ),
              ),
            ),
          );
          expect(buildCount, equals(0));
        },
      );

      test(
        '--dry-run validates all active members with zero uploads',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          final r2 = makeRelease(id: 2, version: '2.0.0+1');
          when(() => argResults['dry-run']).thenReturn(true);
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2]));

          var uploadCount = 0;
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onUpload: (releaseId, _) async {
                      uploadCount++;
                      return CreatePatchResponse(id: releaseId, number: 1);
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final captured = <String>[];
          final exitCode = await captureStdout(
            () => runScoped(
              () => runWithOverrides(command.run),
              values: {isJsonModeRef.overrideWith(() => true)},
            ),
            captured: captured,
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(uploadCount, equals(0));
          final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
          final data = envelope['data'] as Map<String, dynamic>;
          expect(data['dry_run'], isTrue);
          expect(data['patch_group'], equals('train-a'));
          expect(data['patches'], hasLength(2));
        },
      );

      test(
        'stages shared --split-debug-info symbol files in Phase 1 so later '
        'builds do not overwrite earlier releases before Phase 2 upload',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          final r2 = makeRelease(id: 2, version: '2.0.0+1');
          when(
            () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: appDisplayName,
              crashReportingEnabled: true,
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2]));

          final tempDir = Directory.systemTemp.createTempSync();
          addTearDown(() => tempDir.deleteSync(recursive: true));
          final sharedSymbols = File(
            p.join(tempDir.path, 'app.android-arm64.symbols'),
          );

          final uploadedSymbolContents = <int, String>{};
          command =
              PatchCommand(
                  resolvePatcher: (type) => makeGroupPatcher(
                    type,
                    onBuild: (ver) async {
                      sharedSymbols.writeAsStringSync('symbols-for-$ver');
                      return File('');
                    },
                    onDebugInfoFiles: (_) => {Arch.arm64: sharedSymbols},
                    onUploadSymbols: (patchId, debugInfoFiles) async {
                      expect(debugInfoFiles, isNotNull);
                      uploadedSymbolContents[patchId] =
                          debugInfoFiles![Arch.arm64]!.readAsStringSync();
                    },
                  ),
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          // Even though r2 overwrote sharedSymbols in Phase 1, r1 uploaded its
          // staged copy in Phase 2.
          expect(uploadedSymbolContents[10], equals('symbols-for-1.0.0+1'));
          expect(uploadedSymbolContents[20], equals('symbols-for-2.0.0+1'));
        },
      );

      test(
        'preserves each release Phase-1 buildTraceSummary in build history',
        () async {
          final r1 = makeRelease(id: 1, version: '1.0.0+1');
          final r2 = makeRelease(id: 2, version: '2.0.0+1');
          when(
            () => codePushClient.getPatchGroup(
              appId: appId,
              groupName: 'train-a',
            ),
          ).thenAnswer((_) async => makeGroup([r1, r2]));

          final summaries = ['trace-release-1', 'trace-release-2'];
          when(artifactBuilder.writeBuildTraceSummary).thenAnswer((_) {
            buildTraceSession.summary = BuildTraceSummary.fromEvents(
              const [],
              platform: summaries.removeAt(0),
            );
          });

          command =
              PatchCommand(
                  resolvePatcher: makeGroupPatcher,
                )
                ..testArgResults = argResults
                ..testRunner = usageRunner();

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          // writeBuildTraceSummary is called once per release in Phase 1, not
          // refreshed from the shared buildTraceSession in Phase 2.
          verify(artifactBuilder.writeBuildTraceSummary).called(2);
          final runs = verify(
            () => codePushClient.createBuildRun(
              appId: appId,
              request: captureAny(named: 'request'),
            ),
          ).captured.cast<CreateBuildRunRequest>();
          expect(runs, hasLength(2));
          expect(
            (runs[0].metadata!['build_trace_summary'] as Json)['platform'],
            equals('trace-release-1'),
          );
          expect(
            (runs[1].metadata!['build_trace_summary'] as Json)['platform'],
            equals('trace-release-2'),
          );
        },
      );
    });
  });

  group('sortByUpdatedAt', () {
    test('sorts versions correctly', () {
      expect(
        [
          _FakeRelease(updatedAt: DateTime(2025, 05, 15)),
          _FakeRelease(updatedAt: DateTime(2025, 04, 15)),
          _FakeRelease(updatedAt: DateTime(2021, 09, 25)),
          _FakeRelease(updatedAt: DateTime(2024)),
        ]..sortByUpdatedAt(),
        equals([
          _FakeRelease(updatedAt: DateTime(2021, 09, 25)),
          _FakeRelease(updatedAt: DateTime(2024)),
          _FakeRelease(updatedAt: DateTime(2025, 04, 15)),
          _FakeRelease(updatedAt: DateTime(2025, 05, 15)),
        ]),
      );
    });
  });

  test('PatchCommand accepts flutter build options without --', () {
    final results = PatchCommand().argParser.parse([
      'android',
      '--no-tree-shake-icons',
      '-D',
      'FOO=a,b',
      '-P',
      'key=value',
    ]);
    expect(results.forwardedArgs, [
      '--dart-define=FOO=a,b',
      '--android-project-arg=key=value',
      '--no-tree-shake-icons',
    ]);
  });
}

class _FixedAssetPatchPlanner extends AssetPatchPlanner {
  const _FixedAssetPatchPlanner(this._plan);

  final AssetPatchPlan _plan;

  @override
  AssetPatchPlan plan({
    required Map<String, Uint8List> releaseAssets,
    required Map<String, Uint8List> patchAssets,
    int maxBytes = defaultMaxAssetBytes,
    Iterable<String> ignorePatterns = const [],
  }) => _plan;
}

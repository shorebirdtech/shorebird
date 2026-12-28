import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/build_history.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/release/release.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_build_check.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

class _FakeReleaseManifest extends Fake implements ReleaseManifest {}

void main() {
  useTempWorkingDirectory();
  group(ReleaseCommand, () {
    const appId = 'test-app-id';
    const appDisplayName = 'Test App';
    const flutterRevision = '83305b5088e6fe327fb3334a73ff190828d85713';
    const flutterVersionString = '3.22.0';
    final flutterVersion = Version(3, 22, 0);
    const releaseVersion = '1.2.3+1';
    const postReleaseInstructions = 'Make a patch!';
    const artifactDisplayName = 'Amiga app';
    const shorebirdYaml = ShorebirdYaml(appId: appId);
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
      flutterVersion: flutterVersionString,
      displayName: '1.2.3+1',
      platforms: const {},
      createdAt: DateTime(2023),
      updatedAt: DateTime(2023),
    );

    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late Cache cache;
    late BuildHistory buildHistory;
    late CodePushClient codePushClient;
    late CodePushClientWrapper codePushClientWrapper;
    late Directory shorebirdRoot;
    late Directory projectRoot;
    late ShorebirdLogger logger;
    late Progress progress;
    late Releaser releaser;
    late ReleaseBuildCheck releaseBuildCheck;
    late File aab;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late NativePlatform testPlatform;

    late ReleaseCommand command;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          buildTraceSessionRef.overrideWith(
            () => BuildTraceSession(commandStartedAt: DateTime(2023)),
          ),
          cacheRef.overrideWith(() => cache),
          buildHistoryRef.overrideWith(() => buildHistory),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => testPlatform),
          releaseBuildCheckRef.overrideWith(() => releaseBuildCheck),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdTracerRef.overrideWith(ShorebirdTracer.new),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(FakeCreateBuildRunRequest());
      registerFallbackValue(Directory(''));
      registerFallbackValue(release);
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(ReleaseStatus.draft);
      registerFallbackValue(UpdateReleaseMetadata.forTest());
      registerFallbackValue(ReleaseType.android);
      registerFallbackValue(_FakeReleaseManifest());
      registerFallbackValue(<ReleaseArtifactSource>[]);
      registerFallbackValue(File(''));
      registerFallbackValue(SymbolsFormat.sbsymbols);
      registerFallbackValue(
        const ArtifactSigningRequest(mode: ReleaseSigningMode.unsigned),
      );
    });

    /// The host's operating system, with [environment] (no PATH, so no
    /// `flutter` on it, by default).
    NativePlatform hostPlatform({Map<String, String> environment = const {}}) =>
        TestNativePlatform(
          operatingSystem: platform.operatingSystem,
          operatingSystemVersion: 'test',
          environment: environment,
        );

    setUp(() {
      testPlatform = hostPlatform();
      argResults = MockArgResults();
      artifactBuilder = MockArtifactBuilder();
      when(
        () => artifactBuilder.prepareBuildTrace(
          platform: any(named: 'platform'),
        ),
      ).thenAnswer((_) async {});
      when(artifactBuilder.writeBuildTraceSummary).thenReturn(null);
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
      when(
        () => codePushClient.updateBuildRun(
          appId: any(named: 'appId'),
          runId: any(named: 'runId'),
          releaseId: any(named: 'releaseId'),
        ),
      ).thenAnswer((_) async {});
      releaseBuildCheck = MockReleaseBuildCheck();
      when(
        () => releaseBuildCheck.probe(
          releaseType: any(named: 'releaseType'),
          path: any(named: 'path'),
          version: any(named: 'version'),
        ),
      ).thenAnswer(
        (_) async => const ReleaseBuildProbe(dartCode: {'arm64-v8a': 'code'}),
      );
      when(() => releaseBuildCheck.check(any())).thenAnswer((_) async {});
      when(
        () => releaseBuildCheck.checkBuilt(
          releaseType: any(named: 'releaseType'),
          path: any(named: 'path'),
          appId: any(named: 'appId'),
        ),
      ).thenAnswer((_) async {});
      logger = MockShorebirdLogger();
      progress = MockProgress();
      releaser = MockReleaser();
      when(() => releaser.minimumFlutterVersion).thenReturn(Version(0, 0, 0));
      when(
        () => releaser.addsToActiveRelease(any()),
      ).thenAnswer((_) async => false);
      shorebirdRoot = Directory.systemTemp.createTempSync();
      projectRoot = Directory.systemTemp.createTempSync();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();

      when(() => argResults['dry-run']).thenReturn(false);
      when(() => argResults['platforms']).thenReturn(['android']);
      when(() => argResults['flutter-version']).thenReturn('latest');
      when(
        () => argResults[CommonArguments.patchSigningArg.name],
      ).thenReturn(true);
      when(() => argResults.wasParsed(any())).thenReturn(true);
      when(
        () => argResults.wasParsed(CommonArguments.publicKeyCmd.name),
      ).thenReturn(false);

      when(cache.updateAll).thenAnswer((_) async => {});

      when(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      ).thenAnswer((_) async => appMetadata);
      when(
        () => codePushClientWrapper.maybeGetRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
        ),
      ).thenAnswer((_) async => null);
      when(
        () => codePushClientWrapper.createRelease(
          appId: any(named: 'appId'),
          version: any(named: 'version'),
          flutterRevision: any(named: 'flutterRevision'),
          flutterVersion: any(named: 'flutterVersion'),
          platform: any(named: 'platform'),
        ),
      ).thenAnswer((_) async => release);
      when(
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          sources: any(named: 'sources'),
          signing: any(named: 'signing'),
          message: any(named: 'message'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => codePushClientWrapper.createReleaseSymbols(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          arch: any(named: 'arch'),
          format: any(named: 'format'),
          symbols: any(named: 'symbols'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => codePushClientWrapper.updateReleaseStatus(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          status: any(named: 'status'),
          metadata: any(named: 'metadata'),
          patchGroups: any(named: 'patchGroups'),
        ),
      ).thenAnswer((_) async {});

      when(() => logger.progress(any())).thenReturn(progress);

      when(() => releaser.artifactDisplayName).thenReturn(artifactDisplayName);
      when(() => releaser.assertPreconditions()).thenAnswer((_) async => {});
      when(() => releaser.assertArgsAreValid()).thenAnswer((_) async => {});
      when(
        () => releaser.buildReleaseArtifacts(),
      ).thenAnswer((_) async => File(''));
      when(
        () => releaser.getReleaseVersion(
          releaseArtifactRoot: any(named: 'releaseArtifactRoot'),
        ),
      ).thenAnswer((_) async => releaseVersion);
      aab = File(
        p.join(projectRoot.path, 'build', 'app', 'app-release.aab'),
      )..createSync(recursive: true);
      when(() => releaser.projectRoot).thenReturn(projectRoot);
      when(() => releaser.manifestNameSuffix).thenReturn(null);
      when(() => releaser.signing).thenReturn(
        const ArtifactSigningRequest(
          mode: ReleaseSigningMode.managed,
          keyId: 7,
        ),
      );
      when(
        () => releaser.releaseArtifactSources(),
      ).thenAnswer(
        (_) async => [
          ReleaseArtifactSource(
            path: aab.path,
            name: 'aab',
            arch: 'aab',
            platform: ReleasePlatform.android,
            canSideload: true,
          ),
        ],
      );
      when(
        () => releaser.supplementArtifactSource(),
      ).thenReturn(null);
      when(() => releaser.symbolIndexes).thenReturn(const {});
      when(
        () => releaser.postReleaseInstructions,
      ).thenReturn(postReleaseInstructions);
      when(() => releaser.releaseType).thenReturn(ReleaseType.android);
      when(() => releaser.useObfuscation).thenReturn(false);
      when(
        () => releaser.updatedReleaseMetadata(any()),
      ).thenAnswer((_) async => UpdateReleaseMetadata.forTest());

      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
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
      when(() => shorebirdEnv.shorebirdRoot).thenReturn(shorebirdRoot);
      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);
      when(() => shorebirdEnv.flutterRevision).thenReturn(flutterRevision);
      when(() => shorebirdEnv.usesShorebirdCodePushPackage).thenReturn(true);

      when(
        () => shorebirdFlutter.getVersionAndRevision(),
      ).thenAnswer((_) async => flutterRevision);
      when(
        () => shorebirdFlutter.getVersionForRevision(
          flutterRevision: any(named: 'flutterRevision'),
        ),
      ).thenAnswer((_) async => flutterVersionString);
      when(
        () => shorebirdFlutter.formatVersion(
          revision: any(named: 'revision'),
          version: any(named: 'version'),
        ),
      ).thenAnswer(
        (invocation) =>
            '${invocation.namedArguments[#version]} '
            '(${invocation.namedArguments[#revision]})',
      );
      when(
        () => shorebirdFlutter.installRevisionForBuild(
          revision: any(named: 'revision'),
          releaseType: any(named: 'releaseType'),
        ),
      ).thenAnswer((_) async => {});
      when(
        () => shorebirdFlutter.fetchRemoteRefs(),
      ).thenAnswer((_) async {});
      when(
        () => shorebirdFlutter.resolveFlutterVersion(any()),
      ).thenAnswer((_) async => flutterVersion);

      when(
        () => shorebirdValidator.validateFlavors(
          flavorArg: any(named: 'flavorArg'),
          releasePlatform: any(named: 'releasePlatform'),
        ),
      ).thenAnswer((_) async => {});

      command = ReleaseCommand(resolveReleaser: (_) => releaser)
        ..testArgResults = argResults
        ..testRunner = usageRunner();
    });

    test('has non-empty description', () {
      expect(command.description, isNotEmpty);
    });

    test('presents --no-upload as the advanced path, uploading by default', () {
      final option = command.argParser.options['upload']!;
      expect(option.defaultsTo, isTrue);
      expect(option.help, contains('Advanced'));
    });

    test('accepts a hidden --dd-max-bytes option with no default', () {
      final option = ReleaseCommand()
          .argParser
          .options[CommonArguments.ddMaxBytesArg.name]!;
      expect(option.hide, isTrue);
      expect(option.defaultsTo, isNull);
    });

    test('accepts a hidden --no-confirm and rejects --confirm', () {
      final parser = ReleaseCommand().argParser;
      expect(parser.options['no-confirm']!.hide, isTrue);
      expect(() => parser.parse(['--no-confirm']), returnsNormally);
      expect(
        () => parser.parse(['--confirm']),
        throwsA(isA<FormatException>()),
      );
    });

    group('getReleaser', () {
      test('maps the correct platform to the releaser', () async {
        expect(command.getReleaser(ReleaseType.aar), isA<AarReleaser>());
        expect(
          command.getReleaser(ReleaseType.android),
          isA<AndroidReleaser>(),
        );
        expect(command.getReleaser(ReleaseType.ios), isA<IosReleaser>());
        expect(
          command.getReleaser(ReleaseType.iosFramework),
          isA<IosFrameworkReleaser>(),
        );
        expect(command.getReleaser(ReleaseType.linux), isA<LinuxReleaser>());
        expect(command.getReleaser(ReleaseType.macos), isA<MacosReleaser>());
        expect(
          command.getReleaser(ReleaseType.windows),
          isA<WindowsReleaser>(),
        );
      });
    });

    group('when public key path is provided but no key exists', () {
      setUp(() {
        when(
          () => argResults[CommonArguments.publicKeyArg.name],
        ).thenReturn('/path/to/nonexistent/file');
      });

      test('throws a usage exception naming the flag', () async {
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--public-key-path: no file found at /path/to/nonexistent/file.',
            ),
          ),
        );

        verifyNever(
          () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
        );
      });
    });

    group('when --build-name is provided and existing release exists', () {
      final existingRelease = Release(
        id: 0,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersionString,
        displayName: '1.2.3+1',
        platforms: const {
          ReleasePlatform.android: ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        },
        createdAt: DateTime(2023),
        updatedAt: DateTime(2023),
      );
      setUp(() {
        when(
          () => argResults[CommonArguments.buildNameArg.name],
        ).thenReturn('1.2.3');
        when(
          () => argResults[CommonArguments.buildNumberArg.name],
        ).thenReturn('1');

        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: appId,
            releaseVersion: releaseVersion,
          ),
        ).thenAnswer((_) async => existingRelease);

        when(
          () => codePushClientWrapper.ensureReleaseIsNotActive(
            release: existingRelease,
            platform: ReleasePlatform.android,
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));
      });

      test('fails fast instead of building', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );
        verify(
          () => codePushClientWrapper.ensureReleaseIsNotActive(
            release: existingRelease,
            platform: ReleasePlatform.android,
          ),
        ).called(1);
        verifyNever(() => releaser.buildReleaseArtifacts());
      });

      group('when the build adds an architecture to the active release', () {
        setUp(() {
          // Windows builds one architecture per machine.
          final windowsRelease = Release(
            id: existingRelease.id,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersionString,
            displayName: '1.2.3+1',
            platforms: const {
              ReleasePlatform.windows: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );
          when(
            () => codePushClientWrapper.maybeGetRelease(
              appId: appId,
              releaseVersion: releaseVersion,
            ),
          ).thenAnswer((_) async => windowsRelease);
          when(() => releaser.releaseType).thenReturn(ReleaseType.windows);
          when(
            () => releaser.addsToActiveRelease(any()),
          ).thenAnswer((_) async => true);
          when(
            () => releaser.releaseArtifactSources(),
          ).thenAnswer(
            (_) async => [
              ReleaseArtifactSource(
                path: aab.path,
                name: 'Windows release (exe)',
                arch: 'win_archive_arm64',
                platform: ReleasePlatform.windows,
                canSideload: true,
              ),
            ],
          );
          when(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => null);
        });

        test("installs Flutter with the release type's artifacts", () async {
          await runWithOverrides(command.run);

          verify(
            () => shorebirdFlutter.installRevisionForBuild(
              revision: any(named: 'revision'),
              releaseType: ReleaseType.windows,
            ),
          ).called(1);
        });

        test('uploads to it without making it a draft', () async {
          when(() => argResults['patch-group']).thenReturn(['stable', 'beta']);
          final exitCode = await runWithOverrides(command.run);

          expect(exitCode, equals(ExitCode.success.code));
          verifyNever(
            () => codePushClientWrapper.ensureReleaseIsNotActive(
              release: any(named: 'release'),
              platform: any(named: 'platform'),
            ),
          );
          verifyNever(
            () => codePushClientWrapper.updateReleaseStatus(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              status: ReleaseStatus.draft,
            ),
          );
          // The releaser decided, before and after building, that it may
          // add to it.
          verify(() => releaser.addsToActiveRelease(any())).called(2);
          verifyNever(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          );
          verify(
            () => codePushClientWrapper.updateReleaseStatus(
              appId: appId,
              releaseId: existingRelease.id,
              platform: ReleasePlatform.windows,
              status: ReleaseStatus.active,
              metadata: any(named: 'metadata'),
              patchGroups: ['stable', 'beta'],
            ),
          ).called(1);
        });

        test('refuses a build the releaser says may not add to it', () async {
          when(
            () => releaser.addsToActiveRelease(any()),
          ).thenAnswer((_) async => false);
          when(
            () => codePushClientWrapper.ensureReleaseIsNotActive(
              release: any(named: 'release'),
              platform: ReleasePlatform.windows,
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));

          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithCode(ExitCode.software),
          );
          verifyNever(
            () => codePushClientWrapper.uploadReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              sources: any(named: 'sources'),
              signing: any(named: 'signing'),
            ),
          );
        });
      });
    });

    test('executes commands in order, completes successfully', () async {
      final exitCode = await runWithOverrides(command.run);
      expect(exitCode, equals(ExitCode.success.code));

      verifyInOrder([
        releaser.assertPreconditions,
        releaser.assertArgsAreValid,
        () => shorebirdValidator.validateFlavors(
          flavorArg: null,
          releasePlatform: ReleasePlatform.android,
        ),
        () => codePushClientWrapper.getApp(appId: appId),
        () => releaser.crashReportingEnabled = false,
        () => logger.info(
          'Building $artifactDisplayName with Flutter $flutterRevision',
        ),
        () => releaser.buildReleaseArtifacts(),
        () => releaser.getReleaseVersion(
          releaseArtifactRoot: any(named: 'releaseArtifactRoot'),
        ),
        () => releaser.releaseArtifactSources(),
        () => releaseBuildCheck.checkBuilt(
          releaseType: ReleaseType.android,
          path: aab.path,
          appId: appId,
        ),
        () => codePushClientWrapper.createRelease(
          appId: appId,
          version: releaseVersion,
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersionString,
          platform: ReleasePlatform.android,
        ),
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: appId,
          releaseId: release.id,
          sources: [
            ReleaseArtifactSource(
              path: aab.path,
              name: 'aab',
              arch: 'aab',
              platform: ReleasePlatform.android,
              canSideload: true,
            ),
          ],
          signing: const ArtifactSigningRequest(
            mode: ReleaseSigningMode.managed,
            keyId: 7,
          ),
        ),
        () => codePushClientWrapper.updateReleaseStatus(
          appId: appId,
          releaseId: release.id,
          platform: ReleasePlatform.android,
          status: ReleaseStatus.active,
          metadata: any(named: 'metadata'),
        ),
        () => logger.success('''

✅ Published Release ${release.version}!'''),
        () => logger.info(postReleaseInstructions),
        () => logger.info(
          '''To create a patch for this release, run ${lightCyan.wrap('shorebird patch --platforms=android --release-version=${release.version}')}''',
        ),
        // Recorded once, at the end, with the release it made.
        () => codePushClient.createBuildRun(
          appId: appId,
          request: any(
            named: 'request',
            that: isA<CreateBuildRunRequest>()
                .having((r) => r.releaseId, 'releaseId', release.id)
                .having((r) => r.outcome, 'outcome', BuildRunOutcome.succeeded),
          ),
        ),
      ]);
      // Plain release neither hashes the build nor links a run.
      verifyNever(
        () => releaseBuildCheck.probe(
          releaseType: any(named: 'releaseType'),
          path: any(named: 'path'),
          version: any(named: 'version'),
        ),
      );
      verifyNever(() => releaseBuildCheck.check(any()));
      verifyNever(
        () => codePushClient.updateBuildRun(
          appId: any(named: 'appId'),
          runId: any(named: 'runId'),
          releaseId: any(named: 'releaseId'),
        ),
      );
      verifyNever(
        () => codePushClientWrapper.createReleaseSymbols(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          arch: any(named: 'arch'),
          format: any(named: 'format'),
          symbols: any(named: 'symbols'),
        ),
      );
      // Nothing is written under build/shorebird/.
      expect(
        Directory(p.join(projectRoot.path, 'build', 'shorebird')).existsSync(),
        isFalse,
      );
    });

    group('when releasing more than one platform', () {
      late Releaser iosReleaser;

      setUp(() {
        iosReleaser = MockReleaser();
        when(() => iosReleaser.releaseType).thenReturn(ReleaseType.ios);
        when(
          () => iosReleaser.minimumFlutterVersion,
        ).thenReturn(Version(0, 0, 0));
        when(() => iosReleaser.useObfuscation).thenReturn(false);
        when(iosReleaser.assertPreconditions).thenAnswer((_) async {});
        when(iosReleaser.assertArgsAreValid).thenAnswer((_) async {});
        when(() => argResults['platforms']).thenReturn(['android', 'ios']);
        command =
            ReleaseCommand(
                resolveReleaser: (type) =>
                    type == ReleaseType.ios ? iosReleaser : releaser,
              )
              ..testArgResults = argResults
              ..testRunner = usageRunner();
      });

      void verifyNothingBuiltOrPublished() {
        verify(releaser.assertPreconditions).called(1);
        verifyNever(releaser.buildReleaseArtifacts);
        verifyNever(iosReleaser.buildReleaseArtifacts);
        verifyNever(
          () => codePushClientWrapper.createRelease(
            appId: any(named: 'appId'),
            version: any(named: 'version'),
            flutterRevision: any(named: 'flutterRevision'),
            flutterVersion: any(named: 'flutterVersion'),
            platform: any(named: 'platform'),
          ),
        );
      }

      test('builds none when a later one fails its preconditions', () async {
        when(
          iosReleaser.assertPreconditions,
        ).thenThrow(ProcessExit(ExitCode.unavailable.code));

        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.unavailable),
        );

        verifyNothingBuiltOrPublished();
        verify(
          () => logger.info(
            'Stopped while checking ios. Nothing was built or published.',
          ),
        ).called(1);
      });

      test('builds none when a later one rejects its arguments', () async {
        when(
          iosReleaser.assertArgsAreValid,
        ).thenThrow(ProcessExit(ExitCode.usage.code));

        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.usage),
        );

        verifyNothingBuiltOrPublished();
      });

      test('builds none when a later one fails flavor validation', () async {
        when(
          () => shorebirdValidator.validateFlavors(
            flavorArg: any(named: 'flavorArg'),
            releasePlatform: ReleasePlatform.ios,
          ),
        ).thenThrow(ValidationFailedException());

        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.config),
        );

        verifyNothingBuiltOrPublished();
      });

      test('checks each once, before building the first', () async {
        when(
          releaser.buildReleaseArtifacts,
        ).thenThrow(ProcessExit(ExitCode.software.code));

        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        Future<void> validateFlavors(ReleasePlatform platform) =>
            shorebirdValidator.validateFlavors(
              flavorArg: any(named: 'flavorArg'),
              releasePlatform: platform,
            );
        verifyInOrder([
          releaser.assertPreconditions,
          releaser.assertArgsAreValid,
          () => validateFlavors(ReleasePlatform.android),
          iosReleaser.assertPreconditions,
          iosReleaser.assertArgsAreValid,
          () => validateFlavors(ReleasePlatform.ios),
          releaser.buildReleaseArtifacts,
        ]);
        // verifyInOrder consumed the one call each got.
        verifyNever(releaser.assertPreconditions);
        verifyNever(releaser.assertArgsAreValid);
        verifyNever(() => validateFlavors(ReleasePlatform.android));
        verifyNever(iosReleaser.assertPreconditions);
        verifyNever(iosReleaser.assertArgsAreValid);
        verifyNever(() => validateFlavors(ReleasePlatform.ios));
      });
    });

    group('when crash reporting is enabled on the app', () {
      setUp(() {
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
      });

      test('enables symbol extraction and uploads symbol artifacts', () async {
        final index = File(
          p.join(Directory.systemTemp.createTempSync().path, 'a.sbsymbols'),
        )..createSync(recursive: true);
        when(() => releaser.symbolIndexes).thenReturn({Arch.arm64: index});

        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verifyInOrder([
          () => codePushClientWrapper.getApp(appId: appId),
          () => releaser.crashReportingEnabled = true,
          () => releaser.keepsSymbolIndexes = false,
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            sources: any(named: 'sources'),
            signing: any(named: 'signing'),
          ),
          () => codePushClientWrapper.createReleaseSymbols(
            appId: appId,
            releaseId: release.id,
            platform: ReleasePlatform.android,
            arch: 'aarch64',
            format: SymbolsFormat.sbsymbols,
            symbols: any(
              named: 'symbols',
              that: isA<File>().having((f) => f.path, 'path', index.path),
            ),
          ),
          releaser.deleteTempSplitDebugInfoDirectory,
        ]);
      });

      test('uploads the supplement after the artifacts', () async {
        final supplement = Directory(
          p.join(projectRoot.path, 'build', 'shorebird', 'supplement'),
        )..createSync(recursive: true);
        when(
          () => releaser.supplementArtifactSource(),
        ).thenReturn(
          ReleaseArtifactSource(
            path: supplement.path,
            packaging: ReleaseArtifactPackaging.zip,
            zipName: 'android_supplement',
            name: 'supplement',
            arch: 'android_supplement',
            platform: ReleasePlatform.android,
            canSideload: false,
          ),
        );

        await runWithOverrides(command.run);

        verifyInOrder([
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            sources: any(
              named: 'sources',
              that: isA<List<ReleaseArtifactSource>>().having(
                (sources) => sources.map((u) => u.arch),
                'archs',
                ['aab'],
              ),
            ),
            signing: any(named: 'signing'),
          ),
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            sources: any(
              named: 'sources',
              that: isA<List<ReleaseArtifactSource>>().having(
                (sources) => sources.map((u) => u.arch),
                'archs',
                ['android_supplement'],
              ),
            ),
            signing: any(named: 'signing'),
            message: 'Uploading supplement artifacts',
          ),
        ]);
      });
    });

    group('when the release version has no version name', () {
      setUp(() {
        when(
          () => releaser.getReleaseVersion(
            releaseArtifactRoot: any(named: 'releaseArtifactRoot'),
          ),
        ).thenAnswer((_) async => ' +4280');
      });

      test('warns and still releases', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => logger.warn(
            any(that: contains('" +4280" has a build number but no version')),
          ),
        ).called(1);
      });
    });

    test('does not warn about the version name when it has one', () async {
      await runWithOverrides(command.run);
      verifyNever(() => logger.warn(any(that: contains('no version name'))));
    });

    group("when the app's enterprise requires patch signing", () {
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

      test('refuses --no-patch-signing before building', () async {
        when(
          () => argResults[CommonArguments.patchSigningArg.name],
        ).thenReturn(false);
        for (final arg in [
          CommonArguments.publicKeyArg.name,
          CommonArguments.publicKeyCmd.name,
        ]) {
          when(() => argResults.wasParsed(arg)).thenReturn(false);
        }

        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message:
                "Acme Corp requires patch signing, so a release can't be "
                'built without it.',
            hint: 'Release again without --no-patch-signing.',
            exitCode: ExitCode.noPerm,
          ),
        );
        verifyNever(
          () => shorebirdFlutter.installRevisionForBuild(
            revision: any(named: 'revision'),
            releaseType: any(named: 'releaseType'),
          ),
        );
        verifyNever(() => releaser.buildReleaseArtifacts());
      });

      test('releases when patches are signed', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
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

      test('records the run once, when it ends, with the release it made, '
          'and never links it', () async {
        await runWithOverrides(command.run);

        final run = sentRun();
        expect(run.runId, equals('run-id'));
        expect(run.command, equals(BuildRunCommand.release));
        expect(run.platform, equals(ReleasePlatform.android));
        expect(run.outcome, equals(BuildRunOutcome.succeeded));
        expect(run.reason, isNull);
        expect(run.releaseId, equals(release.id));
        expect(run.patchId, isNull);
        expect(run.dryRun, isFalse);
        verifyNever(
          () => codePushClient.updateBuildRun(
            appId: any(named: 'appId'),
            runId: any(named: 'runId'),
            releaseId: any(named: 'releaseId'),
          ),
        );
      });

      test('records that the build check passed in the run only', () async {
        await runWithOverrides(command.run);

        expect(
          sentRun().metadata,
          equals({
            ...UpdateReleaseMetadata.forTest().toJson(),
            'build_check': {'result': 'passed'},
          }),
        );
        // The release's own metadata doesn't carry it.
        verify(
          () => codePushClientWrapper.updateReleaseStatus(
            appId: appId,
            releaseId: release.id,
            platform: ReleasePlatform.android,
            status: ReleaseStatus.active,
            metadata: UpdateReleaseMetadata.forTest().toJson(),
          ),
        ).called(1);
      });

      group('when the build check finds a problem', () {
        void checkThrows(Object error) => when(
          () => releaseBuildCheck.checkBuilt(
            releaseType: any(named: 'releaseType'),
            path: any(named: 'path'),
            appId: any(named: 'appId'),
          ),
        ).thenThrow(error);

        Future<void> expectRefused({
          required String message,
          required Object hint,
          required String check,
        }) async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<CommandError>()
                  .having((e) => e.message, 'message', message)
                  .having((e) => e.hint, 'hint', hint)
                  .having((e) => e.exitCode, 'exitCode', ExitCode.data.code),
            ),
          );
          final run = sentRun();
          expect(run.outcome, equals(BuildRunOutcome.failed));
          expect(run.releaseId, isNull);
          expect(
            run.metadata?['build_check'],
            equals({'result': 'failed', 'check': check}),
          );
          verifyNever(
            () => codePushClientWrapper.createRelease(
              appId: any(named: 'appId'),
              version: any(named: 'version'),
              flutterRevision: any(named: 'flutterRevision'),
              flutterVersion: any(named: 'flutterVersion'),
              platform: any(named: 'platform'),
            ),
          );
        }

        test('publishes nothing built without Shorebird', () async {
          checkThrows(
            const ReleaseBuildCheckException(
              ReleaseBuildCheckKind.engine,
              'app.aab was built without Shorebird.',
            ),
          );
          await expectRefused(
            message: 'app.aab was built without Shorebird.',
            hint: contains('Run `flutter clean`'),
            check: 'engine',
          );
        });

        test("publishes no other app's build", () async {
          checkThrows(
            const ReleaseBuildCheckException(
              ReleaseBuildCheckKind.appId,
              'app.aab is a build of another app.',
              builtAppId: 'other-app',
            ),
          );
          await expectRefused(
            message: 'app.aab is a build of another app.',
            hint: contains('Check the app_id in shorebird.yaml'),
            check: 'app_id',
          );
        });

        test("names the flavor of another flavor's build", () async {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: appId,
              flavors: {'dev': appId, 'prod': 'prod-app'},
            ),
          );
          checkThrows(
            const ReleaseBuildCheckException(
              ReleaseBuildCheckKind.appId,
              'app.aab is a build of another app.',
              builtAppId: 'prod-app',
            ),
          );
          await expectRefused(
            message: 'app.aab is a build of another app.',
            hint: contains('add `--flavor prod`'),
            check: 'app_id',
          );
        });

        for (final platform in [
          ReleaseType.ios,
          ReleaseType.linux,
        ]) {
          test('says what can set a flavor for ${platform.cliName}', () async {
            when(() => releaser.releaseType).thenReturn(platform);
            when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
              const ShorebirdYaml(appId: appId, flavors: {'prod': 'prod-app'}),
            );
            checkThrows(
              const ReleaseBuildCheckException(
                ReleaseBuildCheckKind.appId,
                'It is a build of another app.',
                builtAppId: 'prod-app',
              ),
            );
            final ios = platform == ReleaseType.ios;
            await expectRefused(
              message: 'It is a build of another app.',
              hint: allOf(
                contains('a FLAVOR environment variable'),
                ios ? contains('in Xcode') : isNot(contains('in Xcode')),
                ios ? contains('--flavor') : isNot(contains('--flavor')),
              ),
              check: 'app_id',
            );
          });
        }

        for (final (option, value) in [('dry-run', true), ('upload', false)]) {
          test('refuses it with $option $value', () async {
            when(() => argResults[option]).thenReturn(value);
            checkThrows(
              const ReleaseBuildCheckException(
                ReleaseBuildCheckKind.engine,
                'app.aab was built without Shorebird.',
              ),
            );
            await expectRefused(
              message: 'app.aab was built without Shorebird.',
              hint: contains('Run `flutter clean`'),
              check: 'engine',
            );
          });
        }

        for (final (name, error) in [
          (
            'cannot be read',
            const ReleaseBuildCheckException(
              ReleaseBuildCheckKind.unreadable,
              'Could not read app.aab.',
            ),
          ),
          ('makes the check fail some other way', StateError('bad')),
        ]) {
          test('only warns about a build that $name', () async {
            checkThrows(error);

            expect(
              await runWithOverrides(command.run),
              equals(ExitCode.success.code),
            );

            expect(
              sentRun().metadata?['build_check'],
              equals({'result': 'warned', 'check': 'unreadable'}),
            );
            verify(
              () => logger.warn(
                any(that: contains("it doesn't stop the release")),
              ),
            ).called(1);
          });
        }
      });

      test('publishes a build whose record could not be sent', () async {
        when(
          () => codePushClient.createBuildRun(
            appId: any(named: 'appId'),
            request: any(named: 'request'),
          ),
        ).thenThrow(Exception('offline'));

        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
      });

      test('records the build of --no-upload when it ends, with no '
          'release', () async {
        when(() => argResults['upload']).thenReturn(false);

        await runWithOverrides(command.run);

        final run = sentRun();
        expect(run.outcome, equals(BuildRunOutcome.succeeded));
        expect(run.releaseId, isNull);
        expect(
          run.metadata,
          equals({
            ...UpdateReleaseMetadata.forTest().toJson(),
            'build_check': {'result': 'passed'},
          }),
        );
      });

      test('records a dry run that found no issues', () async {
        when(() => argResults['dry-run']).thenReturn(true);

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.success),
        );

        final run = sentRun();
        expect(run.outcome, equals(BuildRunOutcome.succeeded));
        expect(run.dryRun, isTrue);
        expect(run.releaseId, isNull);
        expect(run.metadata, isNotNull);
      });

      test('records a failed build', () async {
        when(
          () => releaser.buildReleaseArtifacts(),
        ).thenThrow(Exception('xcode'));

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        final run = sentRun();
        expect(run.outcome, equals(BuildRunOutcome.failed));
        expect(run.reason, equals(BuildRunFailureReason.buildFailed));
      });

      test('records a failed upload, with its release', () async {
        when(
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            sources: any(named: 'sources'),
            signing: any(named: 'signing'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));

        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.software),
        );

        final run = sentRun();
        expect(run.outcome, equals(BuildRunOutcome.failed));
        expect(run.reason, equals(BuildRunFailureReason.uploadFailed));
        expect(run.releaseId, equals(release.id));
        expect(
          run.metadata?['build_check'],
          equals({'result': 'passed'}),
        );
      });

      test('records nothing before the app is confirmed', () async {
        when(
          () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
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

    group('when build fails', () {
      setUp(() {
        when(
          () => releaser.buildReleaseArtifacts(),
        ).thenThrow(Exception('oops'));
      });

      test('exits with an error saying the build failed', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: 'Failed to build release artifacts: Exception: oops',
            exitCode: ExitCode.software,
          ),
        );
      });

      test('passes on an exit that was already reported', () async {
        final exit = ProcessExit(ExitCode.unavailable.code);
        when(() => releaser.buildReleaseArtifacts()).thenThrow(exit);

        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(same(exit)),
        );
      });

      group('when failure is an ArtifactBuildException', () {
        late ArtifactBuildException exception;

        setUp(() {
          exception = MockArtifactBuildException();
          when(() => exception.message).thenReturn('oops');
          when(() => releaser.buildReleaseArtifacts()).thenThrow(exception);
        });

        group('when a fix recommendation is provided', () {
          setUp(() {
            when(() => exception.fixRecommendation).thenReturn('fix it');
          });

          test('exits with the fix recommendation as the hint', () async {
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
      });
    });

    group('--json', () {
      Future<T> runJson<T>(Future<T> Function() body) => runScoped(
        body,
        values: {isJsonModeRef.overrideWith(() => true)},
      );

      setUp(() {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => release);
      });

      // The release is already published by the time the refresh runs, so a
      // failure there must not turn a successful run into a failed one --
      // and getRelease, which this used to call, exits the process with a
      // message about publishing patches.
      test(
        'falls back to the release in hand when the refetch fails',
        () async {
          var calls = 0;
          when(
            () => codePushClientWrapper.maybeGetRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).thenAnswer((_) async {
            // ensureVersionIsReleasable and getOrCreateRelease each look the
            // version up before the build; the refresh is the one after it.
            if (++calls <= 2) return release;
            throw ProcessExit(ExitCode.software.code);
          });

          final (:exitCode, :json) = await captureJson(
            () => runJson(() => runWithOverrides(command.run)),
          );

          expect(exitCode, equals(ExitCode.success.code));
          expect(json['status'], equals('success'));
          expect(
            (json['data'] as Map<String, dynamic>)['releases'],
            equals([release.toJson()]),
          );
        },
      );

      test('emits the published release, re-fetched after finalize', () async {
        final finalized = Release(
          id: release.id,
          appId: release.appId,
          version: release.version,
          flutterRevision: release.flutterRevision,
          displayName: release.displayName,
          platforms: const {
            ReleasePlatform.android: ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          },
          createdAt: release.createdAt,
          updatedAt: release.updatedAt,
        );
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => finalized);

        final (:exitCode, :json) = await captureJson(
          () => runJson(() => runWithOverrides(command.run)),
        );

        expect(exitCode, equals(ExitCode.success.code));
        expect(json['status'], equals('success'));
        expect(
          json['data'],
          equals({
            'app_id': appId,
            'platforms': ['android'],
            'releases': [finalized.toJson()],
          }),
        );
      });

      test('emits nothing but the envelope on stdout', () async {
        // Human progress lines are still logged; the runner routes them to
        // stderr in JSON mode. Here the logger is a mock, so the check is
        // that the command itself writes only the envelope.
        await captureJson(
          () => runJson(() => runWithOverrides(command.run)),
        );
      });

      group('with --dry-run', () {
        setUp(() {
          when(() => argResults['dry-run']).thenReturn(true);
        });

        test('emits what would have been released', () async {
          final captured = <String>[];
          await expectLater(
            captureStdout(
              () => runJson(() => runWithOverrides(command.run)),
              captured: captured,
            ),
            exitsWithCode(ExitCode.success),
          );

          expect(captured, hasLength(1));
          final envelope = jsonDecode(captured.single) as Map<String, dynamic>;
          expect(envelope['status'], equals('success'));
          expect(
            envelope['data'],
            equals({
              'dry_run': true,
              'app_id': appId,
              'platform': 'android',
              'release_version': release.version,
              'flutter_revision': flutterRevision,
            }),
          );
          verifyNever(() => logger.info('No issues detected.'));
        });
      });
    });

    group('with --no-upload', () {
      File manifestAt(String name) =>
          File(p.join(projectRoot.path, 'build', 'shorebird', name));

      setUp(() {
        when(() => argResults['upload']).thenReturn(false);
      });

      test('rejects patch groups without publishing', () async {
        when(() => argResults['patch-group']).thenReturn(['stable']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (error) => error.message,
              'message',
              contains('--patch-group requires publishing'),
            ),
          ),
        );
      });

      test('rejects blank and excess patch groups', () async {
        when(() => argResults['patch-group']).thenReturn(['  ']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (error) => error.message,
              'message',
              contains('--patch-group cannot be empty'),
            ),
          ),
        );

        when(
          () => argResults['patch-group'],
        ).thenReturn(List.generate(11, (index) => 'group-$index'));
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (error) => error.message,
              'message',
              contains('at most 10 groups'),
            ),
          ),
        );
      });

      test('writes the manifest instead of publishing', () async {
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );

        verifyNever(
          () => codePushClientWrapper.createRelease(
            appId: any(named: 'appId'),
            version: any(named: 'version'),
            flutterRevision: any(named: 'flutterRevision'),
            flutterVersion: any(named: 'flutterVersion'),
            platform: any(named: 'platform'),
          ),
        );
        verifyNever(
          () => codePushClientWrapper.updateReleaseStatus(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            status: any(named: 'status'),
            metadata: any(named: 'metadata'),
          ),
        );
        verifyNever(
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            sources: any(named: 'sources'),
            signing: any(named: 'signing'),
          ),
        );
        verifyNever(() => releaseBuildCheck.check(any()));

        final manifestFile = manifestAt('release-android.json');
        final manifest = ReleaseManifest.read(manifestFile);
        expect(manifest.appId, equals(appId));
        expect(manifest.flavor, isNull);
        expect(manifest.releaseType, equals(ReleaseType.android));
        expect(manifest.releaseVersion, equals(releaseVersion));
        expect(manifest.flutterRevision, equals(flutterRevision));
        expect(manifest.flutterVersion, equals(flutterVersionString));
        expect(
          manifest.metadata,
          equals(UpdateReleaseMetadata.forTest().toJson()),
        );
        expect(manifest.artifacts.single.path, equals(aab.path));
        expect(manifest.dartCode, equals({'arm64-v8a': 'code'}));
        expect(
          manifest.signing,
          equals(
            const ArtifactSigningRequest(
              mode: ReleaseSigningMode.managed,
              keyId: 7,
            ),
          ),
        );
        // The build is in the app's build history, not yet linked to a
        // release.
        expect(manifest.buildRunId, equals(1));
        verifyNever(
          () => codePushClient.updateBuildRun(
            appId: any(named: 'appId'),
            runId: any(named: 'runId'),
            releaseId: any(named: 'releaseId'),
          ),
        );

        final manifestPath = p.relative(manifestFile.path);
        final publish = 'shorebird release --upload-from $manifestPath';
        verifyInOrder([
          () => logger.success(
            '''

✅ Built release $releaseVersion (Android). It has not been published to Shorebird yet.''',
          ),
          () => logger.info(
            'To sign it first, sign or replace this file and put it back at '
            'the same path:',
          ),
          () => logger.info('  ${lightCyan.wrap(p.relative(aab.path))}'),
          () =>
              logger.info('Then, in this project directory, publish it with:'),
          () => logger.info(
            '  ${lightCyan.wrap(publish)}',
          ),
          () => logger.info(
            'To publish it on another machine, build with --export-dir <dir> '
            'too: it copies the build and its manifest into <dir>, which can '
            'be moved and published from anywhere.',
          ),
          () => logger.info(
            '$manifestPath lists every file it publishes. Publish it before '
            'building again: another build replaces the files it lists. '
            'Patches can be made once it is published.',
          ),
        ]);
        // Printed once it is published.
        verifyNever(() => logger.info(postReleaseInstructions));
        verify(artifactBuilder.writeBuildTraceSummary).called(1);
      });

      group('with --export-dir', () {
        late Directory export;

        setUp(() {
          export = Directory(p.join(projectRoot.path, 'export'));
          when(
            () => argResults.option('export-dir'),
          ).thenReturn(export.path);
        });

        test('copies the build and its manifest into the directory', () async {
          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );

          final exported = ReleaseManifest.read(
            ReleaseManifest.find(export.path),
          );
          expect(exported.root, equals('.'));
          expect(exported.baseDirectory.path, equals(export.absolute.path));
          expect(
            File(exported.filesToSign.single).readAsBytesSync(),
            equals(aab.readAsBytesSync()),
          );
          // The project's manifest is written too.
          expect(manifestAt('release-android.json').existsSync(), isTrue);
          verify(
            () => logger.success(
              any(that: contains('exported it to ${p.relative(export.path)}')),
            ),
          ).called(1);
          verify(
            () => logger.info(
              any(
                that: contains(
                  'shorebird release --upload-from ${p.relative(export.path)}',
                ),
              ),
            ),
          ).called(1);
          verifyNever(
            () => logger.info(any(that: contains('build with --export-dir'))),
          );
        });

        test('refuses a directory that is not empty', () async {
          File(p.join(export.path, 'old.txt')).createSync(recursive: true);
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                contains('is not empty'),
              ),
            ),
          );
          verifyNever(() => releaser.buildReleaseArtifacts());
        });

        test('takes an empty directory', () async {
          export.createSync(recursive: true);
          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );
        });

        test('refuses several platforms', () async {
          when(() => argResults['platforms']).thenReturn(['android', 'ios']);
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                contains('--export-dir exports one platform at a time'),
              ),
            ),
          );
          verifyNever(() => releaser.buildReleaseArtifacts());
        });

        test('empties the directory again when the export fails', () async {
          when(() => releaser.releaseArtifactSources()).thenAnswer(
            (_) async => [
              ReleaseArtifactSource(
                path: aab.path,
                name: 'aab',
                arch: 'aab',
                platform: ReleasePlatform.android,
                canSideload: true,
              ),
              ReleaseArtifactSource(
                path: p.join(projectRoot.path, 'build', 'missing.txt'),
                name: 'missing',
                arch: 'missing',
                platform: ReleasePlatform.android,
                canSideload: false,
              ),
            ],
          );
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<CommandError>().having(
                (e) => e.message,
                'message',
                startsWith('Could not export the build to ${export.path}'),
              ),
            ),
          );
          expect(export.listSync(), isEmpty);
        });

        test('refuses it without --no-upload', () async {
          when(() => argResults['upload']).thenReturn(true);
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                contains('--export-dir needs --no-upload'),
              ),
            ),
          );
          verifyNever(() => releaser.buildReleaseArtifacts());
        });
      });

      test('keeps the symbol indexes in the build', () async {
        await runWithOverrides(command.run);
        verify(() => releaser.keepsSymbolIndexes = true).called(1);
      });

      test(
        'records the target, and names the manifest after the release type',
        () async {
          when(() => argResults['target']).thenReturn('lib/main_dev.dart');
          when(() => releaser.releaseType).thenReturn(ReleaseType.aar);
          await runWithOverrides(command.run);
          final manifest = ReleaseManifest.read(manifestAt('release-aar.json'));
          expect(manifest.target, equals('lib/main_dev.dart'));
          expect(manifest.releaseType, equals(ReleaseType.aar));
        },
      );

      group('quotes the printed path when it needs it', () {
        late String path;

        Future<void> runOn(String operatingSystem) {
          testPlatform = TestNativePlatform(
            operatingSystem: operatingSystem,
            operatingSystemVersion: 'test',
            environment: {},
          );
          return runWithOverrides(command.run);
        }

        setUp(() {
          final spaced = Directory(p.join(projectRoot.path, "Bob's App"))
            ..createSync();
          when(() => releaser.projectRoot).thenReturn(spaced);
          path = p.relative(
            p.join(spaced.path, 'build', 'shorebird', 'release-android.json'),
          );
        });

        test('in single quotes on macOS and Linux', () async {
          await runOn(NativePlatform.linux);
          final quoted = "'${path.replaceAll("'", r"'\''")}'";
          verify(
            () => logger.info(
              any(that: contains('shorebird release --upload-from $quoted')),
            ),
          ).called(1);
        });

        test('in double quotes on Windows', () async {
          await runOn(NativePlatform.windows);
          verify(
            () => logger.info(
              any(that: contains('shorebird release --upload-from "$path"')),
            ),
          ).called(1);
        });

        // The tests run on a posix host, where paths have `/` separators,
        // so a Windows path with `\` is quoted directly.
        group('a Windows path', () {
          String quoteOnWindows(String path) => runScoped(
            () => ReleaseCommand.shellQuote(path),
            values: {
              platformRef.overrideWith(
                () => TestNativePlatform(
                  operatingSystem: NativePlatform.windows,
                  operatingSystemVersion: 'test',
                  environment: {},
                ),
              ),
            },
          );

          test('is left alone when it needs no quotes', () {
            expect(
              quoteOnWindows(r'build\shorebird\release-android.json'),
              equals(r'build\shorebird\release-android.json'),
            );
            expect(
              quoteOnWindows(r'C:\app\build\shorebird\release-android.json'),
              equals(r'C:\app\build\shorebird\release-android.json'),
            );
          });

          test('is quoted when it has a space', () {
            expect(
              quoteOnWindows(r'My App\build\shorebird\release-android.json'),
              equals(r'"My App\build\shorebird\release-android.json"'),
            );
          });
        });
      });

      test('lists the symbol indexes where the build left them, with their '
          'hashes', () async {
        final index =
            File(
                p.join(
                  projectRoot.path,
                  'build',
                  'shorebird',
                  'symbols',
                  'app.android-arm64.sbsymbols',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync('index');
        when(() => releaser.symbolIndexes).thenReturn({Arch.arm64: index});
        await runWithOverrides(command.run);
        final manifest = ReleaseManifest.read(
          manifestAt('release-android.json'),
        );
        expect(manifest.symbols.single.arch, equals('aarch64'));
        expect(manifest.symbols.single.path, equals(index.path));
        expect(
          manifest.symbols.single.sha256,
          equals(await ReleaseManifest.sha256OfFile(index)),
        );
        expect(index.existsSync(), isTrue);
        verify(releaser.deleteTempSplitDebugInfoDirectory).called(1);
      });

      test(
        'copies a symbol index from a --split-debug-info outside the '
        'project into build/shorebird/symbols, so it can be published',
        () async {
          final outside = Directory.systemTemp.createTempSync();
          final index = File(
            p.join(outside.path, 'app.android-arm64.sbsymbols'),
          )..writeAsStringSync('index');
          when(() => releaser.symbolIndexes).thenReturn({Arch.arm64: index});

          await runWithOverrides(command.run);

          final manifest = ReleaseManifest.read(
            manifestAt('release-android.json'),
          );
          final kept = File(
            p.join(
              projectRoot.path,
              'build',
              'shorebird',
              'symbols',
              'app.android-arm64.sbsymbols',
            ),
          );
          expect(manifest.symbols.single.path, equals(kept.path));
          expect(kept.readAsStringSync(), equals('index'));
          expect(
            manifest.symbols.single.sha256,
            equals(await ReleaseManifest.sha256OfFile(kept)),
          );
        },
      );

      group('when an earlier build left a manifest', () {
        late File earlier;

        setUp(() {
          earlier = manifestAt('release-android.dev.json');
          ReleaseManifest(
            file: earlier,
            appId: appId,
            flavor: 'dev',
            releaseType: ReleaseType.android,
            releaseVersion: releaseVersion,
            flutterRevision: flutterRevision,
            shorebirdVersion: '1.0.0',
            metadata: const {},
            artifacts: [
              ReleaseArtifactSource(
                path: aab.path,
                name: 'aab',
                arch: 'aab',
                platform: ReleasePlatform.android,
                canSideload: true,
              ),
            ],
            signing: const ArtifactSigningRequest(
              mode: ReleaseSigningMode.unsigned,
            ),
            dartCode: const {},
          ).write();
          // Not a manifest: ignored.
          manifestAt('notes.json').writeAsStringSync('{}');
        });

        test('warns that it can no longer be published when this build '
            'replaced files it lists', () async {
          await runWithOverrides(command.run);

          verify(
            () => logger.warn(
              'This build replaced files that an earlier build lists, so it '
              'can no longer be published:\n'
              '  ${p.relative(earlier.path)}\n'
              'Build and publish one release at a time.',
            ),
          ).called(1);
        });

        test('says nothing when they share no file', () async {
          final other = File(p.join(projectRoot.path, 'other.aab'))
            ..createSync();
          when(() => releaser.releaseArtifactSources()).thenAnswer(
            (_) async => [
              ReleaseArtifactSource(
                path: other.path,
                name: 'aab',
                arch: 'aab',
                platform: ReleasePlatform.android,
                canSideload: true,
              ),
            ],
          );

          await runWithOverrides(command.run);

          verifyNever(
            () =>
                logger.warn(any(that: contains('can no longer be published'))),
          );
        });
      });

      test('copies nothing out of the build', () async {
        await runWithOverrides(command.run);
        expect(
          Directory(
            p.join(projectRoot.path, 'build', 'shorebird'),
          ).listSync().map((e) => p.basename(e.path)),
          equals(['release-android.json']),
        );
      });

      test('names a Windows manifest after its architecture', () async {
        when(() => releaser.releaseType).thenReturn(ReleaseType.windows);
        when(() => releaser.manifestNameSuffix).thenReturn('arm64');
        await runWithOverrides(command.run);
        expect(manifestAt('release-windows-arm64.json').existsSync(), isTrue);
      });

      test('names the manifest after the flavor', () async {
        when(() => argResults['flavor']).thenReturn('internal');
        await runWithOverrides(command.run);
        expect(
          manifestAt('release-android.internal.json').existsSync(),
          isTrue,
        );
      });

      test('records the post-release instructions', () async {
        await runWithOverrides(command.run);
        expect(
          ReleaseManifest.read(
            manifestAt('release-android.json'),
          ).postReleaseInstructions,
          equals(postReleaseInstructions),
        );
      });

      test('hashes the supplement, where it was assembled', () async {
        final supplement = Directory(
          p.join(projectRoot.path, 'build', 'android', 'shorebird'),
        );
        when(
          () => releaser.supplementArtifactSource(),
        ).thenAnswer((_) {
          File(p.join(supplement.path, 'map.json'))
            ..createSync(recursive: true)
            ..writeAsStringSync('{}');
          return ReleaseArtifactSource(
            path: supplement.path,
            packaging: ReleaseArtifactPackaging.zip,
            zipName: 'android_supplement',
            name: 'supplement',
            arch: 'android_supplement',
            platform: ReleasePlatform.android,
            canSideload: false,
          );
        });
        await runWithOverrides(command.run);
        final manifest = ReleaseManifest.read(
          manifestAt('release-android.json'),
        );
        expect(manifest.supplement?.path, equals(supplement.path));
        expect(
          manifest.supplementSha256,
          equals(await ReleaseManifest.sha256OfDirectory(supplement)),
        );
      });

      test('emits the manifests with --json', () async {
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => true)},
          ),
        );
        expect(exitCode, equals(ExitCode.success.code));
        expect(
          json['data'],
          equals({
            'app_id': appId,
            'platforms': ['android'],
            'manifests': [
              {
                'platform': 'android',
                'release_type': 'android',
                'release_version': releaseVersion,
                'path': manifestAt('release-android.json').path,
                'files_to_sign': ['build/app/app-release.aab'],
              },
            ],
          }),
        );
      });

      test('exits when the build cannot be read', () async {
        when(
          () => releaseBuildCheck.probe(
            releaseType: any(named: 'releaseType'),
            path: any(named: 'path'),
            version: any(named: 'version'),
          ),
        ).thenThrow(
          const ReleaseBuildCheckException(
            ReleaseBuildCheckKind.unreadable,
            'Could not read it.',
          ),
        );
        await expectLater(
          runWithOverrides(command.run),
          exitsWithError(
            message: 'Could not read it.',
            hint: contains("records the build's compiled Dart code"),
            exitCode: ExitCode.software,
          ),
        );
      });

      test('exits when the manifest cannot be written', () async {
        // A directory where the manifest should be.
        Directory(
          p.join(
            projectRoot.path,
            'build',
            'shorebird',
            'release-android.json',
          ),
        ).createSync(recursive: true);
        await expectLater(
          runWithOverrides(command.run),
          exitsWithError(
            message: startsWith('Could not write the release manifest'),
            exitCode: ExitCode.software,
          ),
        );
      });

      test('cannot be combined with --dry-run', () async {
        when(() => argResults['dry-run']).thenReturn(true);
        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.usage),
        );
        verify(
          () => logger.err(
            any(that: contains('--dry-run and --no-upload cannot be used')),
          ),
        ).called(1);
      });
    });

    group('with --upload-from', () {
      late File manifestFile;
      late ReleaseManifest manifest;

      setUp(() {
        manifestFile = File(
          p.join(
            projectRoot.path,
            'build',
            'shorebird',
            'release-android.json',
          ),
        );
        manifest = ReleaseManifest(
          file: manifestFile,
          appId: appId,
          releaseType: ReleaseType.android,
          releaseVersion: releaseVersion,
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersionString,
          shorebirdVersion: '1.0.0',
          metadata: const {'built': 'elsewhere'},
          artifacts: [
            ReleaseArtifactSource(
              path: aab.path,
              name: 'aab',
              arch: 'aab',
              platform: ReleasePlatform.android,
              canSideload: true,
            ),
          ],
          signing: const ArtifactSigningRequest(
            mode: ReleaseSigningMode.managed,
            keyId: 7,
          ),
          dartCode: const {'arm64-v8a': 'code'},
          buildRunId: 5,
        )..write();
        when(
          () => argResults.option('upload-from'),
        ).thenReturn(manifestFile.path);
        when(() => argResults.wasParsed(any())).thenReturn(false);
        when(() => argResults.wasParsed('upload-from')).thenReturn(true);
        when(() => argResults.rest).thenReturn([]);
        stubValidatePreconditions(shorebirdValidator, signInOnly: true);
      });

      test(
        'names the signed files to ship, published from an export',
        () async {
          final export = Directory(p.join(projectRoot.path, 'export'));
          final exported = manifest.exportTo(export);
          when(
            () => argResults.option('upload-from'),
          ).thenReturn(export.path);
          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );
          verify(
            () => logger.info(
              'Ship the build you published, as you signed it here:',
            ),
          ).called(1);
          verify(
            () => logger.info(
              '  ${lightCyan.wrap(p.relative(exported.filesToSign.single))}',
            ),
          ).called(1);
        },
      );

      test('publishes nothing when signed out', () async {
        final exception = UserNotAuthorizedException();
        when(
          () => shorebirdValidator.validatePreconditions(
            checkUserIsAuthenticated: true,
          ),
        ).thenAnswer((_) async => throw exception);

        expect(
          await runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => false)},
          ),
          equals(ExitCode.noUser.code),
        );
        verifyNever(() => releaseBuildCheck.check(any()));
        verifyNever(
          () => codePushClientWrapper.createRelease(
            appId: any(named: 'appId'),
            version: any(named: 'version'),
            flutterRevision: any(named: 'flutterRevision'),
            flutterVersion: any(named: 'flutterVersion'),
            platform: any(named: 'platform'),
          ),
        );
      });

      test('publishes from the directory holding the manifest', () async {
        when(
          () => argResults.option('upload-from'),
        ).thenReturn(manifestFile.parent.path);
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
        verify(
          () => releaseBuildCheck.check(
            any(
              that: isA<ReleaseManifest>().having(
                (m) => m.file.path,
                'file',
                manifestFile.path,
              ),
            ),
          ),
        ).called(1);
      });

      test(
        'publishes the release the manifest describes, without building',
        () async {
          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );

          verifyNever(() => releaser.buildReleaseArtifacts());
          verifyNever(
            () => codePushClient.createBuildRun(
              appId: any(named: 'appId'),
              request: any(named: 'request'),
            ),
          );
          verifyInOrder([
            () => releaseBuildCheck.check(
              any(
                that: isA<ReleaseManifest>().having(
                  (m) => m.file.path,
                  'file',
                  manifestFile.path,
                ),
              ),
            ),
            () => codePushClientWrapper.createRelease(
              appId: appId,
              version: releaseVersion,
              flutterRevision: flutterRevision,
              flutterVersion: flutterVersionString,
              platform: ReleasePlatform.android,
            ),
            () => codePushClientWrapper.updateReleaseStatus(
              appId: appId,
              releaseId: release.id,
              platform: ReleasePlatform.android,
              status: ReleaseStatus.draft,
            ),
            () => codePushClientWrapper.uploadReleaseArtifacts(
              appId: appId,
              releaseId: release.id,
              sources: [
                ReleaseArtifactSource(
                  path: aab.path,
                  name: 'aab',
                  arch: 'aab',
                  platform: ReleasePlatform.android,
                  canSideload: true,
                ),
              ],
              signing: const ArtifactSigningRequest(
                mode: ReleaseSigningMode.managed,
                keyId: 7,
              ),
            ),
            () => codePushClientWrapper.updateReleaseStatus(
              appId: appId,
              releaseId: release.id,
              platform: ReleasePlatform.android,
              status: ReleaseStatus.active,
              metadata: const {'built': 'elsewhere'},
            ),
            () => codePushClient.updateBuildRun(
              appId: appId,
              runId: 5,
              releaseId: release.id,
            ),
            () => logger.info(
              'To create a patch for this release, run '
              '${lightCyan.wrap('shorebird patch --platforms=android '
              '--release-version=$releaseVersion')}',
            ),
          ]);
        },
      );

      test(
        'shows the post-release instructions recorded at build time',
        () async {
          ReleaseManifest(
            file: manifestFile,
            appId: appId,
            releaseType: ReleaseType.android,
            releaseVersion: releaseVersion,
            flutterRevision: flutterRevision,
            shorebirdVersion: '1.0.0',
            metadata: const {},
            artifacts: manifest.artifacts,
            signing: manifest.signing,
            dartCode: const {},
            postReleaseInstructions: 'Upload the aab.',
          ).write();
          await runWithOverrides(command.run);
          verify(() => logger.info('Upload the aab.')).called(1);
        },
      );

      test("accepts the manifest's own platform", () async {
        when(() => argResults.rest).thenReturn(['android']);
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
      });

      test('refuses another platform', () async {
        when(() => argResults.rest).thenReturn(['ios']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('is a release for android'),
            ),
          ),
        );
      });

      test('refuses build options', () async {
        when(() => argResults.wasParsed('flavor')).thenReturn(true);
        when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('takes no build options (got --flavor, --obfuscate)'),
            ),
          ),
        );
        verifyNever(() => releaseBuildCheck.check(any()));
      });

      test('accepts --no-confirm', () async {
        when(() => argResults.wasParsed('no-confirm')).thenReturn(true);
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
      });

      test('exits when the manifest cannot be read', () async {
        manifestFile.writeAsStringSync('not json');
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.data.code),
        );
        verify(
          () => logger.err(any(that: contains('is not a release manifest'))),
        ).called(1);
      });

      test(
        'exits when the build is not the one the manifest recorded',
        () async {
          when(() => releaseBuildCheck.check(any())).thenThrow(
            const ReleaseBuildCheckException(
              ReleaseBuildCheckKind.dartCode,
              'It was rebuilt.',
              hint: 'Put it back.',
            ),
          );
          await expectLater(
            runWithOverrides(command.run),
            exitsWithError(
              message: 'It was rebuilt.',
              hint: 'Put it back.',
              exitCode: ExitCode.data,
            ),
          );
          verify(() => progress.fail()).called(1);
          verifyNever(
            () => codePushClientWrapper.createRelease(
              appId: any(named: 'appId'),
              version: any(named: 'version'),
              flutterRevision: any(named: 'flutterRevision'),
              flutterVersion: any(named: 'flutterVersion'),
              platform: any(named: 'platform'),
            ),
          );
        },
      );

      test(
        'refuses an unsigned build when the enterprise requires signing',
        () async {
          ReleaseManifest(
            file: manifestFile,
            appId: appId,
            releaseType: ReleaseType.android,
            releaseVersion: releaseVersion,
            flutterRevision: flutterRevision,
            shorebirdVersion: '1.0.0',
            metadata: const {},
            artifacts: manifest.artifacts,
            signing: const ArtifactSigningRequest(
              mode: ReleaseSigningMode.unsigned,
            ),
            dartCode: const {},
          ).write();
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
          await expectLater(
            runWithOverrides(command.run),
            exitsWithError(
              message:
                  'Acme Corp requires patch signing, but this release was '
                  'built without it.',
              hint:
                  'Build it again with `shorebird release android '
                  '--no-upload` and the same options you used, without '
                  '--no-patch-signing.',
              exitCode: ExitCode.noPerm,
            ),
          );
        },
      );

      test('refuses a release built with another Flutter', () async {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer(
          (_) async => Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: 'other',
            flutterVersion: '3.12.1',
            displayName: releaseVersion,
            platforms: const {},
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          ),
        );
        await expectLater(
          runWithOverrides(command.run),
          exitsWithError(
            message:
                'Release $releaseVersion was built with Flutter 3.12.1 '
                '(other), not $flutterVersionString ($flutterRevision). All '
                'platforms of a release must use the same Flutter.',
            hint:
                'Build it again with `shorebird release android --no-upload '
                '--flutter-version=other` and the same options you used, or '
                'bump the version and build again to use another Flutter.',
            exitCode: ExitCode.software,
          ),
        );
      });

      test('says to bump the version and build again when the release is '
          'already published', () async {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer(
          (_) async => Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: flutterRevision,
            displayName: releaseVersion,
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            },
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          ),
        );
        await expectLater(
          runWithOverrides(command.run),
          exitsWithError(
            message:
                'Release $releaseVersion is already published for Android.',
            hint:
                'Bump the version, then build again with `shorebird release '
                'android --no-upload` and the same options you used.',
            exitCode: ExitCode.software,
          ),
        );
      });

      group('when the release is active with another Windows '
          'architecture', () {
        setUp(() {
          ReleaseManifest(
            file: manifestFile,
            appId: appId,
            releaseType: ReleaseType.windows,
            releaseVersion: releaseVersion,
            flutterRevision: flutterRevision,
            shorebirdVersion: '1.0.0',
            metadata: const {},
            artifacts: [
              ReleaseArtifactSource(
                path: aab.path,
                name: 'Windows release (exe)',
                arch: 'win_archive_arm64',
                platform: ReleasePlatform.windows,
                canSideload: true,
              ),
            ],
            signing: manifest.signing,
            dartCode: const {},
          ).write();
          when(() => argResults.rest).thenReturn([]);
          when(
            () => codePushClientWrapper.maybeGetRelease(
              appId: any(named: 'appId'),
              releaseVersion: any(named: 'releaseVersion'),
            ),
          ).thenAnswer(
            (_) async => Release(
              id: release.id,
              appId: appId,
              version: releaseVersion,
              flutterRevision: flutterRevision,
              displayName: releaseVersion,
              platforms: const {
                ReleasePlatform.windows: ReleasePlatformDetails(
                  status: ReleaseStatus.active,
                ),
              },
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          when(
            () => codePushClientWrapper.ensureReleaseIsNotActive(
              release: any(named: 'release'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('adds this architecture without making it a draft', () async {
          when(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => null);

          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );
          verifyNever(
            () => codePushClientWrapper.updateReleaseStatus(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              status: ReleaseStatus.draft,
            ),
          );
        });

        test('refuses an architecture the release already has', () async {
          when(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => FakeReleaseArtifact());

          await expectLater(
            runWithOverrides(command.run),
            exitsWithCode(ExitCode.software),
          );
        });
      });

      test('uploads the symbols only while crash reporting is on', () async {
        final index = File(
          p.join(projectRoot.path, 'build', 'shorebird', 'aarch64.sbsymbols'),
        )..createSync(recursive: true);
        ReleaseManifest(
          file: manifestFile,
          appId: appId,
          releaseType: ReleaseType.android,
          releaseVersion: releaseVersion,
          flutterRevision: flutterRevision,
          shorebirdVersion: '1.0.0',
          metadata: const {},
          artifacts: manifest.artifacts,
          signing: manifest.signing,
          dartCode: const {},
          symbols: [(arch: 'aarch64', path: index.path, sha256: 'hash')],
        ).write();

        await runWithOverrides(command.run);

        verifyNever(
          () => codePushClientWrapper.createReleaseSymbols(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            arch: any(named: 'arch'),
            format: any(named: 'format'),
            symbols: any(named: 'symbols'),
          ),
        );
      });

      test('emits the published release with --json', () async {
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            () => runWithOverrides(command.run),
            values: {isJsonModeRef.overrideWith(() => true)},
          ),
        );
        expect(exitCode, equals(ExitCode.success.code));
        expect(
          json['data'],
          equals({
            'app_id': appId,
            'platforms': ['android'],
            'releases': [release.toJson()],
          }),
        );
      });
    });

    group('when dry-run is specified', () {
      setUp(() {
        when(() => argResults['dry-run']).thenReturn(true);
      });

      test('does not publish release', () async {
        await expectLater(
          runWithOverrides(command.run),
          exitsWithCode(ExitCode.success),
        );

        verify(() => logger.info('No issues detected.')).called(1);

        verifyNever(
          () => codePushClientWrapper.createRelease(
            appId: appId,
            version: any(named: 'version'),
            flutterRevision: any(named: 'flutterRevision'),
            platform: any(named: 'platform'),
          ),
        );
      });
    });

    group('when flavor and target are provided', () {
      const flavor = 'test-flavor';
      const target = 'test-target';

      setUp(() {
        when(() => argResults['flavor']).thenReturn(flavor);
        when(() => argResults['target']).thenReturn(target);
      });

      test('executes commands in order, completes successfully', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));

        verifyInOrder([
          releaser.assertPreconditions,
          releaser.assertArgsAreValid,
          () => shorebirdValidator.validateFlavors(
            flavorArg: flavor,
            releasePlatform: ReleasePlatform.android,
          ),
          () => codePushClientWrapper.getApp(appId: appId),
          () => logger.info(
            'Building $artifactDisplayName with Flutter $flutterRevision',
          ),
          () => releaser.buildReleaseArtifacts(),
          () => releaser.getReleaseVersion(
            releaseArtifactRoot: any(named: 'releaseArtifactRoot'),
          ),
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            sources: any(named: 'sources'),
            signing: any(named: 'signing'),
          ),
          () => logger.success('''

✅ Published Release ${release.version}!'''),
          () => logger.info(postReleaseInstructions),
          () => logger.info(
            '''To create a patch for this release, run ${lightCyan.wrap('shorebird patch --platforms=android --flavor=$flavor --target=$target --release-version=${release.version}')}''',
          ),
        ]);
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
            () => runWithOverrides(command.run),
            exitsWithCode(ExitCode.config),
          );
        });

        test('carries the flavor failure for the runner to report as '
            'precondition_failed', () async {
          await expectLater(
            () => runWithOverrides(command.run),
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

    group('when there is an existing release with the same version', () {
      late Release existingRelease;
      setUp(() {
        existingRelease = release;
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: appId,
            releaseVersion: releaseVersion,
          ),
        ).thenAnswer((_) async => existingRelease);
      });

      group('when the release uses a different version of Flutter', () {
        setUp(() {
          existingRelease = Release(
            id: 0,
            appId: appId,
            version: releaseVersion,
            flutterRevision: 'different',
            flutterVersion: '3.12.1',
            displayName: '1.2.3+1',
            platforms: const {},
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );

          when(
            () => shorebirdFlutter.getVersionForRevision(
              flutterRevision: flutterRevision,
            ),
          ).thenAnswer((_) async => flutterVersionString);

          when(
            () => shorebirdFlutter.formatVersion(
              revision: flutterRevision,
              version: flutterVersionString,
            ),
          ).thenReturn('3.12.1');
          when(
            () => shorebirdFlutter.formatVersion(
              revision: existingRelease.flutterRevision,
              version: existingRelease.flutterVersion,
            ),
          ).thenReturn('3.12.1');
        });

        test(
          'exits with an error naming the existing release Flutter',
          () async {
            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithError(
                message: allOf(
                  startsWith('Release $releaseVersion was built with Flutter'),
                  endsWith(
                    'All platforms of a release must use the same Flutter.',
                  ),
                ),
                hint: startsWith('Re-run with --flutter-version=different,'),
                exitCode: ExitCode.software,
              ),
            );
          },
        );
      });

      group('when the release uses the same version of Flutter', () {
        test('completes successfully', () async {
          expect(
            await runWithOverrides(command.run),
            equals(ExitCode.success.code),
          );
          // Checked once, right after the build, as on main.
          verify(
            () => codePushClientWrapper.ensureReleaseIsNotActive(
              release: any(named: 'release'),
              platform: ReleasePlatform.android,
            ),
          ).called(1);
        });
      });
    });

    group('when flutter-version is provided', () {
      const flutterVersion = '3.16.3';
      setUp(() {
        when(() => argResults['flutter-version']).thenReturn(flutterVersion);
      });

      test('fetches remote refs before resolving', () async {
        const revision = '771d07b2cf';
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => revision);

        await runWithOverrides(command.run);

        verify(() => shorebirdFlutter.fetchRemoteRefs()).called(1);
      });

      group('when unable to determine flutter revision', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenThrow(exception);
        });

        test('exits with an error saying the revision is unknown', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message:
                  'Unable to determine the revision for Flutter '
                  '$flutterVersion: $exception',
              hint: 'Run: shorebird flutter versions list',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when flutter version is not supported', () {
        setUp(() {
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenAnswer((_) async => null);
        });

        test('exits with an error saying the version is unavailable', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            exitsWithError(
              message: startsWith(
                'Flutter $flutterVersion is not available to Shorebird.',
              ),
              hint: 'Run: shorebird flutter versions list',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when flutter version is supported', () {
        const revision = '771d07b2cf';
        setUp(() {
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenAnswer((_) async => revision);
        });

        test('uses specified flutter version to build '
            'and reverts to original flutter version', () async {
          when(() => releaser.buildReleaseArtifacts()).thenAnswer((_) async {
            // Ensure we're using the correct flutter version.
            expect(shorebirdEnv.flutterRevision, equals(revision));
            return File('');
          });

          await runWithOverrides(command.run);

          verify(
            () => shorebirdFlutter.installRevisionForBuild(
              revision: revision,
              releaseType: any(named: 'releaseType'),
            ),
          ).called(1);
        });

        group('when flutter version install fails', () {
          setUp(() {
            when(
              () => shorebirdFlutter.installRevisionForBuild(
                revision: any(named: 'revision'),
                releaseType: any(named: 'releaseType'),
              ),
            ).thenThrow(Exception('oops'));
          });

          test('exits with code 70', () async {
            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithCode(ExitCode.software),
            );
            verify(
              () => shorebirdFlutter.installRevisionForBuild(
                revision: revision,
                releaseType: any(named: 'releaseType'),
              ),
            ).called(1);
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
      });
    });

    group('when shorebird.yaml pins flutter_version', () {
      const revision = '771d07b2cf';
      late File shorebirdYaml;

      void pin(String value) => shorebirdYaml.writeAsStringSync(
        'app_id: test-app-id\nflutter_version: $value\n',
      );

      setUp(() {
        when(() => argResults['flutter-version']).thenReturn(null);
        when(
          () => shorebirdEnv.getFlutterProjectRoot(),
        ).thenReturn(projectRoot);
        shorebirdYaml = File(p.join(projectRoot.path, 'shorebird.yaml'));
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => revision);
      });

      test('builds with the pinned version and says where it came '
          'from', () async {
        pin('3.16.3');
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.16.3'),
        ).called(1);
        verify(
          () => shorebirdFlutter.installRevisionForBuild(
            revision: revision,
            releaseType: any(named: 'releaseType'),
          ),
        ).called(1);
        verify(
          () => logger.info(
            any(
              that: allOf(
                startsWith('Using Flutter $flutterVersionString (from '),
                endsWith('shorebird.yaml)'),
              ),
            ),
          ),
        ).called(1);
      });

      test('--flutter-version overrides the pin', () async {
        pin('3.16.3');
        when(() => argResults['flutter-version']).thenReturn('3.19.0');
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.19.0'),
        ).called(1);
      });

      test('a major.minor pin builds with the newest we serve', () async {
        pin('3.16');
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenAnswer((_) async => ['3.16.1', '3.16.9', '3.17.0']);
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.16.9'),
        ).called(1);
        verify(() => shorebirdFlutter.fetchRemoteRefs()).called(1);
      });

      test('a major.minor pin we serve nothing for is an error', () async {
        pin('3.15');
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenAnswer((_) async => ['3.16.1']);
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: startsWith('Shorebird serves no Flutter 3.15.x (from '),
            hint: startsWith('Change flutter_version in '),
            exitCode: ExitCode.software,
          ),
        );
      });

      test('a range is refused', () async {
        pin('3.16.x');
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: startsWith(
              '"3.16.x" is not a Flutter version Shorebird can pin.',
            ),
            exitCode: ExitCode.config,
          ),
        );
      });

      test('a pin the line read misses is an error', () async {
        shorebirdYaml.writeAsStringSync(
          'app_id: test-app-id\nflutter_version : 3.16.3\n',
        );
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: endsWith(
              'Write it as a top-level line, such as '
              '`flutter_version: 3.38`.',
            ),
            exitCode: ExitCode.config,
          ),
        );
      });

      test('says where an unavailable version came from', () async {
        pin('3.16.3');
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => null);
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: allOf(
              startsWith('Flutter 3.16.3 (from '),
              contains('shorebird.yaml) is not available to Shorebird.'),
            ),
            hint: 'Run: shorebird flutter versions list',
            exitCode: ExitCode.software,
          ),
        );
      });

      test('fails when the versions to resolve a major.minor pin against '
          "can't be listed", () async {
        pin('3.16');
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenThrow(Exception('oops'));
        await expectLater(
          () => runWithOverrides(command.run),
          exitsWithError(
            message: allOf(
              startsWith('Unable to list Flutter versions to resolve 3.16 '),
              endsWith('Exception: oops'),
            ),
            hint: 'Run: shorebird flutter versions list',
            exitCode: ExitCode.software,
          ),
        );
      });

      test("names the revision when its version can't be read", () async {
        pin('3.16.3');
        var calls = 0;
        when(
          () => shorebirdFlutter.getVersionForRevision(
            flutterRevision: any(named: 'flutterRevision'),
          ),
        ).thenAnswer((_) async {
          // Only the first call, which names the Flutter in use, fails.
          if (calls++ == 0) throw Exception('oops');
          return flutterVersionString;
        });
        when(
          () => shorebirdFlutter.shortRevisionString(revision),
        ).thenReturn('771d07b');
        await runWithOverrides(command.run);

        verify(
          () => logger.info(
            any(
              that: allOf(
                startsWith('Using Flutter 771d07b (from '),
                endsWith('shorebird.yaml)'),
              ),
            ),
          ),
        ).called(1);
        verify(
          () => logger.detail(
            'Unable to name the version of Flutter $revision: '
            'Exception: oops',
          ),
        ).called(1);
      });
    });

    group('when --flutter-version is a major.minor prefix', () {
      const revision = '771d07b2cf';

      setUp(() {
        when(() => argResults['flutter-version']).thenReturn('3.16');
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenAnswer((_) async => ['3.16.1', '3.16.9', '3.17.0']);
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => revision);
      });

      test('builds with the newest we serve', () async {
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.16.9'),
        ).called(1);
        verify(
          () => logger.info(
            'Using Flutter $flutterVersionString (from --flutter-version)',
          ),
        ).called(1);
      });
    });

    group('when --flutter-version is an LTS line', () {
      setUp(() {
        when(() => argResults['flutter-version']).thenReturn('3.44-lts');
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => '771d07b2cf');
      });

      test('builds with its newest LTS build', () async {
        when(() => shorebirdFlutter.getVersions()).thenAnswer(
          (_) async => ['3.44.9-lts.1', '3.44.9-lts.2', '3.44.9'],
        );
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.44.9-lts.2'),
        ).called(1);
      });

      test('fails naming the line when Shorebird serves none', () async {
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenAnswer((_) async => ['3.44.9']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<CommandError>().having(
              (e) => e.message,
              'message',
              'Shorebird serves no Flutter 3.44-lts (from --flutter-version).',
            ),
          ),
        );
      });
    });

    group('when --flutter-version is latest', () {
      test('builds with the default and says so', () async {
        await runWithOverrides(command.run);

        verify(
          () => logger.info(
            'Using Flutter $flutterVersionString '
            '(default, from --flutter-version=latest)',
          ),
        ).called(1);
      });
    });

    group('when nothing pins Flutter', () {
      setUp(() {
        when(() => argResults['flutter-version']).thenReturn(null);
        when(
          () => shorebirdEnv.getFlutterProjectRoot(),
        ).thenReturn(projectRoot);
      });

      test('builds with the default and says so', () async {
        await runWithOverrides(command.run);

        verify(
          () => shorebirdFlutter.installRevisionForBuild(
            revision: flutterRevision,
            releaseType: any(named: 'releaseType'),
          ),
        ).called(1);
        verify(
          () => logger.info(
            'Using Flutter $flutterVersionString (default, no project pin)',
          ),
        ).called(1);
      });

      group('and a flutter is on PATH', testOn: 'linux || mac-os', () {
        late String pathFlutterBin;

        /// Puts a Flutter SDK at [version] on PATH, after [before].
        void flutterOnPath(String? version, {List<String> before = const []}) {
          final sdk = Directory.systemTemp.createTempSync();
          addTearDown(() => sdk.deleteSync(recursive: true));
          Directory(
            p.join(sdk.path, 'packages', 'flutter_tools'),
          ).createSync(recursive: true);
          if (version != null) {
            File(p.join(sdk.path, 'version')).writeAsStringSync('$version\n');
          }
          pathFlutterBin = p.join(sdk.path, 'bin');
          final flutter = File(p.join(pathFlutterBin, 'flutter'))
            ..createSync(recursive: true);
          Process.runSync('chmod', ['+x', flutter.path]);
          testPlatform = hostPlatform(
            environment: {
              'PATH': [...before, pathFlutterBin].join(':'),
            },
          );
        }

        group("when Shorebird's bin comes first", () {
          late String ownBin;

          setUp(() {
            ownBin = p.join(shorebirdRoot.path, 'bin');
            final ownFlutter = File(p.join(ownBin, 'flutter'))
              ..createSync(recursive: true);
            Process.runSync('chmod', ['+x', ownFlutter.path]);
          });

          test('warns, advising a pin', () async {
            flutterOnPath('3.38.5', before: [ownBin]);
            await runWithOverrides(command.run);

            verify(
              () => logger.warn(
                'flutter on your PATH is 3.38.5 ($pathFlutterBin/flutter); '
                'this release builds with $flutterVersionString (default, no '
                'project pin). Pin with flutter_version: 3.38 in '
                'shorebird.yaml to use one Flutter for both.',
              ),
            ).called(1);
          });

          test('advises a pin with no number for a pre-release', () async {
            flutterOnPath('3.50.0-1.0.pre-289', before: [ownBin]);
            await runWithOverrides(command.run);

            verify(
              () => logger.warn(
                'flutter on your PATH is 3.50.0-1.0.pre-289 '
                '($pathFlutterBin/flutter); this release builds with '
                '$flutterVersionString (default, no project pin). Pin with '
                'flutter_version in shorebird.yaml to use one Flutter for '
                'both.',
              ),
            ).called(1);
          });
        });

        test("warns, advising to put Shorebird's bin first, when it comes "
            'later', () async {
          final ownBin = p.join(shorebirdRoot.path, 'bin');
          flutterOnPath('3.38.5');
          testPlatform = hostPlatform(
            environment: {'PATH': '$pathFlutterBin:$ownBin'},
          );
          await runWithOverrides(command.run);

          verify(
            () => logger.warn(
              'flutter on your PATH is 3.38.5 ($pathFlutterBin/flutter); '
              'this release builds with $flutterVersionString (default, no '
              'project pin). Pin with flutter_version: 3.38 in shorebird.yaml '
              'and put $ownBin ahead of $pathFlutterBin on your PATH to use '
              'one Flutter for both.',
            ),
          ).called(1);
        });

        test("warns, advising to put Shorebird's bin on PATH, when it isn't "
            'there', () async {
          flutterOnPath('0.0.0-unknown');
          await runWithOverrides(command.run);

          verify(
            () => logger.warn(
              'flutter on your PATH is 0.0.0-unknown ($pathFlutterBin/flutter); '
              'this release builds with $flutterVersionString (default, no '
              'project pin). Pin with flutter_version in shorebird.yaml and '
              'put ${p.join(shorebirdRoot.path, 'bin')} ahead of '
              '$pathFlutterBin on your PATH to use one Flutter for both.',
            ),
          ).called(1);
        });

        test('says nothing when it is the same version', () async {
          flutterOnPath(flutterVersionString);
          await runWithOverrides(command.run);

          verifyNever(() => logger.warn(any(that: contains('PATH'))));
        });

        test("says nothing when its version can't be read", () async {
          flutterOnPath(null);
          await runWithOverrides(command.run);

          verifyNever(() => logger.warn(any(that: contains('PATH'))));
        });

        test('says nothing when shorebird.yaml pins Flutter', () async {
          flutterOnPath('3.38.5');
          File(
            p.join(projectRoot.path, 'shorebird.yaml'),
          ).writeAsStringSync('app_id: $appId\nflutter_version: 3.22.0\n');
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenAnswer((_) async => flutterRevision);
          await runWithOverrides(command.run);

          verifyNever(() => logger.warn(any(that: contains('PATH'))));
        });

        test('says nothing with --flutter-version', () async {
          flutterOnPath('3.38.5');
          when(() => argResults['flutter-version']).thenReturn('3.22.0');
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenAnswer((_) async => flutterRevision);
          await runWithOverrides(command.run);

          verifyNever(() => logger.warn(any(that: contains('PATH'))));
        });

        test(
          "says nothing when the release's version can't be named",
          () async {
            flutterOnPath('3.38.5');
            // Only the first lookup, which names the Flutter it builds with.
            var calls = 0;
            when(
              () => shorebirdFlutter.getVersionForRevision(
                flutterRevision: any(named: 'flutterRevision'),
              ),
            ).thenAnswer((_) async {
              if (calls++ == 0) throw Exception('oops');
              return flutterVersionString;
            });
            when(
              () => shorebirdFlutter.shortRevisionString(any()),
            ).thenReturn('83305b5');
            await runWithOverrides(command.run);

            verify(
              () => logger.info(
                'Using Flutter 83305b5 (default, no project pin)',
              ),
            ).called(1);
            verifyNever(() => logger.warn(any(that: contains('PATH'))));
          },
        );
      });

      test('says nothing with no other flutter on PATH', () async {
        final ownBin = p.join(shorebirdRoot.path, 'bin');
        final ownFlutter = File(p.join(ownBin, 'flutter'))
          ..createSync(recursive: true);
        if (!platform.isWindows) {
          Process.runSync('chmod', ['+x', ownFlutter.path]);
        }
        testPlatform = hostPlatform(environment: {'PATH': ownBin});
        await runWithOverrides(command.run);

        verifyNever(() => logger.warn(any(that: contains('PATH'))));
      });
    });

    /// Shared expectations for the `--flutter-version` values that ask the
    /// user's toolchain which Flutter version to build with.
    void testFlutterVersionAlias({
      required String arg,
      required String versionCommand,
      required Future<String?> Function() Function() getVersion,
    }) {
      group('when flutter-version is "$arg"', () {
        const reportedVersion = '3.32.4';
        const revision = '771d07b2cf';

        setUp(() {
          when(() => argResults['flutter-version']).thenReturn(arg);
          when(
            () => shorebirdFlutter.resolveFlutterRevision(any()),
          ).thenAnswer((_) async => revision);
        });

        test('builds with the Shorebird revision for the reported '
            'version', () async {
          when(getVersion()).thenAnswer((_) async => reportedVersion);

          await runWithOverrides(command.run);

          // The reported version is looked up like any other version, so we
          // still build with Shorebird's Flutter fork rather than the user's.
          verify(
            () => shorebirdFlutter.resolveFlutterRevision(reportedVersion),
          ).called(1);
          verify(
            () => shorebirdFlutter.installRevisionForBuild(
              revision: revision,
              releaseType: any(named: 'releaseType'),
            ),
          ).called(1);
          verify(
            () => logger.info(
              'Using Flutter $reportedVersion, as reported by '
              '`$versionCommand`.',
            ),
          ).called(1);
        });

        test('only asks for the version once', () async {
          when(getVersion()).thenAnswer((_) async => reportedVersion);

          await runWithOverrides(command.run);

          verify(getVersion()).called(1);
        });

        group('when the version lookup fails', () {
          final exception = Exception('oops');
          setUp(() {
            when(getVersion()).thenThrow(exception);
          });

          test('exits with an error saying the lookup failed', () async {
            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithError(
                message:
                    'Unable to determine the Flutter version from '
                    '`$versionCommand`: $exception',
                hint:
                    'Pass a version with --flutter-version=<version> instead. '
                    'Run: shorebird flutter versions list',
                exitCode: ExitCode.software,
              ),
            );
          });
        });

        group('when the version cannot be parsed', () {
          setUp(() {
            when(getVersion()).thenAnswer((_) async => null);
          });

          test('exits with an error when the version is unparsable', () async {
            await expectLater(
              () => runWithOverrides(command.run),
              exitsWithError(
                message:
                    'Unable to parse a Flutter version from the output of '
                    '`$versionCommand`.',
                hint:
                    'Pass a version with --flutter-version=<version> instead. '
                    'Run: shorebird flutter versions list',
                exitCode: ExitCode.software,
              ),
            );
          });
        });
      });
    }

    testFlutterVersionAlias(
      arg: 'system',
      versionCommand: 'flutter --version',
      getVersion: () => shorebirdFlutter.getSystemVersion,
    );

    testFlutterVersionAlias(
      arg: 'fvm',
      versionCommand: 'fvm',
      getVersion: () => shorebirdFlutter.getFvmVersion,
    );

    group('when a patch signing public key is provided', () {
      const keyName = 'test-key-path.pem';
      group('when the key exists', () {
        setUp(() {
          final file = File(
            p.join(Directory.systemTemp.createTempSync().path, keyName),
          )..writeAsStringSync('KEY');
          when(
            () => argResults[CommonArguments.publicKeyArg.name],
          ).thenReturn(file.path);
        });

        test('completes successfully', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
        });
      });
    });

    group('patch_verification', () {
      const brokenEngineRevision = '6eae37c3bd60906cfaa3b026b3271b896a76e46f';
      const goodEngineRevision = '145c457f310dc800caa96f163cfde167df18f0da';

      void setUpYaml(PatchVerification? patchVerification) {
        when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
          ShorebirdYaml(appId: appId, patchVerification: patchVerification),
        );
      }

      group('when install_only is set on an engine where it is broken', () {
        setUp(() {
          setUpYaml(PatchVerification.installOnly);
          when(
            () => shorebirdEnv.shorebirdEngineRevision,
          ).thenReturn(brokenEngineRevision);
        });

        test('refuses the release before building', () async {
          await expectLater(
            () => runWithOverrides(command.run),
            throwsA(
              isA<PreconditionFailedExit>()
                  .having((e) => e.exitCode, 'exitCode', ExitCode.config.code)
                  .having(
                    (e) => e.failure.message,
                    'failure.message',
                    contains('does not check patch signatures'),
                  ),
            ),
          );
          verify(
            () => logger.err(
              any(that: contains('`patch_verification: install_only`')),
            ),
          ).called(1);
          verify(
            () => logger.info(any(that: contains('--flutter-version=3.41.8'))),
          ).called(1);
          verifyNever(() => releaser.buildReleaseArtifacts());
        });
      });

      group('when install_only is set on an engine where it works', () {
        setUp(() {
          setUpYaml(PatchVerification.installOnly);
          when(
            () => shorebirdEnv.shorebirdEngineRevision,
          ).thenReturn(goodEngineRevision);
        });

        test('releases', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
        });
      });

      group('when strict is set on an engine where install_only is broken', () {
        setUp(() {
          setUpYaml(PatchVerification.strict);
          when(
            () => shorebirdEnv.shorebirdEngineRevision,
          ).thenReturn(brokenEngineRevision);
        });

        test('releases', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
        });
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
      setUp(() {
        when(() => argResults.wasParsed('platforms')).thenReturn(false);
        when(() => argResults.arguments).thenReturn(['list']);
        when(() => argResults.rest).thenReturn(['list']);
        command.testRunner = usageRunner(commands: {});
      });

      test('throws a usage exception without a subcommand hint', () async {
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Invalid platform: "list".
Valid platforms: aar, android, ios, ios-framework, linux, macos, windows''',
            ),
          ),
        );
      });
    });

    group('when a version is given as a positional', () {
      void stubArgs(List<String> args) {
        when(() => argResults.wasParsed('platforms')).thenReturn(false);
        when(() => argResults.arguments).thenReturn(args);
        when(() => argResults.rest).thenReturn(args);
      }

      setUp(() {
        command.testRunner = usageRunner();
      });

      test('suggests --build-name and --build-number for android', () async {
        stubArgs(['android', '1.0.0+1']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Unexpected argument: "1.0.0+1".
Did you mean --build-name=1.0.0 --build-number=1?''',
            ),
          ),
        );
      });

      test('suggests --build-name alone without a build number', () async {
        stubArgs(['android', '1.0.0']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Unexpected argument: "1.0.0".
Did you mean --build-name=1.0.0?''',
            ),
          ),
        );
      });

      test('suggests --release-version for aar', () async {
        stubArgs(['aar', '1.0.0+1']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '''
Unexpected argument: "1.0.0+1".
Did you mean --release-version=1.0.0+1?''',
            ),
          ),
        );
      });

      test('suggests --release-version for ios-framework', () async {
        stubArgs(['ios-framework', '1.0.0+1']);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('--release-version=1.0.0+1'),
            ),
          ),
        );
      });
    });

    group('when a .dart target is given as a positional', () {
      setUp(() {
        when(() => argResults.wasParsed('platforms')).thenReturn(false);
        when(() => argResults.wasParsed('target')).thenReturn(false);
        when(
          () => argResults.arguments,
        ).thenReturn(['android', 'lib/main_prod.dart']);
        when(
          () => argResults.rest,
        ).thenReturn(['android', 'lib/main_prod.dart']);
        command.testRunner = usageRunner();
      });

      test('uses it as the target and says so', () {
        expect(
          runWithOverrides(() => command.target),
          equals('lib/main_prod.dart'),
        );
        verify(
          () => logger.info(
            'Using lib/main_prod.dart as the target '
            '(--target lib/main_prod.dart).',
          ),
        ).called(1);
      });

      test('throws a usage exception when --target is also given', () {
        when(() => argResults.wasParsed('target')).thenReturn(true);
        when(() => argResults['target']).thenReturn('lib/main.dart');
        expect(
          () => runWithOverrides(() => command.target),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              'Both --target lib/main.dart and the positional '
                  'lib/main_prod.dart name a target. Pass only one.',
            ),
          ),
        );
      });
    });

    group('--patch-signing', () {
      test('is on by default', () {
        expect(
          command.argParser.parse([])[CommonArguments.patchSigningArg.name],
          isTrue,
        );
      });

      test('is turned off by --no-patch-signing', () {
        expect(
          command.argParser.parse([
            '--no-patch-signing',
          ])[CommonArguments.patchSigningArg.name],
          isFalse,
        );
      });
    });

    group('printReleaseSummary', () {
      Future<void> printSummary(ReleaseSigningMode mode) async =>
          runWithOverrides(
            () => command.printReleaseSummary(
              app: appMetadata,
              manifest: ReleaseManifest(
                file: File('release-android.json'),
                appId: appId,
                releaseType: ReleaseType.android,
                releaseVersion: '1.0.0+1',
                flutterRevision: 'deadbeef',
                shorebirdVersion: '1.0.0',
                metadata: const {},
                artifacts: const [],
                signing: ArtifactSigningRequest(mode: mode),
                dartCode: const {},
              ),
            ),
          );

      for (final (mode, description) in [
        (ReleaseSigningMode.managed, 'Shorebird-managed key'),
        (ReleaseSigningMode.customer, 'your key'),
      ]) {
        test('describes $mode patch signing', () async {
          await printSummary(mode);

          verify(
            () => logger.info(
              any(
                that: contains(
                  '🔏 Patch Signing: ${lightCyan.wrap(description)}',
                ),
              ),
            ),
          ).called(1);
        });
      }

      test('says patch signing is off for an unsigned release', () async {
        await printSummary(ReleaseSigningMode.unsigned);

        verify(
          () => logger.info(
            any(that: contains('🔏 Patch Signing: ${yellow.wrap('off')}')),
          ),
        ).called(1);
      });
    });

    group('assertArgsAreValid', () {
      test('calls releaser.assertArgsAreValid', () async {
        final releaser = MockReleaser();
        when(() => releaser.minimumFlutterVersion).thenReturn(Version(0, 0, 0));
        when(() => releaser.useObfuscation).thenReturn(false);
        when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
        await runWithOverrides(() => command.assertArgsAreValid(releaser));
        verify(releaser.assertArgsAreValid).called(1);
      });

      group('when patch_verification is set', () {
        late Releaser releaser;

        setUp(() {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: appId,
              patchVerification: PatchVerification.strict,
            ),
          );
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(false);
          releaser = MockReleaser();
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(Version(0, 0, 0));
          when(() => releaser.useObfuscation).thenReturn(false);
          when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
        });

        test('warns with --no-patch-signing', () async {
          when(
            () => argResults[CommonArguments.patchSigningArg.name],
          ).thenReturn(false);
          await runWithOverrides(() => command.assertArgsAreValid(releaser));
          verify(
            () => logger.warn(
              'patch_verification is set in shorebird.yaml but '
              '--no-patch-signing builds a release whose patches are '
              'unsigned.\n'
              'patch_verification configuration will have no effect.',
            ),
          ).called(1);
        });

        test('does not warn when patches are signed', () async {
          await runWithOverrides(() => command.assertArgsAreValid(releaser));
          verifyNever(() => logger.warn(any()));
        });
      });

      for (final value in ['-1', 'lots', '1.5', '']) {
        test('rejects --dd-max-bytes "$value"', () async {
          when(
            () => argResults[CommonArguments.ddMaxBytesArg.name],
          ).thenReturn(value);
          await expectLater(
            () => runWithOverrides(
              () => command.assertArgsAreValid(MockReleaser()),
            ),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                '--dd-max-bytes must be a non-negative integer (got $value).',
              ),
            ),
          );
        });
      }

      test('rejects --no-patch-signing with a public key', () async {
        when(
          () => argResults[CommonArguments.patchSigningArg.name],
        ).thenReturn(false);
        when(
          () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
        ).thenReturn(true);
        when(
          () => argResults[CommonArguments.publicKeyArg.name],
        ).thenReturn(null);
        final releaser = MockReleaser();
        await expectLater(
          () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              '--no-patch-signing builds a release whose patches are '
                  'unsigned, so it cannot be combined with '
                  '--public-key-path or --public-key-cmd.',
            ),
          ),
        );
      });

      test('exits with an error if flutter version is not supported', () async {
        final releaser = MockReleaser();
        when(
          () => releaser.releaseType,
        ).thenReturn(ReleaseType.iosFramework);
        when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
        final laterFlutterVersion = Version(3, 23, 0);
        expect(laterFlutterVersion, greaterThan(flutterVersion));
        when(
          () => releaser.minimumFlutterVersion,
        ).thenReturn(laterFlutterVersion);
        await expectLater(
          () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
          exitsWithError(
            message:
                'At least Flutter $laterFlutterVersion is required to release '
                'with `ios-framework` (see $supportedFlutterVersionsUrl).',
            hint: isNull,
          ),
        );
      });

      test(
        'suggests dropping --flutter-version when it names an old Flutter',
        () async {
          final releaser = MockReleaser();
          when(
            () => releaser.releaseType,
          ).thenReturn(ReleaseType.iosFramework);
          when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
          when(() => argResults['flutter-version']).thenReturn('3.22.0');
          final laterFlutterVersion = Version(3, 23, 0);
          expect(laterFlutterVersion, greaterThan(flutterVersion));
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(laterFlutterVersion);
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithError(
              message:
                  'At least Flutter $laterFlutterVersion is required to '
                  'release with `ios-framework` '
                  '(see $supportedFlutterVersionsUrl).',
              hint:
                  'Drop --flutter-version to release with the latest supported '
                  'Flutter. Run: shorebird release ios-framework '
                  '--release-version=$releaseVersionExample',
            ),
          );
        },
      );

      test('fetches refs to find the version of an unknown commit', () async {
        const hash = 'deadbeef';
        var fetched = false;
        when(() => argResults['flutter-version']).thenReturn(hash);
        when(shorebirdFlutter.fetchRemoteRefs).thenAnswer((_) async {
          fetched = true;
        });
        when(
          () => shorebirdFlutter.resolveFlutterVersion(hash),
        ).thenAnswer((_) async => fetched ? flutterVersion : null);
        final laterFlutterVersion = Version(3, 23, 0);
        when(
          () => releaser.minimumFlutterVersion,
        ).thenReturn(laterFlutterVersion);

        await expectLater(
          () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
          exitsWithError(
            message: startsWith('At least Flutter $laterFlutterVersion'),
            hint: isNotNull,
          ),
        );
        verify(shorebirdFlutter.fetchRemoteRefs).called(1);
      });

      group('when shorebird.yaml pins an old Flutter', () {
        late MockReleaser releaser;
        final laterFlutterVersion = Version(3, 23, 0);

        setUp(() {
          releaser = MockReleaser();
          when(
            () => releaser.releaseType,
          ).thenReturn(ReleaseType.iosFramework);
          when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(laterFlutterVersion);
          when(
            () => shorebirdEnv.getFlutterProjectRoot(),
          ).thenReturn(projectRoot);
          File(
            p.join(projectRoot.path, 'shorebird.yaml'),
          ).writeAsStringSync('app_id: test-app-id\nflutter_version: 3.22.0\n');
        });

        test('suggests changing the pin', () async {
          when(() => argResults['flutter-version']).thenReturn(null);
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithError(
              message: startsWith('At least Flutter $laterFlutterVersion'),
              hint: allOf(
                startsWith('Change flutter_version in '),
                endsWith(
                  'shorebird.yaml to $laterFlutterVersion or later.',
                ),
              ),
            ),
          );
        });

        test('says dropping --flutter-version gives the pin', () async {
          when(() => argResults['flutter-version']).thenReturn('3.21.0');
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithError(
              message: startsWith('At least Flutter $laterFlutterVersion'),
              hint: allOf(
                startsWith(
                  'Use --flutter-version=$laterFlutterVersion or later, or '
                  'drop it to release with Flutter 3.22.0 (from ',
                ),
                endsWith('shorebird.yaml).'),
              ),
            ),
          );
        });
      });

      group('when the Flutter version is a Shorebird side version', () {
        late MockReleaser releaser;

        setUp(() {
          releaser = MockReleaser();
          when(() => releaser.useObfuscation).thenReturn(false);
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(Version(0, 0, 0));
          when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
        });

        test('clears the release floor its upstream version clears', () async {
          final sideVersion = Version.parse('3.32.6-sb.1');
          expect(sideVersion, lessThan(minimumSupportedWindowsFlutterVersion));
          when(() => releaser.releaseType).thenReturn(ReleaseType.windows);
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(minimumSupportedWindowsFlutterVersion);
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => sideVersion);

          await runWithOverrides(() => command.assertArgsAreValid(releaser));

          verify(releaser.assertArgsAreValid).called(1);
        });

        test('clears the obfuscation floor on iOS', () async {
          final sideVersion = Version.parse('3.41.2-sb.1');
          expect(sideVersion, lessThan(minimumObfuscationFlutterVersion));
          when(() => releaser.releaseType).thenReturn(ReleaseType.ios);
          when(() => releaser.useObfuscation).thenReturn(true);
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => sideVersion);

          await runWithOverrides(() => command.assertArgsAreValid(releaser));

          verify(releaser.assertArgsAreValid).called(1);
        });
      });

      group('when obfuscating below the obfuscation map floor', () {
        late MockReleaser releaser;
        final oldFlutterVersion = Version(3, 38, 9);

        setUp(() {
          expect(oldFlutterVersion, lessThan(minimumObfuscationFlutterVersion));
          releaser = MockReleaser();
          when(() => releaser.useObfuscation).thenReturn(true);
          when(
            () => releaser.minimumFlutterVersion,
          ).thenReturn(Version(0, 0, 0));
          when(releaser.assertArgsAreValid).thenAnswer((_) async => {});
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => oldFlutterVersion);
        });

        test('exits for iOS, whose patches link against the release', () async {
          when(() => releaser.releaseType).thenReturn(ReleaseType.ios);
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithError(
              message:
                  'Obfuscation on iOS requires Flutter '
                  '$minimumObfuscationFlutterVersion or later '
                  '(current: $oldFlutterVersion).',
              hint:
                  'Run: shorebird release ios --obfuscate '
                  '--flutter-version=$minimumObfuscationFlutterVersion',
              exitCode: ExitCode.unavailable,
            ),
          );
        });

        test('allows Android, whose patches are complete snapshots', () async {
          when(() => releaser.releaseType).thenReturn(ReleaseType.android);
          await runWithOverrides(() => command.assertArgsAreValid(releaser));
          verify(releaser.assertArgsAreValid).called(1);
        });

        test('checks the --flutter-version target, not the CLI pin', () async {
          when(() => releaser.releaseType).thenReturn(ReleaseType.ios);
          when(() => argResults['flutter-version']).thenReturn('3.38.9');
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithCode(ExitCode.unavailable),
          );
          verify(() => shorebirdFlutter.resolveFlutterVersion('3.38.9'));
        });

        test('checks the CLI pin when no --flutter-version is given', () async {
          when(() => releaser.releaseType).thenReturn(ReleaseType.ios);
          await expectLater(
            () => runWithOverrides(() => command.assertArgsAreValid(releaser)),
            exitsWithCode(ExitCode.unavailable),
          );
          verify(
            () => shorebirdFlutter.resolveFlutterVersion(flutterRevision),
          );
        });
      });
    });

    group('releaseMetadata', () {
      group('when a public key is provided', () {
        setUp(() {
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(true);
        });

        test('completes successfully', () async {
          await runWithOverrides(() => command.releaseMetadata(releaser));
          verify(
            () => releaser.updatedReleaseMetadata(
              any(
                that: isA<UpdateReleaseMetadata>().having(
                  (metadata) => metadata.includesPublicKey,
                  'includesPublicKey',
                  isTrue,
                ),
              ),
            ),
          ).called(1);
        });
      });

      group('when no public key is provided', () {
        setUp(() {
          when(
            () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
          ).thenReturn(false);
        });

        test('completes successfully', () async {
          await runWithOverrides(() => command.releaseMetadata(releaser));
          verify(
            () => releaser.updatedReleaseMetadata(
              any(
                that: isA<UpdateReleaseMetadata>().having(
                  (metadata) => metadata.includesPublicKey,
                  'includesPublicKey',
                  isFalse,
                ),
              ),
            ),
          ).called(1);
        });
      });
    });
  });

  test('ReleaseCommand accepts flutter build options without --', () {
    final results = ReleaseCommand().argParser.parse([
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

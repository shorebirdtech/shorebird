import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/upload_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/release_bundle.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(UploadCommand, () {
    const appId = 'app-id';
    const releaseVersion = '1.0.0+1';
    const flutterRevision = 'deadbeef';
    const metadata = {'platform': 'android', 'generated_apks': false};
    final app = AppMetadata(
      appId: appId,
      displayName: 'My App',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    Release release({
      String revision = flutterRevision,
      Map<ReleasePlatform, ReleaseStatus> statuses = const {},
    }) => Release(
      id: 42,
      appId: appId,
      version: releaseVersion,
      flutterRevision: revision,
      flutterVersion: '3.35.0',
      displayName: releaseVersion,
      platforms: {
        for (final MapEntry(:key, :value) in statuses.entries)
          key: ReleasePlatformDetails(status: value),
      },
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

    late Directory tempDir;
    late File bundleFile;
    late ArgResults argResults;
    late CodePushClientWrapper codePushClientWrapper;
    late ShorebirdLogger logger;
    late ShorebirdValidator shorebirdValidator;
    late UploadCommand command;

    R runWithOverrides<R>(R Function() body, {bool jsonMode = false}) {
      return runScoped(
        body,
        values: {
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          isJsonModeRef.overrideWith(() => jsonMode),
          loggerRef.overrideWith(() => logger),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    Future<void> writeBundle({
      String? flavor,
      String? target,
      bool withSupplement = false,
      ArtifactSigningRequest? signing,
      bool windowsArm64 = false,
      bool withSymbols = false,
    }) {
      File file(String name, String contents) =>
          File(p.join(tempDir.path, 'build', name))
            ..createSync(recursive: true)
            ..writeAsStringSync(contents);
      return ReleaseBundle(
        appId: appId,
        flavor: flavor,
        target: target,
        releaseType: windowsArm64 ? ReleaseType.windows : ReleaseType.android,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: '3.35.0',
        shorebirdVersion: '1.6.0',
        metadata: metadata,
        artifacts: [
          if (windowsArm64)
            ReleaseArtifactUpload(
              file: file('windows.zip', 'windows'),
              name: 'win_archive_arm64',
              arch: 'win_archive_arm64',
              platform: ReleasePlatform.windows,
              canSideload: true,
            )
          else ...[
            ReleaseArtifactUpload(
              file: file('libapp.so', 'arm64'),
              name: 'aarch64',
              arch: 'aarch64',
              platform: ReleasePlatform.android,
              canSideload: false,
            ),
            ReleaseArtifactUpload(
              file: file('app-release.aab', 'aab'),
              name: 'aab',
              arch: 'aab',
              platform: ReleasePlatform.android,
              canSideload: true,
            ),
          ],
        ],
        supplement: withSupplement
            ? ReleaseArtifactUpload(
                file: file('android_supplement.zip', 'supplement'),
                name: 'supplement',
                arch: 'android_supplement',
                platform: ReleasePlatform.android,
                canSideload: false,
              )
            : null,
        signing: signing,
        symbols: [
          if (withSymbols)
            (arch: 'aarch64', file: file('app.sbsymbols', 'sbsy')),
        ],
      ).writeTo(bundleFile);
    }

    List<ReleaseArtifactUpload> verifyUploaded({String? message}) {
      return verify(
            () => codePushClientWrapper.uploadReleaseArtifacts(
              appId: appId,
              releaseId: 42,
              artifacts: captureAny(named: 'artifacts'),
              message: message == null
                  ? any(named: 'message')
                  : any(named: 'message', that: equals(message)),
            ),
          ).captured.single
          as List<ReleaseArtifactUpload>;
    }

    setUpAll(() {
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(ReleaseStatus.draft);
      registerFallbackValue(<ReleaseArtifactUpload>[]);
      registerFallbackValue(release());
      registerFallbackValue(SymbolsFormat.sbsymbols);
      registerFallbackValue(File(''));
    });

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync();
      addTearDown(() => tempDir.deleteSync(recursive: true));
      bundleFile = File(p.join(tempDir.path, 'release.zip'));
      argResults = MockArgResults();
      codePushClientWrapper = MockCodePushClientWrapper();
      logger = MockShorebirdLogger();
      shorebirdValidator = MockShorebirdValidator();

      when(() => argResults.rest).thenReturn([bundleFile.path]);
      when(() => logger.progress(any())).thenReturn(MockProgress());
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      ).thenAnswer((_) async => app);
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
      ).thenAnswer((_) async => release());
      when(
        () => codePushClientWrapper.updateReleaseStatus(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          status: any(named: 'status'),
          metadata: any(named: 'metadata'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          artifacts: any(named: 'artifacts'),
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

      command = runWithOverrides(UploadCommand.new)
        ..testArgResults = argResults;
    });

    test('has a name, invocation and description', () {
      expect(command.name, equals('upload'));
      expect(command.invocation, equals('shorebird upload <bundle>'));
      expect(command.description, contains('--no-upload'));
    });

    test('requires exactly one bundle path', () async {
      when(() => argResults.rest).thenReturn([]);
      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.usage.code),
      );
      verify(
        () => logger.err('Pass the path of one release bundle to upload.'),
      ).called(1);
    });

    test('exits when the user is not logged in', () async {
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
        ),
      ).thenThrow(UserNotAuthorizedException());
      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.noUser.code),
      );
      verifyNever(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      );
    });

    test('exits with a no-input error when there is no file', () async {
      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.noInput.code),
      );
      verify(() => logger.err('No file at ${bundleFile.path}.')).called(1);
      verifyNever(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      );
    });

    test('exits with a data error when the bundle cannot be read', () async {
      bundleFile.writeAsStringSync('not a zip');
      expect(await runWithOverrides(command.run), equals(ExitCode.data.code));
      verify(
        () => logger.err(any(that: contains('is not a zip file'))),
      ).called(1);
      verifyNever(
        () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
      );
    });

    test('publishes a new release from the bundle', () async {
      await writeBundle(withSupplement: true);
      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.success.code),
      );

      verify(
        () => codePushClientWrapper.createRelease(
          appId: appId,
          version: releaseVersion,
          flutterRevision: flutterRevision,
          flutterVersion: '3.35.0',
          platform: ReleasePlatform.android,
        ),
      ).called(1);
      verifyInOrder([
        () => codePushClientWrapper.updateReleaseStatus(
          appId: appId,
          releaseId: 42,
          platform: ReleasePlatform.android,
          status: ReleaseStatus.draft,
        ),
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: appId,
          releaseId: 42,
          artifacts: any(named: 'artifacts'),
        ),
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: appId,
          releaseId: 42,
          artifacts: any(named: 'artifacts'),
          message: 'Uploading supplement artifacts',
        ),
        () => codePushClientWrapper.updateReleaseStatus(
          appId: appId,
          releaseId: 42,
          platform: ReleasePlatform.android,
          status: ReleaseStatus.active,
          metadata: metadata,
        ),
      ]);
      verify(
        () => logger.success('\n✅ Published Release $releaseVersion!'),
      ).called(1);
      verify(
        () => logger.info(
          any(
            that: contains(
              'shorebird patch --platforms=android '
              '--release-version=$releaseVersion',
            ),
          ),
        ),
      ).called(1);
    });

    test('uploads the artifacts the bundle holds', () async {
      await writeBundle();
      await runWithOverrides(command.run);
      final uploaded = verifyUploaded();
      expect(
        [for (final a in uploaded) (a.arch, a.canSideload)],
        equals([('aarch64', false), ('aab', true)]),
      );
      verifyNever(
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          artifacts: any(named: 'artifacts'),
          message: 'Uploading supplement artifacts',
        ),
      );
    });

    test('records how the bundle was signed on its artifacts', () async {
      const signing = ArtifactSigningRequest(
        mode: ReleaseSigningMode.managed,
        keyId: 7,
      );
      await writeBundle(withSupplement: true, signing: signing);
      await runWithOverrides(command.run);
      verify(
        () => codePushClientWrapper.uploadReleaseArtifacts(
          appId: appId,
          releaseId: 42,
          artifacts: any(named: 'artifacts'),
          signing: signing,
          message: any(named: 'message'),
        ),
      ).called(2);
      verify(
        () => logger.info(
          any(that: contains('Patch Signing: Shorebird-managed key')),
        ),
      ).called(1);
    });

    test('names the flavor and target in the patch command', () async {
      await writeBundle(flavor: 'internal', target: 'lib/main_internal.dart');
      await runWithOverrides(command.run);
      verify(
        () => logger.info(
          any(
            that: contains(
              'shorebird patch --platforms=android --flavor=internal '
              '--target=lib/main_internal.dart '
              '--release-version=$releaseVersion',
            ),
          ),
        ),
      ).called(1);
    });

    test('names the flavor in the summary and patch command', () async {
      await writeBundle(flavor: 'internal');
      await runWithOverrides(command.run);
      verify(
        () => logger.info(any(that: contains('🍧 Flavor:'))),
      ).called(1);
      verify(
        () => logger.info(any(that: contains('--flavor=internal'))),
      ).called(1);
    });

    test('reuses a release that is not yet active', () async {
      await writeBundle();
      when(
        () => codePushClientWrapper.maybeGetRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
        ),
      ).thenAnswer(
        (_) async =>
            release(statuses: {ReleasePlatform.ios: ReleaseStatus.active}),
      );
      when(
        () => codePushClientWrapper.ensureReleaseIsNotActive(
          release: any(named: 'release'),
          platform: any(named: 'platform'),
        ),
      ).thenReturn(null);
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
      verifyUploaded();
    });

    test(
      'refuses a release built with a different Flutter revision',
      () async {
        await writeBundle();
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => release(revision: 'cafef00d'));
        when(
          () => codePushClientWrapper.ensureReleaseIsNotActive(
            release: any(named: 'release'),
            platform: any(named: 'platform'),
          ),
        ).thenReturn(null);
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.software.code),
        );
        verify(
          () => logger.err(any(that: contains('already exists, built with'))),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            artifacts: any(named: 'artifacts'),
            message: any(named: 'message'),
          ),
        );
      },
    );

    group('patch signing policy', () {
      final strictApp = AppMetadata(
        appId: appId,
        displayName: 'My App',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        patchSigningRequired: true,
        enterpriseName: 'Acme',
      );

      setUp(() {
        when(
          () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
        ).thenAnswer((_) async => strictApp);
      });

      test('refuses an unsigned bundle when signing is required', () async {
        await writeBundle(
          signing: const ArtifactSigningRequest(
            mode: ReleaseSigningMode.unsigned,
          ),
        );
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.noPerm.code),
        );
        verify(
          () => logger.err(
            any(that: contains('Acme requires patch signing')),
          ),
        ).called(1);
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

      test('refuses a bundle that embeds no key', () async {
        await writeBundle();
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.noPerm.code),
        );
      });

      test('publishes a signed bundle', () async {
        await writeBundle(
          signing: const ArtifactSigningRequest(
            mode: ReleaseSigningMode.managed,
            keyId: 7,
          ),
        );
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
      });
    });

    group('symbols', () {
      test('uploads them when crash reporting is on', () async {
        when(
          () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
        ).thenAnswer(
          (_) async => AppMetadata(
            appId: appId,
            displayName: 'My App',
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            crashReportingEnabled: true,
          ),
        );
        await writeBundle(withSymbols: true);
        await runWithOverrides(command.run);
        final symbols =
            verify(
                  () => codePushClientWrapper.createReleaseSymbols(
                    appId: appId,
                    releaseId: 42,
                    platform: ReleasePlatform.android,
                    arch: 'aarch64',
                    format: SymbolsFormat.sbsymbols,
                    symbols: captureAny(named: 'symbols'),
                  ),
                ).captured.single
                as File;
        expect(symbols.path, endsWith('app.sbsymbols'));
      });

      test('skips them when crash reporting is off', () async {
        await writeBundle(withSymbols: true);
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
    });

    group('a Windows release already active', () {
      setUp(() {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer(
          (_) async => release(
            statuses: {ReleasePlatform.windows: ReleaseStatus.active},
          ),
        );
      });

      test('takes an architecture it lacks, and stays active', () async {
        when(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => null);
        await writeBundle(windowsArm64: true);
        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
        verify(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: appId,
            releaseId: 42,
            arch: 'win_archive_arm64',
            platform: ReleasePlatform.windows,
          ),
        ).called(1);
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
            metadata: any(named: 'metadata'),
          ),
        );
        verify(
          () => codePushClientWrapper.updateReleaseStatus(
            appId: appId,
            releaseId: 42,
            platform: ReleasePlatform.windows,
            status: ReleaseStatus.active,
            metadata: metadata,
          ),
        ).called(1);
      });

      test('is refused when it has the architecture already', () async {
        when(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer(
          (_) async => const ReleaseArtifact(
            id: 1,
            releaseId: 42,
            arch: 'win_archive_arm64',
            platform: ReleasePlatform.windows,
            hash: 'hash',
            size: 1,
            url: 'https://example.com',
            canSideload: true,
          ),
        );
        when(
          () => codePushClientWrapper.ensureReleaseIsNotActive(
            release: any(named: 'release'),
            platform: any(named: 'platform'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));
        await writeBundle(windowsArm64: true);
        await expectLater(
          runWithOverrides(command.run),
          throwsA(isA<ProcessExit>()),
        );
        verifyNever(
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            artifacts: any(named: 'artifacts'),
            message: any(named: 'message'),
          ),
        );
      });

      test('refuses any other platform', () async {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer(
          (_) async => release(
            statuses: {ReleasePlatform.android: ReleaseStatus.active},
          ),
        );
        when(
          () => codePushClientWrapper.ensureReleaseIsNotActive(
            release: any(named: 'release'),
            platform: any(named: 'platform'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));
        await writeBundle();
        await expectLater(
          runWithOverrides(command.run),
          throwsA(isA<ProcessExit>()),
        );
        verifyNever(
          () => codePushClientWrapper.maybeGetReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        );
      });
    });

    group('with --json', () {
      Future<({int exitCode, Map<String, dynamic> json})> runJson() =>
          captureJson(() => runWithOverrides(command.run, jsonMode: true));

      test('emits the published release as release --json does', () async {
        await writeBundle();
        final active = release(
          statuses: {ReleasePlatform.android: ReleaseStatus.active},
        );
        var calls = 0;
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => ++calls == 1 ? null : active);

        final (:exitCode, :json) = await runJson();
        expect(exitCode, equals(ExitCode.success.code));
        expect(json['data'], {
          'app_id': appId,
          'platforms': ['android'],
          'releases': [active.toJson()],
        });
        verifyNever(() => logger.success(any()));
      });

      test('falls back to the release in hand if the refresh fails', () async {
        await writeBundle();
        var calls = 0;
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async {
          if (++calls == 1) return null;
          throw Exception('network');
        });

        final (:exitCode, :json) = await runJson();
        expect(exitCode, equals(ExitCode.success.code));
        expect(
          (json['data'] as Map<String, dynamic>)['releases'],
          equals([release().toJson()]),
        );
      });
    });

    group('with --verify', () {
      File writeAab(String libapp) {
        final archive = Archive()
          ..addFile(
            ArchiveFile.string('base/lib/arm64-v8a/libapp.so', libapp),
          );
        return File(p.join(tempDir.path, 'app.aab'))
          ..writeAsBytesSync(ZipEncoder().encode(archive));
      }

      void verifyNothingPublished() {
        verifyNever(
          () => codePushClientWrapper.getApp(appId: any(named: 'appId')),
        );
        verifyNever(
          () => codePushClientWrapper.uploadReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            artifacts: any(named: 'artifacts'),
            message: any(named: 'message'),
          ),
        );
      }

      test('publishes when the store binary matches the bundle', () async {
        await writeBundle();
        final progress = MockProgress();
        when(
          () => logger.progress('Checking app.aab against the bundle'),
        ).thenReturn(progress);
        when(() => argResults['verify']).thenReturn(writeAab('arm64').path);

        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.success.code),
        );
        verify(() => progress.complete('app.aab matches the bundle')).called(1);
        verifyUploaded();
      });

      test('publishes nothing when the store binary differs', () async {
        await writeBundle();
        final aab = writeAab('another build');
        when(() => argResults['verify']).thenReturn(aab.path);

        expect(await runWithOverrides(command.run), equals(ExitCode.data.code));
        verify(
          () => logger.err(
            any(
              that: allOf(
                contains(
                  '${aab.path} was not built from the same build as this '
                  'bundle',
                ),
                contains(
                  '  - arm64-v8a: libapp.so in app.aab is not the one in the '
                  'bundle',
                ),
              ),
            ),
          ),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('Nothing was published.'))),
        ).called(1);
        verifyNothingPublished();
      });

      test('exits with a no-input error when there is no store '
          'binary', () async {
        await writeBundle();
        final missing = p.join(tempDir.path, 'missing.aab');
        when(() => argResults['verify']).thenReturn(missing);

        expect(
          await runWithOverrides(command.run),
          equals(ExitCode.noInput.code),
        );
        verify(() => logger.err('No file at $missing.')).called(1);
        verifyNothingPublished();
      });

      test('publishes nothing when the store binary cannot be '
          'compared', () async {
        await writeBundle();
        final ipa = File(p.join(tempDir.path, 'app.ipa'))
          ..writeAsStringSync('');
        when(() => argResults['verify']).thenReturn(ipa.path);

        expect(await runWithOverrides(command.run), equals(ExitCode.data.code));
        verify(
          () => logger.err(any(that: contains('is not an .aab or .apk'))),
        ).called(1);
        verifyNothingPublished();
      });
    });

    test('deletes what it extracted', () async {
      await writeBundle();
      final systemTemp = createSystemTemp();
      await runWithSystemTemp(systemTemp, () => runWithOverrides(command.run));
      expect(systemTemp.listSync(), isEmpty);
    });
  });
}

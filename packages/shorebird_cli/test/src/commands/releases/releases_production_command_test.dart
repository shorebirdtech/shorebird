import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/releases/releases.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(ReleasesProductionCommand, () {
    const appId = 'app-id';
    const releaseVersion = '1.0.0+1';
    const shorebirdYaml = ShorebirdYaml(appId: appId);

    Release releaseWith(Iterable<ReleasePlatform> platforms) => Release(
      id: 42,
      appId: appId,
      version: releaseVersion,
      flutterRevision: 'abc123',
      flutterVersion: '3.27.0',
      displayName: releaseVersion,
      platforms: {
        for (final p in platforms)
          p: const ReleasePlatformDetails(status: ReleaseStatus.active),
      },
      createdAt: DateTime(2026, 1, 15),
      updatedAt: DateTime(2026, 1, 16),
    );

    const production = ReleaseProduction(
      android: ReleasePlatformProduction(
        setting: 'automatic',
        source: 'google_play',
      ),
      ios: ReleasePlatformProduction(setting: 'automatic'),
    );

    late Release release;
    late ArgResults argResults;
    late CodePushClientWrapper codePushClientWrapper;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late ShorebirdLogger logger;
    late ReleasesProductionCommand command;

    R runWithOverrides<R>(R Function() body, {bool jsonMode = false}) {
      return runScoped(
        body,
        values: {
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          isJsonModeRef.overrideWith(() => jsonMode),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    Future<({int exitCode, Map<String, dynamic> json})> runJson() =>
        captureJson(() => runWithOverrides(command.run, jsonMode: true));

    void verifyNeverSet() {
      verifyNever(
        () => codePushClientWrapper.setReleasePlatformProduction(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          setting: any(named: 'setting'),
        ),
      );
    }

    setUpAll(() {
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(ReleaseProductionSetting.automatic);
    });

    setUp(() {
      argResults = MockArgResults();
      codePushClientWrapper = MockCodePushClientWrapper();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();
      release = releaseWith([ReleasePlatform.android, ReleasePlatform.ios]);

      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults['app-id']).thenReturn(null);
      when(() => argResults['flavor']).thenReturn(null);
      when(() => argResults['release-version']).thenReturn(releaseVersion);
      when(() => argResults['platform']).thenReturn(null);
      when(() => argResults['set']).thenReturn(null);

      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
          checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
        ),
      ).thenAnswer((_) async => {});
      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);

      when(
        () => codePushClientWrapper.maybeGetRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
        ),
      ).thenAnswer((_) async => release);
      when(
        () => codePushClientWrapper.getReleaseProduction(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
        ),
      ).thenAnswer((_) async => production);
      when(
        () => codePushClientWrapper.setReleasePlatformProduction(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          setting: any(named: 'setting'),
        ),
      ).thenAnswer((invocation) async {
        final setting =
            invocation.namedArguments[#setting] as ReleaseProductionSetting;
        return ReleasePlatformProduction(
          setting: setting.value,
          source: setting == ReleaseProductionSetting.production
              ? 'user'
              : null,
        );
      });

      command = runWithOverrides(ReleasesProductionCommand.new)
        ..testArgResults = argResults;
    });

    test('name and description are correct', () {
      expect(command.name, 'production');
      expect(
        command.description,
        startsWith(
          'Show or set whether a release is production on each platform.',
        ),
      );
    });

    test('--platform accepts only android and ios', () {
      expect(
        command.argParser.options['platform']!.allowed,
        equals(['android', 'ios']),
      );
    });

    test('--set accepts the three settings', () {
      expect(
        command.argParser.options['set']!.allowed,
        equals(['production', 'not-production', 'automatic']),
      );
    });

    group('without --set', () {
      test('prints each platform and why it is production', () async {
        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.getReleaseProduction(
            appId: appId,
            releaseId: release.id,
          ),
        ).called(1);
        verify(
          () => logger.info('android:  production (Google Play)'),
        ).called(1);
        verify(
          () => logger.info('ios:      not production (automatic)'),
        ).called(1);
        verifyNeverSet();
      });

      test('with --platform, prints only that platform', () async {
        when(() => argResults['platform']).thenReturn('ios');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.info('ios:      not production (automatic)'),
        ).called(1);
        verifyNever(() => logger.info(any(that: startsWith('android'))));
      });

      test('skips a platform the server does not answer for', () async {
        when(
          () => codePushClientWrapper.getReleaseProduction(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => const ReleaseProduction(
            ios: ReleasePlatformProduction(setting: 'automatic'),
          ),
        );

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verifyNever(() => logger.info(any(that: startsWith('android'))));
        verify(
          () =>
              logger.warn('The server sent no production answer for android.'),
        ).called(1);
      });

      test(
        'leaves a platform the server does not answer for out of --json',
        () async {
          when(
            () => codePushClientWrapper.getReleaseProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenAnswer(
            (_) async => const ReleaseProduction(
              ios: ReleasePlatformProduction(setting: 'automatic'),
            ),
          );

          final (:exitCode, :json) = await runJson();

          expect(exitCode, equals(ExitCode.success.code));
          final data = json['data'] as Map<String, dynamic>;
          expect(data['production'], {
            'ios': {'setting': 'automatic'},
          });
          verifyNever(() => logger.warn(any()));
        },
      );

      test('emits each platform under --json', () async {
        final (:exitCode, :json) = await runJson();

        expect(exitCode, equals(ExitCode.success.code));
        expect(json['data'], {
          'app_id': appId,
          'release_id': release.id,
          'release_version': releaseVersion,
          'production': {
            'android': {'setting': 'automatic', 'source': 'google_play'},
            'ios': {'setting': 'automatic'},
          },
        });
      });

      group('when fetching fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenThrow(
            ApiErrorExit(
              CodePushForbiddenException(message: 'Forbidden'),
              ExitCode.software.code,
            ),
          );
        });

        test('emits a fetch_failed envelope under --json', () async {
          final (:exitCode, :json) = await runJson();

          expect(exitCode, equals(ExitCode.software.code));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], 'fetch_failed');
          expect(
            error['message'],
            'Failed to fetch the production state of release '
            '"$releaseVersion". Forbidden',
          );
        });
      });
    });

    group('with --set', () {
      for (final (arg, setting, line) in [
        (
          'production',
          ReleaseProductionSetting.production,
          'production (marked production)',
        ),
        (
          'not-production',
          ReleaseProductionSetting.notProduction,
          'not production (marked not production)',
        ),
        (
          'automatic',
          ReleaseProductionSetting.automatic,
          'not production (automatic)',
        ),
      ]) {
        test(
          '$arg sets ${setting.value} on each platform the release has',
          () async {
            when(() => argResults['set']).thenReturn(arg);

            final result = await runWithOverrides(command.run);

            expect(result, equals(ExitCode.success.code));
            for (final platform in [
              ReleasePlatform.android,
              ReleasePlatform.ios,
            ]) {
              verify(
                () => codePushClientWrapper.setReleasePlatformProduction(
                  appId: appId,
                  releaseId: release.id,
                  platform: platform,
                  setting: setting,
                ),
              ).called(1);
            }
            verify(
              () => logger.success(
                'Set the production setting of release "$releaseVersion" to '
                '$arg.',
              ),
            ).called(1);
            verify(() => logger.info('android:  $line')).called(1);
            verify(() => logger.info('ios:      $line')).called(1);
            verifyNever(
              () => codePushClientWrapper.getReleaseProduction(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
              ),
            );
          },
        );
      }

      test('with --platform, sets only that platform', () async {
        when(() => argResults['set']).thenReturn('production');
        when(() => argResults['platform']).thenReturn('android');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.setReleasePlatformProduction(
            appId: appId,
            releaseId: release.id,
            platform: ReleasePlatform.android,
            setting: ReleaseProductionSetting.production,
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.setReleasePlatformProduction(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: ReleasePlatform.ios,
            setting: any(named: 'setting'),
          ),
        );
      });

      test('skips platforms other than android and ios', () async {
        release = releaseWith([ReleasePlatform.ios, ReleasePlatform.macos]);
        when(() => argResults['set']).thenReturn('production');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.setReleasePlatformProduction(
            appId: appId,
            releaseId: release.id,
            platform: ReleasePlatform.ios,
            setting: ReleaseProductionSetting.production,
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.setReleasePlatformProduction(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: ReleasePlatform.android,
            setting: any(named: 'setting'),
          ),
        );
      });

      test('emits the new answers under --json', () async {
        when(() => argResults['set']).thenReturn('production');

        final (:exitCode, :json) = await runJson();

        expect(exitCode, equals(ExitCode.success.code));
        expect(json['data'], {
          'app_id': appId,
          'release_id': release.id,
          'release_version': releaseVersion,
          'production': {
            'android': {'setting': 'production', 'source': 'user'},
            'ios': {'setting': 'production', 'source': 'user'},
          },
        });
      });

      group('without the releases.update permission', () {
        final error = CodePushForbiddenException(
          message: 'You do not have the releases.update permission.',
        );

        setUp(() {
          when(() => argResults['set']).thenReturn('production');
          when(
            () => codePushClientWrapper.setReleasePlatformProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              setting: any(named: 'setting'),
            ),
          ).thenThrow(ApiErrorExit(error, ExitCode.software.code));
        });

        test('lets the error through for the runner to report', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ApiErrorExit>()),
          );
        });

        test('emits a software_error envelope under --json', () async {
          final (:exitCode, :json) = await runJson();

          expect(exitCode, equals(ExitCode.software.code));
          final jsonError = json['error'] as Map<String, dynamic>;
          expect(jsonError['code'], 'software_error');
          expect(
            jsonError['message'],
            'Failed to set the android production setting of release '
            '"$releaseVersion". ${error.message}',
          );
          verify(
            () => codePushClientWrapper.setReleasePlatformProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              setting: any(named: 'setting'),
            ),
          ).called(1);
        });
      });

      group('when the second platform fails', () {
        const error = CodePushException(message: 'Service unavailable');

        setUp(() {
          when(() => argResults['set']).thenReturn('production');
          when(
            () => codePushClientWrapper.setReleasePlatformProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: ReleasePlatform.ios,
              setting: any(named: 'setting'),
            ),
          ).thenThrow(ApiErrorExit(error, ExitCode.software.code));
        });

        test('warns that the first platform stays set', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ApiErrorExit>()),
          );
          verify(
            () => logger.warn(
              'android was already set to production; rerunning the command '
              'is safe.',
            ),
          ).called(1);
          verifyNever(() => logger.success(any()));
        });

        test('names the first platform in the --json error', () async {
          final (:exitCode, :json) = await runJson();

          expect(exitCode, equals(ExitCode.software.code));
          final jsonError = json['error'] as Map<String, dynamic>;
          expect(
            jsonError['message'],
            'Failed to set the ios production setting of release '
            '"$releaseVersion". android was already set to production; '
            'rerunning the command is safe. ${error.message}',
          );
        });
      });

      test('a first-platform failure does not warn', () async {
        when(() => argResults['set']).thenReturn('production');
        when(
          () => codePushClientWrapper.setReleasePlatformProduction(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            setting: any(named: 'setting'),
          ),
        ).thenThrow(
          ApiErrorExit(
            const CodePushException(message: 'Service unavailable'),
            ExitCode.software.code,
          ),
        );

        await expectLater(
          runWithOverrides(command.run),
          throwsA(isA<ApiErrorExit>()),
        );
        verifyNever(() => logger.warn(any()));
      });
    });

    group('when the release has neither android nor ios', () {
      setUp(() {
        release = releaseWith([ReleasePlatform.macos, ReleasePlatform.linux]);
      });

      test('exits with usage and lists the release platforms', () async {
        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            'Release "$releaseVersion" has no Android or iOS platform.',
          ),
        ).called(1);
        verify(
          () => logger.info('Platforms on this release: linux, macos'),
        ).called(1);
      });
    });

    group('when the release lacks the --platform', () {
      setUp(() {
        release = releaseWith([]);
        when(() => argResults['platform']).thenReturn('ios');
        when(() => argResults['set']).thenReturn('production');
      });

      test('exits with usage and sets nothing', () async {
        final (:exitCode, :json) = await runJson();

        expect(exitCode, equals(ExitCode.usage.code));
        verifyNeverSet();
        final error = json['error'] as Map<String, dynamic>;
        expect(error['code'], 'usage_error');
        expect(
          error['message'],
          'Release "$releaseVersion" has no ios platform.',
        );
        expect(error['hint'], 'Platforms on this release: none');
      });
    });

    group('when the release does not exist', () {
      setUp(() {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => null);
      });

      test('exits with usage and names the list command', () async {
        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verifyNeverSet();
        verify(
          () => logger.err(
            'No release with version "$releaseVersion" for app "$appId".',
          ),
        ).called(1);
        verify(
          () => logger.info(
            'Run "shorebird releases list --app-id $appId" to see its '
            'release versions.',
          ),
        ).called(1);
      });
    });

    group('when fetching the release fails', () {
      setUp(() {
        when(
          () => codePushClientWrapper.maybeGetRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenThrow(
          ApiErrorExit(
            const CodePushException(message: 'boom'),
            ExitCode.software.code,
          ),
        );
      });

      test('emits a fetch_failed envelope under --json', () async {
        final (:exitCode, :json) = await runJson();

        expect(exitCode, equals(ExitCode.software.code));
        final error = json['error'] as Map<String, dynamic>;
        expect(error['code'], 'fetch_failed');
      });
    });

    group('describe', () {
      test('names an unknown source or setting as the server sent it', () {
        expect(
          ReleasesProductionCommand.describe(
            const ReleasePlatformProduction(
              setting: 'automatic',
              source: 'some_store',
            ),
          ),
          'production (some_store)',
        );
        expect(
          ReleasesProductionCommand.describe(
            const ReleasePlatformProduction(setting: 'paused'),
          ),
          'not production (paused)',
        );
      });

      test('a marked setting decides whatever the source', () {
        expect(
          ReleasesProductionCommand.describe(
            const ReleasePlatformProduction(setting: 'production'),
          ),
          'production (marked production)',
        );
        expect(
          ReleasesProductionCommand.describe(
            const ReleasePlatformProduction(
              setting: 'not_production',
              source: 'app_store',
            ),
          ),
          'not production (marked not production)',
        );
      });

      test('names the App Store', () {
        expect(
          ReleasesProductionCommand.describe(
            const ReleasePlatformProduction(
              setting: 'automatic',
              source: 'app_store',
            ),
          ),
          'production (App Store)',
        );
      });
    });
  });
}

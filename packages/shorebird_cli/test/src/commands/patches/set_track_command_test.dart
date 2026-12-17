import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/patches/set_track_command.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/rollout_percentage.dart';
import 'package:shorebird_cli/src/rollout_schedule.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(SetTrackCommand, () {
    const appId = 'app-id';
    const releaseVersion = '1.0.0';
    const patchNumber = 1;
    const shorebirdYaml = ShorebirdYaml(appId: appId);
    final release = Release(
      id: 0,
      appId: appId,
      version: releaseVersion,
      flutterRevision: 'flutter-revision',
      flutterVersion: 'flutter-version',
      displayName: releaseVersion,
      platforms: const {
        ReleasePlatform.android: ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
      },
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    const patch = ReleasePatch(
      id: 0,
      number: patchNumber,
      channel: 'stable',
      isRolledBack: false,
      artifacts: [],
    );
    const targetChannel = Channel(
      id: 1,
      appId: appId,
      name: 'new-channel',
    );

    late ArgResults argResults;
    late CodePushClientWrapper codePushClientWrapper;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late ShorebirdLogger logger;
    late SetTrackCommand command;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          isJsonModeRef.overrideWith(() => false),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(FakeChannel());
    });

    setUp(() {
      argResults = MockArgResults();
      codePushClientWrapper = MockCodePushClientWrapper();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();

      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults['app-id']).thenReturn(null);
      when(() => argResults['flavor']).thenReturn(null);
      when(() => argResults['release-version']).thenReturn(releaseVersion);
      when(
        () => argResults['patch-number'],
      ).thenReturn(patchNumber.toString());
      when(() => argResults['track']).thenReturn(targetChannel.name);

      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
          checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
        ),
      ).thenAnswer((_) async => {});
      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);

      when(
        () => codePushClientWrapper.getRelease(
          appId: any(named: 'appId'),
          releaseVersion: any(named: 'releaseVersion'),
        ),
      ).thenAnswer((_) async => release);
      when(
        () => codePushClientWrapper.getReleasePatches(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
        ),
      ).thenAnswer((_) async => [patch]);
      when(
        () => codePushClientWrapper.maybeGetChannel(
          appId: any(named: 'appId'),
          name: any(named: 'name'),
        ),
      ).thenAnswer((_) async => targetChannel);
      when(
        () => codePushClientWrapper.createChannel(
          appId: any(named: 'appId'),
          name: any(named: 'name'),
        ),
      ).thenAnswer((_) async => targetChannel);
      when(
        () => codePushClientWrapper.promotePatch(
          appId: any(named: 'appId'),
          patchId: any(named: 'patchId'),
          channel: any(named: 'channel'),
          rolloutPercentage: any(named: 'rolloutPercentage'),
          rolloutSchedule: any(named: 'rolloutSchedule'),
          platforms: any(named: 'platforms'),
        ),
      ).thenAnswer((_) async => {});

      command = runWithOverrides(SetTrackCommand.new)
        ..testArgResults = argResults;
    });

    test('name is correct', () {
      expect(command.name, 'set-track');
    });

    test('accepts --channel as an alias of --track', () {
      final results = command.argParser.parse([
        '--release-version',
        releaseVersion,
        '--patch-number',
        '$patchNumber',
        '--channel',
        'beta',
      ]);
      expect(results['track'], equals('beta'));
    });

    test('requires --track', () {
      expect(command.argParser.options['track']!.mandatory, isTrue);
    });

    test('has correct description', () {
      expect(command.description, startsWith('Sets the track of a patch.'));
    });

    group('flags', () {
      test('takes --release-version and --patch-number', () {
        final parsed = SetTrackCommand().argParser.parse([
          '--release-version=1.0.0+1',
          '--patch-number=2',
          '--track=beta',
        ]);
        expect(parsed['release-version'], equals('1.0.0+1'));
        expect(parsed['patch-number'], equals('2'));
      });

      test('still accepts the original --release and --patch', () {
        final parsed = SetTrackCommand().argParser.parse([
          '--release=1.0.0+1',
          '--patch=2',
          '--track=beta',
        ]);
        expect(parsed['release-version'], equals('1.0.0+1'));
        expect(parsed['patch-number'], equals('2'));
      });

      test('uses the last value when old and new names are both passed', () {
        final parsed = SetTrackCommand().argParser.parse([
          '--release=1.0.0+1',
          '--release-version=2.0.0+1',
          '--patch-number=2',
          '--patch=3',
          '--track=beta',
        ]);
        expect(parsed['release-version'], equals('2.0.0+1'));
        expect(parsed['patch-number'], equals('3'));
      });

      test('lists only the canonical names in help', () {
        final usage = SetTrackCommand().argParser.usage;
        expect(usage, contains('--release-version'));
        expect(usage, contains('--patch-number'));
        expect(usage, isNot(contains('--release ')));
        expect(usage, isNot(contains('--patch ')));
      });
    });

    group('when validation fails', () {
      final exception = ShorebirdNotInitializedException();

      setUp(() {
        when(
          () => shorebirdValidator.validatePreconditions(
            checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
            checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
          ),
        ).thenThrow(exception);
      });

      test('exits with exit code from validation error', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(exception.exitCode.code));
      });
    });

    group('when --app-id is provided', () {
      setUp(() {
        when(() => argResults['app-id']).thenReturn('explicit-app-id');
        when(
          () => codePushClientWrapper.getRelease(
            appId: 'explicit-app-id',
            releaseVersion: any(named: 'releaseVersion'),
          ),
        ).thenAnswer((_) async => release);
      });

      test('uses the explicit app id', () async {
        await runWithOverrides(command.run);
        verify(
          () => codePushClientWrapper.getRelease(
            appId: 'explicit-app-id',
            releaseVersion: releaseVersion,
          ),
        ).called(1);
      });
    });

    group('when --patch-number is not an integer', () {
      setUp(() {
        when(() => argResults['patch-number']).thenReturn('one');
      });

      test('exits with usage error and does not fetch', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err('"one" is not a valid patch number.'),
        ).called(1);
        verify(
          () =>
              logger.info('Patch numbers are integers, e.g. --patch-number 1.'),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        );
      });
    });

    group('when track name is empty', () {
      setUp(() {
        when(() => argResults['track']).thenReturn('');
      });

      test('exits with usage error', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.usage.code));
        verify(() => logger.err('Track name must not be blank.')).called(1);
      });
    });

    group('when track name exceeds max length', () {
      setUp(() {
        when(() => argResults['track']).thenReturn('a' * 129);
      });

      test('exits with usage error', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            'Track name must be at most 128 characters (got 129).',
          ),
        ).called(1);
      });
    });

    group('when release has no patches', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async => []);
      });

      test('exits with usage error', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err('No patches found for release "$releaseVersion".'),
        ).called(1);
      });
    });

    group('when no matching patch is found', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [
            const ReleasePatch(
              id: 1,
              number: patchNumber + 1,
              channel: 'stable',
              isRolledBack: false,
              artifacts: [],
            ),
          ],
        );
      });

      test('exits with usage error', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            'No patch found with number $patchNumber '
            'for release "$releaseVersion".',
          ),
        ).called(1);
      });
    });

    group('when patch is already in the specified channel', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [
            ReleasePatch(
              id: 0,
              number: patchNumber,
              channel: targetChannel.name,
              isRolledBack: false,
              artifacts: const [],
            ),
          ],
        );
      });

      test('succeeds without promoting the patch', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.info(
            'Patch $patchNumber on release $releaseVersion is already in '
            'channel ${targetChannel.name}.',
          ),
        ).called(1);
        verifyNever(() => logger.err(any()));
        verifyNever(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
          ),
        );
      });
    });

    group('when channel does not exist', () {
      setUp(() {
        when(
          () => codePushClientWrapper.maybeGetChannel(
            appId: any(named: 'appId'),
            name: any(named: 'name'),
          ),
        ).thenAnswer((_) async => null);
        when(
          () => logger.confirm(any(), hint: any(named: 'hint')),
        ).thenReturn(false);
      });

      test('prompts to create the channel', () async {
        when(
          () => logger.confirm(any(), hint: any(named: 'hint')),
        ).thenReturn(true);
        await runWithOverrides(command.run);
        verify(
          () => logger.confirm(
            any(that: contains(targetChannel.name)),
            hint: any(named: 'hint'),
          ),
        ).called(1);
      });

      group('when user confirms channel creation', () {
        setUp(() {
          when(
            () => logger.confirm(any(), hint: any(named: 'hint')),
          ).thenReturn(true);
        });

        test('creates the channel and promotes the patch', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          verify(
            () => codePushClientWrapper.createChannel(
              appId: appId,
              name: targetChannel.name,
            ),
          ).called(1);
        });
      });

      group('when user declines channel creation', () {
        test('exits 1 without promoting', () async {
          await expectLater(runWithOverrides(command.run), exitsDeclined);
          verify(() => logger.err('Aborting.')).called(1);
          verifyNever(
            () => codePushClientWrapper.createChannel(
              appId: any(named: 'appId'),
              name: any(named: 'name'),
            ),
          );
          verifyNever(
            () => codePushClientWrapper.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channel: any(named: 'channel'),
            ),
          );
        });
      });
    });

    group('when patch is promoted successfully', () {
      test('promotes patch and logs success', () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: patch.id,
            channel: targetChannel,
          ),
        ).called(1);
        verify(
          () => logger.success(
            'Patch $patchNumber on release $releaseVersion '
            'is now in channel ${targetChannel.name}!',
          ),
        ).called(1);
      });

      test('in --json mode, omits the replaced rollout schedule', () async {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [
            ReleasePatch(
              id: patch.id,
              number: patch.number,
              channel: patch.channel,
              isRolledBack: patch.isRolledBack,
              artifacts: patch.artifacts,
              rolloutPercentage: 10,
              rolloutSteps: const [
                RolloutStep(percentage: 10, durationMinutes: 720),
                RolloutStep(percentage: 100),
              ],
              rolloutNextStepAt: DateTime.utc(2026, 11, 11, 12),
              rolloutPauseWeekends: true,
              rolloutTimezone: 'America/New_York',
            ),
          ],
        );

        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final emitted =
            (json['data'] as Map<String, dynamic>)['patch']
                as Map<String, dynamic>;
        expect(
          emitted.keys,
          isNot(
            anyElement(
              isIn([
                'rollout_steps',
                'rollout_next_step_at',
                'rollout_pause_weekends',
                'rollout_timezone',
              ]),
            ),
          ),
        );
      });
    });

    group('--rollout', () {
      ReleasePatch patchOnTarget({double? rolloutPercentage}) => ReleasePatch(
        id: 0,
        number: patchNumber,
        channel: targetChannel.name,
        isRolledBack: false,
        artifacts: const [],
        rolloutPercentage: rolloutPercentage,
      );

      void setPatches(List<ReleasePatch> patches) {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async => patches);
      }

      void verifyNoPromotion() {
        verifyNever(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
          ),
        );
      }

      test('is offered on set-track', () {
        final parsed = SetTrackCommand().argParser.parse([
          '--release-version=1.0.0+1',
          '--patch-number=2',
          '--track=beta',
          '--rollout=10',
        ]);
        expect(parsed['rollout'], equals('10'));
      });

      test('exits with usage error before fetching when invalid', () async {
        when(() => argResults['rollout']).thenReturn('150');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            '--rollout must be a percentage greater than 0 and at most 100, '
            'with at most two decimal places, such as 10 or 0.5 '
            '(got "150").',
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        );
      });

      group('when the patch is on another track', () {
        setUp(() {
          when(() => argResults['rollout']).thenReturn('10');
        });

        test('promotes it at that percentage', () async {
          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verify(
            () => codePushClientWrapper.promotePatch(
              appId: appId,
              patchId: patch.id,
              channel: targetChannel,
              rolloutPercentage: 10,
            ),
          ).called(1);
          verifyInOrder([
            () => logger.success(
              'Patch $patchNumber on release $releaseVersion '
              'is now in channel ${targetChannel.name} (10%)!',
            ),
            () => logger.info(rolloutOlderDevicesNote),
          ]);
        });
      });

      group('when the patch is already on the track', () {
        setUp(() {
          setPatches([patchOnTarget(rolloutPercentage: 10)]);
        });

        test('reports it at its percentage without --rollout', () async {
          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verify(
            () => logger.info(
              'Patch $patchNumber on release $releaseVersion is already in '
              'channel ${targetChannel.name} (10%).',
            ),
          ).called(1);
          verifyNoPromotion();
        });

        test('succeeds without promoting at the same percentage', () async {
          when(() => argResults['rollout']).thenReturn('10');

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verifyNoPromotion();
        });

        test('treats a patch with no percentage as at 100', () async {
          setPatches([patchOnTarget()]);
          when(() => argResults['rollout']).thenReturn('100');

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verifyNoPromotion();
        });

        test('refuses a lower percentage without suggesting a raise', () async {
          when(() => argResults['rollout']).thenReturn('5');

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.usage.code));
          verify(
            () => logger.err(
              'Patch $patchNumber on release $releaseVersion is already '
              'rolling out to 10% of devices on ${targetChannel.name}, and a '
              'rollout can only be raised.',
            ),
          ).called(1);
          verifyNever(
            () => logger.info(any(that: contains('shorebird patches rollout'))),
          );
          verifyNoPromotion();
        });

        test(
          'points at patches rollout rather than restarting the rollout',
          () async {
            when(() => argResults['rollout']).thenReturn('25');
            when(() => argResults['flavor']).thenReturn('internal');
            when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
              const ShorebirdYaml(
                appId: appId,
                flavors: {'internal': appId},
              ),
            );

            final result = await runWithOverrides(command.run);

            expect(result, equals(ExitCode.usage.code));
            verify(
              () => logger.err(
                'Patch $patchNumber on release $releaseVersion is already in '
                'channel ${targetChannel.name} (10%), and promoting it again '
                'would restart its rollout.',
              ),
            ).called(1);
            verify(
              () => logger.info(
                'To change its rollout, run: shorebird patches rollout '
                '--release-version $releaseVersion --patch-number $patchNumber '
                '--flavor internal --percentage 25',
              ),
            ).called(1);
            verifyNoPromotion();
          },
        );
      });
    });

    group('when API fetch fails', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));
      });

      test('in --json mode, emits fetch_failed JSON error', () async {
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
        expect(exitCode, equals(ExitCode.software.code));
        expect(json['status'], 'error');
        expect(
          (json['error'] as Map<String, dynamic>)['code'],
          'fetch_failed',
        );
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

      void verifyNoPromotion() {
        verifyNever(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            rolloutSchedule: any(named: 'rolloutSchedule'),
          ),
        );
      }

      setUp(() {
        when(
          () => argResults[rolloutStepsArgName],
        ).thenReturn('1:4h,10:12h,100');
      });

      test('is offered on set-track', () {
        final parsed = SetTrackCommand().argParser.parse([
          '--release-version=1.0.0+1',
          '--patch-number=2',
          '--track=beta',
          '--$rolloutStepsArgName=$rolloutStepsExample',
          '--$pauseWeekendsArgName',
          '--$timezoneArgName=America/New_York',
        ]);
        expect(parsed[rolloutStepsArgName], equals(rolloutStepsExample));
        expect(parsed[pauseWeekendsArgName], isTrue);
        expect(parsed[timezoneArgName], equals('America/New_York'));
      });

      test('promotes the patch on the schedule', () async {
        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: patch.id,
            channel: targetChannel,
            rolloutSchedule: schedule,
          ),
        ).called(1);
        verifyInOrder([
          () => logger.success(
            'Patch $patchNumber on release $releaseVersion '
            'is now in channel ${targetChannel.name} (1%)!',
          ),
          () => logger.info(
            'Its rollout rises on a schedule: 1% for 4h, then 10% for 12h, '
            'then 100%.',
          ),
          () => logger.info(rolloutOlderDevicesNote),
        ]);
      });

      test('passes --$pauseWeekendsArgName and --$timezoneArgName '
          'through', () async {
        when(() => argResults[pauseWeekendsArgName]).thenReturn(true);
        when(
          () => argResults[timezoneArgName],
        ).thenReturn('America/New_York');

        await runWithOverrides(command.run);

        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: patch.id,
            channel: targetChannel,
            rolloutSchedule: const RolloutSchedule(
              steps: [
                RolloutStep(percentage: 1, durationMinutes: 240),
                RolloutStep(percentage: 10, durationMinutes: 720),
                RolloutStep(percentage: 100),
              ],
              pauseWeekends: true,
              timezone: 'America/New_York',
            ),
          ),
        ).called(1);
      });

      test('exits with usage error before fetching when invalid', () async {
        when(() => argResults[rolloutStepsArgName]).thenReturn('100');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            '--$rolloutStepsArgName takes $minRolloutSteps to '
            '$maxRolloutSteps steps (got 1 in "100").',
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.getRelease(
            appId: any(named: 'appId'),
            releaseVersion: any(named: 'releaseVersion'),
          ),
        );
      });

      test('cannot be given with --$rolloutArgName', () async {
        when(() => argResults[rolloutArgName]).thenReturn('10');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            '--$rolloutArgName and --$rolloutStepsArgName are mutually '
            'exclusive: a rollout is either a fixed percentage or a '
            'schedule.',
          ),
        ).called(1);
      });

      group('when the patch is already on the target track', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleasePatches(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenAnswer(
            (_) async => [
              ReleasePatch(
                id: 0,
                number: patchNumber,
                channel: targetChannel.name,
                isRolledBack: false,
                artifacts: const [],
              ),
            ],
          );
        });

        test('points at patches rollout, schedule and all', () async {
          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.usage.code));
          verify(
            () => logger.err(
              'Patch $patchNumber on release $releaseVersion is already in '
              'channel ${targetChannel.name}, and promoting it again would '
              'restart its rollout.',
            ),
          ).called(1);
          verify(
            () => logger.info(
              'To put its rollout on that schedule, run: '
              'shorebird patches rollout '
              '--release-version $releaseVersion '
              '--patch-number $patchNumber '
              '--$rolloutStepsArgName 1:4h,10:12h,100',
            ),
          ).called(1);
          verifyNoPromotion();
        });

        test(
          'points at patches rollout when it is at the first step',
          () async {
            when(
              () => codePushClientWrapper.getReleasePatches(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
              ),
            ).thenAnswer(
              (_) async => [
                ReleasePatch(
                  id: 0,
                  number: patchNumber,
                  channel: targetChannel.name,
                  isRolledBack: false,
                  artifacts: const [],
                  rolloutPercentage: 1,
                ),
              ],
            );

            final result = await runWithOverrides(command.run);

            expect(result, equals(ExitCode.usage.code));
            verify(
              () => logger.err(
                'Patch $patchNumber on release $releaseVersion is already in '
                'channel ${targetChannel.name} (1%), and promoting it again '
                'would restart its rollout.',
              ),
            ).called(1);
            verify(
              () => logger.info(
                'To put its rollout on that schedule, run: '
                'shorebird patches rollout '
                '--release-version $releaseVersion '
                '--patch-number $patchNumber '
                '--$rolloutStepsArgName 1:4h,10:12h,100',
              ),
            ).called(1);
            verifyNoPromotion();
          },
        );
      });
    });

    group('when promotePatch fails', () {
      setUp(() {
        when(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
          ),
        ).thenThrow(ProcessExit(ExitCode.software.code));
      });

      test('in --json mode, emits software_error JSON error', () async {
        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
        expect(exitCode, equals(ExitCode.software.code));
        expect(json['status'], 'error');
        expect(
          (json['error'] as Map<String, dynamic>)['code'],
          'software_error',
        );
      });
    });

    group('--json', () {
      R runJsonMode<R>(R Function() body) {
        return runScoped(
          body,
          values: {
            codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
            isJsonModeRef.overrideWith(() => true),
            loggerRef.overrideWith(() => logger),
            shorebirdEnvRef.overrideWith(() => shorebirdEnv),
            shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          },
        );
      }

      test(
        'emits JSON success with release_version, patch_number, track',
        () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(json['status'], 'success');
          final data = json['data'] as Map<String, dynamic>;
          expect(data['app_id'], appId);
          expect(data['release_version'], releaseVersion);
          expect(data['patch_number'], patchNumber);
          expect(data['track'], targetChannel.name);
          expect(data['changed'], isTrue);
          final patch = data['patch'] as Map<String, dynamic>;
          expect(patch['number'], patchNumber);
          expect(patch['channel'], targetChannel.name);
          expect(patch['rollout_percentage'], 100);
        },
      );

      test('emits the rollout percentage given', () async {
        when(() => argResults['rollout']).thenReturn('10');

        final (:exitCode, :json) = await captureJson(
          () => runJsonMode(command.run),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map<String, dynamic>;
        final patch = data['patch'] as Map<String, dynamic>;
        expect(patch['rollout_percentage'], 10);
      });

      test('emits the rollout schedule given', () async {
        when(
          () => argResults[rolloutStepsArgName],
        ).thenReturn('1:4h,10:12h,100');

        final (:exitCode, :json) = await captureJson(
          () => runJsonMode(command.run),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map<String, dynamic>;
        final patch = data['patch'] as Map<String, dynamic>;
        expect(patch['rollout_percentage'], 1);
        expect(
          patch['rollout_steps'],
          equals([
            {'percentage': 1, 'duration_minutes': 240},
            {'percentage': 10, 'duration_minutes': 720},
            {'percentage': 100},
          ]),
        );
      });

      group('when channel does not exist', () {
        setUp(() {
          when(
            () => codePushClientWrapper.maybeGetChannel(
              appId: any(named: 'appId'),
              name: any(named: 'name'),
            ),
          ).thenAnswer((_) async => null);
        });

        test('emits interactive_prompt_required error', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.usage.code));
          expect(json['status'], 'error');
          expect(
            (json['error'] as Map<String, dynamic>)['code'],
            'interactive_prompt_required',
          );
        });
      });

      group('when release has no patches', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleasePatches(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenAnswer((_) async => []);
        });

        test('emits JSON error envelope', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.usage.code));
          expect(json['status'], 'error');
          expect(
            (json['error'] as Map<String, dynamic>)['code'],
            'usage_error',
          );
        });
      });

      group('when --patch-number is not an integer', () {
        setUp(() {
          when(() => argResults['patch-number']).thenReturn('one');
        });

        test('emits usage_error envelope', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.usage.code));
          expect(json['status'], 'error');
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], 'usage_error');
          expect(error['message'], '"one" is not a valid patch number.');
          expect(
            error['hint'],
            'Patch numbers are integers, e.g. --patch-number 1.',
          );
        });
      });

      group('when track name is empty', () {
        setUp(() {
          when(() => argResults['track']).thenReturn('');
        });

        test('emits usage_error envelope', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.usage.code));
          expect(json['status'], 'error');
          expect(
            (json['error'] as Map<String, dynamic>)['code'],
            'usage_error',
          );
        });
      });

      group('when track name exceeds max length', () {
        setUp(() {
          when(() => argResults['track']).thenReturn('a' * 129);
        });

        test('emits usage_error envelope', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.usage.code));
          expect(json['status'], 'error');
          expect(
            (json['error'] as Map<String, dynamic>)['code'],
            'usage_error',
          );
        });
      });

      group('when patch is already in target channel', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleasePatches(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenAnswer(
            (_) async => [
              ReleasePatch(
                id: 0,
                number: patchNumber,
                channel: targetChannel.name,
                isRolledBack: false,
                artifacts: const [],
              ),
            ],
          );
        });

        test('emits success with changed: false', () async {
          final (:exitCode, :json) = await captureJson(
            () => runJsonMode(command.run),
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(json['status'], 'success');
          final data = json['data'] as Map<String, dynamic>;
          expect(data['app_id'], appId);
          expect(data['release_version'], releaseVersion);
          expect(data['patch_number'], patchNumber);
          expect(data['track'], targetChannel.name);
          expect(data['changed'], isFalse);
          final patch = data['patch'] as Map<String, dynamic>;
          expect(patch['number'], patchNumber);
          expect(patch['channel'], targetChannel.name);
          verifyNever(
            () => codePushClientWrapper.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channel: any(named: 'channel'),
            ),
          );
        });
      });
    });

    group('when patches for several platforms share the number', () {
      const androidPatch = ReleasePatch(
        id: 10,
        number: patchNumber,
        channel: 'stable',
        isRolledBack: false,
        artifacts: [],
        platform: ReleasePlatform.android,
      );
      const iosPatch = ReleasePatch(
        id: 11,
        number: patchNumber,
        channel: 'beta',
        isRolledBack: false,
        artifacts: [],
        platform: ReleasePlatform.ios,
      );

      setUp(() {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async => [androidPatch, iosPatch]);
        when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
        when(() => logger.confirm(any())).thenReturn(true);
      });

      test('with --platforms moves only those platforms', () async {
        when(() => argResults['platforms']).thenReturn(['ios']);

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: iosPatch.id,
            channel: targetChannel,
            platforms: [ReleasePlatform.ios],
          ),
        ).called(1);
        verifyNever(() => logger.confirm(any()));
        verify(
          () => logger.success(
            'Patch $patchNumber on release $releaseVersion is now in channel '
            '${targetChannel.name} (iOS)!',
          ),
        ).called(1);
      });

      test('says so when the platforms given are already there', () async {
        when(() => argResults['platforms']).thenReturn(['android']);
        when(() => argResults['track']).thenReturn('stable');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.info(
            'Patch $patchNumber on release $releaseVersion is already in '
            'channel stable (Android).',
          ),
        ).called(1);
        verifyNever(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        );
      });

      test('moves only the platforms not already on the track, so the '
          "others' rollout does not restart", () async {
        when(() => argResults['platforms']).thenReturn(['android', 'ios']);
        when(() => argResults['track']).thenReturn('stable');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: iosPatch.id,
            channel: targetChannel,
            platforms: [ReleasePlatform.ios],
          ),
        ).called(1);
        verify(
          () => logger.success(
            'Patch $patchNumber on release $releaseVersion is now in channel '
            'stable (iOS)!',
          ),
        ).called(1);
        verify(
          () => logger.info('Android stays in channel stable.'),
        ).called(1);
      });

      test(
        'in --json mode, reports the platform not moved as it was',
        () async {
          when(() => argResults['platforms']).thenReturn(['android', 'ios']);
          when(() => argResults['track']).thenReturn('stable');

          final (:exitCode, :json) = await captureJson(
            () => runScoped(
              command.run,
              values: {
                codePushClientWrapperRef.overrideWith(
                  () => codePushClientWrapper,
                ),
                isJsonModeRef.overrideWith(() => true),
                loggerRef.overrideWith(() => logger),
                shorebirdEnvRef.overrideWith(() => shorebirdEnv),
                shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
              },
            ),
          );

          expect(exitCode, equals(ExitCode.success.code));
          final data = json['data'] as Map<String, dynamic>;
          final patches = (data['patches'] as List)
              .cast<Map<String, dynamic>>();
          expect(
            [for (final p in patches) (p['id'], p['channel'])],
            equals([(androidPatch.id, 'stable'), (iosPatch.id, 'stable')]),
          );
          verify(
            () => codePushClientWrapper.promotePatch(
              appId: appId,
              patchId: iosPatch.id,
              channel: targetChannel,
              platforms: [ReleasePlatform.ios],
            ),
          ).called(1);
        },
      );

      test('names the chosen platforms in the patches rollout hint', () async {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [androidPatch.copyWith(rolloutPercentage: 20), iosPatch],
        );
        when(() => argResults['platforms']).thenReturn(['android']);
        when(() => argResults['track']).thenReturn('stable');
        when(() => argResults['rollout']).thenReturn('50');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.info(
            'To change its rollout, run: shorebird patches rollout '
            '--release-version $releaseVersion --patch-number $patchNumber '
            '--percentage 50 --platforms android',
          ),
        ).called(1);
      });

      test('without --platforms, refuses tracks that differ', () async {
        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err(
            "Patch $patchNumber's platforms are on different tracks, so pass "
            '--platforms to choose which to move.',
          ),
        ).called(1);
        verify(
          () => logger.info(
            'To choose which to change, run:\n'
            '  shorebird set-track --release-version=$releaseVersion '
            '--patch-number=$patchNumber --track=${targetChannel.name} '
            '--platforms=android,ios',
          ),
        ).called(1);
        verifyNever(() => logger.confirm(any()));
        verifyNever(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        );
      });

      test('the suggested command keeps the requested rollout', () async {
        when(() => argResults['rollout']).thenReturn('10');

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.info(
            'To choose which to change, run:\n'
            '  shorebird set-track --release-version=$releaseVersion '
            '--patch-number=$patchNumber --track=${targetChannel.name} '
            '--rollout=10 --platforms=android,ios',
          ),
        ).called(1);
      });

      test('the suggested command keeps the requested schedule', () async {
        when(() => argResults['rollout-steps']).thenReturn('10:1d,50:2d,100');
        when(() => argResults['pause-weekends']).thenReturn(true);

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.info(
            any(
              that: contains(
                '--track=${targetChannel.name} --rollout-steps 10:1d,50:2d,100 '
                '--pause-weekends --platforms=android,ios',
              ),
            ),
          ),
        ).called(1);
      });

      test('without --platforms asks before moving all of them', () async {
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [androidPatch, iosPatch.copyWith(channel: 'stable')],
        );

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.confirm('Move all of them to ${targetChannel.name}?'),
        ).called(1);
        verify(
          () => codePushClientWrapper.promotePatch(
            appId: appId,
            patchId: androidPatch.id,
            channel: targetChannel,
          ),
        ).called(1);
      });

      test('prints each platform and the --platforms command when the '
          'server says they differ', () async {
        when(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        ).thenThrow(
          ApiErrorExit(
            const CodePushConflictException(
              message: 'The platforms differ.',
              response: ErrorResponse(
                code: 'patch_platforms_differ',
                message: 'The platforms differ.',
              ),
            ),
            ExitCode.software.code,
          ),
        );
        // The tracks matched when read, then changed before the promote.
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [androidPatch, iosPatch.copyWith(channel: 'stable')],
        );

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.software.code));
        verifyInOrder([
          () => logger.info('  Android: stable'),
          () => logger.info('  iOS: stable'),
          () => logger.info(
            'To choose which to change, run:\n'
            '  shorebird set-track --release-version=$releaseVersion '
            '--patch-number=$patchNumber --track=${targetChannel.name} '
            '--platforms=android,ios',
          ),
        ]);
      });

      test('in --json mode, reports the server saying they differ without '
          "the server's message", () async {
        when(
          () => codePushClientWrapper.promotePatch(
            appId: any(named: 'appId'),
            patchId: any(named: 'patchId'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        ).thenThrow(
          ApiErrorExit(
            const CodePushConflictException(
              message: 'The platforms differ.',
              response: ErrorResponse(
                code: 'patch_platforms_differ',
                message: 'The platforms differ.',
              ),
            ),
            ExitCode.software.code,
          ),
        );
        // The tracks matched when read, then changed before the promote.
        when(
          () => codePushClientWrapper.getReleasePatches(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer(
          (_) async => [androidPatch, iosPatch.copyWith(channel: 'stable')],
        );

        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );

        expect(exitCode, equals(ExitCode.software.code));
        final error = json['error'] as Map<String, dynamic>;
        expect(error['api_code'], equals('patch_platforms_differ'));
        expect(error['message'], isNot(contains('The platforms differ.')));
        expect(error['hint'], contains('--platforms=android,ios'));
      });
    });

    group('--patch-group', () {
      late CodePushClient codePushClient;
      late Progress progress;

      setUp(() {
        codePushClient = MockCodePushClient();
        progress = MockProgress();
        when(
          () => codePushClientWrapper.codePushClient,
        ).thenReturn(codePushClient);
        when(() => logger.progress(any())).thenReturn(progress);
        when(() => argResults['release-version']).thenReturn(null);
        when(() => argResults['patch-number']).thenReturn(null);
        when(() => argResults['patch-group']).thenReturn('prod');
      });

      test('release-version and patch-number are not mandatory', () {
        expect(
          command.argParser.options['release-version']!.mandatory,
          isFalse,
        );
        expect(command.argParser.options['patch-number']!.mandatory, isFalse);
      });

      test('routes to promotePatchGroup and logs success + warnings', () async {
        when(() => argResults['rollout']).thenReturn('25');
        when(() => argResults['platforms']).thenReturn(['android']);
        when(
          () => codePushClient.promotePatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        ).thenAnswer(
          (_) async => const PromotePatchGroupResponse(
            patchIds: [10, 11],
            channel: 'new-channel',
            releaseVersions: ['1.0.0+1', '1.0.1+2'],
            cacheRefreshFailed: ['1.0.1+2'],
          ),
        );

        final exitCode = await runWithOverrides(command.run);

        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => codePushClient.promotePatchGroup(
            appId: appId,
            groupName: 'prod',
            channel: targetChannel.name,
            rolloutPercentage: 25,
            platforms: [ReleasePlatform.android],
          ),
        ).called(1);
        verify(
          () => logger.success(
            'Promoted latest patches for patch group "prod" '
            '(1.0.0+1, 1.0.1+2) to channel new-channel.',
          ),
        ).called(1);
        verify(() => logger.info(rolloutOlderDevicesNote)).called(1);
        verify(() => logger.warn(any(that: contains('1.0.1+2')))).called(1);
      });

      test('emits JSON envelope in --json mode', () async {
        when(
          () => codePushClient.promotePatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        ).thenAnswer(
          (_) async => const PromotePatchGroupResponse(
            patchIds: [10, 11],
            channel: 'new-channel',
            releaseVersions: ['1.0.0+1', '1.0.1+2'],
          ),
        );

        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );

        expect(exitCode, equals(ExitCode.success.code));
        final data = json['data'] as Map<String, dynamic>;
        expect(data['patch_group'], equals('prod'));
        expect(data['track'], equals('new-channel'));
        expect(data['patch_ids'], equals([10, 11]));
        expect(data['release_versions'], equals(['1.0.0+1', '1.0.1+2']));
      });

      test('rejects --rollout-steps with --patch-group', () async {
        when(() => argResults['rollout-steps']).thenReturn('10%:1h,100%');

        final exitCode = await runWithOverrides(command.run);

        expect(exitCode, equals(ExitCode.usage.code));
        verifyNever(
          () => codePushClient.promotePatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            channel: any(named: 'channel'),
          ),
        );
      });

      test('reports CodePushException on protected track conflict', () async {
        when(
          () => codePushClient.promotePatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            channel: any(named: 'channel'),
            rolloutPercentage: any(named: 'rolloutPercentage'),
            platforms: any(named: 'platforms'),
          ),
        ).thenThrow(
          const CodePushConflictException(
            message: 'Approval required for protected track.',
            response: ErrorResponse(
              code: 'approval_required',
              message: 'Approval required for protected track.',
            ),
          ),
        );

        final (:exitCode, :json) = await captureJson(
          () => runScoped(
            command.run,
            values: {
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );

        expect(exitCode, equals(ExitCode.software.code));
        final error = json['error'] as Map<String, dynamic>;
        expect(error['api_code'], equals('approval_required'));
        expect(error['message'], contains('Approval required'));
      });
    });
  });
}

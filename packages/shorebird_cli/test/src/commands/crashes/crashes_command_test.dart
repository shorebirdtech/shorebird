// cspell:words SIGABRT SIGBUS SIGSEGV SIGSYS symbolicated unsymbolicated vmcode

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/commands/crashes/crashes.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../mocks.dart';

class _MockCrashApiClient extends Mock implements CrashApiClient {}

void main() {
  useTempWorkingDirectory();

  const appId = 'test-app-id';
  const shorebirdYaml = ShorebirdYaml(appId: appId);
  final seenAt = DateTime.utc(2026, 12, 10, 2);

  final sampleGroup = CrashGroupSummary(
    id: 55,
    releaseId: 7,
    releaseVersion: '1.2.3+4',
    platform: 'ios',
    patchNumber: 1,
    signature: 'sig-native',
    title: 'SIGSEGV in libapp',
    frames: const [
      CrashStackFrame(
        imageKind: 'release',
        pcOffset: 0x2000,
        symbol: 'CheckoutPage.submit',
      ),
      CrashStackFrame(imageKind: 'vmcode', pcOffset: 0x400),
    ],
    eventCount: 12,
    firstSeenAt: DateTime.utc(2026, 12, 9, 1),
    lastSeenAt: seenAt,
  );

  final sampleSummary = CrashSummary(
    totalEvents: 42,
    groupCount: 3,
    symbolicatedEvents: 40,
    launchCount: 10000,
    crashRateBasisPoints: 42,
    lastCrashAt: seenAt,
    capStatus: const CrashCapStatus(
      dailyCount: 12,
      dailyCap: 1000,
      monthlyCount: 42,
      monthlyCap: 10000,
      isDailyCapReached: false,
      isMonthlyCapReached: false,
      isCapReached: false,
    ),
  );

  final sampleDetail = CrashGroupDetail(
    group: sampleGroup,
    recentEvents: [
      CrashEvent(
        id: 9001,
        releaseId: 7,
        platform: 'ios',
        patchNumber: 1,
        arch: 'arm64',
        signal: 11,
        rawFrames: const [
          CrashStackFrame(imageKind: 'release', pcOffset: 0x2000),
        ],
        symbolicatedFrames: const [
          CrashStackFrame(
            imageKind: 'release',
            pcOffset: 0x2000,
            symbol: 'CheckoutPage.submit',
          ),
        ],
        isSymbolicated: true,
        occurredAt: DateTime.utc(2026, 12, 10, 1, 59),
        createdAt: seenAt,
      ),
      CrashEvent(
        id: 9000,
        releaseId: 7,
        platform: 'android',
        patchNumber: 0,
        arch: 'arm64-v8a',
        exceptionClassId: 42,
        rawFrames: const [
          CrashStackFrame(imageKind: 'vmcode', pcOffset: 0x400),
        ],
        isSymbolicated: false,
        occurredAt: DateTime.utc(2026, 12, 9, 1),
        createdAt: DateTime.utc(2026, 12, 9, 1, 1),
      ),
    ],
  );

  group('crash_formatting', () {
    test('formats POSIX signals across Darwin and Linux tables', () {
      expect(formatPosixSignal(11, platform: 'ios'), equals('SIGSEGV (11)'));
      expect(formatPosixSignal(6, platform: 'android'), equals('SIGABRT (6)'));
      expect(formatPosixSignal(10, platform: 'ios'), equals('SIGBUS (10)'));
      expect(formatPosixSignal(7, platform: 'android'), equals('SIGBUS (7)'));
      expect(formatPosixSignal(12, platform: 'macos'), equals('SIGSYS (12)'));
      expect(formatPosixSignal(31, platform: 'linux'), equals('SIGSYS (31)'));
      expect(formatPosixSignal(99), equals('signal 99'));
    });

    test('formats crash rate, patch label, and stack frames', () {
      expect(formatCrashRate(null), equals('n/a'));
      expect(formatCrashRate(42), equals('0.42%'));
      expect(formatPatchLabel(0), equals('base'));
      expect(formatPatchLabel(3), equals('patch 3'));
      expect(
        formatStackFrame(
          0,
          const CrashStackFrame(
            imageKind: 'release',
            pcOffset: 0x2000,
            symbol: 'main',
          ),
        ),
        equals('  #0  main (release+0x2000)'),
      );
      expect(
        formatStackFrame(
          1,
          const CrashStackFrame(imageKind: 'vmcode', pcOffset: 0x400),
        ),
        equals('  #1  <unsymbolicated> (vmcode+0x400)'),
      );
    });
  });

  group(CrashesCommand, () {
    test('is hidden from top-level help', () {
      expect(CrashesCommand().hidden, isTrue);
    });

    test('registers list as default subcommand and view subcommand', () {
      final command = CrashesCommand();
      expect(command.name, equals('crashes'));
      expect(command.defaultSubcommand, equals('list'));
      expect(command.usesPinnedFlutter, isFalse);
      expect(command.subcommands.keys, containsAll(['list', 'view']));

      final runner = ShorebirdCliCommandRunner();
      expect(
        runner.withDefaultSubcommand(['crashes']),
        equals(['crashes', 'list']),
      );
      expect(
        runner.withDefaultSubcommand(['crashes', '--platform', 'ios']),
        equals(['crashes', 'list', '--platform', 'ios']),
      );
    });
  });

  group(CrashesListCommand, () {
    late ArgResults argResults;
    late CrashApiClient crashApiClient;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late CrashesListCommand command;

    R runWithOverrides<R>(R Function() body, {bool jsonMode = false}) =>
        runScoped(
          body,
          values: {
            crashApiClientRef.overrideWith(() => crashApiClient),
            isJsonModeRef.overrideWith(() => jsonMode),
            loggerRef.overrideWith(() => logger),
            shorebirdEnvRef.overrideWith(() => shorebirdEnv),
            shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          },
        );

    setUp(() {
      argResults = MockArgResults();
      crashApiClient = _MockCrashApiClient();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();
      command = CrashesListCommand()..testArgResults = argResults;

      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults['app-id']).thenReturn(null);
      when(() => argResults['flavor']).thenReturn(null);
      when(() => argResults['platform']).thenReturn(null);
      when(() => argResults['release-id']).thenReturn(null);
      when(() => argResults['patch-number']).thenReturn(null);
      when(() => argResults['limit']).thenReturn(null);
      when(() => argResults['cursor']).thenReturn(null);
      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
          checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => crashApiClient.getSummary(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
        ),
      ).thenAnswer((_) async => sampleSummary);
      when(
        () => crashApiClient.getGroups(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          patchNumber: any(named: 'patchNumber'),
          perPage: any(named: 'perPage'),
          cursor: any(named: 'cursor'),
        ),
      ).thenAnswer(
        (_) async => CrashGroupsPage(
          groups: [sampleGroup],
          nextCursor: 'cursor-2',
        ),
      );
    });

    test(
      'renders summary, symbolicated stack frames, and next cursor',
      () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.info(
            any(that: allOf(contains('42 events'), contains('0.42%'))),
          ),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('CheckoutPage.submit'))),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('<unsymbolicated>'))),
        ).called(1);
        verify(
          () => logger.info(
            'Next page: shorebird crashes list --cursor cursor-2',
          ),
        ).called(1);
      },
    );

    test('renders empty state when there are no crash groups', () async {
      when(
        () => crashApiClient.getGroups(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
          patchNumber: any(named: 'patchNumber'),
          perPage: any(named: 'perPage'),
          cursor: any(named: 'cursor'),
        ),
      ).thenAnswer((_) async => const CrashGroupsPage(groups: []));

      final result = await runWithOverrides(command.run);
      expect(result, equals(ExitCode.success.code));
      verify(() => logger.info('No crash groups found.')).called(1);
    });

    test('forwards filter options to CrashApiClient', () async {
      when(() => argResults['app-id']).thenReturn('explicit-app');
      when(() => argResults['platform']).thenReturn('ios');
      when(() => argResults['release-id']).thenReturn('7');
      when(() => argResults['patch-number']).thenReturn('1');
      when(() => argResults['limit']).thenReturn('25');
      when(() => argResults['cursor']).thenReturn('cursor-1');

      final result = await runWithOverrides(command.run);
      expect(result, equals(ExitCode.success.code));
      verify(
        () => crashApiClient.getSummary(
          appId: 'explicit-app',
          releaseId: 7,
          platform: 'ios',
        ),
      ).called(1);
      verify(
        () => crashApiClient.getGroups(
          appId: 'explicit-app',
          releaseId: 7,
          platform: 'ios',
          patchNumber: 1,
          perPage: 25,
          cursor: 'cursor-1',
        ),
      ).called(1);
    });

    test(
      'emits --json envelope with summary, groups, and next_cursor',
      () async {
        final (:exitCode, :json) = await captureJson(
          () => runWithOverrides(command.run, jsonMode: true),
        );
        expect(exitCode, equals(ExitCode.success.code));
        expect(json['status'], equals('success'));
        final data = json['data'] as Map<String, dynamic>;
        expect(data['app_id'], equals(appId));
        expect(data['next_cursor'], equals('cursor-2'));
        expect((data['groups'] as List<dynamic>).length, equals(1));
      },
    );

    test('returns usage error on invalid numeric options', () async {
      when(() => argResults['limit']).thenReturn('0');
      final result = await runWithOverrides(command.run);
      expect(result, equals(ExitCode.usage.code));
      verify(() => logger.err(any(that: contains('--limit')))).called(1);
    });

    test('reports API errors in text and --json modes', () async {
      when(
        () => crashApiClient.getSummary(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          platform: any(named: 'platform'),
        ),
      ).thenThrow(const CodePushException(message: 'Forbidden'));

      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.software.code),
      );

      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, jsonMode: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['status'], equals('error'));
    });
  });

  group(CrashesViewCommand, () {
    late ArgResults argResults;
    late CrashApiClient crashApiClient;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late CrashesViewCommand command;

    R runWithOverrides<R>(R Function() body, {bool jsonMode = false}) =>
        runScoped(
          body,
          values: {
            crashApiClientRef.overrideWith(() => crashApiClient),
            isJsonModeRef.overrideWith(() => jsonMode),
            loggerRef.overrideWith(() => logger),
            shorebirdEnvRef.overrideWith(() => shorebirdEnv),
            shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          },
        );

    setUp(() {
      argResults = MockArgResults();
      crashApiClient = _MockCrashApiClient();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();
      command = CrashesViewCommand()..testArgResults = argResults;

      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults.rest).thenReturn(['55']);
      when(() => argResults['app-id']).thenReturn(null);
      when(() => argResults['flavor']).thenReturn(null);
      when(() => argResults['events-limit']).thenReturn(null);
      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
          checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => crashApiClient.getGroup(
          appId: any(named: 'appId'),
          groupId: any(named: 'groupId'),
          eventsLimit: any(named: 'eventsLimit'),
        ),
      ).thenAnswer((_) async => sampleDetail);
    });

    test(
      'renders symbolicated stacks and POSIX signal in text output',
      () async {
        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.info(any(that: contains('Group #55:'))),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('signal: SIGSEGV (11)'))),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('exception_class_id: 42'))),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('CheckoutPage.submit'))),
        ).called(2);
      },
    );

    test('emits --json envelope with group and recent_events signal', () async {
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, jsonMode: true),
      );
      expect(exitCode, equals(ExitCode.success.code));
      expect(json['status'], equals('success'));
      final data = json['data'] as Map<String, dynamic>;
      expect(data['app_id'], equals(appId));
      final events = data['recent_events'] as List<dynamic>;
      expect((events.first as Map<String, dynamic>)['signal'], equals(11));
    });

    test('validates group ID and --events-limit', () async {
      when(() => argResults.rest).thenReturn([]);
      expect(await runWithOverrides(command.run), equals(ExitCode.usage.code));

      when(() => argResults.rest).thenReturn(['abc']);
      expect(await runWithOverrides(command.run), equals(ExitCode.usage.code));

      when(() => argResults.rest).thenReturn(['55']);
      when(() => argResults['events-limit']).thenReturn('200');
      expect(await runWithOverrides(command.run), equals(ExitCode.usage.code));
    });

    test('reports API errors in text and --json modes', () async {
      when(
        () => crashApiClient.getGroup(
          appId: any(named: 'appId'),
          groupId: any(named: 'groupId'),
          eventsLimit: any(named: 'eventsLimit'),
        ),
      ).thenThrow(CodePushNotFoundException(message: 'Group not found'));

      expect(
        await runWithOverrides(command.run),
        equals(ExitCode.software.code),
      );

      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, jsonMode: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['status'], equals('error'));
    });
  });
}

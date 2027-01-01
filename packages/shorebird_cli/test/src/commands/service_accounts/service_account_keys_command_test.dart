import 'dart:convert';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/commands/confirm_delete.dart';
import 'package:shorebird_cli/src/commands/service_accounts/service_accounts.dart';
import 'package:shorebird_cli/src/interactive_mode.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import 'service_account_fixtures.dart';

void main() {
  useTempWorkingDirectory();

  late ServiceAccountTestContext context;

  setUp(() => context = ServiceAccountTestContext());

  group(ServiceAccountKeysListCommand, () {
    test('prints one line per key', () async {
      expect(
        await context.runCommand(ServiceAccountKeysListCommand(), [
          'release-bot',
          '--org-id',
          '42',
        ]),
        context.ok,
      );
      expect(context.infoLines, [
        '12  ci  created 2026-10-01  expires 2027-10-01  last used never',
      ]);
    });

    test('says when there are none', () async {
      when(
        () => context.wrapper.getServiceAccountKeys(
          organizationId: 42,
          serviceAccountId: 383,
        ),
      ).thenAnswer((_) async => []);
      await context.runCommand(ServiceAccountKeysListCommand(), [
        'release-bot',
        '--org-id',
        '42',
      ]);
      expect(context.infoLines, ['"release-bot" has no keys.']);
    });

    test('--json emits the keys', () async {
      final (:exitCode, :json) = await captureJson(
        () => context.runCommand(ServiceAccountKeysListCommand(), [
          'release-bot',
          '--org-id',
          '42',
        ], json: true),
      );
      expect(exitCode, context.ok);
      expect((json['data'] as Map)['keys'], hasLength(1));
    });
  });

  group(ServiceAccountKeysRevokeCommand, () {
    setUp(() {
      when(
        () => context.wrapper.revokeServiceAccountKey(
          organizationId: 42,
          serviceAccountId: 383,
          keyId: 12,
        ),
      ).thenAnswer((_) async {});
    });

    test('revokes the key with --yes', () async {
      expect(
        await context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '12',
          '--yes',
          '--org-id',
          '42',
        ]),
        context.ok,
      );
      verify(
        () => context.logger.success('Revoked key 12 ("ci") of "release-bot".'),
      ).called(1);
    });

    test('asks for the key id and lists the keys', () async {
      expect(
        await context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '--org-id',
          '42',
        ]),
        ExitCode.usage.code,
      );
      verify(
        () => context.logger.err(
          'Name the key to revoke: shorebird service-accounts keys revoke '
          'release-bot <key id>.',
        ),
      ).called(1);
      verify(
        () => context.logger.info('Keys of "release-bot": 12 ("ci").'),
      ).called(1);
    });

    test('names an unknown key', () async {
      expect(
        await context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '13',
          '--yes',
          '--org-id',
          '42',
        ]),
        ExitCode.usage.code,
      );
      verify(
        () => context.logger.err('"release-bot" has no key 13.'),
      ).called(1);
    });

    test('needs --yes when it cannot prompt', () async {
      expect(
        await context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '12',
          '--org-id',
          '42',
        ]),
        ExitCode.usage.code,
      );
      verifyNever(
        () => context.wrapper.revokeServiceAccountKey(
          organizationId: any(named: 'organizationId'),
          serviceAccountId: any(named: 'serviceAccountId'),
          keyId: any(named: 'keyId'),
        ),
      );
    });

    test('revokes nothing when the user declines', () async {
      when(() => context.env.canAcceptUserInput).thenReturn(true);
      when(
        () => context.logger.confirm(any(), hint: any(named: 'hint')),
      ).thenReturn(false);
      await expectLater(
        context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '12',
          '--org-id',
          '42',
        ]),
        throwsA(isA<PromptDeclinedExit>()),
      );
      verifyNever(
        () => context.wrapper.revokeServiceAccountKey(
          organizationId: any(named: 'organizationId'),
          serviceAccountId: any(named: 'serviceAccountId'),
          keyId: any(named: 'keyId'),
        ),
      );
    });

    test(
      '--json without --yes reports one error and revokes nothing',
      () async {
        final (:exitCode, :json) = await captureJson(
          () => context.runCommand(ServiceAccountKeysRevokeCommand(), [
            'release-bot',
            '12',
            '--org-id',
            '42',
          ], json: true),
        );
        expect(exitCode, ExitCode.usage.code);
        expect((json['error'] as Map)['message'], yesRequiredMessage);
        verifyNever(
          () => context.wrapper.revokeServiceAccountKey(
            organizationId: any(named: 'organizationId'),
            serviceAccountId: any(named: 'serviceAccountId'),
            keyId: any(named: 'keyId'),
          ),
        );
      },
    );

    test('rejects a third argument before any request', () async {
      expect(
        await context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '12',
          '13',
          '--yes',
        ]),
        ExitCode.usage.code,
      );
      verify(
        () => context.logger.err('Too many arguments: release-bot 12 13.'),
      ).called(1);
      verifyNever(() => context.wrapper.getOrganizationMemberships());
    });

    test('does not take --confirm-name', () {
      expect(
        ServiceAccountKeysRevokeCommand().argParser.options,
        isNot(contains('confirm-name')),
      );
    });

    test('--json emits what it revoked', () async {
      final (:exitCode, :json) = await captureJson(
        () => context.runCommand(ServiceAccountKeysRevokeCommand(), [
          'release-bot',
          '12',
          '--yes',
          '--org-id',
          '42',
        ], json: true),
      );
      expect(exitCode, context.ok);
      expect(json['data'], {'service_account_id': 383, 'key_id': 12});
    });
  });

  group(ServiceAccountKeysCreateCommand, () {
    const args = ['release-bot', '--name', 'github', '--org-id', '42'];

    void stubCreate({required int? expiresInDays, DateTime? expiresAt}) {
      when(
        () => context.wrapper.createServiceAccountKey(
          organizationId: 42,
          serviceAccountId: 383,
          name: 'github',
          expiresInDays: expiresInDays,
        ),
      ).thenAnswer(
        (_) async => CreateServiceAccountKeyResponse(
          apiKey: 'sb_api_test',
          id: 13,
          name: 'github',
          createdAt: DateTime.utc(2026, 12, 29),
          lastUsedAt: null,
          expiresAt: expiresAt,
          scopes: const ['api'],
        ),
      );
    }

    void verifyNothingCreated() => verifyNever(
      () => context.wrapper.createServiceAccountKey(
        organizationId: any(named: 'organizationId'),
        serviceAccountId: any(named: 'serviceAccountId'),
        name: any(named: 'name'),
        expiresInDays: any(named: 'expiresInDays'),
      ),
    );

    /// Runs the command, returning what it wrote to stdout, to stderr and to
    /// the run's log file.
    Future<({int exitCode, List<String> out, String err, String log})> create(
      List<String> args, {
      bool json = false,
    }) async {
      final directory = Directory.systemTemp.createTempSync();
      addTearDown(() => directory.deleteSync(recursive: true));
      final logFile = File(p.join(directory.path, 'run.log'))..createSync();
      final out = <String>[];
      final err = <String>[];
      final realStdout = stdout;
      final realStderr = stderr;
      final exitCode = await IOOverrides.runZoned(
        () => context.runCommand(
          ServiceAccountKeysCreateCommand(),
          args,
          json: json,
        ),
        stdout: () => LoggingStdout(
          baseStdOut: CapturingStdout(baseStdOut: realStdout, captured: out),
          logFile: logFile,
        ),
        stderr: () => LoggingStdout(
          baseStdOut: CapturingStdout(baseStdOut: realStderr, captured: err),
          logFile: logFile,
        ),
      );
      return (
        exitCode: exitCode,
        out: out,
        err: err.join('\n'),
        log: logFile.readAsStringSync(),
      );
    }

    setUp(() {
      when(() => context.logger.level).thenReturn(Level.info);
      stubCreate(expiresInDays: 365, expiresAt: DateTime.utc(2027, 12, 29));
    });

    test('keeps the command runner off stdout', () {
      expect(ServiceAccountKeysCreateCommand().reservesStdout, isTrue);
    });

    test('prints only the key to stdout, for 1 year by default', () async {
      final result = await create(args);
      expect(result.exitCode, context.ok);
      expect(result.out, ['sb_api_test']);
      expect(
        result.err,
        allOf(
          contains(
            'Created key 13 ("github") for "release-bot" '
            '(expires 2027-12-29).',
          ),
          contains(
            'it is shown only once. If it is lost, revoke it: shorebird '
            'service-accounts keys revoke id:383 13 --org-id 42',
          ),
          isNot(contains('sb_api_test')),
        ),
      );
    });

    test("leaves the key out of the run's log file", () async {
      for (final json in [false, true]) {
        final result = await create(args, json: json);
        expect(result.out.single, contains('sb_api_test'));
        expect(result.log, isNot(contains('sb_api_test')));
      }
    });

    test('sends --expires-in-days', () async {
      stubCreate(expiresInDays: 90, expiresAt: DateTime.utc(2027, 3, 29));
      final result = await create([...args, '--expires-in-days', '90']);
      expect(result.out, ['sb_api_test']);
      expect(result.err, contains('expires 2027-03-29'));
    });

    test('makes a key that never expires only when asked', () async {
      stubCreate(expiresInDays: null);
      final result = await create([...args, '--expires-in-days', 'never']);
      expect(result.out, ['sb_api_test']);
      expect(result.err, contains('(never expires)'));
    });

    test('--json emits the key', () async {
      final result = await create(args, json: true);
      expect(result.exitCode, context.ok);
      final json = jsonDecode(result.out.single) as Map<String, dynamic>;
      expect(json['data'], {
        'service_account_id': 383,
        'id': 13,
        'name': 'github',
        'api_key': 'sb_api_test',
        'created_at': '2026-12-29T00:00:00.000Z',
        'expires_at': '2027-12-29T00:00:00.000Z',
      });
    });

    test('rejects an expiration out of range before any request', () async {
      for (final days in ['0', '366', '-1', '0x10', 'soon', '']) {
        final result = await create([...args, '--expires-in-days=$days']);
        expect(result.exitCode, ExitCode.usage.code);
        expect(result.out, isEmpty);
        expect(
          result.err,
          contains('--expires-in-days must be from 1 to 365, or "never".'),
        );
      }
      verifyNever(() => context.wrapper.getOrganizationMemberships());
      verifyNothingCreated();
    });

    test('needs a name that is not blank', () async {
      for (final nameArgs in [
        <String>[],
        ['--name', ' '],
      ]) {
        final result = await create(['release-bot', ...nameArgs]);
        expect(result.exitCode, ExitCode.usage.code);
        expect(result.out, isEmpty);
        expect(result.err, contains('Name the key with --name'));
      }
      verifyNever(() => context.wrapper.getOrganizationMemberships());
      verifyNothingCreated();
    });

    test('creates nothing for an unknown account', () async {
      final result = await create(['other', ...args.skip(1)]);
      expect(result.exitCode, ExitCode.usage.code);
      expect(result.out, isEmpty);
      verifyNothingCreated();
    });

    test('--json writes to the sink the command runner binds', () async {
      // Under --json the runner makes stdout stderr, and keeps the real
      // stdout, which copies to the log file, in jsonSinkRef.
      final directory = Directory.systemTemp.createTempSync();
      addTearDown(() => directory.deleteSync(recursive: true));
      final logFile = File(p.join(directory.path, 'run.log'))..createSync();
      final sink = <String>[];
      final redirected = <String>[];
      final realStdout = stdout;
      final exitCode = await captureStdout(
        () => runScoped(
          () => context.runCommand(
            ServiceAccountKeysCreateCommand(),
            args,
            json: true,
          ),
          values: {
            jsonSinkRef.overrideWith(
              () => LoggingStdout(
                baseStdOut: CapturingStdout(
                  baseStdOut: realStdout,
                  captured: sink,
                ),
                logFile: logFile,
              ),
            ),
          },
        ),
        captured: redirected,
      );
      expect(exitCode, context.ok);
      expect(sink.single, contains('sb_api_test'));
      expect(redirected.join(), isNot(contains('sb_api_test')));
      expect(logFile.readAsStringSync(), isNot(contains('sb_api_test')));
    });

    void stubFailure(ProcessExit error) => when(
      () => context.wrapper.createServiceAccountKey(
        organizationId: 42,
        serviceAccountId: 383,
        name: 'github',
        expiresInDays: 365,
      ),
    ).thenThrow(error);

    ApiErrorExit apiError(int statusCode) => ApiErrorExit(
      CodePushException(message: 'No.', statusCode: statusCode),
      ExitCode.software.code,
    );

    test('says which sign-in it needs when forbidden', () async {
      stubFailure(apiError(HttpStatus.forbidden));
      final result = await create(args, json: true);
      expect(result.err, contains('with SHOREBIRD_TOKEN unset'));
      expect(result.err, isNot(contains('may have been created')));
    });

    test('says a key may exist unless the server refused', () async {
      const warning =
          'A key may have been created anyway. Check before retrying: '
          'shorebird service-accounts keys list id:383 --org-id 42';
      for (final error in [
        ProcessExit(ExitCode.software.code),
        apiError(HttpStatus.created),
        apiError(HttpStatus.badGateway),
      ]) {
        stubFailure(error);
        expect((await create(args, json: true)).err, contains(warning));
      }
      stubFailure(apiError(HttpStatus.badRequest));
      expect(
        (await create(args, json: true)).err,
        isNot(contains(warning)),
      );
    });

    test('reports a failed request', () async {
      stubFailure(ProcessExit(ExitCode.software.code));
      final result = await create(args, json: true);
      expect(result.exitCode, ExitCode.software.code);
      final json = jsonDecode(result.out.single) as Map<String, dynamic>;
      expect(
        (json['error'] as Map)['message'],
        'Failed to create a key for "release-bot".',
      );
    });
  });
}

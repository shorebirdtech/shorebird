import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/patch_groups/patch_groups.dart';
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

void main() {
  useTempWorkingDirectory();
  const appId = 'test-app-id';
  const groupName = 'production';
  final release = Release(
    id: 42,
    appId: appId,
    version: '1.0.0+1',
    flutterRevision: 'abc123',
    platforms: const {},
    createdAt: DateTime(2026, 1, 15),
    updatedAt: DateTime(2026, 1, 15),
  );
  final patchGroup = PatchGroup(
    id: 1,
    appId: appId,
    name: groupName,
    createdAt: DateTime(2026, 1, 15),
    releases: [release],
  );

  late CodePushClientWrapper client;
  late ShorebirdLogger logger;
  late ShorebirdEnv env;
  late ShorebirdValidator validator;
  late Progress progress;

  R scoped<R>(R Function() body, {bool json = false}) => runScoped(
    body,
    values: {
      codePushClientWrapperRef.overrideWith(() => client),
      isJsonModeRef.overrideWith(() => json),
      loggerRef.overrideWith(() => logger),
      shorebirdEnvRef.overrideWith(() => env),
      shorebirdValidatorRef.overrideWith(() => validator),
    },
  );

  setUp(() {
    client = MockCodePushClientWrapper();
    logger = MockShorebirdLogger();
    env = MockShorebirdEnv();
    validator = MockShorebirdValidator();
    progress = MockProgress();
    when(() => logger.progress(any())).thenReturn(progress);
    when(
      () => env.getShorebirdYaml(),
    ).thenReturn(const ShorebirdYaml(appId: appId));
    when(
      () => validator.validatePreconditions(
        checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
        checkShorebirdInitialized: any(named: 'checkShorebirdInitialized'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => client.getPatchGroups(appId: any(named: 'appId')),
    ).thenAnswer((_) async => [patchGroup]);
    when(
      () => client.getPatchGroup(
        appId: any(named: 'appId'),
        groupName: any(named: 'groupName'),
      ),
    ).thenAnswer((_) async => patchGroup);
    when(
      () => client.addReleasesToPatchGroup(
        appId: any(named: 'appId'),
        groupName: any(named: 'groupName'),
        releaseIds: any(named: 'releaseIds'),
        releaseVersions: any(named: 'releaseVersions'),
      ),
    ).thenAnswer((_) async => patchGroup);
    when(
      () => client.removeReleaseFromPatchGroup(
        appId: any(named: 'appId'),
        groupName: any(named: 'groupName'),
        releaseId: any(named: 'releaseId'),
      ),
    ).thenAnswer((_) async {});
  });

  test('registers patch-groups subcommands', () {
    final runner = ShorebirdCliCommandRunner();
    expect(runner.commands.keys, contains('patch-groups'));
    final command = runner.commands['patch-groups']!;
    expect(
      command.subcommands.keys,
      containsAll(['add', 'info', 'list', 'remove']),
    );
  });

  group('list', () {
    test('fetches groups and prints them', () async {
      final command = scoped(PatchGroupsListCommand.new)
        ..testArgResults = MockArgResults();
      when(() => command.testArgResults!['app-id']).thenReturn(appId);
      when(() => command.testArgResults!['flavor']).thenReturn(null);
      when(() => command.testArgResults!.wasParsed(any())).thenReturn(false);
      final result = await scoped(command.run);
      expect(result, ExitCode.success.code);
      verify(() => client.getPatchGroups(appId: appId)).called(1);
      verify(() => logger.info(any(that: contains(groupName)))).called(1);
    });

    test('emits JSON success', () async {
      final command = scoped(PatchGroupsListCommand.new)
        ..testArgResults = MockArgResults();
      when(() => command.testArgResults!['app-id']).thenReturn(appId);
      when(() => command.testArgResults!['flavor']).thenReturn(null);
      when(() => command.testArgResults!.wasParsed(any())).thenReturn(false);
      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.success.code);
      expect(json['status'], 'success');
      expect((json['data'] as Map)['patch_groups'], hasLength(1));
    });
  });

  group('info', () {
    test('requires --name', () {
      expect(
        PatchGroupsInfoCommand().argParser.options['name']!.mandatory,
        isTrue,
      );
    });

    test('rejects a blank name before fetching', () async {
      final command = scoped(PatchGroupsInfoCommand.new)
        ..testArgResults = MockArgResults()
        ..testRunner = ShorebirdCliCommandRunner();
      when(() => command.testArgResults!['name']).thenReturn('  ');

      await expectLater(scoped(command.run), throwsA(isA<UsageException>()));
      verifyZeroInteractions(client);
    });

    test('fetches the named group and emits JSON', () async {
      final command = scoped(PatchGroupsInfoCommand.new)
        ..testArgResults = MockArgResults();
      when(() => command.testArgResults!['name']).thenReturn(groupName);
      when(() => command.testArgResults!['app-id']).thenReturn(appId);
      when(() => command.testArgResults!['flavor']).thenReturn(null);
      when(() => command.testArgResults!.wasParsed(any())).thenReturn(false);
      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.success.code);
      expect(json['status'], 'success');
      expect((json['data'] as Map)['patch_group'], patchGroup.toJson());
      verify(
        () => client.getPatchGroup(appId: appId, groupName: groupName),
      ).called(1);
    });
  });

  group('add', () {
    ArgResults stubAddArgs({
      String name = groupName,
      List<String> releaseVersions = const ['1.0.0+1'],
    }) {
      final args = MockArgResults();
      when(() => args['name']).thenReturn(name);
      when(() => args['release-version']).thenReturn(releaseVersions);
      when(() => args['app-id']).thenReturn(appId);
      when(() => args['flavor']).thenReturn(null);
      when(() => args.wasParsed(any())).thenReturn(false);
      return args;
    }

    test('requires --name and has a description', () {
      final command = PatchGroupsAddCommand();
      expect(command.argParser.options['name']!.mandatory, isTrue);
      expect(command.description, isNotEmpty);
    });

    test('rejects blank --name, missing, or blank --release-version', () async {
      for (final args in [
        stubAddArgs(name: '  '),
        stubAddArgs(releaseVersions: const []),
        stubAddArgs(releaseVersions: const ['1.0.0+1', '  ']),
      ]) {
        final command = scoped(PatchGroupsAddCommand.new)
          ..testArgResults = args
          ..testRunner = ShorebirdCliCommandRunner();
        await expectLater(scoped(command.run), throwsA(isA<UsageException>()));
      }
      verifyZeroInteractions(client);
    });

    test('adds trimmed unique release versions and logs success', () async {
      final command = scoped(PatchGroupsAddCommand.new)
        ..testArgResults = stubAddArgs(
          releaseVersions: const [' 1.0.0+1 ', '1.0.0+1', '1.0.0+2'],
        );
      final result = await scoped(command.run);
      expect(result, ExitCode.success.code);
      verify(
        () => client.addReleasesToPatchGroup(
          appId: appId,
          groupName: groupName,
          releaseVersions: ['1.0.0+1', '1.0.0+2'],
        ),
      ).called(1);
      verify(() => logger.success(any(that: contains(groupName)))).called(1);
    });

    test('emits JSON success and API errors', () async {
      final command = scoped(PatchGroupsAddCommand.new)
        ..testArgResults = stubAddArgs();
      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.success.code);
      expect(json['status'], 'success');
      expect((json['data'] as Map)['patch_group'], patchGroup.toJson());

      when(
        () => client.addReleasesToPatchGroup(
          appId: any(named: 'appId'),
          groupName: any(named: 'groupName'),
          releaseVersions: any(named: 'releaseVersions'),
        ),
      ).thenThrow(
        ApiErrorExit(
          const CodePushException(message: 'Group limit exceeded'),
          ExitCode.software.code,
        ),
      );
      final err = await captureJson(() => scoped(command.run, json: true));
      expect(err.exitCode, ExitCode.software.code);
      expect(err.json['status'], 'error');
      expect(
        (err.json['error'] as Map)['message'],
        contains('Group limit exceeded'),
      );
    });
  });

  group('remove', () {
    ArgResults stubRemoveArgs({
      String name = groupName,
      String releaseVersion = '1.0.0+1',
    }) {
      final args = MockArgResults();
      when(() => args['name']).thenReturn(name);
      when(() => args['release-version']).thenReturn(releaseVersion);
      when(() => args['app-id']).thenReturn(appId);
      when(() => args['flavor']).thenReturn(null);
      when(() => args.wasParsed(any())).thenReturn(false);
      return args;
    }

    test('requires --name and --release-version and has a description', () {
      final command = PatchGroupsRemoveCommand();
      expect(command.argParser.options['name']!.mandatory, isTrue);
      expect(command.argParser.options['release-version']!.mandatory, isTrue);
      expect(command.description, isNotEmpty);
    });

    test('rejects blank --name or --release-version before fetching', () async {
      for (final args in [
        stubRemoveArgs(name: '  '),
        stubRemoveArgs(releaseVersion: '  '),
      ]) {
        final command = scoped(PatchGroupsRemoveCommand.new)
          ..testArgResults = args
          ..testRunner = ShorebirdCliCommandRunner();
        await expectLater(scoped(command.run), throwsA(isA<UsageException>()));
      }
      verifyZeroInteractions(client);
    });

    test('reports an error when the release is not in the group', () async {
      final command = scoped(PatchGroupsRemoveCommand.new)
        ..testArgResults = stubRemoveArgs(releaseVersion: '2.0.0+1');
      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.usage.code);
      expect(json['status'], 'error');
      expect((json['error'] as Map)['message'], contains('2.0.0+1'));

      when(
        () => client.getPatchGroup(
          appId: any(named: 'appId'),
          groupName: any(named: 'groupName'),
        ),
      ).thenAnswer(
        (_) async => PatchGroup(
          id: 1,
          appId: appId,
          name: groupName,
          createdAt: DateTime(2026, 1, 15),
          releases: const [],
        ),
      );
      final emptyErr = await captureJson(() => scoped(command.run, json: true));
      expect(emptyErr.exitCode, ExitCode.usage.code);
      expect((emptyErr.json['error'] as Map)['hint'], contains('no releases'));

      verifyNever(
        () => client.removeReleaseFromPatchGroup(
          appId: any(named: 'appId'),
          groupName: any(named: 'groupName'),
          releaseId: any(named: 'releaseId'),
        ),
      );
    });

    test('removes the matching release in human and JSON modes', () async {
      final command = scoped(PatchGroupsRemoveCommand.new)
        ..testArgResults = stubRemoveArgs();
      final result = await scoped(command.run);
      expect(result, ExitCode.success.code);
      verify(
        () => client.removeReleaseFromPatchGroup(
          appId: appId,
          groupName: groupName,
          releaseId: release.id,
        ),
      ).called(1);
      verify(() => logger.success(any(that: contains('1.0.0+1')))).called(1);

      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.success.code);
      expect(json['status'], 'success');
      expect(json['data'], {
        'patch_group': groupName,
        'release_id': release.id,
        'release_version': release.version,
      });
    });

    test('emits JSON error when removal fails', () async {
      when(
        () => client.removeReleaseFromPatchGroup(
          appId: any(named: 'appId'),
          groupName: any(named: 'groupName'),
          releaseId: any(named: 'releaseId'),
        ),
      ).thenThrow(
        ApiErrorExit(
          const CodePushException(message: 'Not found'),
          ExitCode.software.code,
        ),
      );
      final command = scoped(PatchGroupsRemoveCommand.new)
        ..testArgResults = stubRemoveArgs();
      final (:exitCode, :json) = await captureJson(
        () => scoped(command.run, json: true),
      );
      expect(exitCode, ExitCode.software.code);
      expect(json['status'], 'error');
      expect((json['error'] as Map)['message'], contains('Not found'));
    });
  });

  test('rejects unknown list arguments', () {
    expect(
      () => PatchGroupsListCommand().argParser.parse(['--unknown']),
      throwsA(isA<ArgParserException>()),
    );
  });
}

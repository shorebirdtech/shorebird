import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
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
  final patchGroup = PatchGroup(
    id: 1,
    appId: appId,
    name: groupName,
    createdAt: DateTime(2026, 1, 15),
    releases: const [],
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
  });

  test('registers patch-groups list and info', () {
    final runner = ShorebirdCliCommandRunner();
    expect(runner.commands.keys, contains('patch-groups'));
    final command = runner.commands['patch-groups']!;
    expect(command.subcommands.keys, containsAll(['list', 'info']));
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

  test('rejects unknown list arguments', () {
    expect(
      () => PatchGroupsListCommand().argParser.parse(['--unknown']),
      throwsA(isA<ArgParserException>()),
    );
  });
}

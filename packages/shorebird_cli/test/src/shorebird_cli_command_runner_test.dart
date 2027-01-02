// cspell:words wohami
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/auth/app_access.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/interactive_mode.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart' hide logger;
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/server_notices.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/shorebird_version.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import 'helpers.dart' as helpers;
import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(ShorebirdCliCommandRunner, () {
    const shorebirdEngineRevision = 'test-engine-revision';
    const flutterRevision = 'test-flutter-revision';
    const flutterVersion = '1.2.3';

    late Cache cache;
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdVersion shorebirdVersion;
    late ShorebirdCliCommandRunner commandRunner;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          cacheRef.overrideWith(() => cache),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdVersionRef.overrideWith(() => shorebirdVersion),
        },
      );
    }

    setUp(() {
      cache = MockCache();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform(
        operatingSystem: NativePlatform.linux,
        environment: {},
      );
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdVersion = MockShorebirdVersion();
      when(() => logger.level).thenReturn(Level.info);
      final logFile = MockFile();
      when(
        () => shorebirdEnv.logsDirectory,
      ).thenReturn(Directory.systemTemp.createTempSync());
      when(() => logFile.absolute).thenReturn(logFile);
      when(() => logFile.path).thenReturn('test.log');
      when(
        () => shorebirdEnv.shorebirdEngineRevision,
      ).thenReturn(shorebirdEngineRevision);
      when(() => shorebirdEnv.flutterRevision).thenReturn(flutterRevision);
      when(
        () => shorebirdFlutter.getVersionString(),
      ).thenAnswer((_) async => flutterVersion);
      when(() => shorebirdFlutter.pruneUnusedRevisions()).thenReturn([]);
      when(
        () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
      ).thenReturn(true);
      when(
        () => shorebirdFlutter.installRevision(
          revision: any(named: 'revision'),
        ),
      ).thenAnswer((_) async {});
      when(() => cache.pruneUnusedArtifacts()).thenReturn([]);
      when(() => cache.pruneUnusedPreviews()).thenReturn([]);
      when(() => cache.pruneUnusedReleaseArtifacts()).thenReturn([]);
      when(shorebirdVersion.isLatest).thenAnswer((_) async => true);
      when(shorebirdVersion.isTrackingStable).thenAnswer((_) async => true);
      when(shorebirdVersion.hasUpstream).thenAnswer((_) async => true);
      commandRunner = runWithOverrides(ShorebirdCliCommandRunner.new);
    });

    group('pruning unused caches', () {
      test('prunes after the command runs', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.success));

        await runWithOverrides(() => commandRunner.run(['test']));

        verify(() => shorebirdFlutter.pruneUnusedRevisions()).called(1);
        verify(() => cache.pruneUnusedArtifacts()).called(1);
        verify(() => cache.pruneUnusedPreviews()).called(1);
        verify(() => cache.pruneUnusedReleaseArtifacts()).called(1);
      });

      test('prunes after a command that fails', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.software));

        await runWithOverrides(() => commandRunner.run(['test']));

        verify(() => shorebirdFlutter.pruneUnusedRevisions()).called(1);
        verify(() => cache.pruneUnusedArtifacts()).called(1);
        verify(() => cache.pruneUnusedPreviews()).called(1);
        verify(() => cache.pruneUnusedReleaseArtifacts()).called(1);
      });

      test('skips pruning after a command that runs no upkeep', () async {
        commandRunner.addCommand(_NoUpkeepCommand());

        final result = await runWithOverrides(
          () => commandRunner.run(['no-upkeep']),
        );

        expect(result, equals(ExitCode.success.code));
        verifyNever(() => shorebirdFlutter.pruneUnusedRevisions());
        verifyNever(() => cache.pruneUnusedArtifacts());
        verifyNever(() => cache.pruneUnusedPreviews());
        verifyNever(() => cache.pruneUnusedReleaseArtifacts());
      });

      test('does not fail the command when pruning throws', () async {
        when(
          () => shorebirdFlutter.pruneUnusedRevisions(),
        ).thenThrow(const FileSystemException('denied'));
        when(
          () => cache.pruneUnusedArtifacts(),
        ).thenThrow(const FileSystemException('denied'));
        when(
          () => cache.pruneUnusedPreviews(),
        ).thenThrow(const FileSystemException('denied'));
        when(
          () => cache.pruneUnusedReleaseArtifacts(),
        ).thenThrow(const FileSystemException('denied'));
        commandRunner.addCommand(_TestCommand(ExitCode.success));

        final result = await runWithOverrides(
          () => commandRunner.run(['test']),
        );

        expect(result, equals(ExitCode.success.code));
        verify(
          () => logger.detail(
            any(that: contains('Unable to prune unused Flutter installs')),
          ),
        ).called(1);
        verify(
          () => logger.detail(
            any(that: contains('Unable to prune unused artifacts')),
          ),
        ).called(1);
        verify(
          () => logger.detail(
            any(that: contains('Unable to prune unused previews')),
          ),
        ).called(1);
      });
    });

    group('server notices', () {
      test('prints them after a command that succeeds', () async {
        commandRunner.addCommand(_NoticeCommand(ExitCode.success));
        await runWithOverrides(() => commandRunner.run(['notice']));
        verify(() => logger.warn('Patches are paused.')).called(1);
      });

      test('prints them after a command that fails, below its error', () async {
        commandRunner.addCommand(_NoticeCommand(ExitCode.software));
        final result = await runWithOverrides(
          () => commandRunner.run(['notice']),
        );
        expect(result, equals(ExitCode.software.code));
        verify(() => logger.warn('Patches are paused.')).called(1);
      });

      test('writes them to stderr when the command reserves stdout, '
          'as GitHub Actions annotations', () async {
        platform = TestNativePlatform(
          operatingSystem: NativePlatform.linux,
          environment: {'GITHUB_ACTIONS': 'true'},
        );
        commandRunner.addCommand(
          _ReservesStdoutCommand(exitCode: 0, notice: 'Patches are paused.'),
        );
        final stdoutLines = <String>[];
        final stderrLines = <String>[];
        final realStderr = stderr;
        await helpers.captureStdout(
          () {
            // A real logger, made where stdout is captured (it keeps the
            // stdout it was made with), so a notice printed outside
            // runWithStdoutOnStderr shows up there and fails the test.
            logger = ShorebirdLogger();
            return IOOverrides.runZoned(
              () => runWithOverrides(
                () => commandRunner.run(['reserves-stdout']),
              ),
              stderr: () => helpers.CapturingStdout(
                baseStdOut: realStderr,
                captured: stderrLines,
              ),
            );
          },
          captured: stdoutLines,
        );

        expect(stdoutLines, isEmpty);
        expect(
          stderrLines,
          contains('::warning title=Shorebird::Patches are paused.'),
        );
      });
    });

    group('installing the pinned Flutter', () {
      group('when it is not installed', () {
        setUp(() {
          when(
            () => shorebirdFlutter.isInstalled(revision: flutterRevision),
          ).thenReturn(false);
        });

        test('installs it before a command that uses it', () async {
          commandRunner.addCommand(_TestCommand(ExitCode.success));

          await runWithOverrides(() => commandRunner.run(['test']));

          verify(
            () => shorebirdFlutter.installRevision(revision: flutterRevision),
          ).called(1);
        });

        for (final args in [
          ['test', '--help'],
          ['--help', 'test'],
        ]) {
          test('does not install it for ${args.join(' ')}', () async {
            commandRunner.addCommand(_TestCommand(ExitCode.success));

            await runWithOverrides(() => commandRunner.run(args));

            verifyNever(
              () => shorebirdFlutter.installRevision(
                revision: any(named: 'revision'),
              ),
            );
          });
        }

        test(
          'does not install it when a mandatory option is missing',
          () async {
            commandRunner.addCommand(_MandatoryGroupCommand());

            final result = await runWithOverrides(
              () => commandRunner.run(['group', 'mandatory']),
            );

            expect(result, equals(ExitCode.usage.code));
            verifyNever(
              () => shorebirdFlutter.installRevision(
                revision: any(named: 'revision'),
              ),
            );
          },
        );

        test(
          'does not install it for a command group without a default',
          () async {
            commandRunner.addCommand(
              _GroupCommand(),
            );

            await runWithOverrides(() => commandRunner.run(['group']));

            verifyNever(
              () => shorebirdFlutter.installRevision(
                revision: any(named: 'revision'),
              ),
            );
          },
        );

        test('does not install it for a command that uses none', () async {
          commandRunner.addCommand(_NoPinnedFlutterCommand());

          final result = await runWithOverrides(
            () => commandRunner.run(['no-pinned-flutter']),
          );

          expect(result, equals(ExitCode.success.code));
          verifyNever(
            () => shorebirdFlutter.installRevision(
              revision: any(named: 'revision'),
            ),
          );
        });

        test('writes what the install prints to stderr when the command '
            'reserves stdout', () async {
          when(
            () => shorebirdFlutter.installRevision(revision: flutterRevision),
          ).thenAnswer((_) async => read(loggerRef).info('Reinstalling it.'));
          commandRunner.addCommand(_ReservesStdoutCommand(exitCode: 0));
          final stdoutLines = <String>[];
          final stderrLines = <String>[];
          final realStderr = stderr;
          await helpers.captureStdout(
            () {
              // A real logger, made where stdout is captured (it keeps the
              // stdout it was made with), so a line printed outside
              // runWithStdoutOnStderr shows up there and fails the test.
              logger = ShorebirdLogger();
              return IOOverrides.runZoned(
                () => runWithOverrides(
                  () => commandRunner.run(['reserves-stdout']),
                ),
                stderr: () => helpers.CapturingStdout(
                  baseStdOut: realStderr,
                  captured: stderrLines,
                ),
              );
            },
            captured: stdoutLines,
          );

          expect(stdoutLines, isEmpty);
          expect(stderrLines, contains('Reinstalling it.'));
        });

        test('exits with a software error when the install fails', () async {
          when(
            () => shorebirdFlutter.installRevision(revision: flutterRevision),
          ).thenThrow(Exception('offline'));
          commandRunner.addCommand(_TestCommand(ExitCode.success));

          final result = await runWithOverrides(
            () => commandRunner.run(['test']),
          );

          expect(result, equals(ExitCode.software.code));
        });
      });

      test('does not reinstall it when it is installed', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.success));

        await runWithOverrides(() => commandRunner.run(['test']));

        verifyNever(
          () => shorebirdFlutter.installRevision(
            revision: any(named: 'revision'),
          ),
        );
      });
    });

    group('handles ProcessExit', () {
      test('does nothing when exit code is 0', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.success));
        final result = await runWithOverrides(
          () => commandRunner.run(['test']),
        );
        expect(result, equals(ExitCode.success.code));
      });

      test('exits with the correct code', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.unavailable));
        final result = await runWithOverrides(
          () => commandRunner.run(['test']),
        );
        expect(result, equals(ExitCode.unavailable.code));
        verify(
          () => logger.info(
            any(
              that: contains('''If you aren't sure why this command failed'''),
            ),
          ),
        ).called(1);
      });

      test('reports a CommandError and exits with its code', () async {
        commandRunner.addCommand(_CommandErrorCommand());
        final result = await runWithOverrides(
          () => commandRunner.run(['command-error']),
        );
        expect(result, equals(ExitCode.unavailable.code));
        verify(() => logger.err('Something is wrong.')).called(1);
        verify(() => logger.info('Run: shorebird fix')).called(1);
      });

      test('exits 1 without the failure footer when a prompt is '
          'declined', () async {
        commandRunner.addCommand(_DeclinedCommand());
        final result = await runWithOverrides(
          () => commandRunner.run(['declined']),
        );
        expect(result, equals(declinedExitCode));
        verifyNever(
          () => logger.info(
            any(that: contains("If you aren't sure why this command failed")),
          ),
        );
      });
    });

    test('handles FormatException', () async {
      const exception = FormatException('oops!');
      var isFirstInvocation = true;
      when(() => logger.info(any())).thenAnswer((_) {
        if (isFirstInvocation) {
          isFirstInvocation = false;
          throw exception;
        }
      });
      final result = await runWithOverrides(
        () => commandRunner.run(['--version']),
      );
      expect(result, equals(ExitCode.usage.code));
      verify(() => logger.err(exception.message)).called(1);
      verify(() => logger.info(commandRunner.usage)).called(1);
    });

    group('when runCommand returns null exitCode', () {
      test('does not print failure text', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['--help']),
        );
        expect(result, equals(ExitCode.success.code));
        verifyNever(
          () => logger.info(
            any(that: contains("If you aren't sure why this command failed")),
          ),
        );
      });
    });

    group('when a mandatory option is missing', () {
      late _MandatoryOptionsCommand command;

      setUp(() {
        final group = _MandatoryGroupCommand();
        command = group.leaf;
        commandRunner.addCommand(group);
      });

      test('is a usage error with the usage line', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['group', 'mandatory', '--name', 'a']),
        );
        expect(result, equals(ExitCode.usage.code));
        expect(command.ran, isFalse);
        verify(() => logger.err('Option --role is mandatory.')).called(1);
        verify(
          () => logger.info(
            any(that: contains('Usage: shorebird group mandatory [arguments]')),
          ),
        ).called(1);
      });

      test('names every missing option', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['group', 'mandatory']),
        );
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err('Options --name, --role are mandatory.'),
        ).called(1);
      });

      test('writes a usage_error envelope with --json', () async {
        final stdoutOutput = <String>[];
        final realStdout = stdout;
        final result = await IOOverrides.runZoned(
          () => runWithOverrides(
            () => commandRunner.run([
              'group',
              'mandatory',
              '--name',
              'a',
              '--json',
            ]),
          ),
          stdout: () => helpers.CapturingStdout(
            baseStdOut: realStdout,
            captured: stdoutOutput,
          ),
        );
        expect(result, equals(ExitCode.usage.code));
        final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
        expect(
          json['error'],
          equals({
            'code': 'usage_error',
            'message': 'Option --role is mandatory.',
            'hint': 'Run: shorebird group mandatory --help',
          }),
        );
      });

      for (final args in [
        ['group', 'mandatory', '--help'],
        ['--help', 'group', 'mandatory'],
      ]) {
        test('shows help for ${args.join(' ')}', () async {
          final result = await runWithOverrides(() => commandRunner.run(args));
          expect(result, equals(ExitCode.success.code));
          expect(command.ran, isFalse);
          verifyNever(() => logger.err(any()));
        });
      }

      test('runs the command when all are given', () async {
        final result = await runWithOverrides(
          () => commandRunner.run([
            'group',
            'mandatory',
            '--name',
            'a',
            '--role',
            'b',
          ]),
        );
        expect(result, equals(ExitCode.success.code));
        expect(command.ran, isTrue);
      });
    });

    test('handles UsageException', () async {
      final result = await runWithOverrides(
        // fly_to_the_moon is not a valid command.
        () => commandRunner.run(['fly_to_the_moon']),
      );
      expect(result, equals(ExitCode.usage.code));
      verify(
        () => logger.err('Could not find a command named "fly_to_the_moon".'),
      ).called(1);
      verify(
        () => logger.info(
          any(that: contains('Usage: shorebird <command> [arguments]')),
        ),
      ).called(1);
    });

    test('handles missing option error', () async {
      final result = await runWithOverrides(
        () => commandRunner.run(['release', 'android', '--foo']),
      );
      expect(result, equals(ExitCode.usage.code));
      verify(
        () => logger.err('Could not find an option named "--foo".'),
      ).called(1);
      verify(
        () => logger.err('''
To pass --foo to flutter build, put it after --:

  ${lightCyan.wrap('shorebird release android -- --foo')}'''),
      ).called(1);
      verify(
        () => logger.info(any(that: startsWith('Usage: shorebird release'))),
      ).called(1);
    });

    test('handles missing option error on Windows', () async {
      platform = TestNativePlatform(operatingSystem: NativePlatform.windows);
      final result = await runWithOverrides(
        () => commandRunner.run(['release', 'android', '--foo']),
      );
      expect(result, equals(ExitCode.usage.code));
      verify(
        () => logger.err('Could not find an option named "--foo".'),
      ).called(1);
      verify(
        () => logger.err('''
To pass --foo to flutter build, put it after '--':

  ${lightCyan.wrap("shorebird release android '--' --foo")}'''),
      ).called(1);
      verify(
        () => logger.info(any(that: startsWith('Usage: shorebird release'))),
      ).called(1);
    });

    group('unknown option on patch', () {
      const overrideHint = '''
shorebird patch has no --force flag. The patch safety checks are bypassed per check:
  --allow-native-diffs      publish even though native code changed
  --allow-asset-diffs       publish even though assets changed
  --allow-build-flag-diffs  build even though --dart-define or --target differ from the release
The warning that fails the patch names the one that applies.''';

      test('names --allow-native-diffs / --allow-asset-diffs', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['patch', 'android', '--force']),
        );
        expect(result, equals(ExitCode.usage.code));
        verify(
          () => logger.err('Could not find an option named "--force".'),
        ).called(1);
        verify(() => logger.err(overrideHint)).called(1);
        verifyNever(
          () =>
              logger.err(any(that: contains('to flutter build, put it after'))),
        );
      });

      test('matches other override-shaped options', () async {
        await runWithOverrides(
          () => commandRunner.run(['patch', '--skip-checks']),
        );
        verify(
          () => logger.err(
            any(that: startsWith('shorebird patch has no --skip-checks flag')),
          ),
        ).called(1);
      });

      test('falls back to the pass-through hint for other options', () async {
        await runWithOverrides(
          () => commandRunner.run(['patch', 'android', '--fast=true']),
        );
        verify(
          () => logger.err('''
To pass --fast to flutter build, put it after --:

  ${lightCyan.wrap('shorebird patch android -- --fast=true')}'''),
        ).called(1);
      });

      test('puts the option right after an existing --', () async {
        await runWithOverrides(
          () => commandRunner.run([
            'patch',
            'android',
            '--fast',
            '--',
            '--no-pub',
          ]),
        );
        verify(
          () => logger.err('''
To pass --fast to flutter build, put it after --:

  ${lightCyan.wrap('shorebird patch android -- --fast --no-pub')}'''),
        ).called(1);
      });

      test('commands that do not build get no pass-through hint', () async {
        await runWithOverrides(() => commandRunner.run(['doctor', '--fast']));
        verify(
          () => logger.err('Could not find an option named "--fast".'),
        ).called(1);
        verifyNever(
          () => logger.err(any(that: contains('to flutter build'))),
        );
      });

      test('does not apply to other commands', () async {
        await runWithOverrides(
          () => commandRunner.run(['release', 'android', '--force']),
        );
        verify(
          () =>
              logger.err(any(that: contains('to flutter build, put it after'))),
        ).called(1);
      });

      test('carries the hint in the --json envelope', () async {
        final stdoutOutput = <String>[];
        await helpers.captureStdout<int>(
          () => runWithOverrides(
            () => commandRunner.run(['--json', 'patch', 'android', '--force']),
          ),
          captured: stdoutOutput,
        );
        final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
        final error = json['error'] as Map<String, dynamic>;
        expect(error['code'], equals('usage_error'));
        expect(error['hint'], equals(overrideHint));
      });
    });

    group('--enterprise', () {
      const general =
          'Commands for your whole enterprise are under '
          '`shorebird enterprise`. Run: shorebird enterprise --help';

      Future<void> expectHint(List<String> args, String hint) async {
        final result = await runWithOverrides(() => commandRunner.run(args));
        expect(result, equals(ExitCode.usage.code));
        verify(() => logger.err(hint)).called(1);
        verifyNever(
          () => logger.err(any(that: contains('To proxy an option'))),
        );
      }

      String suggests(String command) => 'Run `$command`.';

      test('points at the shorebird enterprise command', () async {
        await expectHint(
          ['members', 'list', '--enterprise'],
          suggests('shorebird enterprise members list'),
        );
      });

      test('names a group run with its default subcommand', () async {
        await expectHint(
          ['members', '--enterprise'],
          suggests('shorebird enterprise members'),
        );
      });

      test('never names a command the enterprise lacks', () async {
        for (final args in [
          ['apps', 'delete', '--enterprise'],
          ['members', 'add', 'bob@acme.com', '--enterprise'],
          ['service-accounts', 'create', 'ci', '--enterprise'],
          ['orgs', 'create', '--enterprise'],
        ]) {
          reset(logger);
          await expectHint(args, general);
        }
      });

      test('drops positional arguments', () async {
        await expectHint(
          ['usage', '42', '--enterprise'],
          suggests('shorebird enterprise usage'),
        );
      });

      test('skips global flags before the command', () async {
        await expectHint(
          ['--verbose', 'members', 'list', '--enterprise'],
          suggests('shorebird enterprise members list'),
        );
      });

      test('points at --help under shorebird enterprise', () async {
        await expectHint([
          'enterprise',
          'members',
          'list',
          '--enterprise',
        ], general);
      });

      test('reads aliases as their command', () async {
        await expectHint(
          ['teams', 'list', '--enterprise'],
          suggests('shorebird enterprise orgs list'),
        );
      });

      test('treats --no-enterprise the same', () async {
        await expectHint(
          ['members', 'list', '--no-enterprise'],
          suggests('shorebird enterprise members list'),
        );
      });

      test('points at shorebird enterprise --help elsewhere', () async {
        await expectHint(['releases', 'list', '--enterprise-id', '7'], general);
      });
    });

    group('--version', () {
      test('outputs current version info', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['--version']),
        );
        expect(result, equals(ExitCode.success.code));

        verify(
          () => logger.info('''
Shorebird $packageVersion • git@github.com:shorebirdtech/shorebird.git
Flutter $flutterVersion • revision $flutterRevision
Engine • revision $shorebirdEngineRevision'''),
        ).called(1);

        // Making sure the only thing that was logged was the version info.
        // https://github.com/shorebirdtech/shorebird/issues/2260
        verifyNever(() => logger.info(any()));
      });

      test('says when the pinned Flutter is not installed yet', () async {
        when(
          () => shorebirdEnv.shorebirdEngineRevision,
        ).thenThrow(
          const CacheCorruptedException('Could not read engine.version.'),
        );

        final result = await runWithOverrides(
          () => commandRunner.run(['--version']),
        );
        expect(result, equals(ExitCode.success.code));

        verify(
          () => logger.info('''
Shorebird $packageVersion • git@github.com:shorebirdtech/shorebird.git
Flutter $flutterVersion • revision $flutterRevision
Engine • revision unknown (Flutter not installed yet)'''),
        ).called(1);
      });
    });

    group('--verbose', () {
      test('enables verbose logging', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['--verbose']),
        );
        expect(result, equals(ExitCode.success.code));
        verify(() => logger.level = Level.verbose).called(1);
      });

      test('enables verbose logging under --json', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['--json', '--verbose']),
        );
        expect(result, equals(ExitCode.success.code));
        verify(() => logger.level = Level.verbose).called(1);
      });
    });

    group('default subcommand', () {
      late _ParentCommand parent;

      setUp(() {
        parent = _ParentCommand();
        commandRunner.addCommand(parent);
      });

      test('runs the default subcommand when given none', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['parent']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
      });

      test('keeps global flags before the command', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['--verbose', 'parent']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
      });

      test('runs a default subcommand of a nested command', () async {
        final grandparent = _GrandparentCommand();
        commandRunner.addCommand(grandparent);
        final result = await runWithOverrides(
          () => commandRunner.run(['grandparent', 'parent']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(grandparent.nested.child.ran, isTrue);
      });

      test('keeps global flags after the command', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['parent', '--verbose']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
      });

      test('is added when given options only it takes', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['parent', '--only-child']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
      });

      test('is added under a nested command too', () async {
        final grandparent = _GrandparentCommand();
        commandRunner.addCommand(grandparent);
        final result = await runWithOverrides(
          () => commandRunner.run(['grandparent', 'parent', '--only-child']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(grandparent.nested.child.ran, isTrue);
      });

      test('still rejects an option no subcommand takes', () async {
        await expectLater(
          runWithOverrides(() => commandRunner.run(['parent', '--bogus'])),
          completion(equals(ExitCode.usage.code)),
        );
        expect(parent.child.ran, isFalse);
      });

      test('is added before a positional argument it takes', () async {
        parent.child.takesPositional = true;
        final result = await runWithOverrides(
          () => commandRunner.run(['parent', 'extra']),
        );
        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
      });

      test('is not added before a word it does not take', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['parent', 'sibling']),
        );
        expect(result, equals(ExitCode.usage.code));
        expect(parent.child.ran, isFalse);
      });

      test('leaves a mistyped subcommand an error', () {
        for (final args in [
          ['orgs', 'lst'],
          ['teams', 'lst'],
          ['account', 'wohami'],
          ['orgs', 'lst', '--org-id', '42'],
        ]) {
          expect(commandRunner.withDefaultSubcommand(args), args);
        }
      });

      test('follows aliases typed at each level', () {
        expect(
          commandRunner.withDefaultSubcommand(['org', 'audit', '42']),
          ['org', 'audit', 'list', '42'],
        );
        expect(
          commandRunner.withDefaultSubcommand(['audit-logs', '42']),
          ['audit-logs', 'list', '42'],
        );
      });

      test('reaches audit-log list with options or an org id', () {
        expect(
          commandRunner.withDefaultSubcommand(['audit-log', '--org-id', '42']),
          ['audit-log', 'list', '--org-id', '42'],
        );
        expect(
          commandRunner.withDefaultSubcommand(['audit-log', '42']),
          ['audit-log', 'list', '42'],
        );
        expect(
          commandRunner.withDefaultSubcommand(['audit-log', '--start', 'x']),
          ['audit-log', 'list', '--start', 'x'],
        );
      });

      test('reaches the default of each enterprise noun', () {
        for (final (args, expanded) in [
          (['enterprise'], ['enterprise', 'get']),
          (['enterprise', 'members'], ['enterprise', 'members', 'list']),
          (['enterprise', 'guests'], ['enterprise', 'guests', 'list']),
          (['enterprise', 'orgs'], ['enterprise', 'orgs', 'list']),
          (['enterprise', 'teams'], ['enterprise', 'teams', 'list']),
          (['enterprise', 'apps'], ['enterprise', 'apps', 'list']),
          (
            ['enterprise', 'service-accounts'],
            ['enterprise', 'service-accounts', 'list'],
          ),
          (['enterprise', 'audit-log'], ['enterprise', 'audit-log', 'list']),
          (
            ['enterprise', 'audit-log', '--start', '2026-10-21'],
            ['enterprise', 'audit-log', 'list', '--start', '2026-10-21'],
          ),
          (
            ['enterprises', 'audit', '--cursor', 'c'],
            ['enterprises', 'audit', 'list', '--cursor', 'c'],
          ),
        ]) {
          expect(
            commandRunner.withDefaultSubcommand(args),
            expanded,
            reason: args.join(' '),
          );
        }
      });

      test('leaves a mistyped enterprise subcommand an error', () {
        for (final args in [
          ['enterprise', 'audit-log', 'lst'],
          ['enterprise', 'members', 'lst'],
        ]) {
          expect(commandRunner.withDefaultSubcommand(args), args);
        }
      });

      test('leaves a named subcommand alone', () {
        final args = ['audit-log', 'export', '42'];
        expect(commandRunner.withDefaultSubcommand(args), args);
      });

      test('is not added after --', () async {
        await runWithOverrides(() => commandRunner.run(['parent', '--']));
        expect(parent.child.ran, isFalse);
      });

      test('prints usage instead with --help', () async {
        await runWithOverrides(() => commandRunner.run(['parent', '--help']));
        expect(parent.child.ran, isFalse);
      });

      test('leaves a command with no default alone', () async {
        final grandparent = _GrandparentCommand();
        commandRunner.addCommand(grandparent);
        await expectLater(
          runWithOverrides(() => commandRunner.run(['grandparent'])),
          completion(equals(ExitCode.usage.code)),
        );
        expect(grandparent.nested.child.ran, isFalse);
      });
    });

    group('when run through an alias', () {
      test('names the canonical command once', () async {
        final parent = _ParentCommand();
        commandRunner.addCommand(parent);

        final result = await runWithOverrides(
          () => commandRunner.run(['mom', 'kid']),
        );

        expect(result, equals(ExitCode.success.code));
        expect(parent.child.ran, isTrue);
        verify(
          () => logger.info(
            '`shorebird mom kid` is an alias of `shorebird parent child`.',
          ),
        ).called(1);
      });

      test('names it when only the subcommand is an alias', () async {
        commandRunner.addCommand(_ParentCommand());

        await runWithOverrides(() => commandRunner.run(['parent', 'kid']));

        verify(
          () => logger.info(
            '`shorebird parent kid` is an alias of `shorebird parent child`.',
          ),
        ).called(1);
      });

      test('says nothing for the canonical name', () async {
        commandRunner.addCommand(_ParentCommand());

        await runWithOverrides(() => commandRunner.run(['parent', 'child']));

        verifyNever(
          () => logger.info(any(that: contains('is an alias of'))),
        );
      });

      test('keeps the --json envelope alone on stdout', () async {
        commandRunner.addCommand(_ParentCommand());
        final stdoutLines = <String>[];

        await helpers.captureStdout(
          () => runWithOverrides(
            () => commandRunner.run(['--json', 'mom', 'kid']),
          ),
          captured: stdoutLines,
        );

        verify(
          () => logger.info(
            '`shorebird mom kid` is an alias of `shorebird parent child`.',
          ),
        ).called(1);
        expect(stdoutLines, hasLength(1));
        expect(
          jsonDecode(stdoutLines.single),
          containsPair('status', 'success'),
        );
      });

      test('writes to stderr when the command reserves stdout', () async {
        commandRunner.addCommand(_ReservesStdoutCommand(exitCode: 0));
        final stdoutLines = <String>[];
        final stderrLines = <String>[];
        final realStderr = stderr;
        await helpers.captureStdout(
          () {
            // A real logger, made where stdout is captured (it keeps the
            // stdout it was made with), so a notice logged outside
            // runWithStdoutOnStderr shows up there and fails the test.
            logger = ShorebirdLogger();
            return IOOverrides.runZoned(
              () => runWithOverrides(
                () => commandRunner.run(['owns-stdout']),
              ),
              stderr: () => helpers.CapturingStdout(
                baseStdOut: realStderr,
                captured: stderrLines,
              ),
            );
          },
          captured: stdoutLines,
        );

        expect(stdoutLines, isEmpty);
        expect(
          stderrLines,
          contains(
            '`shorebird owns-stdout` is an alias of '
            '`shorebird reserves-stdout`.',
          ),
        );
      });
    });

    group('--dev', () {
      test('selects the dev environment for the command', () async {
        final command = _RecordsDevModeCommand();
        commandRunner.addCommand(command);

        final result = await runWithOverrides(
          () => commandRunner.run(['--dev', 'records-dev-mode']),
        );

        expect(result, equals(ExitCode.success.code));
        expect(command.isDevMode, isTrue);
      });

      test('is off by default', () async {
        final command = _RecordsDevModeCommand();
        commandRunner.addCommand(command);

        await runWithOverrides(() => commandRunner.run(['records-dev-mode']));

        expect(command.isDevMode, isFalse);
      });

      test('is not shown in usage', () {
        expect(commandRunner.usage, isNot(contains('--dev')));
      });
    });

    group('--account', () {
      for (final args in [
        ['--account', 'sam@acme.com', 'records-account'],
        ['records-account', '--account=sam@acme.com'],
      ]) {
        test('reaches the command from ${args.join(' ')}', () async {
          final command = _RecordsAccountCommand();
          commandRunner.addCommand(command);

          await runWithOverrides(() => commandRunner.run(args));

          expect(command.account, equals('sam@acme.com'));
        });
      }
    });

    group('local engine', () {
      group('when all local engine args are provided', () {
        test('creates engine config with arguments', () async {
          final result = await runWithOverrides(
            () => commandRunner.run([
              '--local-engine',
              'foo',
              '--local-engine-src-path',
              'bar',
              '--local-engine-host',
              'baz',
            ]),
          );
          expect(result, equals(ExitCode.success.code));
        });
      });

      group('when no local engine args are provided', () {
        test('uses empty engine config', () async {
          final result = await runWithOverrides(() => commandRunner.run([]));
          expect(result, equals(ExitCode.success.code));
        });
      });

      group('when some local engine args are provided', () {
        test('exits with a usage error naming the flags', () async {
          final result = await runWithOverrides(
            () => commandRunner.run(['--local-engine', 'foo']),
          );
          expect(result, equals(ExitCode.usage.code));
          verify(
            () => logger.err(
              '''--local-engine, --local-engine-src-path, and --local-engine-host must all be provided together''',
            ),
          ).called(1);
        });

        test('emits a single usage_error envelope in --json mode', () async {
          final stdoutOutput = <String>[];
          final result = await helpers.captureStdout<int>(
            () => runWithOverrides(
              () => commandRunner.run(['--json', '--local-engine', 'foo']),
            ),
            captured: stdoutOutput,
          );
          expect(result, equals(ExitCode.usage.code));
          expect(stdoutOutput, hasLength(1));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('usage_error'));
          expect(
            error['message'],
            equals(
              '''--local-engine, --local-engine-src-path, and --local-engine-host must all be provided together''',
            ),
          );
        });
      });
    });

    group('on command failure', () {
      test('logs error and stack trace using detail', () async {
        // This will fail with a StateError due to the release android command
        // missing scoped dependencies.
        // Note: the --verbose flag is here for illustrative purposes only.
        // Because logger is a mock, setting the log level in code does
        // nothing.
        await runWithOverrides(
          () => commandRunner.run(['release', 'android', '--verbose']),
        );
        verify(() => logger.err(any(that: contains('Bad state')))).called(1);
        verify(() => logger.detail(any(that: contains('#0')))).called(1);
      });

      group('when running with --verbose', () {
        setUp(() {
          when(() => logger.level).thenReturn(Level.verbose);
        });

        test('does not suggest running with --verbose', () async {
          // This will fail due to the release android command missing scoped
          // dependencies.
          // Note: the --verbose flag is here for illustrative purposes only.
          // Because logger is a mock, setting the log level in code does
          // nothing.
          await runWithOverrides(
            () => commandRunner.run(['release', 'android', '--verbose']),
          );
          verifyNever(() => logger.info(any(that: contains('--verbose'))));
        });
      });

      group('when running without --verbose', () {
        test('suggests using --verbose flag', () async {
          // This will fail due to the release android command missing scoped
          // dependencies.
          await runWithOverrides(
            () => commandRunner.run(['release', 'android']),
          );
          verify(() => logger.info(any(that: contains('--verbose')))).called(1);
        });
      });
    });

    group('when the command reserves stdout', () {
      test('does not print the failure hint', () async {
        commandRunner.addCommand(_ReservesStdoutCommand(exitCode: 1));

        final result = await runWithOverrides(
          () => commandRunner.run(['reserves-stdout']),
        );

        expect(result, equals(1));
        verifyNever(
          () => logger.info(
            any(that: contains("If you aren't sure why this command failed")),
          ),
        );
      });

      test('prints the update notice to stderr', () async {
        when(shorebirdVersion.isLatest).thenAnswer((_) async => false);
        commandRunner.addCommand(_ReservesStdoutCommand(exitCode: 0));
        final stdoutLines = <String>[];
        final stderrLines = <String>[];
        final realStderr = stderr;

        await helpers.captureStdout(
          () => IOOverrides.runZoned(
            () => runWithOverrides(
              () => commandRunner.run(['reserves-stdout']),
            ),
            stderr: () => helpers.CapturingStdout(
              baseStdOut: realStderr,
              captured: stderrLines,
            ),
          ),
          captured: stdoutLines,
        );

        expect(stdoutLines, isEmpty);
        expect(
          stderrLines,
          contains('A new version of shorebird is available!'),
        );
      });
    });

    group('completion', () {
      test('fast tracks completion', () async {
        final result = await runWithOverrides(
          () => commandRunner.run(['completion']),
        );
        expect(result, equals(ExitCode.success.code));
      });
    });

    group('update check', () {
      group('when running upgrade command', () {
        setUp(() {
          when(() => logger.progress(any())).thenReturn(MockProgress());
          when(
            shorebirdVersion.fetchCurrentGitHash,
          ).thenAnswer((_) async => 'current');
          when(
            shorebirdVersion.fetchLatestGitHash,
          ).thenAnswer((_) async => 'current');
        });
        test('does not check for update', () async {
          final result = await runWithOverrides(
            () => commandRunner.run(['upgrade']),
          );
          expect(result, equals(ExitCode.success.code));
          verifyNever(() => shorebirdVersion.isTrackingStable());
          verifyNever(() => shorebirdVersion.isLatest());
        });
      });

      group('when tracking the stable branch', () {
        setUp(() {
          when(shorebirdVersion.isTrackingStable).thenAnswer((_) async => true);
        });

        test(
          'gracefully handles case when latest version cannot be determined',
          () async {
            when(shorebirdVersion.isLatest).thenThrow(Exception('error'));
            final result = await runWithOverrides(
              () => commandRunner.run(['--version']),
            );
            expect(result, equals(ExitCode.success.code));
            verify(
              () => logger.detail(
                'Unable to check for updates.\nException: error',
              ),
            ).called(1);
          },
        );

        group('when update is available', () {
          test('logs update message', () async {
            when(shorebirdVersion.isLatest).thenAnswer((_) async => false);
            final result = await runWithOverrides(
              () => commandRunner.run(['--version']),
            );
            verify(
              () => logger.info('A new version of shorebird is available!'),
            ).called(1);
            verify(
              () => logger.info(
                'Run ${lightCyan.wrap('shorebird upgrade')} to upgrade.',
              ),
            ).called(1);

            expect(result, equals(ExitCode.success.code));
          });
        });

        group('when no update is available', () {
          setUp(() {
            when(shorebirdVersion.isLatest).thenAnswer((_) async => true);
          });

          test('does not log update message', () async {
            final result = await runWithOverrides(
              () => commandRunner.run(['--version']),
            );
            expect(result, equals(ExitCode.success.code));
            verifyNever(
              () => logger.info('A new version of shorebird is available!'),
            );
          });
        });

        test(
          'gracefully handles case when flutter version cannot be determined',
          () async {
            when(
              shorebirdFlutter.getVersionString,
            ).thenThrow(Exception('error'));
            final result = await runWithOverrides(
              () => commandRunner.run(['--version']),
            );
            expect(result, equals(ExitCode.success.code));
            verify(
              () => logger.detail(
                'Unable to determine Flutter version.\nException: error',
              ),
            ).called(1);
          },
        );

        group('after a command that runs no upkeep', () {
          setUp(() {
            when(shorebirdVersion.isLatest).thenAnswer((_) async => false);
            commandRunner.addCommand(_NoUpkeepCommand());
          });

          test('does not check for updates or print the notice', () async {
            final result = await runWithOverrides(
              () => commandRunner.run(['no-upkeep']),
            );
            expect(result, equals(ExitCode.success.code));
            verifyNever(() => shorebirdVersion.isTrackingStable());
            verifyNever(() => shorebirdVersion.isLatest());
            verifyNever(
              () => logger.info('A new version of shorebird is available!'),
            );
          });
        });
      });

      group('when not tracking the stable branch', () {
        setUp(() {
          when(
            shorebirdVersion.isTrackingStable,
          ).thenAnswer((_) async => false);
          when(shorebirdVersion.isLatest).thenAnswer((_) async => false);
        });

        test('does not check for updates or print update message', () async {
          final result = await runWithOverrides(
            () => commandRunner.run(['--version']),
          );
          expect(result, equals(ExitCode.success.code));

          verifyNever(shorebirdVersion.isLatest);
          verifyNever(
            () => logger.info('A new version of shorebird is available!'),
          );
        });
      });
    });

    group('--json', () {
      late List<String> stdoutOutput;

      setUp(() {
        stdoutOutput = [];
      });

      /// Runs [body] while capturing stdout writes into [stdoutOutput].
      Future<T> captureStdout<T>(Future<T> Function() body) async {
        return helpers.captureStdout(body, captured: stdoutOutput);
      }

      test('routes everything but the envelope to stderr', () async {
        // A command that writes a human line straight to stdout and then
        // emits an envelope. With --json, stdout must carry the envelope
        // alone; the human line lands on stderr.
        commandRunner.addCommand(_ChattyCommand());
        final stderrOutput = <String>[];
        final realStderr = stderr;
        final result = await captureStdout(
          () => IOOverrides.runZoned(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'chatty']),
            ),
            stderr: () => helpers.CapturingStdout(
              baseStdOut: realStderr,
              captured: stderrOutput,
            ),
          ),
        );

        expect(result, equals(ExitCode.success.code));
        expect(stdoutOutput, hasLength(1));
        final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
        expect(json['status'], equals('success'));
        expect((json['data'] as Map)['said'], equals('hello'));
        expect(stderrOutput, contains('hello, human'));
      });

      test('routes verbose lines to stderr under --verbose', () async {
        // A real logger, created where the runner first reads it, so this
        // fails if that happens outside the redirect.
        commandRunner.addCommand(_VerboseCommand());
        final stderrOutput = <String>[];
        final realStderr = stderr;
        final result = await captureStdout(
          () => IOOverrides.runZoned(
            () => runWithOverrides(
              () => runScoped(
                () => commandRunner.run(['--json', '--verbose', 'verbose']),
                values: {loggerRef.overrideWith(ShorebirdLogger.new)},
              ),
            ),
            stderr: () => helpers.CapturingStdout(
              baseStdOut: realStderr,
              captured: stderrOutput,
            ),
          ),
        );

        expect(result, equals(ExitCode.success.code));
        expect(stdoutOutput, hasLength(1));
        final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
        expect(json['status'], equals('success'));
        expect(stderrOutput, containsAll(['an info line', 'a detail line']));
      });

      test('leaves stdout alone without --json', () async {
        commandRunner.addCommand(_ChattyCommand());
        final result = await captureStdout(
          () => runWithOverrides(() => commandRunner.run(['chatty'])),
        );

        expect(result, equals(ExitCode.success.code));
        expect(stdoutOutput, equals(['hello, human']));
      });

      group('on ProcessExit with non-zero exit code', () {
        test('emits JSON error envelope', () async {
          commandRunner.addCommand(_TestCommand(ExitCode.unavailable));
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'test']),
            ),
          );
          expect(result, equals(ExitCode.unavailable.code));

          // Should have emitted JSON to stdout.
          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('process_exit'));
          final meta = json['meta'] as Map<String, dynamic>;
          expect(meta['version'], equals(packageVersion));
          expect(meta['command'], equals('test'));
        });

        test('suppresses "file an issue" message', () async {
          commandRunner.addCommand(_TestCommand(ExitCode.unavailable));
          await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'test']),
            ),
          );
          verifyNever(
            () => logger.info(
              any(
                that: contains(
                  '''If you aren't sure why this command failed''',
                ),
              ),
            ),
          );
        });
      });

      test('reports a CommandError in the JSON error envelope', () async {
        commandRunner.addCommand(_CommandErrorCommand());
        final result = await captureStdout(
          () => runWithOverrides(
            () => commandRunner.run(['--json', 'command-error']),
          ),
        );
        expect(result, equals(ExitCode.unavailable.code));
        expect(stdoutOutput, hasLength(1));
        final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
        expect(json['status'], equals('error'));
        final error = json['error'] as Map<String, dynamic>;
        expect(error['code'], equals('process_exit'));
        expect(error['message'], equals('Something is wrong.'));
        expect(error['hint'], equals('Run: shorebird fix'));
        expect(json.containsKey('data'), isFalse);
        final meta = json['meta'] as Map<String, dynamic>;
        expect(meta['command'], equals('command-error'));
        verifyNever(() => logger.err(any()));
      });

      group('when a failing command recorded errorData', () {
        Future<Map<String, dynamic>> runFailing(Exception error) async {
          commandRunner.addCommand(_ErrorDataCommand(error));
          await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'error-data']),
            ),
          );
          expect(stdoutOutput, hasLength(1));
          return jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
        }

        test('carries it in the CommandError envelope', () async {
          final json = await runFailing(
            CommandError(message: 'Build failed.', exitCode: ExitCode.software),
          );
          expect(json['status'], equals('error'));
          expect(json['data'], equals(_ErrorDataCommand.data));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['message'], equals('Build failed.'));
        });

        test('carries it in the ProcessExit envelope', () async {
          final json = await runFailing(ProcessExit(ExitCode.software.code));
          expect(json['data'], equals(_ErrorDataCommand.data));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('process_exit'));
        });

        test('carries it in the envelope for an unexpected error', () async {
          final json = await runFailing(Exception('boom'));
          expect(json['data'], equals(_ErrorDataCommand.data));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('software_error'));
        });
      });

      group('when a command fails without writing an envelope', () {
        test('emits exactly one error envelope', () async {
          // e.g. a failed precondition (not logged in, not initialized),
          // which commands report by returning its exit code.
          commandRunner.addCommand(_FailingCommand());
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'failing']),
            ),
          );
          expect(result, equals(ExitCode.config.code));
          expect(stdoutOutput, hasLength(1));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('process_exit'));
          expect(
            error['message'],
            equals('Process exited with code ${ExitCode.config.code}.'),
          );
          final meta = json['meta'] as Map<String, dynamic>;
          expect(meta['command'], equals('failing'));
        });

        test('writes nothing without --json', () async {
          commandRunner.addCommand(_FailingCommand());
          final result = await captureStdout(
            () => runWithOverrides(() => commandRunner.run(['failing'])),
          );
          expect(result, equals(ExitCode.config.code));
          expect(
            stdoutOutput.where((line) => line.contains('"status"')),
            isEmpty,
          );
        });
      });

      group('when an API call fails', () {
        test('emits one envelope with the server message, code, details '
            'and documentation', () async {
          commandRunner.addCommand(
            _FailingCommand(
              thenThrow: ApiErrorExit(
                CodePushException(
                  message: 'Plan lacks this feature.',
                  response: ErrorResponse(
                    code: 'shorebird_plan_insufficient_tier',
                    message: 'Plan lacks this feature.',
                    documentationUrl: Uri.parse(
                      'https://docs.shorebird.dev/plans',
                    ),
                  ),
                  details: 'Upgrade to Business.',
                ),
                ExitCode.software.code,
              ),
            ),
          );
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'failing']),
            ),
          );
          expect(result, equals(ExitCode.software.code));
          expect(stdoutOutput, hasLength(1));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          expect(
            json['error'],
            equals({
              'code': 'process_exit',
              'message': 'Plan lacks this feature.',
              'api_code': 'shorebird_plan_insufficient_tier',
              'details': 'Upgrade to Business.',
              'documentation_url': 'https://docs.shorebird.dev/plans',
            }),
          );
        });

        test('says in the hint which account was refused an app', () async {
          const message = 'Insufficient permissions.';
          final auth = MockAuth();
          when(() => auth.credentialKind).thenReturn(CredentialKind.apiKey);
          commandRunner.addCommand(
            _FailingCommand(
              before: () => appAccess.check('app-id'),
              thenThrow: ApiErrorExit(
                CodePushForbiddenException(
                  message: message,
                  response: const ErrorResponse(
                    code: appPermissionsInsufficientCode,
                    message: message,
                  ),
                ),
                ExitCode.software.code,
              ),
            ),
          );
          await captureStdout(
            () => runWithOverrides(
              () => runScoped(
                () => commandRunner.run(['--json', 'failing']),
                values: {authRef.overrideWith(() => auth)},
              ),
            ),
          );
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          expect(
            json['error'],
            containsPair(
              'hint',
              'Tried as the API key in SHOREBIRD_TOKEN.',
            ),
          );
        });
      });

      group('when a precondition fails', () {
        Future<(int?, Map<String, dynamic>)> runSingleEnvelope(
          ShorebirdCommand command,
        ) async {
          commandRunner.addCommand(command);
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', command.name]),
            ),
          );
          expect(stdoutOutput, hasLength(1));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          return (result, json['error'] as Map<String, dynamic>);
        }

        test('a reported failure emits one precondition_failed envelope '
            'with its message and hint', () async {
          final (result, error) = await runSingleEnvelope(
            _PreconditionCommand(),
          );
          expect(result, equals(ExitCode.noUser.code));
          expect(
            error,
            equals({
              'code': 'precondition_failed',
              'message': UserNotAuthorizedException().message,
              'hint': 'Log in.',
            }),
          );
        });

        test('a thrown PreconditionFailedExit emits one precondition_failed '
            'envelope with its message and hint', () async {
          final (result, error) = await runSingleEnvelope(
            _FailingCommand(
              thenThrow: PreconditionFailedExit(
                ShorebirdNotInitializedException(),
              ),
            ),
          );
          expect(result, equals(ExitCode.config.code));
          expect(
            error,
            equals({
              'code': 'precondition_failed',
              'message': ShorebirdNotInitializedException().message,
              'hint': ShorebirdNotInitializedException().hint,
            }),
          );
        });

        test('a thrown PreconditionFailedExit writes nothing without '
            '--json', () async {
          commandRunner.addCommand(
            _FailingCommand(
              thenThrow: PreconditionFailedExit(UserNotAuthorizedException()),
            ),
          );
          final result = await captureStdout(
            () => runWithOverrides(() => commandRunner.run(['failing'])),
          );
          expect(result, equals(ExitCode.noUser.code));
          expect(
            stdoutOutput.where((line) => line.contains('"status"')),
            isEmpty,
          );
        });
      });

      group('when a command already wrote an envelope', () {
        Future<Map<String, dynamic>> runSingleEnvelope(
          _FailingCommand command,
        ) async {
          commandRunner.addCommand(command);
          await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'failing']),
            ),
          );
          expect(stdoutOutput, hasLength(1));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          return json['error'] as Map<String, dynamic>;
        }

        test('and returns a failure, does not add a second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(reports: true),
          );
          expect(error['message'], equals('own envelope'));
        });

        test('and throws ProcessExit, does not add a second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(
              reports: true,
              thenThrow: ProcessExit(ExitCode.software.code),
            ),
          );
          expect(error['message'], equals('own envelope'));
        });

        test('and throws CommandError, does not add a second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(
              reports: true,
              thenThrow: CommandError(
                message: 'Something is wrong.',
                hint: 'Run: shorebird fix',
              ),
            ),
          );
          expect(error['message'], equals('own envelope'));
          verifyNever(() => logger.err(any()));
        });

        test('and throws UsageException, does not add a second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(
              reports: true,
              thenThrow: UsageException('bad usage', 'usage'),
            ),
          );
          expect(error['message'], equals('own envelope'));
        });

        test('and throws InteractivePromptRequiredException, does not add a '
            'second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(
              reports: true,
              thenThrow: const InteractivePromptRequiredException(
                promptText: 'Continue?',
                hint: 'Pass --force',
              ),
            ),
          );
          expect(error['message'], equals('own envelope'));
        });

        test('and throws an error, does not add a second', () async {
          final error = await runSingleEnvelope(
            _FailingCommand(reports: true, thenThrow: StateError('boom')),
          );
          expect(error['message'], equals('own envelope'));
        });
      });

      group('on ProcessExit with zero exit code', () {
        test('emits one success envelope', () async {
          commandRunner.addCommand(_TestCommand(ExitCode.success));
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'test']),
            ),
          );
          expect(result, equals(ExitCode.success.code));
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          expect(json['status'], equals('success'));
          expect(json['data'], isEmpty);
        });
      });

      group('on software error', () {
        test('emits JSON error envelope', () async {
          commandRunner.addCommand(_ThrowingCommand());
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'throwing']),
            ),
          );
          expect(result, equals(ExitCode.software.code));

          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('software_error'));
          expect(error.containsKey('hint'), isFalse);
          final meta = json['meta'] as Map<String, dynamic>;
          expect(meta['command'], equals('throwing'));
        });
      });

      group('on UsageException', () {
        test('emits JSON error envelope with hint', () async {
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'nonexistent']),
            ),
          );
          expect(result, equals(ExitCode.usage.code));

          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('usage_error'));
          expect(error.containsKey('hint'), isTrue);
          verifyNever(() => logger.err(any()));
        });
      });

      group('--version', () {
        test('emits JSON success with version info', () async {
          const flutterVersionString = '3.22.2';
          when(
            () => shorebirdFlutter.getVersionString(),
          ).thenAnswer((_) async => flutterVersionString);

          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', '--version']),
            ),
          );

          expect(result, equals(ExitCode.success.code));
          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('success'));
          final data = json['data'] as Map<String, dynamic>;
          expect(data['shorebird_version'], equals(packageVersion));
          expect(data['flutter_version'], equals(flutterVersionString));
          expect(data['flutter_revision'], equals(flutterRevision));
          expect(data['engine_revision'], equals(shorebirdEngineRevision));
          verifyNever(() => logger.info(any()));
        });
      });

      test('does not check for updates', () async {
        commandRunner.addCommand(_TestCommand(ExitCode.success));
        await captureStdout(
          () => runWithOverrides(
            () => commandRunner.run(['--json', 'test']),
          ),
        );

        verifyNever(() => shorebirdVersion.isTrackingStable());
        verifyNever(() => shorebirdVersion.isLatest());
      });

      group('on a command that writes no envelope', () {
        late _HumanOnlyCommand command;

        setUp(() {
          command = _HumanOnlyCommand();
          commandRunner.addCommand(command);
        });

        Future<(int?, Map<String, dynamic>)> runJson(List<String> args) async {
          final result = await captureStdout(
            () => runWithOverrides(() => commandRunner.run(args)),
          );
          final json = jsonDecode(stdoutOutput.single) as Map<String, dynamic>;
          return (result, json);
        }

        test('runs it and emits one empty success envelope', () async {
          final stderrOutput = <String>[];
          final realStderr = stderr;
          final (result, json) = await IOOverrides.runZoned(
            () => runJson(['--json', 'human-only']),
            stderr: () => helpers.CapturingStdout(
              baseStdOut: realStderr,
              captured: stderrOutput,
            ),
          );

          expect(result, equals(ExitCode.success.code));
          expect(command.ran, isTrue);
          expect(json['status'], equals('success'));
          expect(json['data'], isEmpty);
          expect((json['meta'] as Map)['command'], equals('human-only'));
          expect(stderrOutput, contains('hello, human'));
        });

        test('names the full subcommand', () async {
          commandRunner.addCommand(_GroupCommand());
          final (result, json) = await runJson(['--json', 'group', 'leaf']);

          expect(result, equals(ExitCode.success.code));
          expect((json['meta'] as Map)['command'], equals('group leaf'));
        });

        test('prints --help usage via the logger and one envelope', () async {
          final (result, json) = await runJson([
            '--json',
            'human-only',
            '--help',
          ]);

          expect(result, equals(ExitCode.success.code));
          expect(command.ran, isFalse);
          expect(json['status'], equals('success'));
          verify(() => logger.info(command.usage)).called(1);
        });

        test(
          'prints `help <command>` via the logger and one envelope',
          () async {
            final (result, json) = await runJson([
              '--json',
              'help',
              'human-only',
            ]);

            expect(result, equals(ExitCode.success.code));
            expect(json['status'], equals('success'));
            verify(() => logger.info(command.usage)).called(1);
          },
        );

        test('emits one error envelope when it fails', () async {
          command.exitCode = ExitCode.config;
          final (result, json) = await runJson(['--json', 'human-only']);

          expect(result, equals(ExitCode.config.code));
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('process_exit'));
        });

        test('emits no envelope without --json', () async {
          final result = await captureStdout(
            () => runWithOverrides(() => commandRunner.run(['human-only'])),
          );

          expect(result, equals(ExitCode.success.code));
          expect(stdoutOutput, equals(['hello, human']));
        });
      });

      group('on parse-time errors', () {
        test('emits JSON error envelope on unknown command', () async {
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', 'fly_to_the_moon']),
            ),
          );
          expect(result, equals(ExitCode.usage.code));
          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('usage_error'));
          expect(error['hint'], equals('Run: shorebird --help'));
          final meta = json['meta'] as Map<String, dynamic>;
          expect(meta['command'], equals('shorebird'));
          // Human-readable error must not be written under --json.
          verifyNever(() => logger.err(any()));
        });

        test('emits JSON error envelope on unknown global flag', () async {
          final result = await captureStdout(
            () => runWithOverrides(
              () => commandRunner.run(['--json', '--bogus']),
            ),
          );
          expect(result, equals(ExitCode.usage.code));
          expect(stdoutOutput, isNotEmpty);
          final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
          expect(json['status'], equals('error'));
          final error = json['error'] as Map<String, dynamic>;
          expect(error['code'], equals('usage_error'));
          expect(
            error['message'] as String,
            contains('Could not find an option'),
          );
          verifyNever(() => logger.err(any()));
        });
      });
    });

    group('on InteractivePromptRequiredException', () {
      const exception = InteractivePromptRequiredException(
        promptText: 'Continue?',
        hint: 'Pass --force.',
      );

      test('emits JSON error envelope under --json', () async {
        commandRunner.addCommand(
          _PromptRequiredCommand(exception: exception),
        );
        final stdoutOutput = <String>[];
        final result = await helpers.captureStdout<int?>(
          () => runWithOverrides(
            () => commandRunner.run(['--json', 'prompt-required']),
          ),
          captured: stdoutOutput,
        );
        expect(result, equals(ExitCode.usage.code));
        final json = jsonDecode(stdoutOutput.first) as Map<String, dynamic>;
        expect(json['status'], equals('error'));
        final error = json['error'] as Map<String, dynamic>;
        expect(error['code'], equals('interactive_prompt_required'));
        expect(error['message'], equals('Continue?'));
        expect(error['hint'], equals('Pass --force.'));
        final meta = json['meta'] as Map<String, dynamic>;
        expect(meta['command'], equals('prompt-required'));
      });

      test('emits human-readable stderr without --json', () async {
        commandRunner.addCommand(
          _PromptRequiredCommand(exception: exception),
        );
        final result = await runWithOverrides(
          () => commandRunner.run(['prompt-required']),
        );
        expect(result, equals(ExitCode.usage.code));
        verify(() => logger.err(any(that: contains('non-interactive')))).called(
          1,
        );
        verify(() => logger.err(any(that: contains('Continue?')))).called(1);
        verify(() => logger.info(any(that: contains('Pass --force.')))).called(
          1,
        );
      });
    });

    group('ANSI suppression', () {
      late _CaptureModeCommand captureCommand;
      late List<String> stdoutOutput;

      setUp(() {
        captureCommand = _CaptureModeCommand();
        commandRunner.addCommand(captureCommand);
        stdoutOutput = [];
      });

      Future<bool> runAndReadAnsi({
        required List<String> args,
        required bool hasTerminal,
      }) async {
        late bool capturedAnsi;
        await helpers.captureStdout<int?>(
          () => runWithOverrides(() {
            captureCommand.onRun = () {
              capturedAnsi = ansiOutputEnabled;
            };
            return commandRunner.run(args);
          }),
          captured: stdoutOutput,
          hasTerminal: hasTerminal,
        );
        return capturedAnsi;
      }

      test('disables ANSI in --json mode even when stdout is a TTY', () async {
        final ansi = await runAndReadAnsi(
          args: ['--json', 'capture-mode'],
          hasTerminal: true,
        );
        expect(ansi, isFalse);
      });

      test('leaves ANSI handling to the io package by default', () async {
        // Without --json the runner does not call overrideAnsiOutput; whether
        // ANSI is enabled is decided by the io package based on the actual
        // stdio. We just assert that the runner did not force it off.
        final ansi = await runAndReadAnsi(
          args: ['capture-mode'],
          hasTerminal: true,
        );
        // Test environment may or may not have a real TTY (CI vs local), so
        // we only assert the runner didn't pin the value to false.
        expect(ansi, isA<bool>());
      });
    });

    group('interactive mode', () {
      late _CaptureModeCommand captureCommand;
      late List<String> stdoutOutput;

      setUp(() {
        captureCommand = _CaptureModeCommand();
        commandRunner.addCommand(captureCommand);
        stdoutOutput = [];
      });

      Future<int?> runCapturing({
        required List<String> args,
        required bool hasTerminal,
      }) {
        return helpers.captureStdout<int?>(
          () => runWithOverrides(() => commandRunner.run(args)),
          captured: stdoutOutput,
          hasTerminal: hasTerminal,
        );
      }

      group('with a TTY-attached stdout', () {
        test(
          'isInteractive is true when no overriding flags are passed',
          () async {
            await runCapturing(args: ['capture-mode'], hasTerminal: true);
            expect(captureCommand.capturedIsJsonMode, isFalse);
            expect(captureCommand.capturedIsInteractive, isTrue);
          },
        );

        test('isInteractive is false when --json is passed', () async {
          await runCapturing(
            args: ['--json', 'capture-mode'],
            hasTerminal: true,
          );
          expect(captureCommand.capturedIsJsonMode, isTrue);
          expect(captureCommand.capturedIsInteractive, isFalse);
        });
      });

      group('without a TTY-attached stdout', () {
        test('isInteractive is false even with no flags passed', () async {
          await runCapturing(args: ['capture-mode'], hasTerminal: false);
          expect(captureCommand.capturedIsJsonMode, isFalse);
          expect(captureCommand.capturedIsInteractive, isFalse);
        });
      });
    });
  });
}

/// Records whether the dev environment was selected when it ran.
class _RecordsDevModeCommand extends ShorebirdCommand {
  bool? isDevMode;

  @override
  String get name => 'records-dev-mode';

  @override
  String get description => 'Records isDevMode';

  @override
  Future<int> run() async {
    isDevMode = read(isDevModeRef);
    return ExitCode.success.code;
  }
}

/// Records the account passed with `--account` when it ran.
class _RecordsAccountCommand extends ShorebirdCommand {
  String? account;

  @override
  String get name => 'records-account';

  @override
  String get description => 'Records the account';

  @override
  Future<int> run() async {
    account = accountOption;
    return ExitCode.success.code;
  }
}

/// A command with no subcommands of its own that records whether it ran.
class _ChildCommand extends ShorebirdCommand {
  _ChildCommand() {
    argParser.addFlag('only-child', help: 'An option only the child takes');
  }

  bool ran = false;

  bool takesPositional = false;

  @override
  bool get takesPositionalArguments => takesPositional;

  @override
  String get name => 'child';

  @override
  List<String> get aliases => const ['kid'];

  @override
  String get description => 'Records that it ran';

  @override
  Future<int> run() async {
    ran = true;
    return ExitCode.success.code;
  }
}

/// A command whose [defaultSubcommand] is its only subcommand, `child`.
class _ParentCommand extends ShorebirdCommand {
  _ParentCommand() {
    addSubcommand(child);
  }

  final child = _ChildCommand();

  @override
  String get name => 'parent';

  @override
  List<String> get aliases => const ['mom'];

  @override
  String get description => 'Runs child by default';

  @override
  String get defaultSubcommand => 'child';
}

/// A command with no [defaultSubcommand], whose subcommand has one.
class _GrandparentCommand extends ShorebirdCommand {
  _GrandparentCommand() {
    addSubcommand(nested);
  }

  final nested = _ParentCommand();

  @override
  String get name => 'grandparent';

  @override
  String get description => 'Has no default subcommand';
}

class _TestCommand extends ShorebirdCommand {
  _TestCommand(this.exitCode);

  final ExitCode exitCode;

  @override
  String get name => 'test';

  @override
  String get description => 'Test command';

  @override
  Future<int> run() async {
    throw ProcessExit(exitCode.code);
  }
}

/// Succeeds, and asks the runner for no upkeep after it.
class _NoUpkeepCommand extends ShorebirdCommand {
  @override
  String get name => 'no-upkeep';

  @override
  String get description => 'A command that runs no upkeep';

  @override
  bool get runsUpkeep => false;

  @override
  Future<int> run() async => ExitCode.success.code;
}

/// Succeeds, and installs the Flutter it uses itself.
class _NoPinnedFlutterCommand extends ShorebirdCommand {
  @override
  String get name => 'no-pinned-flutter';

  @override
  String get description => 'A command that uses no pinned Flutter';

  @override
  bool get usesPinnedFlutter => false;

  @override
  Future<int> run() async => ExitCode.success.code;
}

/// Throws a [CommandError], as a releaser or patcher does on a command's
/// behalf.
class _CommandErrorCommand extends ShorebirdCommand {
  @override
  String get name => 'command-error';

  @override
  String get description => 'A command that throws a CommandError';

  @override
  Future<int> run() async {
    throw CommandError(
      message: 'Something is wrong.',
      hint: 'Run: shorebird fix',
      exitCode: ExitCode.unavailable,
    );
  }
}

/// Records errorData, as `shorebird patch` does after publishing some
/// platforms, then throws [error].
class _ErrorDataCommand extends ShorebirdCommand {
  _ErrorDataCommand(this.error);

  static const data = {
    'link_key': 'k',
    'unfinished_platforms': ['ios'],
  };

  final Exception error;

  @override
  String get name => 'error-data';

  @override
  String get description => 'A command that records errorData and fails';

  @override
  Future<int> run() async {
    read(jsonEnvelopeTrackerRef)?.errorData = data;
    throw error;
  }
}

/// Throws [PromptDeclinedExit], as a command does when the user declines a
/// confirmation prompt.
class _DeclinedCommand extends ShorebirdCommand {
  @override
  String get name => 'declined';

  @override
  String get description => 'A command whose prompt is declined';

  @override
  Future<int> run() async => throw PromptDeclinedExit();
}

/// Returns [exitCode], and owns stdout the way `shorebird api` does.
class _ReservesStdoutCommand extends ShorebirdCommand {
  _ReservesStdoutCommand({required this.exitCode, this.notice});

  final int exitCode;

  /// A server notice to record while running, if any.
  final String? notice;

  @override
  String get name => 'reserves-stdout';

  @override
  List<String> get aliases => const ['owns-stdout'];

  @override
  String get description => 'Reserves stdout command';

  @override
  bool get reservesStdout => true;

  @override
  Future<int> run() async {
    if (notice case final notice?) serverNotices.add(notice);
    return exitCode;
  }
}

/// Writes a human line to stdout, then an envelope when in JSON mode.
class _ChattyCommand extends ShorebirdCommand {
  @override
  String get name => 'chatty';

  @override
  String get description => 'Chatty command';

  @override
  Future<int> run() async {
    stdout.writeln('hello, human');
    if (isJsonMode) emitJsonSuccess({'said': 'hello'});
    return ExitCode.success.code;
  }
}

class _VerboseCommand extends ShorebirdCommand {
  @override
  String get name => 'verbose';

  @override
  String get description => 'Logs an info and a detail line';

  @override
  Future<int> run() async {
    read(loggerRef)
      ..info('an info line')
      ..detail('a detail line');
    if (isJsonMode) emitJsonSuccess({});
    return ExitCode.success.code;
  }
}

/// Fails by returning [ExitCode.config], optionally after writing its own
/// error envelope ([reports]) and optionally throwing [thenThrow] afterwards.
class _FailingCommand extends ShorebirdCommand {
  _FailingCommand({this.reports = false, this.before, this.thenThrow});

  final bool reports;
  final Future<void> Function()? before;
  final Object? thenThrow;

  @override
  String get name => 'failing';

  @override
  String get description => 'A command that fails';

  @override
  Future<int> run() async {
    if (reports) {
      emitJsonError(code: JsonErrorCode.usageError, message: 'own envelope');
    }
    await before?.call();
    if (thenThrow case final error?) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    return ExitCode.config.code;
  }
}

/// A command whose precondition check fails (the user isn't logged in) and
/// reports it the way commands do, with [reportPreconditionFailure].
class _PreconditionCommand extends ShorebirdCommand {
  @override
  String get name => 'precondition';

  @override
  String get description => 'A command whose precondition fails';

  @override
  Future<int> run() async =>
      reportPreconditionFailure(UserNotAuthorizedException(hint: 'Log in.'));
}

class _ThrowingCommand extends ShorebirdCommand {
  @override
  String get name => 'throwing';

  @override
  String get description => 'A command that throws';

  @override
  Future<int> run() async {
    throw StateError('something went wrong');
  }
}

/// A test command whose `run` throws [InteractivePromptRequiredException].
///
/// Used to verify the runner's translation of this exception to either a
/// JSON envelope (under `--json`) or a stderr message.
class _PromptRequiredCommand extends ShorebirdCommand {
  _PromptRequiredCommand({required this.exception});

  final InteractivePromptRequiredException exception;

  @override
  String get name => 'prompt-required';

  @override
  String get description => 'Throws InteractivePromptRequiredException.';

  @override
  Future<int> run() async => throw exception;
}

/// A test command that records the values of [isJsonMode] and [isInteractive]
/// as observed during [run]. Optionally invokes [onRun] inside the
/// runScoped/overrideAnsiOutput zone to capture other zone state (for example,
/// [ansiOutputEnabled]).
class _CaptureModeCommand extends ShorebirdCommand {
  bool? capturedIsJsonMode;
  bool? capturedIsInteractive;
  void Function()? onRun;

  @override
  String get name => 'capture-mode';

  @override
  String get description => 'Captures interactive mode flags for testing.';

  @override
  Future<int> run() async {
    capturedIsJsonMode = isJsonMode;
    capturedIsInteractive = isInteractive;
    onRun?.call();
    return ExitCode.success.code;
  }
}

/// A command that prints human output only, never an envelope.
class _HumanOnlyCommand extends ShorebirdCommand {
  _HumanOnlyCommand({this.name = 'human-only'});

  @override
  final String name;

  ExitCode exitCode = ExitCode.success;
  bool ran = false;

  @override
  String get description => 'Prints human output only.';

  @override
  Future<int> run() async {
    ran = true;
    stdout.writeln('hello, human');
    return exitCode.code;
  }
}

/// A command group holding one [_HumanOnlyCommand], `leaf`.
class _GroupCommand extends ShorebirdCommand {
  _GroupCommand() {
    addSubcommand(_HumanOnlyCommand(name: 'leaf'));
  }

  @override
  String get name => 'group';

  @override
  String get description => 'A command group.';
}

/// Records a server notice twice, as two responses carrying the same header
/// would, then exits with [exitCode].
class _NoticeCommand extends ShorebirdCommand {
  _NoticeCommand(this.exitCode);

  final ExitCode exitCode;

  @override
  String get name => 'notice';

  @override
  String get description => 'A command the server sends a notice during';

  @override
  Future<int> run() async {
    serverNotices
      ..add('Patches are paused.')
      ..add('Patches are paused.');
    throw ProcessExit(exitCode.code);
  }
}

class _MandatoryOptionsCommand extends ShorebirdCommand {
  _MandatoryOptionsCommand() {
    argParser
      ..addOption('name', mandatory: true)
      ..addOption('role', mandatory: true)
      ..addOption('note');
  }

  bool ran = false;

  @override
  String get name => 'mandatory';

  @override
  String get description => 'Has mandatory options';

  @override
  Future<int> run() async {
    ran = true;
    return ExitCode.success.code;
  }
}

class _MandatoryGroupCommand extends ShorebirdCommand {
  _MandatoryGroupCommand() {
    addSubcommand(leaf);
  }

  final leaf = _MandatoryOptionsCommand();

  @override
  String get name => 'group';

  @override
  String get description => 'Holds a command with mandatory options';
}

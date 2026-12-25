import 'dart:io';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/cache_pruning.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/commands.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(FlutterPathCommand, () {
    const pinnedRevision = 'pinned1234567890';
    const requestedRevision = 'requested1234567890';
    late Directory tempDirectory;
    late String pinnedPath;
    late String requestedPath;
    late Directory pinsDirectory;

    late ArgResults argResults;
    late FlutterDownloadAccess flutterDownloadAccess;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late FlutterPathCommand command;

    R runWithOverrides<R>(R Function() body, {bool json = false}) {
      return runScoped(
        body,
        values: {
          flutterDownloadAccessRef.overrideWith(() => flutterDownloadAccess),
          isJsonModeRef.overrideWith(() => json),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
        },
      );
    }

    Future<({int exitCode, List<String> stdout})> runCommand() async {
      final captured = <String>[];
      final exitCode = await captureStdout(
        () => runWithOverrides(command.run),
        captured: captured,
      );
      return (exitCode: exitCode, stdout: captured);
    }

    Future<({int exitCode, Map<String, dynamic> error})> runJsonError() async {
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      return (exitCode: exitCode, error: json['error'] as Map<String, dynamic>);
    }

    setUp(() {
      tempDirectory = Directory.systemTemp.createTempSync();
      addTearDown(() => tempDirectory.deleteSync(recursive: true));
      pinnedPath = p.join(tempDirectory.path, pinnedRevision);
      requestedPath = p.join(tempDirectory.path, requestedRevision);
      pinsDirectory = Directory(p.join(tempDirectory.path, 'flutter_pins'));
      argResults = MockArgResults();
      flutterDownloadAccess = MockFlutterDownloadAccess();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      command = FlutterPathCommand()..testArgResults = argResults;
      // The working directory is shared by this file's tests.
      addTearDown(() {
        final shorebirdYaml = File('shorebird.yaml');
        if (shorebirdYaml.existsSync()) shorebirdYaml.deleteSync();
      });

      when(() => argResults['flutter-version']).thenReturn(null);
      when(() => argResults['install']).thenReturn(false);
      when(() => argResults['download-token']).thenReturn(false);
      when(() => flutterDownloadAccess.isGated(any())).thenReturn(false);
      when(() => argResults['upgrade-check']).thenReturn(false);
      when(() => argResults.rest).thenReturn([]);
      when(() => logger.level).thenReturn(Level.info);
      when(() => shorebirdEnv.flutterRevision).thenReturn(pinnedRevision);
      when(() => shorebirdEnv.flutterPinsDirectory).thenReturn(pinsDirectory);
      when(
        () => shorebirdEnv.logsDirectory,
      ).thenReturn(Directory(p.join(tempDirectory.path, 'logs')));
      when(
        () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
      ).thenReturn(true);
      when(
        () => shorebirdFlutter.installDirectory(revision: pinnedRevision),
      ).thenReturn(Directory(pinnedPath));
      when(
        () => shorebirdFlutter.installDirectory(revision: requestedRevision),
      ).thenReturn(Directory(requestedPath));
      when(
        () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
      ).thenAnswer((_) async => requestedRevision);
    });

    test('has correct name', () {
      expect(command.name, equals('path'));
      expect(command.reservesStdout, isTrue);
      expect(command.usesPinnedFlutter, isFalse);
    });

    group('runsUpkeep', () {
      test('is true without --install', () {
        expect(command.runsUpkeep, isTrue);
      });

      // The shims run it before every flutter and dart call.
      test('is false with --install', () {
        when(() => argResults['install']).thenReturn(true);
        expect(command.runsUpkeep, isFalse);
      });

      // The shim passes it for `flutter upgrade`.
      test('is false with --upgrade-check', () {
        when(() => argResults['upgrade-check']).thenReturn(true);
        expect(command.runsUpkeep, isFalse);
      });
    });

    group('when shorebird.yaml is not UTF-8', () {
      setUp(() {
        File('shorebird.yaml').writeAsBytesSync([0xff, 0xfe, 0x0a]);
      });

      test('names the file in a config error', () async {
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.config.code));
        expect(error['code'], equals('precondition_failed'));
        expect(
          error['message'],
          allOf(
            startsWith("Couldn't read "),
            contains('${p.separator}shorebird.yaml: '),
          ),
        );
        expect(error['hint'], equals('Make it readable, as UTF-8 text.'));
      });
    });

    group('when --flutter-version is omitted', () {
      test('prints only the pinned Flutter directory', () async {
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.success.code));
        expect(result.stdout, equals([pinnedPath]));
        verifyNever(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        );
        verifyNever(() => shorebirdFlutter.fetchRemoteRefs());
      });

      test('records the install as used so pruning keeps it', () async {
        await runCommand();
        expect(
          File(p.join(pinnedPath, lastUsedStampName)).existsSync(),
          isTrue,
        );
      });

      test('fails and suggests precache when not installed', () async {
        when(
          () => shorebirdFlutter.isInstalled(revision: pinnedRevision),
        ).thenReturn(false);
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.unavailable.code));
        expect(result.stdout, isEmpty);
      });
    });

    test('treats latest as the pinned Flutter', () async {
      when(() => argResults['flutter-version']).thenReturn('latest');
      final result = await runCommand();
      expect(result.stdout, equals([pinnedPath]));
    });

    group('when --flutter-version names a version', () {
      setUp(() {
        when(() => argResults['flutter-version']).thenReturn('3.38.5');
      });

      test('prints the resolved revision directory', () async {
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.success.code));
        expect(result.stdout, equals([requestedPath]));
        verify(
          () => shorebirdFlutter.resolveInstalledFlutterRevision('3.38.5'),
        ).called(1);
        verifyNever(() => shorebirdFlutter.fetchRemoteRefs());
      });

      test('fails when the revision is not installed', () async {
        when(
          () => shorebirdFlutter.isInstalled(revision: requestedRevision),
        ).thenReturn(false);
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.unavailable.code));
        expect(result.stdout, isEmpty);
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(error, {
          'code': 'precondition_failed',
          'message': 'Flutter 3.38.5 is not installed.',
          'hint': 'Run: shorebird flutter precache --flutter-version 3.38.5',
        });
      });

      test('fails when the version is unknown locally', () async {
        when(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        ).thenAnswer((_) async => null);
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(error['message'], equals('Flutter 3.38.5 is not installed.'));
        expect(error['hint'], contains('shorebird flutter versions list'));
      });

      test('fails when resolving throws', () async {
        when(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        ).thenThrow(const ProcessException('git', ['for-each-ref']));
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(error['message'], equals('Flutter 3.38.5 is not installed.'));
      });
    });

    group('when a shorebird.yaml pins flutter_version', () {
      void pin(String value) {
        File('shorebird.yaml').writeAsStringSync('''
app_id: test-app-id
flutter_version: $value
''');
      }

      test('prints the pinned version directory', () async {
        pin('3.38.5');
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.success.code));
        expect(result.stdout, equals([requestedPath]));
        verify(
          () => shorebirdFlutter.resolveInstalledFlutterRevision('3.38.5'),
        ).called(1);
      });

      test('finds the pin from a subdirectory', () async {
        pin('3.38.5');
        final subdirectory = Directory('lib')..createSync();
        final result = await IOOverrides.runZoned(
          runCommand,
          getCurrentDirectory: () => subdirectory.absolute,
        );
        expect(result.stdout, equals([requestedPath]));
      });

      test('--flutter-version wins over the pin', () async {
        pin('3.38.5');
        when(() => argResults['flutter-version']).thenReturn('latest');
        final result = await runCommand();
        expect(result.stdout, equals([pinnedPath]));
        verifyNever(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        );
      });

      test('resolves a major.minor prefix to the newest version on '
          'disk', () async {
        pin('3.38');
        when(
          () => shorebirdFlutter.getInstalledVersions(),
        ).thenAnswer((_) async => ['3.38.4', '3.38.5', '3.39.0']);
        final result = await runCommand();
        expect(result.stdout, equals([requestedPath]));
        verify(
          () => shorebirdFlutter.resolveInstalledFlutterRevision('3.38.5'),
        ).called(1);
        verifyNever(() => shorebirdFlutter.fetchRemoteRefs());
      });

      test('resolves an LTS line to its newest build on disk', () async {
        pin('3.44-lts');
        when(() => shorebirdFlutter.getInstalledVersions()).thenAnswer(
          (_) async => ['3.44.9-lts.1', '3.44.9-lts.2', '3.44.9'],
        );
        final result = await runCommand();
        expect(result.stdout, equals([requestedPath]));
        verify(
          () =>
              shorebirdFlutter.resolveInstalledFlutterRevision('3.44.9-lts.2'),
        ).called(1);
      });

      test('fails when no version on disk matches a prefix', () async {
        pin('3.38');
        when(
          () => shorebirdFlutter.getInstalledVersions(),
        ).thenAnswer((_) async => null);
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(error, {
          'code': 'precondition_failed',
          'message': 'Flutter 3.38 (from shorebird.yaml) is not installed.',
          'hint': 'Run: shorebird flutter versions list',
        });
      });

      test('names the pin when its Flutter is not installed', () async {
        pin('3.38.5');
        when(
          () => shorebirdFlutter.isInstalled(revision: requestedRevision),
        ).thenReturn(false);
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(error, {
          'code': 'precondition_failed',
          'message': 'Flutter 3.38.5 (from shorebird.yaml) is not installed.',
          'hint': 'Run: shorebird flutter precache --flutter-version 3.38.5',
        });
      });

      test('writes no pin cache entry without --install', () async {
        pin('3.38.5');
        await runCommand();
        expect(pinsDirectory.existsSync(), isFalse);
      });

      test('refuses a flutter_version it cannot read', () async {
        File('shorebird.yaml').writeAsStringSync('flutter_version:\n  3.38\n');
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.config.code));
        expect(error, {
          'code': 'precondition_failed',
          'message':
              "Couldn't read flutter_version in shorebird.yaml. Write it as a "
              'top-level line, such as `flutter_version: 3.38`.',
        });
      });

      test('ignores a parent pin when the nearest shorebird.yaml has '
          'none', () async {
        pin('3.38.5');
        final app = Directory('app')..createSync();
        File('app/shorebird.yaml').writeAsStringSync('app_id: x\n');
        addTearDown(() => app.deleteSync(recursive: true));
        final result = await IOOverrides.runZoned(
          runCommand,
          getCurrentDirectory: () => app.absolute,
        );
        expect(result.stdout, equals([pinnedPath]));
      });

      test('refuses a pin that is not a version', () async {
        pin('stable');
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.config.code));
        expect(error['code'], equals('precondition_failed'));
        expect(
          error['message'],
          equals(
            '"stable" is not a Flutter version Shorebird can pin. Use a '
            'version (3.38.7), a major.minor prefix for the newest one we '
            'serve (3.38), or a Shorebird Flutter commit. Ranges, "x" and '
            "channels aren't supported. (from shorebird.yaml)",
          ),
        );
      });
    });

    group('with --install', () {
      setUp(() {
        when(() => argResults['install']).thenReturn(true);
        when(
          () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
        ).thenReturn(false);
        when(
          () => shorebirdFlutter.installRevision(
            revision: any(named: 'revision'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => shorebirdFlutter.ensureLegacyFlutterJarArtifacts(
            revision: any(named: 'revision'),
            runPubGet: any(named: 'runPubGet'),
          ),
        ).thenAnswer((_) async {});
        when(() => shorebirdFlutter.fetchRemoteRefs()).thenAnswer((_) async {});
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => requestedRevision);
      });

      test("installs and prints the CLI's own Flutter", () async {
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.success.code));
        expect(result.stdout, equals([pinnedPath]));
        verifyInOrder([
          () => shorebirdFlutter.installRevision(revision: pinnedRevision),
          // What the shim's own build of an app with a legacy plugin needs,
          // without a pub get ahead of the user's command.
          () => shorebirdFlutter.ensureLegacyFlutterJarArtifacts(
            revision: pinnedRevision,
            runPubGet: false,
          ),
        ]);
        verifyNever(() => shorebirdFlutter.fetchRemoteRefs());
      });

      group('when a shorebird.yaml pins flutter_version', () {
        setUp(() {
          File('shorebird.yaml').writeAsStringSync('flutter_version: 3.38\n');
        });

        test('resolves from the refs on disk without fetching', () async {
          when(
            () => shorebirdFlutter.getInstalledVersions(),
          ).thenAnswer((_) async => ['3.38.4']);
          final result = await runCommand();
          expect(result.stdout, equals([requestedPath]));
          verify(
            () => shorebirdFlutter.resolveInstalledFlutterRevision('3.38.4'),
          ).called(1);
          verify(
            () => shorebirdFlutter.installRevision(revision: requestedRevision),
          ).called(1);
          verifyNever(() => shorebirdFlutter.fetchRemoteRefs());
        });

        test('fetches when the refs on disk lack it', () async {
          when(
            () => shorebirdFlutter.getInstalledVersions(),
          ).thenAnswer((_) async => ['3.37.0']);
          when(
            () => shorebirdFlutter.getVersions(),
          ).thenAnswer((_) async => ['3.37.0', '3.38.1', '3.38.2']);
          final result = await runCommand();
          expect(result.stdout, equals([requestedPath]));
          verify(() => shorebirdFlutter.fetchRemoteRefs()).called(1);
          verify(
            () => shorebirdFlutter.resolveFlutterRevision('3.38.2'),
          ).called(1);
          verify(
            () => shorebirdFlutter.installRevision(revision: requestedRevision),
          ).called(1);
        });

        group('the pin cache', () {
          File entry() => File(p.join(pinsDirectory.path, '3.38'));

          setUp(() {
            when(
              () => shorebirdFlutter.getInstalledVersions(),
            ).thenAnswer((_) async => ['3.38.4']);
          });

          // The command logs a failed write through a ShorebirdLogger of its
          // own at this level. At verbose that prints it, rather than
          // appending to a log file in an earlier test's deleted directory.
          Future<({int exitCode, List<String> stdout})> runVerbose() {
            when(() => logger.level).thenReturn(Level.verbose);
            return runCommand();
          }

          test('records the revision the pin resolved to, and the '
              "CLI's Flutter revision it resolved under", () async {
            final result = await runCommand();
            expect(result.exitCode, equals(ExitCode.success.code));
            expect(
              entry().readAsStringSync(),
              equals('$requestedRevision $pinnedRevision\n'),
            );
            // Only the entry: no temporary file left behind.
            expect(
              pinsDirectory.listSync().map((e) => p.basename(e.path)),
              equals(['3.38']),
            );
          });

          test('replaces an older entry', () async {
            entry()
              ..createSync(recursive: true)
              ..writeAsStringSync('old\n');
            await runCommand();
            expect(
              entry().readAsStringSync(),
              equals('$requestedRevision $pinnedRevision\n'),
            );
          });

          test('writes nothing when the install fails', () async {
            when(
              () => shorebirdFlutter.installRevision(
                revision: any(named: 'revision'),
              ),
            ).thenThrow(Exception('clone failed'));
            await runCommand();
            expect(pinsDirectory.existsSync(), isFalse);
          });

          test('still prints the path when the cache is not '
              'writable', () async {
            // A file where the directory goes: creating it fails.
            pinsDirectory.parent.createSync(recursive: true);
            File(pinsDirectory.path).writeAsStringSync('');
            final result = await runVerbose();
            expect(result.exitCode, equals(ExitCode.success.code));
            expect(result.stdout, equals([requestedPath]));
          });

          test('leaves no temporary file when the rename fails', () async {
            // A directory, with a file in it, where the entry goes.
            File(
              p.join(entry().path, 'occupied'),
            ).createSync(recursive: true);
            final result = await runVerbose();
            expect(result.exitCode, equals(ExitCode.success.code));
            expect(
              pinsDirectory.listSync().map((e) => p.basename(e.path)),
              equals(['3.38']),
            );
          });
        });

        test('fails when Shorebird has no such Flutter', () async {
          when(
            () => shorebirdFlutter.getInstalledVersions(),
          ).thenAnswer((_) async => null);
          when(
            () => shorebirdFlutter.getVersions(),
          ).thenAnswer((_) async => ['3.37.0']);
          final (:exitCode, :error) = await runJsonError();
          expect(exitCode, equals(ExitCode.software.code));
          expect(error, {
            'code': 'precondition_failed',
            'message':
                'Flutter 3.38 (from shorebird.yaml) is not available to '
                'Shorebird.',
            'hint': 'Run: shorebird flutter versions list',
          });
          verifyNever(
            () => shorebirdFlutter.installRevision(
              revision: any(named: 'revision'),
            ),
          );
        });
      });

      group('for a gated Flutter', () {
        late ShorebirdEnv requestedEnv;

        setUp(() {
          File('shorebird.yaml').writeAsStringSync(
            'flutter_version: 3.44.9-lts.2\n',
          );
          requestedEnv = MockShorebirdEnv();
          when(() => requestedEnv.flutterRevision).thenReturn(
            requestedRevision,
          );
          when(
            () => shorebirdEnv.copyWith(
              flutterRevisionOverride: requestedRevision,
            ),
          ).thenReturn(requestedEnv);
          when(() => argResults['download-token']).thenReturn(true);
          when(
            () => flutterDownloadAccess.isGated(requestedRevision),
          ).thenReturn(true);
          // As the real one: only the requested Flutter has a token.
          when(() => flutterDownloadAccess.token).thenAnswer(
            (_) => read(shorebirdEnvRef).flutterRevision == requestedRevision
                ? 'the-token'
                : null,
          );
        });

        test('prints the token on a second line, for the shims', () async {
          final result = await runCommand();
          expect(result.exitCode, equals(ExitCode.success.code));
          expect(result.stdout, equals([requestedPath, 'the-token']));
        });

        test('writes no pin cache entry, so the shims ask again', () async {
          await runCommand();
          expect(pinsDirectory.existsSync(), isFalse);
        });

        test('prints only the path without --download-token', () async {
          when(() => argResults['download-token']).thenReturn(false);
          expect((await runCommand()).stdout, equals([requestedPath]));
        });

        test('prints only the path when there is no token', () async {
          when(() => flutterDownloadAccess.token).thenReturn(null);
          expect((await runCommand()).stdout, equals([requestedPath]));
        });

        test('says why it was refused, as the refusal exits', () async {
          when(
            () => shorebirdFlutter.installRevision(
              revision: any(named: 'revision'),
            ),
          ).thenThrow(
            CommandError(
              message: 'No access.',
              hint: 'Ask for it.',
              exitCode: ExitCode.noPerm,
            ),
          );
          final result = await runCommand();
          expect(result.exitCode, equals(ExitCode.noPerm.code));
          expect(result.stdout, isEmpty);
          final (:exitCode, :error) = await runJsonError();
          expect(exitCode, equals(ExitCode.noPerm.code));
          expect(error['message'], equals('No access.'));
          expect(error['hint'], equals('Ask for it.'));
        });

        test('leaves the token out of --json', () async {
          final (:exitCode, :json) = await captureJson(
            () => runWithOverrides(command.run, json: true),
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect('$json', isNot(contains('the-token')));
        });

        test("leaves the token out of the CLI's log file", () async {
          final logFile = File(p.join(tempDirectory.path, 'test.log'))
            ..createSync();
          final captured = <String>[];
          final realStdout = stdout;
          await IOOverrides.runZoned(
            () => runWithOverrides(command.run),
            stdout: () => LoggingStdout(
              baseStdOut: CapturingStdout(
                baseStdOut: realStdout,
                captured: captured,
              ),
              logFile: logFile,
            ),
          );
          expect(captured, equals([requestedPath, 'the-token']));
          expect(logFile.readAsStringSync(), contains(requestedPath));
          expect(logFile.readAsStringSync(), isNot(contains('the-token')));
        });
      });

      test("writes no pin cache entry for the CLI's own Flutter", () async {
        await runCommand();
        expect(pinsDirectory.existsSync(), isFalse);
      });

      test('writes no pin cache entry for a --flutter-version Shorebird '
          "wouldn't pin", () async {
        when(() => argResults['flutter-version']).thenReturn('3.38.x');
        final result = await runCommand();
        expect(result.stdout, equals([requestedPath]));
        expect(pinsDirectory.existsSync(), isFalse);
      });

      test('records a --flutter-version in the pin cache', () async {
        when(() => argResults['flutter-version']).thenReturn('3.38.5');
        await runCommand();
        expect(
          File(p.join(pinsDirectory.path, '3.38.5')).readAsStringSync(),
          equals('$requestedRevision $pinnedRevision\n'),
        );
      });

      test('fetches for a version the refs on disk lack', () async {
        when(() => argResults['flutter-version']).thenReturn('3.38.5');
        when(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        ).thenAnswer((_) async => null);
        final result = await runCommand();
        expect(result.stdout, equals([requestedPath]));
        verify(() => shorebirdFlutter.fetchRemoteRefs()).called(1);
        verify(
          () => shorebirdFlutter.resolveFlutterRevision('3.38.5'),
        ).called(1);
      });

      test('fails, printing no path, when the install fails', () async {
        when(
          () => shorebirdFlutter.installRevision(
            revision: any(named: 'revision'),
          ),
        ).thenThrow(Exception('clone failed'));
        final result = await runCommand();
        expect(result.exitCode, equals(ExitCode.software.code));
        expect(result.stdout, isEmpty);
      });
    });

    group('with --upgrade-check', () {
      setUp(() {
        when(() => argResults['upgrade-check']).thenReturn(true);
        when(
          () => shorebirdFlutter.fetchRemoteRefs(allowStale: false),
        ).thenAnswer((_) async {});
        when(
          () => shorebirdFlutter.getVersions(),
        ).thenAnswer((_) async => ['3.38.4', '3.38.5', '3.41.2']);
        when(
          () => shorebirdFlutter.resolveFlutterRevision(any()),
        ).thenAnswer((_) async => requestedRevision);
      });

      group('when a shorebird.yaml pins a prefix', () {
        setUp(() {
          File('shorebird.yaml').writeAsStringSync('flutter_version: 3.38\n');
        });

        test('prints the version it resolves to and the newest, after '
            'fetching', () async {
          final result = await runCommand();
          expect(result.exitCode, equals(ExitCode.success.code));
          expect(result.stdout, equals(['3.38.5', '3.41.2']));
          verify(
            () => shorebirdFlutter.fetchRemoteRefs(allowStale: false),
          ).called(1);
          verify(
            () => shorebirdFlutter.resolveFlutterRevision('3.38.5'),
          ).called(1);
          verifyNever(
            () => shorebirdFlutter.installRevision(
              revision: any(named: 'revision'),
            ),
          );
          expect(pinsDirectory.existsSync(), isFalse);
        });

        test('never offers an LTS build as the newest', () async {
          when(
            () => shorebirdFlutter.getVersions(),
          ).thenAnswer((_) async => ['3.38.5', '3.41.2', '3.44.9-lts.1']);
          final result = await runCommand();
          expect(result.stdout, equals(['3.38.5', '3.41.2']));
        });

        test('emits both in JSON mode', () async {
          final (:exitCode, :json) = await captureJson(
            () => runWithOverrides(command.run, json: true),
          );
          expect(exitCode, equals(ExitCode.success.code));
          expect(
            json['data'],
            equals({'version': '3.38.5', 'newest_version': '3.41.2'}),
          );
        });

        test('fails when Shorebird has no such Flutter', () async {
          when(
            () => shorebirdFlutter.getVersions(),
          ).thenAnswer((_) async => ['3.41.2']);
          final (:exitCode, :error) = await runJsonError();
          expect(exitCode, equals(ExitCode.software.code));
          expect(error, {
            'code': 'precondition_failed',
            'message':
                'Flutter 3.38 (from shorebird.yaml) is not available to '
                'Shorebird.',
            'hint': 'Run: shorebird flutter versions list',
          });
        });

        // Not from the refs on disk, which can't tell whether a newer
        // Flutter exists.
        test('fails when the fetch fails', () async {
          when(
            () => shorebirdFlutter.fetchRemoteRefs(allowStale: false),
          ).thenThrow(Exception('no network'));
          final (:exitCode, :error) = await runJsonError();
          expect(exitCode, equals(ExitCode.software.code));
          expect(error['code'], equals('fetch_failed'));
          expect(
            error['message'],
            equals('Failed to fetch Flutter versions: Exception: no network'),
          );
          verifyNever(() => shorebirdFlutter.getVersions());
        });

        test('fails when the versions cannot be listed', () async {
          when(
            () => shorebirdFlutter.getVersions(),
          ).thenThrow(const ProcessException('git', [], 'no refs'));
          final (:exitCode, :error) = await runJsonError();
          expect(exitCode, equals(ExitCode.software.code));
          expect(error['code'], equals('fetch_failed'));
          expect(
            error['message'],
            startsWith('Failed to fetch Flutter versions: '),
          );
        });
      });

      test('prints a full version pin as it is', () async {
        when(() => argResults['flutter-version']).thenReturn('3.38.4');
        final result = await runCommand();
        expect(result.stdout, equals(['3.38.4', '3.41.2']));
      });

      test('fails with no pin', () async {
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.usage.code));
        expect(error, {
          'code': 'usage_error',
          'message': 'No Flutter pin to check.',
          'hint': 'Set flutter_version in shorebird.yaml.',
        });
        verifyNever(
          () => shorebirdFlutter.fetchRemoteRefs(
            allowStale: any(named: 'allowStale'),
          ),
        );
      });
    });

    test('refuses a version passed as an argument', () async {
      when(() => argResults.rest).thenReturn(['3.38.5']);
      final (:exitCode, :error) = await runJsonError();
      expect(exitCode, equals(ExitCode.usage.code));
      expect(error, {
        'code': 'usage_error',
        'message': 'shorebird flutter path takes no arguments.',
        'hint':
            'Pass a version with --flutter-version, e.g. '
            '--flutter-version=3.38.5',
      });
      verifyNever(
        () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
      );
    });

    for (final alias in ['system', 'fvm']) {
      test('refuses --flutter-version=$alias', () async {
        when(() => argResults['flutter-version']).thenReturn(alias);
        final (:exitCode, :error) = await runJsonError();
        expect(exitCode, equals(ExitCode.usage.code));
        expect(
          error['message'],
          equals(
            '--flutter-version=$alias is not supported by '
            'shorebird flutter path.',
          ),
        );
        verifyNever(
          () => shorebirdFlutter.resolveInstalledFlutterRevision(any()),
        );
      });
    }

    group('in JSON mode', () {
      test('emits the path and revision', () async {
        final (:exitCode, :json) = await captureJson(
          () => runWithOverrides(command.run, json: true),
        );
        expect(exitCode, equals(ExitCode.success.code));
        expect(
          json['data'],
          equals({'path': pinnedPath, 'revision': pinnedRevision}),
        );
      });

      test('emits an error when not installed', () async {
        when(
          () => shorebirdFlutter.isInstalled(revision: any(named: 'revision')),
        ).thenReturn(false);
        final (:exitCode, :json) = await captureJson(
          () => runWithOverrides(command.run, json: true),
        );
        expect(exitCode, equals(ExitCode.unavailable.code));
        expect(json['error'], {
          'code': 'precondition_failed',
          'message': "Shorebird's Flutter is not installed.",
          'hint': 'Run: shorebird flutter precache',
        });
      });
    });
  });
}

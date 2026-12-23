// cspell:words FFFD
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(IOSDeploy, () {
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late Progress progress;
    late ShorebirdProcess shorebirdProcess;
    late Process process;
    late IOSink ioSink;
    late ShorebirdEnv shorebirdEnv;
    late IOSDeploy iosDeploy;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        },
      );
    }

    setUp(() {
      logger = MockShorebirdLogger();
      platform = TestNativePlatform();
      shorebirdProcess = MockShorebirdProcess();
      process = MockProcess();
      progress = MockProgress();
      ioSink = MockIOSink();
      shorebirdEnv = MockShorebirdEnv();
      iosDeploy = const IOSDeploy();

      final tempDir = Directory.systemTemp.createTempSync();

      when(() => shorebirdEnv.shorebirdRoot).thenReturn(tempDir);
      when(
        () => shorebirdEnv.flutterDirectory,
      ).thenReturn(Directory(p.join(tempDir.path, 'bin', 'cache', 'flutter')));
      when(() => logger.progress(any())).thenReturn(progress);
      when(
        () => shorebirdProcess.start(any(), any()),
      ).thenAnswer((_) async => process);
      when(() => process.stdout).thenAnswer((_) => const Stream.empty());
      when(() => process.stderr).thenAnswer((_) => const Stream.empty());
      when(() => process.stdin).thenReturn(ioSink);
      when(
        () => process.exitCode,
      ).thenAnswer((_) async => ExitCode.success.code);
      when(() => process.kill()).thenReturn(true);
    });

    group('installAndLaunchApp', () {
      setUp(() {
        runWithOverrides(
          () => IOSDeploy.iosDeployExecutable.createSync(recursive: true),
        );
      });

      test('executes correct command when deviceId is provided', () async {
        when(() => process.stdout).thenAnswer((_) => const Stream.empty());
        when(
          () => shorebirdProcess.start(any(), any()),
        ).thenAnswer((_) async => process);
        const bundlePath = 'test-bundle-path';
        const deviceId = 'test-device-id';
        await runWithOverrides(
          () => iosDeploy.installAndLaunchApp(
            bundlePath: bundlePath,
            deviceId: deviceId,
          ),
        );
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '--id',
            deviceId,
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('executes correct command when deviceId is not provided', () async {
        when(() => process.stdout).thenAnswer((_) => const Stream.empty());
        when(
          () => shorebirdProcess.start(any(), any()),
        ).thenAnswer((_) async => process);
        const bundlePath = 'test-bundle-path';
        await runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('exits with code 70 on process exception', () async {
        final exception = Exception('oops');
        when(() => shorebirdProcess.start(any(), any())).thenThrow(exception);
        const bundlePath = 'test-bundle-path';
        final exitCode = await runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        expect(exitCode, equals(ExitCode.software.code));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
        verify(() => logger.err('[ios-deploy] failed: $exception')).called(1);
      });

      test('dumps backtrace on process stopped', () async {
        final completer = Completer<int>();
        when(
          () => process.stdout,
        ).thenAnswer((_) => Stream.value(utf8.encode('PROCESS_STOPPED')));
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => ioSink.writeln('thread backtrace all'));
        completer.complete(ExitCode.software.code);
        await expectLater(exitCode, completion(equals(ExitCode.software.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('detaches on process stopped', () async {
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File(
            '$fixturesDirectory/ios-deploy/process_stopped.txt',
          ).openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => ioSink.writeln('thread backtrace all'));
        await untilCalled(() => ioSink.writeln('process detach'));
        completer.complete(ExitCode.software.code);
        await expectLater(exitCode, completion(equals(ExitCode.software.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('kills process on process exited', () async {
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File(
            '$fixturesDirectory/ios-deploy/process_exited.txt',
          ).openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => process.kill());
        completer.complete(ExitCode.software.code);
        await expectLater(exitCode, completion(equals(ExitCode.software.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('kills process on process detached', () async {
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File(
            '$fixturesDirectory/ios-deploy/process_detached.txt',
          ).openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => process.kill());
        completer.complete(ExitCode.software.code);
        await expectLater(exitCode, completion(equals(ExitCode.software.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('handles process resuming', () async {
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File(
            '$fixturesDirectory/ios-deploy/process_resuming.txt',
          ).openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => progress.complete('Started app'));
        completer.complete(ExitCode.success.code);
        await expectLater(exitCode, completion(equals(ExitCode.success.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);

        // Removes leading [...] from lines that start with [...]
        verify(
          () => progress.update(
            """Using 82b15a4a69ad47c74fe3e71b62a6a6e2842efe25 (D22AP, iPhone X, iphoneos, arm64, 16.3.1, 20D67) a.k.a. 'Felix’s iPhone'.""",
          ),
        ).called(1);

        // Does not remove leading [  x%] from lines that start with [  x%]
        verify(
          () => progress.update(
            '''[  7%] Copying /Users/felix/Development/github.com/shorebirdtech/_shorebird/shorebird/bin/cache/previews/b3be02c7-97a8-4135-be71-814cc43d096e/ios_1.0.4+7.app/Base.lproj/Main.storyboardc/BYZ-38-t0r-view-8bC-Xf-vdC.nib to device''',
          ),
        ).called(1);
      });

      test('kills process on sigint', () async {
        final signal = MockProcessSignal();
        final controller = StreamController<ProcessSignal>();
        iosDeploy = IOSDeploy(sigint: signal);
        when(signal.watch).thenAnswer((_) => controller.stream);
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File('$fixturesDirectory/ios-deploy/success.txt').openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => progress.complete('Started app'));
        controller.add(ProcessSignal.sigint);
        await untilCalled(() => process.kill());
        completer.complete(ExitCode.success.code);
        await expectLater(exitCode, completion(equals(ExitCode.success.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('stops listening for sigint once the process exits', () async {
        final signal = MockProcessSignal();
        final controller = StreamController<ProcessSignal>.broadcast();
        iosDeploy = IOSDeploy(sigint: signal);
        when(signal.watch).thenAnswer((_) => controller.stream);
        when(() => process.stdout).thenAnswer((_) => const Stream.empty());
        when(
          () => process.exitCode,
        ).thenAnswer((_) async => ExitCode.success.code);

        await runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: 'test-bundle-path'),
        );

        expect(controller.hasListener, isFalse);
        verify(
          () => logger.detail('[ios-deploy] exited with code: 0'),
        ).called(1);
      });

      test(
        'kills the started process when listening for sigint fails',
        () async {
          final signal = MockProcessSignal();
          iosDeploy = IOSDeploy(sigint: signal);
          when(signal.watch).thenThrow(const SignalException('watch failed'));

          final exitCode = await runWithOverrides(
            () => iosDeploy.installAndLaunchApp(bundlePath: 'test-bundle-path'),
          );

          expect(exitCode, equals(ExitCode.software.code));
          verify(() => process.kill()).called(1);
        },
      );

      test('does not kill the process after it exits normally', () async {
        when(() => process.stdout).thenAnswer((_) => const Stream.empty());
        when(
          () => process.exitCode,
        ).thenAnswer((_) async => ExitCode.success.code);

        await runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: 'test-bundle-path'),
        );

        verifyNever(() => process.kill());
      });

      test(
        'does not listen for sigint when the process fails to start',
        () async {
          final signal = MockProcessSignal();
          iosDeploy = IOSDeploy(sigint: signal);
          when(
            () => shorebirdProcess.start(any(), any()),
          ).thenThrow(const ProcessException('ios-deploy', [], 'oops'));

          final exitCode = await runWithOverrides(
            () => iosDeploy.installAndLaunchApp(bundlePath: 'test-bundle-path'),
          );

          expect(exitCode, equals(ExitCode.software.code));
          verifyNever(signal.watch);
        },
      );

      test('handles process stderr', () async {
        const message = 'test-stderr';
        final completer = Completer<int>();
        when(
          () => process.stderr,
        ).thenAnswer((_) => Stream.value(utf8.encode(message)));
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => logger.detail(message));
        completer.complete(ExitCode.software.code);
        await expectLater(exitCode, completion(equals(ExitCode.software.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });

      test('keeps logging when the app prints malformed UTF-8', () async {
        final stdout = StreamController<List<int>>();
        final stderr = StreamController<List<int>>();
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer((_) => stdout.stream);
        when(() => process.stderr).thenAnswer((_) => stderr.stream);
        when(() => process.exitCode).thenAnswer((_) => completer.future);

        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: 'test-bundle-path'),
        );
        stdout
          ..add(utf8.encode('(lldb)     run\nsuccess\n'))
          ..add([...utf8.encode('bad '), 0xFF, ...utf8.encode('\nafter\n')]);
        stderr.add([0xFF, ...utf8.encode(' stderr\n')]);
        await untilCalled(() => logger.info('after'));
        await untilCalled(() => logger.detail('\u{FFFD} stderr'));
        completer.complete(ExitCode.success.code);

        await expectLater(exitCode, completion(equals(ExitCode.success.code)));
        verify(() => logger.info('bad \u{FFFD}')).called(1);
      });

      test('exits with code 0 on success', () async {
        final completer = Completer<int>();
        when(() => process.stdout).thenAnswer(
          (_) => File('$fixturesDirectory/ios-deploy/success.txt').openRead(),
        );
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const bundlePath = 'test-bundle-path';
        final exitCode = runWithOverrides(
          () => iosDeploy.installAndLaunchApp(bundlePath: bundlePath),
        );
        await untilCalled(() => progress.complete('Started app'));
        completer.complete(ExitCode.success.code);
        await expectLater(exitCode, completion(equals(ExitCode.success.code)));
        verify(
          () => shorebirdProcess.start(any(that: endsWith('ios-deploy')), [
            '--debug',
            '-r',
            '--bundle',
            bundlePath,
          ]),
        ).called(1);
      });
    });

    group('detectFailures', () {
      test('handles no provisioning profile error (1)', () {
        const line = IOSDeploy.noProvisioningProfileErrorOne;
        final result = detectFailures(line, logger);
        expect(result, equals(line));
        verify(
          () => logger.err(IOSDeploy.noProvisioningProfileInstructions),
        ).called(1);
      });

      test('handles no provisioning profile error (2)', () {
        const line = IOSDeploy.noProvisioningProfileErrorTwo;
        final result = detectFailures(line, logger);
        expect(result, equals(line));
        verify(
          () => logger.err(IOSDeploy.noProvisioningProfileInstructions),
        ).called(1);
      });

      test('handles device locked', () {
        const line = IOSDeploy.deviceLockedError;
        final result = detectFailures(line, logger);
        expect(result, equals(line));
        verify(
          () => logger.err(IOSDeploy.deviceLockedFixInstructions),
        ).called(1);
      });

      test('handles unknown error', () {
        const line = IOSDeploy.unknownAppLaunchError;
        final result = detectFailures(line, logger);
        expect(result, equals(line));
        verify(
          () => logger.err(IOSDeploy.unknownErrorFixInstructions),
        ).called(1);
      });

      test('always returns original line', () {
        const line = 'test-line';
        final result = detectFailures(line, logger);
        expect(result, equals(line));
        verifyNever(() => logger.err(any()));
      });
    });

    group('installIfNeeded', () {
      test('does nothing if ios-deploy is already installed', () async {
        runWithOverrides(
          () => IOSDeploy.iosDeployExecutable.createSync(recursive: true),
        );
        await expectLater(
          runWithOverrides(() async => iosDeploy.installIfNeeded()),
          completes,
        );

        verifyNever(() => shorebirdProcess.run(any(), any()));
      });

      test('throws ProcessException if flutter precache fails', () async {
        when(() => shorebirdProcess.run(any(), any())).thenAnswer(
          (_) async => ShorebirdProcessResult(
            exitCode: ExitCode.software.code,
            stdout: null,
            stderr: 'oh no',
          ),
        );

        await expectLater(
          runWithOverrides(iosDeploy.installIfNeeded),
          throwsA(isA<ProcessException>()),
        );
      });

      test(
        '''throws Exception if ios-deploy is not installed after running flutter precache''',
        () async {
          when(() => shorebirdProcess.run(any(), any())).thenAnswer(
            (_) async => ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout: null,
              stderr: null,
            ),
          );
          await expectLater(
            runWithOverrides(iosDeploy.installIfNeeded),
            throwsA(isA<Exception>()),
          );
        },
      );

      test(
        '''completes successfully if ios-deploy is installed after running flutter precache''',
        () async {
          when(() => shorebirdProcess.run(any(), any())).thenAnswer((_) async {
            runWithOverrides(
              () => IOSDeploy.iosDeployExecutable.createSync(recursive: true),
            );
            return ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout: null,
              stderr: null,
            );
          });
          await expectLater(
            runWithOverrides(() async => iosDeploy.installIfNeeded()),
            completes,
          );

          verify(
            () => shorebirdProcess.run('flutter', ['precache', '--ios']),
          ).called(1);
          verify(progress.complete).called(1);
        },
      );
    });
  });
}

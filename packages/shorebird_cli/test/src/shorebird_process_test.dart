// cspell:ignore asdfasdf FFFD
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group('ShorebirdProcess', () {
    const flutterStorageBaseUrlEnv = {
      'FLUTTER_STORAGE_BASE_URL': 'https://download.shorebird.dev',
    };

    late EngineConfig engineConfig;
    late FlutterDownloadAccess flutterDownloadAccess;
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late ProcessWrapper processWrapper;
    late Process startProcess;
    late ShorebirdProcessResult runProcessResult;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdProcess shorebirdProcess;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        () => body(),
        values: {
          engineConfigRef.overrideWith(() => engineConfig),
          flutterDownloadAccessRef.overrideWith(() => flutterDownloadAccess),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        },
      );
    }

    setUp(() {
      engineConfig = const EngineConfig.empty();
      flutterDownloadAccess = MockFlutterDownloadAccess();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform(
        environment: {},
        operatingSystem: NativePlatform.linux,
      );
      processWrapper = MockProcessWrapper();
      runProcessResult = MockProcessResult();
      startProcess = MockProcess();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdProcess = runWithOverrides(
        () => ShorebirdProcess(processWrapper: processWrapper),
      );

      when(
        () => shorebirdEnv.flutterBinaryFile,
      ).thenReturn(File(p.join('bin', 'cache', 'flutter', 'bin', 'flutter')));
      when(
        () => shorebirdEnv.downloadUrl,
      ).thenReturn('https://download.shorebird.dev');

      when(() => runProcessResult.stderr).thenReturn('stderr');
      when(() => runProcessResult.stdout).thenReturn('stdout');
      when(() => runProcessResult.exitCode).thenReturn(ExitCode.success.code);

      when(() => logger.level).thenReturn(Level.info);
    });

    test('ShorebirdProcessResult can be instantiated as a const', () {
      expect(
        () => const ShorebirdProcessResult(exitCode: 0, stdout: '', stderr: ''),
        returnsNormally,
      );
    });

    group('run', () {
      setUp(() {
        when(
          () => processWrapper.run(
            any(),
            any(),
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: any(named: 'runInShell'),
          ),
        ).thenAnswer((_) async => runProcessResult);
      });

      test('can override runInShell', () async {
        await runWithOverrides(
          () => shorebirdProcess.run('git', ['pull'], runInShell: true),
        );

        verify(
          () => processWrapper.run(
            'git',
            ['pull'],
            environment: {},
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test('forwards non-flutter executables to Process.run', () async {
        await runWithOverrides(
          () => shorebirdProcess.run('git', ['pull'], workingDirectory: '~'),
        );

        verify(
          () => processWrapper.run(
            'git',
            ['pull'],
            environment: {},
            workingDirectory: '~',
          ),
        ).called(1);
      });

      test(
        'runs resolved executable paths without a shell or extra quotes on '
        'windows',
        () async {
          platform = platform.copyWith(operatingSystem: NativePlatform.windows);
          const executable =
              r'C:\Program Files\Android\Android Studio\jbr\bin\java.exe';
          await runWithOverrides(
            () => shorebirdProcess.run(executable, ['--version']),
          );
          verify(
            () => processWrapper.run(
              executable,
              ['--version'],
              environment: any(named: 'environment'),
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        },
      );

      test(
        'runs vended flutter without a shell or extra quotes on windows',
        () async {
          platform = platform.copyWith(operatingSystem: NativePlatform.windows);
          final flutterBinaryFile = File(
            p.join(
              'First Last',
              '.shorebird',
              'bin',
              'cache',
              'flutter',
              'abc',
              'bin',
              'flutter.bat',
            ),
          );
          when(
            () => shorebirdEnv.flutterBinaryFile,
          ).thenReturn(flutterBinaryFile);
          await runWithOverrides(
            () => shorebirdProcess.run('flutter', ['precache', '--android']),
          );
          verify(
            () => processWrapper.run(
              flutterBinaryFile.path,
              ['precache', '--android'],
              environment: flutterStorageBaseUrlEnv,
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        },
      );

      test('runs bare command names in a shell on windows', () async {
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        await runWithOverrides(
          () => shorebirdProcess.run('git', ['pull']),
        );
        verify(
          () => processWrapper.run(
            'git',
            ['pull'],
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test('replaces "flutter" with our local flutter', () async {
        await runWithOverrides(
          () => shorebirdProcess.run('flutter', [
            '--version',
          ], workingDirectory: '~'),
        );

        verify(
          () => processWrapper.run(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['--version'],
            environment: flutterStorageBaseUrlEnv,
            workingDirectory: '~',
          ),
        ).called(1);
      });

      test('points flutter at the download url from shorebirdEnv', () async {
        when(
          () => shorebirdEnv.downloadUrl,
        ).thenReturn('http://localhost:8080');
        await runWithOverrides(
          () => shorebirdProcess.run('flutter', ['--version']),
        );

        verify(
          () => processWrapper.run(
            any(),
            ['--version'],
            environment: {'FLUTTER_STORAGE_BASE_URL': 'http://localhost:8080'},
            workingDirectory: any(named: 'workingDirectory'),
          ),
        ).called(1);
      });

      group('with a download token', () {
        setUp(() {
          when(() => flutterDownloadAccess.token).thenReturn('the-token');
        });

        test('gives it to flutter in the environment', () async {
          await runWithOverrides(
            () => shorebirdProcess.run('flutter', ['--version']),
          );
          verify(
            () => processWrapper.run(
              any(),
              ['--version'],
              environment: {
                ...flutterStorageBaseUrlEnv,
                'SHOREBIRD_DOWNLOAD_TOKEN': 'the-token',
              },
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
          final logged = verify(() => logger.detail(captureAny())).captured;
          expect(logged.join(), isNot(contains('the-token')));
        });

        test('replaces one inherited from an outer run', () async {
          platform = platform.copyWith(
            environment: {'SHOREBIRD_DOWNLOAD_TOKEN': 'outer-token'},
          );
          Future<Map<String, String>> environment() async {
            await runWithOverrides(
              () => shorebirdProcess.run('flutter', ['--version']),
            );
            return verify(
                  () => processWrapper.run(
                    any(),
                    ['--version'],
                    environment: captureAny(named: 'environment'),
                    workingDirectory: any(named: 'workingDirectory'),
                  ),
                ).captured.single
                as Map<String, String>;
          }

          expect(
            await environment(),
            containsPair('SHOREBIRD_DOWNLOAD_TOKEN', 'the-token'),
          );
          // Empty is unset to Flutter.
          when(() => flutterDownloadAccess.token).thenReturn(null);
          expect(
            await environment(),
            containsPair('SHOREBIRD_DOWNLOAD_TOKEN', ''),
          );
        });

        test('gives it to nothing else', () async {
          await runWithOverrides(() => shorebirdProcess.run('git', ['pull']));
          verify(
            () => processWrapper.run(
              'git',
              ['pull'],
              environment: {},
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        });
      });

      test('does not replace flutter with our local flutter if'
          ' useVendedFlutter is false', () async {
        await runWithOverrides(
          () => shorebirdProcess.run(
            'flutter',
            ['--version'],
            workingDirectory: '~',
            useVendedFlutter: false,
          ),
        );

        verify(
          () => processWrapper.run(
            'flutter',
            ['--version'],
            environment: {},
            workingDirectory: '~',
          ),
        ).called(1);
      });

      test('Updates environment if useVendedFlutter is true', () async {
        await runWithOverrides(
          () => shorebirdProcess.run(
            'flutter',
            ['--version'],
            workingDirectory: '~',
            environment: {'ENV_VAR': 'asdfasdf'},
          ),
        );

        verify(
          () => processWrapper.run(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['--version'],
            workingDirectory: '~',
            environment: {'ENV_VAR': 'asdfasdf', ...flutterStorageBaseUrlEnv},
          ),
        ).called(1);
      });

      test(
        'Makes no changes to environment if useVendedFlutter is false',
        () async {
          await runWithOverrides(
            () => shorebirdProcess.run(
              'flutter',
              ['--version'],
              workingDirectory: '~',
              useVendedFlutter: false,
              environment: {'ENV_VAR': 'asdfasdf'},
            ),
          );

          verify(
            () => processWrapper.run(
              'flutter',
              ['--version'],
              workingDirectory: '~',
              environment: {'ENV_VAR': 'asdfasdf'},
            ),
          ).called(1);
        },
      );

      test('adds local-engine arguments if set', () async {
        engineConfig = EngineConfig(
          localEngineSrcPath: p.join('path', 'to', 'engine', 'src'),
          localEngine: 'android_release_arm64',
          localEngineHost: 'host_release',
        );
        final localEngineSrcPath = p.join('path', 'to', 'engine', 'src');
        shorebirdProcess = ShorebirdProcess(processWrapper: processWrapper);

        await runWithOverrides(() => shorebirdProcess.run('flutter', []));

        verify(
          () => processWrapper.run(
            any(),
            [
              '--local-engine-src-path=$localEngineSrcPath',
              '--local-engine=android_release_arm64',
              '--local-engine-host=host_release',
            ],
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
          ),
        ).called(1);
      });

      test('logs stdout and stderr', () async {
        await runWithOverrides(() => shorebirdProcess.run('flutter', []));

        verify(() => logger.detail(any(that: contains('stdout')))).called(1);
        verify(() => logger.detail(any(that: contains('stderr')))).called(1);
      });
    });

    group('runSync', () {
      setUp(() {
        when(
          () => processWrapper.runSync(
            any(),
            any(),
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: any(named: 'runInShell'),
          ),
        ).thenReturn(runProcessResult);
      });

      test('can override runInShell', () {
        runWithOverrides(
          () => shorebirdProcess.runSync('git', ['pull'], runInShell: true),
        );

        verify(
          () => processWrapper.runSync(
            'git',
            ['pull'],
            environment: {},
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test('forwards non-flutter executables to Process.runSync', () async {
        runWithOverrides(
          () =>
              shorebirdProcess.runSync('git', ['pull'], workingDirectory: '~'),
        );

        verify(
          () => processWrapper.runSync(
            'git',
            ['pull'],
            environment: {},
            workingDirectory: '~',
          ),
        ).called(1);
      });

      test(
        'runs resolved executable paths without a shell or extra quotes on '
        'windows',
        () {
          platform = platform.copyWith(operatingSystem: NativePlatform.windows);
          const executable =
              r'C:\Program Files\Android\Android Studio\jbr\bin\java.exe';
          runWithOverrides(
            () => shorebirdProcess.runSync(executable, ['--version']),
          );
          verify(
            () => processWrapper.runSync(
              executable,
              ['--version'],
              environment: any(named: 'environment'),
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        },
      );

      test('runs bare command names in a shell on windows', () {
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        runWithOverrides(
          () => shorebirdProcess.runSync('where.exe', ['java']),
        );
        verify(
          () => processWrapper.runSync(
            'where.exe',
            ['java'],
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test('replaces "flutter" with our local flutter', () {
        runWithOverrides(
          () => shorebirdProcess.runSync('flutter', [
            '--version',
          ], workingDirectory: '~'),
        );

        verify(
          () => processWrapper.runSync(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['--version'],
            environment: flutterStorageBaseUrlEnv,
            workingDirectory: '~',
          ),
        ).called(1);
      });

      test(
        '''does not replace flutter with our local flutter if useVendedFlutter is false''',
        () {
          runWithOverrides(
            () => shorebirdProcess.runSync(
              'flutter',
              ['--version'],
              workingDirectory: '~',
              useVendedFlutter: false,
            ),
          );

          verify(
            () => processWrapper.runSync(
              'flutter',
              ['--version'],
              environment: {},
              workingDirectory: '~',
            ),
          ).called(1);
        },
      );

      test('Updates environment if useVendedFlutter is true', () {
        runWithOverrides(
          () => shorebirdProcess.runSync(
            'flutter',
            ['--version'],
            workingDirectory: '~',
            environment: {'ENV_VAR': 'asdfasdf'},
          ),
        );

        verify(
          () => processWrapper.runSync(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['--version'],
            workingDirectory: '~',
            environment: {'ENV_VAR': 'asdfasdf', ...flutterStorageBaseUrlEnv},
          ),
        ).called(1);
      });

      test('Makes no changes to environment if useVendedFlutter is false', () {
        runWithOverrides(
          () => shorebirdProcess.runSync(
            'flutter',
            ['--version'],
            workingDirectory: '~',
            useVendedFlutter: false,
            environment: {'ENV_VAR': 'asdfasdf'},
          ),
        );

        verify(
          () => processWrapper.runSync(
            'flutter',
            ['--version'],
            workingDirectory: '~',
            environment: {'ENV_VAR': 'asdfasdf'},
          ),
        ).called(1);
      });

      group('when log level is verbose', () {
        setUp(() {
          when(() => logger.level).thenReturn(Level.verbose);
        });

        test('passes --verbose to flutter executable', () {
          runWithOverrides(() => shorebirdProcess.runSync('flutter', []));

          verify(
            () => processWrapper.runSync(
              any(),
              ['--verbose'],
              environment: any(named: 'environment'),
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        });
      });

      group('when result has non-zero exit code', () {
        setUp(() {
          when(() => runProcessResult.exitCode).thenReturn(1);
          when(() => runProcessResult.stdout).thenReturn('out');
          when(() => runProcessResult.stderr).thenReturn('err');
        });

        test('logs stdout and stderr if present', () {
          runWithOverrides(() => shorebirdProcess.runSync('flutter', []));

          verify(() => logger.detail(any(that: contains('stdout')))).called(1);
          verify(() => logger.detail(any(that: contains('stderr')))).called(1);
        });
      });
    });

    group('stream', () {
      late Process streamProcess;

      setUp(() {
        streamProcess = MockProcess();
        when(
          () => processWrapper.start(
            any(),
            any(),
            environment: any(named: 'environment'),
            mode: ProcessStartMode.inheritStdio,
          ),
        ).thenAnswer((_) async => streamProcess);
        when(
          () => streamProcess.exitCode,
        ).thenAnswer((_) async => ExitCode.success.code);
      });

      test('proxies to start with correct mode', () async {
        await expectLater(
          runWithOverrides(() => shorebirdProcess.stream('git', ['pull'])),
          completion(equals(ExitCode.success.code)),
        );

        verify(
          () => processWrapper.start(
            'git',
            ['pull'],
            environment: {},
            mode: ProcessStartMode.inheritStdio,
          ),
        ).called(1);
      });

      group('with an API key in the environment', () {
        setUp(() {
          platform = platform.copyWith(
            environment: {'SHOREBIRD_TOKEN': 'the-key'},
          );
        });

        Future<Map<String, String>> environment(String executable) async {
          await runWithOverrides(
            () => shorebirdProcess.stream(executable, ['build']),
          );
          return verify(
                () => processWrapper.start(
                  any(),
                  ['build'],
                  environment: captureAny(named: 'environment'),
                  mode: ProcessStartMode.inheritStdio,
                ),
              ).captured.single
              as Map<String, String>;
        }

        test('keeps it from flutter and nothing else', () async {
          expect(
            await environment('flutter'),
            containsPair('SHOREBIRD_TOKEN', ''),
          );
          expect(await environment('git'), isEmpty);
        });

        test('leaves it to a flutter that needs a download token', () async {
          when(() => flutterDownloadAccess.token).thenReturn('the-token');
          expect(
            await environment('flutter'),
            isNot(contains('SHOREBIRD_TOKEN')),
          );
        });
      });

      test('invokes onStart with the spawned process', () async {
        Process? received;
        final exit = await runWithOverrides(
          () => shorebirdProcess.stream(
            'git',
            ['pull'],
            onStart: (p) => received = p,
          ),
        );

        expect(exit, ExitCode.success.code);
        expect(identical(received, streamProcess), isTrue);
      });

      group('in json mode', () {
        late _CapturingIOSink capturedStderr;

        R runInJsonMode<R>(R Function() body) {
          return runScoped(
            () => IOOverrides.runZoned(body, stderr: () => capturedStderr),
            values: {
              engineConfigRef.overrideWith(() => engineConfig),
              isJsonModeRef.overrideWith(() => true),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
            },
          );
        }

        setUp(() {
          capturedStderr = _CapturingIOSink();
          when(
            () => processWrapper.start(
              any(),
              any(),
              environment: any(named: 'environment'),
            ),
          ).thenAnswer((_) async => streamProcess);
          when(
            () => streamProcess.stdout,
          ).thenAnswer((_) => Stream.value(utf8.encode('built app.aab')));
          when(
            () => streamProcess.stderr,
          ).thenAnswer((_) => Stream.value(utf8.encode('a gradle warning')));
        });

        // inheritStdio hands the child our real fd 1, where IOOverrides
        // cannot follow it -- the one stream the caller is parsing as JSON.
        test('pipes rather than inheriting stdio', () async {
          await expectLater(
            runInJsonMode(() => shorebirdProcess.stream('git', ['pull'])),
            completion(equals(ExitCode.success.code)),
          );

          verify(
            () => processWrapper.start(
              'git',
              ['pull'],
              environment: {},
            ),
          ).called(1);
          verifyNever(
            () => processWrapper.start(
              any(),
              any(),
              environment: any(named: 'environment'),
              mode: ProcessStartMode.inheritStdio,
            ),
          );
        });

        test("forwards both of the child's streams to stderr", () async {
          await runInJsonMode(() => shorebirdProcess.stream('git', ['pull']));

          expect(
            utf8.decode(capturedStderr.bytes),
            allOf(contains('built app.aab'), contains('a gradle warning')),
          );
        });
      });
    });

    group('start', () {
      setUp(() {
        when(
          () => processWrapper.start(
            any(),
            any(),
            runInShell: any(named: 'runInShell'),
            environment: any(named: 'environment'),
          ),
        ).thenAnswer((_) async => startProcess);
      });

      test('forwards non-flutter executables to Process.run', () async {
        await runWithOverrides(() => shorebirdProcess.start('git', ['pull']));

        verify(
          () => processWrapper.start('git', ['pull'], environment: {}),
        ).called(1);
      });

      test('can override runInShell', () async {
        await runWithOverrides(
          () => shorebirdProcess.start('git', ['pull'], runInShell: true),
        );

        verify(
          () => processWrapper.start(
            'git',
            ['pull'],
            environment: {},
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test(
        'runs resolved executable paths without a shell or extra quotes on '
        'windows',
        () async {
          platform = platform.copyWith(operatingSystem: NativePlatform.windows);
          const executable =
              r'C:\Program Files\Android\Android Studio\jbr\bin\java.exe';
          await runWithOverrides(
            () => shorebirdProcess.start(executable, ['--version']),
          );
          verify(
            () => processWrapper.start(
              executable,
              ['--version'],
              environment: any(named: 'environment'),
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).called(1);
        },
      );

      test('runs bare command names in a shell on windows', () async {
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        await runWithOverrides(
          () => shorebirdProcess.start('git', ['pull']),
        );
        verify(
          () => processWrapper.start(
            'git',
            ['pull'],
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
            runInShell: true,
          ),
        ).called(1);
      });

      test('replaces "flutter" with our local flutter', () async {
        await runWithOverrides(
          () => shorebirdProcess.start('flutter', ['run']),
        );

        verify(
          () => processWrapper.start(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['run'],
            environment: flutterStorageBaseUrlEnv,
          ),
        ).called(1);
      });

      test('does not replace flutter with our local flutter if'
          ' useVendedFlutter is false', () async {
        await runWithOverrides(
          () => shorebirdProcess.start('flutter', [
            '--version',
          ], useVendedFlutter: false),
        );

        verify(
          () => processWrapper.start('flutter', ['--version'], environment: {}),
        ).called(1);
      });
      test('Updates environment if useVendedFlutter is true', () async {
        await runWithOverrides(
          () => shorebirdProcess.start(
            'flutter',
            ['--version'],
            environment: {'ENV_VAR': 'asdfasdf'},
          ),
        );

        verify(
          () => processWrapper.start(
            any(
              that: contains(
                p.join('bin', 'cache', 'flutter', 'bin', 'flutter'),
              ),
            ),
            ['--version'],
            environment: {'ENV_VAR': 'asdfasdf', ...flutterStorageBaseUrlEnv},
          ),
        ).called(1);
      });

      test(
        'Makes no changes to environment if useVendedFlutter is false',
        () async {
          await runWithOverrides(
            () => shorebirdProcess.start(
              'flutter',
              ['--version'],
              useVendedFlutter: false,
              environment: {'hello': 'world'},
            ),
          );

          verify(
            () => processWrapper.start(
              'flutter',
              ['--version'],
              environment: {'hello': 'world'},
            ),
          ).called(1);
        },
      );
    });

    test(
      'executes a script in a path with spaces and arguments with spaces',
      () async {
        final hostPlatform = NativePlatform.current!;
        platform = TestNativePlatform(
          operatingSystem: hostPlatform.operatingSystem,
          environment: hostPlatform.environment,
        );
        final realProcess = runWithOverrides(ShorebirdProcess.new);
        final tempDir = Directory.systemTemp.createTempSync('shorebird test ');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final scriptDir = Directory(
          p.join(tempDir.path, 'First Last', 'bin'),
        )..createSync(recursive: true);

        final File script;
        if (hostPlatform.isWindows) {
          script = File(p.join(scriptDir.path, 'flutter.bat'))
            ..writeAsStringSync('@echo off\r\necho arg=%~1\r\n');
        } else {
          script = File(p.join(scriptDir.path, 'flutter'))
            ..writeAsStringSync('#!/bin/sh\necho "arg=\$1"\n');
          Process.runSync('chmod', ['+x', script.path]);
        }
        when(() => shorebirdEnv.flutterBinaryFile).thenReturn(script);

        final runResult = await runWithOverrides(
          () => realProcess.run('flutter', ['hello world']),
        );
        expect(
          runResult.exitCode,
          equals(ExitCode.success.code),
          reason: 'stderr: ${runResult.stderr}',
        );
        expect('${runResult.stdout}'.trim(), equals('arg=hello world'));

        final runSyncResult = runWithOverrides(
          () => realProcess.runSync('flutter', ['hello world']),
        );
        expect(
          runSyncResult.exitCode,
          equals(ExitCode.success.code),
          reason: 'stderr: ${runSyncResult.stderr}',
        );
        expect('${runSyncResult.stdout}'.trim(), equals('arg=hello world'));
      },
    );

    test(
      'run and runSync keep the exit code when output is malformed UTF-8',
      () async {
        final realProcess = ShorebirdProcess();
        const args = ['-c', r"printf 'é \377'; printf 'bad \377' >&2; exit 4"];

        final results = [
          await runWithOverrides(() => realProcess.run('sh', args)),
          runWithOverrides(() => realProcess.runSync('sh', args)),
        ];
        for (final result in results) {
          expect(result.exitCode, equals(4));
          expect(result.stdout, equals('é \u{FFFD}'));
          expect(result.stderr, equals('bad \u{FFFD}'));
        }
      },
      testOn: '!windows',
    );
  });
}

/// A [Stdout] that keeps what was written to it, so a test can read back
/// what a child process's output was forwarded to.
class _CapturingIOSink implements Stdout {
  final bytes = <int>[];

  @override
  void add(List<int> data) => bytes.addAll(data);

  @override
  Future<void> flush() async {}

  @override
  void noSuchMethod(Invocation invocation) {}
}

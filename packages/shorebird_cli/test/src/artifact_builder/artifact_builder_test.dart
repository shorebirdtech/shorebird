import 'dart:convert';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:test/test.dart';

import '../fakes.dart';
import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(ArtifactBuilder, () {
    late Directory projectRoot;
    late Apple apple;
    late ArtifactManager artifactManager;
    late ShorebirdLogger logger;
    late ShorebirdAndroidArtifacts shorebirdAndroidArtifacts;
    late ShorebirdArtifacts shorebirdArtifacts;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdProcess shorebirdProcess;
    late ArtifactBuilder builder;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          appleRef.overrideWith(() => apple),
          artifactManagerRef.overrideWith(() => artifactManager),
          buildTraceSessionRef.overrideWith(
            () => BuildTraceSession(commandStartedAt: DateTime.now()),
          ),
          loggerRef.overrideWith(() => logger),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdArtifactsRef.overrideWith(() => shorebirdArtifacts),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdTracerRef.overrideWith(ShorebirdTracer.new),
          shorebirdAndroidArtifactsRef.overrideWith(
            () => shorebirdAndroidArtifacts,
          ),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(FakeShorebirdProcess());
      registerFallbackValue(Directory(''));
    });

    setUp(() {
      projectRoot = Directory.systemTemp.createTempSync();
      apple = MockApple();
      artifactManager = MockArtifactManager();
      logger = MockShorebirdLogger();
      shorebirdAndroidArtifacts = MockShorebirdAndroidArtifacts();
      shorebirdArtifacts = MockShorebirdArtifacts();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdProcess = MockShorebirdProcess();

      // Default to a Flutter version that does not support --trace so
      // existing exact-argument verifications aren't disturbed. Tests that
      // exercise the trace path override this stub.
      when(
        () => shorebirdFlutter.resolveFlutterVersion(any()),
      ).thenAnswer((_) async => Version(3, 0, 0));

      // Default stub for the `flutter build <command> -h` probe used by
      // `_supportsTraceFlag`. Returns help text that includes
      // `--shorebird-trace` so that trace tests pass when tracing is enabled.
      // Tests that need to verify the flag is NOT passed should either use a
      // Flutter version below the trace threshold (the default 3.0.0) or
      // override this stub.
      when(
        () => shorebirdProcess.run(
          'flutter',
          any(),
          runInShell: false,
        ),
      ).thenAnswer(
        (_) async => ShorebirdProcessResult(
          exitCode: ExitCode.success.code,
          stdout: '--shorebird-trace',
          stderr: '',
        ),
      );
      when(
        () => shorebirdProcess.stream(
          any(),
          any(),
          environment: any(named: 'environment'),
          runInShell: any(named: 'runInShell'),
          onStart: any(named: 'onStart'),
        ),
      ).thenAnswer((_) async => ExitCode.success.code);

      when(() => logger.progress(any())).thenReturn(MockProgress());
      when(() => logger.info(any())).thenReturn(null);
      when(() => shorebirdEnv.flutterRevision).thenReturn('1234');
      when(
        () => shorebirdEnv.buildDirectory,
      ).thenReturn(Directory(p.join(projectRoot.path, 'build')));

      when(shorebirdEnv.getShorebirdProjectRoot).thenReturn(projectRoot);

      builder = ArtifactBuilder();
    });

    void verifyNoSystemFlutterPubGet(Future<void> Function() testCall) {
      test('does not run pub get with the system Flutter', () async {
        await testCall();

        verifyNever(
          () => shorebirdProcess.run(
            'flutter',
            any(that: containsAllInOrder(['pub', 'get'])),
            useVendedFlutter: any(named: 'useVendedFlutter'),
            runInShell: any(named: 'runInShell'),
            environment: any(named: 'environment'),
            workingDirectory: any(named: 'workingDirectory'),
          ),
        );
      });
    }

    /// Writes what an Apple build leaves in `.dart_tool/flutter_build/[hash]`
    /// when [aotTargetName] compiles its kernel to machine code: an app.dill
    /// and the target's stamp, modified [after] now. Returns the app.dill.
    File writeAppleKernel({
      required String hash,
      required String aotTargetName,
      Duration after = const Duration(seconds: 10),
    }) {
      final hashDir = p.join(
        projectRoot.path,
        '.dart_tool',
        'flutter_build',
        hash,
      );
      final modified = DateTime.now().add(after);
      File(p.join(hashDir, '$aotTargetName.stamp'))
        ..createSync(recursive: true)
        ..setLastModifiedSync(modified);
      return File(p.join(hashDir, 'app.dill'))
        ..createSync(recursive: true)
        ..setLastModifiedSync(modified);
    }

    /// Writes an app.dill to `.dart_tool/flutter_build/[hash]` as a build
    /// that doesn't AOT compile it for an Apple platform would (another
    /// platform's build, or a debug build), modified [after] now.
    File writeOtherKernel({
      required String hash,
      required List<String> stampNames,
      Duration after = const Duration(seconds: 5),
    }) {
      final hashDir = p.join(
        projectRoot.path,
        '.dart_tool',
        'flutter_build',
        hash,
      );
      final modified = DateTime.now().add(after);
      for (final name in stampNames) {
        File(p.join(hashDir, '$name.stamp'))
          ..createSync(recursive: true)
          ..setLastModifiedSync(modified);
      }
      return File(p.join(hashDir, 'app.dill'))
        ..createSync(recursive: true)
        ..setLastModifiedSync(modified);
    }

    group('buildAppBundle', () {
      setUp(() {
        when(
          () => shorebirdAndroidArtifacts.findAab(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(File('app-release.aab'));
      });

      test('passes the release supplement via '
          'SHOREBIRD_RELEASE_SUPPLEMENT_DIR', () async {
        await runWithOverrides(
          () => builder.buildAppBundle(
            releaseSupplementDir: 'release_supplement',
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            any(),
            environment: {
              'SHOREBIRD_RELEASE_SUPPLEMENT_DIR': 'release_supplement',
            },
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('invokes the correct flutter build command', () async {
        await runWithOverrides(() => builder.buildAppBundle());

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'appbundle', '--release'],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('forward arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildAppBundle(
            flavor: 'flavor',
            target: 'target',
            targetPlatforms: [Arch.arm64],
            args: ['--foo', 'bar'],
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'appbundle',
              '--release',
              '--flavor=flavor',
              '--target=target',
              '--target-platform=android-arm64',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test(
        'forwards native cache when Flutter advertises negatable flag',
        () async {
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'appbundle', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout:
                  '    --[no-]shorebird-native-cache    '
                  'Reuse cached native build shells.',
              stderr: '',
            ),
          );

          await runWithOverrides(
            () => builder.buildAppBundle(args: ['--native-cache']),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'appbundle',
                '--release',
                '--shorebird-native-cache',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      test(
        'forwards native cache when Flutter advertises plain flag',
        () async {
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'appbundle', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout: '    --shorebird-native-cache',
              stderr: '',
            ),
          );

          await runWithOverrides(
            () => builder.buildAppBundle(args: ['--native-cache']),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'appbundle',
                '--release',
                '--shorebird-native-cache',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      test('skips native cache when Flutter does not support it', () async {
        await runWithOverrides(
          () => builder.buildAppBundle(args: ['--native-cache']),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'appbundle', '--release'],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test(
        'onStart callback records a flow-start keyed to the child pid',
        () async {
          // Flutter needs to advertise trace support so the onStart
          // callback is wired in the first place.
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));

          // Capture the onStart callback the builder hands to
          // process.stream so we can invoke it with a fake child Process
          // carrying a known pid.
          void Function(Process)? capturedOnStart;
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((invocation) async {
            capturedOnStart =
                invocation.namedArguments[#onStart] as void Function(Process)?;
            return ExitCode.success.code;
          });

          final child = MockProcess();
          when(() => child.pid).thenReturn(12345);

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            await builder.buildAppBundle();
            expect(capturedOnStart, isNotNull);
            capturedOnStart!(child);

            final flowStarts = shorebirdTracer.events
                .where((e) => e['ph'] == 's')
                .toList();
            expect(flowStarts, hasLength(1));
            expect(flowStarts.single['id'], 12345);
            expect(flowStarts.single['cat'], 'flow');
          });
        },
      );

      test('adds --trace when Flutter supports build tracing', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => Version(3, 41, 7));

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          await builder.buildAppBundle();
        });

        final expectedTracePath = p.join(
          projectRoot.path,
          'build',
          'shorebird',
          'debug',
          'build-trace-android.json',
        );
        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'appbundle',
              '--release',
              '--shorebird-trace=$expectedTracePath',
            ],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('caches trace flag probe result across calls', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => Version(3, 41, 7));

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          await builder.buildAppBundle();
          await builder.buildAppBundle();
        });

        // The help probe should only be called once despite two builds.
        verify(
          () => shorebirdProcess.run(
            'flutter',
            ['build', 'appbundle', '-h', '-v'],
            runInShell: false,
          ),
        ).called(1);
      });

      test('re-probes trace flag when Flutter revision changes', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => Version(3, 41, 7));

        var currentRevision = 'rev-a';
        when(() => shorebirdEnv.flutterRevision).thenAnswer(
          (_) => currentRevision,
        );
        when(
          () => shorebirdProcess.run(
            'flutter',
            ['build', 'appbundle', '-h', '-v'],
            runInShell: false,
          ),
        ).thenAnswer(
          (_) async => ShorebirdProcessResult(
            exitCode: ExitCode.success.code,
            stdout: currentRevision == 'rev-a' ? '--shorebird-trace' : '',
            stderr: '',
          ),
        );

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          await builder.buildAppBundle();
          currentRevision = 'rev-b';
          await builder.buildAppBundle();
        });

        verify(
          () => shorebirdProcess.run(
            'flutter',
            ['build', 'appbundle', '-h', '-v'],
            runInShell: false,
          ),
        ).called(2);
        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'appbundle', '--release'],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test(
        'detects --shorebird-trace even though it is hidden from -h',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          // Flutter registers --shorebird-trace with `hide: !verboseHelp`,
          // so it only appears in verbose help. Model that: plain `-h` omits
          // the flag, `-h -v` includes it. Probing without `-v` (the
          // original bug) would miss it and silently disable tracing on
          // every supported build.
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'appbundle', '-h'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout: '--release',
              stderr: '',
            ),
          );
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'appbundle', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => ShorebirdProcessResult(
              exitCode: ExitCode.success.code,
              stdout: '--release\n--shorebird-trace',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            await builder.buildAppBundle();
          });

          final expectedTracePath = p.join(
            projectRoot.path,
            'build',
            'shorebird',
            'debug',
            'build-trace-android.json',
          );
          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'appbundle',
                '--release',
                '--shorebird-trace=$expectedTracePath',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      test('skips trace when help probe throws', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => Version(3, 41, 7));
        when(
          () => shorebirdProcess.run(
            'flutter',
            ['build', 'appbundle', '-h', '-v'],
            runInShell: false,
          ),
        ).thenThrow(Exception('process failed'));

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          await builder.buildAppBundle();
        });

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'appbundle',
              '--release',
            ],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        setUp(() {
          when(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'appbundle',
                '--release',
                '--flavor=flavor',
                '--target=target',
                '--target-platform=android-arm64',
              ],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildAppBundle(
              flavor: 'flavor',
              target: 'target',
              targetPlatforms: [Arch.arm64],
              base64PublicKey: 'base64PublicKey',
            ),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'appbundle',
                '--release',
                '--flavor=flavor',
                '--target=target',
                '--target-platform=android-arm64',
              ],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('when multiple artifacts are found', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.findAab(
              project: any(named: 'project'),
              flavor: any(named: 'flavor'),
            ),
          ).thenThrow(
            MultipleArtifactsFoundException(
              foundArtifacts: [File('a'), File('b')],
              buildDir: 'buildDir',
            ),
          );
        });

        test('throws BuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildAppBundle()),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                '''Build succeeded, but it generated multiple AABs in the build directory. (${File('a').path}, ${File('b').path})''',
              ),
            ),
          );
        });
      });

      group('when no artifacts are found', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.findAab(
              project: any(named: 'project'),
              flavor: any(named: 'flavor'),
            ),
          ).thenThrow(
            const ArtifactNotFoundException(
              artifactName: 'app-release.aab',
              buildDir: 'buildDir',
            ),
          );
        });

        test('throws BuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildAppBundle()),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                '''Build succeeded, but could not find the AAB in the build directory. Expected to find app-release.aab''',
              ),
            ),
          );
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          setUp(() {
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async => ExitCode.success.code);
          });

          verifyNoSystemFlutterPubGet(
            () => runWithOverrides(() => builder.buildAppBundle()),
          );

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () => expectLater(
                () => runWithOverrides(() => builder.buildAppBundle()),
                throwsA(
                  isA<ArtifactBuildException>().having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
                ),
              ),
            );

            group('when a plugin references the legacy flutter.jar', () {
              setUp(() {
                final pluginRoot = Directory(
                  p.join(projectRoot.path, 'huawei_location'),
                );
                Directory(
                  p.join(pluginRoot.path, 'android'),
                ).createSync(recursive: true);
                File(
                  p.join(pluginRoot.path, 'android', 'build.gradle'),
                ).writeAsStringSync('compileOnly files("...flutter.jar")');
                File(
                  p.join(projectRoot.path, '.flutter-plugins-dependencies'),
                ).writeAsStringSync(
                  '{"plugins": {"android": [{"name": "huawei_location", '
                  '"path": "${pluginRoot.path.replaceAll(r'\', r'\\')}", '
                  '"native_build": true, "dependencies": []}]}}',
                );
              });

              test('prepends a targeted hint to the recommendation', () async {
                await expectLater(
                  () => runWithOverrides(() => builder.buildAppBundle()),
                  throwsA(
                    isA<ArtifactBuildException>().having(
                      (e) => e.fixRecommendation,
                      'recommendation',
                      allOf(
                        contains('legacy `flutter.jar`'),
                        contains('• huawei_location'),
                      ),
                    ),
                  ),
                );
              });
            });
          });
        });
      });
    });

    group('buildApk', () {
      setUp(() {
        when(
          () => shorebirdAndroidArtifacts.findApk(
            project: any(named: 'project'),
            flavor: any(named: 'flavor'),
          ),
        ).thenReturn(File('app-release.apk'));
      });

      test('invokes the correct flutter build command', () async {
        await runWithOverrides(() => builder.buildApk());

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'apk', '--release'],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('forward arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildApk(
            flavor: 'flavor',
            target: 'target',
            targetPlatforms: [Arch.arm64],
            args: ['--foo', 'bar'],
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'apk',
              '--release',
              '--flavor=flavor',
              '--target=target',
              '--target-platform=android-arm64',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when Flutter supports build tracing', () {
        setUp(() {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
        });

        test(
          'passes --trace with a path under build/shorebird/debug',
          () async {
            await runWithOverrides(() async {
              await builder.prepareBuildTrace(platform: 'android');
              await builder.buildApk();
            });

            final expectedTracePath = p.join(
              projectRoot.path,
              'build',
              'shorebird',
              'debug',
              'build-trace-android.json',
            );
            verify(
              () => shorebirdProcess.stream(
                'flutter',
                [
                  'build',
                  'apk',
                  '--release',
                  '--shorebird-trace=$expectedTracePath',
                ],
                environment: any(named: 'environment'),
                runInShell: false,
                onStart: any(named: 'onStart'),
              ),
            ).called(1);
            expect(
              Directory(p.dirname(expectedTracePath)).existsSync(),
              isTrue,
            );
          },
        );

        test(
          'writes a summary JSON next to a trace file Flutter produced',
          () async {
            final traceFile = File(
              p.join(
                projectRoot.path,
                'build',
                'shorebird',
                'debug',
                'build-trace-android.json',
              ),
            );
            // Simulate Flutter writing the trace: create the file just before
            // the build command would return.
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                environment: any(named: 'environment'),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async {
              traceFile.parent.createSync(recursive: true);
              traceFile.writeAsStringSync(
                jsonEncode([
                  {
                    'ph': 'X',
                    'name': 'pre-gradle setup',
                    'cat': 'flutter',
                    'ts': 1000,
                    'dur': 100,
                    'pid': 1,
                    'tid': 1,
                  },
                  {
                    'ph': 'X',
                    'name': 'gradle assembleRelease',
                    'cat': 'gradle',
                    'ts': 1100,
                    'dur': 3_000_000,
                    'pid': 1,
                    'tid': 2,
                  },
                  {
                    'ph': 'X',
                    'name': 'kernel_snapshot_program',
                    'cat': 'assemble',
                    'ts': 2000,
                    'dur': 500_000,
                    'pid': 1,
                    'tid': 3,
                  },
                  {
                    'ph': 'X',
                    'name': 'android_aot',
                    'cat': 'assemble',
                    'ts': 502000,
                    'dur': 200_000,
                    'pid': 1,
                    'tid': 3,
                  },
                  {
                    'ph': 'X',
                    'name': 'flutter build apk',
                    'cat': 'flutter',
                    'ts': 1000,
                    'dur': 3_000_100,
                    'pid': 1,
                    'tid': 1,
                  },
                ]),
              );
              return ExitCode.success.code;
            });

            final tracerEvents = await runWithOverrides(() async {
              await builder.prepareBuildTrace(platform: 'android');
              await builder.buildApk();
              builder.writeBuildTraceSummary();
              return shorebirdTracer.events;
            });

            final summaryFile = File(
              p.join(
                p.dirname(traceFile.path),
                'build-trace-android-summary.json',
              ),
            );
            expect(summaryFile.existsSync(), isTrue);
            final summary =
                jsonDecode(summaryFile.readAsStringSync())
                    as Map<String, Object?>;
            expect(summary['platform'], 'android');
            expect(summary['version'], 14);
            // 500ms kernel + 200ms aot
            expect((summary['dart']! as Map)['totalMs'], 700);
            // The flutter process span, not the 3s umbrella the fake
            // flutter wrote: the process is the Flutter build.
            final processSpan = tracerEvents.singleWhere(
              (e) => e['name'] == 'flutter process',
            );
            expect(processSpan['cat'], 'subprocess');
            expect(processSpan['args'], {'command': 'apk'});
            expect(
              summary['flutterBuildMs'],
              (processSpan['dur']! as int) ~/ 1000,
            );
            expect(summary['shorebirdOverheadMs'], isNonNegative);
            final dart = summary['dart']! as Map<String, Object?>;
            expect(dart['kernelSnapshotMs'], 500);
            expect(dart['genSnapshotMs'], 200);
            final assemble =
                summary['flutterAssemble']! as Map<String, Object?>;
            expect(assemble['targetCount'], 2);
            expect(summary['android'], isA<Map<String, Object?>>());
            expect(summary.containsKey('ios'), isFalse);
          },
        );
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        setUp(() {
          when(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'apk',
                '--release',
                '--flavor=flavor',
                '--target=target',
                '--target-platform=android-arm64',
              ],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildApk(
              flavor: 'flavor',
              target: 'target',
              targetPlatforms: [Arch.arm64],
              base64PublicKey: 'base64PublicKey',
            ),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'apk',
                '--release',
                '--flavor=flavor',
                '--target=target',
                '--target-platform=android-arm64',
              ],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('when multiple artifacts are found', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.findApk(
              project: any(named: 'project'),
              flavor: any(named: 'flavor'),
            ),
          ).thenThrow(
            MultipleArtifactsFoundException(
              foundArtifacts: [File('a'), File('b')],
              buildDir: 'buildDir',
            ),
          );
        });

        test('throws BuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildApk()),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                '''Build succeeded, but it generated multiple APKs in the build directory. (${File('a').path}, ${File('b').path})''',
              ),
            ),
          );
        });
      });

      group('when no artifacts are found', () {
        setUp(() {
          when(
            () => shorebirdAndroidArtifacts.findApk(
              project: any(named: 'project'),
              flavor: any(named: 'flavor'),
            ),
          ).thenThrow(
            const ArtifactNotFoundException(
              artifactName: 'app-release.aab',
              buildDir: 'buildDir',
            ),
          );
        });

        test('throws BuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildApk()),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                '''Build succeeded, but could not find the APK in the build directory. Expected to find app-release.aab''',
              ),
            ),
          );
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          setUp(() {
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async => ExitCode.success.code);
          });

          verifyNoSystemFlutterPubGet(
            () => runWithOverrides(() => builder.buildApk()),
          );

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () => expectLater(
                () => runWithOverrides(() => builder.buildApk()),
                throwsA(
                  isA<ArtifactBuildException>().having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
                ),
              ),
            );
          });
        });
      });
    });

    group('buildAar', () {
      const buildNumber = '1.0';

      test(
        'skips --shorebird-trace when help probe shows no support',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'aar', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => const ShorebirdProcessResult(
              exitCode: 0,
              stdout: 'no trace flag here',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            await builder.buildAar(buildNumber: buildNumber);
          });

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'aar',
                '--no-debug',
                '--no-profile',
                '--build-number=1.0',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      test('invokes the correct flutter build command', () async {
        await runWithOverrides(
          () => builder.buildAar(buildNumber: buildNumber),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'aar',
              '--no-debug',
              '--no-profile',
              '--build-number=1.0',
            ],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('forward arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildAar(
            buildNumber: buildNumber,
            targetPlatforms: [Arch.arm64],
            args: ['--foo', 'bar'],
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'aar',
              '--no-debug',
              '--no-profile',
              '--build-number=1.0',
              '--target-platform=android-arm64',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('passes the release supplement via '
          'SHOREBIRD_RELEASE_SUPPLEMENT_DIR', () async {
        await runWithOverrides(
          () => builder.buildAar(
            buildNumber: buildNumber,
            releaseSupplementDir: 'release_supplement',
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            any(),
            environment: {
              'SHOREBIRD_RELEASE_SUPPLEMENT_DIR': 'release_supplement',
            },
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('bakes releaseVersion via SHOREBIRD_RELEASE_VERSION', () async {
        await runWithOverrides(
          () => builder.buildAar(
            buildNumber: buildNumber,
            releaseVersion: 'module-2',
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            any(),
            environment: {'SHOREBIRD_RELEASE_VERSION': 'module-2'},
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('bakes appId via SHOREBIRD_APP_ID', () async {
        await runWithOverrides(
          () => builder.buildAar(
            buildNumber: buildNumber,
            appId: 'internal-app-id',
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            any(),
            environment: {'SHOREBIRD_APP_ID': 'internal-app-id'},
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildAar(
              buildNumber: buildNumber,
              base64PublicKey: 'base64PublicKey',
            ),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'aar',
                '--no-debug',
                '--no-profile',
                '--build-number=1.0',
              ],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          setUp(() {
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async => ExitCode.success.code);
          });

          verifyNoSystemFlutterPubGet(
            () async => runWithOverrides(
              () => builder.buildAar(buildNumber: buildNumber),
            ),
          );

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () async => expectLater(
                () async => runWithOverrides(
                  () => builder.buildAar(buildNumber: buildNumber),
                ),
                throwsA(
                  isA<ArtifactBuildException>().having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
                ),
              ),
            );
          });
        });
      });
    });

    group('buildLinuxApp', () {
      late Directory linuxBundleDirectory;

      setUp(() {
        linuxBundleDirectory = Directory(
          p.join(
            projectRoot.path,
            'build',
            'linux',
            'x64',
            'release',
            'bundle',
          ),
        );
        when(
          () => artifactManager.linuxBundleDirectory,
        ).thenReturn(linuxBundleDirectory);
        when(
          () => shorebirdProcess.stream('flutter', [
            'build',
            'linux',
            '--release',
          ], runInShell: any(named: 'runInShell')),
        ).thenAnswer((_) async => ExitCode.success.code);
      });

      test(
        'skips --shorebird-trace when help probe shows no support',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'linux', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => const ShorebirdProcessResult(
              exitCode: 0,
              stdout: 'no trace flag here',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'linux');
            await builder.buildLinuxApp();
          });

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'linux',
                '--release',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      group('when flutter build fails', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.software.code);
        });

        test('throws ArtifactBuildException', () async {
          expect(
            () => runWithOverrides(() => builder.buildLinuxApp()),
            throwsA(
              isA<ArtifactBuildException>()
                  .having(
                    (e) => e.message,
                    'message',
                    equals('''
Failed to build linux app.
Command: flutter build linux --release
Reason: Exited with code 70.'''),
                  )
                  .having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
            ),
          );
        });
      });

      group('when target is provided', () {
        test('forwards target to flutter command', () async {
          await runWithOverrides(
            () => builder.buildLinuxApp(target: 'target.dart'),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'linux',
                '--release',
                '--target=target.dart',
              ],
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('when flutter build succeeds', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('completes', () async {
          await expectLater(
            runWithOverrides(() => builder.buildLinuxApp()),
            completes,
          );
        });
      });

      group('when public key is provided', () {
        const publicKey = 'publicKey';

        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('provides public key as environment variable', () async {
          await runWithOverrides(
            () => builder.buildLinuxApp(base64PublicKey: publicKey),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'linux', '--release'],
              environment: {'SHOREBIRD_PUBLIC_KEY': publicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });
    });

    group('buildMacos', () {
      late File appDill;
      setUp(() {
        when(
          () => shorebirdProcess.stream(
            any(),
            any(),
            environment: any(named: 'environment'),
            runInShell: any(named: 'runInShell'),
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((_) async {
          appDill = writeAppleKernel(
            hash: 'h',
            aotTargetName: 'compile_macos_framework',
          );

          return ExitCode.success.code;
        });
      });

      test(
        'skips --shorebird-trace when help probe shows no support',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'macos', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => const ShorebirdProcessResult(
              exitCode: 0,
              stdout: 'no trace flag here',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'macos');
            await builder.buildMacos();
          });

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'macos',
                '--release',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      group('when .dart_tool directory exists', () {
        late File packageConfig;
        late File buildRunnerCache;
        late File versionFile;
        late List<File> platformStamps;
        late File platformKernel;
        late List<File> otherBuildFiles;
        setUp(() {
          File dartToolFile(List<String> parts) => File(
            p.joinAll([projectRoot.path, '.dart_tool', ...parts]),
          )..createSync(recursive: true);
          packageConfig = dartToolFile(['package_config.json']);
          buildRunnerCache = dartToolFile([
            'build',
            'entrypoint',
            'build.dart',
          ]);
          versionFile = dartToolFile(['version']);
          platformStamps = [
            dartToolFile([
              'flutter_build',
              'old',
              'release_unpack_macos.stamp',
            ]),
            dartToolFile([
              'flutter_build',
              'old',
              'kernel_snapshot_program.stamp',
            ]),
          ];
          platformKernel = dartToolFile(['flutter_build', 'old', 'app.dill']);
          otherBuildFiles = [
            dartToolFile([
              'flutter_build',
              'android',
              'android_aot_release_android-arm64.stamp',
            ]),
            dartToolFile([
              'flutter_build',
              'android',
              'kernel_snapshot_program.stamp',
            ]),
            dartToolFile(['flutter_build', 'android', 'app.dill']),
            dartToolFile(['flutter_build', 'ios', 'release_unpack_ios.stamp']),
            dartToolFile(['flutter_build', 'ios', 'app.dill']),
          ];
        });

        test("deletes the stamps of this platform's builds", () async {
          await runWithOverrides(builder.buildMacos);
          for (final stamp in platformStamps) {
            expect(stamp.existsSync(), isFalse, reason: stamp.path);
          }
          expect(platformKernel.existsSync(), isTrue);
        });

        test("keeps other platforms' builds", () async {
          await runWithOverrides(builder.buildMacos);
          for (final file in otherBuildFiles) {
            expect(file.existsSync(), isTrue, reason: file.path);
          }
        });

        test('deletes .dart_tool/version so pub get re-runs', () async {
          await runWithOverrides(builder.buildMacos);
          expect(versionFile.existsSync(), isFalse);
        });

        test('keeps the rest of .dart_tool', () async {
          await runWithOverrides(builder.buildMacos);
          expect(packageConfig.existsSync(), isTrue);
          expect(buildRunnerCache.existsSync(), isTrue);
        });
      });

      group('when Flutter copies the kernel it compiled', () {
        File kernelCopy() => File(
          p.join(
            projectRoot.path,
            'build',
            'macos',
            'shorebird_kernel',
            'app.dill',
          ),
        );

        test('uses the copy, not a flutter_build app.dill', () async {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            writeAppleKernel(
              hash: 'h',
              aotTargetName: 'compile_macos_framework',
            );
            kernelCopy().createSync(recursive: true);
            return ExitCode.success.code;
          });

          final result = await runWithOverrides(builder.buildMacos);

          expect(result.kernelFile.path, equals(kernelCopy().path));
        });

        test('ignores a copy left by a previous build', () async {
          kernelCopy().createSync(recursive: true);

          final result = await runWithOverrides(builder.buildMacos);

          expect(kernelCopy().existsSync(), isFalse);
          expect(
            result.kernelFile.path,
            p.join(
              projectRoot.path,
              '.dart_tool',
              'flutter_build',
              'h',
              'app.dill',
            ),
          );
        });
      });

      group('with default arguments', () {
        test('invokes flutter build with an export options plist', () async {
          final result = await runWithOverrides(builder.buildMacos);

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'macos', '--release'],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
          expect(result.kernelFile.path, equals(appDill.path));
        });
      });

      test('passes the release supplement via '
          'SHOREBIRD_RELEASE_SUPPLEMENT_DIR', () async {
        await runWithOverrides(
          () => builder.buildMacos(releaseSupplementDir: 'release_supplement'),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'macos', '--release'],
            environment: {
              'SHOREBIRD_RELEASE_SUPPLEMENT_DIR': 'release_supplement',
            },
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildMacos(base64PublicKey: base64PublicKey),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'macos', '--release'],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      test('forwards extra arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildMacos(
            flavor: 'flavor',
            target: 'target.dart',
            args: ['--foo', 'bar'],
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'macos',
              '--release',
              '--flavor=flavor',
              '--target=target.dart',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when the build fails', () {
        group('with non-zero exit code', () {
          setUp(() {
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async => ExitCode.software.code);
          });

          test('throws ArtifactBuildException', () {
            expect(
              () => runWithOverrides(() => builder.buildMacos()),
              throwsA(
                isA<ArtifactBuildException>().having(
                  (e) => e.fixRecommendation,
                  'recommendation',
                  startsWith(
                    ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                      '',
                    ).substring(0, 80),
                  ),
                ),
              ),
            );
          });
        });
      });

      group('when an app.dill file is not found in build stdout', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('throws ArtifactBuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildMacos()),
            throwsA(
              isA<ArtifactBuildException>()
                  .having(
                    (e) => e.message,
                    'message',
                    'Unable to find app.dill file.',
                  )
                  .having(
                    (e) => e.fixRecommendation,
                    'fixRecommendation',
                    '''Please file a bug at https://github.com/shorebirdtech/shorebird/issues/new with the logs for this command.''',
                  ),
            ),
          );
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          verifyNoSystemFlutterPubGet(
            () async => runWithOverrides(() => builder.buildMacos()),
          );

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () async => expectLater(
                () async => runWithOverrides(() => builder.buildMacos()),
                throwsA(isA<ArtifactBuildException>()),
              ),
            );
          });
        });
      });
    });

    group('buildIpa', () {
      late File appDill;
      setUp(() {
        // A Flutter that builds with aot_tools gen-snapshot, where the CLI
        // adds no DD setting. 'iOS DD settings' covers older versions.
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => aotToolsGenSnapshotConstraint.minVersion);
        when(
          () => shorebirdProcess.stream(
            any(),
            any(),
            environment: any(named: 'environment'),
            runInShell: any(named: 'runInShell'),
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((_) async {
          appDill = writeAppleKernel(
            hash: 'h',
            aotTargetName: 'aot_assembly_release',
          );

          return ExitCode.success.code;
        });
      });

      group('when .dart_tool directory exists', () {
        late File packageConfig;
        late File buildRunnerCache;
        late File versionFile;
        late List<File> platformStamps;
        late File platformKernel;
        late List<File> otherBuildFiles;
        setUp(() {
          File dartToolFile(List<String> parts) => File(
            p.joinAll([projectRoot.path, '.dart_tool', ...parts]),
          )..createSync(recursive: true);
          packageConfig = dartToolFile(['package_config.json']);
          buildRunnerCache = dartToolFile([
            'build',
            'entrypoint',
            'build.dart',
          ]);
          versionFile = dartToolFile(['version']);
          platformStamps = [
            dartToolFile(['flutter_build', 'old', 'release_unpack_ios.stamp']),
            dartToolFile([
              'flutter_build',
              'old',
              'kernel_snapshot_program.stamp',
            ]),
          ];
          platformKernel = dartToolFile(['flutter_build', 'old', 'app.dill']);
          otherBuildFiles = [
            dartToolFile([
              'flutter_build',
              'android',
              'android_aot_release_android-arm64.stamp',
            ]),
            dartToolFile([
              'flutter_build',
              'android',
              'kernel_snapshot_program.stamp',
            ]),
            dartToolFile(['flutter_build', 'android', 'app.dill']),
            dartToolFile([
              'flutter_build',
              'macos',
              'release_unpack_macos.stamp',
            ]),
            dartToolFile(['flutter_build', 'macos', 'app.dill']),
          ];
        });

        test("deletes the stamps of this platform's builds", () async {
          await runWithOverrides(builder.buildIpa);
          for (final stamp in platformStamps) {
            expect(stamp.existsSync(), isFalse, reason: stamp.path);
          }
          expect(platformKernel.existsSync(), isTrue);
        });

        test("keeps other platforms' builds", () async {
          await runWithOverrides(builder.buildIpa);
          for (final file in otherBuildFiles) {
            expect(file.existsSync(), isTrue, reason: file.path);
          }
        });

        test('deletes .dart_tool/version so pub get re-runs', () async {
          await runWithOverrides(builder.buildIpa);
          expect(versionFile.existsSync(), isFalse);
        });

        test('keeps the rest of .dart_tool', () async {
          await runWithOverrides(builder.buildIpa);
          expect(packageConfig.existsSync(), isTrue);
          expect(buildRunnerCache.existsSync(), isTrue);
        });

        test('ignores app.dill files outside flutter_build', () async {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            File(p.join(projectRoot.path, '.dart_tool', 'build', 'app.dill'))
              ..createSync(recursive: true)
              ..setLastModifiedSync(
                DateTime.now().add(const Duration(seconds: 10)),
              );
            return ExitCode.success.code;
          });

          await expectLater(
            () => runWithOverrides(builder.buildIpa),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                'Unable to find app.dill file.',
              ),
            ),
          );
        });
      });

      group('when Flutter copies the kernel it compiled', () {
        File kernelCopy() => File(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'shorebird_kernel',
            'app.dill',
          ),
        );

        test('uses the copy, not a flutter_build app.dill', () async {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            writeAppleKernel(hash: 'h', aotTargetName: 'aot_assembly_release');
            kernelCopy().createSync(recursive: true);
            return ExitCode.success.code;
          });

          final result = await runWithOverrides(builder.buildIpa);

          expect(result.kernelFile.path, equals(kernelCopy().path));
        });

        test('ignores a copy left by a previous build', () async {
          kernelCopy().createSync(recursive: true);

          final result = await runWithOverrides(builder.buildIpa);

          expect(kernelCopy().existsSync(), isFalse);
          expect(
            result.kernelFile.path,
            p.join(
              projectRoot.path,
              '.dart_tool',
              'flutter_build',
              'h',
              'app.dill',
            ),
          );
        });
      });

      group('when another build runs at the same time', () {
        test(
          "ignores the kernel another platform's build wrote first",
          () async {
            late File iosKernel;
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                environment: any(named: 'environment'),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async {
              writeOtherKernel(
                hash: 'android',
                stampNames: [
                  'kernel_snapshot_program',
                  'android_aot_release_android-arm64',
                ],
              );
              iosKernel = writeAppleKernel(
                hash: 'ios',
                aotTargetName: 'aot_assembly_release',
              );
              return ExitCode.success.code;
            });

            final result = await runWithOverrides(builder.buildIpa);

            expect(result.kernelFile.path, equals(iosKernel.path));
          },
        );

        test('throws when another iOS build compiled a kernel', () async {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            writeAppleKernel(hash: 'a', aotTargetName: 'aot_assembly_release');
            writeAppleKernel(hash: 'b', aotTargetName: 'aot_assembly_release');
            return ExitCode.success.code;
          });

          await expectLater(
            () => runWithOverrides(builder.buildIpa),
            throwsA(
              isA<ArtifactBuildException>()
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      startsWith(
                        'Found kernels from more than one IPA build in ',
                      ),
                      contains('a, b'),
                    ),
                  )
                  .having(
                    (e) => e.fixRecommendation,
                    'fixRecommendation',
                    'Another build for this platform ran in this project at '
                        'the same time. Wait for it to finish, then run this '
                        'command again.',
                  ),
            ),
          );
        });
      });

      group('when no AOT target ran during the build', () {
        test('ignores a kernel from an earlier build', () async {
          writeAppleKernel(
            hash: 'h',
            aotTargetName: 'aot_assembly_release',
            after: const Duration(seconds: -10),
          );
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);

          await expectLater(
            () => runWithOverrides(builder.buildIpa),
            throwsA(
              isA<ArtifactBuildException>().having(
                (e) => e.message,
                'message',
                'Unable to find app.dill file.',
              ),
            ),
          );
        });
      });

      test('throws when the AOT target left no app.dill', () async {
        when(
          () => shorebirdProcess.stream(
            any(),
            any(),
            environment: any(named: 'environment'),
            runInShell: any(named: 'runInShell'),
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((_) async {
          writeAppleKernel(
            hash: 'h',
            aotTargetName: 'aot_assembly_release',
          ).deleteSync();
          return ExitCode.success.code;
        });

        await expectLater(
          () => runWithOverrides(builder.buildIpa),
          throwsA(
            isA<ArtifactBuildException>().having(
              (e) => e.message,
              'message',
              'Unable to find app.dill file.',
            ),
          ),
        );
      });

      group('with default arguments', () {
        test('invokes flutter build with an export options plist', () async {
          final result = await runWithOverrides(builder.buildIpa);

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'ipa', '--release'],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
          expect(result.kernelFile.path, equals(appDill.path));
        });
      });

      test('passes the release supplement via '
          'SHOREBIRD_RELEASE_SUPPLEMENT_DIR', () async {
        await runWithOverrides(
          () => builder.buildIpa(releaseSupplementDir: 'release_supplement'),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'ipa', '--release'],
            environment: {
              'SHOREBIRD_RELEASE_SUPPLEMENT_DIR': 'release_supplement',
            },
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildIpa(base64PublicKey: base64PublicKey),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'ipa', '--release'],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      test('forwards extra arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildIpa(
            codesign: false,
            flavor: 'flavor',
            target: 'target.dart',
            args: ['--foo', 'bar'],
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'ipa',
              '--release',
              '--flavor=flavor',
              '--target=target.dart',
              '--no-codesign',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when Flutter supports build tracing', () {
        setUp(() {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
        });

        test(
          'passes --trace with a path under build/shorebird/debug',
          () async {
            await runWithOverrides(() async {
              await builder.prepareBuildTrace(platform: 'ios');
              await builder.buildIpa();
            });

            final expectedTracePath = p.join(
              projectRoot.path,
              'build',
              'shorebird',
              'debug',
              'build-trace-ios.json',
            );
            verify(
              () => shorebirdProcess.stream(
                'flutter',
                [
                  'build',
                  'ipa',
                  '--release',
                  '--shorebird-trace=$expectedTracePath',
                ],
                environment: any(named: 'environment'),
                runInShell: false,
                onStart: any(named: 'onStart'),
              ),
            ).called(1);
            expect(
              Directory(p.dirname(expectedTracePath)).existsSync(),
              isTrue,
            );
          },
        );
      });

      group('when the build fails', () {
        group('with non-zero exit code', () {
          setUp(() {
            when(
              () => shorebirdProcess.stream(
                any(),
                any(),
                runInShell: any(named: 'runInShell'),
                onStart: any(named: 'onStart'),
              ),
            ).thenAnswer((_) async => ExitCode.software.code);
          });

          test('throws ArtifactBuildException', () {
            expect(
              () => runWithOverrides(() => builder.buildIpa(codesign: false)),
              throwsA(
                isA<ArtifactBuildException>().having(
                  (e) => e.fixRecommendation,
                  'recommendation',
                  startsWith(
                    ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                      '',
                    ).substring(0, 80),
                  ),
                ),
              ),
            );
          });
        });
      });

      group('when an app.dill file is not found', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('throws ArtifactBuildException', () {
          expect(
            () => runWithOverrides(() => builder.buildIpa(codesign: false)),
            throwsA(
              isA<ArtifactBuildException>()
                  .having(
                    (e) => e.message,
                    'message',
                    'Unable to find app.dill file.',
                  )
                  .having(
                    (e) => e.fixRecommendation,
                    'fixRecommendation',
                    '''Please file a bug at https://github.com/shorebirdtech/shorebird/issues/new with the logs for this command.''',
                  ),
            ),
          );
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          verifyNoSystemFlutterPubGet(
            () async =>
                runWithOverrides(() => builder.buildIpa(codesign: false)),
          );

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () async => expectLater(
                () async =>
                    runWithOverrides(() => builder.buildIpa(codesign: false)),
                throwsA(
                  isA<ArtifactBuildException>().having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
                ),
              ),
            );
          });
        });
      });
    });

    group('iOS DD settings', () {
      late List<String> buildArgs;
      late Map<String, String>? buildEnv;
      setUp(() {
        when(
          () => shorebirdProcess.stream(
            any(),
            any(),
            environment: any(named: 'environment'),
            runInShell: any(named: 'runInShell'),
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((invocation) async {
          buildArgs = invocation.positionalArguments[1] as List<String>;
          buildEnv =
              invocation.namedArguments[#environment] as Map<String, String>?;
          writeAppleKernel(hash: 'h', aotTargetName: 'aot_assembly_release');
          return ExitCode.success.code;
        });
      });

      void useFlutterVersion(Version? version) => when(
        () => shorebirdFlutter.resolveFlutterVersion(any()),
      ).thenAnswer((_) async => version);

      final newFlutter = aotToolsGenSnapshotConstraint.minVersion;
      final oldFlutter = Version(3, 47, 9);
      const ddOption = '--extra-gen-snapshot-options=--dd_max_bytes';

      group('on Flutter with aot_tools gen-snapshot', () {
        setUp(() => useFlutterVersion(newFlutter));

        test('passes no DD setting by default', () async {
          await runWithOverrides(
            () => builder.buildIpa(applyLegacyDdDefault: true),
          );
          expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], isNull);
        });

        test('passes --dd-max-bytes as a gen_snapshot option', () async {
          await runWithOverrides(() => builder.buildIpa(ddMaxBytes: 2048));
          expect(buildArgs, contains('$ddOption=2048'));
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], isNull);
        });

        test('passes --dd-max-bytes=0 through to turn DD off', () async {
          await runWithOverrides(() => builder.buildIpa(ddMaxBytes: 0));
          expect(buildArgs, contains('$ddOption=0'));
        });

        test('passes --dd-max-bytes to ios-framework builds', () async {
          await runWithOverrides(
            () => builder.buildIosFramework(ddMaxBytes: 2048),
          );
          expect(buildArgs, contains('$ddOption=2048'));
        });
      });

      group('on Flutter before aot_tools gen-snapshot', () {
        setUp(() => useFlutterVersion(oldFlutter));

        test('turns DD on with the default cap for releases', () async {
          await runWithOverrides(
            () => builder.buildIpa(applyLegacyDdDefault: true),
          );
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], equals('10000'));
          expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
        });

        test('sets nothing for patch builds by default', () async {
          await runWithOverrides(builder.buildIpa);
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], isNull);
          expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
        });

        test('sets --dd-max-bytes in the environment only', () async {
          await runWithOverrides(() => builder.buildIpa(ddMaxBytes: 2048));
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], equals('2048'));
          // gen_snapshot there rejects --dd_max_bytes as an unknown flag.
          expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
        });

        test('leaves DD off for --dd-max-bytes=0', () async {
          await runWithOverrides(
            () => builder.buildIpa(ddMaxBytes: 0, applyLegacyDdDefault: true),
          );
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], isNull);
          expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
        });

        test('turns DD on for ios-framework releases', () async {
          await runWithOverrides(
            () => builder.buildIosFramework(applyLegacyDdDefault: true),
          );
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], equals('10000'));
        });
      });

      test(
        'treats a 3.47.9 re-cut carrying aot_tools gen-snapshot as new',
        () async {
          useFlutterVersion(Version(3, 47, 9));
          when(() => shorebirdEnv.flutterRevision).thenReturn(
            aotToolsGenSnapshotConstraint.allowedRevisions.last,
          );
          await runWithOverrides(
            () => builder.buildIpa(ddMaxBytes: 0, applyLegacyDdDefault: true),
          );
          expect(buildArgs, contains('$ddOption=0'));
          expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], isNull);
        },
      );

      test('treats an unknown Flutter version as one before '
          'aot_tools gen-snapshot', () async {
        useFlutterVersion(null);
        await runWithOverrides(() => builder.buildIpa(ddMaxBytes: 2048));
        expect(buildEnv?['SHOREBIRD_DD_MAX_BYTES'], equals('2048'));
        expect(buildArgs.where((a) => a.contains('dd_max_bytes')), isEmpty);
      });
    });

    group('buildIosFramework', () {
      late File appDill;
      setUp(() {
        // A Flutter that builds with aot_tools gen-snapshot, where the CLI
        // adds no DD setting. 'iOS DD settings' covers older versions.
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => aotToolsGenSnapshotConstraint.minVersion);
        when(
          () => shorebirdProcess.stream(
            any(),
            any(),
            environment: any(named: 'environment'),
            runInShell: any(named: 'runInShell'),
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((_) async {
          appDill = writeAppleKernel(
            hash: 'h',
            aotTargetName: 'aot_assembly_release',
          );

          return ExitCode.success.code;
        });
      });

      test(
        'skips --shorebird-trace when help probe shows no support',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'ios-framework', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => const ShorebirdProcessResult(
              exitCode: 0,
              stdout: 'no trace flag here',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'ios');
            await builder.buildIosFramework();
          });

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'ios-framework',
                '--no-debug',
                '--no-profile',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      group('when .dart_tool directory exists', () {
        late File packageConfig;
        late File buildRunnerCache;
        late File versionFile;
        late List<File> platformStamps;
        late File platformKernel;
        late List<File> otherBuildFiles;
        setUp(() {
          File dartToolFile(List<String> parts) => File(
            p.joinAll([projectRoot.path, '.dart_tool', ...parts]),
          )..createSync(recursive: true);
          packageConfig = dartToolFile(['package_config.json']);
          buildRunnerCache = dartToolFile([
            'build',
            'entrypoint',
            'build.dart',
          ]);
          versionFile = dartToolFile(['version']);
          platformStamps = [
            dartToolFile(['flutter_build', 'old', 'release_unpack_ios.stamp']),
            dartToolFile([
              'flutter_build',
              'old',
              'kernel_snapshot_program.stamp',
            ]),
          ];
          platformKernel = dartToolFile(['flutter_build', 'old', 'app.dill']);
          otherBuildFiles = [
            dartToolFile([
              'flutter_build',
              'android',
              'android_aot_release_android-arm64.stamp',
            ]),
            dartToolFile([
              'flutter_build',
              'android',
              'kernel_snapshot_program.stamp',
            ]),
            dartToolFile(['flutter_build', 'android', 'app.dill']),
            dartToolFile([
              'flutter_build',
              'macos',
              'release_unpack_macos.stamp',
            ]),
            dartToolFile(['flutter_build', 'macos', 'app.dill']),
          ];
        });

        test("deletes the stamps of this platform's builds", () async {
          await runWithOverrides(builder.buildIosFramework);
          for (final stamp in platformStamps) {
            expect(stamp.existsSync(), isFalse, reason: stamp.path);
          }
          expect(platformKernel.existsSync(), isTrue);
        });

        test("keeps other platforms' builds", () async {
          await runWithOverrides(builder.buildIosFramework);
          for (final file in otherBuildFiles) {
            expect(file.existsSync(), isTrue, reason: file.path);
          }
        });

        test('deletes .dart_tool/version so pub get re-runs', () async {
          await runWithOverrides(builder.buildIosFramework);
          expect(versionFile.existsSync(), isFalse);
        });

        test('keeps the rest of .dart_tool', () async {
          await runWithOverrides(builder.buildIosFramework);
          expect(packageConfig.existsSync(), isTrue);
          expect(buildRunnerCache.existsSync(), isTrue);
        });
      });

      group('when the module has generated Xcode properties', () {
        const vendedRoot = '/shorebird/bin/cache/flutter/1234';
        late File xcconfig;
        late File exportEnvironment;

        void writeProperties({required String flutterRoot}) {
          final flutterDir = p.join(projectRoot.path, '.ios', 'Flutter');
          xcconfig = File(p.join(flutterDir, 'Generated.xcconfig'))
            ..createSync(recursive: true)
            ..writeAsStringSync('''
// This is a generated file; do not edit or check into version control.
FLUTTER_ROOT=$flutterRoot
FLUTTER_APPLICATION_PATH=${projectRoot.path}
''');
          exportEnvironment = File(
            p.join(flutterDir, 'flutter_export_environment.sh'),
          )..writeAsStringSync('export "FLUTTER_ROOT=$flutterRoot"\n');
        }

        setUp(() {
          when(
            () => shorebirdEnv.flutterDirectory,
          ).thenReturn(Directory(vendedRoot));
        });

        test('deletes them when they name another Flutter', () async {
          writeProperties(flutterRoot: '/Users/me/Developer/flutter');

          await runWithOverrides(builder.buildIosFramework);

          expect(xcconfig.existsSync(), isFalse);
          expect(exportEnvironment.existsSync(), isFalse);
        });

        test('deletes them when they name no Flutter', () async {
          writeProperties(flutterRoot: vendedRoot);
          xcconfig.writeAsStringSync('FLUTTER_APPLICATION_PATH=/app\n');

          await runWithOverrides(builder.buildIosFramework);

          expect(xcconfig.existsSync(), isFalse);
          expect(exportEnvironment.existsSync(), isFalse);
        });

        test("keeps them when they name Shorebird's Flutter", () async {
          writeProperties(flutterRoot: vendedRoot);

          await runWithOverrides(builder.buildIosFramework);

          expect(xcconfig.existsSync(), isTrue);
          expect(exportEnvironment.existsSync(), isTrue);
        });
      });

      test('invokes the correct flutter build command', () async {
        final result = await runWithOverrides(builder.buildIosFramework);

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'ios-framework', '--no-debug', '--no-profile'],
            environment: any(named: 'environment'),
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
        expect(result.kernelFile.path, equals(appDill.path));
      });

      group('when Flutter copies the kernel it compiled', () {
        File kernelCopy() => File(
          p.join(
            projectRoot.path,
            'build',
            'ios',
            'shorebird_kernel',
            'app.dill',
          ),
        );

        test('uses the copy, not a flutter_build app.dill', () async {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            writeAppleKernel(hash: 'h', aotTargetName: 'aot_assembly_release');
            kernelCopy().createSync(recursive: true);
            return ExitCode.success.code;
          });

          final result = await runWithOverrides(builder.buildIosFramework);

          expect(result.kernelFile.path, equals(kernelCopy().path));
        });

        test('ignores a copy left by a previous build', () async {
          kernelCopy().createSync(recursive: true);

          final result = await runWithOverrides(builder.buildIosFramework);

          expect(kernelCopy().existsSync(), isFalse);
          expect(
            result.kernelFile.path,
            p.join(
              projectRoot.path,
              '.dart_tool',
              'flutter_build',
              'h',
              'app.dill',
            ),
          );
        });
      });

      test(
        'uses the release kernel, not the debug simulator kernel',
        () async {
          late File releaseKernel;
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async {
            releaseKernel = writeAppleKernel(
              hash: 'release',
              aotTargetName: 'aot_assembly_release',
              after: const Duration(seconds: 20),
            );
            writeOtherKernel(
              hash: 'debug',
              stampNames: ['debug_unpack_ios', 'debug_universal_framework'],
            );
            return ExitCode.success.code;
          });

          final result = await runWithOverrides(builder.buildIosFramework);

          expect(result.kernelFile.path, equals(releaseKernel.path));
        },
      );

      test('forward arguments to flutter build', () async {
        await runWithOverrides(
          () => builder.buildIosFramework(args: ['--foo', 'bar']),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'ios-framework',
              '--no-debug',
              '--no-profile',
              '--foo',
              'bar',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('passes the target to flutter build', () async {
        await runWithOverrides(
          () => builder.buildIosFramework(target: 'lib/main_prod.dart'),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'ios-framework',
              '--no-debug',
              '--no-profile',
              '--target=lib/main_prod.dart',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('bakes appId via SHOREBIRD_APP_ID', () async {
        await runWithOverrides(
          () => builder.buildIosFramework(appId: 'internal-app-id'),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'ios-framework', '--no-debug', '--no-profile'],
            environment: {'SHOREBIRD_APP_ID': 'internal-app-id'},
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      test('passes the release supplement via '
          'SHOREBIRD_RELEASE_SUPPLEMENT_DIR', () async {
        await runWithOverrides(
          () => builder.buildIosFramework(
            releaseSupplementDir: 'release_supplement',
          ),
        );

        verify(
          () => shorebirdProcess.stream(
            'flutter',
            ['build', 'ios-framework', '--no-debug', '--no-profile'],
            environment: {
              'SHOREBIRD_RELEASE_SUPPLEMENT_DIR': 'release_supplement',
            },
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).called(1);
      });

      group('when base64PublicKey is not null', () {
        const base64PublicKey = 'base64PublicKey';

        test('adds the SHOREBIRD_PUBLIC_KEY to the environment', () async {
          await runWithOverrides(
            () => builder.buildIosFramework(base64PublicKey: 'base64PublicKey'),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'ios-framework', '--no-debug', '--no-profile'],
              environment: {'SHOREBIRD_PUBLIC_KEY': base64PublicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('after a build', () {
        group('when the build is successful', () {
          verifyNoSystemFlutterPubGet(
            () => runWithOverrides(builder.buildIosFramework),
          );

          group('when no app.dill file is found in build stdout', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.success.code);
            });

            test('throws ArtifactBuildException', () {
              expect(
                () => runWithOverrides(builder.buildIosFramework),
                throwsA(
                  isA<ArtifactBuildException>()
                      .having(
                        (e) => e.message,
                        'message',
                        'Unable to find app.dill file.',
                      )
                      .having(
                        (e) => e.fixRecommendation,
                        'fixRecommendation',
                        '''Please file a bug at https://github.com/shorebirdtech/shorebird/issues/new with the logs for this command.''',
                      ),
                ),
              );
            });
          });

          group('when the build fails', () {
            setUp(() {
              when(
                () => shorebirdProcess.stream(
                  any(),
                  any(),
                  runInShell: any(named: 'runInShell'),
                  onStart: any(named: 'onStart'),
                ),
              ).thenAnswer((_) async => ExitCode.software.code);
            });

            verifyNoSystemFlutterPubGet(
              () => expectLater(
                () => runWithOverrides(builder.buildIosFramework),
                throwsA(
                  isA<ArtifactBuildException>().having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
                ),
              ),
            );
          });
        });
      });

      group('buildElfAotSnapshot', () {
        ShorebirdProcessResult genSnapshotResult({
          int exitCode = 0,
          String stdout = '',
          String stderr = '',
        }) => ShorebirdProcessResult(
          exitCode: exitCode,
          stdout: stdout,
          stderr: stderr,
        );

        setUp(() {
          when(
            () => shorebirdArtifacts.getArtifactPath(
              artifact: ShorebirdArtifact.genSnapshotIos,
            ),
          ).thenReturn('gen_snapshot');
          when(
            () => shorebirdProcess.run(
              'gen_snapshot',
              any(),
              runInShell: false,
            ),
          ).thenAnswer((_) async => genSnapshotResult());
        });

        test('passes additional args to gen_snapshot', () async {
          await runWithOverrides(
            () => builder.buildElfAotSnapshot(
              appDillPath: '/app/dill/path',
              outFilePath: '/path/to/out',
              genSnapshotArtifact: ShorebirdArtifact.genSnapshotIos,
              additionalArgs: ['--foo', 'bar'],
            ),
          );

          verify(
            () => shorebirdProcess.run(
              'gen_snapshot',
              [
                '--deterministic',
                '--snapshot-kind=app-aot-elf',
                '--elf=/path/to/out',
                '--foo',
                'bar',
                '/app/dill/path',
              ],
              runInShell: false,
            ),
          ).called(1);
        });

        test('shows gen_snapshot output except the warnings Flutter '
            'hides', () async {
          when(
            () => shorebirdProcess.run(
              'gen_snapshot',
              any(),
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => genSnapshotResult(
              stdout: 'some output\n',
              stderr:
                  'Warning: Generating ELF library without DWARF debugging '
                  'information.\n'
                  'Warning: This VM has been configured to obfuscate symbol '
                  'information which violates the Dart standard.\n'
                  '         See dartbug.com/30524 for more information.\n'
                  'something else\n',
            ),
          );

          await runWithOverrides(
            () => builder.buildElfAotSnapshot(
              appDillPath: '/app/dill/path',
              outFilePath: '/path/to/out',
              genSnapshotArtifact: ShorebirdArtifact.genSnapshotIos,
            ),
          );

          verify(() => logger.info('some output')).called(1);
          verify(() => logger.err('something else')).called(1);
          verifyNever(
            () => logger.err(any(that: contains('Warning:'))),
          );
          verifyNever(() => logger.err(any(that: contains('dartbug'))));
        });

        group('when build fails', () {
          setUp(() {
            when(
              () => shorebirdProcess.run(
                'gen_snapshot',
                any(),
                runInShell: false,
              ),
            ).thenAnswer(
              (_) async => genSnapshotResult(
                exitCode: ExitCode.software.code,
                stderr: 'gen_snapshot failed\n',
              ),
            );
          });

          test('shows the error and throws ArtifactBuildException', () async {
            await expectLater(
              () => runWithOverrides(
                () => builder.buildElfAotSnapshot(
                  appDillPath: 'asdf',
                  outFilePath: 'asdf',
                  genSnapshotArtifact: ShorebirdArtifact.genSnapshotIos,
                ),
              ),
              throwsA(isA<ArtifactBuildException>()),
            );
            verify(() => logger.err('gen_snapshot failed')).called(1);
          });
        });

        group('when build succeeds', () {
          test('returns outFile', () async {
            final outFile = await runWithOverrides(
              () => builder.buildElfAotSnapshot(
                appDillPath: '/app/dill/path',
                outFilePath: '/path/to/out',
                genSnapshotArtifact: ShorebirdArtifact.genSnapshotIos,
              ),
            );

            expect(outFile.path, '/path/to/out');
          });
        });
      });
    });

    group('buildWindowsApp', () {
      late Directory windowsReleaseDirectory;

      setUp(() {
        windowsReleaseDirectory = Directory(
          p.join(
            projectRoot.path,
            'build',
            'windows',
            'x64',
            'runner',
            'Release',
          ),
        );
        when(
          () => artifactManager.getWindowsReleaseDirectory(),
        ).thenReturn(windowsReleaseDirectory);
        when(
          () => shorebirdProcess.stream(
            'flutter',
            [
              'build',
              'windows',
              '--release',
            ],
            runInShell: false,
            onStart: any(named: 'onStart'),
          ),
        ).thenAnswer((_) async => ExitCode.success.code);
      });

      test(
        'skips --shorebird-trace when help probe shows no support',
        () async {
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => Version(3, 41, 7));
          when(
            () => shorebirdProcess.run(
              'flutter',
              ['build', 'windows', '-h', '-v'],
              runInShell: false,
            ),
          ).thenAnswer(
            (_) async => const ShorebirdProcessResult(
              exitCode: 0,
              stdout: 'no trace flag here',
              stderr: '',
            ),
          );

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'windows');
            await builder.buildWindowsApp();
          });

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'windows',
                '--release',
              ],
              environment: any(named: 'environment'),
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        },
      );

      group('when target is provided', () {
        test('forwards target to flutter command', () async {
          await runWithOverrides(
            () => builder.buildWindowsApp(target: 'target.dart'),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              [
                'build',
                'windows',
                '--release',
                '--target=target.dart',
              ],
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });

      group('when flutter build fails', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.software.code);
        });

        test('throws ArtifactBuildException', () async {
          expect(
            () => runWithOverrides(() => builder.buildWindowsApp()),
            throwsA(
              isA<ArtifactBuildException>()
                  .having(
                    (e) => e.message,
                    'message',
                    equals('''
Failed to build windows app.
Command: flutter build windows --release
Reason: Exited with code 70.'''),
                  )
                  .having(
                    (e) => e.fixRecommendation,
                    'recommendation',
                    startsWith(
                      ArtifactBuilder.runVanillaFlutterBuildRecommendation(
                        '',
                      ).substring(0, 80),
                    ),
                  ),
            ),
          );
        });
      });

      group('when flutter build succeeds', () {
        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('returns path to Release directory', () async {
          final result = await runWithOverrides(
            () => builder.buildWindowsApp(),
          );

          expect(
            result.path,
            endsWith(p.join('build', 'windows', 'x64', 'runner', 'Release')),
          );
        });
      });

      group('when public key is provided', () {
        const publicKey = 'publicKey';

        setUp(() {
          when(
            () => shorebirdProcess.stream(
              any(),
              any(),
              environment: any(named: 'environment'),
              runInShell: any(named: 'runInShell'),
              onStart: any(named: 'onStart'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('provides public key as environment variable', () async {
          await runWithOverrides(
            () => builder.buildWindowsApp(base64PublicKey: publicKey),
          );

          verify(
            () => shorebirdProcess.stream(
              'flutter',
              ['build', 'windows', '--release'],
              environment: {'SHOREBIRD_PUBLIC_KEY': publicKey},
              runInShell: false,
              onStart: any(named: 'onStart'),
            ),
          ).called(1);
        });
      });
    });

    group('prepareBuildTrace', () {
      test(
        "traces only shorebird_cli's side when the Flutter pin can't trace",
        () async {
          // shorebirdFlutter.resolveFlutterVersion default in setUp is 3.0.0,
          // which is below buildTraceSupportConstraint.minVersion.
          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            expect(buildTraceSession.traceFile, isNotNull);
            expect(buildTraceSession.flutterTraces, isFalse);
            expect(buildTraceSession.platform, 'android');
          });
        },
      );

      test('sets traceFile for a version at the floor', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => buildTraceSupportConstraint.minVersion);

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          expect(buildTraceSession.traceFile, isNotNull);
          expect(buildTraceSession.flutterTraces, isTrue);
        });
      });

      test('deletes traces a previous run left behind', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => buildTraceSupportConstraint.minVersion);
        final buildDir = p.join(projectRoot.path, 'build');
        File createFile(List<String> parts) =>
            File(p.join(buildDir, p.joinAll(parts)))
              ..createSync(recursive: true)
              ..writeAsStringSync('[]');
        final stale = [
          createFile(['shorebird', 'debug', 'build-trace-android.json']),
          createFile([
            'shorebird',
            'debug',
            'build-trace-android-summary.json',
          ]),
          createFile([
            'intermediates',
            'shorebird',
            'shorebird_assemble_trace_bundleRelease.json',
          ]),
          createFile([
            'intermediates',
            'shorebird',
            'shorebird_assemble_trace_bundleFooRelease.json',
          ]),
          createFile(['ios', 'shorebird_assemble_trace.json']),
          createFile(['macos', 'shorebird_assemble_trace.json']),
        ];
        final kept = [
          createFile(['shorebird', 'debug', 'build-trace-ios.json']),
          createFile([
            'intermediates',
            'shorebird',
            'shorebird_gradle_task_trace_bundleRelease.json',
          ]),
          createFile(['app', 'outputs', 'app-release.aab']),
        ];

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          expect(buildTraceSession.traceFile!.parent.existsSync(), isTrue);
        });

        for (final file in stale) {
          expect(file.existsSync(), isFalse, reason: file.path);
        }
        for (final file in kept) {
          expect(file.existsSync(), isTrue, reason: file.path);
        }
      });

      test(
        'treats unresolved Flutter version as new enough (dev pin)',
        () async {
          // resolveFlutterVersion returns null for revisions not on a
          // flutter_release branch (e.g. a pinned dev revision). The
          // minVersion fallback admits these.
          when(
            () => shorebirdFlutter.resolveFlutterVersion(any()),
          ).thenAnswer((_) async => null);

          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            expect(buildTraceSession.traceFile, isNotNull);
          });
        },
      );
    });

    group('writeBuildTraceSummary', () {
      test("summarizes shorebird_cli's own spans when Flutter wrote no "
          'trace', () async {
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => Version(3, 41, 7));

        await runWithOverrides(() async {
          await builder.prepareBuildTrace(platform: 'android');
          // A build whose Flutter wrote nothing (one that accepts
          // --shorebird-trace but drops it, or a build that failed first).
          expect(buildTraceSession.traceFile!.existsSync(), isFalse);
          builder.writeBuildTraceSummary();
          final summary = buildTraceSession.summary!;
          expect(summary.flutterTraced, isTrue);
          expect(summary.environment, isNotNull);
        });
      });

      test(
        "marks the summary not Flutter-traced when the Flutter pin can't "
        'trace',
        () async {
          // setUp's Flutter (3.0.0) is too old to trace.
          await runWithOverrides(() async {
            await builder.prepareBuildTrace(platform: 'android');
            builder.writeBuildTraceSummary();
            final json = buildTraceSession.summary!.toJson();
            expect(json['flutterTraced'], isFalse);
            expect(json['environment'], isNotNull);
          });
        },
      );
    });
  });
}

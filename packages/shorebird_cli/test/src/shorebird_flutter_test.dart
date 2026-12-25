// cspell:words revis precaches ENOTEMPTY refspec uploadpack
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/cache_pruning.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

// Not the default, so a clone that ignores shorebirdEnv fails these tests.
const flutterGitUrl = 'https://git.example.com/shorebirdtech/flutter.git';

void main() {
  useTempWorkingDirectory();
  group(ShorebirdFlutter, () {
    const flutterRevision = 'flutter-revision';
    late Directory shorebirdRoot;
    late Directory flutterDirectory;
    late Directory refsDirectory;
    late Directory pinsDirectory;
    late FlutterDownloadAccess flutterDownloadAccess;
    late Git git;
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late Progress progress;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdEnv targetShorebirdEnv;
    late ShorebirdProcess process;
    late ShorebirdProcessResult versionProcessResult;
    late ShorebirdProcessResult precacheProcessResult;
    late ShorebirdFlutter shorebirdFlutter;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          flutterDownloadAccessRef.overrideWith(() => flutterDownloadAccess),
          gitRef.overrideWith(() => git),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          processRef.overrideWith(() => process),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdTracerRef.overrideWith(ShorebirdTracer.new),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(Directory(''));
    });

    setUp(() {
      shorebirdRoot = Directory.systemTemp.createTempSync();
      flutterDirectory = Directory(p.join(shorebirdRoot.path, 'flutter'));
      flutterDownloadAccess = MockFlutterDownloadAccess();
      git = MockGit();
      logger = MockShorebirdLogger();
      progress = MockProgress();
      shorebirdEnv = MockShorebirdEnv();
      targetShorebirdEnv = MockShorebirdEnv();
      platform = TestNativePlatform(operatingSystem: NativePlatform.linux);
      process = MockShorebirdProcess();
      versionProcessResult = MockShorebirdProcessResult();
      precacheProcessResult = MockShorebirdProcessResult();
      shorebirdFlutter = runWithOverrides(ShorebirdFlutter.new);

      when(
        () => git.clone(
          url: any(named: 'url'),
          outputDirectory: any(named: 'outputDirectory'),
          args: any(named: 'args'),
        ),
      ).thenAnswer((invocation) async {
        // Real `git clone` creates the output directory; installRevision
        // writes into it afterwards.
        Directory(
          invocation.namedArguments[#outputDirectory] as String,
        ).createSync(recursive: true);
      });
      when(
        () => git.checkout(
          directory: any(named: 'directory'),
          revision: any(named: 'revision'),
          branch: any(named: 'branch'),
        ),
      ).thenAnswer((_) async => {});
      when(
        () => git.currentBranch(directory: any(named: 'directory')),
      ).thenAnswer((_) async => ShorebirdFlutter.flutterBranchName);
      when(
        () => git.fetch(directory: any(named: 'directory')),
      ).thenAnswer((_) async {});
      when(
        () => git.revParse(
          revision: any(named: 'revision'),
          directory: any(named: 'directory'),
        ),
      ).thenAnswer((_) async => flutterRevision);
      when(
        () => git.forEachRef(
          directory: any(named: 'directory'),
          contains: any(named: 'contains'),
          format: any(named: 'format'),
          pattern: any(named: 'pattern'),
        ),
      ).thenAnswer((_) async => 'origin/flutter_release/3.10.6');
      // No branch's head, unless a test says so.
      when(
        () => git.forEachRef(
          directory: any(named: 'directory'),
          pointsAt: any(named: 'pointsAt', that: isNotNull),
          format: any(named: 'format'),
          pattern: any(named: 'pattern'),
        ),
      ).thenAnswer((_) async => '');
      when(
        () => flutterDownloadAccess.authorize(
          revision: any(named: 'revision'),
          isInstalled: any(named: 'isInstalled'),
        ),
      ).thenAnswer((_) async {});
      when(() => logger.progress(any())).thenReturn(progress);
      when(() => shorebirdEnv.flutterDirectory).thenReturn(flutterDirectory);
      refsDirectory = Directory(p.join(shorebirdRoot.path, 'flutter-refs'))
        ..createSync();
      when(() => shorebirdEnv.flutterRefsDirectory).thenReturn(refsDirectory);
      pinsDirectory = Directory(p.join(shorebirdRoot.path, 'flutter_pins'));
      when(() => shorebirdEnv.flutterPinsDirectory).thenReturn(pinsDirectory);
      when(() => shorebirdEnv.flutterGitUrl).thenReturn(flutterGitUrl);
      when(() => shorebirdEnv.flutterRevision).thenReturn(flutterRevision);
      when(
        () => shorebirdEnv.copyWith(
          flutterRevisionOverride: any(named: 'flutterRevisionOverride'),
        ),
      ).thenAnswer((invocation) {
        when(() => targetShorebirdEnv.flutterRevision).thenReturn(
          invocation.namedArguments[#flutterRevisionOverride] as String,
        );
        return targetShorebirdEnv;
      });
      when(
        () => process.run('flutter', ['--version'], useVendedFlutter: false),
      ).thenAnswer((_) async => versionProcessResult);
      when(() => versionProcessResult.exitCode).thenReturn(0);
      when(
        () => process.run(
          'flutter',
          any(that: contains('precache')),
          workingDirectory: any(named: 'workingDirectory'),
          environment: any(named: 'environment'),
        ),
      ).thenAnswer((_) async => precacheProcessResult);
      when(
        () => precacheProcessResult.exitCode,
      ).thenReturn(ExitCode.success.code);
      when(() => precacheProcessResult.stderr).thenReturn('');
    });

    group('precacheArgs', () {
      List<String> argsFor(Set<FlutterArtifacts> artifacts) =>
          runWithOverrides(() => shorebirdFlutter.precacheArgs(artifacts));

      test('fetches only the universal artifacts for Android', () {
        expect(argsFor({FlutterArtifacts.android}), ['--universal']);
        expect(argsFor({}), ['--universal']);
      });

      test('fetches the internal Android artifacts only when asked', () {
        expect(
          argsFor({
            FlutterArtifacts.android,
            FlutterArtifacts.androidLegacyFlutterJar,
          }),
          ['--universal', '--android'],
        );
      });

      group('when running on macOS', () {
        setUp(() {
          platform = platform.copyWith(operatingSystem: NativePlatform.macOS);
        });

        test('fetches iOS when asked', () {
          expect(argsFor({FlutterArtifacts.ios}), ['--universal', '--ios']);
        });

        test('fetches both for the host by default', () {
          expect(
            runWithOverrides(
              () => shorebirdFlutter.precacheArgs(FlutterArtifacts.forHost),
            ),
            ['--universal', '--ios'],
          );
        });
      });

      group('when not running on macOS', () {
        test('never fetches iOS', () {
          expect(argsFor({FlutterArtifacts.ios}), ['--universal']);
          expect(
            runWithOverrides(() => FlutterArtifacts.forHost),
            {FlutterArtifacts.android},
          );
        });
      });
    });

    group(FlutterArtifacts, () {
      test('forReleaseType fetches only the platform being built', () {
        expect(FlutterArtifacts.forReleaseType(ReleaseType.android), {
          FlutterArtifacts.android,
        });
        expect(FlutterArtifacts.forReleaseType(ReleaseType.aar), {
          FlutterArtifacts.android,
        });
        expect(FlutterArtifacts.forReleaseType(ReleaseType.ios), {
          FlutterArtifacts.ios,
        });
        expect(FlutterArtifacts.forReleaseType(ReleaseType.iosFramework), {
          FlutterArtifacts.ios,
        });
        expect(FlutterArtifacts.forReleaseType(ReleaseType.linux), isEmpty);
        expect(FlutterArtifacts.forReleaseType(ReleaseType.macos), isEmpty);
        expect(FlutterArtifacts.forReleaseType(ReleaseType.windows), isEmpty);
      });
    });

    group('getConfig', () {
      late ShorebirdProcessResult configProcessResult;

      setUp(() {
        configProcessResult = MockProcessResult();
        when(
          () => process.runSync(any(), any()),
        ).thenReturn(configProcessResult);
      });

      group('when process exists with non-zero code', () {
        setUp(() {
          when(
            () => configProcessResult.exitCode,
          ).thenReturn(ExitCode.software.code);
          when(() => configProcessResult.stderr).thenReturn('oops');
        });

        test('returns empty map', () {
          expect(runWithOverrides(shorebirdFlutter.getConfig), isEmpty);
          verify(
            () => process.runSync('flutter', ['config', '--list']),
          ).called(1);
        });
      });

      group('when process completes successfully', () {
        setUp(() {
          when(() => configProcessResult.stdout).thenReturn(r'''
All Settings:
  enable-web: (Not set)
  enable-linux-desktop: (Not set)
  enable-macos-desktop: (Not set)
  enable-windows-desktop: (Not set)
  enable-android: (Not set)
  enable-ios: (Not set)
  enable-fuchsia: (Not set) (Unavailable)
  enable-custom-devices: (Not set)
  cli-animations: (Not set)
  enable-native-assets: (Not set) (Unavailable)
  enable-flutter-preview: (Not set) (Unavailable)
  enable-swift-package-manager: (Not set)
  explicit-package-dependencies: (Not set)
  jdk-dir: C:\Program Files\Android\Android Studio\jdk
  ''');
          when(
            () => configProcessResult.exitCode,
          ).thenReturn(ExitCode.success.code);
        });

        test('returns correct config map', () {
          expect(
            runWithOverrides(shorebirdFlutter.getConfig),
            equals({
              'enable-web': '(Not set)',
              'enable-linux-desktop': '(Not set)',
              'enable-macos-desktop': '(Not set)',
              'enable-windows-desktop': '(Not set)',
              'enable-android': '(Not set)',
              'enable-ios': '(Not set)',
              'enable-fuchsia': '(Not set) (Unavailable)',
              'enable-custom-devices': '(Not set)',
              'cli-animations': '(Not set)',
              'enable-native-assets': '(Not set) (Unavailable)',
              'enable-flutter-preview': '(Not set) (Unavailable)',
              'enable-swift-package-manager': '(Not set)',
              'explicit-package-dependencies': '(Not set)',
              'jdk-dir': r'C:\Program Files\Android\Android Studio\jdk',
            }),
          );
        });
      });
    });

    group('getSystemVersion', () {
      late String guard;

      setUp(() {
        when(() => shorebirdEnv.shorebirdRoot).thenReturn(shorebirdRoot);
        guard = p.join(shorebirdRoot.path, 'bin');
        platform = platform.copyWith(environment: {});
        when(
          () => process.run(
            'flutter',
            ['--version'],
            useVendedFlutter: false,
            environment: any(named: 'environment'),
          ),
        ).thenAnswer((_) async => versionProcessResult);
      });

      void verifyRan(String guard) => verify(
        () => process.run(
          'flutter',
          ['--version'],
          useVendedFlutter: false,
          environment: {'SHOREBIRD_FLUTTER_SHIM_GUARD': guard},
        ),
      ).called(1);

      test('adds the shims it inherited a guard from', () async {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_FLUTTER_SHIM_GUARD': '/other/bin'},
        );
        await runWithOverrides(shorebirdFlutter.getSystemVersion);
        verifyRan('/other/bin:$guard');
      });
      test(
        'throws ProcessException when process exits with non-zero code',
        () async {
          const error = 'oops';
          when(
            () => versionProcessResult.exitCode,
          ).thenReturn(ExitCode.software.code);
          when(() => versionProcessResult.stderr).thenReturn(error);
          await expectLater(
            runWithOverrides(shorebirdFlutter.getSystemVersion),
            throwsA(isA<ProcessException>()),
          );
          verifyRan(guard);
        },
      );

      test('returns null when cannot parse version', () async {
        when(() => versionProcessResult.stdout).thenReturn('');
        await expectLater(
          runWithOverrides(shorebirdFlutter.getSystemVersion),
          completion(isNull),
        );
        verifyRan(guard);
      });

      test('returns version when able to parse the string', () async {
        when(() => versionProcessResult.stdout).thenReturn('''
Flutter 3.10.6 • channel stable • git@github.com:flutter/flutter.git
Framework • revision f468f3366c (4 weeks ago) • 2023-07-12 15:19:05 -0700
Engine • revision cdbeda788a
Tools • Dart 3.0.6 • DevTools 2.23.1''');
        await expectLater(
          runWithOverrides(shorebirdFlutter.getSystemVersion),
          completion(equals('3.10.6')),
        );
        verifyRan(guard);
      });
    });

    group('getFvmVersion', () {
      late Directory projectRoot;
      late ShorebirdProcessResult apiProcessResult;

      const flutterVersionOutput = '''
Flutter 3.10.6 • channel stable • git@github.com:flutter/flutter.git
Framework • revision f468f3366c (4 weeks ago) • 2023-07-12 15:19:05 -0700
Engine • revision cdbeda788a
Tools • Dart 3.0.6 • DevTools 2.23.1''';

      String apiProjectOutput(String pinnedVersion) =>
          '''
{
  "project": {
    "name": "my_app",
    "config": {"flutter": "$pinnedVersion", "flavors": {}},
    "pinnedVersion": {"name": "$pinnedVersion", "type": "release"}
  }
}''';

      setUp(() {
        projectRoot = Directory.systemTemp.createTempSync();
        apiProcessResult = MockShorebirdProcessResult();
        when(shorebirdEnv.getShorebirdProjectRoot).thenReturn(projectRoot);
        when(
          () => process.run(
            'fvm',
            ['api', 'project', '--path', projectRoot.path],
            useVendedFlutter: false,
            workingDirectory: projectRoot.path,
          ),
        ).thenAnswer((_) async => apiProcessResult);
        when(
          () => process.run(
            'fvm',
            ['flutter', '--version'],
            useVendedFlutter: false,
            workingDirectory: projectRoot.path,
          ),
        ).thenAnswer((_) async => versionProcessResult);
        when(() => apiProcessResult.exitCode).thenReturn(ExitCode.success.code);
        when(
          () => apiProcessResult.stdout,
        ).thenReturn(apiProjectOutput('3.10.6'));
      });

      test('returns the pinned version without running Flutter', () async {
        await expectLater(
          runWithOverrides(shorebirdFlutter.getFvmVersion),
          completion(equals('3.10.6')),
        );
        verify(
          () => process.run(
            'fvm',
            ['api', 'project', '--path', projectRoot.path],
            // fvm manages its own Flutter installs, so vending Shorebird's
            // Flutter here would report Shorebird's version instead.
            useVendedFlutter: false,
            workingDirectory: projectRoot.path,
          ),
        ).called(1);
        // `fvm api project` only reads .fvmrc, so we never reach the call that
        // can make fvm download a Flutter SDK.
        verifyNever(
          () => process.run(
            'fvm',
            ['flutter', '--version'],
            useVendedFlutter: any(named: 'useVendedFlutter'),
            workingDirectory: any(named: 'workingDirectory'),
          ),
        );
        verifyNever(() => logger.progress(any()));
      });

      test('omits --path when the project root is unknown', () async {
        when(shorebirdEnv.getShorebirdProjectRoot).thenReturn(null);
        when(
          () => process.run(
            'fvm',
            ['api', 'project'],
            useVendedFlutter: false,
            workingDirectory: any(named: 'workingDirectory'),
          ),
        ).thenAnswer((_) async => apiProcessResult);

        await expectLater(
          runWithOverrides(shorebirdFlutter.getFvmVersion),
          completion(equals('3.10.6')),
        );
      });

      test('falls back to config.flutter when pinnedVersion is '
          'missing', () async {
        when(() => apiProcessResult.stdout).thenReturn('''
{"project": {"config": {"flutter": "3.10.6"}}}''');

        await expectLater(
          runWithOverrides(shorebirdFlutter.getFvmVersion),
          completion(equals('3.10.6')),
        );
      });

      group('when the project pins a channel rather than a version', () {
        setUp(() {
          when(
            () => apiProcessResult.stdout,
          ).thenReturn(apiProjectOutput('stable'));
          when(() => versionProcessResult.stdout).thenReturn(
            flutterVersionOutput,
          );
        });

        test('asks fvm which version the channel resolves to', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getFvmVersion),
            completion(equals('3.10.6')),
          );
          verify(
            () => process.run(
              'fvm',
              ['flutter', '--version'],
              useVendedFlutter: false,
              workingDirectory: projectRoot.path,
            ),
          ).called(1);
        });

        test('warns that fvm may install Flutter first', () async {
          await runWithOverrides(shorebirdFlutter.getFvmVersion);

          // `fvm flutter --version` prints nothing while it downloads a
          // Flutter SDK, so say what we're waiting on.
          verify(
            () => logger.progress(
              'Asking fvm which Flutter version "stable" resolves to '
              '(fvm may need to install it first)',
            ),
          ).called(1);
          verify(progress.complete).called(1);
        });
      });

      group('when fvm cannot answer `api project`', () {
        setUp(() {
          when(
            () => apiProcessResult.exitCode,
          ).thenReturn(ExitCode.usage.code);
          when(() => versionProcessResult.stdout).thenReturn(
            flutterVersionOutput,
          );
        });

        test('falls back to `fvm flutter --version`', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getFvmVersion),
            completion(equals('3.10.6')),
          );
          verify(
            () => logger.progress(
              'Asking fvm which Flutter version this project uses',
            ),
          ).called(1);
        });
      });

      group('when `api project` output is not usable JSON', () {
        setUp(() {
          when(() => versionProcessResult.stdout).thenReturn(
            flutterVersionOutput,
          );
        });

        for (final output in [
          'not json',
          '[]',
          '{}',
          '{"project": "nope"}',
          '{"project": {"pinnedVersion": 3, "config": {"flutter": 3}}}',
        ]) {
          test('falls back to `fvm flutter --version` for $output', () async {
            when(() => apiProcessResult.stdout).thenReturn(output);

            await expectLater(
              runWithOverrides(shorebirdFlutter.getFvmVersion),
              completion(equals('3.10.6')),
            );
          });
        }
      });

      group('when `fvm flutter --version` fails', () {
        setUp(() {
          when(
            () => apiProcessResult.stdout,
          ).thenReturn(apiProjectOutput('stable'));
          when(
            () => versionProcessResult.exitCode,
          ).thenReturn(ExitCode.software.code);
          when(() => versionProcessResult.stderr).thenReturn('oops');
        });

        test('throws ProcessException and fails the progress', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getFvmVersion),
            throwsA(isA<ProcessException>()),
          );
          verify(progress.fail).called(1);
        });
      });

      test('returns null when the version cannot be parsed', () async {
        when(
          () => apiProcessResult.stdout,
        ).thenReturn(apiProjectOutput('stable'));
        when(() => versionProcessResult.stdout).thenReturn('');

        await expectLater(
          runWithOverrides(shorebirdFlutter.getFvmVersion),
          completion(isNull),
        );
      });
    });

    group('getVersionAndRevision', () {
      group('when unable to determine version', () {
        const error = 'oops';
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenThrow(
            ProcessException(
              'git',
              [
                'for-each-ref',
                '--format',
                '%(refname:short)',
                'refs/remotes/origin/flutter_release/*',
              ],
              error,
              ExitCode.software.code,
            ),
          );
        });

        test('returns revision <revision>', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getVersionAndRevision),
            completion(equals('revision ${flutterRevision.substring(0, 10)}')),
          );
        });
      });

      test('returns correct version and revision', () async {
        await expectLater(
          runWithOverrides(shorebirdFlutter.getVersionAndRevision),
          completion(equals('3.10.6 (${flutterRevision.substring(0, 10)})')),
        );
      });

      test('returns the revision alone when it maps to no version', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: any(named: 'contains'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => '');
        await expectLater(
          runWithOverrides(shorebirdFlutter.getVersionAndRevision),
          completion(equals('revision ${flutterRevision.substring(0, 10)}')),
        );
      });
    });

    group('resolveFlutterRevision', () {
      group('when input is a semver version', () {
        test(
          'returns the revision associated with the version if it exists',
          () async {
            final revision = await runWithOverrides(
              () => shorebirdFlutter.resolveFlutterRevision('3.10.6'),
            );
            expect(revision, equals(flutterRevision));
          },
        );
      });

      group('when input is a valid git hash that exists locally', () {
        const fullHash = 'eead750584a909f506eb6fc111ece5d8fed4aa39';

        setUp(() {
          when(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          ).thenAnswer((_) async => fullHash);
        });

        test('returns full hash for full input', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterRevision(fullHash),
          );
          expect(revision, equals(fullHash));
        });

        test('returns full hash for short input', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterRevision('deadbeef'),
          );
          expect(revision, equals(fullHash));
        });
      });

      group('when input is a valid git hash format but does not exist', () {
        setUp(() {
          when(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          ).thenThrow(
            const ProcessException('git', ['rev-parse']),
          );
        });

        test('returns null', () async {
          const validHash = 'eead750584a909f506eb6fc111ece5d8fed4aa39';
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterRevision(validHash),
          );
          expect(revision, isNull);
        });
      });

      group('when input is not a valid git hash format', () {
        test('returns null for too-short hash', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterRevision('abc'),
          );
          expect(revision, isNull);
        });

        test('returns null for non-hex string', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterRevision('not-a-version'),
          );
          expect(revision, isNull);
        });
      });
    });

    group('resolveFlutterVersion', () {
      group('when input is a semver version', () {
        test(
          'returns the revision associated with the version if it exists',
          () async {
            final revision = await runWithOverrides(
              () => shorebirdFlutter.resolveFlutterVersion('3.10.6'),
            );
            expect(revision, equals(Version(3, 10, 6)));
          },
        );
      });

      group('when input is not a recognized commit hash', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => '');
        });

        test('returns null', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterVersion('not-a-version'),
          );
          expect(revision, isNull);
        });
      });

      group('when commit lookup fails', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenThrow(Exception('oops'));
        });

        test('returns null', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterVersion('not-a-version'),
          );
          expect(revision, isNull);
        });
      });

      group('when input is a recognized commit hash', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => 'origin/flutter_release/1.2.3');
        });

        test('returns a parsed version', () async {
          final revision = await runWithOverrides(
            () => shorebirdFlutter.resolveFlutterVersion('deadbeef'),
          );
          expect(revision, equals(Version(1, 2, 3)));
        });
      });
    });

    group('shouldPreStripLibappInGenSnapshot', () {
      test('returns true on iOS regardless of Flutter version', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: any(named: 'contains'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => 'origin/flutter_release/3.44.0');

        final result = await runWithOverrides(
          () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
            platform: ReleasePlatform.ios,
            flutterRevision: 'deadbeef',
          ),
        );
        expect(result, isTrue);
      });

      test('returns true on Android when Flutter is older than 3.44', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: any(named: 'contains'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => 'origin/flutter_release/3.43.0');

        final result = await runWithOverrides(
          () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
            platform: ReleasePlatform.android,
            flutterRevision: 'deadbeef',
          ),
        );
        expect(result, isTrue);
      });

      test('returns false on Android when Flutter is 3.44 or newer', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: any(named: 'contains'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => 'origin/flutter_release/3.44.0');

        final result = await runWithOverrides(
          () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
            platform: ReleasePlatform.android,
            flutterRevision: 'deadbeef',
          ),
        );
        expect(result, isFalse);
      });

      test(
        '''returns false on Android when the version cannot be resolved (development pin)''',
        () async {
          // Unresolvable revisions (e.g. development branches) fall back to the
          // constraint's min version, so users on bleeding-edge pins get the
          // 3.44+ AGP-stripped behavior rather than the pre-strip path.
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => '');

          final result = await runWithOverrides(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: ReleasePlatform.android,
              flutterRevision: 'deadbeef',
            ),
          );
          expect(result, isFalse);
        },
      );
    });

    group('fetchRemoteRefs', () {
      test('fetches from remote', () async {
        when(
          () => git.fetch(directory: any(named: 'directory')),
        ).thenAnswer((_) async {});

        await runWithOverrides(
          () => shorebirdFlutter.fetchRemoteRefs(),
        );

        verify(
          () => git.fetch(directory: any(named: 'directory')),
        ).called(1);
      });

      // A version pin may resolve to a newer revision now.
      test('clears the pin cache', () async {
        File(p.join(pinsDirectory.path, '3.38')).createSync(recursive: true);
        await runWithOverrides(() => shorebirdFlutter.fetchRemoteRefs());
        expect(pinsDirectory.existsSync(), isFalse);
      });

      test('succeeds with no pin cache', () async {
        await runWithOverrides(() => shorebirdFlutter.fetchRemoteRefs());
        expect(pinsDirectory.existsSync(), isFalse);
        verifyNever(() => logger.detail(any()));
      });

      group('when fetch fails', () {
        setUp(() {
          when(
            () => git.fetch(directory: any(named: 'directory')),
          ).thenThrow(Exception('no network'));
        });

        test('keeps the pin cache', () async {
          final entry = File(p.join(pinsDirectory.path, '3.38'))
            ..createSync(recursive: true);
          await runWithOverrides(() => shorebirdFlutter.fetchRemoteRefs());
          expect(entry.existsSync(), isTrue);
        });

        test('logs a warning', () async {
          await runWithOverrides(
            () => shorebirdFlutter.fetchRemoteRefs(),
          );

          verify(
            () => logger.warn(any(that: contains('stale'))),
          ).called(1);
        });

        group('when stale refs are not allowed', () {
          test('throws, keeping the pin cache', () async {
            final entry = File(p.join(pinsDirectory.path, '3.38'))
              ..createSync(recursive: true);
            await expectLater(
              runWithOverrides(
                () => shorebirdFlutter.fetchRemoteRefs(allowStale: false),
              ),
              throwsA(isA<Exception>()),
            );
            expect(entry.existsSync(), isTrue);
            verifyNever(() => logger.warn(any()));
          });
        });
      });
    });

    group('git lookups', () {
      Future<void> lookUp() => runWithOverrides(
        () => shorebirdFlutter.getVersionForRevision(
          flutterRevision: flutterRevision,
        ),
      );

      String lookupDirectory() =>
          verify(
                () => git.forEachRef(
                  directory: captureAny(named: 'directory'),
                  contains: any(named: 'contains'),
                  format: any(named: 'format'),
                  pattern: any(named: 'pattern'),
                ),
              ).captured.single
              as String;

      group('when the revision is installed', () {
        setUp(() {
          File(
            p.join(shorebirdRoot.path, flutterRevision, 'bin', 'flutter'),
          ).createSync(recursive: true);
        });

        test('runs in its checkout', () async {
          await lookUp();
          expect(
            lookupDirectory(),
            equals(p.join(shorebirdRoot.path, flutterRevision)),
          );
        });
      });

      group('when the revision is not installed', () {
        group('and the refs repository does not have it', () {
          setUp(() {
            when(
              () => git.revParse(
                revision: '$flutterRevision^{commit}',
                directory: refsDirectory.path,
              ),
            ).thenThrow(const ProcessException('git', ['rev-parse']));
          });

          test('fetches it there first', () async {
            await lookUp();
            verify(() => git.fetch(directory: refsDirectory.path)).called(1);
            expect(lookupDirectory(), equals(refsDirectory.path));
          });

          // A version pin may resolve to a newer revision now.
          test('clears the pin cache', () async {
            File(
              p.join(pinsDirectory.path, '3.38'),
            ).createSync(recursive: true);
            await lookUp();
            expect(pinsDirectory.existsSync(), isFalse);
          });

          test('still looks up when the fetch fails', () async {
            when(
              () => git.fetch(directory: refsDirectory.path),
            ).thenThrow(Exception('offline'));
            await lookUp();
            expect(lookupDirectory(), equals(refsDirectory.path));
          });

          test('keeps the pin cache when the fetch fails', () async {
            when(
              () => git.fetch(directory: refsDirectory.path),
            ).thenThrow(Exception('offline'));
            final entry = File(p.join(pinsDirectory.path, '3.38'))
              ..createSync(recursive: true);
            await lookUp();
            expect(entry.existsSync(), isTrue);
          });
        });

        test('does not fetch when the refs repository has it', () async {
          final entry = File(p.join(pinsDirectory.path, '3.38'))
            ..createSync(recursive: true);
          await lookUp();
          verifyNever(() => git.fetch(directory: any(named: 'directory')));
          expect(entry.existsSync(), isTrue);
        });

        test('runs in the refs repository', () async {
          await lookUp();
          expect(lookupDirectory(), equals(refsDirectory.path));
          verifyNever(
            () => git.clone(
              url: any(named: 'url'),
              outputDirectory: any(named: 'outputDirectory'),
              args: any(named: 'args'),
            ),
          );
        });

        group('and the refs repository is missing', () {
          setUp(() => refsDirectory.deleteSync());

          test('clones it bare and treeless, then looks up there', () async {
            await lookUp();

            final args =
                verify(
                      () => git.clone(
                        url: flutterGitUrl,
                        outputDirectory: any(named: 'outputDirectory'),
                        args: captureAny(named: 'args'),
                      ),
                    ).captured.single
                    as List<String>;
            expect(args, containsAll(['--bare', '--filter=tree:0']));
            // Older git ignores the clone's --config refspec; a fetch
            // before publishing fills refs/remotes/origin either way.
            verify(
              () => git.fetch(
                directory: any(
                  named: 'directory',
                  that: startsWith('${refsDirectory.path}.'),
                ),
              ),
            ).called(1);
            expect(refsDirectory.existsSync(), isTrue);
            expect(lookupDirectory(), equals(refsDirectory.path));
            verify(() => progress.complete()).called(1);
          });

          // Its refs may be newer than those that answered the cached pins.
          test('clears the pin cache', () async {
            File(
              p.join(pinsDirectory.path, '3.38'),
            ).createSync(recursive: true);
            await lookUp();
            expect(pinsDirectory.existsSync(), isFalse);
          });

          group('and the clone fails', () {
            setUp(() {
              when(
                () => git.clone(
                  url: any(named: 'url'),
                  outputDirectory: any(named: 'outputDirectory'),
                  args: any(named: 'args'),
                ),
              ).thenThrow(const ProcessException('git', ['clone']));
            });

            test('fails and leaves nothing behind', () async {
              await expectLater(lookUp, throwsA(isA<ProcessException>()));
              verify(
                () =>
                    progress.fail('Failed to clone the Flutter version index'),
              ).called(1);
              expect(refsDirectory.existsSync(), isFalse);
              expect(
                shorebirdRoot.listSync().map((e) => p.basename(e.path)),
                isNot(contains(startsWith('flutter-refs.'))),
              );
            });

            group('but a peer published it first', () {
              setUp(() {
                when(
                  () => git.clone(
                    url: any(named: 'url'),
                    outputDirectory: any(named: 'outputDirectory'),
                    args: any(named: 'args'),
                  ),
                ).thenAnswer((_) async {
                  refsDirectory.createSync();
                  throw const ProcessException('git', ['clone']);
                });
              });

              test("uses the peer's", () async {
                await lookUp();
                expect(lookupDirectory(), equals(refsDirectory.path));
                verify(() => progress.complete()).called(1);
              });
            });
          });
        });
      });
    });

    group('resolveInstalledFlutterRevision', () {
      Future<String?> resolve(String versionOrHash) => runWithOverrides(
        () => shorebirdFlutter.resolveInstalledFlutterRevision(versionOrHash),
      );

      void verifyNoDownload() {
        verifyNever(() => git.fetch(directory: any(named: 'directory')));
        verifyNever(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        );
      }

      String lookupDirectory() =>
          verify(
                () => git.revParse(
                  revision: 'refs/remotes/origin/flutter_release/3.10.6',
                  directory: captureAny(named: 'directory'),
                ),
              ).captured.single
              as String;

      test('resolves in the pinned checkout when it is installed', () async {
        File(
          p.join(shorebirdRoot.path, flutterRevision, 'bin', 'flutter'),
        ).createSync(recursive: true);
        expect(await resolve('3.10.6'), equals(flutterRevision));
        expect(
          lookupDirectory(),
          equals(p.join(shorebirdRoot.path, flutterRevision)),
        );
        verifyNoDownload();
      });

      group('when the pinned Flutter is not installed', () {
        test('resolves in the refs repository without fetching', () async {
          // Even when the refs repository lacks the pinned commit, which
          // resolveFlutterRevision would fetch.
          when(
            () => git.revParse(
              revision: '$flutterRevision^{commit}',
              directory: refsDirectory.path,
            ),
          ).thenThrow(const ProcessException('git', ['rev-parse']));
          expect(await resolve('3.10.6'), equals(flutterRevision));
          expect(lookupDirectory(), equals(refsDirectory.path));
          verifyNoDownload();
        });

        test('returns null without cloning when the refs repository is '
            'missing', () async {
          refsDirectory.deleteSync();
          expect(await resolve('3.10.6'), isNull);
          verifyNever(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          );
          verifyNoDownload();
        });
      });
    });

    group('getInstalledVersions', () {
      Future<List<String>?> versions() =>
          runWithOverrides(shorebirdFlutter.getInstalledVersions);

      setUp(() {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer(
          (_) async => '''
origin/flutter_release/3.10.6
origin/flutter_release/3.10.10''',
        );
      });

      test('lists the versions the refs repository knows, without '
          'fetching', () async {
        expect(await versions(), equals(['3.10.6', '3.10.10']));
        verify(
          () => git.forEachRef(
            directory: refsDirectory.path,
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).called(1);
        verifyNever(() => git.fetch(directory: any(named: 'directory')));
      });

      test('returns null without cloning when nothing is on disk', () async {
        refsDirectory.deleteSync();
        expect(await versions(), isNull);
        verifyNever(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        );
      });
    });

    group('getRevisionForVersion', () {
      const version = '3.16.3';
      const exception = ProcessException('git', ['rev-parse']);

      group('when process exits with non-zero code', () {
        setUp(() {
          when(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          ).thenThrow(exception);
        });

        test('returns null', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.getRevisionForVersion(version),
            ),
            completion(isNull),
          );
          verify(
            () => git.revParse(
              revision: 'refs/remotes/origin/flutter_release/$version',
              directory: any(named: 'directory'),
            ),
          ).called(1);
        });
      });

      group('when cannot parse revision', () {
        setUp(() {
          when(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          ).thenAnswer((_) async => '');
        });

        test('returns null', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.getRevisionForVersion(version),
            ),
            completion(isNull),
          );
          verify(
            () => git.revParse(
              revision: 'refs/remotes/origin/flutter_release/$version',
              directory: any(named: 'directory'),
            ),
          ).called(1);
        });
      });

      group('when able to parse the string', () {
        const revision = '771d07b2cf97cf107bae6eeedcf41bdc9db772fa';
        setUp(() {
          when(
            () => git.revParse(
              revision: any(named: 'revision'),
              directory: any(named: 'directory'),
            ),
          ).thenAnswer(
            (_) async =>
                '''
$revision
        ''',
          );
        });

        test('returns revision', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.getRevisionForVersion(version),
            ),
            completion(equals(revision)),
          );
          verify(
            () => git.revParse(
              revision: 'refs/remotes/origin/flutter_release/$version',
              directory: any(named: 'directory'),
            ),
          ).called(1);
        });
      });
    });

    group('getVersionString', () {
      group('when process exits with non-zero code', () {
        const error = 'oops';

        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenThrow(
            ProcessException(
              'git',
              [
                'for-each-ref',
                '--format',
                '%(refname:short)',
                'refs/remotes/origin/flutter_release/*',
              ],
              error,
              ExitCode.software.code,
            ),
          );
        });

        test('throws ProcessException', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getVersionString),
            throwsA(isA<ProcessException>()),
          );
          verify(
            () => git.forEachRef(
              directory: refsDirectory.path,
              contains: flutterRevision,
              format: '%(refname:short)',
              pattern: 'refs/remotes/origin/flutter_release/*',
            ),
          ).called(1);
        });
      });

      group('when cannot parse version', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => '');
        });

        test('returns null', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getVersionString),
            completion(isNull),
          );
          verify(
            () => git.forEachRef(
              directory: refsDirectory.path,
              contains: flutterRevision,
              format: '%(refname:short)',
              pattern: 'refs/remotes/origin/flutter_release/*',
            ),
          ).called(1);
        });
      });

      group('when able to parse the string', () {
        test('returns version', () async {
          await expectLater(
            runWithOverrides(shorebirdFlutter.getVersionString),
            completion(equals('3.10.6')),
          );
          verify(
            () => git.forEachRef(
              directory: refsDirectory.path,
              contains: flutterRevision,
              format: '%(refname:short)',
              pattern: 'refs/remotes/origin/flutter_release/*',
            ),
          ).called(1);
        });
      });
    });

    group('an LTS build', () {
      const revision = 'lts-revision';

      void headOf(String branches) {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            pointsAt: revision,
            format: any(named: 'format'),
            pattern: 'refs/remotes/origin/flutter_release/*',
          ),
        ).thenAnswer((_) async => branches);
      }

      Future<String?> version() => runWithOverrides(
        () => shorebirdFlutter.getVersionForRevision(flutterRevision: revision),
      );

      Future<String?> line() => runWithOverrides(
        () => shorebirdFlutter.ltsLineForRevision(revision),
      );

      test('is named by the branch it heads, not a later build that '
          'contains it', () async {
        headOf('origin/flutter_release/3.44.9-lts.2');
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: revision,
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer(
          (_) async =>
              'origin/flutter_release/3.44.9-lts.10\n'
              'origin/flutter_release/3.44.9-lts.2',
        );
        expect(await version(), equals('3.44.9-lts.2'));
      });

      test('is on its line', () async {
        headOf('origin/flutter_release/3.44.9-lts.2');
        expect(await line(), equals('3.44-lts'));
      });

      test('is not a stock, side or unknown version', () async {
        for (final branches in [
          'origin/flutter_release/3.44.9',
          'origin/flutter_release/3.47.9-sb.1',
          'origin/flutter_release/not-a-version',
          '',
        ]) {
          headOf(branches);
          expect(await line(), isNull, reason: branches);
        }
      });

      test('is not a commit git does not know', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            pointsAt: revision,
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenThrow(const ProcessException('git', ['for-each-ref']));
        expect(await line(), isNull);
      });
    });

    group('version lookups, with real git', () {
      late Directory active;

      String run(Directory directory, List<String> args) {
        final result = Process.runSync('git', [
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.com',
          ...args,
        ], workingDirectory: directory.path);
        expect(result.exitCode, equals(0), reason: '${result.stderr}');
        return (result.stdout as String).trim();
      }

      /// A Flutter checkout installed as [revision], with an empty history.
      Directory checkout(String revision) {
        final directory = Directory(p.join(shorebirdRoot.path, revision));
        File(
          p.join(directory.path, 'bin', 'flutter'),
        ).createSync(recursive: true);
        run(directory, ['init', '-q']);
        return directory;
      }

      String commit(Directory directory) {
        run(directory, ['commit', '-q', '--allow-empty', '-m', 'c']);
        return run(directory, ['rev-parse', 'HEAD']);
      }

      void branch(Directory directory, String version, String commit) => run(
        directory,
        ['update-ref', 'refs/remotes/origin/flutter_release/$version', commit],
      );

      Future<(String?, String?)> lookUp(String revision) => runWithOverrides(
        () async => (
          await shorebirdFlutter.getVersionForRevision(
            flutterRevision: revision,
          ),
          await shorebirdFlutter.ltsLineForRevision(revision),
        ),
      );

      setUp(() {
        final realProcess = ShorebirdProcess();
        process = realProcess;
        git = runScoped(
          Git.new,
          values: {processRef.overrideWith(() => realProcess)},
        );
        active = checkout(flutterRevision);
        // No version index, and no way to clone one: a lookup of a commit the
        // active Flutter knows must not need it.
        refsDirectory.deleteSync();
        when(
          () => shorebirdEnv.flutterGitUrl,
        ).thenReturn(p.join(shorebirdRoot.path, 'no-such-repository'));
      });

      test('tell each build on a line from the ones it is cut from', () async {
        final stock = commit(active);
        final lts1 = commit(active);
        final lts2 = commit(active);
        branch(active, '3.44.9', stock);
        branch(active, '3.44.9-lts.1', lts1);
        branch(active, '3.44.9-lts.10', lts2);
        expect(await lookUp(stock), equals(('3.44.9', null)));
        expect(await lookUp(lts1), equals(('3.44.9-lts.1', '3.44-lts')));
        expect(await lookUp(lts2), equals(('3.44.9-lts.10', '3.44-lts')));
      });

      test('still know a build whose branch has moved on', () async {
        final stock = commit(active);
        final built = commit(active);
        final fixed = commit(active);
        branch(active, '3.44.9', stock);
        branch(active, '3.44.9-lts.1', fixed);
        expect(await lookUp(built), equals(('3.44.9-lts.1', '3.44-lts')));
      });

      test('take a commit both a stock and an LTS branch head as '
          'stock', () async {
        final stock = commit(active);
        branch(active, '3.44.9', stock);
        branch(active, '3.44.10-lts.1', stock);
        expect(await lookUp(stock), equals(('3.44.9', null)));
      });

      test("read an installed Flutter's own branches, which the active one "
          'may lack', () async {
        commit(active);
        final other = checkout('other');
        final built = commit(other);
        branch(other, '3.44.9-lts.1', built);
        other.renameSync(p.join(shorebirdRoot.path, built));
        expect(
          await runWithOverrides(
            () => shorebirdFlutter.ltsLineForRevision(built),
          ),
          equals('3.44-lts'),
        );
      });

      test(
        'take a commit another branch also heads as the LTS build',
        () async {
          final built = commit(active);
          branch(active, '3.44.9-hotfix', built);
          branch(active, '3.44.9-lts.2', built);
          expect(await lookUp(built), equals(('3.44.9-lts.2', '3.44-lts')));
        },
      );

      test('take a side version an LTS build is cut from as itself', () async {
        final side = commit(active);
        final lts = commit(active);
        branch(active, '3.44.9-sb.1', side);
        branch(active, '3.44.10-lts.1', lts);
        expect(await lookUp(side), equals(('3.44.9-sb.1', null)));
      });

      group('from a partial clone, as installs are', () {
        late Directory origin;

        setUp(() {
          origin = Directory(p.join(shorebirdRoot.path, 'origin'))
            ..createSync();
          run(origin, ['init', '-q']);
          for (final key in ['allowFilter', 'allowAnySHA1InWant']) {
            run(origin, ['config', 'uploadpack.$key', 'true']);
          }
          commit(origin);
        });

        Directory clone(String name, List<String> args) {
          final directory = Directory(p.join(shorebirdRoot.path, name));
          if (directory.existsSync()) directory.deleteSync(recursive: true);
          run(shorebirdRoot, [
            'clone',
            '-q',
            '--filter=tree:0',
            ...args,
            'file://${origin.path}',
            directory.path,
          ]);
          return directory;
        }

        /// Publishes an LTS build after the clone was made, and expects it to
        /// be known as one.
        Future<void> expectNewBuildKnown(Directory cloned) async {
          final built = commit(origin);
          run(origin, ['branch', 'flutter_release/3.44.9-lts.4', built]);
          // What makes "is the commit here?" the wrong question: git
          // downloads it to answer.
          run(cloned, ['rev-parse', '$built^{commit}']);
          expect(
            await runWithOverrides(
              () => shorebirdFlutter.ltsLineForRevision(built),
            ),
            equals('3.44-lts'),
          );
        }

        test('know a build newer than the active Flutter', () async {
          active = clone(flutterRevision, []);
          File(
            p.join(active.path, 'bin', 'flutter'),
          ).createSync(recursive: true);
          await expectNewBuildKnown(active);
          expect(refsDirectory.existsSync(), isFalse);
        });

        test('know a build newer than the version index', () async {
          active.deleteSync(recursive: true);
          // One the index knows, so that resolving the active Flutter doesn't
          // fetch the new build by itself.
          final known = run(origin, ['rev-parse', 'HEAD']);
          when(() => shorebirdEnv.flutterRevision).thenReturn(known);
          final index = clone(p.basename(refsDirectory.path), [
            '--bare',
            '--config',
            'remote.origin.fetch=+refs/heads/*:refs/remotes/origin/*',
          ]);
          await expectNewBuildKnown(index);
        });
      });

      test('are of no line for a commit nothing knows', () async {
        commit(active);
        expect(
          await runWithOverrides(
            () => shorebirdFlutter.ltsLineForRevision('0' * 40),
          ),
          isNull,
        );
      });
    });

    group('getVersion', () {
      group('when getVersionString returns null', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => '');
        });

        test('returns null', () {
          expect(
            runWithOverrides(shorebirdFlutter.getVersion),
            completion(isNull),
          );
        });
      });

      group('when getVersionString returns an invalid string', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => 'not a version');
        });

        test('returns null', () {
          expect(
            runWithOverrides(shorebirdFlutter.getVersion),
            completion(isNull),
          );
        });
      });

      group('when getVersionString returns a valid string', () {
        setUp(() {
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((_) async => '3.10.6');
        });

        test('returns the version', () {
          expect(
            runWithOverrides(shorebirdFlutter.getVersion),
            completion(equals(Version(3, 10, 6))),
          );
        });
      });
    });

    group('getVersions', () {
      const format = '%(refname:short)';
      const pattern = 'refs/remotes/origin/flutter_release/*';
      test('returns a list of versions', () async {
        const versions = [
          '3.10.0',
          '3.10.1',
          '3.10.2',
          '3.10.3',
          '3.10.4',
          '3.10.5',
          '3.10.6',
        ];
        const output = '''
origin/flutter_release/3.10.0
origin/flutter_release/3.10.1
origin/flutter_release/3.10.2
origin/flutter_release/3.10.3
origin/flutter_release/3.10.4
origin/flutter_release/3.10.5
origin/flutter_release/3.10.6''';
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => output);

        await expectLater(
          runWithOverrides(shorebirdFlutter.getVersions),
          completion(equals(versions)),
        );
        verify(
          () => git.forEachRef(
            directory: refsDirectory.path,
            format: format,
            pattern: pattern,
          ),
        ).called(1);
      });

      test('lists only full releases and LTS builds, sorted by version '
          'number', () async {
        const output = '''
origin/flutter_release/3.47.10
origin/flutter_release/3.19.0-0.4.pre
origin/flutter_release/3.47.9-sb.1
origin/flutter_release/3.44.9-lts.10
origin/flutter_release/3.44.9-lts.2
origin/flutter_release/3.44.8
origin/flutter_release/3.9.0
origin/flutter_release/3.38.10-rc
origin/flutter_release/3.47.9''';
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => output);

        await expectLater(
          runWithOverrides(shorebirdFlutter.getVersions),
          completion(
            equals([
              '3.9.0',
              '3.44.8',
              '3.44.9-lts.2',
              '3.44.9-lts.10',
              '3.47.9',
              '3.47.10',
            ]),
          ),
        );
      });

      test(
        'throws ProcessException when git command exits non-zero code',
        () async {
          const errorMessage = 'oh no!';
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenThrow(
            ProcessException(
              'git',
              ['for-each-ref', '--format', format, pattern],
              errorMessage,
              ExitCode.software.code,
            ),
          );

          expect(
            runWithOverrides(shorebirdFlutter.getVersions),
            throwsA(
              isA<ProcessException>().having(
                (e) => e.message,
                'message',
                errorMessage,
              ),
            ),
          );
        },
      );
    });

    group('isInstalled', () {
      const revision = 'test-revision';
      late Directory installDirectory;

      setUp(() {
        installDirectory = runWithOverrides(
          () => shorebirdFlutter.installDirectory(revision: revision),
        );
      });

      test('names the revision beside the pinned Flutter', () {
        expect(
          installDirectory.path,
          equals(p.join(shorebirdRoot.path, revision)),
        );
      });

      test('is false when the directory is missing', () {
        expect(
          runWithOverrides(
            () => shorebirdFlutter.isInstalled(revision: revision),
          ),
          isFalse,
        );
      });

      test('is false when the launcher is missing', () {
        installDirectory.createSync(recursive: true);
        expect(
          runWithOverrides(
            () => shorebirdFlutter.isInstalled(revision: revision),
          ),
          isFalse,
        );
      });

      test('is true on Windows when the launcher is flutter.bat', () {
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        File(
          p.join(installDirectory.path, 'bin', 'flutter.bat'),
        ).createSync(recursive: true);
        expect(
          runWithOverrides(
            () => shorebirdFlutter.isInstalled(revision: revision),
          ),
          isTrue,
        );
      });

      test('is true for a checkout precache never ran in', () {
        File(
          p.join(installDirectory.path, 'bin', 'flutter'),
        ).createSync(recursive: true);
        expect(
          runWithOverrides(
            () => shorebirdFlutter.isInstalled(revision: revision),
          ),
          isTrue,
        );
      });
    });

    group('installRevision', () {
      const revision = 'test-revision';
      late Directory targetDirectory;
      late File precacheStamp;

      /// Puts [targetDirectory] in the state left by a published checkout,
      /// without the precache stamp.
      void createCheckout() {
        File(
          p.join(targetDirectory.path, 'bin', 'flutter'),
        ).createSync(recursive: true);
      }

      setUp(() {
        targetDirectory = Directory(
          p.join(flutterDirectory.parent.path, revision),
        );
        precacheStamp = File(
          p.join(targetDirectory.path, ShorebirdFlutter.precacheStampName),
        );
      });

      test('gets download access for a Flutter already installed, whose '
          'builds download more', () async {
        createCheckout();
        precacheStamp.createSync();
        await runWithOverrides(
          () => shorebirdFlutter.installRevision(revision: revision),
        );
        verify(
          () => flutterDownloadAccess.authorize(
            revision: revision,
            isInstalled: true,
          ),
        ).called(1);
      });

      test('installs nothing without download access', () async {
        when(
          () => flutterDownloadAccess.authorize(
            revision: revision,
            isInstalled: false,
          ),
        ).thenThrow(ProcessExit(ExitCode.noPerm.code));
        await expectLater(
          runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
          throwsA(isA<ProcessExit>()),
        );
        expect(targetDirectory.existsSync(), isFalse);
        verifyNever(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        );
      });

      test('does nothing if the revision is already installed', () async {
        createCheckout();
        precacheStamp.createSync();

        await runWithOverrides(
          () => shorebirdFlutter.installRevision(revision: revision),
        );

        verifyNever(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        );
        verifyNever(
          () => git.checkout(
            directory: any(named: 'directory'),
            revision: any(named: 'revision'),
            branch: any(named: 'branch'),
          ),
        );
        verifyNever(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        );
      });

      test(
        'migrates an already-installed detached checkout to stable and '
        'clears stale flutter.version.json',
        () async {
          createCheckout();
          precacheStamp.createSync();
          final versionFile =
              File(
                  p.join(
                    targetDirectory.path,
                    'bin',
                    'cache',
                    'flutter.version.json',
                  ),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('{"channel": "[user-branch]"}');
          when(
            () => git.currentBranch(directory: any(named: 'directory')),
          ).thenThrow(
            const ProcessException('git', ['symbolic-ref', 'HEAD'], '', 128),
          );

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          verify(
            () => git.checkout(
              directory: targetDirectory.path,
              revision: revision,
              branch: ShorebirdFlutter.flutterBranchName,
            ),
          ).called(1);
          expect(versionFile.existsSync(), isFalse);
          verifyNever(
            () => git.clone(
              url: any(named: 'url'),
              outputDirectory: any(named: 'outputDirectory'),
              args: any(named: 'args'),
            ),
          );
          verifyNever(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: any(named: 'workingDirectory'),
              environment: any(named: 'environment'),
            ),
          );
        },
      );

      test(
        'clears stale flutter.version.json on an already-installed stable '
        'checkout without re-running checkout',
        () async {
          createCheckout();
          precacheStamp.createSync();
          final versionFile =
              File(
                  p.join(
                    targetDirectory.path,
                    'bin',
                    'cache',
                    'flutter.version.json',
                  ),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('{"channel": "[user-branch]"}');

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          verifyNever(
            () => git.checkout(
              directory: any(named: 'directory'),
              revision: any(named: 'revision'),
              branch: any(named: 'branch'),
            ),
          );
          expect(versionFile.existsSync(), isFalse);
        },
      );

      test(
        'preserves flutter.version.json when already on stable with '
        'channel stable',
        () async {
          createCheckout();
          precacheStamp.createSync();
          final versionFile =
              File(
                  p.join(
                    targetDirectory.path,
                    'bin',
                    'cache',
                    'flutter.version.json',
                  ),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('{"channel": "stable"}');

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          verifyNever(
            () => git.checkout(
              directory: any(named: 'directory'),
              revision: any(named: 'revision'),
              branch: any(named: 'branch'),
            ),
          );
          expect(versionFile.existsSync(), isTrue);
        },
      );

      test('records the use of an already installed revision', () async {
        createCheckout();
        precacheStamp.createSync();
        final now = DateTime(2026, 10, 9);

        await withClock(
          Clock.fixed(now),
          () => runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
        );

        final lastUsed = File(
          p.join(targetDirectory.path, lastUsedStampName),
        );
        expect(lastUsed.lastModifiedSync(), equals(now));
      });

      test('records the use of a newly installed revision', () async {
        final now = DateTime(2026, 10, 9);

        await withClock(
          Clock.fixed(now),
          () => runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
        );

        final lastUsed = File(
          p.join(targetDirectory.path, lastUsedStampName),
        );
        expect(lastUsed.lastModifiedSync(), equals(now));
      });

      /// Stubs precache to write one download span where the environment
      /// says, then return or throw [error]; returns the paths
      /// it was given.
      List<String> stubPrecacheWritingSpan({Exception? error}) {
        final paths = <String>[];
        when(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        ).thenAnswer((invocation) async {
          final environment =
              invocation.namedArguments[#environment] as Map<String, String>;
          final path = environment[TraceEnvironment.downloadTraceFile]!;
          paths.add(path);
          BuildTracer()
            ..recordDownloadSpan(
              host: 'download.shorebird.dev',
              pid: 7,
              tid: 1,
              start: DateTime.fromMicrosecondsSinceEpoch(0),
              end: DateTime.fromMicrosecondsSinceEpoch(1000),
              status: 200,
            )
            ..writeToFile(File(path));
          if (error != null) throw error;
          return precacheProcessResult;
        });
        return paths;
      }

      test('deletes the download trace once merged', () async {
        final paths = stubPrecacheWritingSpan();
        await runWithOverrides(
          () => shorebirdFlutter.installRevision(revision: revision),
        );
        expect(File(paths.single).parent.existsSync(), isFalse);
      });

      test('keeps the download spans of a precache that throws', () async {
        stubPrecacheWritingSpan(error: const ProcessException('flutter', []));
        final events = await runWithOverrides(() async {
          await expectLater(
            shorebirdFlutter.installRevision(revision: revision),
            throwsA(isA<CacheCorruptedException>()),
          );
          return shorebirdTracer.events;
        });
        expect(
          events.map((e) => e['name']),
          contains('download download.shorebird.dev'),
        );
      });

      test('precaches untraced when no temp directory can be made', () async {
        await IOOverrides.runZoned(
          () => runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
          getSystemTempDirectory: _ReadOnlyDirectory.new,
        );
        verify(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: <String, String>{},
          ),
        ).called(1);
      });

      test('records the download spans precache writes', () async {
        when(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        ).thenAnswer((invocation) async {
          final environment =
              invocation.namedArguments[#environment] as Map<String, String>;
          BuildTracer()
            ..recordDownloadSpan(
              host: 'download.shorebird.dev',
              pid: 7,
              tid: 1,
              start: DateTime.fromMicrosecondsSinceEpoch(0),
              end: DateTime.fromMicrosecondsSinceEpoch(1000),
              status: 200,
            )
            ..writeToFile(
              File(environment[TraceEnvironment.downloadTraceFile]!),
            );
          return precacheProcessResult;
        });

        final events = await runWithOverrides(() async {
          await shorebirdFlutter.installRevision(revision: revision);
          return shorebirdTracer.events;
        });

        expect(
          events.map((e) => e['name']),
          contains('download download.shorebird.dev'),
        );
      });

      group('when the checkout completed but precache did not', () {
        setUp(createCheckout);

        test('precaches without re-cloning', () async {
          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          verifyNever(
            () => git.clone(
              url: any(named: 'url'),
              outputDirectory: any(named: 'outputDirectory'),
              args: any(named: 'args'),
            ),
          );
          verify(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: targetDirectory.path,
              environment: any(named: 'environment'),
            ),
          ).called(1);
          expect(precacheStamp.existsSync(), isTrue);
        });

        test(
          'migrates a detached checkout to stable and clears stale '
          'flutter.version.json before precaching',
          () async {
            final versionFile =
                File(
                    p.join(
                      targetDirectory.path,
                      'bin',
                      'cache',
                      'flutter.version.json',
                    ),
                  )
                  ..createSync(recursive: true)
                  ..writeAsStringSync('{"channel": "[user-branch]"}');
            when(
              () => git.currentBranch(directory: any(named: 'directory')),
            ).thenThrow(
              const ProcessException('git', ['symbolic-ref', 'HEAD'], '', 128),
            );

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            );

            verify(
              () => git.checkout(
                directory: targetDirectory.path,
                revision: revision,
                branch: ShorebirdFlutter.flutterBranchName,
              ),
            ).called(1);
            expect(versionFile.existsSync(), isFalse);
            verify(
              () => process.run(
                'flutter',
                any(that: contains('precache')),
                workingDirectory: targetDirectory.path,
                environment: any(named: 'environment'),
              ),
            ).called(1);
            expect(precacheStamp.existsSync(), isTrue);
          },
        );
      });

      test('clones and checks out away from the target directory', () async {
        late String cloneDirectory;
        when(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        ).thenAnswer((invocation) async {
          cloneDirectory =
              invocation.namedArguments[#outputDirectory] as String;
          Directory(cloneDirectory).createSync(recursive: true);
        });

        await runWithOverrides(
          () => shorebirdFlutter.installRevision(revision: revision),
        );

        // The target directory must never hold an in-progress checkout, so
        // that its existence is proof of a finished one.
        expect(cloneDirectory, isNot(targetDirectory.path));
        // The sweep finds strays by name alone, so the name the install
        // writes and the name the sweep matches are one contract.
        expect(p.basename(cloneDirectory), startsWith('$revision.'));
        expect(cloneDirectory, endsWith('.tmp'));
        verify(
          () => git.checkout(
            directory: cloneDirectory,
            revision: revision,
            branch: ShorebirdFlutter.flutterBranchName,
          ),
        ).called(1);
        expect(Directory(cloneDirectory).existsSync(), isFalse);
        expect(targetDirectory.existsSync(), isTrue);
        // A clean install has no cleanup to report; saying otherwise would
        // put a failure line in the log support asks users to attach.
        verifyNever(
          () => logger.detail(any(that: contains('Failed to remove'))),
        );
      });

      group('when an older version left an incomplete install', () {
        setUp(() {
          // Installed in place by a version that did not publish by rename,
          // so the directory exists without the launcher a checkout writes.
          targetDirectory.createSync(recursive: true);
        });

        test('says so and reinstalls that revision alone', () async {
          final otherInstall = Directory(
            p.join(flutterDirectory.parent.path, 'another-revision'),
          )..createSync(recursive: true);
          final leftover = File(p.join(targetDirectory.path, 'leftover'))
            ..createSync(recursive: true);

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          verify(
            () => logger.info(
              any(that: contains('is incompletely installed')),
            ),
          ).called(1);
          expect(leftover.existsSync(), isFalse);
          // Moved aside rather than deleted, under a name the sweep reclaims
          // once nothing can still be writing into it.
          final debris = targetDirectory.parent.listSync().where(
            (e) =>
                p.basename(e.path).startsWith('$revision.') &&
                e.path.endsWith('.tmp'),
          );
          expect(debris, hasLength(1));
          expect(
            File(p.join(debris.single.path, 'leftover')).existsSync(),
            isTrue,
          );
          // `shorebird cache clean` would have taken this with it.
          expect(otherInstall.existsSync(), isTrue);
          verify(
            () => git.clone(
              url: flutterGitUrl,
              outputDirectory: any(named: 'outputDirectory'),
              args: any(named: 'args'),
            ),
          ).called(1);
          expect(targetDirectory.existsSync(), isTrue);
        });

        test(
          'reports when the incomplete install cannot be moved aside',
          () async {
            // The rename is blocked by occupying the name it moves to, not by
            // locking the parent's mode bits. `chmod a-w` only stops a process
            // without CAP_DAC_OVERRIDE, so a mode-based version of this test
            // passes as an unprivileged CI user and fails as root -- in a
            // container, a devcontainer, or a root self-hosted runner.
            // Renaming onto a non-empty directory is ENOTEMPTY for every uid,
            // and reaches the same FileSystemException on the same line.
            //
            // The destination is _reclaimablePath(dir, tag: 'old'), which is
            // this pid and this instant, so a fixed clock is what makes it
            // nameable from out here.
            final now = DateTime.now();
            final asideDirectory = Directory(
              '${targetDirectory.path}.$pid.old'
              '.${now.millisecondsSinceEpoch}.tmp',
            )..createSync(recursive: true);
            File(p.join(asideDirectory.path, 'occupied')).createSync();

            await expectLater(
              withClock(
                Clock.fixed(now),
                () => runWithOverrides(
                  () => shorebirdFlutter.installRevision(revision: revision),
                ),
              ),
              throwsA(isA<CacheCorruptedException>()),
            );

            // Both callers discard the exception and exit 70, so the reason
            // has to reach the user from here or not at all, and the advice
            // has to name this one directory rather than the whole cache.
            verify(
              () => logger.err(
                any(
                  that: allOf(
                    contains('Could not move ${targetDirectory.path} aside'),
                    contains('Remove ${targetDirectory.path}'),
                    isNot(contains('shorebird cache clean')),
                  ),
                ),
              ),
            ).called(1);
          },
          testOn: 'linux || mac-os',
        );

        test('quarantines the debris from the moment it moves', () async {
          Directory debris() => targetDirectory.parent
              .listSync()
              .whereType<Directory>()
              .firstWhere(
                (e) =>
                    p.basename(e.path).startsWith('$revision.') &&
                    e.path.endsWith('.tmp'),
              );

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );
          final quarantined = debris().path;

          // The condemned directory can be arbitrarily old, and a rename does
          // not touch its mtime, so the sweep has to measure from the move
          // rather than from whenever the directory was last written.
          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );
          expect(Directory(quarantined).existsSync(), isTrue);

          await withClock(
            Clock.fixed(DateTime.now().add(const Duration(days: 2))),
            () => runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
          );
          expect(Directory(quarantined).existsSync(), isFalse);
        });

        test('carries on when a peer condemns it first', () async {
          // logger.info runs in the window between deciding the install is
          // unusable and moving it aside, which is where a peer's rename
          // lands. Losing that race is not a failure: the directory being
          // gone is the outcome this process wanted.
          when(() => logger.info(any())).thenAnswer((_) {
            targetDirectory.deleteSync(recursive: true);
          });

          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            completes,
          );

          verifyNever(() => logger.err(any()));
          expect(targetDirectory.existsSync(), isTrue);
        });

        test('reads the version before moving the install aside', () async {
          // getVersionForRevision runs git in the ACTIVE revision's checkout,
          // which is the directory being condemned when the revision being
          // installed is the active one.
          final activeDirectory = Directory(
            p.join(flutterDirectory.parent.path, flutterRevision),
          )..createSync(recursive: true);
          when(
            () => git.forEachRef(
              directory: any(named: 'directory'),
              contains: any(named: 'contains'),
              format: any(named: 'format'),
              pattern: any(named: 'pattern'),
            ),
          ).thenAnswer((invocation) async {
            final directory = invocation.namedArguments[#directory] as String;
            if (!Directory(directory).existsSync()) {
              throw const ProcessException(
                'git',
                ['for-each-ref'],
                'no such path',
              );
            }
            return 'origin/flutter_release/3.10.6';
          });

          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: flutterRevision),
            ),
            completes,
          );

          expect(activeDirectory.existsSync(), isTrue);
        });

        test(
          'keeps a Windows install whose launcher is flutter.bat',
          () async {
            platform = platform.copyWith(
              operatingSystem: NativePlatform.windows,
            );
            File(
              p.join(targetDirectory.path, 'bin', 'flutter.bat'),
            ).createSync(recursive: true);

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            );

            verifyNever(
              () => logger.info(
                any(that: contains('is incompletely installed')),
              ),
            );
            verifyNever(
              () => git.clone(
                url: any(named: 'url'),
                outputDirectory: any(named: 'outputDirectory'),
                args: any(named: 'args'),
              ),
            );
          },
        );
      });

      group('when an earlier install was killed before publishing', () {
        late Directory strandedStaging;

        /// The name an install running [age] ago would have written. The age
        /// lives in the name, never in the directory's mtime.
        Directory stray(String path, Duration age) => Directory(
          '$path.9999.${DateTime.now().subtract(age).millisecondsSinceEpoch}'
          '.tmp',
        );

        setUp(() {
          strandedStaging = stray(targetDirectory.path, const Duration(days: 2))
            ..createSync(recursive: true);
        });

        test('reclaims the stranded staging directory', () async {
          // The sweep runs over every sibling of the target, so the name is
          // all that keeps it off other installs.
          final otherInstall = Directory(
            p.join(flutterDirectory.parent.path, 'another-revision'),
          )..createSync(recursive: true);
          final notStaging = Directory('${targetDirectory.path}.sibling')
            ..createSync(recursive: true);
          // Suffixed like a staging directory but carrying no timestamp the
          // install wrote, so its age is unknown and it is not safe to remove.
          final unstamped = Directory('${targetDirectory.path}.mystery.tmp')
            ..createSync(recursive: true);
          // Another revision's staging directory. Each install reclaims only
          // its own strays, so this one belongs to a different revision.
          final otherStaging = stray(
            p.join(flutterDirectory.parent.path, 'another-revision'),
            const Duration(days: 2),
          )..createSync(recursive: true);

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          );

          expect(strandedStaging.existsSync(), isFalse);
          expect(otherInstall.existsSync(), isTrue);
          expect(notStaging.existsSync(), isTrue);
          expect(unstamped.existsSync(), isTrue);
          expect(otherStaging.existsSync(), isTrue);
          expect(targetDirectory.existsSync(), isTrue);
        });

        test(
          "leaves a concurrent install's staging directory alone",
          () async {
            final live = stray(targetDirectory.path, const Duration(minutes: 5))
              ..createSync(recursive: true);

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            );

            expect(live.existsSync(), isTrue);
          },
        );

        test(
          'reclaims it even when the revision is already installed',
          () async {
            createCheckout();
            precacheStamp.createSync();

            // Nothing clones this revision again, so an install that returns
            // early is the only thing left that can reclaim the stray.
            await runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            );

            expect(strandedStaging.existsSync(), isFalse);
            verifyNever(
              () => git.clone(
                url: any(named: 'url'),
                outputDirectory: any(named: 'outputDirectory'),
                args: any(named: 'args'),
              ),
            );
          },
        );
      });

      group('when nothing has been installed yet', () {
        setUp(() {
          // No cache directory at all, so there are no siblings to sweep.
          when(() => shorebirdEnv.flutterDirectory).thenReturn(
            Directory(p.join(shorebirdRoot.path, 'missing', flutterRevision)),
          );
          targetDirectory = Directory(
            p.join(shorebirdRoot.path, 'missing', revision),
          );
        });

        test('installs without tripping over the absent directory', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            completes,
          );

          expect(targetDirectory.existsSync(), isTrue);
        });
      });

      group('when the precache stamp cannot be written', () {
        setUp(() {
          createCheckout();
          // Occupying the stamp path with a directory makes createSync throw.
          Directory(
            p.join(targetDirectory.path, ShorebirdFlutter.precacheStampName),
          ).createSync(recursive: true);
        });

        test('fails loudly instead of exiting silently', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            throwsA(isA<CacheCorruptedException>()),
          );

          verify(
            () => progress.fail('Failed to precache Flutter 3.10.6'),
          ).called(1);
          verify(() => logger.err(any())).called(1);
        });
      });

      group('when the install is interrupted', () {
        setUp(() {
          when(
            () => git.checkout(
              directory: any(named: 'directory'),
              revision: any(named: 'revision'),
              branch: any(named: 'branch'),
            ),
          ).thenThrow(Exception('interrupted'));
        });

        test('leaves no target directory and no staging directory', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            throwsException,
          );

          expect(targetDirectory.existsSync(), isFalse);
          expect(
            targetDirectory.parent.listSync().where(
              (e) => p.basename(e.path).startsWith(revision),
            ),
            isEmpty,
          );
        });
      });

      group('when another process publishes the revision first', () {
        setUp(() {
          when(
            () => git.checkout(
              directory: any(named: 'directory'),
              revision: any(named: 'revision'),
              branch: any(named: 'branch'),
            ),
          ).thenAnswer((_) async {
            // Publishing makes this process's rename onto it fail. The peer
            // publishes a finished checkout, launcher and all, which is what
            // separates it from a directory being written in place.
            createCheckout();
            File(
              p.join(targetDirectory.path, 'already-here'),
            ).createSync(recursive: true);
          });
        });

        test('adopts the published checkout instead of failing', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            completes,
          );

          verifyNever(() => progress.fail(any()));
          expect(
            File(p.join(targetDirectory.path, 'already-here')).existsSync(),
            isTrue,
          );
          verify(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: targetDirectory.path,
              environment: any(named: 'environment'),
            ),
          ).called(1);
        });
      });

      group('when another process is cloning into the target in place', () {
        setUp(() {
          when(
            () => git.checkout(
              directory: any(named: 'directory'),
              revision: any(named: 'revision'),
              branch: any(named: 'branch'),
            ),
          ).thenAnswer((_) async {
            // The shell bootstrap clones into this path with --no-checkout,
            // so the directory exists and blocks the rename long before a
            // launcher is written to it.
            File(
              p.join(targetDirectory.path, '.git', 'config'),
            ).createSync(recursive: true);
          });
        });

        test('fails instead of adopting the half-written checkout', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            throwsA(isA<FileSystemException>()),
          );

          // Adopting it would precache into a directory with no Flutter in
          // it and then stamp it, so every later run would return early on a
          // broken install.
          verifyNever(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: any(named: 'workingDirectory'),
              environment: any(named: 'environment'),
            ),
          );
          expect(precacheStamp.existsSync(), isFalse);
        });
      });

      test('throws exception if unable to clone', () async {
        final exception = Exception('oops');
        when(
          () => git.clone(
            url: any(named: 'url'),
            outputDirectory: any(named: 'outputDirectory'),
            args: any(named: 'args'),
          ),
        ).thenThrow(exception);

        await expectLater(
          runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
          throwsA(exception),
        );

        verify(
          () => git.clone(
            url: flutterGitUrl,
            outputDirectory: any(named: 'outputDirectory'),
            args: [
              '--filter=tree:0',
              '--no-checkout',
              '--config',
              'core.longpaths=true',
            ],
          ),
        ).called(1);
        verifyNever(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        );
      });

      test('throws exception if unable to checkout revision', () async {
        final exception = Exception('oops');
        when(
          () => git.checkout(
            directory: any(named: 'directory'),
            revision: any(named: 'revision'),
            branch: any(named: 'branch'),
          ),
        ).thenThrow(exception);

        await expectLater(
          runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
          throwsA(exception),
        );
        verify(
          () => git.clone(
            url: flutterGitUrl,
            outputDirectory: any(named: 'outputDirectory'),
            args: [
              '--filter=tree:0',
              '--no-checkout',
              '--config',
              'core.longpaths=true',
            ],
          ),
        ).called(1);
        verify(
          () => git.checkout(
            directory: any(named: 'directory'),
            revision: revision,
            branch: ShorebirdFlutter.flutterBranchName,
          ),
        ).called(1);
        verify(
          () => logger.progress('Installing Flutter 3.10.6 (test-revis)'),
        ).called(1);
        verify(
          () => progress.fail('Failed to install Flutter 3.10.6 (test-revis)'),
        ).called(1);
      });

      test('names the revision alone when it maps to no version', () async {
        when(
          () => git.forEachRef(
            directory: any(named: 'directory'),
            contains: any(named: 'contains'),
            format: any(named: 'format'),
            pattern: any(named: 'pattern'),
          ),
        ).thenAnswer((_) async => '');
        final exception = Exception('oops');
        when(
          () => git.checkout(
            directory: any(named: 'directory'),
            revision: any(named: 'revision'),
            branch: any(named: 'branch'),
          ),
        ).thenThrow(exception);

        await expectLater(
          runWithOverrides(
            () => shorebirdFlutter.installRevision(revision: revision),
          ),
          throwsA(exception),
        );
        verify(
          () => logger.progress('Installing Flutter revision test-revis'),
        ).called(1);
        verify(
          () => progress.fail('Failed to install Flutter revision test-revis'),
        ).called(1);
      });

      group('when precache throws', () {
        setUp(() {
          when(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: any(named: 'workingDirectory'),
              environment: any(named: 'environment'),
            ),
          ).thenThrow(Exception('oh no!'));
        });

        test('reports the reason and says to retry, not to wipe', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            throwsA(
              isA<CacheCorruptedException>().having(
                (e) => e.toString(),
                'toString',
                allOf(
                  contains('oh no!'),
                  contains('Run this command again'),
                  isNot(contains('shorebird cache clean')),
                ),
              ),
            ),
          );
          verify(
            () => progress.fail('Failed to precache Flutter 3.10.6'),
          ).called(1);
          // Both callers discard the exception, so the reason only reaches
          // the user if it is logged here.
          verify(() => logger.err(any(that: contains('oh no!')))).called(1);
          // No stamp, so the next run retries precache.
          expect(precacheStamp.existsSync(), isFalse);
        });
      });

      group('when precache exits with a non-zero code', () {
        setUp(() {
          when(() => precacheProcessResult.exitCode).thenReturn(1);
          when(() => precacheProcessResult.stderr).thenReturn('boom');
        });

        test('reports the stderr and says to retry, not to wipe', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            throwsA(
              isA<CacheCorruptedException>().having(
                (e) => e.toString(),
                'toString',
                allOf(
                  contains('boom'),
                  contains('Run this command again'),
                  isNot(contains('shorebird cache clean')),
                ),
              ),
            ),
          );
          verify(
            () => progress.fail('Failed to precache Flutter 3.10.6'),
          ).called(1);
          verify(() => logger.err(any(that: contains('boom')))).called(1);
          // No stamp, so the next run retries precache.
          expect(precacheStamp.existsSync(), isFalse);
        });
      });

      test('precaches the target revision, not the active revision', () async {
        ShorebirdEnv? envDuringPrecache;
        when(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        ).thenAnswer((_) async {
          envDuringPrecache = read(shorebirdEnvRef);
          return precacheProcessResult;
        });

        await runWithOverrides(
          () => shorebirdFlutter.installRevision(revision: revision),
        );

        // The vended `flutter` binary is resolved from the ambient revision,
        // so precache only warms [revision] if the scope says so.
        expect(envDuringPrecache, same(targetShorebirdEnv));
        expect(envDuringPrecache!.flutterRevision, revision);
        expect(shorebirdEnv.flutterRevision, isNot(revision));
      });

      group('when clone and checkout succeed', () {
        test('completes successfully', () async {
          await expectLater(
            runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            ),
            completes,
          );
          verify(
            () => process.run(
              'flutter',
              [
                'precache',
                ...runWithOverrides(
                  () => shorebirdFlutter.precacheArgs(FlutterArtifacts.forHost),
                ),
              ],
              workingDirectory: p.join(flutterDirectory.parent.path, revision),
              environment: any(named: 'environment'),
            ),
          ).called(1);
          verify(
            () => logger.progress('Installing Flutter 3.10.6 (test-revis)'),
          ).called(1);
          // Once for the installation and once for the precache.
          verify(progress.complete).called(2);
          expect(precacheStamp.existsSync(), isTrue);
        });
      });

      group('with per-platform artifacts', () {
        late Directory projectRoot;
        late ShorebirdProcessResult pubGetResult;
        ShorebirdEnv? envDuringPubGet;

        /// The `flutter precache` arguments of every precache run.
        List<List<String>> precacheRuns() => verify(
          () => process.run(
            'flutter',
            captureAny(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        ).captured.cast<List<String>>();

        void verifyNoPrecache() => verifyNever(
          () => process.run(
            'flutter',
            any(that: contains('precache')),
            workingDirectory: any(named: 'workingDirectory'),
            environment: any(named: 'environment'),
          ),
        );

        void verifyNoPubGet() => verifyNever(
          () => process.run('flutter', [
            'pub',
            'get',
          ], workingDirectory: any(named: 'workingDirectory')),
        );

        void writeStamp(String contents) {
          createCheckout();
          precacheStamp.writeAsStringSync(contents);
        }

        /// Writes the package config pub get leaves in [directory], listing
        /// [packages] (name to directory).
        void writePackageConfig(
          Map<String, Directory> packages, {
          Directory? directory,
        }) {
          File(
              p.join(
                (directory ?? projectRoot).path,
                '.dart_tool',
                'package_config.json',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'configVersion': 2,
                'packages': [
                  for (final MapEntry(:key, :value) in packages.entries)
                    {'name': key, 'rootUri': value.uri.toString()},
                ],
              }),
            );
        }

        /// A package directory, with an Android Gradle file that references
        /// `flutter.jar` if [legacy].
        Directory createPackage(String name, {bool legacy = false}) {
          final package = Directory(p.join(projectRoot.path, 'packages', name))
            ..createSync(recursive: true);
          File(p.join(package.path, 'android', 'build.gradle'))
            ..createSync(recursive: true)
            ..writeAsStringSync(
              legacy
                  ? r"compileOnly files('$flutterRoot/bin/cache/artifacts/engine/android-arm/flutter.jar')"
                  : "implementation 'io.flutter:flutter_embedding_release'",
            );
          return package;
        }

        Future<void> installForBuild(ReleaseType releaseType) =>
            runWithOverrides(
              () => shorebirdFlutter.installRevisionForBuild(
                revision: revision,
                releaseType: releaseType,
              ),
            );

        setUp(() {
          envDuringPubGet = null;
          projectRoot = Directory(
            p.join(Directory.systemTemp.createTempSync().path, 'app'),
          )..createSync();
          pubGetResult = MockShorebirdProcessResult();
          when(() => pubGetResult.exitCode).thenReturn(ExitCode.success.code);
          when(() => pubGetResult.stderr).thenReturn('');
          when(
            () => shorebirdEnv.getShorebirdProjectRoot(),
          ).thenReturn(projectRoot);
          when(
            () => process.run(
              'flutter',
              ['pub', 'get'],
              workingDirectory: any(named: 'workingDirectory'),
            ),
          ).thenAnswer((_) async {
            envDuringPubGet = read(shorebirdEnvRef);
            writePackageConfig({'plain': createPackage('plain')});
            return pubGetResult;
          });
        });

        test('records what it fetched in the stamp', () async {
          await runWithOverrides(
            () => shorebirdFlutter.installRevision(
              revision: revision,
              artifacts: {FlutterArtifacts.android},
            ),
          );

          expect(precacheRuns(), [
            ['precache', '--universal'],
          ]);
          expect(precacheStamp.readAsLinesSync(), ['android', 'universal']);
          // Published by rename, so nothing is left beside it.
          expect(
            targetDirectory.listSync().map((e) => p.basename(e.path)),
            isNot(contains(endsWith('.tmp'))),
          );
        });

        test('keeps what a concurrent install recorded meanwhile', () async {
          when(
            () => process.run(
              'flutter',
              any(that: contains('precache')),
              workingDirectory: any(named: 'workingDirectory'),
              environment: any(named: 'environment'),
            ),
          ).thenAnswer((_) async {
            precacheStamp.writeAsStringSync('ios\nuniversal\n');
            return precacheProcessResult;
          });

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(
              revision: revision,
              artifacts: {FlutterArtifacts.android},
            ),
          );

          expect(precacheStamp.readAsLinesSync(), [
            'android',
            'ios',
            'universal',
          ]);
        });

        test('never fetches iOS off macOS', () async {
          await runWithOverrides(
            () => shorebirdFlutter.installRevision(
              revision: revision,
              artifacts: {FlutterArtifacts.ios},
            ),
          );

          expect(precacheRuns(), [
            ['precache', '--universal'],
          ]);
          expect(precacheStamp.readAsLinesSync(), ['universal']);
        });

        test('takes an empty stamp from an older CLI as the Android '
            'artifacts it fetched', () async {
          writeStamp('');

          await runWithOverrides(
            () => shorebirdFlutter.installRevision(
              revision: revision,
              artifacts: {FlutterArtifacts.androidLegacyFlutterJar},
            ),
          );

          verifyNoPrecache();
        });

        group('on macOS', () {
          setUp(() {
            platform = platform.copyWith(
              operatingSystem: NativePlatform.macOS,
            );
          });

          test('an iOS build after an Android one still fetches iOS, '
              'without cloning again', () async {
            writeStamp('android\nuniversal\n');

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(
                revision: revision,
                artifacts: {FlutterArtifacts.ios},
              ),
            );

            expect(precacheRuns(), [
              ['precache', '--universal', '--ios'],
            ]);
            verifyNever(
              () => git.clone(
                url: any(named: 'url'),
                outputDirectory: any(named: 'outputDirectory'),
                args: any(named: 'args'),
              ),
            );
            expect(precacheStamp.readAsLinesSync(), [
              'android',
              'ios',
              'universal',
            ]);
          });

          test('does nothing when the stamp already records it', () async {
            writeStamp('android\nios\nuniversal\n');

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(revision: revision),
            );

            verifyNoPrecache();
          });

          test('takes an empty stamp from an older CLI as everything it '
              'fetched', () async {
            writeStamp('');

            await runWithOverrides(
              () => shorebirdFlutter.installRevision(
                revision: revision,
                artifacts: {
                  FlutterArtifacts.androidLegacyFlutterJar,
                  FlutterArtifacts.ios,
                },
              ),
            );

            verifyNoPrecache();
          });
        });

        group('installRevisionForBuild', () {
          test('runs pub get with this Flutter when nothing is resolved yet, '
              'and fetches no internal Android artifacts', () async {
            await installForBuild(ReleaseType.android);

            expect(precacheRuns(), [
              ['precache', '--universal'],
            ]);
            verify(
              () => process.run('flutter', [
                'pub',
                'get',
              ], workingDirectory: projectRoot.path),
            ).called(1);
            verify(
              () => logger.progress(any(that: contains('flutter pub get'))),
            ).called(1);
            expect(envDuringPubGet, same(targetShorebirdEnv));
            expect(envDuringPubGet!.flutterRevision, revision);
          });

          test('skips pub get for an app with no plugins', () async {
            // Flutter deletes .flutter-plugins-dependencies then.
            writePackageConfig({});

            await installForBuild(ReleaseType.android);

            verifyNoPubGet();
            expect(precacheRuns(), [
              ['precache', '--universal'],
            ]);
          });

          test('finds the package config of a pub workspace', () async {
            writePackageConfig({}, directory: projectRoot.parent);

            await installForBuild(ReleaseType.android);

            verifyNoPubGet();
          });

          test('runs pub get when a resolved package is missing', () async {
            writePackageConfig({
              'gone': Directory(p.join(projectRoot.path, 'gone')),
            });

            await installForBuild(ReleaseType.android);

            verify(
              () => process.run('flutter', [
                'pub',
                'get',
              ], workingDirectory: projectRoot.path),
            ).called(1);
          });

          test('fetches them for an app with a package that references '
              'flutter.jar', () async {
            writePackageConfig({
              'plain': createPackage('plain'),
              'legacy_plugin': createPackage('legacy_plugin', legacy: true),
            });

            await installForBuild(ReleaseType.android);

            expect(precacheRuns(), [
              ['precache', '--universal'],
              ['precache', '--universal', '--android'],
            ]);
            verify(
              () => logger.info(
                "legacy_plugin references flutter.jar, so Flutter's internal "
                'Android artifacts are downloaded too.',
              ),
            ).called(1);
            verifyNoPubGet();
            expect(precacheStamp.readAsLinesSync(), [
              'android',
              'androidLegacyFlutterJar',
              'universal',
            ]);
          });

          test('does not look at packages once they are fetched', () async {
            writeStamp('android\nandroidLegacyFlutterJar\nuniversal\n');

            await installForBuild(ReleaseType.android);

            verifyNoPrecache();
            verifyNoPubGet();
          });

          test('does not look at packages for an iOS build', () async {
            await installForBuild(ReleaseType.ios);

            expect(precacheRuns(), [
              ['precache', '--universal'],
            ]);
            verifyNoPubGet();
          });

          test('goes on to the build when pub get throws', () async {
            when(
              () => process.run(
                'flutter',
                ['pub', 'get'],
                workingDirectory: any(named: 'workingDirectory'),
              ),
            ).thenThrow(const ProcessException('flutter', ['pub', 'get']));

            await expectLater(installForBuild(ReleaseType.android), completes);
            verify(() => progress.fail('flutter pub get failed')).called(1);
          });

          test('goes on to the build when pub get fails', () async {
            when(() => pubGetResult.exitCode).thenReturn(1);
            when(
              () => process.run(
                'flutter',
                ['pub', 'get'],
                workingDirectory: any(named: 'workingDirectory'),
              ),
            ).thenAnswer((_) async => pubGetResult);

            await expectLater(installForBuild(ReleaseType.android), completes);
            verify(() => progress.fail('flutter pub get failed')).called(1);
            expect(precacheRuns(), [
              ['precache', '--universal'],
            ]);
          });
        });

        group('ensureLegacyFlutterJarArtifacts', () {
          test('without runPubGet, skips the check when nothing is '
              'resolved', () async {
            writeStamp('android\nuniversal\n');

            await runWithOverrides(
              () => shorebirdFlutter.ensureLegacyFlutterJarArtifacts(
                revision: revision,
                runPubGet: false,
              ),
            );

            verifyNoPubGet();
            verifyNoPrecache();
          });

          test('does nothing outside a project', () async {
            when(() => shorebirdEnv.getShorebirdProjectRoot()).thenReturn(null);

            await runWithOverrides(
              () => shorebirdFlutter.ensureLegacyFlutterJarArtifacts(
                revision: revision,
              ),
            );

            verifyNoPubGet();
            verifyNoPrecache();
          });
        });
      });
    });

    group('formatVersion', () {
      test('returns the correct formatted value', () {
        expect(
          runWithOverrides(
            () => shorebirdFlutter.formatVersion(
              version: '3.10.6',
              revision: '771d07b2cf97cf107bae6eeedcf41bdc9db772fa',
            ),
          ),
          equals('3.10.6 (771d07b2cf)'),
        );
      });

      group('when version is null', () {
        test('returns the revision alone', () {
          expect(
            runWithOverrides(
              () => shorebirdFlutter.formatVersion(
                version: null,
                revision: '771d07b2cf97cf107bae6eeedcf41bdc9db772fa',
              ),
            ),
            equals('revision 771d07b2cf'),
          );
        });
      });
    });

    group('pruneUnusedRevisions', () {
      const pinned = '1111111111111111111111111111111111111111';
      const running = '2222222222222222222222222222222222222222';
      const stale = '3333333333333333333333333333333333333333';
      const recent = '4444444444444444444444444444444444444444';
      final now = DateTime(2026, 10, 9);
      late Directory flutterCache;

      Directory install(String revision, {DateTime? lastUsed}) {
        final directory = Directory(p.join(flutterCache.path, revision))
          ..createSync(recursive: true);
        if (lastUsed != null) {
          File(p.join(directory.path, lastUsedStampName))
            ..createSync()
            ..setLastModifiedSync(lastUsed);
        }
        return directory;
      }

      DateTime lastUsedOf(String revision) => File(
        p.join(flutterCache.path, revision, lastUsedStampName),
      ).lastModifiedSync();

      List<String> prune({DateTime? at}) => withClock(
        Clock.fixed(at ?? now),
        () => runWithOverrides(shorebirdFlutter.pruneUnusedRevisions),
      );

      setUp(() {
        flutterCache = flutterDirectory.parent;
        when(() => shorebirdEnv.flutterRevision).thenReturn(pinned);
        platform = platform.copyWith(
          resolvedExecutable: p.join(
            flutterCache.path,
            running,
            'bin',
            'cache',
            'dart-sdk',
            'bin',
            'dart',
          ),
        );
      });

      test('removes revisions unused for longer than the max age', () {
        final staleDirectory = install(
          stale,
          lastUsed: now.subtract(const Duration(days: 31)),
        );
        final recentDirectory = install(
          recent,
          lastUsed: now.subtract(const Duration(days: 29)),
        );

        expect(prune(), equals([stale]));
        expect(staleDirectory.existsSync(), isFalse);
        expect(recentDirectory.existsSync(), isTrue);
        expect(
          flutterCache.listSync().map((e) => p.basename(e.path)),
          isNot(contains(endsWith('.tmp'))),
        );
      });

      test("falls back to the directory's mtime without a marker", () {
        final directory = install(stale);
        final installed = directory.statSync().modified;

        expect(prune(at: installed.add(const Duration(days: 29))), isEmpty);
        expect(directory.existsSync(), isTrue);

        expect(
          prune(at: installed.add(const Duration(days: 31))),
          equals([stale]),
        );
        expect(directory.existsSync(), isFalse);
      });

      test('keeps the pinned revision and records its use', () {
        final directory = install(
          pinned,
          lastUsed: now.subtract(const Duration(days: 365)),
        );

        expect(prune(), isEmpty);
        expect(directory.existsSync(), isTrue);
        expect(lastUsedOf(pinned), equals(now));
      });

      test('keeps the revision running this process and records its use', () {
        final directory = install(
          running,
          lastUsed: now.subtract(const Duration(days: 365)),
        );

        expect(prune(), isEmpty);
        expect(directory.existsSync(), isTrue);
        expect(lastUsedOf(running), equals(now));
      });

      test('recognizes the running revision through a symlinked root', () {
        final realCache = Directory.systemTemp.createTempSync();
        final linkedCache = Link(
          p.join(Directory.systemTemp.createTempSync().path, 'linked'),
        )..createSync(realCache.path);
        flutterCache = Directory(linkedCache.path);
        when(
          () => shorebirdEnv.flutterDirectory,
        ).thenReturn(Directory(p.join(linkedCache.path, 'flutter')));
        platform = platform.copyWith(
          resolvedExecutable: p.join(
            realCache.resolveSymbolicLinksSync(),
            running,
            'bin',
            'cache',
            'dart-sdk',
            'bin',
            'dart',
          ),
        );
        final directory = install(
          running,
          lastUsed: now.subtract(const Duration(days: 365)),
        );

        expect(prune(), isEmpty);
        expect(directory.existsSync(), isTrue);
      });

      test('protects only the pin when running from outside the cache', () {
        platform = platform.copyWith(resolvedExecutable: '/usr/bin/dart');
        install(running, lastUsed: now.subtract(const Duration(days: 31)));

        expect(prune(), equals([running]));
      });

      test('keeps going when a use cannot be recorded', () {
        // A directory where the marker file belongs makes recording fail.
        Directory(
          p.join(flutterCache.path, pinned, lastUsedStampName),
        ).createSync(recursive: true);
        install(stale, lastUsed: now.subtract(const Duration(days: 31)));

        expect(prune(), equals([stale]));
        verify(
          () => logger.detail(any(that: contains('Failed to record use'))),
        ).called(1);
      });

      test('skips a revision it cannot move aside', () {
        final directory = install(
          stale,
          lastUsed: now.subtract(const Duration(days: 31)),
        );
        // The clock is fixed, so the move's destination is predictable.
        // Occupying it makes the rename fail.
        File(
          p.join(
            '${directory.path}.$pid.unused.${now.millisecondsSinceEpoch}.tmp',
            'occupied',
          ),
        ).createSync(recursive: true);

        expect(prune(), isEmpty);
        expect(directory.existsSync(), isTrue);
        verify(
          () => logger.detail(any(that: contains('Failed to move aside'))),
        ).called(1);
      });

      test('leaves directories that are not revisions alone', () {
        final other = Directory(p.join(flutterCache.path, 'not-a-revision'))
          ..createSync(recursive: true);

        expect(prune(at: now.add(const Duration(days: 365))), isEmpty);
        expect(other.existsSync(), isTrue);
      });

      test('reclaims directories a failed removal left behind', () {
        final leftover = Directory(
          p.join(
            flutterCache.path,
            '$stale.9999.unused.'
            '${now.subtract(const Duration(days: 2)).millisecondsSinceEpoch}'
            '.tmp',
          ),
        )..createSync(recursive: true);
        final inProgress = Directory(
          p.join(
            flutterCache.path,
            '$recent.9999.${now.millisecondsSinceEpoch}.tmp',
          ),
        )..createSync(recursive: true);

        prune();

        expect(leftover.existsSync(), isFalse);
        expect(inProgress.existsSync(), isTrue);
      });

      test('does nothing when no Flutter has been installed', () {
        when(() => shorebirdEnv.flutterDirectory).thenReturn(
          Directory(p.join(shorebirdRoot.path, 'missing', 'flutter')),
        );

        expect(prune(), isEmpty);
      });
    });
  });
}

/// A temp directory in which nothing can be created.
class _ReadOnlyDirectory extends Fake implements Directory {
  @override
  Directory createTempSync([String? prefix]) =>
      throw const FileSystemException('read-only file system');
}

// cspell:words libinfo networkd FFFD
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:archive/archive_io.dart';
import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/abi.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/commands.dart';
import 'package:shorebird_cli/src/config/shorebird_yaml.dart';
import 'package:shorebird_cli/src/deployment_track.dart';
import 'package:shorebird_cli/src/executables/devicectl/apple_device.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

/// The exit code of a mock process that exits after its output is delivered.
///
/// Dart doesn't guarantee that order for a real process, and preview doesn't
/// wait for the output: a child the app left running can hold the pipe open.
Future<int> exitAfterOutput() =>
    Future.delayed(Duration.zero, () => ExitCode.success.code);

void main() {
  useTempWorkingDirectory();
  group(PreviewCommand, () {
    const appId = 'test-app-id';
    const appDisplayName = 'Test App';
    const releaseVersion = '1.2.3';
    const track = DeploymentTrack.stable;
    const releaseId = 42;
    const androidArtifactId = 21;
    const iosArtifactId = 12;
    const macosArtifactId = 13;

    late AppMetadata app;
    late AppleDevice appleDevice;
    late ArgResults argResults;
    late ArtifactManager artifactManager;
    late Auth auth;
    late Cache cache;
    late CodePushClientWrapper codePushClientWrapper;
    late ShorebirdLogger logger;
    late Directory previewDirectory;
    late TestNativePlatform platform;
    late Progress progress;
    late Release release;
    late ReleaseArtifact releaseArtifact;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late PreviewCommand command;

    String iosRunnerPath() {
      final platformName = ReleasePlatform.ios.name;
      return p.join(
        previewDirectory.path,
        '${platformName}_${releaseVersion}_$iosArtifactId.app',
      );
    }

    String macosAppPath() {
      final platformName = ReleasePlatform.macos.name;
      return p.join(
        previewDirectory.path,
        '${platformName}_${releaseVersion}_$macosArtifactId.app',
      );
    }

    String aabPath() {
      final platformName = ReleasePlatform.android.name;
      return p.join(
        previewDirectory.path,
        '${platformName}_${releaseVersion}_$androidArtifactId.aab',
      );
    }

    String apksPath() {
      final platformName = ReleasePlatform.android.name;
      return p.join(
        previewDirectory.path,
        '${platformName}_${releaseVersion}_$androidArtifactId.apks',
      );
    }

    File setupIOSShorebirdYaml() =>
        File(
            p.join(
              iosRunnerPath(),
              'Frameworks',
              'App.framework',
              'flutter_assets',
              'shorebird.yaml',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('app_id: $appId', flush: true);

    Future<void> setupAndroidShorebirdYaml(Invocation invocation) async {
      File(
          p.join(
            (invocation.namedArguments[#outputDirectory] as Directory).path,
            'base',
            'assets',
            'flutter_assets',
            'shorebird.yaml',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('app_id: $appId', flush: true);
    }

    Future<File> createAabFile({required String? channel}) async {
      final tempDir = Directory.systemTemp.createTempSync();
      final aabDirectory = Directory(p.join(tempDir.path, 'app-release'))
        ..createSync(recursive: true);
      final yamlContents = [
        'app_id: $appId\n',
        if (channel != null) 'channel: $channel\n',
      ].join();
      File(
          p.join(
            aabDirectory.path,
            'base',
            'assets',
            'flutter_assets',
            'shorebird.yaml',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync(yamlContents);

      // Include AndroidManifest.xml to match real AAB structure.
      File(
          p.join(
            aabDirectory.path,
            'base',
            'manifest',
            'AndroidManifest.xml',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('<manifest />');

      await ZipFileEncoder().zipDirectory(aabDirectory, filename: aabPath());

      return File(aabPath());
    }

    Future<File> shorebirdYamlFileFromAab(File aab) async {
      final tempDir = Directory.systemTemp.createTempSync();
      final aabDirectory = Directory(p.join(tempDir.path, 'app-release'))
        ..createSync(recursive: true);

      await artifactManager.extractZip(
        zipFile: aab,
        outputDirectory: aabDirectory,
      );
      return File(
        p.join(
          aabDirectory.path,
          'base',
          'assets',
          'flutter_assets',
          'shorebird.yaml',
        ),
      );
    }

    R runWithOverrides<R>(R Function() body) {
      return HttpOverrides.runZoned(
        () => runScoped(
          body,
          values: {
            artifactManagerRef.overrideWith(() => artifactManager),
            authRef.overrideWith(() => auth),
            cacheRef.overrideWith(() => cache),
            codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
            httpClientRef.overrideWith(() => httpClient),
            isJsonModeRef.overrideWith(() => false),
            loggerRef.overrideWith(() => logger),
            platformRef.overrideWith(() => platform),
            shorebirdEnvRef.overrideWith(() => shorebirdEnv),
            shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          },
        ),
      );
    }

    setUpAll(() {
      registerFallbackValue(
        const AppleDevice(
          deviceProperties: DeviceProperties(name: 'iPhone 12'),
          hardwareProperties: HardwareProperties(
            platform: 'iOS',
            udid: '12345678-1234567890ABCDEF',
          ),
          connectionProperties: ConnectionProperties(
            transportType: 'wired',
            tunnelState: 'disconnected',
          ),
        ),
      );
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(MockHttpClient());
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(StreamController<List<int>>());
      registerFallbackValue(Uri());
    });

    setUp(() {
      app = MockAppMetadata();
      appleDevice = MockAppleDevice();
      argResults = MockArgResults();
      artifactManager = MockArtifactManager();
      auth = MockAuth();
      cache = MockCache();
      codePushClientWrapper = MockCodePushClientWrapper();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform(
        operatingSystem: unsupportedOperatingSystem,
      );
      previewDirectory = Directory.systemTemp.createTempSync();
      progress = MockProgress();
      release = MockRelease();
      releaseArtifact = MockReleaseArtifact();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();
      command = PreviewCommand()
        ..testArgResults = argResults
        ..testRunner = usageRunner();

      when(() => argResults.wasParsed('app-id')).thenReturn(true);
      when(() => argResults['app-id']).thenReturn(appId);
      when(() => argResults['release-version']).thenReturn(releaseVersion);
      when(() => argResults['staging']).thenReturn(false);
      when(
        () => argResults['track'],
      ).thenReturn(DeploymentTrack.stable.channel);
      when(() => argResults.wasParsed(any())).thenReturn(true);
      when(() => argResults.wasParsed('staging')).thenReturn(false);
      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => cache.getPreviewDirectory(any())).thenReturn(previewDirectory);
      when(
        () => codePushClientWrapper.getApps(),
      ).thenAnswer((_) async => [app]);
      when(
        () => codePushClientWrapper.getReleases(
          appId: any(named: 'appId'),
          sideloadableOnly: any(named: 'sideloadableOnly'),
        ),
      ).thenAnswer((_) async => [release]);
      when(
        () => codePushClientWrapper.getReleaseArtifact(
          appId: any(named: 'appId'),
          releaseId: any(named: 'releaseId'),
          arch: any(named: 'arch'),
          platform: any(named: 'platform'),
        ),
      ).thenAnswer((_) async => releaseArtifact);
      when(() => app.appId).thenReturn(appId);
      when(() => app.displayName).thenReturn(appDisplayName);
      when(() => release.id).thenReturn(releaseId);
      when(() => release.version).thenReturn(releaseVersion);
      when(() => release.createdAt).thenReturn(DateTime(2023));
      when(() => release.platforms).thenReturn({
        ReleasePlatform.android: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.ios: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.linux: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.macos: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.windows: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
      });
      when(() => logger.progress(any())).thenReturn(progress);
      when(() => progress.fail(any())).thenReturn(null);
      when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(null);
      stubValidatePreconditions(shorebirdValidator, signInOnly: true);
    });

    test('accepts --channel as an alias of --track', () {
      final results = command.argParser.parse(['--channel', 'beta']);
      expect(results['track'], equals('beta'));
    });

    group('when --staging is passed', () {
      setUp(() {
        when(() => argResults.wasParsed('staging')).thenReturn(true);
      });

      test('throws a usage exception naming --track=staging', () async {
        await expectLater(
          runWithOverrides(command.run),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              'The --staging flag has been removed. '
                  'Use --track=staging instead.',
            ),
          ),
        );
      });
    });

    group('when validation fails', () {
      final exception = ValidationFailedException();
      setUp(() {
        stubValidatePreconditions(
          shorebirdValidator,
          signInOnly: true,
          throws: exception,
        );
      });

      test('exits with exit code from validation error', () async {
        await expectLater(
          runWithOverrides(command.run),
          completion(equals(exception.exitCode.code)),
        );
        verify(
          () => shorebirdValidator.validatePreconditions(
            checkUserIsAuthenticated: true,
          ),
        ).called(1);
      });
    });

    group('when querying for releases fails', () {
      final exception = Exception('oops');

      setUp(() {
        when(
          () => codePushClientWrapper.getReleases(
            appId: any(named: 'appId'),
            sideloadableOnly: any(named: 'sideloadableOnly'),
          ),
        ).thenThrow(exception);
      });

      test('exits with code 70', () async {
        await expectLater(
          () => runWithOverrides(command.run),
          throwsA(exception),
        );
        verify(() => codePushClientWrapper.getReleases(appId: appId)).called(1);
      });
    });

    group('when no releases exist', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleases(
            appId: any(named: 'appId'),
            sideloadableOnly: any(named: 'sideloadableOnly'),
          ),
        ).thenAnswer((_) async => []);
      });

      test('prints error and exits with usage code', () async {
        final result = await runWithOverrides(command.run);
        expect(result, ExitCode.usage.code);
        verify(
          () => logger.err('No previewable releases found for app $appId.'),
        ).called(1);
        verify(
          () => logger.info(
            '''Create one with ${lightCyan.wrap('shorebird release <platform>')}, or pass --app-id=<app-id> to preview a different app.''',
          ),
        ).called(1);
      });
    });

    group('when no releases are found for the specified release', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getReleases(
            appId: any(named: 'appId'),
            sideloadableOnly: any(named: 'sideloadableOnly'),
          ),
        ).thenAnswer((_) async => [release]);
        when(
          () => argResults['release-version'],
        ).thenReturn('not-a-real-version');
      });

      test('prints error and exits with usage code', () async {
        final result = await runWithOverrides(command.run);
        expect(result, ExitCode.usage.code);
        verify(
          () => logger.err(
            'No previewable release found for version not-a-real-version.',
          ),
        ).called(1);
        verify(
          () => logger.info(
            '''Previewable versions: $releaseVersion. Pass one with --release-version=<version> or omit it to choose interactively.''',
          ),
        ).called(1);
      });
    });

    group('when release is not supported on the current OS', () {
      setUp(() {
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);

        when(
          () => release.platforms,
        ).thenReturn({
          ReleasePlatform.ios: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });
      });

      test('prints error message and exits with usage code', () async {
        final result = await runWithOverrides(command.run);
        expect(result, ExitCode.usage.code);
        verify(
          () => logger.err(
            '''Release $releaseVersion only has iOS artifacts, which cannot be previewed from windows.''',
          ),
        ).called(1);
        verify(
          () => logger.info(
            '''Platforms previewable from this machine: Android, Windows. iOS releases can only be previewed from macOS.''',
          ),
        ).called(1);
      });

      test('refuses a macOS release from Windows', () async {
        // A desktop preview launches the release's own executable, so macOS
        // is no more previewable from Windows than iOS is. It used to be
        // offered here: the supported list excluded iOS and nothing else.
        when(
          () => release.platforms,
        ).thenReturn({
          ReleasePlatform.macos: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });

        final result = await runWithOverrides(command.run);

        expect(result, ExitCode.usage.code);
        verify(
          () => logger.err(
            '''Release $releaseVersion only has macOS artifacts, which cannot be previewed from windows.''',
          ),
        ).called(1);
      });
    });

    group('android', () {
      const releasePlatform = ReleasePlatform.android;
      const releaseArtifactUrl = 'https://example.com/release.aab';
      const packageName = 'com.example.app';
      const logTimestamp = '10-24 12:56:32.517';

      late Adb adb;
      late Bundletool bundletool;
      late Process process;

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              adbRef.overrideWith(() => adb),
              isJsonModeRef.overrideWith(() => false),
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              bundletoolRef.overrideWith(() => bundletool),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              httpClientRef.overrideWith(() => httpClient),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
      }

      setUp(() {
        adb = MockAdb();
        bundletool = MockBundleTool();
        process = MockProcess();

        when(() => releaseArtifact.id).thenReturn(androidArtifactId);
        when(() => argResults['platform']).thenReturn(releasePlatform.name);
        when(
          () => artifactManager.downloadWithProgressUpdates(
            any(),
            message: any(named: 'message'),
            outputPath: any(named: 'outputPath'),
          ),
        ).thenAnswer((_) async => File(''));
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => bundletool.getPackageName(any()),
        ).thenAnswer((_) async => packageName);
        when(
          () => bundletool.buildApks(
            bundle: any(named: 'bundle'),
            output: any(named: 'output'),
            keystore: any(named: 'keystore'),
            keystorePassword: any(named: 'keystorePassword'),
            keyPassword: any(named: 'keyPassword'),
            keyAlias: any(named: 'keyAlias'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => bundletool.installApks(
            apks: any(named: 'apks'),
            deviceId: any(named: 'deviceId'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => adb.uninstallApp(
            package: any(named: 'package'),
            deviceId: any(named: 'deviceId'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => adb.startApp(
            package: any(named: 'package'),
            deviceId: any(named: 'deviceId'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => adb.latestLogTimestamp(deviceId: any(named: 'deviceId')),
        ).thenAnswer((_) async => logTimestamp);
        when(
          () => adb.logcat(
            filter: any(named: 'filter'),
            deviceId: any(named: 'deviceId'),
            since: any(named: 'since'),
          ),
        ).thenAnswer((_) async => process);
        when(
          () => process.exitCode,
        ).thenAnswer((_) => exitAfterOutput());
        when(() => process.stdout).thenAnswer((_) => const Stream.empty());
        when(() => process.stderr).thenAnswer((_) => const Stream.empty());
        when(() => releaseArtifact.url).thenReturn(releaseArtifactUrl);
        when(() => releaseArtifact.arch).thenReturn('app');
        when(() => release.platforms).thenReturn({
          ReleasePlatform.android: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });
      });

      // This should probably be outside of the android group, but because
      // we want to verify that android-specific behavior is used, here it is.
      group(
        'when release has a mix of supported and unsupported platforms',
        () {
          setUp(() {
            platform = platform.copyWith(
              operatingSystem: NativePlatform.windows,
            );

            when(
              () => artifactManager.extractZip(
                zipFile: any(named: 'zipFile'),
                outputDirectory: any(named: 'outputDirectory'),
              ),
            ).thenAnswer(setupAndroidShorebirdYaml);

            when(() => release.platforms).thenReturn({
              ReleasePlatform.ios: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
              ReleasePlatform.android: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            });
          });

          test('outputs apks path', () async {
            await runWithOverrides(command.run);
            final apksLink = link(uri: Uri.parse(apksPath()));
            verify(
              () => progress.complete('Built apks: ${cyan.wrap(apksLink)}'),
            ).called(1);
          });

          test('does not prompt for platform, uses android', () async {
            await runWithOverrides(command.run);

            verify(() => bundletool.installApks(apks: apksPath())).called(1);
            verifyNever(
              () => logger.chooseOne<String>(
                any(),
                choices: any(named: 'choices'),
                display: any(named: 'display'),
              ),
            );
          });

          group('when valid keystore is specified', () {
            const keystore = 'keystore.jks';
            const keystorePassword = 'pass:keystorePassword';
            const keyPassword = 'pass:keyPassword';
            const keyAlias = 'keyAlias';

            setUp(() {
              when(() => argResults['ks']).thenReturn(keystore);
              when(() => argResults['ks-pass']).thenReturn(keystorePassword);
              when(() => argResults['ks-key-pass']).thenReturn(keyPassword);
              when(() => argResults['ks-key-alias']).thenReturn(keyAlias);
            });

            test('builds apks with keystore', () async {
              await runWithOverrides(command.run);

              verify(
                () => bundletool.buildApks(
                  bundle: aabPath(),
                  output: apksPath(),
                  keystore: keystore,
                  keystorePassword: keystorePassword,
                  keyPassword: keyPassword,
                  keyAlias: keyAlias,
                ),
              ).called(1);
            });
          });

          group('when keystorePassword is missing', () {
            const keystore = 'keystore.jks';

            setUp(() {
              when(() => argResults['ks']).thenReturn(keystore);
            });

            test('exits with usage error', () async {
              await expectLater(
                runWithOverrides(command.run),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '''--ks requires --ks-pass (e.g. --ks-pass=pass:<password> or --ks-pass=file:<path>).''',
                  ),
                ),
              );

              // Keystore arguments are checked before anything is fetched.
              verifyNever(
                () => codePushClientWrapper.getReleases(
                  appId: any(named: 'appId'),
                  sideloadableOnly: any(named: 'sideloadableOnly'),
                ),
              );
              verifyNever(
                () => codePushClientWrapper.getReleaseArtifact(
                  appId: any(named: 'appId'),
                  releaseId: any(named: 'releaseId'),
                  arch: any(named: 'arch'),
                  platform: any(named: 'platform'),
                ),
              );
              verifyNever(
                () => bundletool.buildApks(
                  bundle: aabPath(),
                  output: apksPath(),
                  keystore: any(named: 'keystore'),
                  keystorePassword: any(named: 'keystorePassword'),
                  keyPassword: any(named: 'keyPassword'),
                  keyAlias: any(named: 'keyAlias'),
                ),
              );
            });
          });

          group('when keyAlias is missing', () {
            const keystore = 'keystore.jks';
            const keystorePassword = 'keystorePassword';

            setUp(() {
              when(() => argResults['ks']).thenReturn(keystore);
              when(() => argResults['ks-pass']).thenReturn(keystorePassword);
            });

            test('exits with usage error', () async {
              await expectLater(
                runWithOverrides(command.run),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '--ks requires --ks-key-alias=<alias>.',
                  ),
                ),
              );

              verifyNever(
                () => bundletool.buildApks(
                  bundle: aabPath(),
                  output: apksPath(),
                  keystore: any(named: 'keystore'),
                  keystorePassword: any(named: 'keystorePassword'),
                  keyPassword: any(named: 'keyPassword'),
                  keyAlias: any(named: 'keyAlias'),
                ),
              );
            });
          });

          group('when keystorePassword is invalid', () {
            const keystore = 'keystore.jks';
            const keystorePassword = 'keystorePassword';
            const keyPassword = 'pass:keyPassword';
            const keyAlias = 'keyAlias';

            setUp(() {
              when(() => argResults['ks']).thenReturn(keystore);
              when(() => argResults['ks-pass']).thenReturn(keystorePassword);
              when(() => argResults['ks-key-pass']).thenReturn(keyPassword);
              when(() => argResults['ks-key-alias']).thenReturn(keyAlias);
            });

            test('exits with usage error', () async {
              await expectLater(
                runWithOverrides(command.run),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '''--ks-pass must start with "pass:" or "file:" (e.g. --ks-pass=pass:<password> or --ks-pass=file:<path>).''',
                  ),
                ),
              );

              verifyNever(
                () => bundletool.buildApks(
                  bundle: aabPath(),
                  output: apksPath(),
                  keystore: any(named: 'keystore'),
                  keystorePassword: any(named: 'keystorePassword'),
                  keyPassword: any(named: 'keyPassword'),
                  keyAlias: any(named: 'keyAlias'),
                ),
              );
            });
          });

          group('when keyPassword is invalid', () {
            const keystore = 'keystore.jks';
            const keystorePassword = 'file:keystorePasswordFile';
            const keyPassword = 'keyPassword';
            const keyAlias = 'keyAlias';

            setUp(() {
              when(() => argResults['ks']).thenReturn(keystore);
              when(() => argResults['ks-pass']).thenReturn(keystorePassword);
              when(() => argResults['ks-key-pass']).thenReturn(keyPassword);
              when(() => argResults['ks-key-alias']).thenReturn(keyAlias);
            });

            test('exits with usage error', () async {
              await expectLater(
                runWithOverrides(command.run),
                throwsA(
                  isA<UsageException>().having(
                    (e) => e.message,
                    'message',
                    '''--ks-key-pass must start with "pass:" or "file:" (e.g. --ks-key-pass=pass:<password> or --ks-key-pass=file:<path>).''',
                  ),
                ),
              );

              verifyNever(
                () => bundletool.buildApks(
                  bundle: aabPath(),
                  output: apksPath(),
                  keystore: any(named: 'keystore'),
                  keystorePassword: any(named: 'keystorePassword'),
                  keyPassword: any(named: 'keyPassword'),
                  keyAlias: any(named: 'keyAlias'),
                ),
              );
            });
          });
        },
      );

      group('setChannelOnAab', () {
        late File aabFile;

        setUp(() {
          artifactManager = ArtifactManager();
        });

        group('when channel is not set', () {
          group('when target channel is  production', () {
            test('does not change shorebird.yaml', () async {
              aabFile = await createAabFile(channel: null);
              await runWithOverrides(
                () => command.setChannelOnAab(
                  aabFile: aabFile,
                  channel: DeploymentTrack.stable.channel,
                ),
              );

              final updatedShorebirdYamlFile = await shorebirdYamlFileFromAab(
                aabFile,
              );
              expect(
                updatedShorebirdYamlFile.readAsStringSync(),
                'app_id: $appId\n',
              );
            });
          });

          group('when target channel is not production', () {
            test('sets shorebird.yaml channel to target channel', () async {
              aabFile = await createAabFile(channel: null);
              await runWithOverrides(
                () =>
                    command.setChannelOnAab(aabFile: aabFile, channel: 'live'),
              );

              final updatedShorebirdYamlFile = await shorebirdYamlFileFromAab(
                aabFile,
              );
              expect(updatedShorebirdYamlFile.readAsStringSync(), '''
app_id: $appId
channel: live
''');
            });
          });
        });

        group('when channel is set to target channel', () {
          test('does not attempt to set channel', () async {
            aabFile = await createAabFile(channel: track.channel);
            final originalModificationTime = aabFile.statSync().modified;
            await runWithOverrides(
              () => command.setChannelOnAab(
                aabFile: aabFile,
                channel: track.channel,
              ),
            );

            final updatedShorebirdYamlFile = await shorebirdYamlFileFromAab(
              aabFile,
            );
            expect(updatedShorebirdYamlFile.readAsStringSync(), '''
app_id: $appId
channel: ${track.channel}
''');
            // Verify that we didn't touch the file.
            expect(originalModificationTime, aabFile.statSync().modified);
          });
        });

        group('when channel is set to a different channel', () {
          test('sets shorebird.yaml channel to target channel', () async {
            aabFile = await createAabFile(channel: 'dev');
            await runWithOverrides(
              () => command.setChannelOnAab(
                aabFile: aabFile,
                channel: track.channel,
              ),
            );

            final updatedShorebirdYamlFile = await shorebirdYamlFileFromAab(
              aabFile,
            );
            expect(updatedShorebirdYamlFile.readAsStringSync(), '''
app_id: $appId
channel: ${track.channel}
''');
          });

          test('re-zipped AAB uses forward slashes in entry names', () async {
            aabFile = await createAabFile(channel: 'dev');
            await runWithOverrides(
              () => command.setChannelOnAab(
                aabFile: aabFile,
                channel: track.channel,
              ),
            );

            // Verify all ZIP entry names use forward slashes per the
            // ZIP spec. On Windows, without normalization, entries would
            // contain backslashes which breaks bundletool.
            final bytes = aabFile.readAsBytesSync();
            final archive = ZipDecoder().decodeBytes(bytes);
            for (final file in archive.files) {
              expect(
                file.name,
                isNot(contains(r'\')),
                reason: 'ZIP entry "${file.name}" contains backslash',
              );
            }
          });
        });
      });

      group('when querying for release artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: releaseId,
              arch: 'aab',
              platform: releasePlatform,
            ),
          ).called(1);
        });
      });

      group('when downloading release artifact fails', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(exception);
        });

        test('logs the failure and throws ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          final arch = releaseArtifact.arch;
          verify(
            () => logger.err(
              'Failed to download the $arch artifact: $exception',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
          // The partial .aab must not be mistaken for a cached download.
          expect(File(aabPath()).existsSync(), isFalse);
          expect(previewDirectory.listSync(), isEmpty);
        });
      });

      test(
        'stages the aab download in a sibling entry and renames on completion',
        () async {
          previewDirectory.deleteSync(recursive: true);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((invocation) async {
            final outputPath = invocation.namedArguments[#outputPath] as String;
            expect(outputPath, isNot(equals(aabPath())));
            final stagedFile = File(outputPath);
            expect(
              stagedFile.parent.parent.path,
              equals(previewDirectory.path),
            );
            expect(
              p.basename(stagedFile.parent.path),
              startsWith(Cache.releaseArtifactDownloadPrefix),
            );
            expect(File(aabPath()).existsSync(), isFalse);
            stagedFile.writeAsStringSync('aab-bytes');
            return stagedFile;
          });

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          expect(File(aabPath()).readAsStringSync(), equals('aab-bytes'));
          expect(
            previewDirectory.listSync().map((e) => p.basename(e.path)),
            isNot(contains(startsWith(Cache.releaseArtifactDownloadPrefix))),
          );
        },
      );

      test(
        'replaces a zero-byte cached aab instead of treating it as a cache hit',
        () async {
          File(aabPath()).createSync(recursive: true);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((invocation) async {
            final outputPath = invocation.namedArguments[#outputPath] as String;
            return File(outputPath)..writeAsStringSync('fresh-aab');
          });

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          expect(File(aabPath()).readAsStringSync(), equals('fresh-aab'));
          verify(
            () => artifactManager.downloadWithProgressUpdates(
              Uri.parse(releaseArtifactUrl),
              message: 'Downloading app',
              outputPath: any(named: 'outputPath'),
            ),
          ).called(1);
        },
      );

      test('reuses a non-empty cached aab without downloading', () async {
        await createAabFile(channel: null);
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        final result = await runWithOverrides(command.run);

        expect(result, equals(ExitCode.success.code));
        verifyNever(
          () => artifactManager.downloadWithProgressUpdates(
            any(),
            message: any(named: 'message'),
            outputPath: any(named: 'outputPath'),
          ),
        );
      });

      group('when unable to find shorebird.yaml', () {
        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(
            () => progress.fail('Exception: Unable to find shorebird.yaml'),
          ).called(1);
        });
      });

      group('when extracting metadata fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);
        });

        test('exits with code 70', () async {
          final exception = Exception('oops');
          when(() => bundletool.getPackageName(any())).thenThrow(exception);
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => bundletool.getPackageName(aabPath())).called(1);
        });
      });

      group('when building apks fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          final exception = Exception('oops');
          when(
            () => bundletool.buildApks(
              bundle: any(named: 'bundle'),
              output: any(named: 'output'),
            ),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(
            () => bundletool.buildApks(bundle: aabPath(), output: apksPath()),
          ).called(1);
        });
      });

      group('when installing apks fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          final exception = Exception('oops');
          when(
            () => bundletool.installApks(apks: any(named: 'apks')),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => bundletool.installApks(apks: apksPath())).called(1);
        });
      });

      group('when uninstalling the app fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          final exception = Exception('oops');
          when(
            () => adb.uninstallApp(package: any(named: 'package')),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => adb.uninstallApp(package: packageName)).called(1);
          verifyNever(
            () => bundletool.installApks(apks: any(named: 'apks')),
          );
        });
      });

      group('when starting app fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          final exception = Exception('oops');
          when(
            () => adb.startApp(package: any(named: 'package')),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => adb.startApp(package: packageName)).called(1);
        });
      });

      group('when logcat process fails', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          when(() => process.exitCode).thenAnswer((_) async => 1);
        });

        test('exits with non-zero exit code', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(1));
          verify(
            () => adb.logcat(filter: 'flutter', since: logTimestamp),
          ).called(1);
        });
      });

      test('reads the device log from just before the app starts', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        await runWithOverrides(command.run);

        verifyInOrder([
          () => adb.uninstallApp(package: packageName),
          () => bundletool.installApks(apks: apksPath()),
          () => adb.latestLogTimestamp(),
          () => adb.startApp(package: packageName),
          () => adb.logcat(filter: 'flutter', since: logTimestamp),
        ]);
      });

      test('pipes stdout output to logger', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        final completer = Completer<int>();
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const output = 'hello world';
        when(
          () => process.stdout,
        ).thenAnswer((_) => Stream.value(utf8.encode(output)));
        final result = runWithOverrides(command.run);
        completer.complete(0);
        await expectLater(await result, equals(ExitCode.success.code));
        verify(() => logger.info(output)).called(1);
      });

      test('pipes stderr output to logger', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        final completer = Completer<int>();
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        const output = 'hello world';
        when(
          () => process.stderr,
        ).thenAnswer((_) => Stream.value(utf8.encode(output)));
        final result = runWithOverrides(command.run);
        completer.complete(0);
        await expectLater(await result, equals(ExitCode.success.code));
        verify(() => logger.err(output)).called(1);
      });

      test('logs whole lines when a character spans two chunks', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);
        final bytes = utf8.encode('caf\u00e9\nnext\n');
        when(() => process.stdout).thenAnswer(
          (_) => Stream.fromIterable([bytes.sublist(0, 4), bytes.sublist(4)]),
        );
        when(() => process.stderr).thenAnswer(
          (_) => Stream.fromIterable([bytes.sublist(0, 4), bytes.sublist(4)]),
        );

        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(() => logger.info('caf\u00e9')).called(1);
        verify(() => logger.info('next')).called(1);
        verify(() => logger.err('caf\u00e9')).called(1);
        verify(() => logger.err('next')).called(1);
      });

      test('handles non-UTF8 bytes in output without throwing', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        final completer = Completer<int>();
        when(() => process.exitCode).thenAnswer((_) => completer.future);
        // Create byte sequences with invalid UTF-8: 0xFF is not valid in UTF-8
        // "Hello" + 0xFF + "!" for stdout, "Error" + 0xFF + "!" for stderr
        when(
          () => process.stdout,
        ).thenAnswer(
          (_) => Stream.value([0x48, 0x65, 0x6C, 0x6C, 0x6F, 0xFF, 0x21]),
        );
        when(
          () => process.stderr,
        ).thenAnswer(
          (_) => Stream.value([0x45, 0x72, 0x72, 0x6F, 0x72, 0xFF, 0x21]),
        );
        final result = runWithOverrides(command.run);
        completer.complete(0);
        await expectLater(await result, equals(ExitCode.success.code));
        // The invalid bytes should be replaced with the replacement character
        verify(() => logger.info('Hello\uFFFD!')).called(1);
        verify(() => logger.err('Error\uFFFD!')).called(1);
      });

      group('when in a shorebird project without flavors', () {
        setUp(() {
          when(
            () => shorebirdEnv.getShorebirdYaml(),
          ).thenReturn(const ShorebirdYaml(appId: 'test-app-id'));
          when(() => argResults.wasParsed('app-id')).thenReturn(false);
          when(() => argResults['app-id']).thenReturn(null);
        });

        test('does not prompt or query for app', () async {
          await runWithOverrides(command.run);

          verifyNever(
            () => logger.chooseOne<AppMetadata>(
              'Which app would you like to preview?',
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          );
          verifyNever(() => codePushClientWrapper.getApps());
        });

        group('when --flavor is passed', () {
          setUp(() {
            when(() => argResults['flavor']).thenReturn('prod');
          });

          test('exits with a usage error before fetching', () async {
            final exitCode = await runWithOverrides(command.run);

            expect(exitCode, equals(ExitCode.usage.code));
            verify(
              () => logger.err(
                '''The project does not have any flavors defined (no "flavors" in shorebird.yaml), but --flavor was provided. Re-run without --flavor, or run "shorebird init" to detect flavors.''',
              ),
            ).called(1);
            verifyNever(
              () => codePushClientWrapper.getReleases(
                appId: any(named: 'appId'),
                sideloadableOnly: any(named: 'sideloadableOnly'),
              ),
            );
          });
        });
      });

      group('when in shorebird project with flavors', () {
        setUp(() {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
            const ShorebirdYaml(
              appId: 'test-app-id',
              flavors: {'dev': 'dev-app-id', 'prod': 'prod-app-id'},
            ),
          );
          when(() => argResults.wasParsed('app-id')).thenReturn(false);
          when(() => argResults['app-id']).thenReturn(null);
          when(
            () => logger.chooseOne<String>(
              any(),
              choices: any(named: 'choices'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn('dev');
        });

        test('prompts for the flavor', () async {
          await runWithOverrides(command.run);

          verify(
            () => logger.chooseOne<String>(
              'Which app flavor?',
              choices: ['dev', 'prod'],
              hint:
                  'Pass --flavor=<flavor> to preview a specific flavor '
                  'without prompting.',
            ),
          ).called(1);
          verify(
            () => codePushClientWrapper.getReleases(appId: 'dev-app-id'),
          ).called(1);
        });

        group('when --flavor is passed', () {
          setUp(() {
            when(() => argResults['flavor']).thenReturn('prod');
          });

          test('uses that flavor without prompting', () async {
            await runWithOverrides(command.run);

            verifyNever(
              () => logger.chooseOne<String>(
                any(),
                choices: any(named: 'choices'),
                hint: any(named: 'hint'),
              ),
            );
            verify(
              () => codePushClientWrapper.getReleases(appId: 'prod-app-id'),
            ).called(1);
          });
        });

        group('when --flavor is not defined in shorebird.yaml', () {
          setUp(() {
            when(() => argResults['flavor']).thenReturn('missing');
          });

          test('exits with a usage error before fetching', () async {
            final exitCode = await runWithOverrides(command.run);

            expect(exitCode, equals(ExitCode.usage.code));
            verify(
              () => logger.err(
                'This project does not have a flavor named "missing". Pass '
                'one of: dev, prod (from "flavors" in shorebird.yaml).',
              ),
            ).called(1);
            verifyNever(
              () => codePushClientWrapper.getReleases(
                appId: any(named: 'appId'),
                sideloadableOnly: any(named: 'sideloadableOnly'),
              ),
            );
          });
        });

        group('when --app-id is also passed', () {
          setUp(() {
            when(() => argResults['flavor']).thenReturn('missing');
            when(() => argResults['app-id']).thenReturn('explicit-app-id');
          });

          test('uses --app-id and ignores --flavor', () async {
            await runWithOverrides(command.run);

            verify(
              () => codePushClientWrapper.getReleases(appId: 'explicit-app-id'),
            ).called(1);
          });
        });
      });

      group('when --flavor is passed outside a shorebird project', () {
        setUp(() {
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(null);
          when(() => argResults['app-id']).thenReturn(null);
          when(() => argResults['flavor']).thenReturn('prod');
        });

        test('exits with a usage error without prompting', () async {
          final exitCode = await runWithOverrides(command.run);

          expect(exitCode, equals(ExitCode.usage.code));
          verify(
            () => logger.err(
              '--flavor needs a shorebird.yaml to read the app ID from. Run '
              'this from your Shorebird project, or pass --app-id instead.',
            ),
          ).called(1);
          verifyNever(() => codePushClientWrapper.getApps());
        });
      });

      group('when app-id is not specified', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          when(() => argResults.wasParsed('app-id')).thenReturn(false);
          when(() => argResults['app-id']).thenReturn(null);
          when(
            () => logger.chooseOne<AppMetadata>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(app);
        });

        test('queries for apps', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          final captured =
              verify(
                    () => logger.chooseOne<AppMetadata>(
                      any(),
                      choices: any(named: 'choices'),
                      display: captureAny(named: 'display'),
                      hint: any(named: 'hint'),
                    ),
                  ).captured.single
                  as String Function(AppMetadata);
          expect(captured(app), equals(app.displayName));
          verify(() => codePushClientWrapper.getApps()).called(1);
        });

        test('shows the app id of apps that share a display name', () async {
          final twin = MockAppMetadata();
          final other = MockAppMetadata();
          when(() => twin.appId).thenReturn('twin-app-id');
          when(() => twin.displayName).thenReturn(app.displayName);
          when(() => other.appId).thenReturn('other-app-id');
          when(() => other.displayName).thenReturn('Other App');
          when(
            () => codePushClientWrapper.getApps(),
          ).thenAnswer((_) async => [app, twin, other]);

          await runWithOverrides(command.run);

          final display =
              verify(
                    () => logger.chooseOne<AppMetadata>(
                      any(),
                      choices: any(named: 'choices'),
                      display: captureAny(named: 'display'),
                      hint: any(named: 'hint'),
                    ),
                  ).captured.single
                  as String Function(AppMetadata);
          expect(display(app), equals('${app.displayName} ($appId)'));
          expect(display(twin), equals('${app.displayName} (twin-app-id)'));
          expect(display(other), equals('Other App'));
        });
      });

      group('when release-version is not specified', () {
        late Release otherRelease;

        setUp(() {
          otherRelease = MockRelease();
          when(() => otherRelease.appId).thenReturn(appId);
          when(() => otherRelease.version).thenReturn(releaseVersion);
          when(() => otherRelease.createdAt).thenReturn(DateTime(2023));
          when(() => otherRelease.displayName).thenReturn('2.0.0+1');
          when(() => otherRelease.platforms).thenReturn({
            ReleasePlatform.macos: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
            ReleasePlatform.windows: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(() => argResults['release-version']).thenReturn(null);
          when(() => argResults['platform']).thenReturn(releasePlatform.name);
          when(
            () => logger.chooseOne<Release>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(release);
          when(
            () => codePushClientWrapper.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: any(named: 'sideloadableOnly'),
            ),
          ).thenAnswer((_) async => [release, otherRelease]);
        });

        test('only uses releases that '
            'support the current platform', () async {
          await runWithOverrides(command.run);
          // Only one release matches the platform, so chooseRelease
          // auto-selects it without prompting.
          verifyNever(
            () => logger.chooseOne<Release>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          );
        });
      });

      group('when platform is not specified', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);
          // We only prompt when there are multiple platforms to choose from
          platform = platform.copyWith(operatingSystem: NativePlatform.macOS);

          when(() => argResults['platform']).thenReturn(null);
          when(
            () => logger.chooseOne<String>(
              any(),
              choices: any(named: 'choices'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(releasePlatform.displayName);
        });

        test('prompts for platforms', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          final platforms =
              verify(
                    () => logger.chooseOne<String>(
                      any(),
                      choices: captureAny(named: 'choices'),
                      hint: any(named: 'hint'),
                    ),
                  ).captured.single
                  as List<String>;
          expect(
            platforms,
            equals([
              ReleasePlatform.android.displayName,
              ReleasePlatform.ios.displayName,
            ]),
          );
        });
      });

      group('when no apps are found', () {
        setUp(() {
          when(() => argResults.wasParsed('app-id')).thenReturn(false);
          when(() => argResults['app-id']).thenReturn(null);
          when(
            () => codePushClientWrapper.getApps(),
          ).thenAnswer((_) async => []);
        });

        test('exits early with success code', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          verifyNever(
            () => logger.chooseOne<AppMetadata>(
              any(),
              choices: any(named: 'choices'),
              display: captureAny(named: 'display'),
              hint: any(named: 'hint'),
            ),
          );
          verify(() => codePushClientWrapper.getApps()).called(1);
          verify(() => logger.info('No apps found')).called(1);
        });
      });

      group('when no releases are found', () {
        setUp(() {
          when(() => argResults['release-version']).thenReturn(null);
          when(
            () => codePushClientWrapper.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: any(named: 'sideloadableOnly'),
            ),
          ).thenAnswer((_) async => []);
        });

        test('logs error message exits early', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.usage.code));
          verifyNever(
            () => logger.chooseOne<AppMetadata>(
              any(),
              choices: any(named: 'choices'),
              display: captureAny(named: 'display'),
              hint: any(named: 'hint'),
            ),
          );
          verify(
            () => codePushClientWrapper.getReleases(
              appId: appId,
              sideloadableOnly: true,
            ),
          ).called(1);
          verify(
            () => logger.err(
              'No previewable Android releases found for app $appId.',
            ),
          ).called(1);
        });
      });

      group('when release-version is not specified', () {
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          when(() => argResults['release-version']).thenReturn(null);
          when(
            () => logger.chooseOne<Release>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(release);

          // Need 2+ releases so chooseRelease prompts instead of
          // auto-selecting.
          final otherRelease = MockRelease();
          when(() => otherRelease.id).thenReturn(999);
          when(() => otherRelease.version).thenReturn('0.0.1');
          when(() => otherRelease.createdAt).thenReturn(DateTime(2022));
          when(() => otherRelease.platforms).thenReturn({
            ReleasePlatform.android: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(
            () => codePushClientWrapper.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: any(named: 'sideloadableOnly'),
            ),
          ).thenAnswer((_) async => [release, otherRelease]);
        });

        test('queries for releases', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          final captured =
              verify(
                    () => logger.chooseOne<Release>(
                      any(),
                      choices: any(named: 'choices'),
                      display: captureAny(named: 'display'),
                      hint: any(named: 'hint'),
                    ),
                  ).captured.single
                  as String Function(Release);
          expect(captured(release), equals('$releaseVersion  (Jan 1)'));
          verify(
            () => codePushClientWrapper.getReleases(
              appId: appId,
              sideloadableOnly: true,
            ),
          ).called(1);
        });
      });

      test('forwards deviceId to adb and bundletool', () async {
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer(setupAndroidShorebirdYaml);

        const deviceId = '1234';
        when(() => argResults['device-id']).thenReturn(deviceId);
        await runWithOverrides(command.run);

        verify(
          () => bundletool.installApks(
            apks: any(named: 'apks'),
            deviceId: deviceId,
          ),
        ).called(1);
        verify(
          () => adb.startApp(
            package: any(named: 'package'),
            deviceId: deviceId,
          ),
        ).called(1);
        verify(() => adb.latestLogTimestamp(deviceId: deviceId)).called(1);
        verify(
          () => adb.logcat(
            filter: any(named: 'filter'),
            deviceId: deviceId,
            since: logTimestamp,
          ),
        ).called(1);
      });

      group('when fetching the artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
        });
      });
    });

    group('ios', () {
      const releaseArtifactUrl = 'https://example.com/runner.app';
      const releasePlatform = ReleasePlatform.ios;
      late Devicectl devicectl;
      late IOSDeploy iosDeploy;

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              adbRef.overrideWith(() => adb),
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              bundletoolRef.overrideWith(() => bundletool),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              devicectlRef.overrideWith(() => devicectl),
              httpClientRef.overrideWith(() => httpClient),
              iosDeployRef.overrideWith(() => iosDeploy),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
      }

      setUp(() {
        devicectl = MockDevicectl();
        iosDeploy = MockIOSDeploy();

        when(() => releaseArtifact.id).thenReturn(iosArtifactId);
        when(() => appleDevice.name).thenReturn('iPhone 12');
        when(() => appleDevice.udid).thenReturn('12345678-1234567890ABCDEF');
        when(() => argResults['platform']).thenReturn(releasePlatform.name);
        when(
          () => artifactManager.downloadWithProgressUpdates(
            any(),
            message: any(named: 'message'),
            outputPath: any(named: 'outputPath'),
          ),
        ).thenAnswer((_) async => File(''));
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer((_) async {});

        when(
          () => devicectl.deviceForLaunch(deviceId: any(named: 'deviceId')),
        ).thenAnswer((_) async => null);
        when(
          () => devicectl.listAllIosDevices(),
        ).thenAnswer((_) async => []);
        when(
          () => devicectl.installAndLaunchApp(
            runnerAppDirectory: any(named: 'runnerAppDirectory'),
            device: any(named: 'device'),
          ),
        ).thenAnswer((_) async => ExitCode.success.code);
        when(() => iosDeploy.installIfNeeded()).thenAnswer((_) async {});
        when(
          () => iosDeploy.installAndLaunchApp(
            bundlePath: any(named: 'bundlePath'),
            deviceId: any(named: 'deviceId'),
          ),
        ).thenAnswer((_) async => ExitCode.success.code);
        when(() => release.platforms).thenReturn({
          ReleasePlatform.android: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });
        when(() => releaseArtifact.url).thenReturn(releaseArtifactUrl);
        when(() => releaseArtifact.arch).thenReturn('app');
        platform = platform.copyWith(operatingSystem: NativePlatform.macOS);
      });

      test('ensures ios-deploy is installed', () async {
        await runWithOverrides(command.run);
        verify(() => iosDeploy.installIfNeeded()).called(1);
      });

      group('when querying for release artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: releaseId,
              arch: 'runner',
              platform: releasePlatform,
            ),
          ).called(1);
        });
      });

      group('when downloading release artifact fails', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(exception);
        });

        test('logs the failure and throws ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          final arch = releaseArtifact.arch;
          verify(
            () => logger.err(
              'Failed to download the $arch artifact: $exception',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
        });
      });

      group('when extracting release artifact fails', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenThrow(exception);
        });

        test('logs the failure and throws ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          final arch = releaseArtifact.arch;
          verify(
            () => logger.err(
              'Failed to download the $arch artifact: $exception',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
        });
      });

      group('when unable to find shorebird.yaml', () {
        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(
            () => progress.fail('Exception: Unable to find shorebird.yaml'),
          ).called(1);
          verifyNever(
            () => iosDeploy.installAndLaunchApp(bundlePath: iosRunnerPath()),
          );
        });
      });

      group('when device-id arg is provided', () {
        const devicectlDeviceId = '12345';
        setUp(() {
          when(() => appleDevice.udid).thenReturn(devicectlDeviceId);
          when(
            () => devicectl.listAvailableIosDevices(),
          ).thenAnswer((_) async => [appleDevice]);
        });

        test('uses matching devicectl device if found', () async {
          when(
            () => argResults['device-id'],
          ).thenAnswer((_) => devicectlDeviceId);

          setupIOSShorebirdYaml();
          await runWithOverrides(command.run);

          verifyNever(
            () => iosDeploy.installAndLaunchApp(bundlePath: iosRunnerPath()),
          );
        });

        group('when no devicectl devices have matching id', () {
          setUp(() {
            when(
              () => argResults['device-id'],
            ).thenAnswer((_) => 'not-a-device-id');
            setupIOSShorebirdYaml();
          });

          test('falls back to ios-deploy', () async {
            await runWithOverrides(command.run);

            verify(
              () => progress.complete(
                '''No iOS 17+ device found, looking for devices running iOS 16 or lower''',
              ),
            ).called(1);
            verify(
              () => logger.info(PreviewCommand.iosSimulatorNotSupportedMessage),
            ).called(1);
            verify(
              () => iosDeploy.installAndLaunchApp(
                bundlePath: iosRunnerPath(),
                deviceId: 'not-a-device-id',
              ),
            ).called(1);
          });
        });
      });

      group('when devicectl returns a usable device', () {
        setUp(() {
          when(
            () => devicectl.deviceForLaunch(deviceId: any(named: 'deviceId')),
          ).thenAnswer((_) async => appleDevice);
          setupIOSShorebirdYaml();
        });

        test('uses devicectl', () async {
          await runWithOverrides(command.run);
          verify(
            () => devicectl.installAndLaunchApp(
              runnerAppDirectory: any(named: 'runnerAppDirectory'),
              device: any(named: 'device'),
            ),
          ).called(1);
          verifyNever(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          );
          verifyNever(
            () => logger.info(PreviewCommand.iosSimulatorNotSupportedMessage),
          );
        });
      });

      group('when devicectl knows of an unreachable iOS 17+ device', () {
        late AppleDevice unreachableDevice;

        setUp(() {
          unreachableDevice = MockAppleDevice();
          when(() => unreachableDevice.name).thenReturn('Locked iPhone');
          when(
            () => unreachableDevice.udid,
          ).thenReturn('UNREACHABLE-UDID');
          when(() => unreachableDevice.isAvailable).thenReturn(false);
          when(
            () => unreachableDevice.osVersion,
          ).thenReturn(Version(17, 4, 1));
          when(
            () => unreachableDevice.osVersionString,
          ).thenReturn('17.4.1');
          when(
            () => devicectl.listAllIosDevices(),
          ).thenAnswer((_) async => [unreachableDevice]);
          // The device never comes back, so the wait exhausts its attempts.
          when(
            () => devicectl.listAvailableIosDevices(),
          ).thenAnswer((_) async => []);
          command.deviceWaitDelayFactor = Duration.zero;
          setupIOSShorebirdYaml();
        });

        test('does not attempt ios-deploy and exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verifyNever(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          );
        });

        test('says what it is waiting for, then that it gave up', () async {
          await runWithOverrides(command.run);
          verify(
            () => logger.progress(
              any(
                that: stringContainsInOrder([
                  'Waiting for',
                  'Locked iPhone',
                  '17.4.1',
                  'reachable',
                ]),
              ),
            ),
          ).called(1);
          verify(
            () => progress.fail(
              any(
                that: stringContainsInOrder([
                  'Locked iPhone',
                  '17.4.1',
                  'did not become reachable',
                ]),
              ),
            ),
          ).called(1);
        });

        test(
          'tells the user to plug in or unlock and that ios-deploy was skipped',
          () async {
            await runWithOverrides(command.run);
            verify(
              () => logger.info(
                any(
                  that: stringContainsInOrder([
                    'Unlock the device',
                    'connect it via USB',
                    'continue on its own',
                    'ios-deploy',
                    'iOS 17',
                  ]),
                ),
              ),
            ).called(1);
          },
        );

        group('when the device becomes reachable while waiting', () {
          setUp(() {
            final reachable = MockAppleDevice();
            when(() => reachable.name).thenReturn('Locked iPhone');
            when(() => reachable.udid).thenReturn('UNREACHABLE-UDID');
            when(() => reachable.isAvailable).thenReturn(true);
            when(() => devicectl.listAvailableIosDevices()).thenAnswer(
              (_) async => [reachable],
            );
          });

          test('installs on it instead of giving up', () async {
            final result = await runWithOverrides(command.run);
            expect(result, equals(ExitCode.success.code));
            verify(
              () => devicectl.installAndLaunchApp(
                runnerAppDirectory: any(named: 'runnerAppDirectory'),
                device: any(named: 'device'),
              ),
            ).called(1);
            verifyNever(() => progress.fail(any()));
          });
        });

        group('when --device-id matches the unreachable device', () {
          setUp(() {
            // The existing --device-id branch in installAndLaunchIos calls
            // listAvailableIosDevices(); the unreachable device is filtered
            // out of that list, so it returns empty.
            when(
              () => devicectl.listAvailableIosDevices(),
            ).thenAnswer((_) async => []);
            when(
              () => argResults['device-id'],
            ).thenAnswer((_) => 'UNREACHABLE-UDID');
          });

          test('still emits the hint and skips ios-deploy', () async {
            final result = await runWithOverrides(command.run);
            expect(result, equals(ExitCode.software.code));
            verifyNever(
              () => iosDeploy.installAndLaunchApp(
                bundlePath: any(named: 'bundlePath'),
                deviceId: any(named: 'deviceId'),
              ),
            );
          });
        });

        group('when --device-id does not match any known device', () {
          setUp(() {
            when(
              () => devicectl.listAvailableIosDevices(),
            ).thenAnswer((_) async => []);
            when(
              () => argResults['device-id'],
            ).thenAnswer((_) => 'SOME-OTHER-UDID');
          });

          test('falls back to ios-deploy (no hint)', () async {
            await runWithOverrides(command.run);
            verify(
              () => iosDeploy.installAndLaunchApp(
                bundlePath: any(named: 'bundlePath'),
                deviceId: 'SOME-OTHER-UDID',
              ),
            ).called(1);
          });
        });
      });

      group('when devicectl knows of an unreachable iOS 16 device', () {
        late AppleDevice oldUnreachableDevice;

        setUp(() {
          oldUnreachableDevice = MockAppleDevice();
          when(() => oldUnreachableDevice.name).thenReturn('Old iPhone');
          when(() => oldUnreachableDevice.udid).thenReturn('OLD-UDID');
          when(() => oldUnreachableDevice.isAvailable).thenReturn(false);
          when(
            () => oldUnreachableDevice.osVersion,
          ).thenReturn(Version(16, 7, 0));
          when(
            () => oldUnreachableDevice.osVersionString,
          ).thenReturn('16.7.0');
          when(
            () => devicectl.listAllIosDevices(),
          ).thenAnswer((_) async => [oldUnreachableDevice]);
          setupIOSShorebirdYaml();
        });

        test('falls back to ios-deploy (the hint is iOS 17+ only)', () async {
          await runWithOverrides(command.run);
          verify(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).called(1);
          verify(
            () => logger.info(PreviewCommand.iosSimulatorNotSupportedMessage),
          ).called(1);
        });
      });

      group('when listAllIosDevices throws', () {
        setUp(() {
          when(
            () => devicectl.listAllIosDevices(),
          ).thenThrow(Exception('devicectl exploded'));
          setupIOSShorebirdYaml();
        });

        test('silently falls through to ios-deploy', () async {
          await runWithOverrides(command.run);
          verify(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).called(1);
        });
      });

      group('when install/launch throws', () {
        setUp(() {
          setupIOSShorebirdYaml();
          final exception = Exception('oops');
          when(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(
            () => iosDeploy.installAndLaunchApp(bundlePath: iosRunnerPath()),
          ).called(1);
        });
      });

      group('when install/launch succeeds (production)', () {
        late File shorebirdYaml;
        setUp(() {
          shorebirdYaml = setupIOSShorebirdYaml();
          when(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('exits with code 0', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          verify(
            () => iosDeploy.installAndLaunchApp(bundlePath: iosRunnerPath()),
          ).called(1);
          expect(shorebirdYaml.readAsStringSync(), equals('app_id: $appId'));
        });
      });

      group('when install/launch succeeds (staging)', () {
        late File shorebirdYaml;
        setUp(() {
          when(
            () => argResults['track'],
          ).thenReturn(DeploymentTrack.staging.channel);
          shorebirdYaml =
              File(
                  p.join(
                    iosRunnerPath(),
                    'Frameworks',
                    'App.framework',
                    'flutter_assets',
                    'shorebird.yaml',
                  ),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('app_id: $appId', flush: true);
          when(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('exits with code 0', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          verify(
            () => iosDeploy.installAndLaunchApp(bundlePath: iosRunnerPath()),
          ).called(1);
          expect(
            shorebirdYaml.readAsStringSync(),
            equals('''
app_id: $appId
channel: ${DeploymentTrack.staging.channel}
'''),
          );
        });
      });

      group('when fetching the artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
        });
      });

      group('when the android release is not sideloadable', () {
        setUp(() {
          final releaseWithAllPlatforms = MockRelease();
          when(() => releaseWithAllPlatforms.id).thenReturn(releaseId);
          when(
            () => releaseWithAllPlatforms.version,
          ).thenReturn(releaseVersion);
          when(() => releaseWithAllPlatforms.platforms).thenReturn({
            ReleasePlatform.ios: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
            ReleasePlatform.android: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(
            () => release.platforms,
          ).thenReturn({
            ReleasePlatform.ios: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(
            () => codePushClientWrapper.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: true,
            ),
          ).thenAnswer((_) async => [release]);
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [releaseWithAllPlatforms]);
        });

        test('does not warn since the user explicitly asked for iOS', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.software.code));

          verifyNever(
            () => logger.warn(
              '''The ${ReleasePlatform.android.displayName} artifact for this release is not previewable.''',
            ),
          );
        });
      });

      group('when the ios release is not sideloadable', () {
        setUp(() {
          final releaseWithAllPlatforms = MockRelease();
          when(() => releaseWithAllPlatforms.id).thenReturn(releaseId);
          when(
            () => releaseWithAllPlatforms.version,
          ).thenReturn(releaseVersion);
          when(() => releaseWithAllPlatforms.platforms).thenReturn({
            ReleasePlatform.ios: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
            ReleasePlatform.android: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(
            () => release.platforms,
          ).thenReturn({
            ReleasePlatform.android: const ReleasePlatformDetails(
              status: ReleaseStatus.active,
            ),
          });
          when(
            () => codePushClientWrapper.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: true,
            ),
          ).thenAnswer((_) async => [release]);
          when(
            () => codePushClientWrapper.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [releaseWithAllPlatforms]);
        });

        test(
          'prints error that platform is not previewable and exits',
          () async {
            await expectLater(
              runWithOverrides(command.run),
              completion(equals(ExitCode.usage.code)),
            );

            verify(
              () => logger.err(
                'No previewable iOS releases found for app $appId.',
              ),
            ).called(1);
          },
        );
      });
    });

    group('linux', () {
      const executableName = 'my_app';
      const releaseArtifactUrl = 'https://example.com/Release.zip';
      const releaseArtifactId = 42;

      late File releaseArtifactFile;
      late ReleaseArtifact linuxReleaseArtifact;
      late ShorebirdProcess shorebirdProcess;
      late Process process;

      void setupPreviewArtifact({required Directory baseDirectory}) {
        File(
            p.join(
              baseDirectory.path,
              'data',
              'flutter_assets',
              'shorebird.yaml',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('app_id: $appId', flush: true);
        File(
          p.join(baseDirectory.path, executableName),
        ).createSync(recursive: true);
      }

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              httpClientRef.overrideWith(() => httpClient),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              processRef.overrideWith(() => shorebirdProcess),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
      }

      setUp(() {
        shorebirdProcess = MockShorebirdProcess();
        process = MockProcess();
        linuxReleaseArtifact = MockReleaseArtifact();

        platform = platform.copyWith(operatingSystem: NativePlatform.linux);

        final tempDir = Directory.systemTemp.createTempSync();
        releaseArtifactFile = File(p.join(tempDir.path, 'Release.zip'));

        when(
          () => process.stdout,
        ).thenAnswer((_) => Stream.value(utf8.encode('hello world')));
        when(
          () => process.stderr,
        ).thenAnswer((_) => Stream.value(utf8.encode('hello error')));
        when(
          () => process.exitCode,
        ).thenAnswer((_) => exitAfterOutput());

        when(
          () => shorebirdProcess.start(any(), any()),
        ).thenAnswer((_) async => process);
        when(() => shorebirdProcess.run(any(), any())).thenAnswer(
          (_) async => const ShorebirdProcessResult(
            exitCode: 0,
            stdout: null,
            stderr: null,
          ),
        );

        when(() => linuxReleaseArtifact.id).thenReturn(releaseArtifactId);
        when(() => linuxReleaseArtifact.url).thenReturn(releaseArtifactUrl);
        when(() => linuxReleaseArtifact.arch).thenReturn('app');

        when(
          () => release.platforms,
        ).thenReturn({
          ReleasePlatform.linux: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => linuxReleaseArtifact);
      });

      group('when getting release artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: releaseId,
              arch: primaryLinuxReleaseArtifactArch,
              platform: ReleasePlatform.linux,
            ),
          ).called(1);
        });
      });

      group('when downloading release artifact fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(Exception('oops'));
        });

        test('logs the failure, removes the partial download, and throws '
            'ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => artifactManager.downloadWithProgressUpdates(
              Uri.parse(releaseArtifactUrl),
              message: 'Downloading app',
              outputPath: any(
                named: 'outputPath',
                that: startsWith(previewDirectory.path),
              ),
            ),
          ).called(1);
          verify(
            () => logger.err(
              'Failed to download the app artifact: Exception: oops',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
          // Nothing should be left behind that a later run would treat as a
          // cached artifact.
          expect(previewDirectory.listSync(recursive: true), isEmpty);
        });
      });

      group('when setting channel on app fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => releaseArtifactFile);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((_) async {});
        });

        test('returns code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(
            () => progress.fail('Exception: Unable to find shorebird.yaml'),
          ).called(1);
        });
      });

      group('when preview artifact is not cached', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => releaseArtifactFile);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((invocation) async {
            final outDirectory =
                invocation.namedArguments[#outputDirectory] as Directory;
            setupPreviewArtifact(baseDirectory: outDirectory);
          });
        });

        test('downloads and launches artifact', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          verify(
            () => artifactManager.downloadWithProgressUpdates(
              Uri.parse(releaseArtifactUrl),
              message: 'Downloading app',
              outputPath: any(
                named: 'outputPath',
                that: startsWith(previewDirectory.path),
              ),
            ),
          ).called(1);
          verify(
            () =>
                shorebirdProcess.start(any(that: endsWith(executableName)), []),
          ).called(1);
          verify(() => logger.info('hello world')).called(1);
          verify(() => logger.err('hello error')).called(1);
          // Recorded so that pruning keeps the preview just launched.
          verify(
            () => cache.markPreviewUsed(
              p.join(
                previewDirectory.path,
                'linux_${releaseVersion}_$releaseArtifactId',
              ),
            ),
          ).called(1);
        });
      });

      group('when preview artifact is cached', () {
        setUp(() {
          setupPreviewArtifact(
            baseDirectory: Directory(
              p.join(
                previewDirectory.path,
                'linux_${releaseVersion}_$releaseArtifactId',
              ),
            ),
          );
        });

        test('launches cached artifact', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          verifyNever(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          );
          verify(() => shorebirdProcess.run('chmod', any())).called(1);
          verify(
            () =>
                shorebirdProcess.start(any(that: endsWith(executableName)), []),
          ).called(1);
          verify(() => logger.info('hello world')).called(1);
          verify(() => logger.err('hello error')).called(1);
        });
      });

      test('logs whole lines when a character spans two chunks', () async {
        setupPreviewArtifact(
          baseDirectory: Directory(
            p.join(
              previewDirectory.path,
              'linux_${releaseVersion}_$releaseArtifactId',
            ),
          ),
        );
        final bytes = utf8.encode('caf\u00e9\nnext\n');
        when(() => process.stdout).thenAnswer(
          (_) => Stream.fromIterable([bytes.sublist(0, 4), bytes.sublist(4)]),
        );
        when(() => process.stderr).thenAnswer(
          (_) => Stream.fromIterable([bytes.sublist(0, 4), bytes.sublist(4)]),
        );

        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        verify(() => logger.info('caf\u00e9')).called(1);
        verify(() => logger.info('next')).called(1);
        verify(() => logger.err('caf\u00e9')).called(1);
        verify(() => logger.err('next')).called(1);
      });

      test('handles non-UTF8 bytes in output without throwing', () async {
        setupPreviewArtifact(
          baseDirectory: Directory(
            p.join(
              previewDirectory.path,
              'linux_${releaseVersion}_$releaseArtifactId',
            ),
          ),
        );
        // Create byte sequences with invalid UTF-8: 0xFF is not valid in UTF-8
        // "Hello" + 0xFF + "!" for stdout, "Error" + 0xFF + "!" for stderr
        when(
          () => process.stdout,
        ).thenAnswer(
          (_) => Stream.value([0x48, 0x65, 0x6C, 0x6C, 0x6F, 0xFF, 0x21]),
        );
        when(
          () => process.stderr,
        ).thenAnswer(
          (_) => Stream.value([0x45, 0x72, 0x72, 0x6F, 0x72, 0xFF, 0x21]),
        );

        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        // The invalid bytes should be replaced with the replacement character
        verify(() => logger.info('Hello\uFFFD!')).called(1);
        verify(() => logger.err('Error\uFFFD!')).called(1);
      });
    });

    group('macos', () {
      const releaseArtifactUrl = 'https://example.com/sample.app';
      const releasePlatform = ReleasePlatform.macos;

      late Ditto ditto;
      late Open open;

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              adbRef.overrideWith(() => adb),
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              bundletoolRef.overrideWith(() => bundletool),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              dittoRef.overrideWith(() => ditto),
              httpClientRef.overrideWith(() => httpClient),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              openRef.overrideWith(() => open),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
      }

      File setupMacosShorebirdYaml() =>
          File(
              p.join(
                macosAppPath(),
                'Contents',
                'Frameworks',
                'App.framework',
                'Resources',
                'flutter_assets',
                'shorebird.yaml',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('app_id: $appId', flush: true);

      setUp(() {
        ditto = MockDitto();
        open = MockOpen();

        when(() => releaseArtifact.id).thenReturn(macosArtifactId);
        when(() => argResults['platform']).thenReturn(releasePlatform.name);
        when(
          () => artifactManager.downloadWithProgressUpdates(
            any(),
            message: any(named: 'message'),
            outputPath: any(named: 'outputPath'),
          ),
        ).thenAnswer((_) async => File(''));
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => ditto.extract(
            source: any(named: 'source'),
            destination: any(named: 'destination'),
          ),
        ).thenAnswer((_) async {});
        when(
          () => release.platforms,
        ).thenReturn({
          ReleasePlatform.macos: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });
        when(() => releaseArtifact.url).thenReturn(releaseArtifactUrl);
        when(() => releaseArtifact.arch).thenReturn('app');
        platform = platform.copyWith(operatingSystem: NativePlatform.macOS);
        when(
          () => open.newApplication(path: any(named: 'path')),
        ).thenAnswer((_) async => Stream.value(utf8.encode('hello world')));
      });

      group('when querying for release artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: releaseId,
              arch: 'app',
              platform: releasePlatform,
            ),
          ).called(1);
        });
      });

      group('when downloading release artifact fails', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(exception);
        });

        test('logs the failure and throws ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          final arch = releaseArtifact.arch;
          verify(
            () => logger.err(
              'Failed to download the $arch artifact: $exception',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
        });
      });

      group('when extracting release artifact fails', () {
        final exception = Exception('oops');
        setUp(() {
          when(
            () => ditto.extract(
              source: any(named: 'source'),
              destination: any(named: 'destination'),
            ),
          ).thenThrow(exception);
        });

        test('logs the failure and throws ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => logger.err('Failed to download the app artifact: $exception'),
          ).called(1);
          expect(previewDirectory.listSync(recursive: true), isEmpty);
        });
      });

      group('when setting channel on app fails', () {
        test('returns code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => logger.progress('Using stable track')).called(1);
          verify(
            () => progress.fail('Exception: Unable to find shorebird.yaml'),
          ).called(1);
          verifyNever(() => open.newApplication(path: any(named: 'path')));
        });
      });

      group('staging', () {
        late File shorebirdYaml;
        setUp(() {
          when(
            () => argResults['track'],
          ).thenReturn(DeploymentTrack.staging.channel);
          shorebirdYaml = setupMacosShorebirdYaml();
        });

        test('sets channel in shorebird.yaml', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          expect(
            shorebirdYaml.readAsStringSync(),
            equals('''
app_id: $appId
channel: ${DeploymentTrack.staging.channel}
'''),
          );
        });
      });

      group('when process completes with exit code 0', () {
        setUp(setupMacosShorebirdYaml);

        test('completes successfully', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          verify(() => logger.info('hello world')).called(1);
          verify(() => logger.progress('Using stable track')).called(1);
        });
      });

      group('log output', () {
        const rawLogOutput = '''
2025-01-31 10:15:29.807 Df macos_sandbox[33557:2cc3d] [com.apple.network:] networkd_settings_read_from_file initialized networkd settings by reading plist directly

2025-01-31 10:15:29.807 Df macos_sandbox[33557:2cc3d] [com.apple.network:path] nw_path_libinfo_path_check [5E11C960-BB0A-456A-8024-620DAB6CCF17 Hostname#941210b4:0 tcp, legacy-socket, attribution: developer]
        libinfo check path: satisfied (Path is satisfied), interface: en0, ipv4, dns

2025-01-31 10:15:29.808 Df macos_sandbox[33557:2cc12] [dev.shorebird:updater::updater] [shorebird] Reporting successful launch.
2025-01-31 10:15:29.809 Df macos_sandbox[33557:2cc12] (FlutterMacOS) flutter: first café
  (Metal) second
2025-01-31 10:15:29.810 Df macos_sandbox[33557:2cc3d] [com.apple.network:] hidden
=== Messages dropped during live streaming (use `log show` to see what they were)
''';

        setUp(() {
          setupMacosShorebirdYaml();
          when(() => open.newApplication(path: any(named: 'path'))).thenAnswer(
            (_) async => Stream.fromIterable(
              // Small chunks, to split lines and the é.
              utf8.encode(rawLogOutput).map((byte) => [byte]),
            ),
          );
        });

        test('removes noisy lines from log output', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          verify(
            () => logger.info(
              '''[dev.shorebird:updater::updater] [shorebird] Reporting successful launch.''',
            ),
          ).called(1);
          verifyNever(
            () => logger.info(
              any(that: contains('networkd_settings_read_from_file')),
            ),
          );
          verifyNever(
            () =>
                logger.info(any(that: contains('nw_path_libinfo_path_check'))),
          );
        });

        test('hides every line of a filtered entry', () async {
          await runWithOverrides(command.run);

          verifyNever(
            () => logger.info(any(that: contains('libinfo check path'))),
          );
        });

        test('shows every line of an entry that is not filtered', () async {
          await runWithOverrides(command.run);

          verifyInOrder([
            () => logger.info('(FlutterMacOS) flutter: first café'),
            () => logger.info('  (Metal) second'),
          ]);
        });

        test(
          'shows the dropped messages notice after a hidden entry',
          () async {
            await runWithOverrides(command.run);

            verify(
              () => logger.info(any(that: startsWith('=== Messages dropped'))),
            ).called(1);
          },
        );
      });

      group('non-UTF8 handling', () {
        setUp(setupMacosShorebirdYaml);

        test('handles non-UTF8 bytes in log stream without throwing', () async {
          // Create bytes with invalid UTF-8: 0xFF is not valid in UTF-8
          // Simulates a macOS log line with invalid bytes
          final invalidUtf8Bytes = [
            ...utf8.encode(
              '2025-01-31 09:53:22.889 Df app[22535:1d268] [shorebird] Hello',
            ),
            0xFF,
            0x0A, // newline
          ];
          when(() => open.newApplication(path: any(named: 'path'))).thenAnswer(
            (_) async => Stream.value(invalidUtf8Bytes),
          );

          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));
          // The invalid byte should be replaced with the replacement character
          verify(() => logger.info('[shorebird] Hello\uFFFD')).called(1);
        });
      });
    });

    group('windows', () {
      const releaseArtifactUrl = 'https://example.com/Release.zip';
      const releaseArtifactId = 42;

      late File releaseArtifactFile;
      late ReleaseArtifact windowsReleaseArtifact;
      late ShorebirdProcess shorebirdProcess;
      late Process process;
      late Directory windowsReleaseDirectory;
      late Windows windowsMock;
      late LocalAbi abi;

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              abiRef.overrideWith(() => abi),
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              httpClientRef.overrideWith(() => httpClient),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              processRef.overrideWith(() => shorebirdProcess),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
              windowsRef.overrideWith(() => windowsMock),
            },
          ),
        );
      }

      void createShorebirdYaml({Directory? directory, String? channel}) {
        final shorebirdYaml =
            File(
                p.join(
                  (directory ?? windowsReleaseDirectory).path,
                  'data',
                  'flutter_assets',
                  'shorebird.yaml',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync('app_id: $appId', flush: true);
        if (channel != null) {
          shorebirdYaml.writeAsStringSync(
            'channel: $channel',
            flush: true,
            mode: FileMode.append,
          );
        }
      }

      setUp(() {
        shorebirdProcess = MockShorebirdProcess();
        process = MockProcess();
        windowsMock = MockWindows();
        abi = MockAbi();
        when(() => abi.hostArchitecture).thenReturn('x64');
        when(
          () => shorebirdEnv.flutterDirectory,
        ).thenReturn(Directory.systemTemp.createTempSync());

        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        when(
          () => windowsMock.findExecutable(
            releaseDirectory: any(named: 'releaseDirectory'),
            projectName: any(named: 'projectName'),
          ),
        ).thenAnswer((invocation) {
          final dir = invocation.namedArguments[#releaseDirectory] as Directory;
          return dir.listSync().whereType<File>().firstWhere(
            (f) => f.path.endsWith('.exe'),
          );
        });
        windowsReleaseArtifact = MockReleaseArtifact();

        final tempDir = Directory.systemTemp.createTempSync();
        releaseArtifactFile = File(p.join(tempDir.path, 'Release.zip'));

        windowsReleaseDirectory = Directory(
          p.join(
            previewDirectory.path,
            'windows_${releaseVersion}_$releaseArtifactId.exe',
          ),
        );

        when(
          () => process.stdout,
        ).thenAnswer((_) => Stream.value(utf8.encode('hello world')));
        when(
          () => process.stderr,
        ).thenAnswer((_) => Stream.value(utf8.encode('hello error')));
        when(
          () => process.exitCode,
        ).thenAnswer((_) => exitAfterOutput());

        when(
          () => shorebirdProcess.start(any(), any()),
        ).thenAnswer((_) async => process);

        when(() => windowsReleaseArtifact.id).thenReturn(releaseArtifactId);
        when(() => windowsReleaseArtifact.url).thenReturn(releaseArtifactUrl);
        when(() => windowsReleaseArtifact.arch).thenReturn('app');

        when(
          () => release.platforms,
        ).thenReturn({
          ReleasePlatform.windows: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: any(named: 'platform'),
          ),
        ).thenAnswer((_) async => windowsReleaseArtifact);
      });

      group('when getting release artifact fails', () {
        setUp(() {
          when(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));
        });

        test('propagates the ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: appId,
              releaseId: releaseId,
              arch: primaryWindowsReleaseArtifactArch,
              platform: ReleasePlatform.windows,
            ),
          ).called(1);
        });
      });

      group('when downloading release artifact fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(Exception('oops'));
        });

        test('logs the failure, removes the partial download, and throws '
            'ProcessExit', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verify(
            () => artifactManager.downloadWithProgressUpdates(
              Uri.parse(releaseArtifactUrl),
              message: 'Downloading app',
              outputPath: any(
                named: 'outputPath',
                that: startsWith(previewDirectory.path),
              ),
            ),
          ).called(1);
          verify(
            () => logger.err(
              'Failed to download the app artifact: Exception: oops',
            ),
          ).called(1);
          verify(
            () => logger.info('Re-run the command to try the download again.'),
          ).called(1);
          // Nothing should be left behind that a later run would treat as a
          // cached artifact.
          expect(previewDirectory.listSync(recursive: true), isEmpty);
        });
      });

      group('when setting channel on app fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => releaseArtifactFile);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((invocation) async {
            final outDirectory =
                invocation.namedArguments[#outputDirectory] as Directory;
            File(
              p.join(outDirectory.path, 'runner.exe'),
            ).createSync(recursive: true);
          });
        });

        test('returns code 70', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.software.code));
          verify(() => logger.progress('Using stable track')).called(1);
          verify(
            () => progress.fail('Exception: Unable to find shorebird.yaml'),
          ).called(1);
          verifyNever(() => shorebirdProcess.start(any(), any()));
        });
      });

      group('when preview artifact is not cached', () {
        setUp(() {
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => releaseArtifactFile);
          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer((invocation) async {
            final outDirectory =
                invocation.namedArguments[#outputDirectory] as Directory;
            File(
              p.join(outDirectory.path, 'runner.exe'),
            ).createSync(recursive: true);
            createShorebirdYaml(directory: outDirectory);
          });
        });

        test('downloads and launches artifact', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          verify(
            () => artifactManager.downloadWithProgressUpdates(
              Uri.parse(releaseArtifactUrl),
              message: 'Downloading app',
              outputPath: any(
                named: 'outputPath',
                that: startsWith(previewDirectory.path),
              ),
            ),
          ).called(1);
          verify(
            () => shorebirdProcess.start(any(that: endsWith('runner.exe')), []),
          ).called(1);
          verify(() => logger.info('hello world')).called(1);
          verify(() => logger.err('hello error')).called(1);
          verify(() => logger.progress('Using stable track')).called(1);
        });
      });

      group('when preview artifact is cached', () {
        setUp(() {
          File(
            p.join(windowsReleaseDirectory.path, 'runner.exe'),
          ).createSync(recursive: true);
          createShorebirdYaml();
        });

        test('launches cached artifact', () async {
          final result = await runWithOverrides(command.run);
          expect(result, equals(ExitCode.success.code));

          verifyNever(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          );
          verify(
            () => shorebirdProcess.start(any(that: endsWith('runner.exe')), []),
          ).called(1);
          verify(() => logger.info('hello world')).called(1);
          verify(() => logger.err('hello error')).called(1);
        });
      });

      group('on an arm64 machine', () {
        setUp(() {
          when(() => abi.hostArchitecture).thenReturn('arm64');
          File(
            p.join(windowsReleaseDirectory.path, 'runner.exe'),
          ).createSync(recursive: true);
          createShorebirdYaml();
        });

        test('runs the arm64 build when the release has one', () async {
          when(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'win_archive_arm64',
              platform: ReleasePlatform.windows,
            ),
          ).thenAnswer((_) async => windowsReleaseArtifact);

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'win_archive_arm64',
              platform: ReleasePlatform.windows,
            ),
          ).called(1);
        });

        test('runs the x64 build when the release has no arm64 one', () async {
          when(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => null);

          final result = await runWithOverrides(command.run);

          expect(result, equals(ExitCode.success.code));
          verify(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: primaryWindowsReleaseArtifactArch,
              platform: ReleasePlatform.windows,
            ),
          ).called(1);
        });
      });

      test('handles non-UTF8 bytes in output without throwing', () async {
        File(
          p.join(windowsReleaseDirectory.path, 'runner.exe'),
        ).createSync(recursive: true);
        createShorebirdYaml();
        // Create byte sequences with invalid UTF-8: 0xFF is not valid in UTF-8
        // "Hello" + 0xFF + "!" for stdout, "Error" + 0xFF + "!" for stderr
        when(
          () => process.stdout,
        ).thenAnswer(
          (_) => Stream.value([0x48, 0x65, 0x6C, 0x6C, 0x6F, 0xFF, 0x21]),
        );
        when(
          () => process.stderr,
        ).thenAnswer(
          (_) => Stream.value([0x45, 0x72, 0x72, 0x6F, 0x72, 0xFF, 0x21]),
        );

        final result = await runWithOverrides(command.run);
        expect(result, equals(ExitCode.success.code));
        // The invalid bytes should be replaced with the replacement character
        verify(() => logger.info('Hello\uFFFD!')).called(1);
        verify(() => logger.err('Error\uFFFD!')).called(1);
      });
    });

    group('when no platform is specified', () {
      const iosReleaseArtifactUrl = 'https://example.com/runner.app';
      const macosReleaseArtifactUrl = 'https://example.com/sample.app';
      late Devicectl devicectl;
      late IOSDeploy iosDeploy;

      const androidReleaseArtifactUrl = 'https://example.com/release.aab';
      const androidPackageName = 'com.example.app';

      late ReleaseArtifact iosReleaseArtifact;
      late ReleaseArtifact androidReleaseArtifact;
      late ReleaseArtifact macosReleaseArtifact;

      late Adb adb;
      late Bundletool bundletool;
      late Process process;

      R runWithOverrides<R>(R Function() body) {
        return HttpOverrides.runZoned(
          () => runScoped(
            body,
            values: {
              adbRef.overrideWith(() => adb),
              artifactManagerRef.overrideWith(() => artifactManager),
              authRef.overrideWith(() => auth),
              bundletoolRef.overrideWith(() => bundletool),
              cacheRef.overrideWith(() => cache),
              codePushClientWrapperRef.overrideWith(
                () => codePushClientWrapper,
              ),
              devicectlRef.overrideWith(() => devicectl),
              httpClientRef.overrideWith(() => httpClient),
              iosDeployRef.overrideWith(() => iosDeploy),
              loggerRef.overrideWith(() => logger),
              platformRef.overrideWith(() => platform),
              shorebirdEnvRef.overrideWith(() => shorebirdEnv),
              shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
            },
          ),
        );
      }

      setUp(() {
        adb = MockAdb();
        bundletool = MockBundleTool();
        process = MockProcess();
        devicectl = MockDevicectl();
        iosDeploy = MockIOSDeploy();
        iosReleaseArtifact = MockReleaseArtifact();
        androidReleaseArtifact = MockReleaseArtifact();
        macosReleaseArtifact = MockReleaseArtifact();

        when(() => appleDevice.name).thenReturn('iPhone 12');
        when(() => appleDevice.udid).thenReturn('12345678-1234567890ABCDEF');
        when(
          () => artifactManager.downloadWithProgressUpdates(
            any(),
            message: any(named: 'message'),
            outputPath: any(named: 'outputPath'),
          ),
        ).thenAnswer((_) async => File(''));
        when(
          () => artifactManager.extractZip(
            zipFile: any(named: 'zipFile'),
            outputDirectory: any(named: 'outputDirectory'),
          ),
        ).thenAnswer((_) async {});

        when(
          () => devicectl.deviceForLaunch(deviceId: any(named: 'deviceId')),
        ).thenAnswer((_) async => null);
        when(
          () => devicectl.listAllIosDevices(),
        ).thenAnswer((_) async => []);
        when(
          () => devicectl.installAndLaunchApp(
            runnerAppDirectory: any(named: 'runnerAppDirectory'),
            device: any(named: 'device'),
          ),
        ).thenAnswer((_) async => ExitCode.success.code);
        when(() => iosDeploy.installIfNeeded()).thenAnswer((_) async {});
        when(
          () => iosDeploy.installAndLaunchApp(
            bundlePath: any(named: 'bundlePath'),
            deviceId: any(named: 'deviceId'),
          ),
        ).thenAnswer((_) async => ExitCode.success.code);
        when(() => release.platforms).thenReturn({
          ReleasePlatform.android: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });

        when(() => iosReleaseArtifact.id).thenReturn(iosArtifactId);
        when(() => iosReleaseArtifact.url).thenReturn(iosReleaseArtifactUrl);

        when(() => macosReleaseArtifact.id).thenReturn(macosArtifactId);
        when(
          () => macosReleaseArtifact.url,
        ).thenReturn(macosReleaseArtifactUrl);

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: ReleasePlatform.ios,
          ),
        ).thenAnswer((_) async => iosReleaseArtifact);

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: ReleasePlatform.macos,
          ),
        ).thenAnswer((_) async => macosReleaseArtifact);

        when(() => androidReleaseArtifact.id).thenReturn(androidArtifactId);
        when(
          () => androidReleaseArtifact.url,
        ).thenReturn(androidReleaseArtifactUrl);

        when(
          () => codePushClientWrapper.getReleaseArtifact(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: any(named: 'arch'),
            platform: ReleasePlatform.android,
          ),
        ).thenAnswer((_) async => androidReleaseArtifact);

        platform = platform.copyWith(operatingSystem: NativePlatform.macOS);
      });

      group('when the user chooses ios at the prompt', () {
        setUp(() {
          when(
            () => logger.chooseOne<String>(
              'Which platform would you like to preview?',
              choices: any(named: 'choices'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(ReleasePlatform.ios.displayName);

          setupIOSShorebirdYaml()
            ..createSync(recursive: true)
            ..writeAsStringSync('app_id: $appId', flush: true);

          when(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async => ExitCode.success.code);
        });

        test('exits with success and calls install and launch app', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verify(
            () => iosDeploy.installAndLaunchApp(
              bundlePath: any(named: 'bundlePath'),
              deviceId: any(named: 'deviceId'),
            ),
          ).called(1);
        });

        group('when the android release is not sideloadable', () {
          setUp(() {
            final releaseWithAllPlatforms = MockRelease();
            when(() => releaseWithAllPlatforms.id).thenReturn(releaseId);
            when(
              () => releaseWithAllPlatforms.version,
            ).thenReturn(releaseVersion);
            when(() => releaseWithAllPlatforms.platforms).thenReturn({
              ReleasePlatform.ios: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
              ReleasePlatform.android: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            });
            when(
              () => release.platforms,
            ).thenReturn({
              ReleasePlatform.ios: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            });
            when(
              () => codePushClientWrapper.getReleases(
                appId: any(named: 'appId'),
                sideloadableOnly: true,
              ),
            ).thenAnswer((_) async => [release]);
            when(
              () =>
                  codePushClientWrapper.getReleases(appId: any(named: 'appId')),
            ).thenAnswer((_) async => [releaseWithAllPlatforms]);
          });

          test('warns about the platform and goes directly to iOS', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));

            verify(
              () => logger.warn(
                '''The ${ReleasePlatform.android.displayName} artifact for this release is not previewable.''',
              ),
            ).called(1);
          });
        });
      });

      group('when the user chooses android at the prompt', () {
        const deviceId = '1234';

        setUp(() async {
          when(
            () => logger.chooseOne<String>(
              'Which platform would you like to preview?',
              choices: any(named: 'choices'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(ReleasePlatform.android.displayName);

          when(
            () => artifactManager.extractZip(
              zipFile: any(named: 'zipFile'),
              outputDirectory: any(named: 'outputDirectory'),
            ),
          ).thenAnswer(setupAndroidShorebirdYaml);

          when(() => argResults['device-id']).thenReturn(deviceId);

          when(
            () => bundletool.getPackageName(any()),
          ).thenAnswer((_) async => androidPackageName);
          when(
            () => bundletool.buildApks(
              bundle: any(named: 'bundle'),
              output: any(named: 'output'),
            ),
          ).thenAnswer((_) async {});
          when(
            () => bundletool.installApks(
              apks: any(named: 'apks'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async {});
          when(
            () => adb.uninstallApp(
              package: any(named: 'package'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async {});
          when(
            () => adb.startApp(
              package: any(named: 'package'),
              deviceId: any(named: 'deviceId'),
            ),
          ).thenAnswer((_) async {});
          when(
            () => adb.latestLogTimestamp(deviceId: any(named: 'deviceId')),
          ).thenAnswer((_) async => '01-01 00:00:00.000');
          when(
            () => adb.logcat(
              filter: any(named: 'filter'),
              deviceId: any(named: 'deviceId'),
              since: any(named: 'since'),
            ),
          ).thenAnswer((_) async => process);
          when(() => process.stdout).thenAnswer((_) => const Stream.empty());
          when(() => process.stderr).thenAnswer((_) => const Stream.empty());
          when(() => releaseArtifact.url).thenReturn(androidReleaseArtifactUrl);
          when(
            () => process.exitCode,
          ).thenAnswer((_) async => ExitCode.success.code);

          await createAabFile(channel: null);
        });

        test('exits with success and calls install and launch app', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));

          verify(
            () => adb.uninstallApp(
              package: androidPackageName,
              deviceId: deviceId,
            ),
          ).called(1);
          verify(
            () => bundletool.installApks(
              apks: any(named: 'apks'),
              deviceId: deviceId,
            ),
          ).called(1);
        });

        group('when the ios release is not sideloadable', () {
          setUp(() {
            final releaseWithAllPlatforms = MockRelease();
            when(() => releaseWithAllPlatforms.id).thenReturn(releaseId);
            when(
              () => releaseWithAllPlatforms.version,
            ).thenReturn(releaseVersion);
            when(() => releaseWithAllPlatforms.platforms).thenReturn({
              ReleasePlatform.ios: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
              ReleasePlatform.android: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            });
            when(
              () => release.platforms,
            ).thenReturn({
              ReleasePlatform.android: const ReleasePlatformDetails(
                status: ReleaseStatus.active,
              ),
            });
            when(
              () => codePushClientWrapper.getReleases(
                appId: any(named: 'appId'),
                sideloadableOnly: true,
              ),
            ).thenAnswer((_) async => [release]);
            when(
              () =>
                  codePushClientWrapper.getReleases(appId: any(named: 'appId')),
            ).thenAnswer((_) async => [releaseWithAllPlatforms]);
          });

          test('warns about it not being previewable', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));

            verify(
              () => logger.warn(
                '''The ${ReleasePlatform.ios.displayName} artifact for this release is not previewable.''',
              ),
            ).called(1);
          });
        });
      });
    });

    group('downloadAndExtractIfNeeded', () {
      const artifactUrl = 'https://example.com/archive.zip';

      setUp(() {
        when(() => releaseArtifact.id).thenReturn(99);
        when(() => releaseArtifact.arch).thenReturn('app');
        when(() => releaseArtifact.url).thenReturn(artifactUrl);
      });

      test(
        'stages download and extraction under parent before renaming into '
        'target path',
        () async {
          final targetDir = Directory(
            p.join(previewDirectory.path, 'nested', 'linux_1.2.3_99'),
          );
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((invocation) async {
            final outputPath = invocation.namedArguments[#outputPath] as String;
            final archive = File(outputPath)..writeAsStringSync('zip');
            expect(archive.parent.parent.path, equals(targetDir.parent.path));
            expect(
              p.basename(archive.parent.path),
              startsWith(Cache.releaseArtifactDownloadPrefix),
            );
            expect(targetDir.existsSync(), isFalse);
            return archive;
          });

          await runWithOverrides(
            () => command.downloadAndExtractIfNeeded(
              artifact: releaseArtifact,
              outputDirectory: targetDir,
              extract: (archive, stagedDir) async {
                expect(archive.readAsStringSync(), equals('zip'));
                expect(
                  stagedDir.parent.parent.path,
                  equals(targetDir.parent.path),
                );
                expect(
                  p.basename(stagedDir.parent.path),
                  startsWith(Cache.releaseArtifactDownloadPrefix),
                );
                expect(targetDir.existsSync(), isFalse);
                File(
                  p.join(stagedDir.path, 'binary'),
                ).writeAsStringSync('extracted');
              },
            ),
          );

          expect(
            File(p.join(targetDir.path, 'binary')).readAsStringSync(),
            equals('extracted'),
          );
          expect(
            targetDir.parent.listSync().map((e) => e.path).toList(),
            equals([targetDir.path]),
          );
        },
      );

      test(
        'replaces an empty pre-existing directory instead of treating it as '
        'cached',
        () async {
          final targetDir = Directory(
            p.join(previewDirectory.path, 'linux_1.2.3_99'),
          )..createSync(recursive: true);
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((invocation) async {
            final outputPath = invocation.namedArguments[#outputPath] as String;
            return File(outputPath)..writeAsStringSync('zip');
          });

          await runWithOverrides(
            () => command.downloadAndExtractIfNeeded(
              artifact: releaseArtifact,
              outputDirectory: targetDir,
              extract: (_, stagedDir) async {
                File(
                  p.join(stagedDir.path, 'binary'),
                ).writeAsStringSync('fresh');
              },
            ),
          );

          expect(
            File(p.join(targetDir.path, 'binary')).readAsStringSync(),
            equals('fresh'),
          );
          expect(
            previewDirectory.listSync().map((e) => e.path).toList(),
            equals([targetDir.path]),
          );
        },
      );

      test(
        'keeps target directory when populated concurrently before rename',
        () async {
          final targetDir = Directory(
            p.join(previewDirectory.path, 'linux_1.2.3_99'),
          );
          when(
            () => artifactManager.downloadWithProgressUpdates(
              any(),
              message: any(named: 'message'),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((invocation) async {
            final outputPath = invocation.namedArguments[#outputPath] as String;
            return File(outputPath)..writeAsStringSync('zip');
          });

          await runWithOverrides(
            () => command.downloadAndExtractIfNeeded(
              artifact: releaseArtifact,
              outputDirectory: targetDir,
              extract: (_, stagedDir) async {
                File(
                  p.join(stagedDir.path, 'binary'),
                ).writeAsStringSync('ours');
                File(p.join(targetDir.path, 'binary'))
                  ..createSync(recursive: true)
                  ..writeAsStringSync('concurrent');
              },
            ),
          );

          expect(
            File(p.join(targetDir.path, 'binary')).readAsStringSync(),
            equals('concurrent'),
          );
          expect(
            previewDirectory.listSync().map((e) => e.path).toList(),
            equals([targetDir.path]),
          );
        },
      );
    });
  });

  group('assertPreviewableReleases', () {
    late ShorebirdLogger logger;

    R runWithOverrides<R>(R Function() body) {
      return HttpOverrides.runZoned(
        () => runScoped(body, values: {loggerRef.overrideWith(() => logger)}),
      );
    }

    setUp(() {
      logger = MockShorebirdLogger();
    });

    test('warns about non-previewable platforms', () {
      final releaseWithAllPlatforms = MockRelease();
      final release = MockRelease();

      when(() => releaseWithAllPlatforms.platforms).thenReturn({
        ReleasePlatform.android: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.ios: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.linux: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.macos: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.windows: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
      });

      when(() => release.platforms).thenReturn({
        ReleasePlatform.android: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.linux: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
        ReleasePlatform.windows: const ReleasePlatformDetails(
          status: ReleaseStatus.active,
        ),
      });

      runWithOverrides(
        () => assertPreviewableReleases(
          releaseWithAllPlatforms: releaseWithAllPlatforms,
          release: release,
          targetPlatform: null,
        ),
      );
      verify(
        () => logger.warn(
          '''The ${ReleasePlatform.ios.displayName} artifact for this release is not previewable.''',
        ),
      ).called(1);
      verify(
        () => logger.warn(
          '''The ${ReleasePlatform.macos.displayName} artifact for this release is not previewable.''',
        ),
      ).called(1);

      verifyNever(
        () => logger.warn(
          '''The ${ReleasePlatform.android.displayName} artifact for this release is not previewable.''',
        ),
      );
      verifyNever(
        () => logger.warn(
          '''The ${ReleasePlatform.linux.displayName} artifact for this release is not previewable.''',
        ),
      );
      verifyNever(
        () => logger.warn(
          '''The ${ReleasePlatform.windows.displayName} artifact for this release is not previewable.''',
        ),
      );
    });

    test(
      'exits early when user explicitly specifies a non-previewable platform',
      () async {
        final releaseWithAllPlatforms = MockRelease();
        final release = MockRelease();

        when(() => releaseWithAllPlatforms.platforms).thenReturn({
          ReleasePlatform.android: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.ios: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.linux: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.macos: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.windows: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });

        when(() => release.platforms).thenReturn({
          ReleasePlatform.android: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.linux: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
          ReleasePlatform.windows: const ReleasePlatformDetails(
            status: ReleaseStatus.active,
          ),
        });
        expect(
          () => runWithOverrides(
            () => assertPreviewableReleases(
              releaseWithAllPlatforms: releaseWithAllPlatforms,
              release: release,
              targetPlatform: ReleasePlatform.ios,
            ),
          ),
          throwsA(
            isA<ProcessExit>().having(
              (e) => e.exitCode,
              'exitCode',
              ExitCode.software.code,
            ),
          ),
        );
        verify(
          () => logger.err(
            '''The ${ReleasePlatform.ios.displayName} artifact for this release is not previewable.''',
          ),
        ).called(1);

        verifyNever(
          () => logger.warn(
            '''The ${ReleasePlatform.macos.displayName} artifact for this release is not previewable.''',
          ),
        );
        verifyNever(
          () => logger.warn(
            '''The ${ReleasePlatform.android.displayName} artifact for this release is not previewable.''',
          ),
        );
        verifyNever(
          () => logger.warn(
            '''The ${ReleasePlatform.linux.displayName} artifact for this release is not previewable.''',
          ),
        );
        verifyNever(
          () => logger.warn(
            '''The ${ReleasePlatform.windows.displayName} artifact for this release is not previewable.''',
          ),
        );
      },
    );
  });
}

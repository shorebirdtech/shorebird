import 'dart:io' hide Platform;

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:checked_yaml/checked_yaml.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/android_sdk.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/init_command.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/apple/apple.dart';
import 'package:shorebird_cli/src/pubspec_editor.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(InitCommand, () {
    const version = '1.2.3';
    const appId = 'test_app_id';
    const appName = 'test_app_name';
    const app = App(id: appId, displayName: appName);
    const pubspecYamlContent =
        '''
name: $appName
version: $version
environment:
  sdk: ">=2.19.0 <3.0.0"''';
    const organizationId = 123;

    late AndroidSdk androidSdk;
    late ArgResults argResults;
    late Doctor doctor;
    late Gradlew gradlew;
    late Java java;
    late CodePushClientWrapper codePushClientWrapper;
    late File shorebirdYamlFile;
    late ShorebirdYaml shorebirdYaml;
    late Directory projectRoot;
    late File pubspecYamlFile;
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late Progress progress;
    late PubspecEditor pubspecEditor;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdValidator shorebirdValidator;
    late Apple apple;
    late InitCommand command;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          androidSdkRef.overrideWith(() => androidSdk),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          doctorRef.overrideWith(() => doctor),
          gradlewRef.overrideWith(() => gradlew),
          appleRef.overrideWith(() => apple),
          isJsonModeRef.overrideWith(() => false),
          javaRef.overrideWith(() => java),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          processRef.overrideWith(() => process),
          pubspecEditorRef.overrideWith(() => pubspecEditor),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(ApplePlatform.ios);
      registerFallbackValue(MockDirectory());
    });

    setUp(() {
      androidSdk = MockAndroidSdk();
      argResults = MockArgResults();
      doctor = MockDoctor();
      gradlew = MockGradlew();
      java = MockJava();
      codePushClientWrapper = MockCodePushClientWrapper();
      apple = MockApple();
      shorebirdYaml = MockShorebirdYaml();
      shorebirdYamlFile = MockFile();
      pubspecYamlFile = MockFile();
      projectRoot = Directory.systemTemp.createTempSync();
      pubspecEditor = MockPubspecEditor();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform(operatingSystem: NativePlatform.macOS);
      progress = MockProgress();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdValidator = MockShorebirdValidator();

      when(() => codePushClientWrapper.getOrganizationMemberships()).thenAnswer(
        (_) async => [
          OrganizationMembership(
            role: Role.owner,
            organization: organizationForTest(id: organizationId),
          ),
        ],
      );
      when(
        () => codePushClientWrapper.findAppOrganization(
          appId: any(named: 'appId'),
          memberships: any(named: 'memberships'),
        ),
      ).thenAnswer(
        (_) async => OrganizationMembership(
          role: Role.owner,
          organization: organizationForTest(id: organizationId),
        ),
      );
      when(
        () => codePushClientWrapper.createApp(
          appName: any(named: 'appName'),
          organizationId: any(named: 'organizationId'),
        ),
      ).thenAnswer((_) async => app);
      when(
        () => doctor.runValidators(any(), applyFixes: any(named: 'applyFixes')),
      ).thenAnswer((_) async => {});
      when(() => doctor.initAndDoctorValidators).thenReturn([]);
      when(() => androidSdk.path).thenReturn('/android/sdk');
      when(() => java.version).thenReturn('openjdk version "17.0.1"');
      when(
        () => gradlew.isDaemonAvailable(any()),
      ).thenAnswer((_) async => true);
      when(
        () => shorebirdEnv.getShorebirdYamlFile(cwd: any(named: 'cwd')),
      ).thenReturn(shorebirdYamlFile);
      when(() => shorebirdYamlFile.existsSync()).thenReturn(false);
      when(
        () => shorebirdEnv.getPubspecYamlFile(cwd: any(named: 'cwd')),
      ).thenReturn(pubspecYamlFile);
      when(() => shorebirdEnv.getFlutterProjectRoot()).thenReturn(projectRoot);
      when(
        () => pubspecYamlFile.readAsStringSync(),
      ).thenReturn(pubspecYamlContent);
      when(
        () => pubspecYamlFile.uri,
      ).thenReturn(File(p.join('pubspec.yaml')).uri);
      when(
        () => logger.prompt(
          any(),
          defaultValue: any(named: 'defaultValue'),
          hint: any(named: 'hint'),
        ),
      ).thenReturn(appName);
      when(() => logger.progress(any())).thenReturn(progress);
      when(() => gradlew.productFlavors(any())).thenAnswer((_) async => {});
      when(() => shorebirdEnv.hasPubspecYaml).thenReturn(true);
      when(
        () => shorebirdEnv.getPubspecYaml(),
      ).thenReturn(Pubspec.parse(pubspecYamlContent));
      when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(false);
      when(() => shorebirdEnv.pubspecContainsShorebirdYaml).thenReturn(false);
      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
        ),
      ).thenAnswer((_) async {});
      when(
        () => apple.flavors(platform: any(named: 'platform')),
      ).thenReturn(null);

      command = runWithOverrides(InitCommand.new)
        ..testArgResults = argResults
        ..testRunner = usageRunner();
    });

    test('exits when validation fails', () async {
      final exception = ValidationFailedException();
      when(
        () => shorebirdValidator.validatePreconditions(
          checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
        ),
      ).thenThrow(exception);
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

    test('throws no input error when pubspec.yaml is not found.', () async {
      when(() => shorebirdEnv.hasPubspecYaml).thenReturn(false);
      final exitCode = await runWithOverrides(command.run);
      verify(
        () => logger.err('''
Could not find a "pubspec.yaml".
Please make sure you are running "shorebird init" from within your Flutter project.
'''),
      ).called(1);
      expect(exitCode, ExitCode.noInput.code);
    });

    test('throws software error when pubspec.yaml is malformed.', () async {
      final exception = Exception('oops');
      when(() => shorebirdEnv.hasPubspecYaml).thenThrow(exception);
      final exitCode = await runWithOverrides(command.run);
      verify(
        () => logger.err('Error parsing "pubspec.yaml": $exception'),
      ).called(1);
      expect(exitCode, ExitCode.software.code);
    });

    test('throws software error when shorebird.yaml already exists', () async {
      when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
      final exitCode = await runWithOverrides(command.run);
      verify(
        () => logger.err(
          'A "shorebird.yaml" file already exists and seems up-to-date.',
        ),
      ).called(1);
      verify(
        () => logger.info(
          '''If you want to reinitialize Shorebird, please run ${lightCyan.wrap('shorebird init --force')}.''',
        ),
      ).called(1);
      expect(exitCode, ExitCode.software.code);
    });

    test(
      'reports an up-to-date shorebird.yaml before checking roles',
      () async {
        when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
        when(
          () => codePushClientWrapper.getOrganizationMemberships(),
        ).thenAnswer(
          (_) async => [
            OrganizationMembership(
              role: Role.viewer,
              organization: organizationForTest(id: organizationId),
            ),
          ],
        );
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.software.code);
        verify(
          () => logger.err(
            'A "shorebird.yaml" file already exists and seems up-to-date.',
          ),
        ).called(1);
        verifyNever(
          () => logger.err(
            'You cannot create apps in any of your organizations.',
          ),
        );
      },
    );

    test(
      'shows up-to-date error when yaml exists without flavors '
      'and no flavors detected',
      () async {
        when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
        when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
        when(() => shorebirdYaml.appId).thenReturn(appId);
        when(() => shorebirdYaml.flavors).thenReturn(null);
        // Default setUp has no product flavors (gradlew returns empty set).
        final exitCode = await runWithOverrides(command.run);
        verify(
          () => logger.err(
            'A "shorebird.yaml" file already exists and seems up-to-date.',
          ),
        ).called(1);
        expect(exitCode, ExitCode.software.code);
      },
    );

    test(
      'shows up-to-date error when yaml exists with flavors '
      'and no new flavors detected',
      () async {
        when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
        when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
        when(() => shorebirdYaml.appId).thenReturn(appId);
        when(() => shorebirdYaml.flavors).thenReturn({'dev': 'id-1'});
        when(
          () => gradlew.productFlavors(any()),
        ).thenAnswer((_) async => {'dev'});
        final exitCode = await runWithOverrides(command.run);
        verify(
          () => logger.err(
            'A "shorebird.yaml" file already exists and seems up-to-date.',
          ),
        ).called(1);
        expect(exitCode, ExitCode.software.code);
      },
    );

    test('does not prompt for name when unable to accept user input', () async {
      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
      await runWithOverrides(command.run);
      verifyNever(
        () => logger.prompt(
          any(),
          defaultValue: any(named: 'defaultValue'),
          hint: any(named: 'hint'),
        ),
      );
      verify(
        () => codePushClientWrapper.createApp(
          appName: appName,
          organizationId: organizationId,
        ),
      ).called(1);
    });

    test('does not prompt for name when --force', () async {
      when(() => argResults['force']).thenReturn(true);
      await runWithOverrides(command.run);
      verifyNever(
        () => logger.prompt(
          any(),
          defaultValue: any(named: 'defaultValue'),
          hint: any(named: 'hint'),
        ),
      );
      verify(
        () => codePushClientWrapper.createApp(
          appName: appName,
          organizationId: organizationId,
        ),
      ).called(1);
    });

    test('--force overwrites existing shorebird.yaml', () async {
      when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
      when(() => argResults['force']).thenReturn(true);
      final exitCode = await runWithOverrides(command.run);
      verifyNever(
        () => logger.err(
          'A "shorebird.yaml" file already exists and seems up-to-date.',
        ),
      );
      expect(exitCode, ExitCode.success.code);
      verify(
        () => shorebirdYamlFile.writeAsStringSync(
          any(that: contains('app_id: $appId')),
        ),
      ).called(1);
    });

    test('gracefully handles missing android project exceptions', () async {
      when(
        () => gradlew.isDaemonAvailable(any()),
      ).thenThrow(const MissingAndroidProjectException(''));
      final exitCode = await runWithOverrides(command.run);
      expect(exitCode, ExitCode.success.code);
      verifyNever(() => gradlew.startDaemon(any()));
    });

    group('when the project has an android directory', () {
      setUp(() {
        Directory(p.join(projectRoot.path, 'android')).createSync();
      });

      test('detects android flavors when the SDK and Java are found', () async {
        when(
          () => gradlew.productFlavors(any()),
        ).thenAnswer((_) async => {'dev'});
        when(() => argResults['force']).thenReturn(true);
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verify(() => gradlew.productFlavors(projectRoot.path)).called(1);
        verifyNever(() => logger.warn(any()));
      });

      test('skips android flavor detection without an Android SDK', () async {
        when(() => androidSdk.path).thenReturn(null);
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verify(
          () => logger.warn(
            any(
              that: allOf(
                contains(
                  'Skipping Android flavor detection: '
                  'no Android SDK found (set ANDROID_HOME if you have one).',
                ),
                contains('shorebird init'),
              ),
            ),
          ),
        ).called(1);
        verifyNever(() => gradlew.isDaemonAvailable(any()));
        verifyNever(() => gradlew.startDaemon(any()));
        verifyNever(() => gradlew.productFlavors(any()));
      });

      test('uses the SDK in local.properties', () async {
        when(() => androidSdk.path).thenReturn(null);
        final sdkDir = Directory.systemTemp.createTempSync();
        File(
          p.join(projectRoot.path, 'android', 'local.properties'),
        ).writeAsStringSync('flutter.sdk=/flutter\nsdk.dir=${sdkDir.path}\n');
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verifyNever(() => logger.warn(any()));
        verify(() => gradlew.productFlavors(projectRoot.path)).called(1);
      });

      test('skips android flavors when local.properties has no SDK', () async {
        when(() => androidSdk.path).thenReturn(null);
        File(
          p.join(projectRoot.path, 'android', 'local.properties'),
        ).writeAsStringSync('sdk.dir=${p.join(projectRoot.path, 'nope')}\n');
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verify(() => logger.warn(any())).called(1);
        verifyNever(() => gradlew.productFlavors(any()));
      });

      test('leaves a JAVA_HOME without java to gradlew', () async {
        when(() => java.version).thenThrow(const ProcessException('java', []));
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verifyNever(() => logger.warn(any()));
        verify(() => gradlew.productFlavors(projectRoot.path)).called(1);
      });

      test('skips android flavor detection when Java does not run', () async {
        when(() => java.version).thenReturn(null);
        when(
          () => apple.flavors(platform: ApplePlatform.ios),
        ).thenReturn({'dev'});
        when(() => argResults['force']).thenReturn(true);
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, ExitCode.success.code);
        verify(
          () => logger.warn(
            any(
              that: contains(
                'Skipping Android flavor detection: no Java runtime found.',
              ),
            ),
          ),
        ).called(1);
        verifyNever(() => gradlew.isDaemonAvailable(any()));
        verifyNever(() => gradlew.productFlavors(any()));
        // iOS flavors are still detected.
        verify(() => logger.info('  - dev')).called(1);
      });
    });

    test('throws when unable to initialize gradle wrapper', () async {
      when(() => gradlew.isDaemonAvailable(any())).thenThrow(Exception('oops'));
      final exitCode = await runWithOverrides(command.run);
      expect(exitCode, ExitCode.software.code);
      verifyNever(() => gradlew.startDaemon(any()));
      verify(
        () => logger.err('Unable to initialize gradlew: Exception: oops'),
      ).called(1);
      verify(
        () => logger.info(
          '''Fix the Gradle error above (run ${lightCyan.wrap('./gradlew --status')} in the android directory to reproduce it), then re-run "shorebird init".''',
        ),
      ).called(1);
    });

    test('starts gradle daemon if needed and throws on error', () async {
      when(
        () => gradlew.isDaemonAvailable(any()),
      ).thenAnswer((_) async => false);
      when(() => gradlew.startDaemon(any())).thenThrow(Exception('oops'));
      final exitCode = await runWithOverrides(command.run);
      expect(exitCode, ExitCode.software.code);
      verify(() => gradlew.startDaemon(projectRoot.path)).called(1);
      verify(
        () => logger.err('Unable to start the gradle daemon: Exception: oops'),
      ).called(1);
      verify(
        () => logger.info(
          '''Fix the Gradle error above (run ${lightCyan.wrap('./gradlew --daemon')} in the android directory to reproduce it), then re-run "shorebird init".''',
        ),
      ).called(1);
    });

    test('starts gradle daemon if needed and streams logs', () async {
      when(
        () => gradlew.isDaemonAvailable(any()),
      ).thenAnswer((_) async => false);
      when(() => gradlew.startDaemon(any())).thenAnswer((_) async {});
      final exitCode = await runWithOverrides(command.run);
      expect(exitCode, ExitCode.success.code);
      verify(() => gradlew.startDaemon(projectRoot.path)).called(1);
      verify(() => gradlew.isDaemonAvailable(projectRoot.path)).called(1);
    });

    test('fails when an error occurs while extracting flavors', () async {
      final exception = Exception('oops');
      when(() => gradlew.productFlavors(any())).thenThrow(exception);
      final exitCode = await runWithOverrides(command.run);
      verify(() => logger.progress('Detecting product flavors')).called(1);
      verify(
        () => logger.err('Unable to detect product flavors.\n$exception'),
      ).called(1);
      verify(
        () => logger.info(
          '''Fix the build error above (run ${lightCyan.wrap('./gradlew app:tasks --all')} in the android directory to reproduce it), then re-run "shorebird init".''',
        ),
      ).called(1);
      verify(() => progress.fail()).called(1);
      expect(exitCode, ExitCode.software.code);
    });

    test('throws software error when error occurs creating app.', () async {
      final error = Exception('oops');
      when(
        () => codePushClientWrapper.createApp(
          appName: any(named: 'appName'),
          organizationId: any(named: 'organizationId'),
        ),
      ).thenThrow(error);
      final exitCode = await runWithOverrides(command.run);
      verify(
        () => logger.prompt(
          any(),
          defaultValue: any(named: 'defaultValue'),
          hint: any(named: 'hint'),
        ),
      ).called(1);
      verify(
        () => logger.err('Failed to create the app: $error'),
      ).called(1);
      verify(
        () => logger.info(
          '''Re-run "shorebird init" once the error above is resolved. If it persists, contact us on Discord or at contact@shorebird.dev.''',
        ),
      ).called(1);
      expect(exitCode, ExitCode.software.code);
    });

    group('when user has no organizations', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getOrganizationMemberships(),
        ).thenAnswer((_) async => []);
      });

      test('exits with software error code', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.software.code));
        verify(
          () => logger.err('You are not a member of any organization.'),
        ).called(1);
        verify(
          () => logger.info(any(that: contains('shorebird orgs create'))),
        ).called(1);
      });
    });

    test('still accepts the original --organization-id', () {
      final parsed = InitCommand().argParser.parse(['--organization-id=42']);
      expect(parsed['org-id'], equals('42'));
      expect(InitCommand().argParser.usage, isNot(contains('organization-id')));
    });

    group('when --org-id is provided', () {
      group('when arg is not a parseable int', () {
        setUp(() {
          when(() => argResults['org-id']).thenReturn('not-an-int');
        });

        test('throws a usage exception listing organizations', () async {
          await expectLater(
            runWithOverrides(command.run),
            throwsA(
              isA<UsageException>().having(
                (e) => e.message,
                'message',
                '''
"not-an-int" is not a valid organization id.
Organization ids are integers, e.g. --org-id 42. Your organizations: Test Organization (id: $organizationId).''',
              ),
            ),
          );
        });

        group('when no organization with matching id exists', () {
          setUp(() {
            when(() => argResults['org-id']).thenReturn('999999');
          });

          test('throws a usage exception listing organizations', () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  '''
You are not a member of organization 999999.
Your organizations: Test Organization (id: $organizationId).''',
                ),
              ),
            );
          });
        });

        group('when organization with matching id exists', () {
          setUp(() {
            when(
              () => argResults['org-id'],
            ).thenReturn('$organizationId');
          });

          test('creates app with provided organization id', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => codePushClientWrapper.createApp(
                appName: appName,
                organizationId: organizationId,
              ),
            ).called(1);
          });
        });
      });
    });

    group('when user has only one organization', () {
      setUp(() {
        when(
          () => codePushClientWrapper.getOrganizationMemberships(),
        ).thenAnswer(
          (_) async => [
            OrganizationMembership(
              role: Role.owner,
              organization: organizationForTest(id: organizationId),
            ),
          ],
        );
      });

      test(
        'does not prompt for organization, uses that org id to create app',
        () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          verifyNever(
            () => logger.chooseOne(
              'Which organization should this app belong to?',
              choices: any(named: 'choices'),
              hint: any(named: 'hint'),
            ),
          );
          verify(
            () => codePushClientWrapper.createApp(
              appName: appName,
              organizationId: organizationId,
            ),
          ).called(1);
        },
      );
    });

    group('when user has multiple organizations', () {
      final org1 = organizationForTest(name: 'org1', id: 1);
      final org2 = organizationForTest(
        name: 'org2',
        id: 2,
        organizationType: OrganizationType.team,
      );

      setUp(() {
        when(
          () => codePushClientWrapper.getOrganizationMemberships(),
        ).thenAnswer(
          (_) async => [
            OrganizationMembership(
              role: Role.owner,
              organization: org1,
            ),
            OrganizationMembership(
              role: Role.owner,
              organization: org2,
            ),
          ],
        );
        when(
          () => logger.chooseOne<Organization>(
            'Which organization should this app belong to?',
            choices: any(named: 'choices'),
            display: any(named: 'display'),
            hint: any(named: 'hint'),
          ),
        ).thenReturn(org2);
      });

      test(
        'prompts for organization and uses that org id to create app',
        () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          final capturedDisplay =
              verify(
                    () => logger.chooseOne<Organization>(
                      'Which organization should this app belong to?',
                      choices: [org1, org2],
                      display: captureAny(named: 'display'),
                      hint: any(named: 'hint'),
                    ),
                  ).captured.single
                  as String Function(Organization);
          expect(capturedDisplay(org1), equals(org1.name));
          expect(capturedDisplay(org2), equals(org2.name));
          verify(
            () => codePushClientWrapper.createApp(
              appName: appName,
              organizationId: org2.id,
            ),
          ).called(1);
        },
      );

      group('when not interactive', () {
        setUp(() {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
        });

        test(
          'throws a usage exception listing organizations',
          () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  '''
You can create apps in multiple organizations. Pass --org-id=<id> to choose one.
Organizations you can create apps in: ${org1.name} (id: ${org1.id}), ${org2.name} (id: ${org2.id}).''',
                ),
              ),
            );
            verifyNever(
              () => logger.chooseOne<Organization>(
                any(),
                choices: any(named: 'choices'),
                display: any(named: 'display'),
                hint: any(named: 'hint'),
              ),
            );
          },
        );
      });
    });

    group('when user cannot create apps in some organizations', () {
      final ownerOrg = organizationForTest(name: 'owned', id: 1);
      final managerOrg = organizationForTest(name: 'managed', id: 2);
      final developerOrg = organizationForTest(name: 'developed', id: 3);
      final viewerOrg = organizationForTest(name: 'viewed', id: 4);
      final collaboratorOrg = organizationForTest(name: 'shared', id: 5);

      void stubMemberships(List<OrganizationMembership> memberships) {
        when(
          () => codePushClientWrapper.getOrganizationMemberships(),
        ).thenAnswer((_) async => memberships);
      }

      void verifyNoAppCreated() {
        verifyNever(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        );
      }

      void verifyNoPrompt() {
        verifyNever(
          () => logger.chooseOne<Organization>(
            any(),
            choices: any(named: 'choices'),
            display: any(named: 'display'),
            hint: any(named: 'hint'),
          ),
        );
      }

      group('when several qualify', () {
        setUp(() {
          stubMemberships([
            OrganizationMembership(role: Role.owner, organization: ownerOrg),
            OrganizationMembership(
              role: Role.developer,
              organization: developerOrg,
            ),
            OrganizationMembership(
              role: Role.appManager,
              organization: managerOrg,
            ),
            OrganizationMembership(role: Role.viewer, organization: viewerOrg),
          ]);
          when(
            () => logger.chooseOne<Organization>(
              any(),
              choices: any(named: 'choices'),
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          ).thenReturn(managerOrg);
        });

        test('offers only organizations it can create apps in', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          verify(
            () => logger.info(
              'Skipping organizations you cannot create apps in. '
              'Your access: developed (id: 3): your role is developer; '
              'viewed (id: 4): your role is viewer.',
            ),
          ).called(1);
          verify(
            () => logger.chooseOne<Organization>(
              'Which organization should this app belong to?',
              choices: [ownerOrg, managerOrg],
              display: any(named: 'display'),
              hint: any(named: 'hint'),
            ),
          ).called(1);
          verify(
            () => codePushClientWrapper.createApp(
              appName: appName,
              organizationId: managerOrg.id,
            ),
          ).called(1);
        });

        group('when not interactive', () {
          setUp(() {
            when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
          });

          test('lists only organizations it can create apps in', () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  '''
You can create apps in multiple organizations. Pass --org-id=<id> to choose one.
Organizations you can create apps in: owned (id: 1), managed (id: 2).''',
                ),
              ),
            );
          });
        });
      });

      // The common real case: every user owns a personal organization, so a
      // developer on a team still has exactly one organization that qualifies.
      group('when only a personal organization qualifies', () {
        setUp(() {
          stubMemberships([
            OrganizationMembership(
              role: Role.developer,
              organization: developerOrg,
            ),
            OrganizationMembership(role: Role.owner, organization: ownerOrg),
          ]);
        });

        test('uses it without prompting, saying so', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.success.code));
          verifyNoPrompt();
          verifyInOrder([
            () => logger.info(
              'Skipping organizations you cannot create apps in. '
              'Your access: developed (id: 3): your role is developer.',
            ),
            () => logger.info(
              'Creating the app in owned (id: 1), the only organization you '
              'can create apps in.',
            ),
          ]);
          verify(
            () => codePushClientWrapper.createApp(
              appName: appName,
              organizationId: ownerOrg.id,
            ),
          ).called(1);
        });

        group('when --org-id names the other organization', () {
          setUp(() {
            when(() => argResults['org-id']).thenReturn('${developerOrg.id}');
          });

          test('explains the role and exits with noPerm', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.noPerm.code));
            verify(
              () => logger.err(
                'You cannot create apps in developed (id: 3): '
                'your role is developer.',
              ),
            ).called(1);
            verify(
              () => logger.info(
                'Organizations you can create apps in: owned (id: 1).',
              ),
            ).called(1);
            verifyNoAppCreated();
          });
        });
      });

      group('when none qualify', () {
        setUp(() {
          stubMemberships([
            OrganizationMembership(
              role: Role.developer,
              organization: developerOrg,
            ),
            OrganizationMembership(role: Role.auditor, organization: viewerOrg),
            OrganizationMembership(
              role: Role.none,
              organization: collaboratorOrg,
            ),
          ]);
        });

        test('explains why and exits with noPerm', () async {
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.noPerm.code));
          verify(
            () => logger.err(
              'You cannot create apps in any of your organizations.',
            ),
          ).called(1);
          verify(
            () => logger.info(
              'Your access: developed (id: 3): your role is developer; '
              'viewed (id: 4): your role is auditor; '
              'shared (id: 5): you are not a member, you only have access '
              'to some of its apps.\n'
              'Ask an owner or admin of the organization to make you an '
              'admin.',
            ),
          ).called(1);
          verifyNoAppCreated();
        });

        group('when --org-id names one you only collaborate in', () {
          setUp(() {
            when(
              () => argResults['org-id'],
            ).thenReturn('${collaboratorOrg.id}');
          });

          test('says you are not a member and exits with noPerm', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.noPerm.code));
            verify(
              () => logger.err(
                'You cannot create apps in shared (id: 5): you are not a '
                'member, you only have access to some of its apps.',
              ),
            ).called(1);
            verify(
              () => logger.info(
                'Ask an owner or admin of the organization to make you an '
                'admin.',
              ),
            ).called(1);
            verifyNoAppCreated();
          });
        });
      });
    });

    group('on non MacOS', () {
      setUp(() {
        platform = platform.copyWith(operatingSystem: NativePlatform.linux);
      });

      group('when ios directory is empty', () {
        setUp(() {
          when(
            () => apple.flavors(platform: any(named: 'platform')),
          ).thenThrow(
            MissingXcodeProjectException(
              platformFolderPath: projectRoot.path,
              platform: ApplePlatform.ios,
            ),
          );
        });

        test('exits with software error code', () async {
          Directory(
            p.join(projectRoot.path, 'ios', 'Runner.xcodeproj'),
          ).createSync(recursive: true);
          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.software.code));
          verify(
            () => logger.err(
              any(that: contains('Could not find an Xcode project in')),
            ),
          ).called(1);
        });
      });

      test('creates shorebird for an android-only app', () async {
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(that: contains('app_id: $appId')),
          ),
        ).called(1);
      });

      group('when --display-name is provided', () {
        const displayName = 'custom-display-name';

        setUp(() {
          when(() => argResults['display-name']).thenReturn(displayName);
        });

        test(
          'does not prompt for display name and uses correct display name',
          () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => shorebirdYamlFile.writeAsStringSync(
                any(that: contains('app_id: $appId')),
              ),
            ).called(1);
            verifyNever(
              () => logger.prompt(
                any(),
                defaultValue: any(named: 'defaultValue'),
                hint: any(named: 'hint'),
              ),
            );
            verify(
              () => codePushClientWrapper.createApp(
                appName: displayName,
                organizationId: organizationId,
              ),
            ).called(1);
          },
        );

        group('when display name is empty', () {
          setUp(() {
            when(() => argResults['display-name']).thenReturn('');
          });

          test('throws a usage exception naming --display-name', () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  'App display name must not be blank.',
                ),
              ),
            );
          });
        });

        group('when display name is only whitespace', () {
          setUp(() {
            when(() => argResults['display-name']).thenReturn('   ');
          });

          test('throws a usage exception', () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  'App display name must not be blank.',
                ),
              ),
            );
          });
        });

        group('when display name exceeds max length', () {
          setUp(() {
            when(() => argResults['display-name']).thenReturn('a' * 129);
          });

          test('throws a usage exception naming --display-name', () async {
            await expectLater(
              runWithOverrides(command.run),
              throwsA(
                isA<UsageException>().having(
                  (e) => e.message,
                  'message',
                  'App display name must be at most 128 characters '
                      '(got 129).',
                ),
              ),
            );
          });
        });

        group('when display name is exactly max length', () {
          setUp(() {
            when(() => argResults['display-name']).thenReturn('a' * 128);
          });

          test('succeeds', () async {
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
          });
        });
      });

      test('creates shorebird for an app without flavors', () async {
        when(
          () => gradlew.productFlavors(any()),
        ).thenThrow(MissingAndroidProjectException(projectRoot.path));
        File(
          p.join(
            projectRoot.path,
            'ios',
            'Runner.xcodeproj',
            'xcshareddata',
            'xcschemes',
            'Runner.xcscheme',
          ),
        ).createSync(recursive: true);
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(that: contains('app_id: $appId')),
          ),
        ).called(1);
        verify(
          () => progress.complete('No product flavors detected.'),
        ).called(1);
      });

      test('creates shorebird for an app with flavors', () async {
        const appIds = ['test-appId-1', 'test-appId-2'];
        var index = 0;
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '-');
        });
        when(
          () => gradlew.productFlavors(any()),
        ).thenThrow(MissingAndroidProjectException(projectRoot.path));
        when(
          () => apple.flavors(platform: any(named: 'platform')),
        ).thenReturn({'internal', 'stable'});
        final exitCode = await runWithOverrides(command.run);
        expect(exitCode, equals(ExitCode.success.code));
        verify(
          () => progress.complete('2 product flavors detected:'),
        ).called(1);
        verify(() => logger.info('  - internal')).called(1);
        verify(() => logger.info('  - stable')).called(1);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  internal: ${appIds[0]}
  stable: ${appIds[1]}'''),
            ),
          ),
        ).called(1);
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (internal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stable)',
            organizationId: organizationId,
          ),
        ]);
      });
    });

    test('creates shorebird.yaml for an app without flavors', () async {
      await runWithOverrides(command.run);
      verify(
        () => shorebirdYamlFile.writeAsStringSync(
          any(that: contains('app_id: $appId')),
        ),
      );
    });

    group('creates shorebird.yaml for an app with flavors', () {
      test('android only', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
        ];
        var index = 0;
        when(() => gradlew.productFlavors(any())).thenAnswer(
          (_) async => {
            'development',
            'developmentInternal',
            'production',
            'productionInternal',
            'staging',
            'stagingInternal',
          },
        );
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '--');
        });
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  development: ${appIds[0]}
  developmentInternal: ${appIds[1]}
  production: ${appIds[2]}
  productionInternal: ${appIds[3]}
  staging: ${appIds[4]}
  stagingInternal: ${appIds[5]}'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
        ]);
      });

      test('ios only', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
        ];
        var index = 0;
        when(() => apple.flavors(platform: ApplePlatform.ios)).thenReturn({
          'development',
          'developmentInternal',
          'production',
          'productionInternal',
          'staging',
          'stagingInternal',
        });
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '-');
        });
        when(
          () => gradlew.productFlavors(any()),
        ).thenThrow(const MissingAndroidProjectException(''));
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  development: ${appIds[0]}
  developmentInternal: ${appIds[1]}
  production: ${appIds[2]}
  productionInternal: ${appIds[3]}
  staging: ${appIds[4]}
  stagingInternal: ${appIds[5]}'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
        ]);
      });

      test('ios w/flavors and android w/out flavors', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
          'test-appId-7',
        ];
        var index = 0;
        when(() => apple.flavors(platform: ApplePlatform.ios)).thenReturn({
          'development',
          'developmentInternal',
          'production',
          'productionInternal',
          'staging',
          'stagingInternal',
        });
        when(() => gradlew.productFlavors(any())).thenAnswer((_) async => {});
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '--');
        });
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  development: ${appIds[1]}
  developmentInternal: ${appIds[2]}
  production: ${appIds[3]}
  productionInternal: ${appIds[4]}
  staging: ${appIds[5]}
  stagingInternal: ${appIds[6]}'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
        ]);
      });

      test('android w/flavors and ios w/out flavors', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
          'test-appId-7',
        ];
        var index = 0;
        when(() => apple.flavors(platform: ApplePlatform.ios)).thenReturn({});
        when(() => gradlew.productFlavors(any())).thenAnswer(
          (_) async => {
            'development',
            'developmentInternal',
            'production',
            'productionInternal',
            'staging',
            'stagingInternal',
          },
        );
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '-');
        });
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  development: ${appIds[1]}
  developmentInternal: ${appIds[2]}
  production: ${appIds[3]}
  productionInternal: ${appIds[4]}
  staging: ${appIds[5]}
  stagingInternal: ${appIds[6]}'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
        ]);
      });

      test('ios + android w/same variants', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
        ];
        const variants = {
          'development',
          'developmentInternal',
          'production',
          'productionInternal',
          'staging',
          'stagingInternal',
        };
        var index = 0;
        when(
          () => gradlew.productFlavors(any()),
        ).thenAnswer((_) async => variants);
        when(
          () => apple.flavors(platform: ApplePlatform.ios),
        ).thenReturn(variants);
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '-');
        });
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: ${appIds[0]}
flavors:
  development: ${appIds[0]}
  developmentInternal: ${appIds[1]}
  production: ${appIds[2]}
  productionInternal: ${appIds[3]}
  staging: ${appIds[4]}
  stagingInternal: ${appIds[5]}'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
        ]);
      });

      test('multiple platforms w/different variants', () async {
        final appIds = [
          'test-appId-1',
          'test-appId-2',
          'test-appId-3',
          'test-appId-4',
          'test-appId-5',
          'test-appId-6',
          'test-appId-7',
          'test-appId-8',
          'test-appId-9',
        ];
        const androidVariants = {
          'dev',
          'devInternal',
          'production',
          'productionInternal',
        };
        const iosVariants = {
          'development',
          'developmentInternal',
          'production',
          'productionInternal',
          'staging',
          'stagingInternal',
        };
        const macosVariants = {
          'development',
          'developmentInternal',
          'production-macos',
        };
        var index = 0;
        when(
          () => gradlew.productFlavors(any()),
        ).thenAnswer((_) async => androidVariants);
        when(
          () => apple.flavors(platform: ApplePlatform.ios),
        ).thenReturn(iosVariants);
        when(
          () => apple.flavors(platform: ApplePlatform.macos),
        ).thenReturn(macosVariants);
        when(
          () => codePushClientWrapper.createApp(
            appName: any(named: 'appName'),
            organizationId: any(named: 'organizationId'),
          ),
        ).thenAnswer((invocation) async {
          final appName = invocation.namedArguments[#appName] as String?;
          return App(id: appIds[index++], displayName: appName ?? '-');
        });
        await runWithOverrides(command.run);
        verify(
          () => shorebirdYamlFile.writeAsStringSync(
            any(
              that: contains('''
app_id: test-appId-1
flavors:
  dev: test-appId-1
  devInternal: test-appId-2
  production: test-appId-3
  productionInternal: test-appId-4
  development: test-appId-5
  developmentInternal: test-appId-6
  staging: test-appId-7
  stagingInternal: test-appId-8
  production-macos: test-appId-9'''),
            ),
          ),
        );
        verifyInOrder([
          () => codePushClientWrapper.createApp(
            appName: '$appName (dev)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (devInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (productionInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (development)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (developmentInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (staging)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (stagingInternal)',
            organizationId: organizationId,
          ),
          () => codePushClientWrapper.createApp(
            appName: '$appName (production-macos)',
            organizationId: organizationId,
          ),
        ]);
      });

      group('with new flavors added to existing no-flavor config', () {
        setUp(() {
          const androidVariants = {'dev', 'prod'};
          when(
            () => gradlew.productFlavors(any()),
          ).thenAnswer((_) async => androidVariants);

          when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
          when(() => shorebirdYaml.appId).thenReturn(appId);
          when(() => shorebirdYaml.flavors).thenReturn(null);
        });

        test('creates flavor entries preserving existing app_id', () async {
          const newAppIds = ['test-appId-dev', 'test-appId-prod'];
          const existingAppName = 'my-app';
          var index = 0;

          when(
            () => codePushClientWrapper.maybeGetApp(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: existingAppName,
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          when(
            () => codePushClientWrapper.createApp(
              appName: any(named: 'appName'),
              organizationId: any(named: 'organizationId'),
            ),
          ).thenAnswer((invocation) async {
            final appName = invocation.namedArguments[#appName] as String?;
            return App(id: newAppIds[index++], displayName: appName ?? '-');
          });

          final result = await runWithOverrides(command.run);

          expect(result, ExitCode.success.code);
          verify(
            () => logger.info('New flavors detected: dev, prod'),
          ).called(1);
          verify(
            () => codePushClientWrapper.createApp(
              appName: '$existingAppName (dev)',
              organizationId: organizationId,
            ),
          ).called(1);
          verify(
            () => codePushClientWrapper.createApp(
              appName: '$existingAppName (prod)',
              organizationId: organizationId,
            ),
          ).called(1);
          verify(
            () => shorebirdYamlFile.writeAsStringSync(
              any(
                that: contains('''
app_id: test_app_id
flavors:
  dev: test-appId-dev
  prod: test-appId-prod'''),
              ),
            ),
          ).called(1);
        });

        test(
          'preserves existing keys when adding flavors to a no-flavor file',
          () async {
            const existing =
                '''
# top comment
app_id: $appId
auto_update: false
''';
            when(() => shorebirdYamlFile.existsSync()).thenReturn(true);
            when(
              () => shorebirdYamlFile.readAsStringSync(),
            ).thenReturn(existing);
            when(
              () => codePushClientWrapper.maybeGetApp(
                appId: any(named: 'appId'),
              ),
            ).thenAnswer(
              (_) async => AppMetadata(
                appId: appId,
                displayName: 'my-app',
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            );
            var index = 0;
            final newAppIds = ['test-appId-dev', 'test-appId-prod'];
            when(
              () => codePushClientWrapper.createApp(
                appName: any(named: 'appName'),
                organizationId: any(named: 'organizationId'),
              ),
            ).thenAnswer((invocation) async {
              final appName = invocation.namedArguments[#appName] as String?;
              return App(id: newAppIds[index++], displayName: appName ?? '-');
            });

            final result = await runWithOverrides(command.run);

            expect(result, ExitCode.success.code);
            final written =
                verify(
                      () => shorebirdYamlFile.writeAsStringSync(captureAny()),
                    ).captured.single
                    as String;
            expect(written, contains('# top comment'));
            expect(written, contains('auto_update: false'));
            final parsed = checkedYamlDecode(
              written,
              (m) => ShorebirdYaml.fromJson(m!),
            );
            expect(parsed.appId, equals(appId));
            expect(parsed.autoUpdate, isFalse);
            expect(
              parsed.flavors,
              equals({'dev': 'test-appId-dev', 'prod': 'test-appId-prod'}),
            );
          },
        );
      });

      group('with new flavors added', () {
        final existingFlavors = {'a': 'test-appId-1', 'b': 'test-appId-2'};

        setUp(() {
          const androidVariants = {'a', 'b', 'c', 'd'};
          when(
            () => gradlew.productFlavors(any()),
          ).thenAnswer((_) async => androidVariants);

          when(() => shorebirdEnv.hasShorebirdYaml).thenReturn(true);
          when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(shorebirdYaml);
          when(() => shorebirdYaml.appId).thenReturn(appId);
          // A copy, since init adds the new flavors to the map it reads.
          when(() => shorebirdYaml.flavors).thenReturn({...existingFlavors});
        });

        test('keeps the other keys and comments in shorebird.yaml', () async {
          const existing =
              '''
# my comment
app_id: $appId
base_url: https://example.com
auto_update: false
flavors:
  # flavor comment
  a: test-appId-1
  b: test-appId-2
''';
          when(() => shorebirdYamlFile.existsSync()).thenReturn(true);
          when(() => shorebirdYamlFile.readAsStringSync()).thenReturn(existing);
          when(
            () => codePushClientWrapper.maybeGetApp(
              appId: any(named: 'appId'),
            ),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: 'my-app',
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          var count = 0;
          when(
            () => codePushClientWrapper.createApp(
              appName: any(named: 'appName'),
              organizationId: any(named: 'organizationId'),
            ),
          ).thenAnswer(
            (invocation) async => App(
              id: 'new-app-id-${count++}',
              displayName: invocation.namedArguments[#appName] as String,
            ),
          );

          final exitCode = await runWithOverrides(command.run);

          expect(exitCode, equals(ExitCode.success.code));
          final written =
              verify(
                    () => shorebirdYamlFile.writeAsStringSync(captureAny()),
                  ).captured.single
                  as String;
          expect(written, contains('# my comment'));
          expect(written, contains('# flavor comment'));
          expect(written, contains('base_url: https://example.com'));
          expect(written, contains('auto_update: false'));
          expect(written, contains('c: new-app-id-0'));
          expect(written, contains('d: new-app-id-1'));
          final parsed = checkedYamlDecode(
            written,
            (m) => ShorebirdYaml.fromJson(m!),
          );
          expect(parsed.baseUrl, 'https://example.com');
          expect(parsed.autoUpdate, isFalse);
        });

        test(
          'falls back to template with a warning when YAML cannot be edited '
          'in place',
          () async {
            const existing =
                '''
app_id: $appId
flavors: &default_flavors
  a: test-appId-1
  b: test-appId-2
extra: *default_flavors
''';
            when(() => shorebirdYamlFile.existsSync()).thenReturn(true);
            when(
              () => shorebirdYamlFile.readAsStringSync(),
            ).thenReturn(existing);
            when(
              () => codePushClientWrapper.maybeGetApp(
                appId: any(named: 'appId'),
              ),
            ).thenAnswer(
              (_) async => AppMetadata(
                appId: appId,
                displayName: 'my-app',
                createdAt: DateTime(2023),
                updatedAt: DateTime(2023),
              ),
            );
            var count = 0;
            when(
              () => codePushClientWrapper.createApp(
                appName: any(named: 'appName'),
                organizationId: any(named: 'organizationId'),
              ),
            ).thenAnswer(
              (invocation) async => App(
                id: 'new-app-id-${count++}',
                displayName: invocation.namedArguments[#appName] as String,
              ),
            );

            final exitCode = await runWithOverrides(command.run);

            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => logger.warn(
                any(
                  that: contains(
                    'Could not edit shorebird.yaml in place',
                  ),
                ),
              ),
            ).called(1);
            final written =
                verify(
                      () => shorebirdYamlFile.writeAsStringSync(captureAny()),
                    ).captured.single
                    as String;
            final parsed = checkedYamlDecode(
              written,
              (m) => ShorebirdYaml.fromJson(m!),
            );
            expect(parsed.appId, equals(appId));
            expect(
              parsed.flavors,
              equals({
                'a': 'test-appId-1',
                'b': 'test-appId-2',
                'c': 'new-app-id-0',
                'd': 'new-app-id-1',
              }),
            );
          },
        );

        test('names the fix when the existing app is gone', () async {
          when(
            () => codePushClientWrapper.maybeGetApp(
              appId: any(named: 'appId'),
            ),
          ).thenAnswer((_) async => null);

          await expectLater(
            runWithOverrides(command.run),
            completion(equals(ExitCode.software.code)),
          );
          verify(
            () => logger.info(
              '''Fix the app_id in shorebird.yaml, or run ${lightCyan.wrap('shorebird init --force')} to create a new app.''',
            ),
          ).called(1);
        });

        test('does not blame app_id when the lookup itself fails', () async {
          when(
            () => codePushClientWrapper.maybeGetApp(
              appId: any(named: 'appId'),
            ),
          ).thenThrow(ProcessExit(ExitCode.software.code));

          await expectLater(
            runWithOverrides(command.run),
            throwsA(isA<ProcessExit>()),
          );
          verifyNever(
            () => logger.info(
              '''Fix the app_id in shorebird.yaml, or run ${lightCyan.wrap('shorebird init --force')} to create a new app.''',
            ),
          );
        });

        group('when the existing app is in another organization', () {
          final appOrg = organizationForTest(name: 'team', id: 77);
          final personalOrg = organizationForTest(name: 'personal', id: 1);
          final existingApp = AppMetadata(
            appId: appId,
            displayName: 'my-app',
            createdAt: DateTime(2023),
            updatedAt: DateTime(2023),
          );

          void stubAppIn(Role role) {
            final memberships = [
              OrganizationMembership(
                role: Role.owner,
                organization: personalOrg,
              ),
              OrganizationMembership(role: role, organization: appOrg),
            ];
            when(
              () => codePushClientWrapper.getOrganizationMemberships(),
            ).thenAnswer((_) async => memberships);
            when(
              () => codePushClientWrapper.findAppOrganization(
                appId: appId,
                memberships: memberships,
              ),
            ).thenAnswer((_) async => memberships.last);
          }

          setUp(() {
            when(
              () => codePushClientWrapper.maybeGetApp(
                appId: any(named: 'appId'),
              ),
            ).thenAnswer((_) async => existingApp);
            when(
              () => codePushClientWrapper.createApp(
                appName: any(named: 'appName'),
                organizationId: any(named: 'organizationId'),
              ),
            ).thenAnswer(
              (invocation) async => App(
                id: 'new-app-id',
                displayName: invocation.namedArguments[#appName] as String,
              ),
            );
          });

          test('creates the flavor apps there without prompting', () async {
            stubAppIn(Role.admin);
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => codePushClientWrapper.createApp(
                appName: 'my-app (c)',
                organizationId: appOrg.id,
              ),
            ).called(1);
            verifyNever(
              () => codePushClientWrapper.createApp(
                appName: any(named: 'appName'),
                organizationId: personalOrg.id,
              ),
            );
            verifyNever(
              () => logger.chooseOne<Organization>(
                any(),
                choices: any(named: 'choices'),
                display: any(named: 'display'),
                hint: any(named: 'hint'),
              ),
            );
          });

          test("passes along the app's organization id", () async {
            stubAppIn(Role.admin);
            final appWithOrg = AppMetadata(
              appId: appId,
              displayName: 'my-app',
              organizationId: appOrg.id,
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            );
            when(
              () => codePushClientWrapper.maybeGetApp(
                appId: any(named: 'appId'),
              ),
            ).thenAnswer((_) async => appWithOrg);
            when(
              () => codePushClientWrapper.findAppOrganization(
                appId: appId,
                organizationId: appOrg.id,
                memberships: any(named: 'memberships'),
              ),
            ).thenAnswer(
              (_) async => OrganizationMembership(
                role: Role.admin,
                organization: appOrg,
              ),
            );
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => codePushClientWrapper.findAppOrganization(
                appId: appId,
                organizationId: appOrg.id,
                memberships: any(named: 'memberships'),
              ),
            ).called(1);
            verify(
              () => codePushClientWrapper.createApp(
                appName: 'my-app (c)',
                organizationId: appOrg.id,
              ),
            ).called(1);
          });

          test(
            'exits when the app is in an organization you are not in',
            () async {
              stubAppIn(Role.admin);
              when(
                () => codePushClientWrapper.maybeGetApp(
                  appId: any(named: 'appId'),
                ),
              ).thenAnswer(
                (_) async => AppMetadata(
                  appId: appId,
                  displayName: 'my-app',
                  organizationId: 99,
                  createdAt: DateTime(2023),
                  updatedAt: DateTime(2023),
                ),
              );
              when(
                () => codePushClientWrapper.findAppOrganization(
                  appId: appId,
                  organizationId: 99,
                  memberships: any(named: 'memberships'),
                ),
              ).thenAnswer((_) async => null);
              final exitCode = await runWithOverrides(command.run);
              expect(exitCode, equals(ExitCode.noPerm.code));
              verify(
                () => logger.err(
                  'App "my-app" ($appId) is in organization 99, which you '
                  'are not a member of.',
                ),
              ).called(1);
              verifyNever(
                () => codePushClientWrapper.createApp(
                  appName: any(named: 'appName'),
                  organizationId: any(named: 'organizationId'),
                ),
              );
            },
          );

          test('does not warn when --org-id names its organization', () async {
            stubAppIn(Role.admin);
            when(() => argResults['org-id']).thenReturn('${appOrg.id}');
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verifyNever(() => logger.warn(any()));
          });

          test('rejects an --org-id naming no organization of yours', () async {
            stubAppIn(Role.admin);
            when(() => argResults['org-id']).thenReturn('999');
            await expectLater(
              runWithOverrides(command.run),
              throwsA(isA<UsageException>()),
            );
            verifyNever(
              () => codePushClientWrapper.createApp(
                appName: any(named: 'appName'),
                organizationId: any(named: 'organizationId'),
              ),
            );
          });

          test('warns that a different --org-id is ignored', () async {
            stubAppIn(Role.admin);
            when(() => argResults['org-id']).thenReturn('${personalOrg.id}');
            final exitCode = await runWithOverrides(command.run);
            expect(exitCode, equals(ExitCode.success.code));
            verify(
              () => logger.warn(
                'Ignoring --org-id: new flavors go in team (id: 77) with '
                '"my-app".',
              ),
            ).called(1);
            verify(
              () => codePushClientWrapper.createApp(
                appName: 'my-app (c)',
                organizationId: appOrg.id,
              ),
            ).called(1);
          });

          test(
            'exits with noPerm when the user cannot create apps there',
            () async {
              stubAppIn(Role.developer);
              final exitCode = await runWithOverrides(command.run);
              expect(exitCode, equals(ExitCode.noPerm.code));
              verify(
                () => logger.err(
                  'You cannot create apps in team (id: 77), which "my-app" is '
                  'in: your role is developer.',
                ),
              ).called(1);
              verify(
                () => logger.info(
                  'Ask an owner or admin of the organization to make you an '
                  'admin.',
                ),
              ).called(1);
              verifyNever(
                () => logger.progress('Adding flavors to shorebird.yaml'),
              );
              verifyNever(
                () => codePushClientWrapper.createApp(
                  appName: any(named: 'appName'),
                  organizationId: any(named: 'organizationId'),
                ),
              );
            },
          );
        });

        test('exits when no organization lists the existing app', () async {
          when(
            () => codePushClientWrapper.maybeGetApp(
              appId: any(named: 'appId'),
            ),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: 'my-app',
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          when(
            () => codePushClientWrapper.findAppOrganization(
              appId: any(named: 'appId'),
              memberships: any(named: 'memberships'),
            ),
          ).thenAnswer((_) async => null);

          final exitCode = await runWithOverrides(command.run);
          expect(exitCode, equals(ExitCode.software.code));
          verify(
            () => logger.err(
              'Could not find which of your organizations app "my-app" '
              '($appId) is in.',
            ),
          ).called(1);
        });

        test('creates new flavor entries in shorebird.yaml', () async {
          const newAppIds = ['test-appId-3', 'test-appId-4'];
          const appName = 'my-app';
          var index = 0;

          when(
            () => codePushClientWrapper.maybeGetApp(appId: any(named: 'appId')),
          ).thenAnswer(
            (_) async => AppMetadata(
              appId: appId,
              displayName: appName,
              createdAt: DateTime(2023),
              updatedAt: DateTime(2023),
            ),
          );
          when(
            () => codePushClientWrapper.createApp(
              appName: any(named: 'appName'),
              organizationId: any(named: 'organizationId'),
            ),
          ).thenAnswer((invocation) async {
            final appName = invocation.namedArguments[#appName] as String?;
            return App(id: newAppIds[index++], displayName: appName ?? '-');
          });

          await runWithOverrides(command.run);

          verify(() => logger.info('New flavors detected: c, d')).called(1);
          verifyNever(
            () => codePushClientWrapper.createApp(
              appName: '$appName (a)',
              organizationId: organizationId,
            ),
          );
          verifyNever(
            () => codePushClientWrapper.createApp(
              appName: '$appName (b)',
              organizationId: organizationId,
            ),
          );
          verify(
            () => codePushClientWrapper.createApp(
              appName: '$appName (c)',
              organizationId: organizationId,
            ),
          ).called(1);
          verify(
            () => codePushClientWrapper.createApp(
              appName: '$appName (d)',
              organizationId: organizationId,
            ),
          ).called(1);
          verify(
            () => shorebirdYamlFile.writeAsStringSync(
              any(
                that: contains('''
app_id: test_app_id
flavors:
  a: test-appId-1
  b: test-appId-2
  c: test-appId-3
  d: test-appId-4'''),
              ),
            ),
          ).called(1);
        });
      });
    });

    test('detects existing shorebird.yaml in pubspec.yaml assets', () async {
      when(() => pubspecYamlFile.readAsStringSync()).thenReturn('''
$pubspecYamlContent
flutter:
  assets:
    - shorebird.yaml
''');
      await runWithOverrides(command.run);
      verify(
        () => shorebirdYamlFile.writeAsStringSync(
          any(that: contains('app_id: $appId')),
        ),
      );
    });

    test('logs success message on completion', () async {
      await runWithOverrides(command.run);
      verify(
        () => logger.info(
          any(
            that: stringContainsInOrder([
              lightGreen.wrap('🐦 Shorebird initialized successfully!')!,
              '✅ A shorebird app has been created.',
              '✅ A "shorebird.yaml" has been created.',
              '''✅ The "pubspec.yaml" has been updated to include "shorebird.yaml" as an asset.''',
              '''📦 To create a new release use: "${lightCyan.wrap('shorebird release')}".''',
              '''🚀 To push an update use: "${lightCyan.wrap('shorebird patch')}".''',
              '''👀 To preview a release use: "${lightCyan.wrap('shorebird preview')}".''',
              '''For more information about Shorebird, visit ${link(uri: Uri.parse('https://shorebird.dev'))}''',
              '',
            ]),
          ),
        ),
      ).called(1);
    });

    test('ensures that addShorebirdYamlToPubspecAssets is called', () async {
      when(() => shorebirdEnv.pubspecContainsShorebirdYaml).thenReturn(false);
      await runWithOverrides(command.run);
      verify(pubspecEditor.addShorebirdYamlToPubspecAssets).called(1);
    });

    test('fixes fixable validation errors', () async {
      await runWithOverrides(command.run);
      verifyInOrder([
        () => logger.info(
          any(
            that: contains(
              lightGreen.wrap('🐦 Shorebird initialized successfully!'),
            ),
          ),
        ),
        () => doctor.runValidators(any(), applyFixes: true),
      ]);
    });
  });
}

import 'dart:io';

import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/release/aar_releaser.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/os/operating_system_interface.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(AarReleaser, () {
    const packageName = 'com.example.my_flutter_module';
    const buildNumber = '1.0';

    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Directory projectRoot;
    late ShorebirdLogger logger;
    late OperatingSystemInterface operatingSystemInterface;
    late Progress progress;
    late ShorebirdProcess shorebirdProcess;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late ShorebirdAndroidArtifacts shorebirdAndroidArtifacts;
    late AarReleaser aarReleaser;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          engineConfigRef.overrideWith(() => const EngineConfig.empty()),
          loggerRef.overrideWith(() => logger),
          osInterfaceRef.overrideWith(() => operatingSystemInterface),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          shorebirdAndroidArtifactsRef.overrideWith(
            () => shorebirdAndroidArtifacts,
          ),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.android);
    });

    setUp(() {
      argResults = MockArgResults();
      // Managed signing, the default, is covered in releaser_test.dart.
      when(() => argResults['patch-signing']).thenReturn(false);
      artifactBuilder = MockArtifactBuilder();
      artifactManager = MockArtifactManager();
      codePushClientWrapper = MockCodePushClientWrapper();
      codeSigner = MockCodeSigner();
      when(
        () => codeSigner.canonicalPublicKeyPem(any()),
      ).thenAnswer(
        (invocation) => invocation.positionalArguments.single as String,
      );
      operatingSystemInterface = MockOperatingSystemInterface();
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();
      logger = MockShorebirdLogger();
      shorebirdProcess = MockShorebirdProcess();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      shorebirdValidator = MockShorebirdValidator();
      shorebirdAndroidArtifacts = MockShorebirdAndroidArtifacts();

      when(
        () => shorebirdFlutter.getVersion(),
      ).thenAnswer((_) async => minimumModuleReleaseVersionFlutterVersion);

      when(() => argResults['build-number']).thenReturn(buildNumber);
      when(
        () => argResults['target-platform'],
      ).thenReturn(Arch.values.map((a) => a.targetPlatformCliArg).toList());
      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);

      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdEnv.getShorebirdProjectRoot(),
      ).thenReturn(projectRoot);
      when(() => shorebirdEnv.androidPackageName).thenReturn(packageName);
      when(
        () => shorebirdEnv.downloadUrl,
      ).thenReturn('https://download.shorebird.dev');

      aarReleaser = AarReleaser(
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('releaseType', () {
      test('is aar', () {
        expect(aarReleaser.releaseType, ReleaseType.aar);
      });
    });

    group('debugInfoFileNames', () {
      test("names one file per architecture, as Flutter's build does", () {
        expect(
          runWithOverrides(() => aarReleaser.debugInfoFileNames),
          equals({
            Arch.arm32: 'app.android-arm.symbols',
            Arch.arm64: 'app.android-arm64.symbols',
            Arch.x86_64: 'app.android-x64.symbols',
          }),
        );
      });
    });

    group('architectures', () {
      test('throws exception when unknown platform is provided', () {
        when(
          () => argResults['target-platform'],
        ).thenReturn(['android-arm', 'unknown-platform']);
        expect(
          () => runWithOverrides(() => aarReleaser.architectures),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'toString',
              contains('Unknown target platform: unknown-platform'),
            ),
          ),
        );
      });
    });

    group('minimumFlutterVersion', () {
      test('is 3.24.0', () {
        expect(aarReleaser.minimumFlutterVersion, Version(3, 24, 0));
      });
    });

    group('artifactDisplayName', () {
      test('has expected value', () {
        expect(aarReleaser.artifactDisplayName, 'Android archive');
      });
    });

    group('supplement', () {
      test('uploads under the platform supplement names', () {
        expect(aarReleaser.supplementPlatformSubdir, equals('android'));
        expect(aarReleaser.supplementArtifactArch, equals('aar_supplement'));
      });
    });

    group('assertPreconditions', () {
      group('when validation succeeds', () {
        setUp(() {
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
              supportedOperatingSystems: any(
                named: 'supportedOperatingSystems',
              ),
            ),
          ).thenAnswer((_) async {});
        });

        group('when androidPackageName is null', () {
          setUp(() {
            when(() => shorebirdEnv.androidPackageName).thenReturn(null);
          });

          test('exits with a config error naming the fix', () async {
            await expectLater(
              () => runWithOverrides(aarReleaser.assertPreconditions),
              exitsWithError(
                message: 'Could not find androidPackage in pubspec.yaml.',
                hint: contains('androidPackage:'),
                exitCode: ExitCode.config,
              ),
            );
          });
        });
      });

      group('when validation fails', () {
        setUp(() {
          final exception = ValidationFailedException();
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
            ),
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          final exception = ValidationFailedException();
          when(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
              checkShorebirdInitialized: any(
                named: 'checkShorebirdInitialized',
              ),
              validators: any(named: 'validators'),
            ),
          ).thenThrow(exception);
          await expectLater(
            () => runWithOverrides(aarReleaser.assertPreconditions),
            exitsWithCode(exception.exitCode),
          );
          verify(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: true,
              checkShorebirdInitialized: true,
            ),
          ).called(1);
        });
      });
    });

    group('assertArgsAreValid', () {
      for (final (description, value) in [
        ('was not provided', null),
        ('is blank', '  '),
        ('is latest', 'latest'),
      ]) {
        group('when release-version $description', () {
          setUp(() {
            when(() => argResults['release-version']).thenReturn(value);
          });

          test('exits saying which version to pass', () async {
            await expectLater(
              () => runWithOverrides(aarReleaser.assertArgsAreValid),
              exitsWithError(
                message:
                    'An aar release needs --release-version: the version of '
                    'this module build, a new one for each build you '
                    'release.',
                hint:
                    'Run: shorebird release aar '
                    '--release-version=$releaseVersionExample',
              ),
            );
          });
        });
      }

      group('when arguments are valid', () {
        setUp(() {
          when(() => argResults['release-version']).thenReturn('1.0.0+1');
        });

        test('returns normally', () {
          expect(
            () => runWithOverrides(aarReleaser.assertArgsAreValid),
            returnsNormally,
          );
        });
      });

      group('when --obfuscate is not passed', () {
        setUp(() {
          when(() => argResults['release-version']).thenReturn('1.0.0+1');
        });

        test('returns normally', () async {
          await expectLater(
            runWithOverrides(aarReleaser.assertArgsAreValid),
            completes,
          );
        });
      });
    });

    group('assertReleaseVersionCanBeBuiltIn', () {
      group('with a Flutter that builds the version in', () {
        group('when release-version has a character the updater rejects', () {
          setUp(() {
            when(() => argResults['release-version']).thenReturn('1.0 beta');
          });

          test('exits naming the allowed characters', () async {
            await expectLater(
              () => runWithOverrides(
                aarReleaser.assertReleaseVersionCanBeBuiltIn,
              ),
              exitsWithError(
                message:
                    '--release-version "1.0 beta" can only use letters, '
                    'digits, ".", "_", "+" and "-", up to 128 characters.',
                hint:
                    'Run: shorebird release aar '
                    '--release-version=$releaseVersionExample',
              ),
            );
          });
        });

        group('when release-version is longer than 128 characters', () {
          setUp(() {
            when(() => argResults['release-version']).thenReturn('1' * 129);
          });

          test('exits', () async {
            await expectLater(
              () => runWithOverrides(
                aarReleaser.assertReleaseVersionCanBeBuiltIn,
              ),
              throwsA(isA<CommandError>()),
            );
          });
        });

        group('when release-version is valid', () {
          setUp(() {
            when(() => argResults['release-version']).thenReturn(' 1.0.0+1 ');
          });

          test('completes', () async {
            await expectLater(
              runWithOverrides(aarReleaser.assertReleaseVersionCanBeBuiltIn),
              completes,
            );
          });
        });
      });

      for (final (description, version) in [
        ('an earlier Flutter', Version(3, 47, 8)),
        ('a Flutter version that cannot be read', null),
      ]) {
        group('with $description', () {
          setUp(() {
            when(
              () => shorebirdFlutter.getVersion(),
            ).thenAnswer((_) async => version);
            // The host app's versionName, which can be free text.
            when(() => argResults['release-version']).thenReturn('1.0 beta');
          });

          test('accepts any release-version', () async {
            await expectLater(
              runWithOverrides(aarReleaser.assertReleaseVersionCanBeBuiltIn),
              completes,
            );
          });
        });
      }
    });

    group('buildReleaseArtifacts', () {
      void setUpProjectRootArtifacts() {
        final aarDir = p.join(
          projectRoot.path,
          'build',
          'host',
          'outputs',
          'repo',
          'com',
          'example',
          'my_flutter_module',
          'flutter_release',
          buildNumber,
        );
        final aarPath = p.join(aarDir, 'flutter_release-$buildNumber.aar');
        for (final archMetadata in Arch.values) {
          final artifactPath = p.join(
            aarDir,
            'flutter_release-$buildNumber',
            'jni',
            archMetadata.androidBuildPath,
            'libapp.so',
          );
          File(artifactPath).createSync(recursive: true);
        }
        File(aarPath).createSync(recursive: true);
      }

      setUp(() {
        when(() => argResults['artifact']).thenReturn('apk');
        when(() => argResults['release-version']).thenReturn(' 1.0.0+1 ');
        when(
          () => artifactBuilder.buildAar(
            releaseVersion: any(named: 'releaseVersion'),
            buildNumber: any(named: 'buildNumber'),
            targetPlatforms: any(named: 'targetPlatforms'),
            args: any(named: 'args'),
          ),
        ).thenAnswer((_) async => File(''));

        setUpProjectRootArtifacts();
      });

      group('when release-version is not accepted by the updater', () {
        setUp(() {
          when(() => argResults['release-version']).thenReturn('1.0 beta');
        });

        test('exits before building', () async {
          await expectLater(
            () => runWithOverrides(aarReleaser.buildReleaseArtifacts),
            throwsA(isA<CommandError>()),
          );
          verifyNever(
            () => artifactBuilder.buildAar(
              releaseVersion: any(named: 'releaseVersion'),
              buildNumber: any(named: 'buildNumber'),
              targetPlatforms: any(named: 'targetPlatforms'),
              args: any(named: 'args'),
            ),
          );
        });
      });

      group('when build succeeds', () {
        group('when platform was specified via arg results rest', () {
          setUp(() {
            when(() => argResults.rest).thenReturn(['android', '--verbose']);
          });

          test('produces aar in release directory', () async {
            final aar = await runWithOverrides(
              () => aarReleaser.buildReleaseArtifacts(),
            );

            expect(aar.path, p.join(projectRoot.path, 'release'));
            verify(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: buildNumber,
                targetPlatforms: Arch.values.toSet(),
                args: ['--verbose'],
              ),
            ).called(1);
          });
        });

        test('produces aar in release directory', () async {
          final aar = await runWithOverrides(
            () => aarReleaser.buildReleaseArtifacts(),
          );

          expect(aar.path, p.join(projectRoot.path, 'release'));
          verify(
            () => artifactBuilder.buildAar(
              releaseVersion: '1.0.0+1',
              buildNumber: buildNumber,
              targetPlatforms: Arch.values.toSet(),
              args: [],
            ),
          ).called(1);
        });

        group('when released with a flavor', () {
          const flavorAppId = 'internal-app-id';

          void stubBundledShorebirdYaml(String? contents) {
            when(
              () => shorebirdAndroidArtifacts.readAarShorebirdYaml(
                packageName: any(named: 'packageName'),
                buildNumber: any(named: 'buildNumber'),
              ),
            ).thenAnswer((_) async => contents);
          }

          setUp(() {
            when(() => shorebirdEnv.getShorebirdYaml()).thenReturn(
              const ShorebirdYaml(
                appId: 'default-app-id',
                flavors: {'internal': flavorAppId},
              ),
            );
            when(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                appId: any(named: 'appId'),
                buildNumber: any(named: 'buildNumber'),
                targetPlatforms: any(named: 'targetPlatforms'),
                args: any(named: 'args'),
              ),
            ).thenAnswer((_) async => File(''));
            aarReleaser = AarReleaser(
              argResults: argResults,
              flavor: 'internal',
              target: null,
            );
          });

          test('builds the module with the flavor app ID', () async {
            stubBundledShorebirdYaml('app_id: $flavorAppId');

            await runWithOverrides(aarReleaser.buildReleaseArtifacts);

            verify(
              () => artifactBuilder.buildAar(
                releaseVersion: '1.0.0+1',
                appId: flavorAppId,
                buildNumber: buildNumber,
                targetPlatforms: Arch.values.toSet(),
                args: [],
              ),
            ).called(1);
            verify(
              () => shorebirdAndroidArtifacts.readAarShorebirdYaml(
                packageName: packageName,
                buildNumber: buildNumber,
              ),
            ).called(1);
          });

          test('fails when Flutter built in another app ID', () async {
            stubBundledShorebirdYaml('app_id: default-app-id');

            await expectLater(
              runWithOverrides(aarReleaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>()
                    .having(
                      (e) => e.message,
                      'message',
                      contains(
                        'built with app ID default-app-id, not $flavorAppId',
                      ),
                    )
                    .having(
                      (e) => e.hint,
                      'hint',
                      contains('--flutter-version=3.50.0'),
                    )
                    .having(
                      (e) => e.exitCode,
                      'exitCode',
                      ExitCode.config.code,
                    ),
              ),
            );
          });

          test('fails when the module has no shorebird.yaml', () async {
            stubBundledShorebirdYaml(null);

            await expectLater(
              runWithOverrides(aarReleaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>().having(
                  (e) => e.message,
                  'message',
                  contains("Couldn't read the app ID"),
                ),
              ),
            );
          });

          test('fails when the shorebird.yaml is not valid YAML', () async {
            stubBundledShorebirdYaml('app_id: [');

            await expectLater(
              runWithOverrides(aarReleaser.buildReleaseArtifacts),
              throwsA(
                isA<CommandError>().having(
                  (e) => e.message,
                  'message',
                  contains("Couldn't read the app ID"),
                ),
              ),
            );
          });
        });

        group('when a patch signing key path is provided', () {
          const base64PublicKey = 'base64PublicKey';

          setUp(() {
            final patchSigningPublicKeyFile = File(
              p.join(
                Directory.systemTemp.createTempSync().path,
                'patch-signing-public-key.pem',
              ),
            )..createSync(recursive: true);
            when(
              () => argResults[CommonArguments.publicKeyArg.name],
            ).thenReturn(patchSigningPublicKeyFile.path);
            when(
              () => argResults.wasParsed(CommonArguments.publicKeyArg.name),
            ).thenReturn(true);

            when(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: any(named: 'buildNumber'),
                targetPlatforms: any(named: 'targetPlatforms'),
                args: any(named: 'args'),
                base64PublicKey: any(named: 'base64PublicKey'),
              ),
            ).thenAnswer((_) async => File(''));

            when(
              () => codeSigner.base64PublicKeyFromPem(any()),
            ).thenReturn(base64PublicKey);
          });

          test(
            'encodes the patch signing public key and forward it to buildAar',
            () async {
              await runWithOverrides(() => aarReleaser.buildReleaseArtifacts());

              verify(
                () => artifactBuilder.buildAar(
                  releaseVersion: any(named: 'releaseVersion'),
                  buildNumber: buildNumber,
                  targetPlatforms: any(named: 'targetPlatforms'),
                  args: any(named: 'args'),
                  base64PublicKey: base64PublicKey,
                ),
              ).called(1);
            },
          );
        });

        group('when --obfuscate is passed', () {
          setUp(() {
            when(() => argResults['obfuscate']).thenReturn(true);
            when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
            when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
            when(
              () => shorebirdFlutter.resolveFlutterVersion(any()),
            ).thenAnswer((_) async => Version(3, 41, 2));
            // AAR is an Android pipeline target; addObfuscationMapArgs
            // consults this helper to decide whether to pass --strip.
            // On pre-3.44 Flutter we still pre-strip in gen_snapshot.
            when(
              () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
                platform: any(named: 'platform'),
                flutterRevision: any(named: 'flutterRevision'),
              ),
            ).thenAnswer((_) async => true);
            // Simulate the build creating the obfuscation map.
            when(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: any(named: 'buildNumber'),
                targetPlatforms: any(named: 'targetPlatforms'),
                args: any(named: 'args'),
              ),
            ).thenAnswer((_) async {
              final mapPath = p.join(
                projectRoot.path,
                'build',
                'shorebird',
                'obfuscation_map.json',
              );
              File(mapPath)
                ..createSync(recursive: true)
                ..writeAsStringSync('{}');
            });
          });

          test('injects --save-obfuscation-map into build args', () async {
            await runWithOverrides(aarReleaser.buildReleaseArtifacts);

            final captured = verify(
              () => artifactBuilder.buildAar(
                releaseVersion: any(named: 'releaseVersion'),
                buildNumber: any(named: 'buildNumber'),
                targetPlatforms: any(named: 'targetPlatforms'),
                args: captureAny(named: 'args'),
              ),
            ).captured;

            final args = captured.last as List<String>;
            expect(
              args.any(
                (a) => a.startsWith(
                  '--extra-gen-snapshot-options=--save-obfuscation-map=',
                ),
              ),
              isTrue,
            );
          });

          test('logs detail about map location', () async {
            await runWithOverrides(aarReleaser.buildReleaseArtifacts);

            verify(
              () => logger.detail(
                any(that: startsWith('Obfuscation map saved to')),
              ),
            ).called(1);
          });
        });
      });
    });

    group('getReleaseVersion', () {
      const releaseVersion = '1.0.0';
      setUp(() {
        when(() => argResults['release-version']).thenReturn(releaseVersion);
      });

      test('returns value from argResults', () async {
        final result = await runWithOverrides(
          () =>
              aarReleaser.getReleaseVersion(releaseArtifactRoot: Directory('')),
        );
        expect(result, releaseVersion);
      });

      test('trims surrounding whitespace', () async {
        when(() => argResults['release-version']).thenReturn(' 1.0.0 ');
        final result = await runWithOverrides(
          () =>
              aarReleaser.getReleaseVersion(releaseArtifactRoot: Directory('')),
        );
        expect(result, equals('1.0.0'));
      });
    });

    group('releaseArtifactSources', () {
      late Directory stagingDirectory;
      late List<ReleaseArtifactSource> artifacts;

      setUp(() {
        stagingDirectory = Directory.systemTemp.createTempSync();
        artifacts = [
          ReleaseArtifactSource(
            path: File('libapp.so').path,
            name: Arch.arm64.arch,
            arch: Arch.arm64.arch,
            platform: ReleasePlatform.android,
            canSideload: false,
          ),
          ReleaseArtifactSource(
            path: File('release.aar').path,
            name: 'aar',
            arch: 'aar',
            platform: ReleasePlatform.android,
            canSideload: false,
          ),
        ];
        when(
          () => shorebirdAndroidArtifacts.extractAar(
            packageName: any(named: 'packageName'),
            buildNumber: any(named: 'buildNumber'),
            unzipFn: any(named: 'unzipFn'),
          ),
        ).thenAnswer((_) async => Directory('path'));
        when(
          () => codePushClientWrapper.androidArchiveReleaseArtifactSources(
            platform: any(named: 'platform'),
            aarPath: any(named: 'aarPath'),
            extractedAarDir: any(named: 'extractedAarDir'),
            architectures: any(named: 'architectures'),
            extrasDirectory: any(named: 'extrasDirectory'),
          ),
        ).thenAnswer((_) async => artifacts);
      });

      test(
        'narrows builtArchitectures to the ABIs the archive packaged',
        () async {
          expect(
            runWithOverrides(() => aarReleaser.builtArchitectures),
            equals(Arch.values.toSet()),
          );

          await runWithOverrides(
            () => aarReleaser.releaseArtifactSources(
              extrasDirectory: stagingDirectory,
            ),
          );

          expect(aarReleaser.builtArchitectures, equals({Arch.arm64}));
        },
      );

      test('returns the android archive artifacts', () async {
        final result = await runWithOverrides(
          () => aarReleaser.releaseArtifactSources(
            extrasDirectory: stagingDirectory,
          ),
        );

        expect(result, equals(artifacts));
        verify(
          () => codePushClientWrapper.androidArchiveReleaseArtifactSources(
            platform: ReleasePlatform.android,
            aarPath: any(
              named: 'aarPath',
              that: endsWith(
                p.join(
                  'build',
                  'host',
                  'outputs',
                  'repo',
                  'com',
                  'example',
                  'my_flutter_module',
                  'flutter_release',
                  '1.0',
                  'flutter_release-1.0.aar',
                ),
              ),
            ),
            extractedAarDir: Directory('path').path,
            architectures: Arch.values,
            extrasDirectory: stagingDirectory,
          ),
        ).called(1);
      });

      test('extracts the aar checking each entry', () async {
        await runWithOverrides(
          () => aarReleaser.releaseArtifactSources(
            extrasDirectory: stagingDirectory,
          ),
        );

        verify(
          () => shorebirdAndroidArtifacts.extractAar(
            packageName: any(named: 'packageName'),
            buildNumber: any(named: 'buildNumber'),
            unzipFn: extractVerifiedZip,
          ),
        ).called(1);
      });
    });

    group('updatedReleaseMetadata', () {
      test('returns expected metadata', () async {
        final metadata = UpdateReleaseMetadata.forTest();
        expect(
          aarReleaser.updatedReleaseMetadata(metadata),
          completion(metadata),
        );
      });
    });

    group('postReleaseInstructions', () {
      test('points the Flutter maven repo at the download url', () {
        when(
          () => shorebirdEnv.downloadUrl,
        ).thenReturn('https://mirror.example.com/shorebird');
        expect(
          runWithOverrides(() => aarReleaser.postReleaseInstructions),
          contains(
            "url 'https://mirror.example.com/shorebird/download.flutter.io'",
          ),
        );
      });

      test('returns expected instructions', () {
        expect(
          runWithOverrides(() => aarReleaser.postReleaseInstructions),
          equals('''

Your next steps:

1. Add the aar repo and Shorebird's maven url to your app's settings.gradle:

Note: The maven url needs to be a relative path from your settings.gradle file to the aar library. The code below assumes your Flutter module is in a sibling directory of your Android app.

${lightCyan.wrap('''
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
+       maven {
+           url '../${p.basename(shorebirdEnv.getShorebirdProjectRoot()!.path)}/${p.relative(p.join(projectRoot.path, 'release'))}'
+       }
+       maven {
-           url 'https://storage.googleapis.com/download.flutter.io'
+           url 'https://download.shorebird.dev/download.flutter.io'
+       }
    }
}
''')}

2. Add this module as a dependency in your app's build.gradle:
${lightCyan.wrap('''
dependencies {
  // ...
  releaseImplementation '${shorebirdEnv.androidPackageName}:flutter_release:$buildNumber'
  // ...
}''')}
'''),
        );
      });
    });
  });
}

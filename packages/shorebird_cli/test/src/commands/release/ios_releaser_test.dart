import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/commands/release/ios_releaser.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/executables/xcodebuild.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/os/operating_system_interface.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../matchers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(IosReleaser, () {
    late Apple apple;
    late ArgResults argResults;
    late ArtifactBuilder artifactBuilder;
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late CodeSigner codeSigner;
    late Directory projectRoot;
    late Doctor doctor;
    late FlavorValidator flavorValidator;
    late Progress progress;
    late ShorebirdLogger logger;
    late OperatingSystemInterface operatingSystemInterface;
    late ShorebirdProcess shorebirdProcess;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late ShorebirdValidator shorebirdValidator;
    late XcodeBuild xcodeBuild;
    late IosReleaser iosReleaser;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          appleRef.overrideWith(() => apple),
          artifactBuilderRef.overrideWith(() => artifactBuilder),
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          codeSignerRef.overrideWith(() => codeSigner),
          doctorRef.overrideWith(() => doctor),
          loggerRef.overrideWith(() => logger),
          osInterfaceRef.overrideWith(() => operatingSystemInterface),
          processRef.overrideWith(() => shorebirdProcess),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
          xcodeBuildRef.overrideWith(() => xcodeBuild),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(Directory(''));
      registerFallbackValue(File(''));
      registerFallbackValue(ReleasePlatform.android);
    });

    setUp(() {
      apple = MockApple();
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
      doctor = MockDoctor();
      flavorValidator = MockFlavorValidator();
      projectRoot = Directory.systemTemp.createTempSync();
      operatingSystemInterface = MockOperatingSystemInterface();
      progress = MockProgress();
      logger = MockShorebirdLogger();
      shorebirdProcess = MockShorebirdProcess();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      when(
        () => shorebirdFlutter.patchPublicKeyEncoding(),
      ).thenAnswer((_) async => PatchPublicKeyEncoding.pkcs1);
      shorebirdValidator = MockShorebirdValidator();
      xcodeBuild = MockXcodeBuild();

      when(() => argResults.rest).thenReturn([]);
      when(() => argResults.wasParsed(any())).thenReturn(false);
      when(() => argResults['flutter-version']).thenReturn('latest');

      when(() => logger.progress(any())).thenReturn(progress);

      iosReleaser = IosReleaser(
        argResults: argResults,
        flavor: null,
        target: null,
      );
    });

    group('releaseType', () {
      test('is ios', () {
        expect(iosReleaser.releaseType, ReleaseType.ios);
      });
    });

    group('minimumFlutterVersion', () {
      test('is 3.24.0', () {
        expect(iosReleaser.minimumFlutterVersion, Version(3, 24, 0));
      });
    });

    group('artifactDisplayName', () {
      test('has expected value', () {
        expect(iosReleaser.artifactDisplayName, 'iOS app');
      });
    });

    group('debugInfoFileNames', () {
      test('names the arm64 file the iOS build writes', () {
        expect(
          iosReleaser.debugInfoFileNames,
          equals({Arch.arm64: 'app.ios-arm64.symbols'}),
        );
      });
    });

    group('supplement', () {
      test('uploads under the platform supplement names', () {
        expect(iosReleaser.supplementPlatformSubdir, equals('ios'));
        expect(iosReleaser.supplementArtifactArch, equals('ios_supplement'));
      });
    });

    group('assertPreconditions', () {
      final flutterVersion = Version(3, 0, 0);

      setUp(() {
        when(() => doctor.iosCommandValidators).thenReturn([flavorValidator]);
        when(
          () => shorebirdFlutter.resolveFlutterVersion(any()),
        ).thenAnswer((_) async => flutterVersion);
        when(flavorValidator.validate).thenAnswer((_) async => []);
      });

      group('when validation fails', () {
        final exception = ValidationFailedException();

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
          ).thenThrow(exception);
        });

        test('exits with code 70', () async {
          await expectLater(
            () => runWithOverrides(iosReleaser.assertPreconditions),
            exitsWithCode(exception.exitCode),
          );
          verify(
            () => shorebirdValidator.validatePreconditions(
              checkUserIsAuthenticated: true,
              checkShorebirdInitialized: true,
              validators: [flavorValidator],
              supportedOperatingSystems: {NativePlatform.macOS},
            ),
          ).called(1);
        });
      });
    });

    group('assertArgsAreValid', () {
      group('when release-version is passed', () {
        setUp(() {
          when(() => argResults.wasParsed('release-version')).thenReturn(true);
        });

        test('exits with an error saying the flag is unsupported', () async {
          await expectLater(
            () => runWithOverrides(iosReleaser.assertArgsAreValid),
            exitsWithError(
              message:
                  '--release-version is only supported for aar and '
                  'ios-framework releases.',
              hint:
                  'Remove --release-version. This release takes its version '
                  'from your pubspec.yaml.',
            ),
          );
        });
      });

      group('when --obfuscate is not passed', () {
        test('returns normally', () async {
          await expectLater(
            runWithOverrides(iosReleaser.assertArgsAreValid),
            completes,
          );
        });
      });

      group('when --export-options-plist is provided', () {
        late Directory tempDir;

        setUp(() {
          tempDir = Directory.systemTemp.createTempSync(
            'export_options_releaser_',
          );
        });

        tearDown(() {
          tempDir.deleteSync(recursive: true);
        });

        File writePlist(String body) {
          return File(p.join(tempDir.path, 'ExportOptions.plist'))
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
$body
</dict>
</plist>
''');
        }

        test(
          '''logs error and exits with usage when manageAppVersionAndBuildNumber is true''',
          () async {
            final file = writePlist(
              '<key>manageAppVersionAndBuildNumber</key><true/>',
            );
            when(
              () => argResults[CommonArguments.exportOptionsPlistArg.name],
            ).thenReturn(file.path);

            await expectLater(
              () => runWithOverrides(iosReleaser.assertArgsAreValid),
              exitsWithCode(ExitCode.usage),
            );
            verify(
              () => logger.err(
                any(that: contains('manageAppVersionAndBuildNumber')),
              ),
            ).called(1);
          },
        );
      });
    });

    group('buildReleaseArtifacts', () {
      const flutterVersionAndRevision = '3.10.6 (83305b5088)';
      const base64PublicKey = 'base64PublicKey';

      late Directory xcarchiveDirectory;
      late Directory iosAppDirectory;

      setUp(() {
        xcarchiveDirectory = Directory.systemTemp.createTempSync();
        iosAppDirectory = Directory.systemTemp.createTempSync();
        when(() => argResults['codesign']).thenReturn(true);
        when(
          () => artifactBuilder.buildIpa(
            codesign: any(named: 'codesign'),
            flavor: any(named: 'flavor'),
            target: any(named: 'target'),
            args: any(named: 'args'),
            applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
          ),
        ).thenAnswer(
          (_) async => AppleBuildResult(kernelFile: File('/path/to/app.dill')),
        );

        when(
          () => artifactManager.getIosAppDirectory(
            xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
          ),
        ).thenReturn(iosAppDirectory);
        when(
          () => artifactManager.getXcarchiveDirectory(),
        ).thenReturn(xcarchiveDirectory);
        when(
          () => artifactManager.getIpa(),
        ).thenReturn(File(p.join(Directory.systemTemp.path, 'app.ipa')));

        when(
          () => codeSigner.base64PublicKeyFromPem(
            any(),
            encoding: PatchPublicKeyEncoding.pkcs1,
          ),
        ).thenReturn(base64PublicKey);

        when(
          () => shorebirdEnv.getShorebirdProjectRoot(),
        ).thenReturn(projectRoot);
        when(
          () => shorebirdFlutter.getVersionAndRevision(),
        ).thenAnswer((_) async => flutterVersionAndRevision);
      });

      group('when a patch signing key path is provided', () {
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
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              base64PublicKey: any(named: 'base64PublicKey'),
              ddMaxBytes: any(named: 'ddMaxBytes'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
            ),
          ).thenAnswer(
            (_) async =>
                AppleBuildResult(kernelFile: File('/path/to/app.dill')),
          );
        });

        test(
          'encodes the patch signing public key and forward it to buildIpa',
          () async {
            await runWithOverrides(() => iosReleaser.buildReleaseArtifacts());

            verify(
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                args: any(named: 'args'),
                base64PublicKey: base64PublicKey,
                applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
              ),
            ).called(1);
          },
        );

        test(
          'forwards --dd-max-bytes and asks for the release DD default',
          () async {
            when(
              () => argResults[CommonArguments.ddMaxBytesArg.name],
            ).thenReturn('0');
            await runWithOverrides(() => iosReleaser.buildReleaseArtifacts());

            verify(
              () => artifactBuilder.buildIpa(
                codesign: any(named: 'codesign'),
                flavor: any(named: 'flavor'),
                target: any(named: 'target'),
                args: any(named: 'args'),
                base64PublicKey: any(named: 'base64PublicKey'),
                ddMaxBytes: 0,
                applyLegacyDdDefault: true,
              ),
            ).called(1);
          },
        );
      });

      group('when not codesigning', () {
        setUp(() {
          when(() => argResults['codesign']).thenReturn(false);
        });

        test('logs warning about patching', () async {
          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verify(
            () => logger.info(
              '''Building for device with codesigning disabled. You will have to manually codesign before deploying to device.''',
            ),
          ).called(1);
          verify(
            () => logger.warn(
              '''shorebird preview will not work for releases created with "--no-codesign". However, you can still preview your app by signing the generated .xcarchive in Xcode.''',
            ),
          ).called(1);
          verify(
            () => logger.warn(
              any(
                that: allOf(
                  contains('Manage Version and Build Number'),
                  contains('Patches will then fail to apply'),
                ),
              ),
            ),
          ).called(1);
        });
      });

      group('when --split-debug-info is passed', () {
        void buildWritesSymbols(String fixtureName) {
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
            ),
          ).thenAnswer((_) async {
            File(
              p.join(fixturesDirectory, 'dsym', fixtureName),
            ).copySync(
              (File(
                p.join(projectRoot.path, 'symbols', 'app.ios-arm64.symbols'),
              )..createSync(recursive: true)).path,
            );
            return AppleBuildResult(kernelFile: File('/path/to/app.dill'));
          });
        }

        setUp(() {
          when(
            () => argResults.rest,
          ).thenReturn(['--split-debug-info', 'symbols']);
        });

        test('warns when the dSYM has no __debug_info', () async {
          buildWritesSymbols('no_debug_info.dwarf');

          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verify(
            () => logger.warn(
              any(
                that: allOf(
                  startsWith(
                    '${p.join('symbols', 'app.ios-arm64.symbols')} has no '
                    'Dart debug info',
                  ),
                  contains('Xcode 27'),
                ),
              ),
            ),
          ).called(1);
        });

        test('does not warn when the dSYM has __debug_info', () async {
          buildWritesSymbols('with_debug_info.dwarf');

          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verifyNever(
            () => logger.warn(any(that: contains('no Dart debug info'))),
          );
        });

        test('checks the --obfuscate default directory', () async {
          when(() => argResults.rest).thenReturn([]);
          when(() => argResults['obfuscate']).thenReturn(true);
          when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
          when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
          when(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: any(named: 'platform'),
              flutterRevision: any(named: 'flutterRevision'),
            ),
          ).thenAnswer((_) async => true);
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
            ),
          ).thenAnswer((_) async {
            File(
                p.join(
                  projectRoot.path,
                  'build',
                  'shorebird',
                  'obfuscation_map.json',
                ),
              )
              ..createSync(recursive: true)
              ..writeAsStringSync('{}');
            File(
              p.join(fixturesDirectory, 'dsym', 'no_debug_info.dwarf'),
            ).copySync(
              (File(
                p.join(
                  projectRoot.path,
                  'build',
                  'shorebird',
                  'symbols',
                  'app.ios-arm64.symbols',
                ),
              )..createSync(recursive: true)).path,
            );
            return AppleBuildResult(kernelFile: File('/path/to/app.dill'));
          });

          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verify(
            () => logger.warn(
              any(
                that: startsWith(
                  '${p.join('build', 'shorebird', 'symbols')}'
                  '${p.separator}app.ios-arm64.symbols has no Dart debug info',
                ),
              ),
            ),
          ).called(1);
        });

        test('does not warn when the build wrote no symbols file', () async {
          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verifyNever(
            () => logger.warn(any(that: contains('no Dart debug info'))),
          );
        });
      });

      group('when platform was specified via arg results rest', () {
        setUp(() {
          when(() => argResults.rest).thenReturn(['ios', '--verbose']);
        });

        test('verifies artifacts exist and returns xcarchive path', () async {
          expect(
            await runWithOverrides(iosReleaser.buildReleaseArtifacts),
            equals(xcarchiveDirectory),
          );

          verify(() => artifactManager.getXcarchiveDirectory()).called(1);
          verify(
            () => artifactManager.getIosAppDirectory(
              xcarchiveDirectory: xcarchiveDirectory,
            ),
          ).called(1);
          verify(
            () => artifactBuilder.buildIpa(
              args: ['--verbose'],
              applyLegacyDdDefault: true,
            ),
          ).called(1);
        });
      });

      test('verifies artifacts exist and returns xcarchive path', () async {
        expect(
          await runWithOverrides(iosReleaser.buildReleaseArtifacts),
          equals(xcarchiveDirectory),
        );

        verify(() => artifactManager.getXcarchiveDirectory()).called(1);
        verify(
          () => artifactManager.getIosAppDirectory(
            xcarchiveDirectory: xcarchiveDirectory,
          ),
        ).called(1);
      });

      group('when xcarchive not found after build', () {
        setUp(() {
          when(() => artifactManager.getXcarchiveDirectory()).thenReturn(null);
        });

        test(
          'exits with an error saying the .xcarchive was not found',
          () async {
            await expectLater(
              () => runWithOverrides(iosReleaser.buildReleaseArtifacts),
              exitsWithError(
                message:
                    'Unable to find the .xcarchive directory in the iOS build '
                    'output.',
                hint: 'Re-run with --verbose to see the build output.',
                exitCode: ExitCode.software,
              ),
            );
          },
        );
      });

      group('when app not found after build', () {
        setUp(() {
          when(
            () => artifactManager.getIosAppDirectory(
              xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
            ),
          ).thenReturn(null);
        });

        test('exits with an error saying the .app was not found', () async {
          await expectLater(
            () => runWithOverrides(iosReleaser.buildReleaseArtifacts),
            exitsWithError(
              message: 'Unable to find the .app directory in the .xcarchive.',
              hint: 'Re-run with --verbose to see the build output.',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when an app extension version does not match the app', () {
        setUp(() {
          String plist(String shortVersion, String version) =>
              '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleShortVersionString</key>
	<string>$shortVersion</string>
	<key>CFBundleVersion</key>
	<string>$version</string>
</dict>
</plist>
''';

          File(
            p.join(iosAppDirectory.path, 'Info.plist'),
          ).writeAsStringSync(plist('1.15.67', '250'));
          final extensionDirectory = Directory(
            p.join(
              iosAppDirectory.path,
              'PlugIns',
              'NotificationService.appex',
            ),
          )..createSync(recursive: true);
          File(
            p.join(extensionDirectory.path, 'Info.plist'),
          ).writeAsStringSync(plist('1.15.32', '250'));
        });

        test('warns but does not fail the release', () async {
          expect(
            await runWithOverrides(iosReleaser.buildReleaseArtifacts),
            equals(xcarchiveDirectory),
          );

          verify(
            () => logger.warn(
              any(
                that: allOf(
                  contains('NotificationService.appex'),
                  contains('ITMS-90473'),
                ),
              ),
            ),
          ).called(1);
        });
      });

      group('when codesigning and ipa not found after build', () {
        setUp(() {
          when(() => argResults['codesign']).thenReturn(true);
          when(() => artifactManager.getIpa()).thenReturn(null);
        });

        test('exits with an error saying no .ipa was exported', () async {
          await expectLater(
            () => runWithOverrides(iosReleaser.buildReleaseArtifacts),
            exitsWithError(
              message: contains('`flutter build ipa` exported no .ipa'),
              hint: contains('Run: shorebird release ios --no-codesign'),
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when not codesigning and ipa not found after build', () {
        setUp(() {
          when(() => argResults['codesign']).thenReturn(false);
          when(() => artifactManager.getIpa()).thenReturn(null);
        });

        test('does not check for the ipa and returns xcarchive path', () async {
          expect(
            await runWithOverrides(iosReleaser.buildReleaseArtifacts),
            equals(xcarchiveDirectory),
          );

          verifyNever(() => artifactManager.getIpa());
        });
      });

      group('when --obfuscate is passed', () {
        setUp(() {
          when(() => argResults['obfuscate']).thenReturn(true);
          when(() => argResults.wasParsed('obfuscate')).thenReturn(true);
          when(() => shorebirdEnv.flutterRevision).thenReturn('deadbeef');
          // iOS always pre-strips in gen_snapshot (AGP isn't in the pipeline).
          when(
            () => shorebirdFlutter.shouldPreStripLibappInGenSnapshot(
              platform: any(named: 'platform'),
              flutterRevision: any(named: 'flutterRevision'),
            ),
          ).thenAnswer((_) async => true);
          // By default, simulate the build creating the obfuscation map.
          when(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: any(named: 'args'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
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
            return AppleBuildResult(
              kernelFile: File('/path/to/app.dill'),
            );
          });
        });

        test('injects --save-obfuscation-map into build args', () async {
          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          final captured = verify(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: captureAny(named: 'args'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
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

        test('auto-defaults --split-debug-info when not provided', () async {
          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          final captured = verify(
            () => artifactBuilder.buildIpa(
              codesign: any(named: 'codesign'),
              flavor: any(named: 'flavor'),
              target: any(named: 'target'),
              args: captureAny(named: 'args'),
              applyLegacyDdDefault: any(named: 'applyLegacyDdDefault'),
            ),
          ).captured;

          final args = captured.last as List<String>;
          expect(
            args.any(
              (a) => a.startsWith('--split-debug-info='),
            ),
            isTrue,
          );
        });

        test('logs detail about map location', () async {
          await runWithOverrides(iosReleaser.buildReleaseArtifacts);

          verify(
            () => logger.detail(
              any(that: startsWith('Obfuscation map saved to')),
            ),
          ).called(1);
        });
      });
    });

    group('getReleaseVersion', () {
      late Directory xcarchiveDirectory;

      setUp(() {
        xcarchiveDirectory = Directory.systemTemp.createTempSync();
      });

      group('when plist does not exist', () {
        test('exits with an error naming the missing file', () async {
          await expectLater(
            () => runWithOverrides(
              () => iosReleaser.getReleaseVersion(
                releaseArtifactRoot: xcarchiveDirectory,
              ),
            ),
            exitsWithError(
              message:
                  'No Info.plist file found at '
                  '${p.join(xcarchiveDirectory.path, 'Info.plist')}',
              exitCode: ExitCode.software,
            ),
          );
        });
      });

      group('when plist contains version number', () {
        setUp(() {
          File(p.join(xcarchiveDirectory.path, 'Info.plist'))
            ..createSync()
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>ApplicationProperties</key>
	<dict>
		<key>ApplicationPath</key>
		<string>Applications/Runner.app</string>
		<key>Architectures</key>
		<array>
			<string>arm64</string>
		</array>
		<key>CFBundleIdentifier</key>
		<string>com.shorebird.timeShift</string>
		<key>CFBundleShortVersionString</key>
		<string>1.2.3</string>
		<key>CFBundleVersion</key>
		<string>1</string>
	</dict>
	<key>ArchiveVersion</key>
	<integer>2</integer>
	<key>Name</key>
	<string>Runner</string>
	<key>SchemeName</key>
	<string>Runner</string>
</dict>
</plist>''');
        });

        test('returns version number from plist', () async {
          expect(
            await runWithOverrides(
              () => iosReleaser.getReleaseVersion(
                releaseArtifactRoot: xcarchiveDirectory,
              ),
            ),
            equals('1.2.3+1'),
          );
        });
      });
    });

    group('uploadReleaseArtifacts', () {
      const appId = 'appId';
      const releaseVersion = '1.0.0';
      const flutterRevision = 'deadbeef';
      const flutterVersion = '3.22.0';
      const codesign = true;
      const podfileLockContent = 'podfile-lock';

      final release = Release(
        id: 42,
        appId: appId,
        version: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        displayName: '1.2.3+1',
        platforms: const {},
        createdAt: DateTime(2023),
        updatedAt: DateTime(2023),
      );

      late Directory xcarchiveDirectory;
      late Directory iosAppDirectory;

      setUp(() {
        when(() => argResults['codesign']).thenReturn(codesign);
        when(
          () => shorebirdEnv.getShorebirdProjectRoot(),
        ).thenReturn(projectRoot);

        xcarchiveDirectory = Directory.systemTemp.createTempSync();
        iosAppDirectory = Directory.systemTemp.createTempSync();
        when(
          artifactManager.getXcarchiveDirectory,
        ).thenReturn(xcarchiveDirectory);
        when(
          () => artifactManager.getIosAppDirectory(
            xcarchiveDirectory: any(named: 'xcarchiveDirectory'),
          ),
        ).thenReturn(iosAppDirectory);
        when(
          () => codePushClientWrapper.createIosReleaseArtifacts(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            xcarchivePath: any(named: 'xcarchivePath'),
            runnerPath: any(named: 'runnerPath'),
            isCodesigned: any(named: 'isCodesigned'),
            podfileLockHash: any(named: 'podfileLockHash'),
          ),
        ).thenAnswer((_) async => {});
        when(
          () => shorebirdEnv.iosPodfileLockHash,
        ).thenReturn('${sha256.convert(utf8.encode(podfileLockContent))}');
      });

      test('forwards call to codePushClientWrapper', () async {
        await runWithOverrides(
          () => iosReleaser.uploadReleaseArtifacts(
            release: release,
            appId: appId,
          ),
        );

        verify(
          () => codePushClientWrapper.createIosReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            xcarchivePath: xcarchiveDirectory.path,
            runnerPath: iosAppDirectory.path,
            isCodesigned: codesign,
            podfileLockHash:
                '${sha256.convert(utf8.encode(podfileLockContent))}',
          ),
        ).called(1);
      });

      group('when obfuscation map exists', () {
        setUp(() {
          // Create the obfuscation map file at the expected path.
          File(
              p.join(
                projectRoot.path,
                'build',
                'shorebird',
                'obfuscation_map.json',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('{"key": "value"}');
        });

        test('passes obfuscation map path to wrapper', () async {
          await runWithOverrides(
            () => iosReleaser.uploadReleaseArtifacts(
              release: release,
              appId: appId,
            ),
          );

          verify(
            () => codePushClientWrapper.createIosReleaseArtifacts(
              appId: appId,
              releaseId: release.id,
              xcarchivePath: xcarchiveDirectory.path,
              runnerPath: iosAppDirectory.path,
              isCodesigned: codesign,
              podfileLockHash:
                  '${sha256.convert(utf8.encode(podfileLockContent))}',
            ),
          ).called(1);
        });
      });
    });

    group('updatedReleaseMetadata', () {
      const flutterRevision = '853d13d954df3b6e9c2f07b72062f33c52a9a64b';
      const operatingSystem = 'macOS';
      const operatingSystemVersion = '11.0.0';
      const xcodeVersion = '123';
      const flutterVersionOverride = '1.2.3';
      const metadata = UpdateReleaseMetadata(
        releasePlatform: ReleasePlatform.ios,
        flutterVersionOverride: flutterVersionOverride,
        includesPublicKey: false,
        environment: BuildEnvironmentMetadata(
          flutterRevision: flutterRevision,
          operatingSystem: operatingSystem,
          operatingSystemVersion: operatingSystemVersion,
          shorebirdVersion: packageVersion,
          shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
          usesShorebirdCodePushPackage: true,
        ),
      );

      setUp(() {
        when(() => xcodeBuild.version()).thenAnswer((_) async => xcodeVersion);
      });

      test('returns expected metadata', () async {
        expect(
          runWithOverrides(() => iosReleaser.updatedReleaseMetadata(metadata)),
          completion(
            const UpdateReleaseMetadata(
              releasePlatform: ReleasePlatform.ios,
              flutterVersionOverride: flutterVersionOverride,
              includesPublicKey: false,
              environment: BuildEnvironmentMetadata(
                flutterRevision: flutterRevision,
                operatingSystem: operatingSystem,
                operatingSystemVersion: operatingSystemVersion,
                shorebirdVersion: packageVersion,
                shorebirdYaml: ShorebirdYaml(appId: 'app-id'),
                usesShorebirdCodePushPackage: true,
                xcodeVersion: xcodeVersion,
              ),
            ),
          ),
        );
      });
    });

    group('postReleaseInstructions', () {
      late Directory xcarchiveDirectory;

      setUp(() {
        xcarchiveDirectory = Directory.systemTemp.createTempSync();
        when(
          () => artifactManager.getXcarchiveDirectory(),
        ).thenReturn(xcarchiveDirectory);
      });

      group('when codesigning', () {
        setUp(() {
          when(() => argResults['codesign']).thenReturn(true);
        });

        test('prints ipa upload steps', () {
          expect(
            runWithOverrides(() => iosReleaser.postReleaseInstructions),
            equals('''

Your next step is to upload your app to App Store Connect.

To upload to the App Store, do one of the following:
    1. Open ${lightCyan.wrap(p.relative(xcarchiveDirectory.path))} in Xcode and use the "Distribute App" flow.
    2. Drag and drop the ${lightCyan.wrap('build/ios/ipa/*.ipa')} bundle into the Apple Transporter macOS app (https://apps.apple.com/us/app/transporter/id1450874784).
    3. Run ${lightCyan.wrap('xcrun altool --upload-app --type ios -f ${p.relative('build/ios/ipa/*.ipa')} --apiKey your_api_key --apiIssuer your_issuer_id')}.
       See "man altool" for details about how to authenticate with the App Store Connect API key.
'''),
          );
        });
      });

      group('when not codesigning', () {
        setUp(() {
          when(() => argResults['codesign']).thenReturn(false);
        });

        test('prints xcarchive upload steps', () {
          expect(
            runWithOverrides(() => iosReleaser.postReleaseInstructions),
            equals('''

Your next step is to submit the archive at ${lightCyan.wrap(p.relative(xcarchiveDirectory.path))} to the App Store using Xcode.

You can open the archive in Xcode by running:
    ${lightCyan.wrap('open ${p.relative(xcarchiveDirectory.path)}')}

${styleBold.wrap('Make sure to uncheck "Manage Version and Build Number" in the Distribute App dialog.')}
If left checked, Xcode will rewrite the build number in the uploaded IPA, so the version that ships will not match the one Shorebird recorded for this release, and patches will fail to apply.
'''),
          );
        });
      });
    });
  }, testOn: 'mac-os');
}

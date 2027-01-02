import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:pubspec_parse/pubspec_parse.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(CacheCorruptedException, () {
    test('defaults to advising a full cache wipe', () {
      const exception = CacheCorruptedException('Could not read a file.');

      expect(
        exception.toString(),
        'Could not read a file. Your Shorebird installation may be corrupted. '
        "Try running 'shorebird cache clean' and retrying.",
      );
    });

    test('uses a caller-supplied remedy in place of the wipe', () {
      const exception = CacheCorruptedException(
        'Could not move /cache/abc123 aside.',
        remedy: 'Remove /cache/abc123 and run this command again.',
      );

      // Wiping the cache takes every other installed revision with it, so a
      // caller that knows the smaller repair has to be able to say so.
      expect(
        exception.toString(),
        'Could not move /cache/abc123 aside. '
        'Remove /cache/abc123 and run this command again.',
      );
      expect(exception.toString(), isNot(contains('shorebird cache clean')));
    });
  });

  group(ShorebirdEnv, () {
    const flutterRevision = 'test-flutter-revision';
    late TestNativePlatform platform;
    late Directory shorebirdRoot;
    late Uri platformScript;
    late ShorebirdEnv shorebirdEnv;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        () => body(),
        values: {
          platformRef.overrideWith(() => platform),
          isJsonModeRef.overrideWith(() => false),
        },
      );
    }

    setUp(() {
      shorebirdRoot = Directory.systemTemp.createTempSync();
      platformScript = Uri.file(
        p.join(shorebirdRoot.path, 'bin', 'cache', 'shorebird.snapshot'),
      );
      File(p.join(shorebirdRoot.path, 'bin', 'internal', 'flutter.version'))
        ..createSync(recursive: true)
        ..writeAsStringSync(flutterRevision, flush: true);
      platform = TestNativePlatform(environment: {}, script: platformScript);
      shorebirdEnv = runWithOverrides(ShorebirdEnv.new);
    });

    group('copyWith', () {
      test('creates a new instance with the provided values', () {
        final newEnv = runWithOverrides(
          () => shorebirdEnv.copyWith(flutterRevisionOverride: 'test'),
        );
        expect(newEnv, isNot(same(shorebirdEnv)));
        expect(newEnv.flutterRevision, equals('test'));
      });

      test('uses existing values when not provided', () {
        final newEnv = runWithOverrides(() => shorebirdEnv.copyWith());
        expect(newEnv, isNot(same(shorebirdEnv)));
        expect(
          runWithOverrides(() => newEnv.flutterRevision),
          equals(flutterRevision),
        );
      });

      test('preserves flutterProjectRootOverride', () {
        final tempDir = Directory.systemTemp.createTempSync();
        final env = ShorebirdEnv(flutterProjectRootOverride: tempDir.path);
        final copied = env.copyWith(flutterRevisionOverride: 'rev-2');
        expect(copied.flutterRevision, equals('rev-2'));
        expect(copied.getFlutterProjectRoot()?.path, equals(tempDir.path));
      });
    });

    group('configDirectory', () {
      late String home;

      setUp(() {
        home = Directory.systemTemp.createTempSync().path;
        platform = platform.copyWith(
          environment: {
            'HOME': home,
            'APPDATA': home,
            'XDG_CONFIG_HOME': p.join(home, '.config'),
          },
        );
      });

      test("is found from the scoped platform's environment", () {
        final path = runWithOverrides(() => shorebirdEnv.configDirectory.path);
        expect(path, endsWith(executableName));
        expect(p.isWithin(home, path), isTrue);
      });

      test('holds logsDirectory', () {
        final path = runWithOverrides(() => shorebirdEnv.logsDirectory.path);
        expect(path, endsWith(p.join(executableName, 'logs')));
        expect(p.isWithin(home, path), isTrue);
      });
    });

    group('getShorebirdYamlFile', () {
      test('returns correct file', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          runWithOverrides(
            () => shorebirdEnv.getShorebirdYamlFile(cwd: tempDir).path,
          ),
          equals(p.join(tempDir.path, 'shorebird.yaml')),
        );
      });
    });

    group('getFlutterProjectRoot', () {
      test('uses override when provided', () {
        final tempDir = Directory.systemTemp.createTempSync();
        final overridePubspec = File(
          p.join(tempDir.path, 'override', 'pubspec.yaml'),
        );
        final override = overridePubspec.parent.path;
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        expect(
          runWithOverrides(
            () => ShorebirdEnv(
              flutterProjectRootOverride: override,
            ).getFlutterProjectRoot(),
          ),
          isA<Directory>().having((d) => d.path, 'absolute', override),
        );
      });

      test('returns null when no Flutter project exists', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getFlutterProjectRoot()),
            getCurrentDirectory: () => tempDir,
          ),
          isNull,
        );
      });

      test('returns correct directory when Flutter project exists (root)', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        final projectRoot = IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.getFlutterProjectRoot()),
          getCurrentDirectory: () => tempDir,
        );
        expect(projectRoot!.path, equals(tempDir.path));
      });

      test(
        'returns correct directory when Flutter project exists (nested)',
        () {
          final tempDir = Directory.systemTemp.createTempSync();
          final nestedDir = Directory(p.join(tempDir.path, 'nested'));
          File(
            p.join(tempDir.path, 'pubspec.yaml'),
          ).createSync(recursive: true);
          final projectRoot = IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getFlutterProjectRoot()),
            getCurrentDirectory: () => nestedDir,
          );
          expect(projectRoot!.path, equals(tempDir.path));
        },
      );
    });

    group('getShorebirdProjectRoot', () {
      test('returns null when no Shorebird project exists', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          IOOverrides.runZoned(
            () =>
                runWithOverrides(() => shorebirdEnv.getShorebirdProjectRoot()),
            getCurrentDirectory: () => tempDir,
          ),
          isNull,
        );
      });

      test(
        'returns correct directory when Shorebird project exists (root)',
        () {
          final tempDir = Directory.systemTemp.createTempSync();
          File(
            p.join(tempDir.path, 'shorebird.yaml'),
          ).createSync(recursive: true);
          final projectRoot = IOOverrides.runZoned(
            () =>
                runWithOverrides(() => shorebirdEnv.getShorebirdProjectRoot()),
            getCurrentDirectory: () => tempDir,
          );
          expect(projectRoot!.path, equals(tempDir.path));
        },
      );

      test(
        'returns correct directory when Flutter project exists (nested)',
        () {
          final tempDir = Directory.systemTemp.createTempSync();
          final nestedDir = Directory(p.join(tempDir.path, 'nested'));
          File(
            p.join(tempDir.path, 'shorebird.yaml'),
          ).createSync(recursive: true);
          final projectRoot = IOOverrides.runZoned(
            () =>
                runWithOverrides(() => shorebirdEnv.getShorebirdProjectRoot()),
            getCurrentDirectory: () => nestedDir,
          );
          expect(projectRoot!.path, equals(tempDir.path));
        },
      );
    });

    group('flutterPinsDirectory', () {
      test('returns correct path', () {
        expect(
          runWithOverrides(() => shorebirdEnv.flutterPinsDirectory.path),
          equals(p.join(shorebirdRoot.path, 'bin', 'cache', 'flutter_pins')),
        );
      });
    });

    group('dartBinaryFile', () {
      test('returns correct path', () {
        platform = platform.copyWith(operatingSystem: NativePlatform.linux);
        expect(
          runWithOverrides(() => shorebirdEnv.dartBinaryFile.path),
          equals(
            p.join(
              shorebirdRoot.path,
              'bin',
              'cache',
              'flutter',
              flutterRevision,
              'bin',
              'dart',
            ),
          ),
        );
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        expect(
          runWithOverrides(() => shorebirdEnv.dartBinaryFile.path),
          equals(
            p.join(
              shorebirdRoot.path,
              'bin',
              'cache',
              'flutter',
              flutterRevision,
              'bin',
              'dart.bat',
            ),
          ),
        );
      });
    });

    group('iosPodfileLockFile', () {
      test('returns correct path', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        final podfileLockFile = IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.iosPodfileLockFile),
          getCurrentDirectory: () => tempDir,
        );
        expect(
          podfileLockFile.path,
          equals(p.join(tempDir.path, 'ios', 'Podfile.lock')),
        );
      });
    });

    group('iosPodfileLockHash', () {
      group('when file does not exist', () {
        test('returns null', () {
          final projectRoot = Directory.systemTemp.createTempSync();
          File(p.join(projectRoot.path, 'pubspec.yaml')).createSync();
          expect(
            IOOverrides.runZoned(
              () => runWithOverrides(() => shorebirdEnv.iosPodfileLockHash),
              getCurrentDirectory: () => projectRoot,
            ),
            isNull,
          );
        });
      });

      group('when file exists', () {
        late Directory tempDir;
        late String podfileLockHash;

        setUp(() {
          tempDir = Directory.systemTemp.createTempSync();

          // Required to resolve the project root.
          File(
            p.join(tempDir.path, 'pubspec.yaml'),
          ).createSync(recursive: true);

          const podfileLockContents = 'lock file';
          podfileLockHash = sha256
              .convert(utf8.encode(podfileLockContents))
              .toString();
          File(p.join(tempDir.path, 'ios', 'Podfile.lock'))
            ..createSync(recursive: true)
            ..writeAsStringSync(podfileLockContents);
        });

        test('returns correct hash', () {
          final actualHash = IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.iosPodfileLockHash),
            getCurrentDirectory: () => tempDir,
          );
          expect(actualHash, equals(podfileLockHash));
        });
      });
    });

    group('buildDirectory', () {
      test('returns correct path', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        Directory(p.join(tempDir.path, 'build')).createSync(recursive: true);
        final buildDirectory = IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.buildDirectory),
          getCurrentDirectory: () => tempDir,
        );
        expect(buildDirectory.path, equals(p.join(tempDir.path, 'build')));
      });
    });

    group('iosSupplementDirectory', () {
      test('returns correct path', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        Directory(
          p.join(tempDir.path, 'build', 'ios', 'shorebird'),
        ).createSync(recursive: true);
        final supplementDirectory = IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.iosSupplementDirectory),
          getCurrentDirectory: () => tempDir,
        );
        expect(
          supplementDirectory.path,
          equals(p.join(tempDir.path, 'build', 'ios', 'shorebird')),
        );
      });
    });

    group('macosPodfileLockFile', () {
      test('returns correct path', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).createSync(recursive: true);
        final podfileLockFile = IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.macosPodfileLockFile),
          getCurrentDirectory: () => tempDir,
        );
        expect(
          podfileLockFile.path,
          equals(p.join(tempDir.path, 'macos', 'Podfile.lock')),
        );
      });
    });

    group('macosPodfileLockHash', () {
      group('when file does not exist', () {
        test('returns null', () {
          final projectRoot = Directory.systemTemp.createTempSync();
          File(p.join(projectRoot.path, 'pubspec.yaml')).createSync();
          expect(
            IOOverrides.runZoned(
              () => runWithOverrides(() => shorebirdEnv.macosPodfileLockHash),
              getCurrentDirectory: () => projectRoot,
            ),
            isNull,
          );
        });
      });

      group('when file exists', () {
        late Directory tempDir;
        late String podfileLockHash;

        setUp(() {
          tempDir = Directory.systemTemp.createTempSync();

          // Required to resolve the project root.
          File(
            p.join(tempDir.path, 'pubspec.yaml'),
          ).createSync(recursive: true);

          const podfileLockContents = 'lock file';
          podfileLockHash = sha256
              .convert(utf8.encode(podfileLockContents))
              .toString();
          File(p.join(tempDir.path, 'macos', 'Podfile.lock'))
            ..createSync(recursive: true)
            ..writeAsStringSync(podfileLockContents);
        });

        test('returns correct hash', () {
          final actualHash = IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.macosPodfileLockHash),
            getCurrentDirectory: () => tempDir,
          );
          expect(actualHash, equals(podfileLockHash));
        });
      });
    });

    group('flutterBinaryFile', () {
      test('returns correct path', () {
        platform = platform.copyWith(operatingSystem: NativePlatform.linux);
        expect(
          runWithOverrides(() => shorebirdEnv.flutterBinaryFile.path),
          equals(
            p.join(
              shorebirdRoot.path,
              'bin',
              'cache',
              'flutter',
              flutterRevision,
              'bin',
              'flutter',
            ),
          ),
        );
        platform = platform.copyWith(operatingSystem: NativePlatform.windows);
        expect(
          runWithOverrides(() => shorebirdEnv.flutterBinaryFile.path),
          equals(
            p.join(
              shorebirdRoot.path,
              'bin',
              'cache',
              'flutter',
              flutterRevision,
              'bin',
              'flutter.bat',
            ),
          ),
        );
      });
    });

    group('getPubspecYamlFile', () {
      test('returns correct file', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          runWithOverrides(
            () => shorebirdEnv.getPubspecYamlFile(cwd: tempDir).path,
          ),
          equals(p.join(tempDir.path, 'pubspec.yaml')),
        );
      });
    });

    group('getPubspecLockFile', () {
      test('returns correct file', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          runWithOverrides(
            () => shorebirdEnv.getPubspecLockFile(cwd: tempDir).path,
          ),
          equals(p.join(tempDir.path, 'pubspec.lock')),
        );
      });
    });

    group('getPubspecYaml', () {
      test('returns null when pubspec.yaml does not exist', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getPubspecYaml()),
            getCurrentDirectory: () => tempDir,
          ),
          isNull,
        );
      });

      test('returns null when error occurs reading pubspec.yaml', () {
        final tempDir = Directory.systemTemp.createTempSync();
        // This is not valid utf8 so readAsString will throw.
        File(
          p.join(tempDir.path, 'pubspec.yaml'),
        ).writeAsBytesSync([999999999999]);
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getPubspecYaml()),
            getCurrentDirectory: () => tempDir,
          ),
          isNull,
        );
      });

      test('returns value when pubspec.yaml exists', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(
          p.join(tempDir.path, 'pubspec.yaml'),
        ).writeAsStringSync('name: test');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getPubspecYaml()),
            getCurrentDirectory: () => tempDir,
          ),
          isA<Pubspec>().having((p) => p.name, 'name', 'test'),
        );
      });

      test('returns value when pubspec.yaml exists '
          'and contains a malformed value', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test
publish_to: yon30c
        ''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.getPubspecYaml()),
            getCurrentDirectory: () => tempDir,
          ),
          isA<Pubspec>()
              .having((p) => p.name, 'name', 'test')
              .having((p) => p.publishTo, 'publishTo', isNull),
        );
      });
    });

    group('hasPubspecYaml', () {
      test('returns false when pubspec.yaml does not exist', () {
        final tempDir = Directory.systemTemp.createTempSync();
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.hasPubspecYaml),
            getCurrentDirectory: () => tempDir,
          ),
          isFalse,
        );
      });

      test('returns true when pubspec.yaml does exist', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(
          p.join(tempDir.path, 'pubspec.yaml'),
        ).writeAsStringSync('name: test');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.hasPubspecYaml),
            getCurrentDirectory: () => tempDir,
          ),
          isTrue,
        );
      });

      test('returns true even if pubspec.yaml contains malformed values', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test
publish_to: yon30c
        ''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.hasPubspecYaml),
            getCurrentDirectory: () => tempDir,
          ),
          isTrue,
        );
      });
    });

    group('hasShorebirdYaml', () {
      test('returns false when shorebird.yaml does not exist', () {
        final tempDir = Directory('temp');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.hasShorebirdYaml),
            getCurrentDirectory: () => tempDir,
          ),
          isFalse,
        );
      });

      test('returns true when shorebird.yaml does exist', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(
          p.join(tempDir.path, 'shorebird.yaml'),
        ).writeAsStringSync('app_id: test-app-id');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.hasShorebirdYaml),
            getCurrentDirectory: () => tempDir,
          ),
          isTrue,
        );
      });
    });

    group('pubspecContainsShorebirdYaml', () {
      test('returns false when pubspec.yaml does not '
          'contain shorebird.yaml in assets', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(
          p.join(tempDir.path, 'pubspec.yaml'),
        ).writeAsStringSync('name: test');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(
              () => shorebirdEnv.pubspecContainsShorebirdYaml,
            ),
            getCurrentDirectory: () => tempDir,
          ),
          isFalse,
        );
      });

      test('returns false when pubspec.yaml contains empty flutter config', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test
flutter:''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(
              () => shorebirdEnv.pubspecContainsShorebirdYaml,
            ),
            getCurrentDirectory: () => tempDir,
          ),
          isFalse,
        );
      });

      test('returns true when pubspec.yaml does '
          'contain shorebird.yaml in assets', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test
flutter:
  assets:
    - shorebird.yaml
''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(
              () => shorebirdEnv.pubspecContainsShorebirdYaml,
            ),
            getCurrentDirectory: () => tempDir,
          ),
          isTrue,
        );
      });
    });

    group('androidPackageName', () {
      test(
        'returns null when pubspec.yaml does not contain android module',
        () {
          final tempDir = Directory.systemTemp.createTempSync();
          File(
            p.join(tempDir.path, 'pubspec.yaml'),
          ).writeAsStringSync('name: test');
          expect(
            IOOverrides.runZoned(
              () => runWithOverrides(() => shorebirdEnv.androidPackageName),
              getCurrentDirectory: () => tempDir,
            ),
            isNull,
          );
        },
      );

      test('returns correct package name when '
          'pubspec.yaml contains android module', () {
        final tempDir = Directory.systemTemp.createTempSync();
        File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test
flutter:
  module:
    androidPackage: test-package
''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.androidPackageName),
            getCurrentDirectory: () => tempDir,
          ),
          equals('test-package'),
        );
      });
    });

    group('flutterRevision', () {
      test('returns correct revision', () {
        const revision = 'test-revision';
        File(p.join(shorebirdRoot.path, 'bin', 'internal', 'flutter.version'))
          ..createSync(recursive: true)
          ..writeAsStringSync(revision, flush: true);
        expect(
          runWithOverrides(() => shorebirdEnv.flutterRevision),
          equals(revision),
        );
      });

      test('trims revision file content', () {
        const revision = '''

test-revision

\r\n
''';
        File(p.join(shorebirdRoot.path, 'bin', 'internal', 'flutter.version'))
          ..createSync(recursive: true)
          ..writeAsStringSync(revision, flush: true);

        expect(
          runWithOverrides(() => shorebirdEnv.flutterRevision),
          'test-revision',
        );
      });

      test('uses override when provided', () {
        const revision = 'test-revision';
        const override = 'override-revision';
        File(p.join(shorebirdRoot.path, 'bin', 'internal', 'flutter.version'))
          ..createSync(recursive: true)
          ..writeAsStringSync(revision, flush: true);
        expect(
          runWithOverrides(
            () => const ShorebirdEnv(
              flutterRevisionOverride: override,
            ).flutterRevision,
          ),
          equals(override),
        );
      });
    });

    group('usesShorebirdCodePushPackage', () {
      group('when pubspec.yaml does not contain shorebird_code_push', () {
        setUp(() {
          final tempDir = Directory.systemTemp.createTempSync();
          File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test

dependencies:
  clock: ^1.1.2
  collection: ^1.19.1
  crypto: ^3.0.6
  dart_frog: ^1.2.4
''');
          shorebirdEnv = runWithOverrides(
            () => ShorebirdEnv(flutterProjectRootOverride: tempDir.path),
          );
        });

        test('returns false', () {
          expect(
            runWithOverrides(() => shorebirdEnv.usesShorebirdCodePushPackage),
            isFalse,
          );
        });
      });

      group('when pubspec.yaml contains shorebird_code_push', () {
        setUp(() {
          final tempDir = Directory.systemTemp.createTempSync();
          File(p.join(tempDir.path, 'pubspec.yaml')).writeAsStringSync('''
name: test

dependencies:
  clock: ^1.1.2
  collection: ^1.19.1
  crypto: ^3.0.6
  dart_frog: ^1.2.4
  shorebird_code_push: ^1.0.0
''');
          shorebirdEnv = runWithOverrides(
            () => ShorebirdEnv(flutterProjectRootOverride: tempDir.path),
          );
        });

        test('returns true', () {
          expect(
            runWithOverrides(() => shorebirdEnv.usesShorebirdCodePushPackage),
            isTrue,
          );
        });
      });
    });

    group('shorebirdEngineRevision', () {
      test('returns correct revision', () {
        const engineRevision = 'test-revision';
        File(
            p.join(
              shorebirdRoot.path,
              'bin',
              'cache',
              'flutter',
              flutterRevision,
              'bin',
              'internal',
              'engine.version',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(engineRevision, flush: true);
        expect(
          runWithOverrides(() => shorebirdEnv.shorebirdEngineRevision),
          equals(engineRevision),
        );
      });
    });

    group('downloadUrl', () {
      test('defaults to download.shorebird.dev', () {
        expect(
          runWithOverrides(() => shorebirdEnv.downloadUrl),
          equals('https://download.shorebird.dev'),
        );
      });

      test('returns SHOREBIRD_DOWNLOAD_URL when set', () {
        platform = platform.copyWith(
          environment: {
            'SHOREBIRD_DOWNLOAD_URL': 'http://localhost:8080',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.downloadUrl),
          equals('http://localhost:8080'),
        );
      });

      test('strips a trailing slash', () {
        platform = platform.copyWith(
          environment: {
            'SHOREBIRD_DOWNLOAD_URL': 'https://mirror.example.com/sb/',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.downloadUrl),
          equals('https://mirror.example.com/sb'),
        );
      });

      test('ignores an empty SHOREBIRD_DOWNLOAD_URL', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_DOWNLOAD_URL': ''},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.downloadUrl),
          equals('https://download.shorebird.dev'),
        );
      });

      test('ignores FLUTTER_STORAGE_BASE_URL', () {
        platform = platform.copyWith(
          environment: {
            'FLUTTER_STORAGE_BASE_URL': 'https://storage.flutter-io.cn',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.downloadUrl),
          equals('https://download.shorebird.dev'),
        );
      });
    });

    group('flutterGitUrl', () {
      test('defaults to the Shorebird Flutter fork on GitHub', () {
        expect(
          runWithOverrides(() => shorebirdEnv.flutterGitUrl),
          equals('https://github.com/shorebirdtech/flutter.git'),
        );
      });

      test('returns SHOREBIRD_FLUTTER_GIT_URL when set', () {
        platform = platform.copyWith(
          environment: {
            'SHOREBIRD_FLUTTER_GIT_URL': 'https://git.example.com/flutter.git',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.flutterGitUrl),
          equals('https://git.example.com/flutter.git'),
        );
      });

      test('ignores an empty SHOREBIRD_FLUTTER_GIT_URL', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_FLUTTER_GIT_URL': ''},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.flutterGitUrl),
          equals(defaultFlutterGitUrl),
        );
      });
    });

    group('bundletoolUrl', () {
      test('defaults to the bundletool GitHub release', () {
        expect(
          runWithOverrides(() => shorebirdEnv.bundletoolUrl),
          equals(defaultBundletoolUrl),
        );
      });

      test('returns SHOREBIRD_BUNDLETOOL_URL when set', () {
        platform = platform.copyWith(
          environment: {
            'SHOREBIRD_BUNDLETOOL_URL': 'https://mirror.example.com/bt.jar',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.bundletoolUrl),
          equals('https://mirror.example.com/bt.jar'),
        );
      });

      test('ignores an empty SHOREBIRD_BUNDLETOOL_URL', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_BUNDLETOOL_URL': ''},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.bundletoolUrl),
          equals(defaultBundletoolUrl),
        );
      });
    });

    group('hostedUrl', () {
      test('returns hosted url from env if available', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': 'https://example.com'},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.hostedUri),
          equals(Uri.parse('https://example.com')),
        );
      });

      test('ignores base_url in shorebird.yaml', () {
        final directory = Directory.systemTemp.createTempSync();
        File(p.join(directory.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: test-id
base_url: https://example.com''');
        IOOverrides.runZoned(
          () => runWithOverrides(() {
            expect(shorebirdEnv.hostedUri, isNull);
            expect(
              shorebirdEnv.hostedEnvironment,
              equals(productionEnvironment),
            );
          }),
          getCurrentDirectory: () => directory,
        );
      });

      group('with --dev', () {
        R runInDevMode<R>(R Function() body) => runScoped(
          () => runWithOverrides(body),
          values: {isDevModeRef.overrideWith(() => true)},
        );

        test('returns the dev server over shorebird.yaml', () {
          final directory = Directory.systemTemp.createTempSync();
          File(p.join(directory.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: test-id
base_url: https://example.com''');
          expect(
            IOOverrides.runZoned(
              () => runInDevMode(() => shorebirdEnv.hostedUri),
              getCurrentDirectory: () => directory,
            ),
            equals(Uri.parse('https://api-dev.shorebird.dev')),
          );
        });

        test('returns hosted url from env if available', () {
          platform = platform.copyWith(
            environment: {'SHOREBIRD_HOSTED_URL': 'https://example.com'},
          );
          expect(
            runInDevMode(() => shorebirdEnv.hostedUri),
            equals(Uri.parse('https://example.com')),
          );
        });
      });

      test('returns null when there is no env override', () {
        expect(runWithOverrides(() => shorebirdEnv.hostedUri), isNull);
      });
    });

    group('updaterServerNotice', () {
      String? noticeFor(
        String? shorebirdYaml, {
        Map<String, String> environment = const {},
      }) {
        platform = platform.copyWith(environment: environment);
        final directory = Directory.systemTemp.createTempSync();
        addTearDown(() => directory.deleteSync(recursive: true));
        if (shorebirdYaml != null) {
          File(
            p.join(directory.path, 'shorebird.yaml'),
          ).writeAsStringSync(shorebirdYaml);
        }
        return IOOverrides.runZoned(
          () => runWithOverrides(() => shorebirdEnv.updaterServerNotice),
          getCurrentDirectory: () => directory,
        );
      }

      test('names both servers when they differ', () {
        expect(
          noticeFor('app_id: test-id\nbase_url: https://example.com'),
          equals(
            'The updater in your app will use https://example.com (base_url '
            'in shorebird.yaml); the CLI talks to https://api.shorebird.dev '
            '(set SHOREBIRD_HOSTED_URL to change it).',
          ),
        );
      });

      test('compares with SHOREBIRD_HOSTED_URL', () {
        const environment = {'SHOREBIRD_HOSTED_URL': devHostedUrl};
        expect(
          noticeFor(
            'app_id: test-id\nbase_url: $devHostedUrl/',
            environment: environment,
          ),
          isNull,
        );
        expect(
          noticeFor(
            'app_id: test-id\nbase_url: https://api.shorebird.dev',
            environment: environment,
          ),
          contains('the CLI talks to $devHostedUrl '),
        );
      });

      test('is null when base_url names the default server', () {
        expect(
          noticeFor('app_id: test-id\nbase_url: https://api.shorebird.dev/'),
          isNull,
        );
      });

      test('compares paths, for servers behind one host', () {
        const environment = {'SHOREBIRD_HOSTED_URL': 'https://example.com/a'};
        expect(
          noticeFor(
            'app_id: test-id\nbase_url: https://example.com/a/',
            environment: environment,
          ),
          isNull,
        );
        expect(
          noticeFor(
            'app_id: test-id\nbase_url: https://example.com/b',
            environment: environment,
          ),
          contains('the CLI talks to https://example.com/a '),
        );
      });

      test('leaves out credentials in either URL', () {
        expect(
          noticeFor(
            'app_id: test-id\nbase_url: https://u:one@example.com:8080?k=two',
            environment: {
              'SHOREBIRD_HOSTED_URL': 'https://u:three@example.org/api',
            },
          ),
          equals(
            'The updater in your app will use https://example.com:8080 '
            '(base_url in shorebird.yaml); the CLI talks to '
            'https://example.org/api (set SHOREBIRD_HOSTED_URL to change it).',
          ),
        );
      });

      test('is null without a base_url', () {
        expect(noticeFor(null), isNull);
        expect(noticeFor('app_id: test-id'), isNull);
        expect(noticeFor('app_id: test-id\nbase_url: ""'), isNull);
        expect(noticeFor('app_id: test-id\nbase_url: "http://["'), isNull);
      });

      test('escapes control characters in base_url', () {
        expect(
          noticeFor(r'''
app_id: test-id
base_url: "https://example.com/\e[2J\n"'''),
          isNot(matches(RegExp(r'[\x00-\x1f]'))),
        );
      });
    });

    group('canAcceptUserInput', () {
      late Stdin stdin;
      late Stdout stdout;

      setUp(() {
        stdin = MockStdin();
        stdout = MockStdout();
        when(() => stdout.hasTerminal).thenReturn(true);
      });

      bool canAcceptUserInput() => IOOverrides.runZoned(
        () => runWithOverrides(() => shorebirdEnv.canAcceptUserInput),
        stdin: () => stdin,
        stdout: () => stdout,
      );

      group('when stdin has terminal', () {
        setUp(() {
          when(() => stdin.hasTerminal).thenReturn(true);
        });

        group('when not running on CI', () {
          setUp(() {
            platform = platform.copyWith(environment: {});
          });

          test('returns true', () {
            expect(canAcceptUserInput(), isTrue);
          });
        });

        group('when running on CI', () {
          setUp(() {
            platform = platform.copyWith(environment: {'CI': ''});
          });

          test('returns false', () {
            expect(canAcceptUserInput(), isFalse);
          });
        });

        // e.g. stdout redirected to /dev/null, or a PTY with no window size.
        // mason_logger's prompts require stdout.hasTerminal.
        group('when stdout has no terminal', () {
          setUp(() {
            platform = platform.copyWith(environment: {});
            when(() => stdout.hasTerminal).thenReturn(false);
          });

          test('returns false', () {
            expect(canAcceptUserInput(), isFalse);
          });
        });
      });

      group('when stdin has no terminal', () {
        setUp(() {
          when(() => stdin.hasTerminal).thenReturn(false);
        });

        test('returns false', () {
          expect(canAcceptUserInput(), isFalse);
        });
      });
    });

    group('authServiceUri', () {
      test('returns default URI when env var is not set', () {
        platform = platform.copyWith(environment: {});
        expect(
          runWithOverrides(() => shorebirdEnv.authServiceUri),
          equals(Uri.parse('https://auth.shorebird.dev')),
        );
      });

      test('returns URI from env var when set', () {
        platform = platform.copyWith(
          environment: {
            'AUTH_SERVICE_URL': 'https://custom-auth.example.com',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.authServiceUri),
          equals(Uri.parse('https://custom-auth.example.com')),
        );
      });

      test('follows SHOREBIRD_HOSTED_URL to its auth service', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': devHostedUrl},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.authServiceUri),
          equals(Uri.parse(devAuthServiceUrl)),
        );
      });

      test('ignores base_url in shorebird.yaml', () {
        platform = platform.copyWith(environment: {});
        final directory = Directory.systemTemp.createTempSync();
        File(p.join(directory.path, 'shorebird.yaml')).writeAsStringSync('''
app_id: test-id
base_url: $devHostedUrl''');
        expect(
          IOOverrides.runZoned(
            () => runWithOverrides(() => shorebirdEnv.authServiceUri),
            getCurrentDirectory: () => directory,
          ),
          equals(Uri.parse(defaultAuthServiceUrl)),
        );
      });

      test('ignores an empty AUTH_SERVICE_URL', () {
        platform = platform.copyWith(
          environment: {
            'SHOREBIRD_HOSTED_URL': devHostedUrl,
            'AUTH_SERVICE_URL': '',
          },
        );
        expect(
          runWithOverrides(() => shorebirdEnv.authServiceUri),
          equals(Uri.parse(devAuthServiceUrl)),
        );
      });

      test('is the default for a server Shorebird does not host', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': 'http://localhost:8080'},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.authServiceUri),
          equals(Uri.parse(defaultAuthServiceUrl)),
        );
      });

      group('with --dev', () {
        R runInDevMode<R>(R Function() body) => runScoped(
          () => runWithOverrides(body),
          values: {isDevModeRef.overrideWith(() => true)},
        );

        test('follows SHOREBIRD_HOSTED_URL over --dev', () {
          platform = platform.copyWith(
            environment: {'SHOREBIRD_HOSTED_URL': 'https://api.shorebird.dev'},
          );
          expect(
            runInDevMode(() => shorebirdEnv.authServiceUri),
            equals(Uri.parse(defaultAuthServiceUrl)),
          );
        });

        test('returns the dev auth service', () {
          platform = platform.copyWith(environment: {});
          expect(
            runInDevMode(() => shorebirdEnv.authServiceUri),
            equals(Uri.parse('https://auth-dev.shorebird.dev')),
          );
        });

        test('returns URI from env var when set', () {
          platform = platform.copyWith(
            environment: {
              'AUTH_SERVICE_URL': 'https://custom-auth.example.com',
            },
          );
          expect(
            runInDevMode(() => shorebirdEnv.authServiceUri),
            equals(Uri.parse('https://custom-auth.example.com')),
          );
        });
      });
    });

    group('hostedEnvironment', () {
      test('is production by default', () {
        platform = platform.copyWith(environment: {});
        expect(
          runWithOverrides(() => shorebirdEnv.hostedEnvironment),
          equals(productionEnvironment),
        );
      });

      test('matches SHOREBIRD_HOSTED_URL by host', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': '$devHostedUrl/'},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.hostedEnvironment),
          equals(devEnvironment),
        );
      });

      test('ignores an empty SHOREBIRD_HOSTED_URL', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': ''},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.hostedEnvironment),
          equals(productionEnvironment),
        );
      });

      test('is null for a server Shorebird does not host', () {
        platform = platform.copyWith(
          environment: {'SHOREBIRD_HOSTED_URL': 'http://localhost:8080'},
        );
        expect(
          runWithOverrides(() => shorebirdEnv.hostedEnvironment),
          isNull,
        );
      });
    });

    group('authServiceMismatch', () {
      String? mismatchWith(Map<String, String> environment) {
        platform = platform.copyWith(environment: environment);
        return runWithOverrides(() => shorebirdEnv.authServiceMismatch);
      }

      test('is null by default', () {
        expect(mismatchWith({}), isNull);
      });

      test('is null when the auth service follows the server', () {
        expect(mismatchWith({'SHOREBIRD_HOSTED_URL': devHostedUrl}), isNull);
      });

      test('is null when AUTH_SERVICE_URL matches the server', () {
        expect(
          mismatchWith({
            'SHOREBIRD_HOSTED_URL': devHostedUrl,
            'AUTH_SERVICE_URL': devAuthServiceUrl,
          }),
          isNull,
        );
      });

      test('names the auth service a Shorebird server accepts', () {
        expect(
          mismatchWith({
            'SHOREBIRD_HOSTED_URL': devHostedUrl,
            'AUTH_SERVICE_URL': defaultAuthServiceUrl,
          }),
          equals(
            'api-dev.shorebird.dev accepts tokens from '
            'https://auth-dev.shorebird.dev, but AUTH_SERVICE_URL is '
            'https://auth.shorebird.dev. Unset AUTH_SERVICE_URL (or set it '
            'to https://auth-dev.shorebird.dev), then run shorebird login.',
          ),
        );
      });

      test(
        'asks for AUTH_SERVICE_URL for a server Shorebird does not host',
        () {
          expect(
            mismatchWith({'SHOREBIRD_HOSTED_URL': 'http://localhost:8080'}),
            equals(
              'localhost is not a Shorebird-hosted server, so the CLI signed '
              'in with https://auth.shorebird.dev. If localhost uses another '
              'auth service, set AUTH_SERVICE_URL to it, then run shorebird '
              'login.',
            ),
          );
        },
      );

      test('is null for another server when AUTH_SERVICE_URL is set', () {
        expect(
          mismatchWith({
            'SHOREBIRD_HOSTED_URL': 'http://localhost:8080',
            'AUTH_SERVICE_URL': 'http://localhost:3002',
          }),
          isNull,
        );
      });
    });

    group('isRunningOnCI', () {
      test('returns true if BOT variable is "true"', () {
        platform = platform.copyWith(environment: {'BOT': 'true'});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if TRAVIS variable is "true"', () {
        platform = platform.copyWith(environment: {'TRAVIS': 'true'});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if CONTINUOUS_INTEGRATION variable is "true"', () {
        platform = platform.copyWith(
          environment: {'CONTINUOUS_INTEGRATION': 'true'},
        );
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if CI variable is set', () {
        platform = platform.copyWith(environment: {'CI': ''});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if APPVEYOR variable is set', () {
        platform = platform.copyWith(environment: {'APPVEYOR': ''});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if CIRRUS_CI variable is set', () {
        platform = platform.copyWith(environment: {'CIRRUS_CI': ''});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test(
        '''returns true if AWS_REGION and CODEBUILD_INITIATOR variables are set''',
        () {
          platform = platform.copyWith(
            environment: {'AWS_REGION': '', 'CODEBUILD_INITIATOR': ''},
          );
          expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
        },
      );

      test('returns true if JENKINS_URL variable is set', () {
        platform = platform.copyWith(environment: {'JENKINS_URL': ''});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if GITHUB_ACTIONS variable is set', () {
        platform = platform.copyWith(environment: {'GITHUB_ACTIONS': ''});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns true if TF_BUILD is set', () {
        platform = platform.copyWith(environment: {'TF_BUILD': 'True'});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isTrue);
      });

      test('returns false if no relevant environment variables are set', () {
        platform = platform.copyWith(environment: {});
        expect(runWithOverrides(() => shorebirdEnv.isRunningOnCI), isFalse);
      });
    });
  });
}

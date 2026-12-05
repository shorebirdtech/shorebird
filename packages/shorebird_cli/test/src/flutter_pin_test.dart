import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/flutter_pin.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  useTempWorkingDirectory();

  group('readFlutterVersionFromShorebirdYaml', () {
    test('reads the text written, not a YAML number', () {
      expect(
        readFlutterVersionFromShorebirdYaml('flutter_version: 3.40\n'),
        equals('3.40'),
      );
    });

    test('strips quotes and a trailing comment', () {
      expect(
        readFlutterVersionFromShorebirdYaml(
          'app_id: x\nflutter_version: "3.38.7" # pinned\n',
        ),
        equals('3.38.7'),
      );
      expect(
        readFlutterVersionFromShorebirdYaml("flutter_version: '3.38'\n"),
        equals('3.38'),
      );
    });

    test('ignores an indented key and a missing one', () {
      expect(
        readFlutterVersionFromShorebirdYaml(
          'flavors:\n  flutter_version: 3.38\n',
        ),
        isNull,
      );
      expect(readFlutterVersionFromShorebirdYaml('app_id: x\n'), isNull);
    });
  });

  group('isToolchainOnlyShorebirdYaml', () {
    test('is true for a pin without app_id', () {
      expect(isToolchainOnlyShorebirdYaml('flutter_version: 3.38\n'), isTrue);
    });

    test("is false for an app's file, or one with neither key", () {
      expect(
        isToolchainOnlyShorebirdYaml('app_id: x\nflutter_version: 3.38\n'),
        isFalse,
      );
      expect(isToolchainOnlyShorebirdYaml('base_url: x\n'), isFalse);
    });
  });

  group('FlutterPin', () {
    FlutterPin pin(String value) =>
        FlutterPin(value: value, source: FlutterPinSource.flag);

    test('accepts versions, prefixes, suffixed versions and commits', () {
      for (final value in [
        '3.38',
        '3.38.7',
        '3.47.9-sb.1',
        'b9b2390',
        'b9b23902966504a9778f4c07e3a3487fa84dcb2a',
      ]) {
        expect(pin(value).formatError, isNull, reason: value);
      }
    });

    test('refuses ranges, x and channels', () {
      for (final value in ['3.38.x', '^3.38.0', '>=3.38.0', 'stable', '3']) {
        expect(pin(value).formatError, isNotNull, reason: value);
      }
    });

    test('isPrefix is true only for major.minor', () {
      expect(pin('3.38').isPrefix, isTrue);
      expect(pin('3.38.7').isPrefix, isFalse);
    });

    test('matches the versions and revisions it names', () {
      const revision = 'b9b23902966504a9778f4c07e3a3487fa84dcb2a';
      expect(pin('3.38').matches(version: '3.38.7', revision: 'x'), isTrue);
      expect(pin('3.38').matches(version: '3.39.0', revision: 'x'), isFalse);
      expect(pin('3.38').matches(version: '3.380.0', revision: 'x'), isFalse);
      expect(pin('3.38.7').matches(version: '3.38.7', revision: 'x'), isTrue);
      expect(pin('3.38.7').matches(version: '3.38.6', revision: 'x'), isFalse);
      expect(pin('b9b2390').matches(version: null, revision: revision), isTrue);
      expect(pin('3.38').matches(version: null, revision: revision), isFalse);
    });

    test('says where it came from', () {
      expect(pin('3.38').sourceDescription, 'from --flutter-version');
      expect(
        const FlutterPin(
          value: '3.38',
          source: FlutterPinSource.environment,
        ).sourceDescription,
        'from $flutterVersionEnvVar',
      );
    });
  });

  group('findFlutterPin', () {
    late Directory root;
    late Directory app;

    setUp(() {
      root = Directory.systemTemp.createTempSync();
      app = Directory(p.join(root.path, 'apps', 'app'))
        ..createSync(recursive: true);
    });

    tearDown(() => root.deleteSync(recursive: true));

    void writeYaml(Directory directory, String text) =>
        File(p.join(directory.path, 'shorebird.yaml')).writeAsStringSync(text);

    test('is null when nothing pins', () {
      writeYaml(app, 'app_id: x\n');
      expect(findFlutterPin(cwd: app, environment: {}), isNull);
    });

    test('reads a workspace root pin from below it', () {
      writeYaml(root, 'flutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\n');
      final pin = findFlutterPin(cwd: app, environment: {})!;
      expect(pin.value, equals('3.38'));
      expect(pin.source, equals(FlutterPinSource.shorebirdYaml));
      expect(pin.file!.path, equals(p.join(root.path, 'shorebird.yaml')));
    });

    test("an app's own pin overrides the root's", () {
      writeYaml(root, 'flutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      expect(
        findFlutterPin(cwd: app, environment: {})!.value,
        equals('3.41.2'),
      );
    });

    test('the environment overrides shorebird.yaml, the flag both', () {
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      final environment = {flutterVersionEnvVar: '3.38.1'};
      final fromEnvironment = findFlutterPin(
        cwd: app,
        environment: environment,
      )!;
      expect(fromEnvironment.value, equals('3.38.1'));
      expect(fromEnvironment.source, equals(FlutterPinSource.environment));
      final fromFlag = findFlutterPin(
        cwd: app,
        environment: environment,
        flag: '3.35.0',
      )!;
      expect(fromFlag.value, equals('3.35.0'));
      expect(fromFlag.source, equals(FlutterPinSource.flag));
    });
  });

  group('findFvmPin', () {
    late Directory root;

    setUp(() => root = Directory.systemTemp.createTempSync());
    tearDown(() => root.deleteSync(recursive: true));

    test('reads .fvmrc walking up', () {
      File(
        p.join(root.path, '.fvmrc'),
      ).writeAsStringSync('{"flutter": "3.38.5"}');
      final nested = Directory(p.join(root.path, 'lib'))..createSync();
      expect(findFvmPin(cwd: nested)!.value, equals('3.38.5'));
    });

    test('reads the legacy .fvm/fvm_config.json', () {
      File(p.join(root.path, '.fvm', 'fvm_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"flutterSdkVersion": "stable"}');
      expect(findFvmPin(cwd: root)!.value, equals('stable'));
    });

    test('is null for an unreadable file or none', () {
      expect(findFvmPin(cwd: root), isNull);
      File(p.join(root.path, '.fvmrc')).writeAsStringSync('not json');
      expect(findFvmPin(cwd: root), isNull);
    });
  });
}

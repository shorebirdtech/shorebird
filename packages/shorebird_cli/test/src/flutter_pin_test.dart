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

    test('says where it came from', () {
      expect(pin('3.38').sourceDescription, 'from --flutter-version');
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
      expect(findFlutterPin(cwd: app), isNull);
    });

    test('reads a workspace root pin from below it', () {
      writeYaml(root, 'flutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\n');
      final pin = findFlutterPin(cwd: app)!;
      expect(pin.value, equals('3.38'));
      expect(pin.source, equals(FlutterPinSource.shorebirdYaml));
      expect(pin.file!.path, equals(p.join(root.path, 'shorebird.yaml')));
    });

    test("an app's own pin overrides the root's", () {
      writeYaml(root, 'flutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      expect(
        findFlutterPin(cwd: app)!.value,
        equals('3.41.2'),
      );
    });

    test('the flag overrides shorebird.yaml', () {
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      final pin = findFlutterPin(cwd: app, flag: '3.35.0')!;
      expect(pin.value, equals('3.35.0'));
      expect(pin.source, equals(FlutterPinSource.flag));
    });
  });
}

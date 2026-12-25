// cspell:words FEFF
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

    test('reads CRLF line endings', () {
      expect(
        readFlutterVersionFromShorebirdYaml(
          'app_id: x\r\n'
          'flutter_version: 3.38 # pinned\r\n'
          'auto_update: true\r\n',
        ),
        equals('3.38'),
      );
    });

    test('ignores a leading byte order mark', () {
      expect(
        readFlutterVersionFromShorebirdYaml(
          '\uFEFF'
          'flutter_version: 3.38\n',
        ),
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
    FlutterPin pin(String value) => FlutterPin.flag(value);

    test('accepts versions, prefixes, suffixed versions and commits', () {
      for (final value in [
        '3.38',
        '3.38.7',
        '3.44-lts',
        '3.44.9-lts.1',
        '3.47.9-sb.1',
        'b9b2390',
        'b9b23902966504a9778f4c07e3a3487fa84dcb2a',
      ]) {
        expect(pin(value).formatError, isNull, reason: value);
      }
    });

    test('refuses ranges, x and channels', () {
      for (final value in [
        '3.38.x',
        '^3.38.0',
        '>=3.38.0',
        'stable',
        '3',
        'lts',
        '3.44-lts.1',
        '3.44-beta',
      ]) {
        expect(pin(value).formatError, isNotNull, reason: value);
      }
    });

    test('isPrefix is true only for major.minor and an LTS line', () {
      expect(pin('3.38').isPrefix, isTrue);
      expect(pin('3.44-lts').isPrefix, isTrue);
      expect(pin('3.38.7').isPrefix, isFalse);
      expect(pin('3.44.9-lts.1').isPrefix, isFalse);
    });

    group('newestIn', () {
      const versions = [
        '3.4.9',
        '3.44.8',
        '3.44.9-lts.1',
        '3.44.9-lts.2',
        '3.44.9',
        '3.47.9-lts.1',
        '3.47.10-lts.1',
      ];

      test('is the newest stock version for major.minor', () {
        expect(pin('3.44').newestIn(versions), equals('3.44.9'));
      });

      test('is the newest LTS build for an LTS line', () {
        expect(pin('3.44-lts').newestIn(versions), equals('3.44.9-lts.2'));
        expect(pin('3.47-lts').newestIn(versions), equals('3.47.10-lts.1'));
      });

      test('never crosses between stock and LTS', () {
        expect(pin('3.47').newestIn(versions), isNull);
        expect(pin('3.4-lts').newestIn(versions), isNull);
      });
    });

    test('lineDescription names the line', () {
      expect(pin('3.44').lineDescription, equals('3.44.x'));
      expect(pin('3.44-lts').lineDescription, equals('3.44-lts'));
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

    test('is null when there is no shorebird.yaml', () {
      expect(findFlutterPin(cwd: app), isNull);
    });

    test("reads the app's own pin", () {
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      final pin = findFlutterPin(cwd: app);
      expect(pin?.value, equals('3.41.2'));
      expect(pin?.source, equals(FlutterPinSource.shorebirdYaml));
      expect(pin?.file?.path, equals(p.join(app.path, 'shorebird.yaml')));
    });

    test('reads the nearest shorebird.yaml above cwd', () {
      writeYaml(app, 'app_id: x\nflutter_version: 3.38\n');
      final lib = Directory(p.join(app.path, 'lib'))..createSync();
      expect(findFlutterPin(cwd: lib)?.value, equals('3.38'));
    });

    test("a nested app under a pinned parent isn't pinned", () {
      writeYaml(root, 'app_id: y\nflutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\n');
      expect(findFlutterPin(cwd: app), isNull);
    });

    test("a nested app's own pin is used, not its parent's", () {
      writeYaml(root, 'app_id: y\nflutter_version: 3.38\n');
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      expect(findFlutterPin(cwd: app)?.value, equals('3.41.2'));
    });

    group('when flutter_version is set in a form the line read misses', () {
      for (final (name, text) in [
        ('a space before the colon', 'flutter_version : 3.38\n'),
        ('the value on the next line', 'flutter_version:\n  3.38\n'),
        ('a flow mapping', '{app_id: x, flutter_version: 3.38}\n'),
      ]) {
        test('throws for $name', () {
          writeYaml(app, text);
          expect(
            () => findFlutterPin(cwd: app),
            throwsA(
              isA<FlutterPinFormatException>().having(
                (e) => e.message,
                'message',
                contains(
                  'Write it as a top-level line, such as '
                  '`flutter_version: 3.38`.',
                ),
              ),
            ),
          );
        });
      }
    });

    test('is null for an empty flutter_version', () {
      writeYaml(app, 'app_id: x\nflutter_version:\n');
      expect(findFlutterPin(cwd: app), isNull);
    });

    test("is null for a shorebird.yaml that isn't YAML", () {
      writeYaml(app, 'app_id: [\n');
      expect(findFlutterPin(cwd: app), isNull);
    });

    test('the flag overrides shorebird.yaml', () {
      writeYaml(app, 'app_id: x\nflutter_version: 3.41.2\n');
      final pin = findFlutterPin(cwd: app, flag: '3.35.0');
      expect(pin?.value, equals('3.35.0'));
      expect(pin?.source, equals(FlutterPinSource.flag));
    });
  });
}

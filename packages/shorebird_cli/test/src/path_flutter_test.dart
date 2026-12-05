@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/path_flutter.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  useTempWorkingDirectory();

  late Directory root;
  late String shorebirdBin;

  /// Creates an executable [name] in [directory] and returns its path.
  String executable(String directory, [String name = 'flutter']) {
    final file = File(p.join(directory, name))
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['+x', file.path]);
    return file.path;
  }

  /// Creates a Flutter SDK at [sdk] whose `version` file says [version]
  /// (none when null), and returns its bin directory.
  String flutterSdk(String sdk, {String? version = '3.38.5'}) {
    Directory(p.join(sdk, 'packages', 'flutter_tools')).createSync(
      recursive: true,
    );
    if (version != null) {
      File(p.join(sdk, 'version')).writeAsStringSync(version);
    }
    final bin = p.join(sdk, 'bin');
    executable(bin);
    return bin;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync();
    addTearDown(() => root.deleteSync(recursive: true));
    shorebirdBin = p.join(root.path, 'shorebird', 'bin');
    executable(shorebirdBin);
    File(
      p.join(shorebirdBin, 'internal', 'flutter_shim.sh'),
    ).createSync(recursive: true);
  });

  PathFlutter? find(List<String> path, {String? cwd}) => findPathFlutter(
    path: path.join(':'),
    shorebirdBin: shorebirdBin,
    cwd: cwd ?? root.path,
  );

  group('findPathFlutter', () {
    test('finds the first flutter on PATH and its version', () {
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      final later = flutterSdk(p.join(root.path, 'later'), version: '1.0.0');
      final found = find([bin, later])!;
      expect(found.executable, equals('$bin/flutter'));
      expect(found.version, equals('3.38.5'));
      expect(found.majorMinor, equals('3.38'));
      expect(found.afterShorebirdBin, isFalse);
    });

    test("skips Shorebird's own bin", () {
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      final found = find([shorebirdBin, bin])!;
      expect(found.executable, equals('$bin/flutter'));
      expect(found.afterShorebirdBin, isTrue);
    });

    test("is not after Shorebird's bin when that comes later", () {
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([bin, shorebirdBin])?.afterShorebirdBin, isFalse);
    });

    test("is after Shorebird's bin even when it holds no flutter", () {
      File(p.join(shorebirdBin, 'flutter')).deleteSync();
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([shorebirdBin, bin])?.afterShorebirdBin, isTrue);
    });

    test("skips Shorebird's own bin reached through a symlink", () {
      final link = Link(p.join(root.path, 'link'))..createSync(shorebirdBin);
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      final found = find([link.path, bin])!;
      expect(found.executable, equals('$bin/flutter'));
      expect(found.afterShorebirdBin, isTrue);
    });

    test("skips a symlink to Shorebird's flutter", () {
      final links = p.join(root.path, 'links');
      Directory(links).createSync();
      Link(
        p.join(links, 'flutter'),
      ).createSync(p.join(shorebirdBin, 'flutter'));
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      final found = find([links, bin])!;
      expect(found.executable, equals('$bin/flutter'));
      expect(found.afterShorebirdBin, isTrue);
    });

    test("is not after another Shorebird's bin", () {
      final other = p.join(root.path, 'other_shorebird', 'bin');
      executable(other);
      File(
        p.join(other, 'internal', 'flutter_shim.sh'),
      ).createSync(recursive: true);
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([other, bin])?.afterShorebirdBin, isFalse);
    });

    test("skips another Shorebird's bin", () {
      final other = p.join(root.path, 'other_shorebird', 'bin');
      executable(other);
      File(
        p.join(other, 'internal', 'flutter_shim.sh'),
      ).createSync(recursive: true);
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([other, bin])?.executable, equals('$bin/flutter'));
    });

    test('skips a flutter that is not executable', () {
      final notExecutable = p.join(root.path, 'plain');
      File(p.join(notExecutable, 'flutter')).createSync(recursive: true);
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([notExecutable, bin])?.executable, equals('$bin/flutter'));
    });

    test('reads an empty PATH entry as the working directory', () {
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find(['', shorebirdBin], cwd: bin)?.executable, './flutter');
      expect(find([shorebirdBin, ''], cwd: bin)?.executable, './flutter');
    });

    test('finds the SDK of a flutter linked from a shared bin', () {
      final bin = flutterSdk(p.join(root.path, 'sdk'));
      final shared = p.join(root.path, 'homebrew', 'bin');
      Directory(shared).createSync(recursive: true);
      Link(p.join(shared, 'flutter')).createSync(p.join(bin, 'flutter'));
      final found = find([shared])!;
      expect(found.executable, equals('$shared/flutter'));
      expect(found.version, equals('3.38.5'));
    });

    test('is null with no other flutter', () {
      expect(find([shorebirdBin]), isNull);
      expect(find([]), isNull);
    });

    test('is null when the first other flutter is not in an SDK', () {
      final wrapper = p.join(root.path, 'wrapper');
      executable(wrapper);
      final bin = flutterSdk(p.join(root.path, 'flutter'));
      expect(find([wrapper, bin]), isNull);
    });

    test("is null when the SDK's version can't be read", () {
      final bin = flutterSdk(p.join(root.path, 'flutter'), version: null);
      expect(find([bin]), isNull);
    });
  });

  group('readFlutterSdkVersion', () {
    late String sdk;

    setUp(() {
      sdk = p.join(root.path, 'sdk');
      Directory(p.join(sdk, 'bin', 'cache')).createSync(recursive: true);
    });

    File json() => File(p.join(sdk, 'bin', 'cache', 'flutter.version.json'));

    test('reads the first line of the version file', () {
      File(p.join(sdk, 'version')).writeAsStringSync('3.38.5\nmore\n');
      expect(readFlutterSdkVersion(sdk), equals('3.38.5'));
    });

    test('is null for an empty version file', () {
      File(p.join(sdk, 'version')).writeAsStringSync('');
      expect(readFlutterSdkVersion(sdk), isNull);
    });

    test('reads frameworkVersion from flutter.version.json', () {
      json().writeAsStringSync('{"frameworkVersion": "3.50.0"}');
      expect(readFlutterSdkVersion(sdk), equals('3.50.0'));
    });

    test('is null when flutter.version.json is not JSON or has no '
        'version', () {
      json().writeAsStringSync('{');
      expect(readFlutterSdkVersion(sdk), isNull);
      json().writeAsStringSync('{"frameworkVersion": ""}');
      expect(readFlutterSdkVersion(sdk), isNull);
    });

    test('is null with neither file', () {
      expect(readFlutterSdkVersion(sdk), isNull);
    });

    test('is null when the version file is not UTF-8', () {
      File(p.join(sdk, 'version')).writeAsBytesSync([0xff, 0xfe, 0xff]);
      expect(readFlutterSdkVersion(sdk), isNull);
    });
  });

  group('PathFlutter.majorMinor', () {
    PathFlutter withVersion(String version) => PathFlutter(
      executable: 'flutter',
      version: version,
      afterShorebirdBin: false,
    );

    test("is a release's major.minor", () {
      expect(withVersion('3.38.5').majorMinor, equals('3.38'));
    });

    test('is null for a pre-release, a placeholder or no version', () {
      expect(withVersion('3.50.0-1.0.pre-289').majorMinor, isNull);
      expect(withVersion('0.0.0-unknown').majorMinor, isNull);
      expect(withVersion('unknown').majorMinor, isNull);
    });
  });
}

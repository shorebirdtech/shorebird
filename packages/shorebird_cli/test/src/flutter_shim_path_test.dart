@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/path_flutter.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// `shorebird release` warns about the `flutter` the shims in bin/ would pass
/// through to (bin/internal/flutter_shim.sh) and the version they would name:
/// the CLI's search (path_flutter.dart) must find the same one.
void main() {
  useTempWorkingDirectory();

  final shim = packagePath('../../bin/internal/flutter_shim.sh');

  // What the shim's search needs besides PATH's own entries (readlink).
  const systemPath = '/usr/bin:/bin';

  late Directory root;
  late String shorebirdBin;

  /// Creates an executable `flutter` in [directory].
  void flutterIn(String directory) {
    final file = File(p.join(directory, 'flutter'))
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['+x', file.path]);
  }

  setUp(() {
    root = Directory(
      Directory.systemTemp.createTempSync().resolveSymbolicLinksSync(),
    );
    addTearDown(() => root.deleteSync(recursive: true));
    shorebirdBin = p.join(root.path, 'shorebird', 'bin');
    flutterIn(shorebirdBin);
    File(
      p.join(shorebirdBin, 'internal', 'flutter_shim.sh'),
    ).createSync(recursive: true);
  });

  /// Expects the shim and the CLI to find the same `flutter` on [entries]
  /// (then [systemPath]) from [cwd], and returns it.
  String? expectAgreement(List<String> entries, {String? cwd}) {
    final path = [...entries, systemPath].join(':');
    final directory = cwd ?? root.path;
    final cli = findOtherFlutter(
      path: path,
      shorebirdBin: shorebirdBin,
      cwd: directory,
    );
    final result = Process.runSync(
      '/bin/sh',
      [
        '-c',
        r'. "$1" && shim_bin_dir=$2 && shim_find_other flutter',
        'sh',
        shim,
        shorebirdBin,
      ],
      workingDirectory: directory,
      environment: {'PATH': path},
      includeParentEnvironment: false,
    );
    final fromShim = result.exitCode == 0
        ? (result.stdout as String).trimRight()
        : null;
    expect(cli, equals(fromShim));
    return cli;
  }

  test('both skip their own bin', () {
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    expect(expectAgreement([shorebirdBin, other]), equals('$other/flutter'));
  });

  test('both skip their own bin through a symlink and a duplicate', () {
    final link = Link(p.join(root.path, 'link'))..createSync(shorebirdBin);
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    expect(
      expectAgreement([link.path, shorebirdBin, other]),
      equals('$other/flutter'),
    );
  });

  test("both skip a link to the shim and another Shorebird's bin", () {
    final links = p.join(root.path, 'links');
    Directory(links).createSync();
    Link(p.join(links, 'flutter')).createSync(p.join(shorebirdBin, 'flutter'));
    final another = p.join(root.path, 'another', 'bin');
    flutterIn(another);
    File(
      p.join(another, 'internal', 'flutter_shim.sh'),
    ).createSync(recursive: true);
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    expect(
      expectAgreement([links, another, other]),
      equals('$other/flutter'),
    );
  });

  test('both skip a flutter that is not executable or not a file', () {
    final plain = p.join(root.path, 'plain');
    File(p.join(plain, 'flutter')).createSync(recursive: true);
    final directory = p.join(root.path, 'directory');
    Directory(p.join(directory, 'flutter')).createSync(recursive: true);
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    expect(
      expectAgreement([plain, directory, other]),
      equals('$other/flutter'),
    );
  });

  test('both read empty and relative entries against the working '
      'directory', () {
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    expect(expectAgreement(['', shorebirdBin], cwd: other), './flutter');
    expect(
      expectAgreement(['other/bin'], cwd: root.path),
      equals('other/bin/flutter'),
    );
  });

  test('both find a link from a shared directory', () {
    final other = p.join(root.path, 'other', 'bin');
    flutterIn(other);
    final shared = p.join(root.path, 'shared');
    Directory(shared).createSync();
    Link(p.join(shared, 'flutter')).createSync(p.join(other, 'flutter'));
    expect(expectAgreement([shared]), equals('$shared/flutter'));
  });

  test('both find none past their own bin', () {
    expect(expectAgreement([shorebirdBin]), isNull);
  });

  group('the SDK root', () {
    /// Expects the shim and the CLI to agree on whether [executable] (from
    /// [root]) is in a Flutter SDK, and on its root, and returns it.
    String? expectSameRoot(String executable) {
      final result = Process.runSync(
        '/bin/sh',
        [
          '-c',
          r'. "$1" && shim_sdk_root "$2"',
          'sh',
          shim,
          executable,
        ],
        workingDirectory: root.path,
        environment: {'PATH': systemPath},
        includeParentEnvironment: false,
      );
      final fromShim = result.exitCode == 0
          ? (result.stdout as String).trimRight()
          : null;
      final cli = flutterSdkRoot(executable, cwd: root.path);
      expect(cli, equals(fromShim));
      return cli;
    }

    /// Creates a Flutter SDK at [sdk] and returns its bin directory.
    String flutterSdk(String sdk) {
      Directory(
        p.join(sdk, 'packages', 'flutter_tools'),
      ).createSync(recursive: true);
      final bin = p.join(sdk, 'bin');
      flutterIn(bin);
      return bin;
    }

    test("both find a Flutter SDK's root", () {
      final sdk = p.join(root.path, 'sdk');
      final bin = flutterSdk(sdk);
      expect(expectSameRoot('$bin/flutter'), equals(sdk));
      expect(expectSameRoot('sdk/bin/flutter'), equals(sdk));
    });

    test('both follow a link from a shared directory', () {
      final sdk = p.join(root.path, 'sdk');
      final bin = flutterSdk(sdk);
      final shared = p.join(root.path, 'shared');
      Directory(shared).createSync();
      Link(p.join(shared, 'flutter')).createSync(p.join(bin, 'flutter'));
      expect(expectSameRoot('$shared/flutter'), equals(sdk));
    });

    test('both follow a relative link', () {
      final sdk = p.join(root.path, 'sdk');
      flutterSdk(sdk);
      final shared = p.join(root.path, 'shared');
      Directory(shared).createSync();
      Link(p.join(shared, 'flutter')).createSync('../sdk/bin/flutter');
      expect(expectSameRoot('$shared/flutter'), equals(sdk));
    });

    test('both reject a wrapper script and a standalone Dart SDK', () {
      final wrapper = p.join(root.path, 'wrapper');
      flutterIn(wrapper);
      expect(expectSameRoot('$wrapper/flutter'), isNull);
      final dartSdk = p.join(root.path, 'dart-sdk', 'bin');
      flutterIn(dartSdk);
      Directory(p.join(root.path, 'dart-sdk', 'lib')).createSync();
      expect(expectSameRoot('$dartSdk/flutter'), isNull);
    });
  });

  group('the SDK version', () {
    late String sdk;

    setUp(() {
      sdk = p.join(root.path, 'sdk');
      Directory(p.join(sdk, 'bin', 'cache')).createSync(recursive: true);
    });

    /// Expects the shim and the CLI to read the same version (an empty one
    /// is none), and returns it.
    String? expectSameVersion() {
      final result = Process.runSync('/bin/sh', [
        '-c',
        r'. "$1" && shim_sdk_version "$2"',
        'sh',
        shim,
        sdk,
      ]);
      final fromShim = (result.stdout as String).trimRight();
      final cli = readFlutterSdkVersion(sdk);
      expect(cli, equals(fromShim.isEmpty ? null : fromShim));
      return cli;
    }

    void writeJson(String json) => File(
      p.join(sdk, 'bin', 'cache', 'flutter.version.json'),
    ).writeAsStringSync(json);

    test('both read the version file', () {
      File(p.join(sdk, 'version')).writeAsStringSync('3.38.5\n');
      expect(expectSameVersion(), equals('3.38.5'));
    });

    test('both read flutter.version.json as Flutter writes it', () {
      writeJson(
        '{\n  "frameworkVersion": "3.50.0",\n  "channel": "stable"\n}\n',
      );
      expect(expectSameVersion(), equals('3.50.0'));
    });

    test('both read flutter.version.json on one line', () {
      writeJson('{"channel":"stable","frameworkVersion":"3.50.0"}');
      expect(expectSameVersion(), equals('3.50.0'));
    });

    test('both read flutter.version.json with CRLF and the value on its own '
        'line', () {
      writeJson('{\r\n\t"frameworkVersion"\r\n  :\r\n  "3.50.0"\r\n}\r\n');
      expect(expectSameVersion(), equals('3.50.0'));
    });

    test('both take the last of two frameworkVersions', () {
      writeJson('{"frameworkVersion": "3.49.0", "frameworkVersion": "3.50.0"}');
      expect(expectSameVersion(), equals('3.50.0'));
    });

    test('both read none from flutter.version.json without one', () {
      writeJson('{"channel": "stable"}');
      expect(expectSameVersion(), isNull);
      writeJson('{"frameworkVersion": ""}');
      expect(expectSameVersion(), isNull);
    });
  });
}

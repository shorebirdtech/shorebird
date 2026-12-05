@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:shorebird_cli/src/flutter_pin.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// The bin/flutter and bin/dart shims read the pin in sh
/// (bin/internal/flutter_shim.sh) and then run `shorebird flutter path
/// --install`, which reads it again here: the two must agree, or the shim
/// would run the CLI for a pin the CLI doesn't see, or skip one it does.
void main() {
  useTempWorkingDirectory();

  final shim = packagePath('../../bin/internal/flutter_shim.sh');

  /// What the shim's lookup finds from [directory]: exit code 0 and the
  /// pin, 1 for none, or 2 when it leaves the answer to the CLI.
  (int, String?) shimPin(Directory directory) {
    final result = Process.runSync('sh', [
      '-c',
      r'. "$1" && shim_find_pin',
      'sh',
      shim,
    ], workingDirectory: directory.path);
    final stdout = result.stdout as String;
    if (result.exitCode != 0) {
      expect(stdout, isEmpty);
      return (result.exitCode, null);
    }
    expect(stdout, endsWith('\n'));
    return (0, stdout.substring(0, stdout.length - 1));
  }

  /// Expects the shim and the CLI to agree from [directory]: the same pin,
  /// or no pin, or (exit 2) the shim asking the CLI, which then fails or
  /// finds none. The shim never runs without a pin the CLI would find.
  void expectAgreement(Directory directory) {
    final (code, shimValue) = shimPin(directory);
    FlutterPin? pin;
    Object? error;
    try {
      pin = findFlutterPin(cwd: directory);
    } on FlutterPinFormatException catch (e) {
      error = e;
    }
    switch (code) {
      case 0:
        expect(pin?.value, equals(shimValue));
      case 1:
        expect(error, isNull);
        expect(pin, isNull);
      case 2:
        expect(pin, isNull);
      default:
        fail('the shim exited $code');
    }
  }

  Directory tempDirectory() {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    return directory;
  }

  const texts = {
    'a number YAML would misread': 'flutter_version: 3.40\n',
    'after other keys': 'app_id: x\nflutter_version: 3.38.7\n',
    'double quotes and a comment': 'flutter_version: "3.38.7" # pinned\n',
    'single quotes': "flutter_version: '3.38'\n",
    'a comment with no space': 'flutter_version: 3.38#pinned\n',
    'tabs': 'flutter_version:\t3.38\t\n',
    'a commit': 'flutter_version: 611a4066f1\n',
    'a suffixed version': 'flutter_version: 3.47.9-sb.1\n',
    'CRLF line endings': 'app_id: x\r\nflutter_version: 3.38\r\n',
    'a byte order mark': '﻿flutter_version: 3.38\n',
    'no trailing newline': 'flutter_version: 3.38',
    'empty quotes': 'flutter_version: ""\n',
    'quotes holding a #': 'flutter_version: "3.38#x"\n',
    'a value with a space': 'flutter_version: 3.38 x\n',
    'a value with a space, then a valid line':
        'flutter_version: 3.38 x\nflutter_version: 3.39\n',
    'two lines': 'flutter_version: 3.38\nflutter_version: 3.39\n',
    'no value': 'flutter_version:\n',
    'only a comment': 'flutter_version: # TODO\n',
    'no value, then another key': 'flutter_version:\napp_id: x\n',
    'no value, with CRLF line endings': 'flutter_version:\r\napp_id: x\r\n',
    'no value after a space before the colon': 'flutter_version :\n',
    'CR line endings': 'app_id: x\rflutter_version: 3.38\r',
    'the value on the next line': 'flutter_version:\n  3.38\n',
    'the value after a comment line': 'flutter_version:\n# x\n\n  3.38\n',
    'a list on the next line': 'flutter_version:\n- 3.38\n',
    'a space before the colon': 'flutter_version : 3.38\n',
    'a quoted key': '"flutter_version": 3.38\n',
    'an indented key': 'flavors:\n  flutter_version: 3.38\n',
    'a commented-out key': '# flutter_version: 3.38\n',
    'no key': 'app_id: x\n',
    'an unclosed quote': 'flutter_version: "3.38\n',
  };

  // What the shim does with these, beyond agreeing with the CLI: no value
  // is no pin, in pure sh, and a value on a later line is the CLI's.
  const shimCodes = {
    'no value': 1,
    'only a comment': 1,
    'no value, then another key': 1,
    'no value, with CRLF line endings': 1,
    'no value after a space before the colon': 1,
    'CR line endings': 0,
    'the value on the next line': 2,
    'the value after a comment line': 2,
    'a list on the next line': 2,
  };

  for (final MapEntry(key: name, value: text) in texts.entries) {
    test('the shim reads $name as the CLI does', () {
      final directory = tempDirectory();
      File(p.join(directory.path, 'shorebird.yaml')).writeAsStringSync(text);
      expectAgreement(directory);
      if (shimCodes[name] case final code?) {
        expect(shimPin(directory).$1, equals(code));
      }
    });
  }

  test('the shim stops at the nearest shorebird.yaml, as the CLI does', () {
    final root = tempDirectory();
    File(
      p.join(root.path, 'shorebird.yaml'),
    ).writeAsStringSync('flutter_version: 3.38\n');
    final app = Directory(p.join(root.path, 'app', 'lib'))
      ..createSync(recursive: true);
    expectAgreement(app);
    expect(shimPin(app), equals((0, '3.38')));
    File(
      p.join(root.path, 'app', 'shorebird.yaml'),
    ).writeAsStringSync('app_id: x\n');
    expectAgreement(app);
    expect(shimPin(app), equals((1, null)));
  });
}

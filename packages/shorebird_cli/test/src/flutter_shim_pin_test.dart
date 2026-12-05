@TestOn('linux || mac-os')
library;

import 'dart:io';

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

  /// What the shim's lookup prints from a directory holding a shorebird.yaml
  /// of [text]: the pin, or null when it finds none.
  String? shimPin(String text) {
    final directory = Directory.systemTemp.createTempSync();
    addTearDown(() => directory.deleteSync(recursive: true));
    File('${directory.path}/shorebird.yaml').writeAsStringSync(text);
    final result = Process.runSync('sh', [
      '-c',
      r'. "$1" && shim_find_pin',
      'sh',
      shim,
    ], workingDirectory: directory.path);
    if (result.exitCode != 0) return null;
    final stdout = result.stdout as String;
    expect(stdout, endsWith('\n'));
    return stdout.substring(0, stdout.length - 1);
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
    'no trailing newline': 'flutter_version: 3.38',
    'empty quotes': 'flutter_version: ""\n',
    'quotes holding a #': 'flutter_version: "3.38#x"\n',
    'a value with a space': 'flutter_version: 3.38 x\n',
    'a value with a space, then a valid line':
        'flutter_version: 3.38 x\nflutter_version: 3.39\n',
    'two lines': 'flutter_version: 3.38\nflutter_version: 3.39\n',
    'no value': 'flutter_version:\n',
    'an indented key': 'flavors:\n  flutter_version: 3.38\n',
    'a commented-out key': '# flutter_version: 3.38\n',
    'no key': 'app_id: x\n',
    'an unclosed quote': 'flutter_version: "3.38\n',
  };

  for (final MapEntry(key: name, value: text) in texts.entries) {
    test('the shim reads $name as the CLI does', () {
      expect(shimPin(text), equals(readFlutterVersionFromShorebirdYaml(text)));
    });
  }
}

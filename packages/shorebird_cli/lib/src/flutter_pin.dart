// cspell:words FEFF
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:shorebird_cli/src/flutter_version_constraints.dart';
import 'package:yaml/yaml.dart';

/// The checked-in shorebird.yaml key that pins a project's Flutter.
const flutterVersionKey = 'flutter_version';

/// Where a [FlutterPin] came from.
enum FlutterPinSource {
  /// `--flutter-version` on the command line.
  flag,

  /// `flutter_version` in the nearest checked-in shorebird.yaml.
  shorebirdYaml,
}

/// A Flutter version a project or a flag asks for, before it is
/// resolved to a revision.
class FlutterPin {
  /// Creates a [FlutterPin] for [value] from `--flutter-version`.
  const FlutterPin.flag(this.value)
    : source = FlutterPinSource.flag,
      file = null,
      origin = '--flutter-version';

  /// Creates a [FlutterPin] for [value] read from the shorebird.yaml [file].
  FlutterPin.shorebirdYaml(this.value, File this.file)
    : source = FlutterPinSource.shorebirdYaml,
      origin = _displayPath(file);

  /// What was written: `3.38`, `3.38.7`, `3.44-lts`, `3.47.9-sb.1` or a
  /// fork commit.
  final String value;

  /// Where [value] came from.
  final FlutterPinSource source;

  /// The shorebird.yaml [value] was read from, for
  /// [FlutterPinSource.shorebirdYaml].
  final File? file;

  /// What set the pin: `--flutter-version` or the shorebird.yaml's path.
  final String origin;

  /// Whether [value] names a line rather than one version: a `major.minor`
  /// prefix (`3.44`) or an `-lts` line (`3.44-lts`), which means the newest
  /// version of it Shorebird serves (see [newestIn]).
  bool get isPrefix => _prefixPattern.hasMatch(value) || isLtsLine;

  /// Whether [value] names an `-lts` line, such as `3.44-lts`.
  bool get isLtsLine => _ltsLinePattern.hasMatch(value);

  /// The newest of [versions], listed oldest first, on the line this pin
  /// names, or null when there is none. Only for a pin that [isPrefix].
  ///
  /// `3.44` never means an `-lts` build, and `3.44-lts` never means anything
  /// else.
  String? newestIn(List<String> versions) => versions.where((version) {
    final ltsLine = Version.parse(version).ltsLine;
    return isLtsLine
        ? ltsLine == value
        : ltsLine == null && version.startsWith('$value.');
  }).lastOrNull;

  /// The line this pin names, for messages: `3.44.x` or `3.44-lts`.
  String get lineDescription => isLtsLine ? value : '$value.x';

  /// Where the version came from, as the parenthesized part of
  /// `Using Flutter 3.47.7 (from shorebird.yaml)`.
  String get sourceDescription => 'from $origin';

  /// Why [value] is not a pin we accept, or null if it is.
  String? get formatError {
    if (isPrefix ||
        _versionPattern.hasMatch(value) ||
        _commitPattern.hasMatch(value)) {
      return null;
    }
    return '"$value" is not a Flutter version Shorebird can pin. Use a '
        'version (3.38.7), a major.minor prefix for the newest one we serve '
        '(3.38), or a Shorebird Flutter commit. Ranges, "x" and channels '
        "aren't supported.";
  }

  static final _prefixPattern = RegExp(r'^\d+\.\d+$');

  static final _ltsLinePattern = RegExp(r'^\d+\.\d+-lts$');

  // A full version, optionally with a suffix Shorebird serves by name
  // (3.47.9-sb.1).
  static final _versionPattern = RegExp(
    r'^\d+\.\d+\.\d+([-+][0-9A-Za-z.-]+)?$',
  );

  static final _commitPattern = RegExp(r'^[0-9a-fA-F]{7,40}$');

  static String _displayPath(File file) {
    final relative = p.relative(file.path);
    return relative.startsWith('..') ? file.path : relative;
  }

  @override
  String toString() => '$value ($sourceDescription)';
}

/// Thrown when a shorebird.yaml sets `flutter_version` in a form the
/// line-based read can't see.
class FlutterPinFormatException implements Exception {
  /// Creates a [FlutterPinFormatException] for [file].
  const FlutterPinFormatException(this.file);

  /// The shorebird.yaml whose `flutter_version` couldn't be read.
  final File file;

  /// What went wrong and how to write the pin.
  String get message =>
      "Couldn't read $flutterVersionKey in ${FlutterPin._displayPath(file)}. "
      'Write it as a top-level line, such as `$flutterVersionKey: 3.38`.';

  @override
  String toString() => message;
}

/// Matches a top-level `flutter_version:` line: the value may be quoted and
/// followed by a comment. Anything else (a space before the colon, the
/// value on the next line) doesn't match.
final _pinLinePattern = RegExp(
  r'''^flutter_version:[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#'"]+))[ \t]*(?:#.*)?$''',
  multiLine: true,
);

/// Reads `flutter_version` from the text of a checked-in shorebird.yaml.
///
/// The pin is read as the text written, never as YAML: `flutter_version:
/// 3.40` is the number 3.4 to a YAML parser. A leading UTF-8 byte order mark
/// is ignored. Returns null when there is no such line.
String? readFlutterVersionFromShorebirdYaml(String text) {
  final body = text.startsWith('\uFEFF') ? text.substring(1) : text;
  final match = _pinLinePattern.firstMatch(body);
  if (match == null) return null;
  return match.group(1) ?? match.group(2) ?? match.group(3);
}

/// The Flutter pin for a run started in [cwd], or null when nothing pins it
/// and the CLI's own Flutter is used.
///
/// [flag] (`--flutter-version`) wins. Otherwise the nearest shorebird.yaml,
/// walking up from [cwd], decides: its top-level `flutter_version` is the
/// pin, and if it has none, nothing pins. Files further up are never read.
///
/// Throws a [FlutterPinFormatException] when that shorebird.yaml sets
/// `flutter_version` in a form the line-based read doesn't see.
FlutterPin? findFlutterPin({required Directory cwd, String? flag}) {
  if (flag != null && flag.isNotEmpty) return FlutterPin.flag(flag);
  final file = _nearestShorebirdYaml(cwd);
  if (file == null) return null;
  final text = file.readAsStringSync();
  final value = readFlutterVersionFromShorebirdYaml(text);
  if (value != null) return FlutterPin.shorebirdYaml(value, file);
  if (_yamlSetsFlutterVersion(text)) throw FlutterPinFormatException(file);
  return null;
}

/// Whether [text], parsed as YAML, has a non-null top-level
/// `flutter_version`. False when it doesn't parse; config validation
/// reports that.
bool _yamlSetsFlutterVersion(String text) {
  final Object? yaml;
  try {
    yaml = loadYaml(text);
  } on YamlException {
    return false;
  }
  return yaml is Map && yaml[flutterVersionKey] != null;
}

File? _nearestShorebirdYaml(Directory start) {
  var directory = start.absolute;
  while (true) {
    final file = File(p.join(directory.path, 'shorebird.yaml'));
    if (file.existsSync()) return file;
    final parent = directory.parent;
    if (parent.path == directory.path) return null;
    directory = parent;
  }
}

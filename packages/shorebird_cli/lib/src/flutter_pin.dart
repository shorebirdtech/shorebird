import 'dart:io';

import 'package:path/path.dart' as p;

/// The checked-in shorebird.yaml key that pins a project's Flutter.
const flutterVersionKey = 'flutter_version';

/// Where a [FlutterPin] came from.
enum FlutterPinSource {
  /// `--flutter-version` on the command line.
  flag,

  /// `flutter_version` in the nearest checked-in shorebird.yaml that has it.
  shorebirdYaml,
}

/// A Flutter version a project or a flag asks for, before it is
/// resolved to a revision.
class FlutterPin {
  /// Creates a [FlutterPin] for [value], read from [source] ([file] when the
  /// source is a file).
  const FlutterPin({required this.value, required this.source, this.file});

  /// What was written: `3.38`, `3.38.7`, `3.47.9-sb.1` or a fork commit.
  final String value;

  /// Where [value] came from.
  final FlutterPinSource source;

  /// The shorebird.yaml [value] was read from, for
  /// [FlutterPinSource.shorebirdYaml].
  final File? file;

  /// Whether [value] is a `major.minor` prefix, which means the newest
  /// `major.minor.patch` Shorebird serves.
  bool get isPrefix => _prefixPattern.hasMatch(value);

  /// Where the version came from, as the parenthesized part of
  /// `Using Flutter 3.47.7 (from shorebird.yaml)`.
  String get sourceDescription => 'from $origin';

  /// What set the pin: `--flutter-version` or the shorebird.yaml's path.
  String get origin => switch (source) {
    FlutterPinSource.flag => '--flutter-version',
    FlutterPinSource.shorebirdYaml => _displayPath(file!),
  };

  /// Why [value] is not a pin we accept, or null if it is.
  String? get formatError {
    if (_prefixPattern.hasMatch(value) ||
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

/// Matches the top-level `flutter_version:` line, as the proxy scripts read
/// it: the value may be quoted and followed by a comment.
final _pinLinePattern = RegExp(
  r'''^flutter_version:[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#'"]+))[ \t]*(?:#.*)?$''',
  multiLine: true,
);

/// Reads `flutter_version` from the text of a checked-in shorebird.yaml.
///
/// The pin is read as the text written, never as YAML: `flutter_version:
/// 3.40` is the number 3.4 to a YAML parser. Returns null when there is no
/// such line.
String? readFlutterVersionFromShorebirdYaml(String text) {
  final match = _pinLinePattern.firstMatch(text);
  if (match == null) return null;
  return match.group(1) ?? match.group(2) ?? match.group(3);
}

/// The Flutter pin for a run started in [cwd], or null when nothing pins it
/// and the CLI's own Flutter is used.
///
/// [flag] (`--flutter-version`) wins, then the nearest shorebird.yaml with
/// a `flutter_version` line, walking up from [cwd].
FlutterPin? findFlutterPin({required Directory cwd, String? flag}) {
  if (flag != null && flag.isNotEmpty) {
    return FlutterPin(value: flag, source: FlutterPinSource.flag);
  }
  for (final directory in _selfAndAncestors(cwd)) {
    final file = File(p.join(directory.path, 'shorebird.yaml'));
    final String text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException {
      continue;
    }
    final value = readFlutterVersionFromShorebirdYaml(text);
    if (value != null) {
      return FlutterPin(
        value: value,
        source: FlutterPinSource.shorebirdYaml,
        file: file,
      );
    }
  }
  return null;
}

Iterable<Directory> _selfAndAncestors(Directory start) sync* {
  var directory = start.absolute;
  while (true) {
    yield directory;
    final parent = directory.parent;
    if (parent.path == directory.path) return;
    directory = parent;
  }
}

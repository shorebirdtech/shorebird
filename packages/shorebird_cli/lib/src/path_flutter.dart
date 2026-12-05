import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A Flutter SDK whose `flutter` comes first on PATH, other than
/// Shorebird's own.
class PathFlutter {
  /// Creates a [PathFlutter].
  const PathFlutter({
    required this.executable,
    required this.root,
    required this.version,
  });

  /// The `flutter` as found on PATH, symlinks not resolved.
  final String executable;

  /// The SDK's root directory, symlinks resolved.
  final String root;

  /// The version the SDK's files name.
  final String version;

  /// [version]'s `major.minor`, such as `3.38`, or null when it doesn't
  /// start with one.
  String? get majorMinor => _majorMinorPattern.firstMatch(version)?.group(0);

  static final _majorMinorPattern = RegExp(r'^\d+\.\d+');
}

/// The Flutter SDK of the first `flutter` on [path] (a POSIX PATH value)
/// that isn't a Shorebird shim, or null when there is none, it isn't a
/// Flutter SDK, or its version can't be read.
///
/// The `flutter` is found as the shims in [shorebirdBin]
/// (bin/internal/flutter_shim.sh) find the one they pass through to: see
/// [findOtherFlutter]. The version is read from the SDK's files, never by
/// running it.
PathFlutter? findPathFlutter({
  required String path,
  required String shorebirdBin,
  required String cwd,
}) {
  final executable = findOtherFlutter(
    path: path,
    shorebirdBin: shorebirdBin,
    cwd: cwd,
  );
  if (executable == null) return null;
  final root = _physicalDirectory(
    p.join(p.dirname(_resolveFile(p.join(cwd, executable))), '..'),
  );
  // A wrapper script rather than an SDK's bin/flutter.
  if (root == null ||
      !Directory(p.join(root, 'packages', 'flutter_tools')).existsSync()) {
    return null;
  }
  final version = readFlutterSdkVersion(root);
  if (version == null) return null;
  return PathFlutter(executable: executable, root: root, version: version);
}

/// The first executable `flutter` on [path] that isn't in [shorebirdBin]
/// nor any other Shorebird's bin (a directory holding
/// internal/flutter_shim.sh), as found on PATH, or null when there is none.
///
/// Directories are compared with symlinks resolved, both the PATH entry and
/// the `flutter` itself, so a link to a shim is skipped too. An empty PATH
/// entry is [cwd], as it is to the shell. Matches `shim_find_other` in
/// bin/internal/flutter_shim.sh.
String? findOtherFlutter({
  required String path,
  required String shorebirdBin,
  required String cwd,
}) {
  final ownBin = _physicalDirectory(shorebirdBin);
  for (final entry in path.split(':')) {
    // Built as the shim builds it, so the two print the same path.
    final candidate = '${entry.isEmpty ? '.' : entry}/flutter';
    final absolute = p.join(cwd, candidate);
    final stat = FileStat.statSync(absolute);
    // Any execute bit: the shell's `-x` asks about this user, which is near
    // enough for an SDK someone installed.
    if (stat.type != FileSystemEntityType.file || stat.mode & 0x49 == 0) {
      continue;
    }
    final directory = _physicalDirectory(p.dirname(_resolveFile(absolute)));
    if (directory == null || directory == ownBin) continue;
    if (File(p.join(directory, 'internal', 'flutter_shim.sh')).existsSync()) {
      continue;
    }
    return candidate;
  }
  return null;
}

/// The version of the Flutter SDK at [root], from its `version` file, else
/// `frameworkVersion` in bin/cache/flutter.version.json (newer Flutters
/// write only that). Null when neither names one.
String? readFlutterSdkVersion(String root) {
  try {
    final versionFile = File(p.join(root, 'version'));
    if (versionFile.existsSync()) {
      final lines = versionFile.readAsLinesSync();
      final version = lines.isEmpty ? '' : lines.first.trim();
      return version.isEmpty ? null : version;
    }
    final jsonFile = File(
      p.join(root, 'bin', 'cache', 'flutter.version.json'),
    );
    if (!jsonFile.existsSync()) return null;
    final json = jsonDecode(jsonFile.readAsStringSync());
    if (json case {
      'frameworkVersion': final String version,
    } when version.isNotEmpty) {
      return version;
    }
    return null;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// [path] with every symlink resolved, or [path] itself when that fails.
String _resolveFile(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return path;
  }
}

String? _physicalDirectory(String path) {
  try {
    return Directory(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
}

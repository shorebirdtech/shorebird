import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A Flutter SDK whose `flutter` comes first on PATH, other than
/// Shorebird's own.
class PathFlutter {
  /// Creates a [PathFlutter].
  const PathFlutter({
    required this.executable,
    required this.version,
    required this.afterShorebirdBin,
  });

  /// The `flutter` as found on PATH, symlinks not resolved.
  final String executable;

  /// The version the SDK's files name.
  final String version;

  /// Whether Shorebird's bin comes before [executable] on PATH, so that
  /// `flutter` runs Shorebird's rather than this one.
  final bool afterShorebirdBin;

  /// [version]'s `major.minor`, such as `3.38`, when [version] is a release
  /// (`X.Y.Z`), else null: an untagged clone's `0.0.0-unknown` or a
  /// pre-release's `3.50.0-1.0.pre` names no `major.minor` worth pinning.
  String? get majorMinor => _releasePattern.firstMatch(version)?.group(1);

  static final _releasePattern = RegExp(r'^(\d+\.\d+)\.\d+$');
}

/// The Flutter SDK of the first `flutter` on [path] (a POSIX PATH value)
/// that isn't Shorebird's, as [findOtherFlutter] finds it, or null when
/// there is none, it isn't in a Flutter SDK (a wrapper script), or the SDK's
/// version can't be read. The version is read from the SDK's files, never by
/// running it.
PathFlutter? findPathFlutter({
  required String path,
  required String shorebirdBin,
  required String cwd,
}) {
  final found = _searchPath(path: path, shorebirdBin: shorebirdBin, cwd: cwd);
  if (found == null) return null;
  final (executable, :afterShorebirdBin) = found;
  final root = flutterSdkRoot(executable, cwd: cwd);
  if (root == null) return null;
  final version = readFlutterSdkVersion(root);
  if (version == null) return null;
  return PathFlutter(
    executable: executable,
    version: version,
    afterShorebirdBin: afterShorebirdBin,
  );
}

/// The root of the Flutter SDK whose bin/ holds [executable] (relative to
/// [cwd]), symlinks resolved, or null when it isn't in a Flutter SDK: a
/// standalone Dart SDK or a wrapper script. Matches `shim_sdk_root` in
/// bin/internal/flutter_shim.sh.
String? flutterSdkRoot(String executable, {required String cwd}) {
  final root = _physicalDirectory(
    p.join(p.dirname(_resolveFile(p.join(cwd, executable))), '..'),
  );
  if (root == null ||
      !Directory(p.join(root, 'packages', 'flutter_tools')).existsSync()) {
    return null;
  }
  return root;
}

/// The first executable `flutter` on [path] that isn't in [shorebirdBin]
/// nor any other Shorebird's bin (a directory holding
/// internal/flutter_shim.sh), as found on PATH, or null when there is none.
/// This is the `flutter` Shorebird's own `flutter` passes through to when
/// the project pins no Flutter.
///
/// Directories are compared with symlinks resolved, both the PATH entry and
/// the `flutter` itself, so a link to Shorebird's `flutter` is skipped too.
/// An empty PATH entry is [cwd], as it is to the shell. Matches
/// `shim_find_other` in bin/internal/flutter_shim.sh.
String? findOtherFlutter({
  required String path,
  required String shorebirdBin,
  required String cwd,
}) => _searchPath(path: path, shorebirdBin: shorebirdBin, cwd: cwd)?.$1;

/// [findOtherFlutter]'s `flutter`, and whether [shorebirdBin] came before
/// it: as a PATH entry, or as the directory of a `flutter` linked to.
(String, {bool afterShorebirdBin})? _searchPath({
  required String path,
  required String shorebirdBin,
  required String cwd,
}) {
  final ownBin = _physicalDirectory(shorebirdBin);
  var afterShorebirdBin = false;
  for (final entry in path.split(':')) {
    // Built as the shell builds it, so the two print the same path.
    final directory = entry.isEmpty ? '.' : entry;
    if (!afterShorebirdBin &&
        ownBin != null &&
        _physicalDirectory(p.join(cwd, directory)) == ownBin) {
      afterShorebirdBin = true;
    }
    final candidate = '$directory/flutter';
    final absolute = p.join(cwd, candidate);
    final stat = FileStat.statSync(absolute);
    // Any execute bit: the shell's `-x` asks about this user, which is near
    // enough for an SDK someone installed.
    if (stat.type != FileSystemEntityType.file || stat.mode & 0x49 == 0) {
      continue;
    }
    final target = _physicalDirectory(p.dirname(_resolveFile(absolute)));
    if (target == null) continue;
    if (target == ownBin) {
      afterShorebirdBin = true;
      continue;
    }
    if (File(p.join(target, 'internal', 'flutter_shim.sh')).existsSync()) {
      continue;
    }
    return (candidate, afterShorebirdBin: afterShorebirdBin);
  }
  return null;
}

/// The version of the Flutter SDK at [root], from its `version` file, else
/// `frameworkVersion` in bin/cache/flutter.version.json (newer Flutters
/// write only that). Null when neither names one. Matches
/// `shim_sdk_version` in bin/internal/flutter_shim.sh.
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

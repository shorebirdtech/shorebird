/// The pin cache: the revision each `flutter_version` pin last resolved to,
/// so the `flutter` and `dart` shims in bin/ run that Flutter without
/// starting the CLI. bin/internal/flutter_shim.sh reads it and decides how
/// long an entry is trusted.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/cache_pruning.dart';
import 'package:shorebird_cli/src/flutter_pin.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';

/// Records that [pin] resolved to [revision], in
/// [ShorebirdEnv.flutterPinsDirectory].
///
/// Only a pin in a form Shorebird accepts is recorded, so its value is safe
/// as a file name. The entry is written to a temporary file and renamed over
/// the old one, so a shim reading it sees one revision or the other, never
/// part of one. The temporary file's name starts with a dot, which the shim
/// never reads.
///
/// Best effort: a failed write (a read-only install) costs the next shim a
/// CLI start, and never fails the command.
void writeFlutterPinCacheEntry({
  required FlutterPin pin,
  required String revision,
}) {
  if (pin.formatError != null) return;
  final directory = shorebirdEnv.flutterPinsDirectory;
  final entry = File(p.join(directory.path, pin.value));
  final temporary = File(p.join(directory.path, '.${pin.value}.$pid.tmp'));
  try {
    directory.createSync(recursive: true);
    temporary
      ..writeAsStringSync('$revision\n')
      ..renameSync(entry.path);
  } on FileSystemException catch (error) {
    logger.detail(
      'Failed to record Flutter ${pin.value} in the pin cache: '
      '$error',
    );
    if (temporary.existsSync()) deleteIgnoringErrors(temporary);
  }
}

/// Forgets every pin cache entry, so each shim asks the CLI again: the
/// Flutter refs just changed, and a version pin may now resolve to a newer
/// revision.
void clearFlutterPinCache() {
  final directory = shorebirdEnv.flutterPinsDirectory;
  if (directory.existsSync()) deleteIgnoringErrors(directory);
}

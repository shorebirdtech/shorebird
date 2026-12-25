import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/shorebird_env.dart';

/// A SHA-256 checksum pinned in the Flutter checkout for one download.
typedef PinnedChecksum = ({String sha256, String path, File source});

/// The file in a Flutter checkout listing the SHA-256 of every object its
/// engine build published, in `sha256sum` format: one
/// `<hex>  <path relative to the download URL>` line per object.
///
/// Flutter versions released before it existed don't have one.
File pinnedChecksumsFile(Directory flutterDirectory) => File(
  p.join(
    flutterDirectory.path,
    'bin',
    'internal',
    'shorebird_engine.sha256sums',
  ),
);

final _sha256sumLine = RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$');

/// [url] relative to [ShorebirdEnv.downloadUrl], or null when another host
/// serves it (such as bundletool).
String? pathOnDownloadHost(String url) {
  final base = '${shorebirdEnv.downloadUrl}/';
  return url.startsWith(base) ? url.substring(base.length) : null;
}

/// The checksum the current Flutter checkout pins for a download from [url],
/// or null when [url] isn't under [ShorebirdEnv.downloadUrl], the checkout
/// has no [pinnedChecksumsFile] or the file doesn't list the path.
///
/// The path is [url] relative to [ShorebirdEnv.downloadUrl], so the lookup
/// works for a custom `SHOREBIRD_DOWNLOAD_URL` too.
///
/// Throws a [FormatException] naming the file if a non-blank line isn't a
/// `sha256sum` line: a damaged list stops the download rather than letting
/// unchecked bytes through.
PinnedChecksum? pinnedChecksumFor(String url) {
  final path = pathOnDownloadHost(url);
  if (path == null) return null;

  final file = pinnedChecksumsFile(shorebirdEnv.flutterDirectory);
  if (!file.existsSync()) return null;
  for (final (index, line) in file.readAsLinesSync().indexed) {
    if (line.trim().isEmpty) continue;
    final match = _sha256sumLine.firstMatch(line.trimRight());
    if (match == null) {
      throw FormatException(
        '''Line ${index + 1} of ${file.path} is not a sha256sum line''',
        line,
      );
    }
    if (match.group(2) == path) {
      // Group 1 always participates in a match.
      return (sha256: match.group(1)!.toLowerCase(), path: path, source: file);
    }
  }
  return null;
}

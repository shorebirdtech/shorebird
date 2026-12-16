// cspell:words mbtiles

import 'dart:collection';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/formatters/formatters.dart';

/// Default per-patch asset upload cap in bytes, equal to 100 MiB.
const int defaultMaxAssetBytes = 100 * 1024 * 1024;

/// Global Flutter asset registry keys that cannot be overridden by a patch.
const Set<String> poisonAssetKeys = {
  'AssetManifest.json',
  'AssetManifest.bin',
  'AssetManifest.bin.json',
  'FontManifest.json',
  'NOTICES.Z',
  'NativeAssetsManifest.json',
};

/// The compiled `shorebird.yaml` (app_id, base_url, patch_public_key). It
/// always comes from the release bundle: the engine and updater read it from
/// there, and newer engines ignore a patched copy. So it is never uploaded. A
/// real change to it is reported by the archive differ's asset-change check,
/// not here.
const String bundledShorebirdYamlKey = 'shorebird.yaml';

/// Whether [key] is a canonical `flutter_assets`-relative POSIX path.
bool isCanonicalAssetKey(String key) =>
    !key.contains(r'\') &&
    !key.split('/').any((s) => s.isEmpty || s == '.' || s == '..');

/// A reference to an [AssetPatchPlanner] instance.
final assetPatchPlannerRef = create(AssetPatchPlanner.new);

/// The [AssetPatchPlanner] instance available in the current zone.
AssetPatchPlanner get assetPatchPlanner => read(assetPatchPlannerRef);

/// Whether a changed asset in a patch is newly added or modified from the
/// release.
enum AssetChangeKind {
  /// The asset did not exist in the release.
  added,

  /// The asset existed in the release with different bytes.
  modified,
}

/// Metadata for one changed or added `flutter_assets` entry in a patch.
typedef AssetManifestEntry = ({String key, String sha256, int size});

/// Diff metadata for one changed or added `flutter_assets` entry in a patch.
typedef AssetDiffEntry = ({
  String key,
  AssetChangeKind changeKind,
  int? releaseSize,
  int patchSize,
  int sizeDelta,
});

/// Metadata for a changed asset skipped by an `assets.ignore` glob pattern.
typedef IgnoredAssetEntry = ({String key, int size});

/// A unique content-addressed asset blob to upload for a patch.
typedef AssetUploadBlob = ({String sha256, int size, Uint8List bytes});

/// Result of diffing patch `flutter_assets` against release `flutter_assets`.
typedef AssetPatchPlan = ({
  Map<String, AssetManifestEntry> entries,
  List<AssetUploadBlob> blobs,
  Set<String> poisonKeys,
  List<AssetDiffEntry> diffEntries,
  List<IgnoredAssetEntry> ignoredEntries,
  int totalBytes,
  int maxBytes,
  bool exceedsMaxBytes,
});

/// Compiles a glob [pattern] supporting `*`, `**`, and `?` into a [RegExp]
/// matched against canonical `flutter_assets` POSIX keys.
///
/// Patterns without `/` (e.g. `*.mbtiles`) match at any directory depth;
/// patterns containing `/` (e.g. `assets/maps/**`) are anchored to the
/// `flutter_assets` root.
RegExp compileAssetIgnoreGlob(String pattern) {
  final trimmed = pattern.trim();
  if (trimmed.isEmpty) {
    return RegExp(r'^(?!)$');
  }
  final hasSlash = trimmed.contains('/');
  final buffer = StringBuffer(hasSlash ? '^' : '^(?:.*/)?');
  var i = 0;
  while (i < trimmed.length) {
    if (trimmed.startsWith('**/', i)) {
      buffer.write('(?:.*/)?');
      i += 3;
    } else if (trimmed.startsWith('/**', i) && i + 3 == trimmed.length) {
      buffer.write('/.*');
      i += 3;
    } else if (trimmed.startsWith('**', i)) {
      buffer.write('.*');
      i += 2;
    } else if (trimmed[i] == '*') {
      buffer.write('[^/]*');
      i += 1;
    } else if (trimmed[i] == '?') {
      buffer.write('[^/]');
      i += 1;
    } else {
      buffer.write(RegExp.escape(trimmed[i]));
      i += 1;
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString());
}

/// Formats a signed byte delta (e.g. `+1.50 MB`, `-256 B`, `0 B`).
String formatSignedBytes(int delta) {
  if (delta == 0) return '0 B';
  final sign = delta > 0 ? '+' : '-';
  return '$sign${formatBytes(delta.abs())}';
}

/// Net byte delta across all changed/added entries in [plan].
int assetPlanNetDeltaBytes(AssetPatchPlan plan) =>
    plan.diffEntries.fold<int>(0, (sum, entry) => sum + entry.sizeDelta);

/// Formats up to [maxEntries] per-asset diff lines (largest-first) with `+`
/// for added and `~` for modified, plus an overflow summary line when needed.
List<String> formatAssetDiffLines(
  List<AssetDiffEntry> diffEntries, {
  int maxEntries = 10,
  String indent = '  ',
}) {
  final lines = <String>[];
  for (final entry in diffEntries.take(maxEntries)) {
    final prefix = entry.changeKind == AssetChangeKind.added ? '+' : '~';
    final size = formatBytes(entry.patchSize);
    final delta = formatSignedBytes(entry.sizeDelta);
    lines.add('$indent$prefix ${entry.key} ($size, $delta)');
  }
  if (diffEntries.length > maxEntries) {
    lines.add('$indent... and ${diffEntries.length - maxEntries} more');
  }
  return lines;
}

/// Formats a single-line summary of assets skipped via `assets.ignore`.
String formatIgnoredAssetsSummary(
  List<IgnoredAssetEntry> ignoredEntries, {
  int maxListed = 5,
}) {
  final totalBytes = ignoredEntries.fold<int>(0, (sum, e) => sum + e.size);
  final noun = ignoredEntries.length == 1 ? 'asset' : 'assets';
  final listed = ignoredEntries.take(maxListed).map((e) => e.key).toList();
  final overflow = ignoredEntries.length - listed.length;
  final names = overflow > 0
      ? '${listed.join(', ')}, ... and $overflow more'
      : listed.join(', ');
  return 'Skipped ${ignoredEntries.length} ignored $noun '
      '(${formatBytes(totalBytes)}): $names';
}

/// Computes content-addressed asset upload plans from `flutter_assets` maps.
class AssetPatchPlanner {
  /// Creates an [AssetPatchPlanner].
  const AssetPatchPlanner();

  static const _bytesEqual = ListEquality<int>();

  /// Computes an [AssetPatchPlan] from [releaseAssets] and [patchAssets],
  /// splitting changed [poisonAssetKeys] into `poisonKeys`, skipping assets
  /// matching [ignorePatterns] into `ignoredEntries`, and deduplicating
  /// changed upload blobs by SHA-256 against [maxBytes].
  AssetPatchPlan plan({
    required Map<String, Uint8List> releaseAssets,
    required Map<String, Uint8List> patchAssets,
    int maxBytes = defaultMaxAssetBytes,
    Iterable<String> ignorePatterns = const [],
  }) {
    if (maxBytes < 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'Must be non-negative.');
    }
    final compiledIgnores = [
      for (final pattern in ignorePatterns) compileAssetIgnoreGlob(pattern),
    ];
    final entries = SplayTreeMap<String, AssetManifestEntry>();
    final blobs = SplayTreeMap<String, AssetUploadBlob>();
    final poisonKeys = SplayTreeSet<String>();
    final diffEntries = <AssetDiffEntry>[];
    final ignoredEntries = <IgnoredAssetEntry>[];
    var totalBytes = 0;

    for (final MapEntry(key: key, value: patchBytes) in patchAssets.entries) {
      if (!isCanonicalAssetKey(key)) {
        throw FormatException('Non-canonical flutter_assets key', key);
      }
      final releaseBytes = releaseAssets[key];
      if (releaseBytes != null &&
          _bytesEqual.equals(releaseBytes, patchBytes)) {
        continue;
      }
      if (key == bundledShorebirdYamlKey) continue;
      if (poisonAssetKeys.contains(key)) {
        poisonKeys.add(key);
        continue;
      }
      if (compiledIgnores.any((regex) => regex.hasMatch(key))) {
        ignoredEntries.add((key: key, size: patchBytes.length));
        continue;
      }
      final copied = Uint8List.fromList(patchBytes).asUnmodifiableView();
      final digest = crypto.sha256.convert(copied).toString();
      entries[key] = (key: key, sha256: digest, size: copied.length);
      final releaseSize = releaseBytes?.length;
      diffEntries.add((
        key: key,
        changeKind: releaseSize == null
            ? AssetChangeKind.added
            : AssetChangeKind.modified,
        releaseSize: releaseSize,
        patchSize: copied.length,
        sizeDelta: copied.length - (releaseSize ?? 0),
      ));
      blobs.putIfAbsent(digest, () {
        totalBytes += copied.length;
        return (sha256: digest, size: copied.length, bytes: copied);
      });
    }

    diffEntries.sort((a, b) {
      final sizeCompare = b.patchSize.compareTo(a.patchSize);
      return sizeCompare != 0 ? sizeCompare : a.key.compareTo(b.key);
    });
    ignoredEntries.sort((a, b) {
      final sizeCompare = b.size.compareTo(a.size);
      return sizeCompare != 0 ? sizeCompare : a.key.compareTo(b.key);
    });

    return (
      entries: Map<String, AssetManifestEntry>.unmodifiable(entries),
      blobs: List<AssetUploadBlob>.unmodifiable(blobs.values),
      poisonKeys: Set<String>.unmodifiable(poisonKeys),
      diffEntries: List<AssetDiffEntry>.unmodifiable(diffEntries),
      ignoredEntries: List<IgnoredAssetEntry>.unmodifiable(ignoredEntries),
      totalBytes: totalBytes,
      maxBytes: maxBytes,
      exceedsMaxBytes: totalBytes > maxBytes,
    );
  }
}

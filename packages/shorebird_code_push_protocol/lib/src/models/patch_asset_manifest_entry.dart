import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template patch_asset_manifest_entry}
/// A single asset entry in a patch asset manifest.
/// {@endtemplate}
@immutable
class PatchAssetManifestEntry {
  /// {@macro patch_asset_manifest_entry}
  const PatchAssetManifestEntry({
    required this.hash,
    required this.size,
    required this.encoding,
  });

  /// Converts a `Map<String, dynamic>` to a [PatchAssetManifestEntry].
  factory PatchAssetManifestEntry.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PatchAssetManifestEntry',
      json,
      () => PatchAssetManifestEntry(
        hash: json['hash'] as String,
        size: json['size'] as int,
        encoding: json['encoding'] as String,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PatchAssetManifestEntry? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PatchAssetManifestEntry.fromJson(json);
  }

  /// Lowercase 64-character hex SHA-256 digest of the blob.
  final String hash;

  /// Exact byte size of the blob.
  final int size;

  /// Blob encoding (`whole`).
  final String encoding;

  /// Converts a [PatchAssetManifestEntry] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'hash': hash,
      'size': size,
      'encoding': encoding,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    hash,
    size,
    encoding,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchAssetManifestEntry &&
        hash == other.hash &&
        size == other.size &&
        encoding == other.encoding;
  }
}

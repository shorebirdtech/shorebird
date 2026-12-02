import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_asset_manifest_entry.dart';

/// {@template commit_patch_asset_manifest_request}
/// Request body for POST /apps/{appId}/patches/{patchId}/assets/commit.
/// {@endtemplate}
@immutable
class CommitPatchAssetManifestRequest {
  /// {@macro commit_patch_asset_manifest_request}
  const CommitPatchAssetManifestRequest({
    required this.assets,
    this.hashSignature,
  });

  /// Converts a `Map<String, dynamic>` to a [CommitPatchAssetManifestRequest].
  factory CommitPatchAssetManifestRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CommitPatchAssetManifestRequest',
      json,
      () => CommitPatchAssetManifestRequest(
        assets: (json['assets'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(
            key,
            PatchAssetManifestEntry.fromJson(value as Map<String, dynamic>),
          ),
        ),
        hashSignature: json['hash_signature'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CommitPatchAssetManifestRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CommitPatchAssetManifestRequest.fromJson(json);
  }

  /// Map of canonical relative POSIX asset paths under `flutter_assets`
  /// to blob metadata.
  final Map<String, PatchAssetManifestEntry> assets;

  /// Optional base64-encoded customer signature over the canonical
  /// manifest SHA-256 hash when the release uses customer signing.
  final String? hashSignature;

  /// Converts a [CommitPatchAssetManifestRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'assets': assets.map((key, value) => MapEntry(key, value.toJson())),
      'hash_signature': ?hashSignature,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    mapHash(assets),
    hashSignature,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CommitPatchAssetManifestRequest &&
        mapsEqual(assets, other.assets) &&
        hashSignature == other.hashSignature;
  }
}

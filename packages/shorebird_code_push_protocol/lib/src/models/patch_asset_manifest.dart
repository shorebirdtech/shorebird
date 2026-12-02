import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template patch_asset_manifest}
/// Asset manifest reference for a patch that ships over-the-air Flutter
/// asset updates alongside its code artifact.
/// {@endtemplate}
@immutable
class PatchAssetManifest {
  /// {@macro patch_asset_manifest}
  const PatchAssetManifest({
    required this.manifestUrl,
    required this.blobBaseUrl,
    required this.hash,
    this.hashSignature,
  });

  /// Converts a `Map<String, dynamic>` to a [PatchAssetManifest].
  factory PatchAssetManifest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PatchAssetManifest',
      json,
      () => PatchAssetManifest(
        manifestUrl: json['manifest_url'] as String,
        blobBaseUrl: json['blob_base_url'] as String,
        hash: json['hash'] as String,
        hashSignature: json['hash_signature'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PatchAssetManifest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PatchAssetManifest.fromJson(json);
  }

  /// The URL of the patch's asset manifest JSON.
  final String manifestUrl;

  /// The base URL from which asset blobs are fetched by hash.
  final String blobBaseUrl;

  /// The SHA-256 hash of the asset manifest.
  final String hash;

  /// The signature of the asset manifest `hash`.
  final String? hashSignature;

  /// Converts a [PatchAssetManifest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'manifest_url': manifestUrl,
      'blob_base_url': blobBaseUrl,
      'hash': hash,
      'hash_signature': ?hashSignature,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    manifestUrl,
    blobBaseUrl,
    hash,
    hashSignature,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchAssetManifest &&
        manifestUrl == other.manifestUrl &&
        blobBaseUrl == other.blobBaseUrl &&
        hash == other.hash &&
        hashSignature == other.hashSignature;
  }
}

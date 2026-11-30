import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/artifact_upload_method.dart';

/// {@template patch_asset_blob_upload}
/// Resumable upload session for a single patch asset blob.
/// {@endtemplate}
@immutable
class PatchAssetBlobUpload {
  /// {@macro patch_asset_blob_upload}
  const PatchAssetBlobUpload({
    required this.hash,
    required this.url,
    required this.uploadMethod,
  });

  /// Converts a `Map<String, dynamic>` to a [PatchAssetBlobUpload].
  factory PatchAssetBlobUpload.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PatchAssetBlobUpload',
      json,
      () => PatchAssetBlobUpload(
        hash: json['hash'] as String,
        url: json['url'] as String,
        uploadMethod: ArtifactUploadMethod.fromJson(
          json['upload_method'] as String,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PatchAssetBlobUpload? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PatchAssetBlobUpload.fromJson(json);
  }

  /// Lowercase 64-character hex SHA-256 digest of the blob.
  final String hash;

  /// GCS resumable upload session URI bound to the blob size.
  final String url;

  /// Always `resumable`.
  final ArtifactUploadMethod uploadMethod;

  /// Converts a [PatchAssetBlobUpload] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'hash': hash,
      'url': url,
      'upload_method': uploadMethod.toJson(),
    };
  }

  @override
  int get hashCode => Object.hashAll([
    hash,
    url,
    uploadMethod,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchAssetBlobUpload &&
        hash == other.hash &&
        url == other.url &&
        uploadMethod == other.uploadMethod;
  }
}

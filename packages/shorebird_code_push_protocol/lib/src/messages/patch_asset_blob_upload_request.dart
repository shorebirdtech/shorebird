import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template patch_asset_blob_upload_request}
/// Metadata for one patch asset blob upload session.
/// {@endtemplate}
@immutable
class PatchAssetBlobUploadRequest {
  /// {@macro patch_asset_blob_upload_request}
  const PatchAssetBlobUploadRequest({
    required this.hash,
    required this.size,
  });

  /// Converts a `Map<String, dynamic>` to a [PatchAssetBlobUploadRequest].
  factory PatchAssetBlobUploadRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PatchAssetBlobUploadRequest',
      json,
      () => PatchAssetBlobUploadRequest(
        hash: json['hash'] as String,
        size: json['size'] as int,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PatchAssetBlobUploadRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return PatchAssetBlobUploadRequest.fromJson(json);
  }

  /// Lowercase 64-character hex SHA-256 digest of the blob.
  final String hash;

  /// Exact byte size of the blob to upload.
  final int size;

  /// Converts a [PatchAssetBlobUploadRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'hash': hash,
      'size': size,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    hash,
    size,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchAssetBlobUploadRequest &&
        hash == other.hash &&
        size == other.size;
  }
}

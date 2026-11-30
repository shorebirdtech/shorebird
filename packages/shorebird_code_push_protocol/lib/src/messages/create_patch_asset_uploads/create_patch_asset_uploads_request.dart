import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/messages/patch_asset_blob_upload_request.dart';

/// {@template create_patch_asset_uploads_request}
/// Request body for POST /apps/{appId}/patches/{patchId}/assets/uploads.
/// {@endtemplate}
@immutable
class CreatePatchAssetUploadsRequest {
  /// {@macro create_patch_asset_uploads_request}
  const CreatePatchAssetUploadsRequest({
    required this.blobs,
  });

  /// Converts a `Map<String, dynamic>` to a [CreatePatchAssetUploadsRequest].
  factory CreatePatchAssetUploadsRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CreatePatchAssetUploadsRequest',
      json,
      () => CreatePatchAssetUploadsRequest(
        blobs: (json['blobs'] as List)
            .map<PatchAssetBlobUploadRequest>(
              (e) => PatchAssetBlobUploadRequest.fromJson(
                e as Map<String, dynamic>,
              ),
            )
            .toList(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreatePatchAssetUploadsRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CreatePatchAssetUploadsRequest.fromJson(json);
  }

  final List<PatchAssetBlobUploadRequest> blobs;

  /// Converts a [CreatePatchAssetUploadsRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'blobs': blobs.map((e) => e.toJson()).toList(),
    };
  }

  @override
  int get hashCode => listHash(blobs).hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreatePatchAssetUploadsRequest &&
        listsEqual(blobs, other.blobs);
  }
}

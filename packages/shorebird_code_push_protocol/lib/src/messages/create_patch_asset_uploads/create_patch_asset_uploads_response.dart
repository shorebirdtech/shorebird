import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_asset_blob_upload.dart';

/// {@template create_patch_asset_uploads_response}
/// Resumable upload sessions for the requested patch asset blobs.
/// {@endtemplate}
@immutable
class CreatePatchAssetUploadsResponse {
  /// {@macro create_patch_asset_uploads_response}
  const CreatePatchAssetUploadsResponse({
    required this.uploads,
  });

  /// Converts a `Map<String, dynamic>` to a [CreatePatchAssetUploadsResponse].
  factory CreatePatchAssetUploadsResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CreatePatchAssetUploadsResponse',
      json,
      () => CreatePatchAssetUploadsResponse(
        uploads: (json['uploads'] as List)
            .map<PatchAssetBlobUpload>(
              (e) => PatchAssetBlobUpload.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreatePatchAssetUploadsResponse? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CreatePatchAssetUploadsResponse.fromJson(json);
  }

  final List<PatchAssetBlobUpload> uploads;

  /// Converts a [CreatePatchAssetUploadsResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'uploads': uploads.map((e) => e.toJson()).toList(),
    };
  }

  @override
  int get hashCode => listHash(uploads).hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreatePatchAssetUploadsResponse &&
        listsEqual(uploads, other.uploads);
  }
}

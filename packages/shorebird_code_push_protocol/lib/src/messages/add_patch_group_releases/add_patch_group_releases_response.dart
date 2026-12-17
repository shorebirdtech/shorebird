import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_group.dart';

/// {@template add_patch_group_releases_response}
/// The response body for POST /apps/{appId}/patch-groups/{groupName}/releases.
/// {@endtemplate}
@immutable
class AddPatchGroupReleasesResponse {
  /// {@macro add_patch_group_releases_response}
  const AddPatchGroupReleasesResponse({
    required this.patchGroup,
  });

  /// Converts a `Map<String, dynamic>` to an [AddPatchGroupReleasesResponse].
  factory AddPatchGroupReleasesResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'AddPatchGroupReleasesResponse',
      json,
      () => AddPatchGroupReleasesResponse(
        patchGroup: PatchGroup.fromJson(
          json['patch_group'] as Map<String, dynamic>,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static AddPatchGroupReleasesResponse? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return AddPatchGroupReleasesResponse.fromJson(json);
  }

  /// The updated patch group.
  final PatchGroup patchGroup;

  /// Converts an [AddPatchGroupReleasesResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'patch_group': patchGroup.toJson(),
    };
  }

  @override
  int get hashCode => patchGroup.hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AddPatchGroupReleasesResponse &&
        patchGroup == other.patchGroup;
  }
}

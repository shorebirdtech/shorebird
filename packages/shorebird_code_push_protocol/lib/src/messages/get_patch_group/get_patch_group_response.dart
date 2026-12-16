import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_group.dart';

/// {@template get_patch_group_response}
/// The response body for GET /apps/{appId}/patch-groups/{groupName}.
/// {@endtemplate}
@immutable
class GetPatchGroupResponse {
  /// {@macro get_patch_group_response}
  const GetPatchGroupResponse({
    required this.patchGroup,
  });

  /// Converts a `Map<String, dynamic>` to a [GetPatchGroupResponse].
  factory GetPatchGroupResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'GetPatchGroupResponse',
      json,
      () => GetPatchGroupResponse(
        patchGroup: PatchGroup.fromJson(
          json['patch_group'] as Map<String, dynamic>,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static GetPatchGroupResponse? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return GetPatchGroupResponse.fromJson(json);
  }

  /// The requested patch group.
  final PatchGroup patchGroup;

  /// Converts a [GetPatchGroupResponse] to a `Map<String, dynamic>`.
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
    return other is GetPatchGroupResponse && patchGroup == other.patchGroup;
  }
}

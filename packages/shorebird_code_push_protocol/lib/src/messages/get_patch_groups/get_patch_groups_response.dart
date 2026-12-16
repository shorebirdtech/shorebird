import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_group.dart';

/// {@template get_patch_groups_response}
/// The response body for GET /apps/{appId}/patch-groups.
/// {@endtemplate}
@immutable
class GetPatchGroupsResponse {
  /// {@macro get_patch_groups_response}
  const GetPatchGroupsResponse({
    required this.patchGroups,
    this.nextCursor,
  });

  /// Converts a `Map<String, dynamic>` to a [GetPatchGroupsResponse].
  factory GetPatchGroupsResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'GetPatchGroupsResponse',
      json,
      () => GetPatchGroupsResponse(
        patchGroups: (json['patch_groups'] as List)
            .map<PatchGroup>(
              (e) => PatchGroup.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
        nextCursor: json['next_cursor'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static GetPatchGroupsResponse? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return GetPatchGroupsResponse.fromJson(json);
  }

  /// The patch groups for the app, newest first.
  final List<PatchGroup> patchGroups;

  /// The opaque cursor of the next page; send it back as `cursor`
  /// to get that page. Absent on the last page.
  final String? nextCursor;

  /// Converts a [GetPatchGroupsResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'patch_groups': patchGroups.map((e) => e.toJson()).toList(),
      'next_cursor': ?nextCursor,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(patchGroups),
    nextCursor,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GetPatchGroupsResponse &&
        listsEqual(patchGroups, other.patchGroups) &&
        nextCursor == other.nextCursor;
  }
}

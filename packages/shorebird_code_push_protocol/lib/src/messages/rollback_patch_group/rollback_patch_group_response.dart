import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template rollback_patch_group_response}
/// The response body for POST /apps/{appId}/patch-groups/{groupName}/rollback.
/// {@endtemplate}
@immutable
class RollbackPatchGroupResponse {
  /// {@macro rollback_patch_group_response}
  const RollbackPatchGroupResponse({
    required this.patchIds,
    required this.isRolledBack,
    required this.releaseVersions,
    this.cacheRefreshFailed,
  });

  /// Converts a `Map<String, dynamic>` to a [RollbackPatchGroupResponse].
  factory RollbackPatchGroupResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'RollbackPatchGroupResponse',
      json,
      () => RollbackPatchGroupResponse(
        patchIds: (json['patch_ids'] as List).cast<int>(),
        isRolledBack: json['is_rolled_back'] as bool,
        releaseVersions: (json['release_versions'] as List).cast<String>(),
        cacheRefreshFailed: (json['cache_refresh_failed'] as List?)
            ?.cast<String>(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static RollbackPatchGroupResponse? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return RollbackPatchGroupResponse.fromJson(json);
  }

  /// Sorted IDs of the patches rolled back by this request.
  final List<int> patchIds;

  /// Whether the patches are rolled back (`true`).
  final bool isRolledBack;

  /// Sorted release versions whose latest patches were rolled back.
  final List<String> releaseVersions;

  /// Sorted release versions whose patch-check cache refresh failed
  /// after commit, if any.
  final List<String>? cacheRefreshFailed;

  /// Converts a [RollbackPatchGroupResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'patch_ids': patchIds,
      'is_rolled_back': isRolledBack,
      'release_versions': releaseVersions,
      'cache_refresh_failed': ?cacheRefreshFailed,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(patchIds),
    isRolledBack,
    listHash(releaseVersions),
    listHash(cacheRefreshFailed),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RollbackPatchGroupResponse &&
        listsEqual(patchIds, other.patchIds) &&
        isRolledBack == other.isRolledBack &&
        listsEqual(releaseVersions, other.releaseVersions) &&
        listsEqual(cacheRefreshFailed, other.cacheRefreshFailed);
  }
}

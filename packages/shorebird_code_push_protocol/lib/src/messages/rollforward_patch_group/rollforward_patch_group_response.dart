import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template rollforward_patch_group_response}
/// The response body for POST
/// /apps/{appId}/patch-groups/{groupName}/rollforward.
/// {@endtemplate}
@immutable
class RollforwardPatchGroupResponse {
  /// {@macro rollforward_patch_group_response}
  const RollforwardPatchGroupResponse({
    required this.patchIds,
    required this.isRolledBack,
    required this.releaseVersions,
    this.cacheRefreshFailed,
  });

  /// Converts a `Map<String, dynamic>` to a [RollforwardPatchGroupResponse].
  factory RollforwardPatchGroupResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'RollforwardPatchGroupResponse',
      json,
      () => RollforwardPatchGroupResponse(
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
  static RollforwardPatchGroupResponse? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return RollforwardPatchGroupResponse.fromJson(json);
  }

  /// Sorted IDs of the patches rolled forward by this request.
  final List<int> patchIds;

  /// Whether the patches are rolled back (`false`).
  final bool isRolledBack;

  /// Sorted release versions whose latest patches were rolled forward.
  final List<String> releaseVersions;

  /// Sorted release versions whose patch-check cache refresh failed
  /// after commit, if any.
  final List<String>? cacheRefreshFailed;

  /// Converts a [RollforwardPatchGroupResponse] to a `Map<String, dynamic>`.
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
    return other is RollforwardPatchGroupResponse &&
        listsEqual(patchIds, other.patchIds) &&
        isRolledBack == other.isRolledBack &&
        listsEqual(releaseVersions, other.releaseVersions) &&
        listsEqual(cacheRefreshFailed, other.cacheRefreshFailed);
  }
}

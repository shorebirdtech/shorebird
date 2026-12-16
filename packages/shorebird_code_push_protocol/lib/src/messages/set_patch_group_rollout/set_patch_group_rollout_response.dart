import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template set_patch_group_rollout_response}
/// The response body for PUT /apps/{appId}/patch-groups/{groupName}/rollout.
/// {@endtemplate}
@immutable
class SetPatchGroupRolloutResponse {
  /// {@macro set_patch_group_rollout_response}
  const SetPatchGroupRolloutResponse({
    required this.patchIds,
    required this.channel,
    required this.rolloutBasisPoints,
    required this.releaseVersions,
    this.cacheRefreshFailed,
  });

  /// Converts a `Map<String, dynamic>` to a [SetPatchGroupRolloutResponse].
  factory SetPatchGroupRolloutResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'SetPatchGroupRolloutResponse',
      json,
      () => SetPatchGroupRolloutResponse(
        patchIds: (json['patch_ids'] as List).cast<int>(),
        channel: json['channel'] as String,
        rolloutBasisPoints: json['rollout_basis_points'] as int,
        releaseVersions: (json['release_versions'] as List).cast<String>(),
        cacheRefreshFailed: (json['cache_refresh_failed'] as List?)
            ?.cast<String>(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static SetPatchGroupRolloutResponse? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return SetPatchGroupRolloutResponse.fromJson(json);
  }

  /// Sorted IDs of the updated patches.
  final List<int> patchIds;

  /// The shared channel name whose rollout was updated.
  final String channel;

  /// The updated rollout percentage in basis points (1 to 10000).
  final int rolloutBasisPoints;

  /// Sorted release versions whose latest patches were updated.
  final List<String> releaseVersions;

  /// Sorted release versions whose patch-check cache refresh failed
  /// after commit, if any.
  final List<String>? cacheRefreshFailed;

  /// Converts a [SetPatchGroupRolloutResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'patch_ids': patchIds,
      'channel': channel,
      'rollout_basis_points': rolloutBasisPoints,
      'release_versions': releaseVersions,
      'cache_refresh_failed': ?cacheRefreshFailed,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(patchIds),
    channel,
    rolloutBasisPoints,
    listHash(releaseVersions),
    listHash(cacheRefreshFailed),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SetPatchGroupRolloutResponse &&
        listsEqual(patchIds, other.patchIds) &&
        channel == other.channel &&
        rolloutBasisPoints == other.rolloutBasisPoints &&
        listsEqual(releaseVersions, other.releaseVersions) &&
        listsEqual(cacheRefreshFailed, other.cacheRefreshFailed);
  }
}

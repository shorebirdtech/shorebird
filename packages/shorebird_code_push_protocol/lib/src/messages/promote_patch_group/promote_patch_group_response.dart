import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template promote_patch_group_response}
/// The response body for POST /apps/{appId}/patch-groups/{groupName}/promote.
/// {@endtemplate}
@immutable
class PromotePatchGroupResponse {
  /// {@macro promote_patch_group_response}
  const PromotePatchGroupResponse({
    required this.patchIds,
    required this.channel,
    required this.releaseVersions,
    this.cacheRefreshFailed,
  });

  /// Converts a `Map<String, dynamic>` to a [PromotePatchGroupResponse].
  factory PromotePatchGroupResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PromotePatchGroupResponse',
      json,
      () => PromotePatchGroupResponse(
        patchIds: (json['patch_ids'] as List).cast<int>(),
        channel: json['channel'] as String,
        releaseVersions: (json['release_versions'] as List).cast<String>(),
        cacheRefreshFailed: (json['cache_refresh_failed'] as List?)
            ?.cast<String>(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PromotePatchGroupResponse? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PromotePatchGroupResponse.fromJson(json);
  }

  /// Sorted IDs of the promoted patches.
  final List<int> patchIds;

  /// The channel name the patches were promoted to.
  final String channel;

  /// Sorted release versions whose latest patches were promoted.
  final List<String> releaseVersions;

  /// Sorted release versions whose patch-check cache refresh failed
  /// after commit, if any.
  final List<String>? cacheRefreshFailed;

  /// Converts a [PromotePatchGroupResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'patch_ids': patchIds,
      'channel': channel,
      'release_versions': releaseVersions,
      'cache_refresh_failed': ?cacheRefreshFailed,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(patchIds),
    channel,
    listHash(releaseVersions),
    listHash(cacheRefreshFailed),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PromotePatchGroupResponse &&
        listsEqual(patchIds, other.patchIds) &&
        channel == other.channel &&
        listsEqual(releaseVersions, other.releaseVersions) &&
        listsEqual(cacheRefreshFailed, other.cacheRefreshFailed);
  }
}

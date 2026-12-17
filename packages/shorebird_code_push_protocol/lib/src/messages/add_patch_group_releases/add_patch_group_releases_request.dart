import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template add_patch_group_releases_request}
/// The request body for POST /apps/{appId}/patch-groups/{groupName}/releases.
/// {@endtemplate}
@immutable
class AddPatchGroupReleasesRequest {
  /// {@macro add_patch_group_releases_request}
  const AddPatchGroupReleasesRequest({
    this.releaseIds,
    this.releaseVersions,
  });

  /// Converts a `Map<String, dynamic>` to an [AddPatchGroupReleasesRequest].
  factory AddPatchGroupReleasesRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'AddPatchGroupReleasesRequest',
      json,
      () => AddPatchGroupReleasesRequest(
        releaseIds: (json['release_ids'] as List?)?.cast<int>(),
        releaseVersions: (json['release_versions'] as List?)?.cast<String>(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static AddPatchGroupReleasesRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return AddPatchGroupReleasesRequest.fromJson(json);
  }

  /// Release IDs belonging to the app to add to the patch group.
  final List<int>? releaseIds;

  /// Release versions belonging to the app to add to the patch group.
  final List<String>? releaseVersions;

  /// Converts an [AddPatchGroupReleasesRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'release_ids': ?releaseIds,
      'release_versions': ?releaseVersions,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(releaseIds),
    listHash(releaseVersions),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AddPatchGroupReleasesRequest &&
        listsEqual(releaseIds, other.releaseIds) &&
        listsEqual(releaseVersions, other.releaseVersions);
  }
}

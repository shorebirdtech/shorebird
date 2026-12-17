import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template rollback_patch_group_request}
/// The optional request body for POST
/// /apps/{appId}/patch-groups/{groupName}/rollback.
/// {@endtemplate}
@immutable
class RollbackPatchGroupRequest {
  /// {@macro rollback_patch_group_request}
  const RollbackPatchGroupRequest({
    this.platforms,
  });

  /// Converts a `Map<String, dynamic>` to a [RollbackPatchGroupRequest].
  factory RollbackPatchGroupRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'RollbackPatchGroupRequest',
      json,
      () => RollbackPatchGroupRequest(
        platforms: (json['platforms'] as List?)
            ?.map<ReleasePlatform>((e) => ReleasePlatform.fromJson(e as String))
            .toList(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static RollbackPatchGroupRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return RollbackPatchGroupRequest.fromJson(json);
  }

  /// Optional platform filter (at least one when provided). Omit to
  /// roll back every active platform's latest patch.
  final List<ReleasePlatform>? platforms;

  /// Converts a [RollbackPatchGroupRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'platforms': ?platforms?.map((e) => e.toJson()).toList(),
    };
  }

  @override
  int get hashCode => listHash(platforms).hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RollbackPatchGroupRequest &&
        listsEqual(platforms, other.platforms);
  }
}

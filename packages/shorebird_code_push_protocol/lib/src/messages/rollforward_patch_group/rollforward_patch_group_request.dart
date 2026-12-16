import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template rollforward_patch_group_request}
/// The optional request body for POST
/// /apps/{appId}/patch-groups/{groupName}/rollforward.
/// {@endtemplate}
@immutable
class RollforwardPatchGroupRequest {
  /// {@macro rollforward_patch_group_request}
  const RollforwardPatchGroupRequest({
    this.platforms,
    this.breakGlassReason,
  });

  /// Converts a `Map<String, dynamic>` to a [RollforwardPatchGroupRequest].
  factory RollforwardPatchGroupRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'RollforwardPatchGroupRequest',
      json,
      () => RollforwardPatchGroupRequest(
        platforms: (json['platforms'] as List?)
            ?.map<ReleasePlatform>((e) => ReleasePlatform.fromJson(e as String))
            .toList(),
        breakGlassReason: json['break_glass_reason'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static RollforwardPatchGroupRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return RollforwardPatchGroupRequest.fromJson(json);
  }

  /// Optional platform filter (at least one when provided). Omit to
  /// roll forward every active platform's latest patch.
  final List<ReleasePlatform>? platforms;

  /// An organization owner or enterprise admin's reason (at least 10
  /// characters) for overriding an active deployment freeze window from
  /// a console session.
  final String? breakGlassReason;

  /// Converts a [RollforwardPatchGroupRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'platforms': ?platforms?.map((e) => e.toJson()).toList(),
      'break_glass_reason': ?breakGlassReason,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    listHash(platforms),
    breakGlassReason,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RollforwardPatchGroupRequest &&
        listsEqual(platforms, other.platforms) &&
        breakGlassReason == other.breakGlassReason;
  }
}

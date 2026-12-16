import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template promote_patch_group_request}
/// The request body for POST /apps/{appId}/patch-groups/{groupName}/promote.
/// {@endtemplate}
@immutable
class PromotePatchGroupRequest {
  /// {@macro promote_patch_group_request}
  const PromotePatchGroupRequest({
    required this.channel,
    this.rolloutPercentage,
    this.platforms,
    this.breakGlassReason,
  });

  /// Converts a `Map<String, dynamic>` to a [PromotePatchGroupRequest].
  factory PromotePatchGroupRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PromotePatchGroupRequest',
      json,
      () => PromotePatchGroupRequest(
        channel: json['channel'] as String,
        rolloutPercentage: (json['rollout_percentage'] as num?)?.toDouble(),
        platforms: (json['platforms'] as List?)
            ?.map<ReleasePlatform>((e) => ReleasePlatform.fromJson(e as String))
            .toList(),
        breakGlassReason: json['break_glass_reason'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PromotePatchGroupRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PromotePatchGroupRequest.fromJson(json);
  }

  /// The target channel name to promote the group's latest patches to.
  final String channel;

  /// The percentage of the channel's devices to offer the patches to, a
  /// multiple of 0.01 from 0.01 to 100. Defaults to 100.
  final double? rolloutPercentage;

  /// Optional platform filter (at least one when provided). Omit to
  /// promote every active platform's latest patch.
  final List<ReleasePlatform>? platforms;

  /// An organization owner or enterprise admin's reason (at least 10
  /// characters) for overriding an active deployment freeze window from
  /// a console session.
  final String? breakGlassReason;

  /// Converts a [PromotePatchGroupRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'channel': channel,
      'rollout_percentage': ?rolloutPercentage,
      'platforms': ?platforms?.map((e) => e.toJson()).toList(),
      'break_glass_reason': ?breakGlassReason,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    channel,
    rolloutPercentage,
    listHash(platforms),
    breakGlassReason,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PromotePatchGroupRequest &&
        channel == other.channel &&
        rolloutPercentage == other.rolloutPercentage &&
        listsEqual(platforms, other.platforms) &&
        breakGlassReason == other.breakGlassReason;
  }
}

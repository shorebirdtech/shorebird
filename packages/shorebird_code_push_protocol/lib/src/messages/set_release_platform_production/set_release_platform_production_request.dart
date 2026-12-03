import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template set_release_platform_production_request}
/// A release platform's new production setting.
/// {@endtemplate}
@immutable
class SetReleasePlatformProductionRequest {
  /// {@macro set_release_platform_production_request}
  const SetReleasePlatformProductionRequest({
    required this.setting,
  });

  /// Converts a `Map<String, dynamic>` to a
  /// [SetReleasePlatformProductionRequest].
  factory SetReleasePlatformProductionRequest.fromJson(
    Map<String, dynamic> json,
  ) {
    return parseFromJson(
      'SetReleasePlatformProductionRequest',
      json,
      () => SetReleasePlatformProductionRequest(
        setting: json['setting'] as String,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static SetReleasePlatformProductionRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return SetReleasePlatformProductionRequest.fromJson(json);
  }

  /// `automatic` (the store decides), `production` or
  /// `not_production`.
  final String setting;

  /// Converts a [SetReleasePlatformProductionRequest]
  /// to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'setting': setting,
    };
  }

  @override
  int get hashCode => setting.hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SetReleasePlatformProductionRequest &&
        setting == other.setting;
  }
}

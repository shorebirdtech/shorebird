import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template release_platform_production}
/// Whether one release platform is production, and why.
/// {@endtemplate}
@immutable
class ReleasePlatformProduction {
  /// {@macro release_platform_production}
  const ReleasePlatformProduction({
    required this.setting,
    this.source,
  });

  /// Converts a `Map<String, dynamic>` to a [ReleasePlatformProduction].
  factory ReleasePlatformProduction.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'ReleasePlatformProduction',
      json,
      () => ReleasePlatformProduction(
        setting: json['setting'] as String,
        source: json['source'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static ReleasePlatformProduction? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return ReleasePlatformProduction.fromJson(json);
  }

  /// The platform's production setting: `automatic` (the store
  /// decides), `production` or `not_production`. A string rather than
  /// an enum so that a client meeting a value added after it was built
  /// does not fail to read it.
  final String setting;

  /// Why the platform is production: `app_store` (the App Store said
  /// the version went live), `google_play` (Google Play said the
  /// version code was published) or `user` (someone in the
  /// organization, or an API key, marked it production). Absent when
  /// the platform is not production. A string rather than an enum for
  /// the same reason as `setting`.
  final String? source;

  /// Converts a [ReleasePlatformProduction] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'setting': setting,
      'source': ?source,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    setting,
    source,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ReleasePlatformProduction &&
        setting == other.setting &&
        source == other.source;
  }
}

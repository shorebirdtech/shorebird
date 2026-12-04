import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform_production.dart';

/// {@template release_production}
/// A release's production answer for its iOS and Android platforms.
/// {@endtemplate}
@immutable
class ReleaseProduction {
  /// {@macro release_production}
  const ReleaseProduction({
    this.ios,
    this.android,
  });

  /// Converts a `Map<String, dynamic>` to a [ReleaseProduction].
  factory ReleaseProduction.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'ReleaseProduction',
      json,
      () => ReleaseProduction(
        ios: ReleasePlatformProduction.maybeFromJson(
          json['ios'] as Map<String, dynamic>?,
        ),
        android: ReleasePlatformProduction.maybeFromJson(
          json['android'] as Map<String, dynamic>?,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static ReleaseProduction? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return ReleaseProduction.fromJson(json);
  }

  /// Whether one release platform is production, and why.
  final ReleasePlatformProduction? ios;

  /// Whether one release platform is production, and why.
  final ReleasePlatformProduction? android;

  /// Converts a [ReleaseProduction] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'ios': ?ios?.toJson(),
      'android': ?android?.toJson(),
    };
  }

  @override
  int get hashCode => Object.hashAll([
    ios,
    android,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ReleaseProduction &&
        ios == other.ios &&
        android == other.android;
  }
}

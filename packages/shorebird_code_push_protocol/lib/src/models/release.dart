import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/flutter_revision_issue.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform_details.dart';
import 'package:shorebird_code_push_protocol/src/models/release_status.dart';

/// {@template release}
/// A release build of an application that is distributed to devices.
/// A release can have zero or more patches applied to it.
/// {@endtemplate}
@immutable
class Release {
  /// {@macro release}
  const Release({
    required this.id,
    required this.appId,
    required this.version,
    required this.flutterRevision,
    required this.platforms,
    required this.createdAt,
    required this.updatedAt,
    this.flutterVersion,
    this.displayName,
    @deprecated this.platformStatuses,
    this.notes,
    this.flutterRevisionIssue,
    this.supportsAssets = false,
    this.patchGroups = const [],
  });

  /// Converts a `Map<String, dynamic>` to a [Release].
  factory Release.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'Release',
      json,
      () => Release(
        id: json['id'] as int,
        appId: json['app_id'] as String,
        version: json['version'] as String,
        flutterRevision: json['flutter_revision'] as String,
        flutterVersion: json['flutter_version'] as String?,
        displayName: json['display_name'] as String?,
        platformStatuses: (json['platform_statuses'] as Map<String, dynamic>?)
            ?.map(
              (key, value) => MapEntry(
                ReleasePlatform.fromJson(key),
                ReleaseStatus.fromJson(value as String),
              ),
            ),
        platforms: (json['platforms'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(
            ReleasePlatform.fromJson(key),
            ReleasePlatformDetails.fromJson(value as Map<String, dynamic>),
          ),
        ),
        createdAt: DateTime.parse(json['created_at'] as String),
        updatedAt: DateTime.parse(json['updated_at'] as String),
        notes: json['notes'] as String?,
        flutterRevisionIssue: FlutterRevisionIssue.maybeFromJson(
          json['flutter_revision_issue'] as Map<String, dynamic>?,
        ),
        supportsAssets: (json['supports_assets'] as bool?) ?? false,
        patchGroups:
            (json['patch_groups'] as List?)?.cast<String>() ?? const [],
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static Release? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return Release.fromJson(json);
  }

  /// The ID of the release.
  final int id;

  /// The ID of the app.
  final String appId;

  /// The version of the release.
  final String version;

  /// The Flutter revision used to create the release.
  final String flutterRevision;

  /// The Flutter version used to create the release. Optional
  /// because it was added later; older releases do not have it.
  final String? flutterVersion;

  /// The display name for the release.
  final String? displayName;

  /// The status of the release for each platform. Deprecated: read
  /// `platforms`, which carries the same statuses with each platform's
  /// signing. Still sent, for CLIs that predate `platforms`.
  @deprecated
  final Map<ReleasePlatform, ReleaseStatus>? platformStatuses;

  /// The release on each platform it has been released to: that
  /// platform's status and signing.
  final Map<ReleasePlatform, ReleasePlatformDetails> platforms;

  /// The date and time the release was created.
  final DateTime createdAt;

  /// The date and time the release was last updated.
  final DateTime updatedAt;

  /// Freeform notes associated with the release, if any.
  final String? notes;

  /// A known problem with the Flutter revision a release was built on,
  /// which Shorebird marked bad. Absent from a release whose revision has
  /// no mark. A mark names the platforms it affects; a release on none of
  /// them is not affected.
  final FlutterRevisionIssue? flutterRevisionIssue;

  /// Whether over-the-air Flutter asset patching is enabled for this
  /// release.
  final bool supportsAssets;

  /// Names of the patch groups this release belongs to, sorted
  /// alphabetically.
  final List<String> patchGroups;

  /// Converts a [Release] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'app_id': appId,
      'version': version,
      'flutter_revision': flutterRevision,
      'flutter_version': ?flutterVersion,
      'display_name': ?displayName,
      'platform_statuses': ?platformStatuses?.map(
        (key, value) => MapEntry(key.toJson(), value.toJson()),
      ),
      'platforms': platforms.map(
        (key, value) => MapEntry(key.toJson(), value.toJson()),
      ),
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      'notes': ?notes,
      'flutter_revision_issue': ?flutterRevisionIssue?.toJson(),
      'supports_assets': supportsAssets,
      'patch_groups': patchGroups,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    appId,
    version,
    flutterRevision,
    flutterVersion,
    displayName,
    mapHash(platformStatuses),
    mapHash(platforms),
    createdAt,
    updatedAt,
    notes,
    flutterRevisionIssue,
    supportsAssets,
    listHash(patchGroups),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Release &&
        id == other.id &&
        appId == other.appId &&
        version == other.version &&
        flutterRevision == other.flutterRevision &&
        flutterVersion == other.flutterVersion &&
        displayName == other.displayName &&
        mapsEqual(platformStatuses, other.platformStatuses) &&
        mapsEqual(platforms, other.platforms) &&
        createdAt == other.createdAt &&
        updatedAt == other.updatedAt &&
        notes == other.notes &&
        flutterRevisionIssue == other.flutterRevisionIssue &&
        supportsAssets == other.supportsAssets &&
        listsEqual(patchGroups, other.patchGroups);
  }
}

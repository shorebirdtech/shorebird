import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release.dart';

/// {@template patch_group}
/// A release-level patch group within an app.
/// {@endtemplate}
@immutable
class PatchGroup {
  /// {@macro patch_group}
  const PatchGroup({
    required this.id,
    required this.appId,
    required this.name,
    required this.createdAt,
    required this.releases,
    this.notes,
  });

  /// Converts a `Map<String, dynamic>` to a [PatchGroup].
  factory PatchGroup.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'PatchGroup',
      json,
      () => PatchGroup(
        id: json['id'] as int,
        appId: json['app_id'] as String,
        name: json['name'] as String,
        notes: json['notes'] as String?,
        createdAt: DateTime.parse(json['created_at'] as String),
        releases: (json['releases'] as List)
            .map<Release>((e) => Release.fromJson(e as Map<String, dynamic>))
            .toList(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static PatchGroup? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return PatchGroup.fromJson(json);
  }

  /// The ID of the patch group.
  final int id;

  /// The ID of the app that owns the patch group.
  final String appId;

  /// The unique name of the patch group within the app.
  final String name;

  /// Optional notes associated with the patch group.
  final String? notes;

  /// The date and time the patch group was created.
  final DateTime createdAt;

  /// Releases belonging to this patch group.
  final List<Release> releases;

  /// Converts a [PatchGroup] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'app_id': appId,
      'name': name,
      'notes': ?notes,
      'created_at': createdAt.toUtc().toIso8601String(),
      'releases': releases.map((e) => e.toJson()).toList(),
    };
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    appId,
    name,
    notes,
    createdAt,
    listHash(releases),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchGroup &&
        id == other.id &&
        appId == other.appId &&
        name == other.name &&
        notes == other.notes &&
        createdAt == other.createdAt &&
        listsEqual(releases, other.releases);
  }
}

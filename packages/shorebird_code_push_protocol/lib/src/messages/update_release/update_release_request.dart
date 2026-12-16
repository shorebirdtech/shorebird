import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';
import 'package:shorebird_code_push_protocol/src/models/release_status.dart';

/// {@template update_release_request}
/// The request body for PATCH /apps/{appId}/releases/{releaseId}.
/// {@endtemplate}
@immutable
class UpdateReleaseRequest {
  /// {@macro update_release_request}
  const UpdateReleaseRequest({
    this.status,
    this.platform,
    this.metadata,
    this.notes,
    this.patchGroups,
  });

  /// Converts a `Map<String, dynamic>` to a [UpdateReleaseRequest].
  factory UpdateReleaseRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'UpdateReleaseRequest',
      json,
      () => UpdateReleaseRequest(
        status: ReleaseStatus.maybeFromJson(json['status'] as String?),
        platform: ReleasePlatform.maybeFromJson(json['platform'] as String?),
        metadata: json['metadata'] as Map<String, dynamic>?,
        notes: json['notes'] as String?,
        patchGroups: (json['patch_groups'] as List?)?.cast<String>(),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static UpdateReleaseRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return UpdateReleaseRequest.fromJson(json);
  }

  /// The desired status of the release. If provided, [platform] must also be
  /// provided If null, the status will not be updated.
  final ReleaseStatus? status;

  /// The platform of the release. If provided, [status] must also be
  /// provided.
  final ReleasePlatform? platform;

  /// Additional information about the command that was run to
  /// update the release and the environment it was run in.
  final Map<String, dynamic>? metadata;

  /// Notes about the release. This is a free-form field that can be used to
  /// store additional information about the release. If null, the notes will
  /// not be updated.
  final String? notes;

  /// Optional patch group names to attach to the release. If null or empty,
  /// patch group membership is not modified.
  final List<String>? patchGroups;

  /// Converts a [UpdateReleaseRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'status': ?status?.toJson(),
      'platform': ?platform?.toJson(),
      'metadata': ?metadata,
      'notes': ?notes,
      'patch_groups': ?patchGroups,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    status,
    platform,
    mapHash(metadata),
    notes,
    listHash(patchGroups),
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateReleaseRequest &&
        status == other.status &&
        platform == other.platform &&
        mapsEqual(metadata, other.metadata) &&
        notes == other.notes &&
        listsEqual(patchGroups, other.patchGroups);
  }
}

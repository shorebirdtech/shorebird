import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template update_build_run_request}
/// The request body for PATCH /apps/{appId}/runs/{buildRunId}.
/// {@endtemplate}
@immutable
class UpdateBuildRunRequest {
  /// {@macro update_build_run_request}
  const UpdateBuildRunRequest({
    required this.releaseId,
  });

  /// Converts a `Map<String, dynamic>` to a [UpdateBuildRunRequest].
  factory UpdateBuildRunRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'UpdateBuildRunRequest',
      json,
      () => UpdateBuildRunRequest(
        releaseId: json['release_id'] as int,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static UpdateBuildRunRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return UpdateBuildRunRequest.fromJson(json);
  }

  /// The release the run's build was published as.
  final int releaseId;

  /// Converts a [UpdateBuildRunRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'release_id': releaseId,
    };
  }

  @override
  int get hashCode => releaseId.hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateBuildRunRequest && releaseId == other.releaseId;
  }
}

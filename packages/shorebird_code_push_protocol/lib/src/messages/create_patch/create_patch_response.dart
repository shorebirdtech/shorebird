// Spec descriptions copy prose verbatim into dartdoc, where `[x]`
// inside a sentence (placeholder text, ALL_CAPS tokens, license
// templates) is parsed as a symbol reference even when no such
// symbol exists. Suppress file-locally so the lint stays live
// elsewhere; spec authors do not always escape brackets.
// ignore_for_file: comment_references
import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/patch_link.dart';

/// {@template create_patch_response}
/// The response body for POST /apps/{appId}/patches. Deliberately
/// narrower than [Patch]: a freshly-created patch has no `notes`
/// yet (those are set via PATCH /.../{patchId}), so this endpoint
/// exposes only the identifiers the client needs to upload
/// artifacts.
/// {@endtemplate}
@immutable
class CreatePatchResponse {
  /// {@macro create_patch_response}
  const CreatePatchResponse({
    required this.id,
    required this.number,
    this.created,
    this.link,
    this.supportsAssets = false,
  });

  /// Converts a `Map<String, dynamic>` to a [CreatePatchResponse].
  factory CreatePatchResponse.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CreatePatchResponse',
      json,
      () => CreatePatchResponse(
        id: json['id'] as int,
        number: json['number'] as int,
        created: json['created'] as bool?,
        link: PatchLink.maybeFromJson(json['link'] as Map<String, dynamic>?),
        supportsAssets: (json['supports_assets'] as bool?) ?? false,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreatePatchResponse? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return CreatePatchResponse.fromJson(json);
  }

  /// The unique patch identifier.
  final int id;

  /// The patch number. A larger number equates to a newer patch.
  final int number;

  /// False when the server returned this platform's unfinished patch
  /// from an earlier request with the same `link_key` instead of
  /// creating one. Absent from servers that predate linking.
  /// Unstable: this may change shape until patch linking ships.
  final bool? created;

  /// What linking did for a created patch. Absent from servers that
  /// predate linking.
  /// Unstable: this may change shape until patch linking ships.
  final PatchLink? link;

  /// Whether over-the-air Flutter asset patching is enabled for this
  /// patch's release.
  final bool supportsAssets;

  /// Converts a [CreatePatchResponse] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'number': number,
      'created': ?created,
      'link': ?link?.toJson(),
      'supports_assets': supportsAssets,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    number,
    created,
    link,
    supportsAssets,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreatePatchResponse &&
        id == other.id &&
        number == other.number &&
        created == other.created &&
        link == other.link &&
        supportsAssets == other.supportsAssets;
  }
}

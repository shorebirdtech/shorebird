// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CreatePatchAssetUploadsResponse', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = CreatePatchAssetUploadsResponse(
        uploads: <PatchAssetBlobUpload>[
          PatchAssetBlobUpload(
            hash: 'example',
            url: 'example',
            uploadMethod: ArtifactUploadMethod.multipart,
          ),
        ],
      );
      final parsed = CreatePatchAssetUploadsResponse.maybeFromJson(
        instance.toJson(),
      )!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(CreatePatchAssetUploadsResponse.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () =>
            CreatePatchAssetUploadsResponse.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

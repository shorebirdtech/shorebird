// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CreatePatchAssetUploadsRequest', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = CreatePatchAssetUploadsRequest(
        blobs: <PatchAssetBlobUploadRequest>[
          PatchAssetBlobUploadRequest(hash: 'example', size: 0),
        ],
      );
      final parsed = CreatePatchAssetUploadsRequest.maybeFromJson(
        instance.toJson(),
      )!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(CreatePatchAssetUploadsRequest.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () => CreatePatchAssetUploadsRequest.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

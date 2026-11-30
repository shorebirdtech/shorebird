// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CommitPatchAssetManifestRequest', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = CommitPatchAssetManifestRequest(
        assets: {
          'key': PatchAssetManifestEntry(
            hash: 'example',
            size: 0,
            encoding: 'example',
          ),
        },
      );
      final parsed = CommitPatchAssetManifestRequest.maybeFromJson(
        instance.toJson(),
      )!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(CommitPatchAssetManifestRequest.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () =>
            CommitPatchAssetManifestRequest.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

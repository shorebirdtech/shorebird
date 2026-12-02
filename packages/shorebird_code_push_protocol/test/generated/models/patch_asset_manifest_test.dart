// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('PatchAssetManifest', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = PatchAssetManifest(
        manifestUrl: 'example',
        blobBaseUrl: 'example',
        hash: 'example',
      );
      final parsed = PatchAssetManifest.maybeFromJson(instance.toJson())!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(PatchAssetManifest.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () => PatchAssetManifest.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('SetPatchGroupRolloutResponse', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = SetPatchGroupRolloutResponse(
        patchIds: <int>[0],
        channel: 'example',
        rolloutBasisPoints: 0,
        releaseVersions: <String>['example'],
      );
      final parsed = SetPatchGroupRolloutResponse.maybeFromJson(
        instance.toJson(),
      )!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(SetPatchGroupRolloutResponse.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () => SetPatchGroupRolloutResponse.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

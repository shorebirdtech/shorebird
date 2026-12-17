// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('RollforwardPatchGroupResponse', () {
    test('round-trips via maybeFromJson/toJson', () {
      const instance = RollforwardPatchGroupResponse(
        patchIds: <int>[0],
        isRolledBack: false,
        releaseVersions: <String>['example'],
      );
      final parsed = RollforwardPatchGroupResponse.maybeFromJson(
        instance.toJson(),
      )!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(RollforwardPatchGroupResponse.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () => RollforwardPatchGroupResponse.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

// GENERATED — do not hand-edit.
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('GetPatchGroupsResponse', () {
    test('round-trips via maybeFromJson/toJson', () {
      final instance = GetPatchGroupsResponse(
        patchGroups: <PatchGroup>[
          PatchGroup(
            id: 0,
            appId: 'example',
            name: 'example',
            createdAt: DateTime.utc(2024),
            releases: <Release>[
              Release(
                id: 0,
                appId: 'example',
                version: 'example',
                flutterRevision: 'example',
                platforms: const {
                  ReleasePlatform.android: ReleasePlatformDetails(
                    status: ReleaseStatus.draft,
                  ),
                },
                createdAt: DateTime.utc(2024),
                updatedAt: DateTime.utc(2024),
              ),
            ],
          ),
        ],
      );
      final parsed = GetPatchGroupsResponse.maybeFromJson(instance.toJson())!;
      expect(parsed, equals(instance));
      expect(parsed.hashCode, equals(instance.hashCode));
    });

    test('maybeFromJson returns null on null input', () {
      expect(GetPatchGroupsResponse.maybeFromJson(null), isNull);
    });

    test('maybeFromJson throws FormatException on invalid input', () {
      expect(
        () => GetPatchGroupsResponse.maybeFromJson(<String, dynamic>{}),
        throwsFormatException,
      );
    });
  });
}

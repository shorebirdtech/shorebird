import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:test/test.dart';

import '../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(AssetPatchPlanner, () {
    const planner = AssetPatchPlanner();
    Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));
    String sha256Of(List<int> b) => crypto.sha256.convert(b).toString();

    test('resolves via scoped ref and exposes constants', () {
      expect(
        runScoped(() => assetPatchPlanner, values: {assetPatchPlannerRef}),
        isA<AssetPatchPlanner>(),
      );
      expect(defaultMaxAssetBytes, 104857600);
      expect(poisonAssetKeys, {
        'AssetManifest.json',
        'AssetManifest.bin',
        'AssetManifest.bin.json',
        'FontManifest.json',
        'NOTICES.Z',
      });
    });

    group('when no patchable assets changed', () {
      test('returns empty plan for identical or removed assets', () {
        final plan = planner.plan(
          releaseAssets: {'a': bytesOf('1'), 'removed': bytesOf('old')},
          patchAssets: {'a': bytesOf('1')},
        );
        expect(plan.entries, isEmpty);
        expect(plan.blobs, isEmpty);
        expect(plan.poisonKeys, isEmpty);
        expect(plan.executableAssets, isEmpty);
        expect(plan.totalBytes, 0);
        expect(plan.exceedsMaxBytes, isFalse);
      });
    });

    group('when poison keys and patchable assets change', () {
      test('splits the 5 poison keys from content-addressed entries', () {
        final plan = planner.plan(
          releaseAssets: {'AssetManifest.json': bytesOf('a1')},
          patchAssets: {
            for (final key in poisonAssetKeys) key: bytesOf('new-$key'),
            'assets/Nested/NOTICES.Z': bytesOf('ok'),
          },
        );
        expect(plan.poisonKeys, poisonAssetKeys);
        expect(plan.entries.keys, ['assets/Nested/NOTICES.Z']);
        expect(plan.totalBytes, 2);
      });

      test('splits changed executable code from uploads', () {
        final elf = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0]);
        final plan = planner.plan(
          releaseAssets: {
            'assets/unchanged.so': bytesOf('same'),
            'assets/data.bin': bytesOf('old'),
          },
          patchAssets: {
            'assets/unchanged.so': bytesOf('same'),
            'assets/libflutter.so': bytesOf('lib'),
            'assets/data.bin': elf,
            'assets/Foo.framework/Foo': bytesOf('fw'),
            'assets/logo.png': bytesOf('png'),
          },
        );
        expect(plan.executableAssets, {
          'assets/Foo.framework/Foo': 'it is inside an Apple framework bundle',
          'assets/data.bin': 'it is an ELF binary (native code)',
          'assets/libflutter.so': 'its .so extension marks a native library',
        });
        expect(plan.entries.keys, ['assets/logo.png']);
        expect(plan.blobs, hasLength(1));
        expect(plan.totalBytes, 3);
      });

      test('never uploads the bundled shorebird.yaml', () {
        final plan = planner.plan(
          releaseAssets: {'shorebird.yaml': bytesOf('app_id: a')},
          patchAssets: {
            'shorebird.yaml': bytesOf('app_id: a\nrelease_version: 1.0.0+1'),
            'assets/shorebird.yaml': bytesOf('a project asset'),
          },
        );
        expect(plan.poisonKeys, isEmpty);
        expect(plan.entries.keys, ['assets/shorebird.yaml']);
      });

      test('returns no entries when shorebird.yaml is the only change', () {
        final plan = planner.plan(
          releaseAssets: {'a': bytesOf('1')},
          patchAssets: {'a': bytesOf('1'), 'shorebird.yaml': bytesOf('new')},
        );
        expect(plan.entries, isEmpty);
        expect(plan.blobs, isEmpty);
        expect(plan.totalBytes, 0);
      });

      test('deduplicates identical changed blobs against maxBytes cap', () {
        final shared = Uint8List(1024)..fillRange(0, 8, 0xab);
        final sharedHash = sha256Of(shared);
        final font = bytesOf('repacked-font');
        final plan = planner.plan(
          releaseAssets: {'fonts/Icons.otf': bytesOf('orig-font')},
          patchAssets: {
            'fonts/Icons.otf': font,
            'assets/b.bin': shared,
            'assets/a.bin': Uint8List.fromList(shared),
          },
          maxBytes: shared.length + font.length,
        );
        expect(plan.entries.keys, [
          'assets/a.bin',
          'assets/b.bin',
          'fonts/Icons.otf',
        ]);
        expect(plan.entries['assets/a.bin'], (
          key: 'assets/a.bin',
          sha256: sharedHash,
          size: shared.length,
        ));
        expect(plan.entries['assets/b.bin']?.sha256, sharedHash);
        expect(plan.blobs, hasLength(2));
        expect(plan.totalBytes, shared.length + font.length);
        expect(plan.exceedsMaxBytes, isFalse);
        expect(() => plan.blobs.first.bytes[0] = 0, throwsUnsupportedError);
      });

      test('checks maxBytes boundary and defaults to 104857600', () {
        final defaultPlan = planner.plan(
          releaseAssets: const {},
          patchAssets: {'a': Uint8List(1)},
        );
        expect(defaultPlan.maxBytes, defaultMaxAssetBytes);
        expect(defaultPlan.exceedsMaxBytes, isFalse);

        final atCap = planner.plan(
          releaseAssets: const {},
          patchAssets: {'a': Uint8List(16)},
          maxBytes: 16,
        );
        expect(atCap.maxBytes, 16);
        expect(atCap.totalBytes, 16);
        expect(atCap.exceedsMaxBytes, isFalse);

        final overCap = planner.plan(
          releaseAssets: const {},
          patchAssets: {'a': Uint8List(17)},
          maxBytes: 16,
        );
        expect(overCap.maxBytes, 16);
        expect(overCap.totalBytes, 17);
        expect(overCap.exceedsMaxBytes, isTrue);
      });
    });

    group('validation', () {
      test('rejects negative maxBytes and non-canonical keys', () {
        expect(
          () => planner.plan(
            releaseAssets: const {},
            patchAssets: const {},
            maxBytes: -1,
          ),
          throwsArgumentError,
        );
        for (final bad in ['', '/a', 'a/', '../a', './a', 'a//b', r'a\b']) {
          expect(
            () => planner.plan(
              releaseAssets: const {},
              patchAssets: {bad: Uint8List(1)},
            ),
            throwsFormatException,
          );
        }
      });
    });
  });
}

// cspell:words mbtiles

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
        'NativeAssetsManifest.json',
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
        expect(plan.diffEntries, isEmpty);
        expect(plan.ignoredEntries, isEmpty);
        expect(plan.totalBytes, 0);
        expect(plan.exceedsMaxBytes, isFalse);
      });
    });

    group('when poison keys and patchable assets change', () {
      test('splits the 6 poison keys from content-addressed entries', () {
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

      test(
        'skips changed NativeAssetsManifest.json while keeping patchable '
        'assets',
        () {
          final plan = planner.plan(
            releaseAssets: {
              'NativeAssetsManifest.json': bytesOf('{"format-version":[1]}'),
              'assets/logo.png': bytesOf('old-logo'),
            },
            patchAssets: {
              'NativeAssetsManifest.json': bytesOf('{"format-version":[2]}'),
              'assets/NativeAssetsManifest.json': bytesOf('app-asset'),
              'assets/logo.png': bytesOf('new-logo'),
            },
          );
          expect(plan.poisonKeys, {'NativeAssetsManifest.json'});
          expect(plan.entries.keys, [
            'assets/NativeAssetsManifest.json',
            'assets/logo.png',
          ]);
          expect(
            plan.entries.containsKey('NativeAssetsManifest.json'),
            isFalse,
          );
          expect(plan.blobs, hasLength(2));
        },
      );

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

    group('diffEntries and formatting', () {
      test(
        'records added vs modified with releaseSize, patchSize, sizeDelta '
        'sorted largest-first',
        () {
          final plan = planner.plan(
            releaseAssets: {
              'assets/shrunk.png': Uint8List(200),
              'assets/grown.png': Uint8List(100),
              'assets/same_size.bin': bytesOf('aaaa'),
            },
            patchAssets: {
              'assets/shrunk.png': Uint8List(50),
              'assets/grown.png': Uint8List(300),
              'assets/new.png': Uint8List(150),
              'assets/same_size.bin': bytesOf('bbbb'),
            },
          );

          expect(plan.diffEntries, [
            (
              key: 'assets/grown.png',
              changeKind: AssetChangeKind.modified,
              releaseSize: 100,
              patchSize: 300,
              sizeDelta: 200,
            ),
            (
              key: 'assets/new.png',
              changeKind: AssetChangeKind.added,
              releaseSize: null,
              patchSize: 150,
              sizeDelta: 150,
            ),
            (
              key: 'assets/shrunk.png',
              changeKind: AssetChangeKind.modified,
              releaseSize: 200,
              patchSize: 50,
              sizeDelta: -150,
            ),
            (
              key: 'assets/same_size.bin',
              changeKind: AssetChangeKind.modified,
              releaseSize: 4,
              patchSize: 4,
              sizeDelta: 0,
            ),
          ]);
          expect(assetPlanNetDeltaBytes(plan), equals(200));
          expect(formatAssetDiffLines(plan.diffEntries), [
            '  ~ assets/grown.png (300 B, +200 B)',
            '  + assets/new.png (150 B, +150 B)',
            '  ~ assets/shrunk.png (50 B, -150 B)',
            '  ~ assets/same_size.bin (4 B, 0 B)',
          ]);
        },
      );

      test('truncates diff lines after maxEntries with overflow count', () {
        final patchAssets = {
          for (var i = 0; i < 12; i++)
            'assets/f_${i.toString().padLeft(2, '0')}.bin': Uint8List(100 + i),
        };
        final plan = planner.plan(
          releaseAssets: const {},
          patchAssets: patchAssets,
        );
        final lines = formatAssetDiffLines(plan.diffEntries);
        expect(lines, hasLength(11));
        expect(lines.first, contains('assets/f_11.bin'));
        expect(lines.last, equals('  ... and 2 more'));
      });
    });

    group('ignorePatterns', () {
      test('matches *.mbtiles, assets/maps/**, **/, exact paths, and ?', () {
        final plan = planner.plan(
          releaseAssets: {
            'assets/unchanged.mbtiles': bytesOf('same'),
          },
          patchAssets: {
            'assets/unchanged.mbtiles': bytesOf('same'),
            'assets/map.mbtiles': Uint8List(500),
            'assets/maps/us/ca.bin': Uint8List(400),
            'assets/maps_v2/keep.bin': Uint8List(20),
            'assets/large.db': Uint8List(300),
            'assets/deep/nested/skip.pak': Uint8List(250),
            'assets/tile_1.png': Uint8List(100),
            'assets/tile_12.png': Uint8List(30),
            'assets/logo.png': Uint8List(10),
          },
          ignorePatterns: const [
            ' ',
            '*.mbtiles',
            'assets/maps/**',
            'assets/**/skip.pak',
            'assets/large.db',
            'assets/tile_?.png',
          ],
        );

        expect(plan.entries.keys, [
          'assets/logo.png',
          'assets/maps_v2/keep.bin',
          'assets/tile_12.png',
        ]);
        expect(plan.totalBytes, equals(60));
        expect(plan.ignoredEntries, [
          (key: 'assets/map.mbtiles', size: 500),
          (key: 'assets/maps/us/ca.bin', size: 400),
          (key: 'assets/large.db', size: 300),
          (key: 'assets/deep/nested/skip.pak', size: 250),
          (key: 'assets/tile_1.png', size: 100),
        ]);
        expect(
          formatIgnoredAssetsSummary(plan.ignoredEntries),
          equals(
            'Skipped 5 ignored assets (1.51 KB): assets/map.mbtiles, '
            'assets/maps/us/ca.bin, assets/large.db, '
            'assets/deep/nested/skip.pak, assets/tile_1.png',
          ),
        );
        expect(
          formatIgnoredAssetsSummary(plan.ignoredEntries, maxListed: 2),
          equals(
            'Skipped 5 ignored assets (1.51 KB): assets/map.mbtiles, '
            'assets/maps/us/ca.bin, ... and 3 more',
          ),
        );
        expect(
          formatIgnoredAssetsSummary([plan.ignoredEntries.first]),
          equals('Skipped 1 ignored asset (500 B): assets/map.mbtiles'),
        );
      });
    });
  });
}

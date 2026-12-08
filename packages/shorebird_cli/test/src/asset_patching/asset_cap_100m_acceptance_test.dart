import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:args/args.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/android_archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/apple_archive_differ.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:shorebird_cli/src/commands/patch/android_patcher.dart';
import 'package:shorebird_cli/src/commands/patch/patch_command.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();

  File writeZip(Directory dir, String name, Map<String, List<int>> entries) {
    final archive = Archive();
    for (final MapEntry(:key, :value) in entries.entries) {
      archive.addFile(ArchiveFile.bytes(key, value));
    }
    return File(p.join(dir.path, name))
      ..writeAsBytesSync(ZipEncoder().encode(archive));
  }

  group('100 MiB asset cap acceptance', () {
    test('plans 6 MiB payload under default cap and rejects >100 MiB', () {
      const planner = AssetPatchPlanner();

      final sixMiB = planner.plan(
        releaseAssets: const {},
        patchAssets: {'assets/model.bin': Uint8List(6 * 1024 * 1024)},
      );
      expect(sixMiB.exceedsMaxBytes, isFalse);
      expect(sixMiB.totalBytes, 6 * 1024 * 1024);
      expect(sixMiB.maxBytes, defaultMaxAssetBytes);
      expect(sixMiB.maxBytes, 100 * 1024 * 1024);

      final overHundredMiB = planner.plan(
        releaseAssets: const {},
        patchAssets: {'assets/huge.bin': Uint8List(100 * 1024 * 1024 + 1)},
      );
      expect(overHundredMiB.exceedsMaxBytes, isTrue);
      expect(overHundredMiB.totalBytes, 100 * 1024 * 1024 + 1);
      expect(overHundredMiB.maxBytes, defaultMaxAssetBytes);
    });

    test(
      'does not classify flutter_assets binaries as native on Android or Apple',
      () async {
        final tempDir = createSystemTemp();

        const bundledSo = 'base/assets/flutter_assets/assets/lib_embedded.so';
        final releaseAab = writeZip(tempDir, 'release.aab', {
          bundledSo: [1, 2, 3, 4],
        });
        final patchAab = writeZip(tempDir, 'patch.aab', {
          bundledSo: [5, 6, 7, 8],
        });

        const androidDiffer = AndroidArchiveDiffer();
        final androidDiff = await androidDiffer.changedFiles(
          releaseAab.path,
          patchAab.path,
        );

        expect(androidDiffer.isNativeFilePath(bundledSo), isFalse);
        expect(
          androidDiffer.containsPotentiallyBreakingNativeDiffs(androidDiff),
          isFalse,
        );
        expect(
          androidDiffer.containsPotentiallyBreakingAssetDiffs(androidDiff),
          isTrue,
        );

        const bundledFramework =
            'Runner.app/Frameworks/App.framework/flutter_assets/'
            'Frameworks/Sample.framework/Sample';
        final releaseIpa = writeZip(tempDir, 'release.ipa', {
          bundledFramework: [1, 2, 3, 4],
        });
        final patchIpa = writeZip(tempDir, 'patch.ipa', {
          bundledFramework: [5, 6, 7, 8],
        });

        const appleDiffer = AppleArchiveDiffer();
        final appleDiff = await appleDiffer.changedFiles(
          releaseIpa.path,
          patchIpa.path,
        );

        expect(appleDiffer.isNativeFilePath(bundledFramework), isFalse);
        expect(
          appleDiffer.containsPotentiallyBreakingNativeDiffs(appleDiff),
          isFalse,
        );
        expect(
          appleDiffer.containsPotentiallyBreakingAssetDiffs(appleDiff),
          isTrue,
        );
      },
    );

    test(
      'rejects --no-assets and --assets as unknown flags and suppresses '
      'flutter_assets warning when bundleAssets is true',
      () async {
        final tempDir = createSystemTemp();

        const flutterAsset = 'base/assets/flutter_assets/assets/logo.png';
        final releaseZip = writeZip(tempDir, 'release.aab', {
          flutterAsset: [1, 2, 3],
        });
        final patchZip = writeZip(tempDir, 'patch.aab', {
          flutterAsset: [4, 5, 6],
        });

        final logger = MockShorebirdLogger();
        when(() => logger.progress(any())).thenReturn(MockProgress());
        final env = MockShorebirdEnv();
        when(() => env.canAcceptUserInput).thenReturn(false);

        const releaseArtifact = ReleaseArtifact(
          id: 1,
          releaseId: 1,
          arch: 'aab',
          platform: ReleasePlatform.android,
          hash: 'hash',
          size: 100,
          url: 'https://example.com/release.aab',
          canSideload: true,
        );

        final command = PatchCommand();

        expect(
          () => command.argParser.parse(['--no-assets']),
          throwsA(isA<ArgParserException>()),
        );
        expect(
          () => command.argParser.parse(['--assets']),
          throwsA(isA<ArgParserException>()),
        );

        final defaultArgs = command.argParser.parse([]);
        final bundledPatcher = AndroidPatcher(
          argParser: command.argParser,
          argResults: defaultArgs,
          flavor: null,
          target: null,
        )..bundleAssets = true;

        final bundledStatus = await runScoped(
          () => bundledPatcher.assertUnpatchableDiffs(
            releaseArtifact: releaseArtifact,
            releaseArchive: releaseZip,
            patchArchive: patchZip,
          ),
          values: {
            loggerRef.overrideWith(() => logger),
            shorebirdEnvRef.overrideWith(() => env),
            patchDiffCheckerRef.overrideWith(PatchDiffChecker.new),
          },
        );
        expect(bundledStatus.hasAssetChanges, isTrue);
        verifyNever(() => logger.warn(any()));
        verifyNever(() => logger.err(any()));
      },
    );
  });
}

import 'dart:io';

import 'package:collection/collection.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/android_archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/apple_archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/bundle_dependencies.dart';
import 'package:shorebird_cli/src/archive_analysis/file_set_diff.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// Hint shown when a user can bypass a native-diff warning interactively.
const String allowNativeDiffsHint =
    'Warning: Patches do not include native code, and a mismatch between '
    "your Dart code and the release's native code can crash your app. "
    "If you don't understand these native changes, don't ship this patch. "
    'Pass --allow-native-diffs to override this warning for this patch.';

/// Advice shown after listing dependencies whose versions changed: Gradle's
/// standard fixes, with a constraint ready to paste for each library that
/// resolved to a different version than the release's.
String _pinDependenciesHint(List<DependencyVersionChange> changes) {
  final pins = <String>{
    for (final change in changes)
      // A library added or removed since the release can't be pinned back.
      if ((change.oldVersion, change.newVersion) case (final version?, _?))
        // A constraint applies to a module, whatever its classifier.
        _strictPin(change.name.split(':').take(2).join(':'), version),
  };
  const cause =
      "A dependency that resolves to a different version than the release's "
      "is a common cause of DEX changes you didn't make, often because a "
      'plugin asks for a version range.';
  const pinAdvice =
      "To build this patch with the release's versions, add this to your app "
      "module's build file (usually android/app/build.gradle or "
      'build.gradle.kts):';
  const removeBeforeRelease =
      'Remove these lines before your next release: a strict version wins '
      'even over a newer version a plugin requires, without any error.';
  const lockingAdvice =
      "To keep future patches on their release's versions, use Gradle "
      'dependency locking '
      '(https://docs.gradle.org/current/userguide/dependency_locking.html) '
      'and commit the lockfile with each release.';
  const generalAdvice =
      'Pin dependency versions (or use Gradle dependency locking) so patch '
      'builds resolve the same versions as the release.';
  const safeToPass =
      "Patches only contain Dart code, so devices keep running the release's "
      'versions of these libraries. If these version changes explain all of '
      "the differences above and your Dart code doesn't rely on them, it is "
      'safe to pass --allow-native-diffs for this patch.';
  return [
    cause,
    if (pins.isNotEmpty) ...[
      pinAdvice,
      '  dependencies {',
      '    constraints {',
      ...pins,
      '    }',
      '  }',
      removeBeforeRelease,
      lockingAdvice,
    ] else
      generalAdvice,
    safeToPass,
  ].join('\n');
}

String _strictPin(String module, String version) =>
    '      implementation("$module") { version { strictly("$version") } }';

/// Advice shown after listing embedded Apple frameworks whose versions changed.
const String _pinFrameworksHint =
    'A changed framework version is a common cause of native Mach-O changes. '
    'Pin pod and Swift package versions in Podfile.lock / Package.resolved so '
    'patch builds resolve the same versions as the release.\n'
    "Patches only contain Dart code, so devices keep running the release's "
    'versions of these frameworks. If these version changes explain all of '
    "the differences above and your Dart code doesn't rely on them, it is "
    'safe to pass --allow-native-diffs for this patch.';

/// Hint shown when a user can bypass an asset-diff warning interactively.
const String allowAssetDiffsHint =
    'Warning: Asset changes will not be included in this patch. '
    'Pass --allow-asset-diffs to override this warning for this patch.';

/// {@template diff_status}
/// Describes the types of changes that have been detected between a patch
/// and its release.
/// {@endtemplate}
class DiffStatus {
  /// {@macro diff_status}
  const DiffStatus({
    required this.hasAssetChanges,
    required this.hasNativeChanges,
    this.nativeDiffSummary,
    this.nativeFileSetDiff,
  });

  /// Whether the patch contains asset changes.
  final bool hasAssetChanges;

  /// Whether the patch contains native code changes.
  final bool hasNativeChanges;

  /// Privacy-safe aggregate summary of Apple Mach-O native differences, or
  /// `null` when no Mach-O diffs were present.
  final Json? nativeDiffSummary;

  /// Native files that changed since the base release and will be skipped by
  /// this patch, or `null` when no native changes were detected.
  final FileSetDiff? nativeFileSetDiff;
}

/// Formats a compact count summary of native files in [nativeDiff]
/// (e.g. `2 files (1 added, 1 changed)`).
String formatNativeDiffCount(FileSetDiff nativeDiff) {
  final total =
      nativeDiff.addedPaths.length +
      nativeDiff.changedPaths.length +
      nativeDiff.removedPaths.length;
  final noun = total == 1 ? 'file' : 'files';
  final parts = [
    if (nativeDiff.addedPaths.isNotEmpty)
      '${nativeDiff.addedPaths.length} added',
    if (nativeDiff.changedPaths.isNotEmpty)
      '${nativeDiff.changedPaths.length} changed',
    if (nativeDiff.removedPaths.isNotEmpty)
      '${nativeDiff.removedPaths.length} removed',
  ];
  return parts.isEmpty ? '$total $noun' : '$total $noun (${parts.join(', ')})';
}

/// Formats up to [maxPaths] individual native file change lines (`Added`,
/// `Changed`, `Removed`) for display in pre-patch summaries.
List<String> formatNativeDiffLines(
  FileSetDiff nativeDiff, {
  int maxPaths = 10,
  String indent = '  ',
}) {
  final allLines = <String>[
    for (final path in nativeDiff.addedPaths.sorted()) '${indent}Added: $path',
    for (final path in nativeDiff.changedPaths.sorted())
      '${indent}Changed: $path',
    for (final path in nativeDiff.removedPaths.sorted())
      '${indent}Removed: $path',
  ];
  if (allLines.length <= maxPaths) return allLines;
  return [
    ...allLines.take(maxPaths),
    '$indent... and ${allLines.length - maxPaths} more',
  ];
}

/// Formats a readable pre-patch summary of native files that changed since
/// the base release and will be skipped by this patch (waiting for the next
/// store build). Returns an empty string when [nativeDiff] is empty.
String formatPrePatchNativeDiffSummary(
  FileSetDiff nativeDiff, {
  int maxPaths = 10,
  String indent = '  ',
}) {
  if (nativeDiff.isEmpty) return '';
  final header =
      'Skipped native files (${formatNativeDiffCount(nativeDiff)}, '
      'waiting for next store build):';
  final lines = formatNativeDiffLines(
    nativeDiff,
    maxPaths: maxPaths,
    indent: indent,
  );
  return [header, ...lines].join('\n');
}

/// Structured JSON representation of skipped native files for
/// `--dry-run --json`.
Map<String, List<String>> skippedNativeFilesToJson(FileSetDiff nativeDiff) => {
  'added': nativeDiff.addedPaths.sorted(),
  'changed': nativeDiff.changedPaths.sorted(),
  'removed': nativeDiff.removedPaths.sorted(),
};

/// A kind of change a patch can't carry.
enum UnpatchableChange {
  /// Native code changed (Java/Kotlin, Swift/Objective-C, native libraries).
  native(description: 'native code', flag: '--allow-native-diffs'),

  /// Assets changed.
  asset(description: 'assets', flag: '--allow-asset-diffs');

  const UnpatchableChange({required this.description, required this.flag});

  /// What changed, as a customer reads it ("native code", "assets").
  final String description;

  /// The flag that publishes the patch without this change.
  final String flag;
}

/// Thrown when an unpatchable change is detected in an environment where the
/// user cannot be prompted to continue.
class UnpatchableChangeException implements Exception {
  /// Creates an [UnpatchableChangeException] for [changes].
  const UnpatchableChangeException(this.changes, {this.status});

  /// The changes that blocked the patch, in [UnpatchableChange] order.
  final Set<UnpatchableChange> changes;

  /// Every change the check found, including any the patch was allowed.
  final DiffStatus? status;
}

/// Thrown when the user cancels after being prompted to continue.
class UserCancelledException implements Exception {
  /// Creates a [UserCancelledException] for the declined [change].
  const UserCancelledException(this.change, {this.status});

  /// The change the user was asked about.
  final UnpatchableChange change;

  /// Every change the check found, including any the user accepted.
  final DiffStatus? status;
}

/// A reference to a [PatchDiffChecker] instance.
ScopedRef<PatchDiffChecker> patchDiffCheckerRef = create(PatchDiffChecker.new);

/// The [PatchDiffChecker] instance available in the current zone.
PatchDiffChecker get patchDiffChecker => read(patchDiffCheckerRef);

/// {@template patch_verifier}
/// Verifies that a patch can successfully be applied to a release artifact.
/// {@endtemplate}
class PatchDiffChecker {
  /// Checks for differences that could cause issues when applying the
  /// [localArchive] patch to the [releaseArchive].
  Future<DiffStatus> confirmUnpatchableDiffsIfNecessary({
    required File localArchive,
    required File releaseArchive,
    required ArchiveDiffer archiveDiffer,
    required bool allowAssetChanges,
    required bool allowNativeChanges,
    bool bundleAssets = false,
    bool confirmAssetChanges = true,
    bool confirmNativeChanges = true,
    bool showDexDiff = false,
    bool warnOnlyOnNativeDiffsInCi = false,
    String? nativeChangeWarning,
  }) async {
    final progress = logger.progress(
      'Verifying patch can be applied to release',
    );

    final FileSetDiff contentDiffs;
    try {
      contentDiffs = await archiveDiffer.changedFiles(
        releaseArchive.path,
        localArchive.path,
      );
    } on Exception {
      progress.fail();
      rethrow;
    }
    progress.complete();

    final hasAssetChanges = archiveDiffer.containsPotentiallyBreakingAssetDiffs(
      contentDiffs,
    );
    final hasNativeChanges = archiveDiffer
        .containsPotentiallyBreakingNativeDiffs(contentDiffs);

    // Where the CLI can't prompt, a change the user didn't allow fails the
    // patch, so its message is an error, not a warning.
    final canPrompt = shorebirdEnv.canAcceptUserInput;
    final needNativeDiff =
        hasNativeChanges ||
        (contentDiffs is AppleFileSetDiff &&
            contentDiffs.machODiffResults.isNotEmpty);
    final nativeDiff = needNativeDiff
        ? archiveDiffer.nativeFileSetDiff(contentDiffs)
        : null;
    final isNonBlockingNativeDiff =
        hasNativeChanges &&
        confirmNativeChanges &&
        !canPrompt &&
        warnOnlyOnNativeDiffsInCi &&
        contentDiffs is AppleFileSetDiff;
    final nativeDiffSummary =
        contentDiffs is AppleFileSetDiff && nativeDiff != null
        ? contentDiffs.nativeDiffSummary(
            nativeDiff: nativeDiff,
            warnedOnly: isNonBlockingNativeDiff && !allowNativeChanges,
          )
        : null;

    final status = DiffStatus(
      hasAssetChanges: hasAssetChanges,
      hasNativeChanges: hasNativeChanges,
      nativeDiffSummary: nativeDiffSummary,
      nativeFileSetDiff: hasNativeChanges ? nativeDiff : null,
    );
    final hasUnpatchableAssetChanges = bundleAssets
        ? archiveDiffer.containsPotentiallyBreakingAssetDiffs(
            contentDiffs,
            excludeFlutterAssets: true,
          )
        : status.hasAssetChanges;

    // Changes that fail the patch, collected so the error names every flag
    // the user needs rather than one per run.
    final blocked = <UnpatchableChange>{};

    if (status.hasNativeChanges && confirmNativeChanges) {
      final nativeDiffForLog = nativeDiff!;

      const nativeMessage =
          'Your app contains native changes, which cannot be applied with a '
          'patch.';
      if (!allowNativeChanges && !canPrompt && !isNonBlockingNativeDiff) {
        logger.err(nativeMessage);
      } else {
        logger.warn(nativeMessage);
      }
      logger.info(yellow.wrap(nativeDiffForLog.prettyString));

      // Show detailed DEX diff information if available.
      var dexDetailWasHidden = false;
      if (contentDiffs is AndroidFileSetDiff &&
          contentDiffs.dexDiffResults.isNotEmpty) {
        for (final dexPath in nativeDiffForLog.changedPaths.where(
          (p) => p.endsWith('.dex'),
        )) {
          final dexResult = contentDiffs.dexDiffResults[dexPath];
          if (dexResult != null) {
            if (dexResult.hasHiddenCodeDiff) dexDetailWasHidden = true;
            logger.info(
              yellow.wrap(dexResult.describe(showFullCodeDiff: showDexDiff)),
            );
          }
        }
        if (!showDexDiff && dexDetailWasHidden) {
          logger.info(
            yellow.wrap(
              '\nPass --show-dex-diff to see every differing instruction. '
              'That output includes every instruction in full and any '
              'string constants or payload data they carry.',
            ),
          );
        }
      }

      // Show detailed ELF (.so) diff information if available.
      if (contentDiffs is AndroidFileSetDiff &&
          contentDiffs.elfDiffResults.isNotEmpty) {
        for (final elfPath in nativeDiffForLog.changedPaths.where(
          (p) => p.endsWith('.so'),
        )) {
          final elfResult = contentDiffs.elfDiffResults[elfPath];
          if (elfResult != null) {
            logger.info(
              yellow.wrap(elfResult.describe(showFullCodeDiff: showDexDiff)),
            );
          }
        }
      }

      // Name the dependencies whose versions moved, which usually explains a
      // DEX change the developer didn't make.
      if (contentDiffs is AndroidFileSetDiff &&
          contentDiffs.dependencyVersionChanges.isNotEmpty) {
        logger.info(
          yellow.wrap(
            [
              '\nDependency versions differ from the release:',
              for (final change in contentDiffs.dependencyVersionChanges)
                '  ${change.describe()}',
              _pinDependenciesHint(contentDiffs.dependencyVersionChanges),
            ].join('\n'),
          ),
        );
      }

      // Show detailed Mach-O diff information if available.
      if (contentDiffs is AppleFileSetDiff &&
          contentDiffs.machODiffResults.isNotEmpty) {
        for (final machOPath in nativeDiffForLog.changedPaths) {
          final machOResult = contentDiffs.machODiffResults[machOPath];
          if (machOResult != null) {
            logger.info(
              yellow.wrap(
                machOResult.describe(showFullCodeDiff: showDexDiff),
              ),
            );
          }
        }
      }

      // Name the embedded frameworks whose versions moved between the release
      // and the patch.
      if (contentDiffs is AppleFileSetDiff &&
          contentDiffs.frameworkVersionChanges.isNotEmpty) {
        logger.info(
          yellow.wrap(
            [
              '\nFramework versions differ from the release:',
              for (final change in contentDiffs.frameworkVersionChanges)
                '  ${change.describe()}',
              _pinFrameworksHint,
            ].join('\n'),
          ),
        );
      }

      logger.info(
        yellow.wrap(
          '''

If you don't know why you're seeing this, visit our troubleshooting page at ${nativeChangesTroubleshootingUrl.toLink()}''',
        ),
      );

      if (nativeChangeWarning != null) {
        logger.warn(nativeChangeWarning);
      }

      if (!allowNativeChanges) {
        if (!canPrompt) {
          if (isNonBlockingNativeDiff) {
            logger.warn(
              'Continuing without prompting because Apple native diffs are '
              'currently warn-only in non-interactive environments. '
              'Verify that your Dart code does not rely on these native '
              'changes.',
            );
          } else {
            blocked.add(UnpatchableChange.native);
          }
        } else if (!logger.confirm(
          'Continue anyway?',
          hint: allowNativeDiffsHint,
        )) {
          throw UserCancelledException(
            UnpatchableChange.native,
            status: status,
          );
        }
      }
    }

    if (hasUnpatchableAssetChanges && confirmAssetChanges) {
      const assetMessage =
          'Your app contains asset changes, which will not be included in the '
          'patch.';
      if (!allowAssetChanges && !canPrompt) {
        logger.err(assetMessage);
      } else {
        logger.warn(assetMessage);
      }
      logger.info(
        yellow.wrap(
          archiveDiffer
              .assetsFileSetDiff(
                contentDiffs,
                excludeFlutterAssets: bundleAssets,
              )
              .prettyString,
        ),
      );

      final diffs = await archiveDiffer.availableAssetDiffs(
        fileSetDiff: contentDiffs,
        oldArchivePath: releaseArchive.path,
        newArchivePath: localArchive.path,
      );
      if (diffs.isNotEmpty) {
        logger.info(diffs);
      }

      logger.info(
        yellow.wrap(
          '''

If you don't know why you're seeing this, visit our troubleshooting page at ${assetChangesTroubleshootingUrl.toLink()}''',
        ),
      );

      if (!allowAssetChanges) {
        if (!canPrompt) {
          blocked.add(UnpatchableChange.asset);
        } else if (!logger.confirm(
          'Continue anyway?',
          hint: allowAssetDiffsHint,
        )) {
          throw UserCancelledException(
            UnpatchableChange.asset,
            status: status,
          );
        }
      }
    }

    if (blocked.isNotEmpty) {
      throw UnpatchableChangeException(blocked, status: status);
    }

    return status;
  }
}

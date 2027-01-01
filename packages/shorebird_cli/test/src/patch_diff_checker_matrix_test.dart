// cspell:words adrp cstring movz plist proguard xcarchive
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:macho/macho.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_differ.dart';
import 'package:shorebird_cli/src/asset_patching/asset_extractor.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/patch/apple_patcher_mixin.dart';
import 'package:shorebird_cli/src/commands/patch/patcher.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

enum _NativeDiffKind { none, realCode, layoutNoise, nonAppleNative }

enum _ConfirmPolicy { acceptAll, declineAll, acceptNativeDeclineAsset }

class _StubArchiveDiffer extends ArchiveDiffer {
  const _StubArchiveDiffer(this._diff, {this.throwOnChangedFiles = false});

  final FileSetDiff _diff;
  final bool throwOnChangedFiles;

  @override
  Future<FileSetDiff> changedFiles(String oldPath, String newPath) async {
    if (throwOnChangedFiles) {
      throw const FileSystemException('corrupt archive');
    }
    return _diff;
  }

  @override
  Future<String> availableAssetDiffs({
    required FileSetDiff fileSetDiff,
    required String oldArchivePath,
    required String newArchivePath,
  }) async => '';

  @override
  bool isAssetFilePath(String filePath) =>
      filePath.startsWith('assets/') ||
      filePath.endsWith('/Assets.car') ||
      filePath.contains('/flutter_assets/');

  @override
  bool isDartFilePath(String filePath) => false;

  @override
  bool isNativeFilePath(String filePath) => filePath.startsWith('native/');
}

/// Minimal [Patcher] harness to exercise real [Patcher.allowAssetDiffs] and
/// [AppleLockFilesPatcherMixin.assertUnpatchableDiffs] without running
/// external build tools.
class _HarnessApplePatcher extends Patcher
    with ApplePatcherMixin, AppleLockFilesPatcherMixin {
  _HarnessApplePatcher({
    required super.argResults,
    required super.argParser,
    required super.flavor,
    required super.target,
    required this.releaseType,
    required this.localPodfileLockHash,
  });

  @override
  final ReleaseType releaseType;

  @override
  final String? localPodfileLockHash;

  @override
  String get podfileLockRelativePath => 'ios/Podfile.lock';

  @override
  String get localPackageResolvedHash => ShorebirdEnv.noFileHash;

  @override
  String get packageResolvedRelativePath =>
      ShorebirdEnv.packageResolvedRelativePath('ios');

  @override
  String get localNativePluginsHash => ShorebirdEnv.noFileHash;

  @override
  String get primaryReleaseArtifactArch => 'xcarchive';

  @override
  List<Validator> get applePlatformValidators => const [];

  @override
  Future<File> buildPatchArtifact({String? releaseVersion}) =>
      throw UnimplementedError();

  @override
  Future<Map<Arch, PatchArtifactBundle>> createPatchArtifacts({
    required String appId,
    required int releaseId,
    required File releaseArtifact,
    Directory? supplementDirectory,
  }) => throw UnimplementedError();

  @override
  Future<String> extractReleaseVersionFromArtifact(File artifact) =>
      throw UnimplementedError();
}

const _nativePath = 'native/Runner';
const _secondNativePath = 'native/PluginFramework';
const _assetPath = 'assets/logo.png';
const _flutterAssetPath =
    'Products/Applications/Runner.app/Frameworks/App.framework/'
    'flutter_assets/logo.png';
const _assetsCarPath = 'Products/Applications/Runner.app/Assets.car';
const _nativeMessage =
    'Your app contains native changes, which cannot be applied with a patch.';
const _assetMessage =
    'Your app contains asset changes, which will not be included in the patch.';
const _appleCiWarnOnlyWarning =
    'Continuing without prompting because Apple native diffs are '
    'currently warn-only in non-interactive environments. '
    'Verify that your Dart code does not rely on these native changes.';

const _dataOffsetOnlyCodeDiff = MachOCodeDiff(
  oldRegion: [
    MachOCanonicalInstruction(address: 0, tokens: 'adrp,x8,__DATA,__const+0x0'),
  ],
  newRegion: [
    MachOCanonicalInstruction(
      address: 0,
      tokens: 'adrp,x8,__DATA,__const+0x1000',
    ),
  ],
);

const _realCodeDiff = MachOCodeDiff(
  oldRegion: [MachOCanonicalInstruction(address: 0, tokens: 'MOVZ,x0,#0x1')],
  newRegion: [MachOCanonicalInstruction(address: 0, tokens: 'MOVZ,x0,#0x2')],
);

const _layoutNoiseResult = MachODiffResult(
  differences: [
    MachODifference(
      kind: MachODifferenceKind.dataChanged,
      description: '__DATA,__const changed',
    ),
  ],
);

const _realCodeResult = MachODiffResult(
  differences: [
    MachODifference(
      kind: MachODifferenceKind.functionCodeChanged,
      description: 'Function _foo changed',
      codeDiff: _realCodeDiff,
    ),
  ],
);

FileSetDiff _buildFileSetDiff({
  required _NativeDiffKind nativeKind,
  required bool hasAssetChanges,
}) {
  final changed = {
    if (nativeKind != _NativeDiffKind.none) _nativePath,
    if (hasAssetChanges) _assetPath,
  };
  if (nativeKind == _NativeDiffKind.nonAppleNative) {
    return FileSetDiff(
      addedPaths: const {},
      removedPaths: const {},
      changedPaths: changed,
    );
  }
  return AppleFileSetDiff(
    addedPaths: const {},
    removedPaths: const {},
    changedPaths: changed,
    machODiffResults: {
      if (nativeKind == _NativeDiffKind.realCode) _nativePath: _realCodeResult,
      if (nativeKind == _NativeDiffKind.layoutNoise)
        _nativePath: _layoutNoiseResult,
    },
  );
}

Future<void> _verifyDecisionCase({
  required PatchDiffChecker checker,
  required File localArchive,
  required File releaseArchive,
  required _NativeDiffKind nativeKind,
  required bool confirmNativeChanges,
  required bool warnOnlyOnNativeDiffsInCi,
  required bool hasAsset,
  required bool allowNative,
  required bool allowAsset,
  required bool canPrompt,
  required _ConfirmPolicy confirmPolicy,
}) async {
  final hasNative = nativeKind != _NativeDiffKind.none;
  final label =
      'native=$nativeKind confirmNative=$confirmNativeChanges '
      'warnCi=$warnOnlyOnNativeDiffsInCi asset=$hasAsset '
      'allowNative=$allowNative allowAsset=$allowAsset canPrompt=$canPrompt '
      'policy=$confirmPolicy';

  final logger = MockShorebirdLogger();
  final progress = MockProgress();
  final env = MockShorebirdEnv();
  final promptHints = <String?>[];
  when(() => logger.progress(any())).thenReturn(progress);
  when(() => logger.confirm(any(), hint: any(named: 'hint'))).thenAnswer((inv) {
    promptHints.add(inv.namedArguments[#hint] as String?);
    return switch (confirmPolicy) {
      _ConfirmPolicy.acceptAll => true,
      _ConfirmPolicy.declineAll => false,
      _ConfirmPolicy.acceptNativeDeclineAsset => promptHints.length == 1,
    };
  });
  when(() => env.canAcceptUserInput).thenReturn(canPrompt);

  final differ = _StubArchiveDiffer(
    _buildFileSetDiff(nativeKind: nativeKind, hasAssetChanges: hasAsset),
  );

  final nativeChecked = hasNative && confirmNativeChanges;
  final appleCiWarnOnlyApplies =
      nativeChecked &&
      (nativeKind == _NativeDiffKind.realCode ||
          nativeKind == _NativeDiffKind.layoutNoise) &&
      warnOnlyOnNativeDiffsInCi &&
      !allowNative &&
      !canPrompt;
  final nativeBlocks =
      nativeChecked && !allowNative && !canPrompt && !appleCiWarnOnlyApplies;
  final assetBlocks = hasAsset && !allowAsset && !canPrompt;
  final nativePrompts = nativeChecked && !allowNative && canPrompt;
  final assetPrompts = hasAsset && !allowAsset && canPrompt;

  final nativeAccepted = switch (confirmPolicy) {
    _ConfirmPolicy.acceptAll => true,
    _ConfirmPolicy.declineAll => false,
    _ConfirmPolicy.acceptNativeDeclineAsset => true,
  };
  final assetAccepted = switch (confirmPolicy) {
    _ConfirmPolicy.acceptAll => true,
    _ConfirmPolicy.declineAll => false,
    _ConfirmPolicy.acceptNativeDeclineAsset => !nativePrompts,
  };

  DiffStatus? result;
  Object? thrown;
  try {
    result = await runScoped(
      () => checker.confirmUnpatchableDiffsIfNecessary(
        localArchive: localArchive,
        releaseArchive: releaseArchive,
        archiveDiffer: differ,
        allowAssetChanges: allowAsset,
        allowNativeChanges: allowNative,
        confirmNativeChanges: confirmNativeChanges,
        warnOnlyOnNativeDiffsInCi: warnOnlyOnNativeDiffsInCi,
      ),
      values: {
        loggerRef.overrideWith(() => logger),
        shorebirdEnvRef.overrideWith(() => env),
      },
    );
  } on Object catch (e) {
    thrown = e;
  }

  final nativeCancelled = nativePrompts && !nativeAccepted;
  final assetReached = hasAsset && !nativeCancelled;

  // 1. Outcome, DiffStatus on both return and exception paths, and exact
  //    UnpatchableChange ordering ([native, asset]).
  if (nativeCancelled) {
    expect(
      thrown,
      isA<UserCancelledException>()
          .having((e) => e.change, 'change', UnpatchableChange.native)
          .having((e) => e.status?.hasNativeChanges, 'hasNative', hasNative)
          .having((e) => e.status?.hasAssetChanges, 'hasAsset', hasAsset),
      reason: label,
    );
  } else if (assetPrompts && !assetAccepted) {
    expect(
      thrown,
      isA<UserCancelledException>()
          .having((e) => e.change, 'change', UnpatchableChange.asset)
          .having((e) => e.status?.hasNativeChanges, 'hasNative', hasNative)
          .having((e) => e.status?.hasAssetChanges, 'hasAsset', hasAsset),
      reason: label,
    );
  } else if (nativeBlocks || assetBlocks) {
    final expectedBlocked = [
      if (nativeBlocks) UnpatchableChange.native,
      if (assetBlocks) UnpatchableChange.asset,
    ];
    expect(
      thrown,
      isA<UnpatchableChangeException>()
          .having((e) => e.changes.toList(), 'changes', expectedBlocked)
          .having((e) => e.status?.hasNativeChanges, 'hasNative', hasNative)
          .having((e) => e.status?.hasAssetChanges, 'hasAsset', hasAsset),
      reason: label,
    );
  } else {
    expect(thrown, isNull, reason: label);
    expect(result?.hasNativeChanges, hasNative, reason: label);
    expect(result?.hasAssetChanges, hasAsset, reason: label);
  }

  // 2. Prompt count, order, and exact hint strings (never prompt when
  //    !canPrompt; declining native short-circuits before asset prompt).
  final expectedPromptHints = <String>[
    if (nativePrompts) allowNativeDiffsHint,
    if (assetPrompts && !nativeCancelled) allowAssetDiffsHint,
  ];
  expect(promptHints, expectedPromptHints, reason: label);

  // 3. Log severity: logger.err iff that change blocks; logger.warn iff
  //    reported without blocking; zero errors on succeeding/prompting runs.
  if (nativeChecked && nativeBlocks) {
    verify(() => logger.err(_nativeMessage)).called(1);
    verifyNever(() => logger.warn(_nativeMessage));
  } else if (nativeChecked) {
    verify(() => logger.warn(_nativeMessage)).called(1);
    verifyNever(() => logger.err(_nativeMessage));
  } else {
    verifyNever(() => logger.err(_nativeMessage));
    verifyNever(() => logger.warn(_nativeMessage));
  }

  if (assetReached && assetBlocks) {
    verify(() => logger.err(_assetMessage)).called(1);
    verifyNever(() => logger.warn(_assetMessage));
  } else if (assetReached) {
    verify(() => logger.warn(_assetMessage)).called(1);
    verifyNever(() => logger.err(_assetMessage));
  } else {
    verifyNever(() => logger.err(_assetMessage));
    verifyNever(() => logger.warn(_assetMessage));
  }

  // 4. Warn-only CI relief applies ONLY to Apple native diffs when
  //    confirmNativeChanges && warnOnlyOnNativeDiffsInCi && !allowNative &&
  //    !canPrompt.
  if (appleCiWarnOnlyApplies) {
    verify(() => logger.warn(_appleCiWarnOnlyWarning)).called(1);
  } else {
    verifyNever(() => logger.warn(_appleCiWarnOnlyWarning));
  }

  // 5. Progress always completes cleanly once when changedFiles succeeds.
  verify(progress.complete).called(1);
  verifyNever(progress.fail);
}

ArgParser _buildPatchArgParser() => ArgParser()
  ..addFlag('allow-asset-diffs')
  ..addFlag('allow-native-diffs');

void main() {
  useTempWorkingDirectory();

  final localArchive = File('local.artifact');
  final releaseArchive = File('release.artifact');

  group('PatchDiffChecker exhaustive decision matrix', () {
    test('satisfies all invariants across all 518 combinations', () async {
      final checker = PatchDiffChecker();
      const bools = [false, true];
      var combinations = 0;

      for (final nativeKind in _NativeDiffKind.values) {
        for (final confirmNativeChanges in bools) {
          for (final warnOnlyOnNativeDiffsInCi in bools) {
            for (final hasAsset in bools) {
              for (final allowNative in bools) {
                for (final allowAsset in bools) {
                  for (final canPrompt in bools) {
                    for (final policy in _ConfirmPolicy.values) {
                      // Split policy only differs when both prompts fire.
                      if (policy == _ConfirmPolicy.acceptNativeDeclineAsset &&
                          !(canPrompt &&
                              confirmNativeChanges &&
                              nativeKind != _NativeDiffKind.none &&
                              !allowNative &&
                              hasAsset &&
                              !allowAsset)) {
                        continue;
                      }
                      combinations++;
                      await _verifyDecisionCase(
                        checker: checker,
                        localArchive: localArchive,
                        releaseArchive: releaseArchive,
                        nativeKind: nativeKind,
                        confirmNativeChanges: confirmNativeChanges,
                        warnOnlyOnNativeDiffsInCi: warnOnlyOnNativeDiffsInCi,
                        hasAsset: hasAsset,
                        allowNative: allowNative,
                        allowAsset: allowAsset,
                        canPrompt: canPrompt,
                        confirmPolicy: policy,
                      );
                    }
                  }
                }
              }
            }
          }
        }
      }

      // 4 nativeKinds * 2^6 bools * 2 policies (512) + 6 split-prompt cases.
      expect(combinations, 518);
    });

    test(
      'bundleAssets skips flutter_assets but still checks Assets.car across '
      'all 32 combinations',
      () async {
        final checker = PatchDiffChecker();
        const bools = [false, true];
        var combinations = 0;

        for (final hasFlutterAsset in bools) {
          for (final hasAssetsCar in bools) {
            for (final bundleAssets in bools) {
              for (final allowAsset in bools) {
                for (final canPrompt in bools) {
                  combinations++;
                  final label =
                      'flutterAsset=$hasFlutterAsset assetsCar=$hasAssetsCar '
                      'bundleAssets=$bundleAssets allowAsset=$allowAsset '
                      'canPrompt=$canPrompt';
                  final logger = MockShorebirdLogger();
                  final progress = MockProgress();
                  final env = MockShorebirdEnv();
                  when(() => logger.progress(any())).thenReturn(progress);
                  when(
                    () => logger.confirm(any(), hint: any(named: 'hint')),
                  ).thenReturn(false);
                  when(() => env.canAcceptUserInput).thenReturn(canPrompt);

                  final differ = _StubArchiveDiffer(
                    FileSetDiff(
                      addedPaths: const {},
                      removedPaths: const {},
                      changedPaths: {
                        if (hasFlutterAsset) _flutterAssetPath,
                        if (hasAssetsCar) _assetsCarPath,
                      },
                    ),
                  );

                  final expectedUnpatchable = bundleAssets
                      ? hasAssetsCar
                      : (hasFlutterAsset || hasAssetsCar);
                  final expectedHasAnyAsset = hasFlutterAsset || hasAssetsCar;

                  DiffStatus? result;
                  Object? thrown;
                  try {
                    result = await runScoped(
                      () => checker.confirmUnpatchableDiffsIfNecessary(
                        localArchive: localArchive,
                        releaseArchive: releaseArchive,
                        archiveDiffer: differ,
                        allowAssetChanges: allowAsset,
                        allowNativeChanges: false,
                        bundleAssets: bundleAssets,
                      ),
                      values: {
                        loggerRef.overrideWith(() => logger),
                        shorebirdEnvRef.overrideWith(() => env),
                      },
                    );
                  } on Object catch (e) {
                    thrown = e;
                  }

                  if (expectedUnpatchable && !allowAsset) {
                    if (canPrompt) {
                      expect(
                        thrown,
                        isA<UserCancelledException>().having(
                          (e) => e.change,
                          'change',
                          UnpatchableChange.asset,
                        ),
                        reason: label,
                      );
                    } else {
                      expect(
                        thrown,
                        isA<UnpatchableChangeException>().having(
                          (e) => e.changes,
                          'changes',
                          {UnpatchableChange.asset},
                        ),
                        reason: label,
                      );
                    }
                  } else {
                    expect(thrown, isNull, reason: label);
                    expect(
                      result?.hasAssetChanges,
                      expectedHasAnyAsset,
                      reason: label,
                    );
                  }

                  if (expectedUnpatchable) {
                    if (!allowAsset && !canPrompt) {
                      verify(() => logger.err(_assetMessage)).called(1);
                    } else {
                      verify(() => logger.warn(_assetMessage)).called(1);
                    }
                  } else {
                    verifyNever(() => logger.err(_assetMessage));
                    verifyNever(() => logger.warn(_assetMessage));
                    verifyNever(
                      () => logger.confirm(any(), hint: any(named: 'hint')),
                    );
                  }
                }
              }
            }
          }
        }

        expect(combinations, 32);
      },
    );

    test(
      'confirmAssetChanges: false suppresses prompts and blocks while '
      'reporting hasAssetChanges',
      () async {
        final checker = PatchDiffChecker();
        for (final canPrompt in [false, true]) {
          final logger = MockShorebirdLogger();
          final progress = MockProgress();
          final env = MockShorebirdEnv();
          when(() => logger.progress(any())).thenReturn(progress);
          when(() => env.canAcceptUserInput).thenReturn(canPrompt);

          const differ = _StubArchiveDiffer(
            FileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {_assetPath},
            ),
          );

          final status = await runScoped(
            () => checker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArchive,
              releaseArchive: releaseArchive,
              archiveDiffer: differ,
              allowAssetChanges: false,
              allowNativeChanges: false,
              confirmAssetChanges: false,
            ),
            values: {
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => env),
            },
          );

          expect(status.hasAssetChanges, isTrue);
          verifyNever(() => logger.confirm(any(), hint: any(named: 'hint')));
          verifyNever(() => logger.warn(_assetMessage));
          verifyNever(() => logger.err(_assetMessage));
        }
      },
    );

    test(
      'emits nativeChangeWarning BEFORE interactive prompt and BEFORE CI '
      'block',
      () async {
        final checker = PatchDiffChecker();
        const podfileWarning = 'Your ios/Podfile.lock is different.';

        for (final canPrompt in [false, true]) {
          final events = <String>[];
          final logger = MockShorebirdLogger();
          final progress = MockProgress();
          final env = MockShorebirdEnv();
          when(() => logger.progress(any())).thenReturn(progress);
          when(() => logger.warn(any())).thenAnswer((inv) {
            events.add('warn:${inv.positionalArguments.first}');
          });
          when(
            () => logger.confirm(any(), hint: any(named: 'hint')),
          ).thenAnswer((_) {
            events.add('confirm');
            return false;
          });
          when(() => env.canAcceptUserInput).thenReturn(canPrompt);

          final differ = _StubArchiveDiffer(
            _buildFileSetDiff(
              nativeKind: _NativeDiffKind.realCode,
              hasAssetChanges: false,
            ),
          );

          Object? thrown;
          try {
            await runScoped(
              () => checker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArchive,
                releaseArchive: releaseArchive,
                archiveDiffer: differ,
                allowAssetChanges: false,
                allowNativeChanges: false,
                nativeChangeWarning: podfileWarning,
              ),
              values: {
                loggerRef.overrideWith(() => logger),
                shorebirdEnvRef.overrideWith(() => env),
              },
            );
          } on Object catch (e) {
            thrown = e;
          }

          final warnIdx = events.indexOf('warn:$podfileWarning');
          expect(warnIdx, isNonNegative, reason: 'canPrompt=$canPrompt');
          if (canPrompt) {
            expect(thrown, isA<UserCancelledException>());
            final confirmIdx = events.indexOf('confirm');
            expect(warnIdx, lessThan(confirmIdx));
          } else {
            expect(thrown, isA<UnpatchableChangeException>());
          }
        }
      },
    );

    test(
      'calls progress.fail() and rethrows when changedFiles fails',
      () async {
        final checker = PatchDiffChecker();
        final logger = MockShorebirdLogger();
        final progress = MockProgress();
        final env = MockShorebirdEnv();
        when(() => logger.progress(any())).thenReturn(progress);
        when(() => env.canAcceptUserInput).thenReturn(false);

        const differ = _StubArchiveDiffer(
          FileSetDiff(addedPaths: {}, removedPaths: {}, changedPaths: {}),
          throwOnChangedFiles: true,
        );

        await expectLater(
          () => runScoped(
            () => checker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArchive,
              releaseArchive: releaseArchive,
              archiveDiffer: differ,
              allowAssetChanges: false,
              allowNativeChanges: false,
            ),
            values: {
              loggerRef.overrideWith(() => logger),
              shorebirdEnvRef.overrideWith(() => env),
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        verify(progress.fail).called(1);
      },
    );
  });

  group('AppleFileSetDiff.isLayoutNoiseOnly exhaustive matrix', () {
    test('covers all MachODifferenceKind values x path/framework states', () {
      final variants = <({String name, MachODifference diff, bool allowed})>[
        for (final kind in MachODifferenceKind.values)
          if (kind == MachODifferenceKind.functionCodeChanged) ...[
            (
              name: 'functionCodeChanged(dataOffsetOnly)',
              diff: const MachODifference(
                kind: MachODifferenceKind.functionCodeChanged,
                description: 'offset-only',
                codeDiff: _dataOffsetOnlyCodeDiff,
              ),
              allowed: true,
            ),
            (
              name: 'functionCodeChanged(realCode)',
              diff: const MachODifference(
                kind: MachODifferenceKind.functionCodeChanged,
                description: 'real-code',
                codeDiff: _realCodeDiff,
              ),
              allowed: false,
            ),
            (
              name: 'functionCodeChanged(nullCodeDiff)',
              diff: const MachODifference(
                kind: MachODifferenceKind.functionCodeChanged,
                description: 'no-code-diff',
              ),
              allowed: false,
            ),
          ] else
            (
              name: kind.name,
              diff: MachODifference(kind: kind, description: kind.name),
              allowed:
                  kind == MachODifferenceKind.dataChanged ||
                  kind == MachODifferenceKind.swiftDescriptorChanged,
            ),
      ];

      const bools = [false, true];
      var combinations = 0;

      for (final variant in variants) {
        for (final hasAdded in bools) {
          for (final hasRemoved in bools) {
            for (final hasFrameworkVersionChange in bools) {
              combinations++;
              final nativeDiff = FileSetDiff(
                addedPaths: {if (hasAdded) 'native/Added'},
                removedPaths: {if (hasRemoved) 'native/Removed'},
                changedPaths: const {_nativePath},
              );
              final appleDiff = AppleFileSetDiff(
                addedPaths: nativeDiff.addedPaths,
                removedPaths: nativeDiff.removedPaths,
                changedPaths: nativeDiff.changedPaths,
                machODiffResults: {
                  _nativePath: MachODiffResult(differences: [variant.diff]),
                },
                frameworkVersionChanges: [
                  if (hasFrameworkVersionChange)
                    const DependencyVersionChange(
                      name: 'Foo',
                      oldVersion: '1.0',
                      newVersion: '2.0',
                    ),
                ],
              );

              final expected =
                  variant.allowed &&
                  !hasAdded &&
                  !hasRemoved &&
                  !hasFrameworkVersionChange;
              expect(
                appleDiff.isLayoutNoiseOnly(nativeDiff),
                expected,
                reason:
                    '${variant.name} added=$hasAdded removed=$hasRemoved '
                    'fwChange=$hasFrameworkVersionChange',
              );
            }
          }
        }
      }

      // 25 difference variants * 2^3 = 200 combinations.
      expect(combinations, 200);
    });

    test('multi-binary and multi-difference combinations', () {
      const twoBinaries = FileSetDiff(
        addedPaths: {},
        removedPaths: {},
        changedPaths: {_nativePath, _secondNativePath},
      );
      const dataOffsetResult = MachODiffResult(
        differences: [
          MachODifference(
            kind: MachODifferenceKind.functionCodeChanged,
            description: 'offset-only',
            codeDiff: _dataOffsetOnlyCodeDiff,
          ),
        ],
      );
      const swiftResult = MachODiffResult(
        differences: [
          MachODifference(
            kind: MachODifferenceKind.swiftDescriptorChanged,
            description: '__swift5_types changed',
          ),
        ],
      );
      const emptyResult = MachODiffResult.identical();

      final candidates = <({String name, MachODiffResult? result, bool ok})>[
        (name: 'layoutNoise', result: _layoutNoiseResult, ok: true),
        (name: 'dataOffsetOnly', result: dataOffsetResult, ok: true),
        (name: 'swiftDescriptor', result: swiftResult, ok: true),
        (name: 'realCode', result: _realCodeResult, ok: false),
        (name: 'emptyResult', result: emptyResult, ok: false),
        (name: 'missingResult', result: null, ok: false),
      ];

      var pairs = 0;
      for (final first in candidates) {
        for (final second in candidates) {
          pairs++;
          final diff = AppleFileSetDiff(
            addedPaths: const {},
            removedPaths: const {},
            changedPaths: twoBinaries.changedPaths,
            machODiffResults: {
              if (first.result != null) _nativePath: first.result!,
              if (second.result != null) _secondNativePath: second.result!,
            },
          );
          expect(
            diff.isLayoutNoiseOnly(twoBinaries),
            first.ok && second.ok,
            reason: 'first=${first.name} second=${second.name}',
          );
        }
      }
      expect(pairs, 36);

      // Combined allowed differences in a single binary remain layout-noise.
      const single = FileSetDiff(
        addedPaths: {},
        removedPaths: {},
        changedPaths: {_nativePath},
      );
      const allAllowedTogether = AppleFileSetDiff(
        addedPaths: {},
        removedPaths: {},
        changedPaths: {_nativePath},
        machODiffResults: {
          _nativePath: MachODiffResult(
            differences: [
              MachODifference(
                kind: MachODifferenceKind.dataChanged,
                description: 'data',
              ),
              MachODifference(
                kind: MachODifferenceKind.swiftDescriptorChanged,
                description: 'swift',
              ),
              MachODifference(
                kind: MachODifferenceKind.functionCodeChanged,
                description: 'offset',
                codeDiff: _dataOffsetOnlyCodeDiff,
              ),
            ],
          ),
        },
      );
      expect(allAllowedTogether.isLayoutNoiseOnly(single), isTrue);
    });
  });

  group('AppleLockFilesPatcherMixin exhaustive matrix', () {
    test(
      'gates warnOnlyOnNativeDiffsInCi and logs across all 24 states',
      () async {
        final parser = _buildPatchArgParser();
        const hashes = <String?>[null, 'hash_a', 'hash_b'];
        var combinations = 0;

        for (final releaseHash in <String?>[null, 'hash_a']) {
          for (final localHash in hashes) {
            for (final hasNative in [false, true]) {
              for (final allowNative in [false, true]) {
                combinations++;
                final events = <String>[];
                final logger = MockShorebirdLogger();
                when(() => logger.info(any())).thenAnswer((inv) {
                  events.add('info:${inv.positionalArguments.first}');
                });
                when(() => logger.warn(any())).thenAnswer((inv) {
                  events.add('warn:${inv.positionalArguments.first}');
                });

                final fakeChecker = _RecordingPatchDiffChecker(
                  result: DiffStatus(
                    hasAssetChanges: false,
                    hasNativeChanges: hasNative,
                  ),
                  onCall: () => events.add('confirmUnpatchableDiffs'),
                );

                final argResults = parser.parse([
                  if (allowNative) '--allow-native-diffs',
                ]);
                final patcher = _HarnessApplePatcher(
                  argResults: argResults,
                  argParser: parser,
                  flavor: null,
                  target: null,
                  releaseType: ReleaseType.ios,
                  localPodfileLockHash: localHash,
                );

                final releaseArtifact = ReleaseArtifact(
                  id: 1,
                  releaseId: 1,
                  arch: 'xcarchive',
                  platform: ReleasePlatform.ios,
                  hash: 'release-hash',
                  size: 100,
                  url: 'https://example.com/release.xcarchive',
                  podfileLockHash: releaseHash,
                  canSideload: false,
                );

                final status = await runScoped(
                  () => patcher.assertUnpatchableDiffs(
                    releaseArtifact: releaseArtifact,
                    releaseArchive: releaseArchive,
                    patchArchive: localArchive,
                  ),
                  values: {
                    loggerRef.overrideWith(() => logger),
                    patchDiffCheckerRef.overrideWith(() => fakeChecker),
                  },
                );

                final podfileLockChanged =
                    releaseHash != null && localHash != releaseHash;
                final label =
                    'releaseHash=$releaseHash localHash=$localHash '
                    'hasNative=$hasNative allowNative=$allowNative';

                expect(status.hasNativeChanges, hasNative, reason: label);
                expect(
                  fakeChecker.lastWarnOnlyOnNativeDiffsInCi,
                  !podfileLockChanged,
                  reason: label,
                );
                expect(
                  fakeChecker.lastAllowNativeChanges,
                  allowNative,
                  reason: label,
                );

                if (podfileLockChanged) {
                  expect(
                    fakeChecker.lastNativeChangeWarning,
                    startsWith(
                      localHash == null
                          ? 'This project has no ios/Podfile.lock'
                          : 'Your ios/Podfile.lock is different',
                    ),
                    reason: label,
                  );
                } else {
                  expect(
                    fakeChecker.lastNativeChangeWarning,
                    isNull,
                    reason: label,
                  );
                }

                if (podfileLockChanged && !hasNative) {
                  expect(
                    events.any(
                      (e) => e.startsWith('info:Your ios/Podfile.lock'),
                    ),
                    isTrue,
                    reason: label,
                  );
                  expect(
                    events.any((e) => e.startsWith('warn:')),
                    isFalse,
                    reason: label,
                  );
                } else {
                  expect(events, ['confirmUnpatchableDiffs'], reason: label);
                }
              }
            }
          }
        }

        expect(combinations, 24);
      },
    );
  });

  group('Platform x asset-gating x Patcher.allowAssetDiffs matrix', () {
    test('covers all 7 ReleaseTypes across all 56 flag combinations', () {
      final parser = _buildPatchArgParser();
      const bools = [false, true];
      var combinations = 0;

      for (final releaseType in ReleaseType.values) {
        final extractorSupports = AssetExtractor.supportsReleaseType(
          releaseType,
        );
        for (final releaseSupportsAssets in bools) {
          for (final allowAssetFlag in bools) {
            for (final hasAddToPatch in bools) {
              combinations++;
              final argResults = parser.parse([
                if (allowAssetFlag) '--allow-asset-diffs',
              ]);
              final patcher = _HarnessApplePatcher(
                argResults: argResults,
                argParser: parser,
                flavor: null,
                target: null,
                releaseType: releaseType,
                localPodfileLockHash: null,
              );

              // Mirrors PatchCommand's shouldBundleAssets computation.
              final shouldBundleAssets =
                  releaseSupportsAssets && !hasAddToPatch && extractorSupports;
              patcher.bundleAssets = shouldBundleAssets;

              // Only --allow-asset-diffs bypasses unpatchable asset checks;
              // bundleAssets never does.
              expect(
                patcher.allowAssetDiffs,
                allowAssetFlag,
                reason:
                    'type=$releaseType relAssets=$releaseSupportsAssets '
                    'flag=$allowAssetFlag addToPatch=$hasAddToPatch',
              );
            }
          }
        }
      }

      // 7 release types * 2^3 = 56 combinations.
      expect(combinations, 56);

      // AppleArchiveDiffer treats both Assets.car and flutter_assets as asset
      // paths, but only flutter_assets is bundled when bundleAssets is true.
      const appleDiffer = AppleArchiveDiffer();
      expect(appleDiffer.isAssetFilePath(_assetsCarPath), isTrue);
      expect(appleDiffer.isFlutterAssetFilePath(_assetsCarPath), isFalse);
      expect(appleDiffer.isAssetFilePath(_flutterAssetPath), isTrue);
      expect(appleDiffer.isFlutterAssetFilePath(_flutterAssetPath), isTrue);
      expect(
        appleDiffer.containsPotentiallyBreakingAssetDiffs(
          const FileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {_flutterAssetPath},
          ),
          excludeFlutterAssets: true,
        ),
        isFalse,
      );
      expect(
        appleDiffer.containsPotentiallyBreakingAssetDiffs(
          const FileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {_flutterAssetPath, _assetsCarPath},
          ),
          excludeFlutterAssets: true,
        ),
        isTrue,
      );
      expect(
        appleDiffer.isDartFilePath(
          'Products/Applications/Runner.app/Frameworks/App.framework/App',
        ),
        isTrue,
      );
    });
  });

  group('ArchiveDiffer asset-ignore, shorebird.yaml, and build-properties', () {
    test('containsPotentiallyBreakingAssetDiffs across all 16 file states', () {
      const bools = [false, true];
      var combinations = 0;

      for (final hasAdded in bools) {
        for (final hasRemoved in bools) {
          for (final hasChangedIgnored in bools) {
            for (final hasChangedReal in bools) {
              combinations++;
              final diff = FileSetDiff(
                addedPaths: {if (hasAdded) 'assets/new.png'},
                removedPaths: {if (hasRemoved) 'assets/old.png'},
                changedPaths: {
                  if (hasChangedIgnored) 'assets/AssetManifest.bin',
                  if (hasChangedIgnored) 'assets/AssetManifest.json',
                  if (hasChangedIgnored) 'assets/NOTICES.Z',
                  if (hasChangedReal) 'assets/logo.png',
                },
              );
              const differ = _StubArchiveDiffer(
                FileSetDiff(addedPaths: {}, removedPaths: {}, changedPaths: {}),
              );
              // Removed-only and ignored-file-only diffs are non-breaking.
              final expected = hasAdded || hasChangedReal;
              expect(
                differ.containsPotentiallyBreakingAssetDiffs(diff),
                expected,
                reason:
                    'added=$hasAdded removed=$hasRemoved '
                    'ignored=$hasChangedIgnored real=$hasChangedReal',
              );
            }
          }
        }
      }

      expect(combinations, 16);
    });

    test(
      'shorebirdYamlHash ignores release_version, order, and formatting',
      () {
        final v1 = utf8.encode('app_id: abc\nrelease_version: 1.0.0+1\n');
        final v2 = utf8.encode(
          'release_version: "2.0.0+2"\napp_id: "abc"',
        );
        final differentApp = utf8.encode(
          'app_id: xyz\nrelease_version: 1.0.0+1\n',
        );
        final invalidYaml = utf8.encode(': [not valid yaml');

        expect(
          ArchiveDiffer.shorebirdYamlHash(v1),
          ArchiveDiffer.shorebirdYamlHash(v2),
        );
        expect(
          ArchiveDiffer.shorebirdYamlHash(v1),
          isNot(ArchiveDiffer.shorebirdYamlHash(differentApp)),
        );
        expect(ArchiveDiffer.shorebirdYamlHash(invalidYaml), isNotEmpty);
      },
    );

    test('AndroidArchiveDiffer.canonicalizeBuildProperties handles UUIDs', () {
      final sentryA = Uint8List.fromList(
        utf8.encode(
          '#Mon Jan 01 00:00:00 UTC 2026\n'
          'io.sentry.ProguardUuids=11111111-1111-1111-1111-111111111111\n',
        ),
      );
      final sentryB = Uint8List.fromList(
        utf8.encode(
          '#Tue Jan 02 00:00:00 UTC 2026\n'
          'io.sentry.ProguardUuids=22222222-2222-2222-2222-222222222222\n',
        ),
      );
      final sentryChangedOther = Uint8List.fromList(
        utf8.encode(
          'io.sentry.ProguardUuids=22222222-2222-2222-2222-222222222222\n'
          'extra_key=changed\n',
        ),
      );
      final malformed = Uint8List.fromList(
        utf8.encode('not_a_key_value_line\n'),
      );

      expect(
        AndroidArchiveDiffer.canonicalizeBuildProperties(
          'base/assets/sentry-debug-meta.properties',
          sentryA,
        ),
        AndroidArchiveDiffer.canonicalizeBuildProperties(
          'base/assets/sentry-debug-meta.properties',
          sentryB,
        ),
      );
      expect(
        AndroidArchiveDiffer.canonicalizeBuildProperties(
          'base/assets/sentry-debug-meta.properties',
          sentryA,
        ),
        isNot(
          AndroidArchiveDiffer.canonicalizeBuildProperties(
            'base/assets/sentry-debug-meta.properties',
            sentryChangedOther,
          ),
        ),
      );
      expect(
        AndroidArchiveDiffer.canonicalizeBuildProperties(
          'base/assets/sentry-debug-meta.properties',
          malformed,
        ),
        isNull,
      );
      expect(
        AndroidArchiveDiffer.canonicalizeBuildProperties(
          'base/assets/other.properties',
          sentryA,
        ),
        isNull,
      );
    });
  });
}

class _RecordingPatchDiffChecker extends PatchDiffChecker {
  _RecordingPatchDiffChecker({required this.result, required this.onCall});

  final DiffStatus result;
  final void Function() onCall;
  bool? lastWarnOnlyOnNativeDiffsInCi;
  bool? lastAllowNativeChanges;
  String? lastNativeChangeWarning;

  @override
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
    lastWarnOnlyOnNativeDiffsInCi = warnOnlyOnNativeDiffsInCi;
    lastAllowNativeChanges = allowNativeChanges;
    lastNativeChangeWarning = nativeChangeWarning;
    onCall();
    return result;
  }
}

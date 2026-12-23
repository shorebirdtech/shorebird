// cspell:words adrp libnative Ljava LGreeter methname movz objc posthog
import 'dart:io';

import 'package:dex/dex.dart';
import 'package:elf/elf.dart';
import 'package:http/http.dart' as http;
import 'package:macho/macho.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_analysis.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_differ.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(PatchDiffChecker, () {
    const assetsDiffPrettyString = 'assets diff pretty string';
    const nativeDiffPrettyString = 'native diff pretty string';
    final localArtifact = File('local.artifact');
    final releaseArtifact = File('release.artifact');

    late ArchiveDiffer archiveDiffer;
    late FileSetDiff assetsFileSetDiff;
    late FileSetDiff nativeFileSetDiff;
    late http.Client httpClient;
    late ShorebirdLogger logger;
    late Progress progress;
    late ShorebirdEnv shorebirdEnv;
    late PatchDiffChecker patchDiffChecker;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          httpClientRef.overrideWith(() => httpClient),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(FileSetDiff.empty());
      registerFallbackValue(FakeBaseRequest());
    });

    setUp(() {
      archiveDiffer = MockArchiveDiffer();
      assetsFileSetDiff = MockFileSetDiff();
      nativeFileSetDiff = MockFileSetDiff();
      httpClient = MockHttpClient();
      logger = MockShorebirdLogger();
      progress = MockProgress();
      shorebirdEnv = MockShorebirdEnv();
      patchDiffChecker = PatchDiffChecker();

      when(
        () => archiveDiffer.changedFiles(any(), any()),
      ).thenAnswer((_) async => FileSetDiff.empty());
      when(
        () => archiveDiffer.assetsFileSetDiff(any()),
      ).thenReturn(assetsFileSetDiff);
      when(
        () => archiveDiffer.nativeFileSetDiff(any()),
      ).thenReturn(nativeFileSetDiff);
      when(
        () => archiveDiffer.containsPotentiallyBreakingAssetDiffs(any()),
      ).thenReturn(false);
      when(
        () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
      ).thenReturn(false);
      when(
        () => archiveDiffer.availableAssetDiffs(
          fileSetDiff: any(named: 'fileSetDiff'),
          oldArchivePath: any(named: 'oldArchivePath'),
          newArchivePath: any(named: 'newArchivePath'),
        ),
      ).thenAnswer((_) async => '');

      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
      );

      when(
        () => logger.confirm(any(), hint: any(named: 'hint')),
      ).thenReturn(true);
      when(() => logger.progress(any())).thenReturn(progress);

      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);

      when(
        () => assetsFileSetDiff.prettyString,
      ).thenReturn(assetsDiffPrettyString);
      when(
        () => nativeFileSetDiff.prettyString,
      ).thenReturn(nativeDiffPrettyString);
    });

    group('confirmUnpatchableDiffsIfNecessary', () {
      group('when an archive cannot be read', () {
        setUp(() {
          when(
            () => archiveDiffer.changedFiles(any(), any()),
          ).thenThrow(const FormatException('damaged'));
        });

        test('fails progress and rethrows', () async {
          await expectLater(
            () => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            ),
            throwsA(isA<FormatException>()),
          );

          verify(() => progress.fail()).called(1);
          verifyNever(() => progress.complete());
        });
      });

      group('when native diffs are detected', () {
        setUp(() {
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);
        });

        group('when the diff carries DEX results', () {
          const dexPath = 'base/dex/classes.dex';

          late AndroidFileSetDiff androidFileSetDiff;
          late AndroidFileSetDiff androidFileSetDiffWithLiteral;

          setUp(() {
            androidFileSetDiff = const AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {dexPath},
              dexDiffResults: {
                dexPath: DexDiffResult(
                  differences: [
                    DexDifference(
                      kind: DexDifferenceKind.bytecodeChanged,
                      description:
                          'LGreeter;: bytecode changed in '
                          'LGreeter;.matches(Ljava/lang/String;)Z',
                      codeDiff: DexCodeDiff(
                        oldRegion: [
                          DexCanonicalInstruction(
                            address: 2,
                            tokens: '8302,M:Ljava/lang/String;.equals,32,',
                          ),
                        ],
                        newRegion: [
                          DexCanonicalInstruction(
                            address: 2,
                            tokens:
                                '8302,M:Ljava/lang/String;.equalsIgnoreCase,32,',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              },
            );

            androidFileSetDiffWithLiteral = const AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {dexPath},
              dexDiffResults: {
                dexPath: DexDiffResult(
                  differences: [
                    DexDifference(
                      kind: DexDifferenceKind.bytecodeChanged,
                      description:
                          'LGreeter;: bytecode changed in '
                          'LGreeter;.secret()Ljava/lang/String;',
                      codeDiff: DexCodeDiff(
                        oldRegion: [
                          DexCanonicalInstruction(
                            address: 0,
                            tokens: '26,S:super-secret-token,',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              },
            );

            when(
              () => archiveDiffer.changedFiles(any(), any()),
            ).thenAnswer((_) async => androidFileSetDiff);
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(androidFileSetDiff);
          });

          test('names the method and the differing instructions', () async {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            );

            verify(
              () => logger.info(
                any(
                  that: allOf(
                    contains('LGreeter;.matches(Ljava/lang/String;)Z'),
                    contains('equalsIgnoreCase'),
                  ),
                ),
              ),
            ).called(1);
          });

          test('does not point at the flag when nothing is hidden', () async {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            );

            verifyNever(
              () => logger.info(
                any(that: contains('Pass --show-dex-diff')),
              ),
            );
          });

          test('points at the flag when a literal was redacted', () async {
            when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
              (_) async => androidFileSetDiffWithLiteral,
            );
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(androidFileSetDiffWithLiteral);

            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            );

            verify(
              () => logger.info(
                any(that: contains('Pass --show-dex-diff')),
              ),
            ).called(1);
          });

          test('prints the literal when the flag is passed', () async {
            when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
              (_) async => androidFileSetDiffWithLiteral,
            );
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(androidFileSetDiffWithLiteral);

            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                showDexDiff: true,
              ),
            );

            verify(
              () => logger.info(any(that: contains('super-secret-token'))),
            ).called(1);
            verifyNever(
              () => logger.info(any(that: contains('S:<18 chars>'))),
            );
          });

          test('redacts a string literal on the default path', () async {
            when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
              (_) async => androidFileSetDiffWithLiteral,
            );
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(androidFileSetDiffWithLiteral);

            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            );

            verifyNever(
              () => logger.info(any(that: contains('super-secret-token'))),
            );
            verify(
              () => logger.info(any(that: contains('S:<18 chars>'))),
            ).called(1);
          });

          test('does not point at the flag when it was passed', () async {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                showDexDiff: true,
              ),
            );

            verifyNever(
              () => logger.info(
                any(that: contains('Pass --show-dex-diff')),
              ),
            );
          });
        });

        test('logs warning', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: false,
            ),
          );

          verify(
            () => logger.warn(
              '''Your app contains native changes, which cannot be applied with a patch.''',
            ),
          ).called(1);
          verify(
            () => logger.info(yellow.wrap(nativeDiffPrettyString)),
          ).called(1);
          verify(
            () => logger.info(
              any(
                that: contains(
                  "If you don't know why you're seeing this,",
                ),
              ),
            ),
          ).called(1);
          verifyNever(
            () => logger.info(
              any(that: contains('Dependency versions differ')),
            ),
          );
        });

        test('names dependencies whose versions changed', () async {
          when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
            (_) async => const AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {'base/dex/classes3.dex'},
              dependencyVersionChanges: [
                DependencyVersionChange(
                  name: 'io.branch.sdk.android:library',
                  oldVersion: '5.21.2',
                  newVersion: '5.21.3',
                ),
              ],
            ),
          );

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('Dependency versions differ from the release:'),
                  contains('  io.branch.sdk.android:library 5.21.2 -> 5.21.3'),
                  contains('''
  dependencies {
    constraints {
      implementation("io.branch.sdk.android:library") { version { strictly("5.21.2") } }
    }
  }
Remove these lines before your next release'''),
                  contains('commit the lockfile with each release'),
                  contains('safe to pass --allow-native-diffs for this patch.'),
                ),
              ),
            ),
          ).called(1);
        });

        test('writes one constraint per module, none for an added or '
            'removed library', () async {
          when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
            (_) async => const AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {'base/dex/classes3.dex'},
              dependencyVersionChanges: [
                DependencyVersionChange(
                  name: 'com.example:added',
                  oldVersion: null,
                  newVersion: '1.0.0',
                ),
                DependencyVersionChange(
                  name: 'com.example:removed',
                  oldVersion: '2.0.0',
                  newVersion: null,
                ),
                DependencyVersionChange(
                  name: 'com.posthog:posthog',
                  oldVersion: '6.46.2',
                  newVersion: '6.46.3',
                ),
                DependencyVersionChange(
                  name: 'com.posthog:posthog-android',
                  oldVersion: '3.71.6',
                  newVersion: '3.71.7',
                ),
                DependencyVersionChange(
                  name: 'com.posthog:posthog-android:aar',
                  oldVersion: '3.71.6',
                  newVersion: '3.71.7',
                ),
              ],
            ),
          );

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains('''
    constraints {
      implementation("com.posthog:posthog") { version { strictly("6.46.2") } }
      implementation("com.posthog:posthog-android") { version { strictly("3.71.6") } }
    }'''),
                  isNot(contains('com.example:added")')),
                  isNot(contains('com.example:removed")')),
                ),
              ),
            ),
          ).called(1);
        });

        test('with only added or removed libraries, gives the general '
            'advice', () async {
          when(() => archiveDiffer.changedFiles(any(), any())).thenAnswer(
            (_) async => const AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {'base/dex/classes3.dex'},
              dependencyVersionChanges: [
                DependencyVersionChange(
                  name: 'com.example:added',
                  oldVersion: null,
                  newVersion: '1.0.0',
                ),
                DependencyVersionChange(
                  name: 'com.example:removed',
                  oldVersion: '2.0.0',
                  newVersion: null,
                ),
              ],
            ),
          );

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verify(
            () => logger.info(
              any(
                that: allOf(
                  contains(
                    'Pin dependency versions (or use Gradle dependency '
                    'locking)',
                  ),
                  isNot(contains('constraints {')),
                ),
              ),
            ),
          ).called(1);
        });

        test('names ELF symbol and code diffs for native .so files', () async {
          const soPath = 'base/lib/arm64-v8a/libnative.so';
          const androidDiff = AndroidFileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {soPath},
            elfDiffResults: {
              soPath: ElfDiffResult(
                differences: [
                  ElfDifference(
                    kind: ElfDifferenceKind.functionCodeChanged,
                    description:
                        'Function code changed in '
                        'Java_com_example_Native_compute',
                  ),
                ],
              ),
            },
          );

          when(
            () => archiveDiffer.changedFiles(any(), any()),
          ).thenAnswer((_) async => androidDiff);
          when(
            () => archiveDiffer.nativeFileSetDiff(any()),
          ).thenReturn(androidDiff);

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verify(
            () => logger.info(
              any(
                that: contains(
                  'Function code changed in Java_com_example_Native_compute',
                ),
              ),
            ),
          ).called(1);
        });

        test(
          'points at --show-dex-diff when an ELF literal is hidden',
          () async {
            const soPath = 'base/lib/arm64-v8a/libnative.so';
            const androidDiff = AndroidFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {soPath},
              elfDiffResults: {
                soPath: ElfDiffResult(
                  differences: [
                    ElfDifference(
                      kind: ElfDifferenceKind.functionCodeChanged,
                      description: 'Function code changed in compute',
                      codeDiff: ElfCodeDiff(
                        oldRegion: [
                          ElfCanonicalInstruction(
                            address: 0,
                            tokens: 'adrp,x0,S:elf-secret,',
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              },
            );
            when(
              () => archiveDiffer.changedFiles(any(), any()),
            ).thenAnswer((_) async => androidDiff);
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(androidDiff);

            Future<void> check({required bool showDexDiff}) => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: true,
                showDexDiff: showDexDiff,
              ),
            );

            await check(showDexDiff: false);
            verify(
              () => logger.info(any(that: contains('Pass --show-dex-diff'))),
            ).called(1);
            verifyNever(() => logger.info(any(that: contains('elf-secret'))));

            await check(showDexDiff: true);
            verifyNever(
              () => logger.info(any(that: contains('Pass --show-dex-diff'))),
            );
            verify(
              () => logger.info(any(that: contains('elf-secret'))),
            ).called(1);
          },
        );

        test('prints one hint, after both diffs, when DEX and ELF detail is '
            'hidden', () async {
          const dexPath = 'base/dex/classes.dex';
          const soPath = 'base/lib/arm64-v8a/libnative.so';
          const androidDiff = AndroidFileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {dexPath, soPath},
            dexDiffResults: {
              dexPath: DexDiffResult(
                differences: [
                  DexDifference(
                    kind: DexDifferenceKind.bytecodeChanged,
                    description: 'dex method changed',
                    codeDiff: DexCodeDiff(
                      oldRegion: [
                        DexCanonicalInstruction(
                          address: 0,
                          tokens: '26,S:dex-secret,',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            },
            elfDiffResults: {
              soPath: ElfDiffResult(
                differences: [
                  ElfDifference(
                    kind: ElfDifferenceKind.functionCodeChanged,
                    description: 'elf function changed',
                    codeDiff: ElfCodeDiff(
                      oldRegion: [
                        ElfCanonicalInstruction(
                          address: 0,
                          tokens: 'adrp,x0,S:elf-secret,',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            },
          );
          when(
            () => archiveDiffer.changedFiles(any(), any()),
          ).thenAnswer((_) async => androidDiff);
          when(
            () => archiveDiffer.nativeFileSetDiff(any()),
          ).thenReturn(androidDiff);

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verifyInOrder([
            () => logger.info(any(that: contains('dex method changed'))),
            () => logger.info(any(that: contains('elf function changed'))),
            () => logger.info(any(that: contains('Pass --show-dex-diff'))),
          ]);
          // verifyInOrder consumed one hint; there must be no other.
          verifyNever(
            () => logger.info(any(that: contains('Pass --show-dex-diff'))),
          );
        });

        test('never points at --show-dex-diff for Mach-O diffs', () async {
          const runnerPath = 'Products/Applications/Runner.app/Runner';
          const appleDiff = AppleFileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {runnerPath},
            machODiffResults: {
              runnerPath: MachODiffResult(
                differences: [
                  MachODifference(
                    kind: MachODifferenceKind.functionCodeChanged,
                    description: 'Function code changed in _compute',
                    codeDiff: MachOCodeDiff(
                      oldRegion: [
                        MachOCanonicalInstruction(
                          address: 0,
                          tokens: 'add,x0,x0,S:macho-secret,',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            },
          );
          when(
            () => archiveDiffer.changedFiles(any(), any()),
          ).thenAnswer((_) async => appleDiff);
          when(
            () => archiveDiffer.nativeFileSetDiff(any()),
          ).thenReturn(appleDiff);

          for (final showDexDiff in [false, true]) {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: true,
                // Nothing on Apple passes this; Mach-O output ignores it.
                showDexDiff: showDexDiff,
              ),
            );

            verify(
              () => logger.info(any(that: contains('string(len=12)'))),
            ).called(1);
            verifyNever(
              () => logger.info(any(that: contains('--show-dex-diff'))),
            );
            verifyNever(() => logger.info(any(that: contains('macho-secret'))));
          }
        });

        test(
          'names Mach-O symbol/selector diffs and framework version changes',
          () async {
            const runnerPath = 'Products/Applications/Runner.app/Runner';
            const posthogPath =
                'Products/Applications/Runner.app/Frameworks/PostHog.framework/PostHog';
            const appleDiff = AppleFileSetDiff(
              addedPaths: {},
              removedPaths: {},
              changedPaths: {runnerPath, posthogPath},
              machODiffResults: {
                runnerPath: MachODiffResult(
                  differences: [
                    MachODifference(
                      kind: MachODifferenceKind.functionCodeChanged,
                      description:
                          'Function code changed in _AppDelegate_handleChannel',
                    ),
                  ],
                ),
                posthogPath: MachODiffResult(
                  differences: [
                    MachODifference(
                      kind: MachODifferenceKind.objcSelectorAdded,
                      description:
                          'Objective-C selector added: '
                          'captureEvent:properties:',
                    ),
                  ],
                ),
              },
              frameworkVersionChanges: [
                DependencyVersionChange(
                  name: 'PostHog.framework',
                  oldVersion: '3.71.6',
                  newVersion: '3.71.7',
                ),
              ],
            );

            when(
              () => archiveDiffer.changedFiles(any(), any()),
            ).thenAnswer((_) async => appleDiff);
            when(
              () => archiveDiffer.nativeFileSetDiff(any()),
            ).thenReturn(appleDiff);

            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: true,
              ),
            );

            verify(
              () => logger.info(
                any(that: contains('_AppDelegate_handleChannel')),
              ),
            ).called(1);
            verify(
              () => logger.info(
                any(
                  that: contains(
                    'Objective-C selector added: captureEvent:properties:',
                  ),
                ),
              ),
            ).called(1);
            verify(
              () => logger.info(
                any(
                  that: allOf(
                    contains('Framework versions differ from the release:'),
                    contains('  PostHog.framework 3.71.6 -> 3.71.7'),
                    contains('Podfile.lock / Package.resolved'),
                  ),
                ),
              ),
            ).called(1);
          },
        );

        test('prompts user if allowNativeChanges is false', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: false,
            ),
          );

          verify(
            () => logger.confirm('Continue anyway?', hint: any(named: 'hint')),
          ).called(1);
        });

        test('does not prompt user if allowNativeChanges is true', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: true,
            ),
          );

          verifyNever(
            () => logger.confirm('Continue anyway?', hint: any(named: 'hint')),
          );
        });

        test(
          'throws UserCancelledException if user declines to continue',
          () async {
            when(
              () => logger.confirm(any(), hint: any(named: 'hint')),
            ).thenReturn(false);

            await expectLater(
              runWithOverrides(
                () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                  localArchive: localArtifact,
                  releaseArchive: releaseArtifact,
                  archiveDiffer: archiveDiffer,
                  allowAssetChanges: false,
                  allowNativeChanges: false,
                ),
              ),
              throwsA(isA<UserCancelledException>()),
            );

            verify(
              () =>
                  logger.confirm('Continue anyway?', hint: any(named: 'hint')),
            ).called(1);
          },
        );

        test('does not prompt when unable to accept user input', () async {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

          await expectLater(
            () => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            ),
            throwsA(
              isA<UnpatchableChangeException>().having(
                (e) => e.changes,
                'changes',
                {UnpatchableChange.native},
              ),
            ),
          );

          verifyNever(
            () => logger.confirm(any(), hint: any(named: 'hint')),
          );
          // The CLI can't prompt, so the change fails the patch: an error.
          verify(
            () => logger.err(
              'Your app contains native changes, which cannot be applied with '
              'a patch.',
            ),
          ).called(1);
          verifyNever(() => logger.warn(any()));
        });

        group('when warnOnlyOnNativeDiffsInCi is true', () {
          const runnerPath = 'Products/Applications/Runner.app/Runner';

          AppleFileSetDiff appleDiffWith(
            List<MachODifference> differences, {
            List<DependencyVersionChange> frameworkVersionChanges = const [],
            Set<String> addedPaths = const {},
            Set<String> changedPaths = const {runnerPath},
          }) => AppleFileSetDiff(
            addedPaths: addedPaths,
            removedPaths: const {},
            changedPaths: changedPaths,
            machODiffResults: {
              runnerPath: MachODiffResult(differences: differences),
            },
            frameworkVersionChanges: frameworkVersionChanges,
          );

          Future<DiffStatus> runCheck(
            FileSetDiff diff, {
            bool canPrompt = false,
            bool warnOnlyOnNativeDiffsInCi = true,
            bool allowNativeChanges = false,
          }) {
            when(() => shorebirdEnv.canAcceptUserInput).thenReturn(canPrompt);
            when(
              () => archiveDiffer.changedFiles(any(), any()),
            ).thenAnswer((_) async => diff);
            when(() => archiveDiffer.nativeFileSetDiff(any())).thenReturn(diff);
            return runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: allowNativeChanges,
                warnOnlyOnNativeDiffsInCi: warnOnlyOnNativeDiffsInCi,
              ),
            );
          }

          test(
            'warns loudly and continues in CI on Apple Mach-O native diffs',
            () async {
              final status = await runCheck(
                appleDiffWith(const [
                  MachODifference(
                    kind: MachODifferenceKind.functionCodeChanged,
                    description: 'Function code changed in _foo',
                    codeDiff: MachOCodeDiff(
                      oldRegion: [
                        MachOCanonicalInstruction(
                          address: 0,
                          tokens: 'movz,x0,#0x1,',
                        ),
                      ],
                      newRegion: [
                        MachOCanonicalInstruction(
                          address: 0,
                          tokens: 'movz,x0,#0x2,',
                        ),
                      ],
                    ),
                  ),
                ]),
              );

              expect(status.hasNativeChanges, isTrue);
              expect(
                status.nativeDiffSummary,
                equals({
                  'breaking_counts': {'functionCodeChanged': 1},
                  'safe_counts': <String, int>{},
                  'is_layout_noise_only': false,
                  'warned_only': true,
                }),
              );
              verify(
                () => logger.warn(
                  'Your app contains native changes, which cannot be applied '
                  'with a patch.',
                ),
              ).called(1);
              verify(
                () => logger.warn(
                  'Continuing without prompting because Apple native diffs are '
                  'currently warn-only in non-interactive environments. '
                  'Verify that your Dart code does not rely on these native '
                  'changes.',
                ),
              ).called(1);
              verify(
                () => logger.info(
                  any(that: contains('Function code changed in _foo')),
                ),
              ).called(1);
              verifyNever(() => logger.err(any()));
              verifyNever(
                () => logger.confirm(any(), hint: any(named: 'hint')),
              );
            },
          );

          test('still prompts interactively on Apple native diffs', () async {
            await runCheck(
              appleDiffWith(const [
                MachODifference(
                  kind: MachODifferenceKind.functionCodeChanged,
                  description: 'Function code changed in _foo',
                ),
              ]),
              canPrompt: true,
            );

            verify(
              () =>
                  logger.confirm('Continue anyway?', hint: any(named: 'hint')),
            ).called(1);
          });

          test(
            'still blocks in CI when warnOnlyOnNativeDiffsInCi is false',
            () async {
              await expectLater(
                () => runCheck(
                  appleDiffWith(const [
                    MachODifference(
                      kind: MachODifferenceKind.dataChanged,
                      description:
                          'Data section payload changed: __DATA,__const',
                    ),
                  ]),
                  warnOnlyOnNativeDiffsInCi: false,
                ),
                throwsA(
                  isA<UnpatchableChangeException>().having(
                    (e) => e.changes,
                    'changes',
                    {UnpatchableChange.native},
                  ),
                ),
              );
            },
          );

          test(
            'populates nativeDiffSummary even when allowNativeChanges is true',
            () async {
              final status = await runCheck(
                appleDiffWith(const [
                  MachODifference(
                    kind: MachODifferenceKind.dataChanged,
                    description: 'Data section payload changed: __DATA,__const',
                  ),
                  MachODifference(
                    kind: MachODifferenceKind.uuidChanged,
                    description: 'UUID changed: 0000 -> 1111',
                  ),
                ]),
                allowNativeChanges: true,
              );

              expect(status.hasNativeChanges, isTrue);
              expect(
                status.nativeDiffSummary,
                equals({
                  'breaking_counts': {'dataChanged': 1},
                  'safe_counts': {'uuidChanged': 1},
                  'is_layout_noise_only': true,
                  'warned_only': false,
                }),
              );
            },
          );

          test(
            'still blocks in CI for non-Apple diffs even if '
            'warnOnlyOnNativeDiffsInCi is true',
            () async {
              const androidDiff = AndroidFileSetDiff(
                addedPaths: {},
                removedPaths: {},
                changedPaths: {'base/dex/classes.dex'},
              );

              await expectLater(
                () => runCheck(androidDiff),
                throwsA(
                  isA<UnpatchableChangeException>().having(
                    (e) => e.changes,
                    'changes',
                    {UnpatchableChange.native},
                  ),
                ),
              );
            },
          );
        });
      });

      group('when asset diffs are detected', () {
        setUp(() {
          when(
            () => archiveDiffer.containsPotentiallyBreakingAssetDiffs(any()),
          ).thenReturn(true);
        });

        test('logs warning', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: false,
            ),
          );

          verify(
            () => logger.warn(
              '''Your app contains asset changes, which will not be included in the patch.''',
            ),
          ).called(1);
          verify(
            () => archiveDiffer.availableAssetDiffs(
              fileSetDiff: any(named: 'fileSetDiff'),
              oldArchivePath: any(named: 'oldArchivePath'),
              newArchivePath: any(named: 'newArchivePath'),
            ),
          ).called(1);
          verify(
            () => logger.info(yellow.wrap(assetsDiffPrettyString)),
          ).called(1);
        });

        test('prompts user if allowAssetChanges is false', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: false,
            ),
          );

          verify(
            () => logger.confirm('Continue anyway?', hint: any(named: 'hint')),
          ).called(1);
        });

        test('does not prompt user if allowAssetChanges is true', () async {
          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: true,
              allowNativeChanges: false,
            ),
          );

          verifyNever(
            () => logger.confirm('Continue anyway?', hint: any(named: 'hint')),
          );
        });

        test(
          'throws UserCancelledException if user declines to continue',
          () async {
            when(
              () => logger.confirm(any(), hint: any(named: 'hint')),
            ).thenReturn(false);

            await expectLater(
              runWithOverrides(
                () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                  localArchive: localArtifact,
                  releaseArchive: releaseArtifact,
                  archiveDiffer: archiveDiffer,
                  allowAssetChanges: false,
                  allowNativeChanges: false,
                ),
              ),
              throwsA(isA<UserCancelledException>()),
            );

            verify(
              () =>
                  logger.confirm('Continue anyway?', hint: any(named: 'hint')),
            ).called(1);
          },
        );

        test('does not prompt when unable to accept user input', () async {
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

          await expectLater(
            () => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            ),
            throwsA(
              isA<UnpatchableChangeException>().having(
                (e) => e.changes,
                'changes',
                {UnpatchableChange.asset},
              ),
            ),
          );

          verifyNever(
            () => logger.confirm(any(), hint: any(named: 'hint')),
          );
          // The CLI can't prompt, so the change fails the patch: an error.
          verify(
            () => logger.err(
              'Your app contains asset changes, which will not be included in '
              'the patch.',
            ),
          ).called(1);
          verifyNever(() => logger.warn(any()));
        });
      });

      group('when native and asset diffs are detected', () {
        setUp(() {
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);
          when(
            () => archiveDiffer.containsPotentiallyBreakingAssetDiffs(any()),
          ).thenReturn(true);
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
        });

        test('reports both changes when unable to prompt', () async {
          await expectLater(
            () => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            ),
            throwsA(
              isA<UnpatchableChangeException>().having(
                (e) => e.changes,
                'changes',
                {UnpatchableChange.native, UnpatchableChange.asset},
              ),
            ),
          );
        });

        test(
          'warns, not errs, about allowed changes when unable to prompt',
          () async {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: true,
                allowNativeChanges: true,
              ),
            );

            verify(() => logger.warn(any())).called(2);
            verifyNever(() => logger.err(any()));
          },
        );
      });

      test(
        'returns true if no potentially breaking diffs are detected',
        () async {
          await expectLater(
            runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
              ),
            ),
            completes,
          );
        },
      );

      group('when bundleAssets is true', () {
        const assetsCar = 'Products/Applications/Runner.app/Assets.car';
        const flutterAsset =
            'Products/Applications/Runner.app/Frameworks/App.framework/'
            'flutter_assets/assets/logo.png';
        const appleDiffer = AppleArchiveDiffer();

        void stubAppleDiff(Set<String> changedPaths) {
          final diff = FileSetDiff(
            addedPaths: const {},
            removedPaths: const {},
            changedPaths: changedPaths,
          );
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
          when(
            () => archiveDiffer.changedFiles(any(), any()),
          ).thenAnswer((_) async => diff);
          when(
            () => archiveDiffer.containsPotentiallyBreakingAssetDiffs(
              any(),
              excludeFlutterAssets: any(named: 'excludeFlutterAssets'),
            ),
          ).thenAnswer(
            (i) => appleDiffer.containsPotentiallyBreakingAssetDiffs(
              i.positionalArguments.first as FileSetDiff,
              excludeFlutterAssets:
                  i.namedArguments[#excludeFlutterAssets] as bool? ?? false,
            ),
          );
          when(
            () => archiveDiffer.assetsFileSetDiff(
              any(),
              excludeFlutterAssets: any(named: 'excludeFlutterAssets'),
            ),
          ).thenAnswer(
            (i) => appleDiffer.assetsFileSetDiff(
              i.positionalArguments.first as FileSetDiff,
              excludeFlutterAssets:
                  i.namedArguments[#excludeFlutterAssets] as bool? ?? false,
            ),
          );
        }

        test(
          'skips asset prompt and CI block when only flutter_assets changed',
          () async {
            stubAppleDiff(const {flutterAsset});

            final status = await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                bundleAssets: true,
              ),
            );

            expect(status.hasAssetChanges, isTrue);
            verifyNever(() => logger.warn(any()));
            verifyNever(() => logger.err(any()));
            verifyNever(() => logger.confirm(any(), hint: any(named: 'hint')));
          },
        );

        test(
          'blocks and prints only Assets.car when Assets.car changed '
          'alongside flutter_assets',
          () async {
            stubAppleDiff(const {assetsCar, flutterAsset});

            await expectLater(
              () => runWithOverrides(
                () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                  localArchive: localArtifact,
                  releaseArchive: releaseArtifact,
                  archiveDiffer: archiveDiffer,
                  allowAssetChanges: false,
                  allowNativeChanges: false,
                  bundleAssets: true,
                ),
              ),
              throwsA(
                isA<UnpatchableChangeException>().having(
                  (e) => e.changes,
                  'changes',
                  {UnpatchableChange.asset},
                ),
              ),
            );

            verify(
              () => logger.info(
                any(
                  that: allOf(
                    contains(assetsCar),
                    isNot(contains(flutterAsset)),
                  ),
                ),
              ),
            ).called(1);
          },
        );
      });

      group('when confirmAssetChanges is false', () {
        setUp(() {
          when(
            () => archiveDiffer.containsPotentiallyBreakingAssetDiffs(any()),
          ).thenReturn(true);
        });

        test(
          'returns hasAssetChanges without prompting or throwing',
          () async {
            when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

            final status = await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                confirmAssetChanges: false,
              ),
            );

            expect(status.hasAssetChanges, isTrue);
            verifyNever(() => logger.warn(any()));
            verifyNever(() => logger.err(any()));
            verifyNever(
              () => logger.confirm(any(), hint: any(named: 'hint')),
            );
          },
        );
      });

      group('when nativeChangeWarning is provided', () {
        const warning = 'Podfile.lock changed since the release.';

        test('emits warning before interactive confirmation prompt', () async {
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);

          await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: false,
              allowNativeChanges: false,
              nativeChangeWarning: warning,
            ),
          );

          verifyInOrder([
            () => logger.warn(warning),
            () => logger.confirm('Continue anyway?', hint: any(named: 'hint')),
          ]);
        });

        test('emits warning before throwing in CI', () async {
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);
          when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);

          await expectLater(
            () => runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                nativeChangeWarning: warning,
              ),
            ),
            throwsA(
              isA<UnpatchableChangeException>().having(
                (e) => e.changes,
                'changes',
                {UnpatchableChange.native},
              ),
            ),
          );

          verify(() => logger.warn(warning)).called(1);
        });

        test(
          'does not emit warning when no native changes or '
          'confirmNativeChanges is false',
          () async {
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                nativeChangeWarning: warning,
              ),
            );

            when(
              () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
            ).thenReturn(true);
            await runWithOverrides(
              () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
                localArchive: localArtifact,
                releaseArchive: releaseArtifact,
                archiveDiffer: archiveDiffer,
                allowAssetChanges: false,
                allowNativeChanges: false,
                confirmNativeChanges: false,
                nativeChangeWarning: warning,
              ),
            );

            verifyNever(() => logger.warn(warning));
          },
        );
      });
    });

    group('ArchiveDiffer.isFlutterAssetFilePath', () {
      test('distinguishes flutter_assets from platform-native assets', () {
        const appleDiffer = AppleArchiveDiffer();
        expect(
          appleDiffer.isFlutterAssetFilePath(
            'Products/Applications/Runner.app/Frameworks/App.framework/'
            'flutter_assets/assets/logo.png',
          ),
          isTrue,
        );
        expect(
          appleDiffer.isFlutterAssetFilePath(
            'Products/Applications/Runner.app/Assets.car',
          ),
          isFalse,
        );

        const androidDiffer = AndroidArchiveDiffer();
        expect(
          androidDiffer.isFlutterAssetFilePath(
            'base/assets/flutter_assets/assets/logo.png',
          ),
          isTrue,
        );
        expect(
          androidDiffer.isFlutterAssetFilePath(
            'base/res/drawable/ic_launcher.png',
          ),
          isFalse,
        );
        expect(
          androidDiffer.isFlutterAssetFilePath('base/assets/custom.txt'),
          isFalse,
        );
      });
    });

    group('pre-patch native-diff summary', () {
      test(
        'attaches nativeFileSetDiff to DiffStatus when native changes exist',
        () async {
          const expectedNativeDiff = FileSetDiff(
            addedPaths: {'base/dex/classes2.dex'},
            changedPaths: {'base/dex/classes.dex'},
            removedPaths: {'base/lib/arm64-v8a/libnative.so'},
          );
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);
          when(
            () => archiveDiffer.nativeFileSetDiff(any()),
          ).thenReturn(expectedNativeDiff);

          final status = await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: true,
              allowNativeChanges: true,
            ),
          );

          expect(status.hasNativeChanges, isTrue);
          expect(status.nativeFileSetDiff, equals(expectedNativeDiff));
        },
      );

      test(
        'attaches nativeFileSetDiff even when confirmNativeChanges is false',
        () async {
          const expectedNativeDiff = FileSetDiff(
            addedPaths: {},
            changedPaths: {'base/dex/classes.dex'},
            removedPaths: {},
          );
          when(
            () => archiveDiffer.containsPotentiallyBreakingNativeDiffs(any()),
          ).thenReturn(true);
          when(
            () => archiveDiffer.nativeFileSetDiff(any()),
          ).thenReturn(expectedNativeDiff);

          final status = await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: true,
              allowNativeChanges: true,
              confirmNativeChanges: false,
            ),
          );

          expect(status.hasNativeChanges, isTrue);
          expect(status.nativeFileSetDiff, equals(expectedNativeDiff));
        },
      );

      test(
        'leaves nativeFileSetDiff null when no native changes exist',
        () async {
          final status = await runWithOverrides(
            () => patchDiffChecker.confirmUnpatchableDiffsIfNecessary(
              localArchive: localArtifact,
              releaseArchive: releaseArtifact,
              archiveDiffer: archiveDiffer,
              allowAssetChanges: true,
              allowNativeChanges: true,
            ),
          );

          expect(status.hasNativeChanges, isFalse);
          expect(status.nativeFileSetDiff, isNull);
        },
      );

      test('formats singular, empty, and combined native diff counts', () {
        expect(formatNativeDiffCount(FileSetDiff.empty()), equals('0 files'));
        expect(
          formatNativeDiffCount(
            const FileSetDiff(
              addedPaths: {},
              changedPaths: {'base/dex/classes.dex'},
              removedPaths: {},
            ),
          ),
          equals('1 file (1 changed)'),
        );
      });

      test('formats Added, Changed, and Removed native files as skipped', () {
        const diff = FileSetDiff(
          addedPaths: {'base/dex/classes2.dex'},
          changedPaths: {'base/dex/classes.dex'},
          removedPaths: {'base/lib/arm64-v8a/libnative.so'},
        );

        expect(
          formatPrePatchNativeDiffSummary(diff),
          equals(
            'Skipped native files (3 files (1 added, 1 changed, 1 removed), '
            'waiting for next store build):\n'
            '  Added: base/dex/classes2.dex\n'
            '  Changed: base/dex/classes.dex\n'
            '  Removed: base/lib/arm64-v8a/libnative.so',
          ),
        );
        expect(
          skippedNativeFilesToJson(diff),
          equals({
            'added': ['base/dex/classes2.dex'],
            'changed': ['base/dex/classes.dex'],
            'removed': ['base/lib/arm64-v8a/libnative.so'],
          }),
        );
        expect(formatPrePatchNativeDiffSummary(FileSetDiff.empty()), isEmpty);
      });

      test('truncates native file list after maxPaths', () {
        final diff = FileSetDiff(
          addedPaths: {for (var i = 0; i < 12; i++) 'base/lib/lib$i.so'},
          changedPaths: const {},
          removedPaths: const {},
        );
        final lines = formatNativeDiffLines(diff);
        expect(lines, hasLength(11));
        expect(lines.last, equals('  ... and 2 more'));
      });
    });
  });
}

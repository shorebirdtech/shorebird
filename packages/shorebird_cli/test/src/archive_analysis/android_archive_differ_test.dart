// cspell:words crashlytics debuglink dynsym libcorrupt libnative librust
// cspell:words posthog ProguardUuids rodata
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:elf/elf.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/archive_analysis/android_archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/bundle_dependencies.dart';
import 'package:shorebird_cli/src/archive_analysis/file_set_diff.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import 'bundle_dependencies_helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(AndroidArchiveDiffer, () {
    final aabFixturesBasePath = p.join(fixturesDirectory, 'aabs');
    final baseAabPath = p.join(aabFixturesBasePath, 'base.aab');
    final changedAssetAabPath = p.join(
      aabFixturesBasePath,
      'changed_asset.aab',
    );
    final changedDartAabPath = p.join(aabFixturesBasePath, 'changed_dart.aab');
    final changedKotlinAabPath = p.join(
      aabFixturesBasePath,
      'changed_kotlin.aab',
    );
    final changedDartAndAssetAabPath = p.join(
      aabFixturesBasePath,
      'changed_dart_and_asset.aab',
    );

    final aarFixturesBasePath = p.join(fixturesDirectory, 'aars');
    final baseAarPath = p.join(aarFixturesBasePath, 'base.aar');
    final changedAssetAarPath = p.join(
      aarFixturesBasePath,
      'changed_asset.aar',
    );
    final changedDartAarPath = p.join(aarFixturesBasePath, 'changed_dart.aar');
    final changedDartAndAssetAarPath = p.join(
      aarFixturesBasePath,
      'changed_dart_and_asset.aar',
    );

    late AndroidArchiveDiffer differ;

    setUp(() {
      differ = const AndroidArchiveDiffer();
    });

    group('aab', () {
      group('changedFiles', () {
        test('finds no differences between the same aab', () async {
          expect(await differ.changedFiles(baseAabPath, baseAabPath), isEmpty);
        });

        test('finds differences between two different aabs', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAabPath,
            changedDartAabPath,
          );
          expect(fileSetDiff.changedPaths, {
            'BUNDLE-METADATA/com.android.tools.build.libraries/dependencies.pb',
            'base/lib/arm64-v8a/libapp.so',
            'base/lib/armeabi-v7a/libapp.so',
            'base/lib/x86_64/libapp.so',
            'META-INF/ANDROIDD.SF',
            'META-INF/ANDROIDD.RSA',
            'META-INF/MANIFEST.MF',
          });
        });

        test('filters out DEX files with only path differences', () async {
          final baseDexAabPath = p.join(
            aabFixturesBasePath,
            'base_dex_test.aab',
          );
          final pathOnlyAabPath = p.join(
            aabFixturesBasePath,
            'changed_dex_path_only.aab',
          );

          final fileSetDiff = await differ.changedFiles(
            baseDexAabPath,
            pathOnlyAabPath,
          );
          // DEX file should be filtered out since only source paths differ.
          expect(
            fileSetDiff.changedPaths.where((p) => p.endsWith('.dex')).isEmpty,
            isTrue,
          );
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isFalse,
          );
        });

        test('keeps DEX files with structural changes', () async {
          final baseDexAabPath = p.join(
            aabFixturesBasePath,
            'base_dex_test.aab',
          );
          final methodAddedAabPath = p.join(
            aabFixturesBasePath,
            'changed_dex_method_added.aab',
          );

          final fileSetDiff = await differ.changedFiles(
            baseDexAabPath,
            methodAddedAabPath,
          );
          // DEX file should remain since there are structural changes.
          expect(
            fileSetDiff.changedPaths
                .where((p) => p.endsWith('.dex'))
                .isNotEmpty,
            isTrue,
          );
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isTrue,
          );
        });

        test(
          'conservatively keeps DEX files when DEX bytes are corrupt',
          () async {
            final tempDir = Directory.systemTemp.createTempSync();
            addTearDown(() => tempDir.deleteSync(recursive: true));

            String writeZip(Map<String, Uint8List> files) {
              final archive = Archive();
              files.forEach((name, bytes) {
                archive.addFile(ArchiveFile(name, bytes.length, bytes));
              });
              final path = p.join(tempDir.path, '${archive.hashCode}.aab');
              File(path).writeAsBytesSync(ZipEncoder().encode(archive));
              return path;
            }

            final oldAab = writeZip({
              'base/dex/classes.dex': Uint8List.fromList([1, 2, 3]),
            });
            final newAab = writeZip({
              'base/dex/classes.dex': Uint8List.fromList([4, 5, 6]),
            });

            final fileSetDiff = await differ.changedFiles(oldAab, newAab);
            expect(fileSetDiff.changedPaths, contains('base/dex/classes.dex'));
            expect(
              differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
              isTrue,
            );
          },
        );

        group('native ELF .so files', () {
          late Directory tempDir;

          setUp(() {
            tempDir = Directory.systemTemp.createTempSync();
          });

          tearDown(() {
            tempDir.deleteSync(recursive: true);
          });

          String writeZip(String fileName, Map<String, Uint8List> files) {
            final archive = Archive();
            files.forEach((name, bytes) {
              archive.addFile(ArchiveFile(name, bytes.length, bytes));
            });
            final path = p.join(tempDir.path, fileName);
            File(path).writeAsBytesSync(ZipEncoder().encode(archive));
            return path;
          }

          test('throws reading a damaged native .so file', () async {
            const soPath = 'base/lib/arm64-v8a/libnative.so';
            final oldAab = writeZip('old_damaged.aab', {
              soPath: Uint8List.fromList([1, 2, 3]),
            });
            final newAab = p.join(tempDir.path, 'new_damaged.aab');
            File(newAab).writeAsBytesSync(damagedZipBytes(entryName: soPath));

            await expectLater(
              differ.changedFiles(oldAab, newAab),
              throwsA(isA<ArchiveException>()),
            );
          });

          test(
            'filters out native .so files that differ only in build-id and '
            'debuglink',
            () async {
              const soPath = 'base/lib/arm64-v8a/libnative.so';
              final oldElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0x11, 0x22, 0x33, 0x44]),
                debugLinkName: 'libnative_old.debug',
                textBytes: Uint8List.fromList([0xC0, 0x03, 0x5F, 0xD6]),
                rodataBytes: Uint8List.fromList(
                  [0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x00],
                ),
                symbols: const [
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_compute',
                    size: 4,
                  ),
                ],
              );
              final newElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0xAA, 0xBB, 0xCC, 0xDD]),
                debugLinkName: 'libnative_new.debug',
                textBytes: Uint8List.fromList([0xC0, 0x03, 0x5F, 0xD6]),
                rodataBytes: Uint8List.fromList(
                  [0x68, 0x65, 0x6C, 0x6C, 0x6F, 0x00],
                ),
                symbols: const [
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_compute',
                    size: 4,
                  ),
                ],
              );

              final oldAab = writeZip('old_safe.aab', {soPath: oldElf});
              final newAab = writeZip('new_safe.aab', {soPath: newElf});

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(fileSetDiff.changedPaths, isNot(contains(soPath)));
              expect(fileSetDiff.elfDiffResults, isEmpty);
              expect(
                differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
                isFalse,
              );
            },
          );

          test(
            'keeps native .so files with code, symbol, or rodata changes and '
            'records ElfDiffResult and dependencyVersionChanges',
            () async {
              const soPath = 'base/lib/arm64-v8a/libnative.so';
              final oldElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0x11, 0x22]),
                textBytes: Uint8List.fromList([0xC0, 0x03, 0x5F, 0xD6]),
                rodataBytes: Uint8List.fromList([0x76, 0x31, 0x00]),
                symbols: const [
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_compute',
                    size: 4,
                  ),
                ],
              );
              final newElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0x11, 0x22]),
                textBytes: Uint8List.fromList(
                  [0x20, 0x00, 0x80, 0xD2, 0xC0, 0x03, 0x5F, 0xD6],
                ),
                rodataBytes: Uint8List.fromList([0x76, 0x32, 0x00]),
                symbols: const [
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_compute',
                  ),
                  ElfSymbolSpec(
                    name: 'Java_com_example_Native_extra',
                    value: 0x1004,
                    size: 4,
                  ),
                ],
              );

              final oldAab = writeZip('old_breaking.aab', {
                soPath: oldElf,
                bundleDependenciesPath: appDependencies([
                  mavenLibrary('com.posthog', 'posthog-android', '3.71.6'),
                ]),
              });
              final newAab = writeZip('new_breaking.aab', {
                soPath: newElf,
                bundleDependenciesPath: appDependencies([
                  mavenLibrary('com.posthog', 'posthog-android', '3.71.7'),
                ]),
              });

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(fileSetDiff.changedPaths, contains(soPath));
              expect(fileSetDiff.elfDiffResults, contains(soPath));
              expect(fileSetDiff.elfDiffResults[soPath]!.isSafe, isFalse);
              expect(
                differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
                isTrue,
              );
              expect(
                fileSetDiff.dependencyVersionChanges,
                const [
                  DependencyVersionChange(
                    name: 'com.posthog:posthog-android',
                    oldVersion: '3.71.6',
                    newVersion: '3.71.7',
                  ),
                ],
              );
            },
          );

          test(
            'conservatively keeps corrupt/truncated .so files without throwing',
            () async {
              const soPath = 'base/lib/arm64-v8a/libcorrupt.so';
              final oldAab = writeZip('old_corrupt.aab', {
                soPath: Uint8List.fromList([0x7F, 0x45, 0x4C, 0x46, 0x01]),
              });
              final newAab = writeZip('new_corrupt.aab', {
                soPath: Uint8List.fromList([0x7F, 0x45, 0x4C, 0x46, 0x02]),
              });

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(fileSetDiff.changedPaths, contains(soPath));
              expect(fileSetDiff.elfDiffResults, contains(soPath));
              expect(
                differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
                isTrue,
              );
            },
          );

          test(
            'skips DEX and ELF inspection for .dex and .so files inside '
            'flutter_assets',
            () async {
              const bundledSo =
                  'base/assets/flutter_assets/assets/libnative.so';
              const bundledDex =
                  'base/assets/flutter_assets/assets/classes.dex';
              final oldElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0x11, 0x22]),
                textBytes: Uint8List.fromList([0xC0, 0x03, 0x5F, 0xD6]),
              );
              final newElf = ElfBuilder.build(
                buildId: Uint8List.fromList([0x11, 0x22]),
                textBytes: Uint8List.fromList([0x20, 0x00, 0x80, 0xD2]),
              );

              final oldAab = writeZip('old_flutter_asset_native.aab', {
                bundledSo: oldElf,
                bundledDex: Uint8List.fromList([1, 2, 3]),
                bundleDependenciesPath: appDependencies([
                  mavenLibrary('com.posthog', 'posthog-android', '3.71.6'),
                ]),
              });
              final newAab = writeZip('new_flutter_asset_native.aab', {
                bundledSo: newElf,
                bundledDex: Uint8List.fromList([4, 5, 6]),
                bundleDependenciesPath: appDependencies([
                  mavenLibrary('com.posthog', 'posthog-android', '3.71.7'),
                ]),
              });

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(
                fileSetDiff.changedPaths,
                containsAll([bundledSo, bundledDex]),
              );
              expect(fileSetDiff.dexDiffResults, isEmpty);
              expect(fileSetDiff.elfDiffResults, isEmpty);
              expect(fileSetDiff.dependencyVersionChanges, isEmpty);
              expect(
                differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
                isFalse,
              );
            },
          );
        });

        group('build properties canonicalization', () {
          late Directory tempDir;

          setUp(() {
            tempDir = Directory.systemTemp.createTempSync();
          });

          tearDown(() {
            tempDir.deleteSync(recursive: true);
          });

          String writeZip(String fileName, Map<String, String> files) {
            final archive = Archive();
            files.forEach((name, content) {
              final bytes = Uint8List.fromList(utf8.encode(content));
              archive.addFile(ArchiveFile(name, bytes.length, bytes));
            });
            final path = p.join(tempDir.path, fileName);
            File(path).writeAsBytesSync(ZipEncoder().encode(archive));
            return path;
          }

          test(
            'filters out sentry-debug-meta.properties and '
            'crashlytics-build.properties when only UUIDs and timestamp '
            'comments changed',
            () async {
              const sentryPath = 'base/assets/sentry-debug-meta.properties';
              const crashlyticsPath =
                  'base/assets/crashlytics-build.properties';

              final oldAab = writeZip('old_props_safe.aab', {
                sentryPath:
                    '#Generated by sentry-android-gradle-plugin\n'
                    '#Mon Nov 10 10:00:00 UTC 2026\n'
                    'io.sentry.ProguardUuids='
                    '11111111-2222-3333-4444-555555555555\n'
                    'io.sentry.bundle-ids='
                    'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee,'
                    '1234567890abcdef1234567890abcdef\n'
                    'io.sentry.environment=production\n',
                crashlyticsPath:
                    '!Generated by Crashlytics\n'
                    '#Mon Nov 10 10:00:00 UTC 2026\n'
                    'build_id=99999999-8888-7777-6666-555555555555\n'
                    'package_name=com.example.app\n',
              });
              final newAab = writeZip('new_props_safe.aab', {
                sentryPath:
                    '#Generated by sentry-android-gradle-plugin\n'
                    '#Mon Nov 10 11:30:00 UTC 2026\n'
                    'io.sentry.ProguardUuids='
                    'fedcba98-7654-3210-fedc-ba9876543210\n'
                    'io.sentry.bundle-ids='
                    '00000000-1111-2222-3333-444444444444,'
                    'abcdef1234567890abcdef1234567890\n'
                    'io.sentry.environment=production\n',
                crashlyticsPath:
                    '!Generated by Crashlytics\n'
                    '#Mon Nov 10 11:30:00 UTC 2026\n'
                    'build_id=12345678-1234-1234-1234-1234567890ab\n'
                    'package_name=com.example.app\n',
              });

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(fileSetDiff.changedPaths, isEmpty);
              expect(
                differ.containsPotentiallyBreakingAssetDiffs(fileSetDiff),
                isFalse,
              );
            },
          );

          test(
            'keeps build properties when non-UUID values or keys change',
            () async {
              const sentryPath = 'base/assets/sentry-debug-meta.properties';
              const crashlyticsPath =
                  'base/assets/crashlytics-build.properties';

              final oldAab = writeZip('old_props_breaking.aab', {
                sentryPath:
                    'io.sentry.ProguardUuids='
                    '11111111-2222-3333-4444-555555555555\n'
                    'io.sentry.environment=staging\n',
                crashlyticsPath:
                    'build_id=99999999-8888-7777-6666-555555555555\n'
                    'version_name=1.0.0\n',
              });
              final newAab = writeZip('new_props_breaking.aab', {
                sentryPath:
                    'io.sentry.ProguardUuids='
                    'fedcba98-7654-3210-fedc-ba9876543210\n'
                    'io.sentry.environment=production\n',
                crashlyticsPath:
                    'build_id=12345678-1234-1234-1234-1234567890ab\n'
                    'version_name=1.0.1\n',
              });

              final fileSetDiff = await differ.changedFiles(oldAab, newAab);
              expect(
                fileSetDiff.changedPaths,
                containsAll([sentryPath, crashlyticsPath]),
              );
              expect(
                differ.containsPotentiallyBreakingAssetDiffs(fileSetDiff),
                isTrue,
              );
            },
          );

          test(
            'canonicalizeBuildProperties handles edge cases and malformed '
            'inputs',
            () {
              // Unrecognized filename returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/other.properties',
                  Uint8List.fromList(
                    utf8.encode(
                      'build_id=11111111-2222-3333-4444-555555555555',
                    ),
                  ),
                ),
                isNull,
              );

              // Invalid UTF-8 bytes returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/sentry-debug-meta.properties',
                  Uint8List.fromList([0xFF, 0xFE, 0xFD]),
                ),
                isNull,
              );

              // Line without '=' returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/sentry-debug-meta.properties',
                  Uint8List.fromList(utf8.encode('not_a_key_value_line')),
                ),
                isNull,
              );

              // Line starting with '=' or whitespace before '=' returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/sentry-debug-meta.properties',
                  Uint8List.fromList(utf8.encode('=value')),
                ),
                isNull,
              );

              // Invalid UUID value for a UUID key returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/sentry-debug-meta.properties',
                  Uint8List.fromList(
                    utf8.encode('io.sentry.ProguardUuids=not-a-uuid'),
                  ),
                ),
                isNull,
              );

              // File without any UUID key returns null.
              expect(
                AndroidArchiveDiffer.canonicalizeBuildProperties(
                  'base/assets/sentry-debug-meta.properties',
                  Uint8List.fromList(
                    utf8.encode('io.sentry.environment=production'),
                  ),
                ),
                isNull,
              );
            },
          );
        });
      });

      group('contentDifferences', () {
        test('detects no differences between the same aab', () async {
          expect(await differ.changedFiles(baseAabPath, baseAabPath), isEmpty);
        });

        test('detects asset changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAabPath,
            changedAssetAabPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });

        test('detects kotlin changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAabPath,
            changedKotlinAabPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isNotEmpty);
          expect(
            fileSetDiff.dependencyVersionChanges,
            isEmpty,
          );
        });

        group('dependency versions', () {
          late Directory tempDir;

          setUp(() {
            tempDir = Directory.systemTemp.createTempSync();
          });

          tearDown(() {
            tempDir.deleteSync(recursive: true);
          });

          /// Copies the AAB at [path], replacing its dependency metadata with
          /// [dependencies] (or removing it, if null).
          String withDependencies(String path, Uint8List? dependencies) {
            final source = ZipDecoder().decodeBytes(
              File(path).readAsBytesSync(),
            );
            final copy = Archive();
            // Adding the decoded entries as they are lets ZipEncoder copy
            // their compressed bytes, rather than inflate and deflate tens of
            // megabytes per test, which timed out on Windows CI.
            for (final file in source.files) {
              if (file.name == bundleDependenciesPath) continue;
              copy.addFile(file);
            }
            if (dependencies != null) {
              copy.addFile(
                ArchiveFile(
                  bundleDependenciesPath,
                  dependencies.length,
                  dependencies,
                ),
              );
            }
            final outPath = p.join(
              tempDir.path,
              '${copy.hashCode}_${p.basename(path)}',
            );
            File(outPath).writeAsBytesSync(ZipEncoder().encode(copy));
            return outPath;
          }

          test('reports version changes when DEX files changed', () async {
            final fileSetDiff = await differ.changedFiles(
              withDependencies(
                baseAabPath,
                appDependencies([
                  mavenLibrary('io.branch.sdk.android', 'library', '5.21.2'),
                  mavenLibrary('com.example', 'same', '1.0.0'),
                ]),
              ),
              withDependencies(
                changedKotlinAabPath,
                appDependencies([
                  mavenLibrary('io.branch.sdk.android', 'library', '5.21.3'),
                  mavenLibrary('com.example', 'same', '1.0.0'),
                ]),
              ),
            );
            expect(
              fileSetDiff.dependencyVersionChanges,
              const [
                DependencyVersionChange(
                  name: 'io.branch.sdk.android:library',
                  oldVersion: '5.21.2',
                  newVersion: '5.21.3',
                ),
              ],
            );
          });

          test('does not compare versions when DEX files match', () async {
            final fileSetDiff = await differ.changedFiles(
              withDependencies(
                baseAabPath,
                appDependencies([mavenLibrary('a', 'b', '1.0.0')]),
              ),
              withDependencies(
                changedDartAabPath,
                appDependencies([mavenLibrary('a', 'b', '2.0.0')]),
              ),
            );
            expect(
              fileSetDiff.dependencyVersionChanges,
              isEmpty,
            );
          });

          test('reports nothing when metadata is missing', () async {
            final fileSetDiff = await differ.changedFiles(
              withDependencies(baseAabPath, null),
              withDependencies(
                changedKotlinAabPath,
                appDependencies([mavenLibrary('a', 'b', '1.0.0')]),
              ),
            );
            expect(differ.nativeFileSetDiff(fileSetDiff), isNotEmpty);
            expect(
              fileSetDiff.dependencyVersionChanges,
              isEmpty,
            );
          });

          test('reports nothing when metadata is malformed', () async {
            final fileSetDiff = await differ.changedFiles(
              withDependencies(baseAabPath, Uint8List.fromList([0x80])),
              withDependencies(
                changedKotlinAabPath,
                appDependencies([mavenLibrary('a', 'b', '1.0.0')]),
              ),
            );
            expect(differ.nativeFileSetDiff(fileSetDiff), isNotEmpty);
            expect(
              fileSetDiff.dependencyVersionChanges,
              isEmpty,
            );
          });
        });

        test('detects dart changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAabPath,
            changedDartAabPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });

        test('detects dart and asset changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAabPath,
            changedDartAndAssetAabPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });
      });
    });

    group('aar', () {
      group('changedFiles', () {
        test('finds no differences between the same aar', () async {
          expect(await differ.changedFiles(baseAarPath, baseAarPath), isEmpty);
        });

        test('finds differences between two different aars', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAarPath,
            changedDartAarPath,
          );
          expect(fileSetDiff.changedPaths, {'jni/arm64-v8a/libapp.so'});
        });
      });

      group('changedFiles', () {
        test('detects no differences between the same aar', () async {
          expect(await differ.changedFiles(baseAarPath, baseAarPath), isEmpty);
        });

        test('detects asset changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAarPath,
            changedAssetAarPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });

        test('detects dart changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAarPath,
            changedDartAarPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });

        test('detects dart and asset changes', () async {
          final fileSetDiff = await differ.changedFiles(
            baseAarPath,
            changedDartAndAssetAarPath,
          );
          expect(differ.assetsFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.dartFileSetDiff(fileSetDiff), isNotEmpty);
          expect(differ.nativeFileSetDiff(fileSetDiff), isEmpty);
        });
      });

      group('containsPotentiallyBreakingAssetDiffs', () {
        test('returns true if assets were added', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {'base/assets/flutter_assets/file.json'},
            removedPaths: {},
            changedPaths: {},
          );
          expect(
            differ.containsPotentiallyBreakingAssetDiffs(fileSetDiff),
            isTrue,
          );
        });

        test('returns true if changed assets are not in the ignore list', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {
              'AssetManifest.bin',
              'AssetManifest.json',
              'base/assets/file.json',
            },
          );
          expect(
            differ.containsPotentiallyBreakingAssetDiffs(fileSetDiff),
            isTrue,
          );
        });

        test('returns false if changed assets are in the ignore list', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {
              'base/assets/flutter_assets/AssetManifest.bin',
              'base/assets/flutter_assets/AssetManifest.json',
              'base/assets/flutter_assets/NOTICES.Z',
            },
          );
          expect(
            differ.containsPotentiallyBreakingAssetDiffs(fileSetDiff),
            isFalse,
          );
        });
      });

      group('containsPotentiallyBreakingNativeDiffs', () {
        test('returns true if any native files have been added', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {'base/lib/arm64-v8a/test.dex'},
            removedPaths: {},
            changedPaths: {},
          );
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isTrue,
          );
        });

        test('returns true if any native files have been removed', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {},
            removedPaths: {'base/lib/arm64-v8a/test.dex'},
            changedPaths: {},
          );
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isTrue,
          );
        });

        test('returns true if any native files have been changed', () {
          const fileSetDiff = FileSetDiff(
            addedPaths: {},
            removedPaths: {},
            changedPaths: {'base/lib/arm64-v8a/test.dex'},
          );
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isTrue,
          );
        });

        test('returns false if no native files have been changed', () {
          final fileSetDiff = FileSetDiff.empty();
          expect(
            differ.containsPotentiallyBreakingNativeDiffs(fileSetDiff),
            isFalse,
          );
        });

        test(
          'classifies non-Flutter .so files as native and excludes '
          'libapp.so and libflutter.so',
          () {
            expect(
              differ.isNativeFilePath('base/lib/arm64-v8a/libnative.so'),
              isTrue,
            );
            expect(
              differ.isNativeFilePath('jni/arm64-v8a/librust.so'),
              isTrue,
            );
            expect(
              differ.isNativeFilePath('base/lib/arm64-v8a/libapp.so'),
              isFalse,
            );
            expect(
              differ.isNativeFilePath('base/lib/arm64-v8a/libflutter.so'),
              isFalse,
            );
          },
        );

        test(
          'excludes .so and .dex files inside flutter_assets from native diffs',
          () {
            const bundledSo = 'base/assets/flutter_assets/assets/libnative.so';
            const bundledDex = 'base/assets/flutter_assets/assets/classes.dex';
            const aarBundledSo = 'assets/flutter_assets/assets/libnative.so';

            expect(differ.isNativeFilePath(bundledSo), isFalse);
            expect(differ.isNativeFilePath(bundledDex), isFalse);
            expect(differ.isNativeFilePath(aarBundledSo), isFalse);
            expect(differ.isAssetFilePath(bundledSo), isTrue);
            expect(differ.isAssetFilePath(bundledDex), isTrue);
            expect(
              differ.containsPotentiallyBreakingNativeDiffs(
                const FileSetDiff(
                  addedPaths: {bundledSo},
                  removedPaths: {},
                  changedPaths: {bundledDex, aarBundledSo},
                ),
              ),
              isFalse,
            );
          },
        );
      });
    });
  });
}

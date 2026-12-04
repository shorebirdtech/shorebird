import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(ReleaseManifest, () {
    late Directory projectRoot;
    late File file;

    setUp(() {
      projectRoot = Directory.systemTemp.createTempSync();
      file = ReleaseManifest.fileFor(
        projectRoot: projectRoot,
        releaseType: ReleaseType.android,
      );
    });

    String inProject(String path) =>
        p.joinAll([projectRoot.path, ...path.split('/')]);

    ReleaseManifest manifest({
      List<ReleaseArtifactSource>? artifacts,
      List<ReleaseManifestSymbols> symbols = const [],
    }) => ReleaseManifest(
      file: file,
      appId: 'app-id',
      flavor: 'internal',
      target: 'lib/main_dev.dart',
      releaseType: ReleaseType.android,
      releaseVersion: '1.0.0+1',
      flutterRevision: 'deadbeef',
      flutterVersion: '3.35.0',
      shorebirdVersion: '1.6.0',
      metadata: const {'platform': 'android'},
      signing: const ArtifactSigningRequest(
        mode: ReleaseSigningMode.managed,
        keyId: 7,
      ),
      dartCode: const {'arm64-v8a': 'code'},
      buildRunId: 42,
      artifacts:
          artifacts ??
          [
            ReleaseArtifactSource(
              path: inProject('build/app/outputs/app-release.aab'),
              packaging: ReleaseArtifactPackaging.zipEntry,
              entry: 'base/lib/arm64-v8a/libapp.so',
              name: 'aarch64',
              arch: 'aarch64',
              platform: ReleasePlatform.android,
              canSideload: false,
            ),
            ReleaseArtifactSource(
              path: inProject('build/app/outputs/app-release.aab'),
              name: 'aab',
              arch: 'aab',
              platform: ReleasePlatform.android,
              canSideload: true,
            ),
          ],
      supplement: ReleaseArtifactSource(
        path: inProject('build/android/shorebird'),
        packaging: ReleaseArtifactPackaging.zip,
        zipName: 'android_supplement',
        name: 'supplement',
        arch: 'android_supplement',
        platform: ReleasePlatform.android,
        canSideload: false,
      ),
      supplementSha256: 'supplement-hash',
      symbols: symbols,
    );

    Map<String, dynamic> writtenJson(ReleaseManifest manifest) {
      manifest.write();
      return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    }

    void writeJson(Map<String, dynamic> json) => file
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(json));

    group('fileFor', () {
      test('names the manifest after what was built', () {
        expect(
          ReleaseManifest.fileFor(
            projectRoot: projectRoot,
            releaseType: ReleaseType.windows,
            suffix: 'arm64',
            flavor: 'my flavor',
          ).path,
          equals(
            p.join(
              projectRoot.path,
              'build',
              'shorebird',
              'release-windows-arm64.my_flavor.json',
            ),
          ),
        );
      });
    });

    test("doesn't name an ios flavor framework as an ios-framework build", () {
      expect(
        ReleaseManifest.fileFor(
          projectRoot: projectRoot,
          releaseType: ReleaseType.ios,
          flavor: 'framework',
        ).path,
        isNot(
          equals(
            ReleaseManifest.fileFor(
              projectRoot: projectRoot,
              releaseType: ReleaseType.iosFramework,
            ).path,
          ),
        ),
      );
    });

    group('sha256OfDirectory', () {
      late Directory directory;

      setUp(() {
        directory = Directory.systemTemp.createTempSync();
        File(p.join(directory.path, 'a', 'one'))
          ..createSync(recursive: true)
          ..writeAsStringSync('one');
        File(p.join(directory.path, 'two')).writeAsStringSync('two');
      });

      test('changes when a file changes, is added or is renamed', () async {
        final hash = await ReleaseManifest.sha256OfDirectory(directory);
        expect(
          await ReleaseManifest.sha256OfDirectory(directory),
          equals(hash),
        );

        File(p.join(directory.path, 'two')).writeAsStringSync('2');
        final changed = await ReleaseManifest.sha256OfDirectory(directory);
        expect(changed, isNot(equals(hash)));

        File(p.join(directory.path, 'three')).writeAsStringSync('3');
        final added = await ReleaseManifest.sha256OfDirectory(directory);
        expect(added, isNot(equals(changed)));

        File(p.join(directory.path, 'three')).renameSync(
          p.join(directory.path, 'four'),
        );
        expect(
          await ReleaseManifest.sha256OfDirectory(directory),
          isNot(equals(added)),
        );
      });
    });

    test('is relative to the project, two directories above it', () {
      expect(manifest().root, equals('../..'));
      expect(
        manifest().baseDirectory.path,
        equals(projectRoot.absolute.path),
      );
    });

    test('names each file of the build to sign once', () {
      expect(
        manifest().filesToSign,
        equals([inProject('build/app/outputs/app-release.aab')]),
      );
      final xcarchive = inProject('build/ios/archive/Runner.xcarchive');
      expect(
        manifest(
          artifacts: [
            ReleaseArtifactSource(
              path: xcarchive,
              packaging: ReleaseArtifactPackaging.xcarchive,
              name: 'xcarchive',
              arch: 'xcarchive',
              platform: ReleasePlatform.ios,
              canSideload: false,
            ),
            ReleaseArtifactSource(
              path: p.join(xcarchive, 'Products', 'Applications', 'Runner.app'),
              packaging: ReleaseArtifactPackaging.zip,
              name: 'runner.app',
              arch: 'runner',
              platform: ReleasePlatform.ios,
              canSideload: true,
            ),
          ],
        ).filesToSign,
        equals([xcarchive]),
      );
    });

    test('says which command builds it again, without options', () {
      expect(
        manifest().rebuildCommand,
        equals('shorebird release android --no-upload'),
      );
    });

    test('names the files to sign relative to the project', () {
      expect(
        manifest().relativeFilesToSign,
        equals(['build/app/outputs/app-release.aab']),
      );
    });

    test('names the files to carry relative to the project', () {
      expect(
        manifest(
          symbols: [
            (
              arch: 'aarch64',
              path: inProject('build/shorebird/symbols/a.sbsymbols'),
              sha256: 'symbols-hash',
            ),
          ],
        ).relativeFilesToCarry,
        equals([
          'build/shorebird/release-android.json',
          'build/app/outputs/app-release.aab',
          'build/android/shorebird',
          'build/shorebird/symbols/a.sbsymbols',
        ]),
      );
    });

    test('explains itself to a person who opens it', () {
      final json = writtenJson(manifest());
      expect(
        json.keys.take(4),
        equals(['about', 'to_publish', 'files_to_sign', 're_signing']),
      );
      expect(
        json['about'],
        contains(
          'release 1.0.0+1 (android) of Shorebird app app-id, built but not '
          'yet published',
        ),
      );
      expect(
        json['to_publish'],
        equals(
          'In the project directory, run: shorebird release --upload-from '
          'build/shorebird/release-android.json',
        ),
      );
      expect(
        json['files_to_sign'],
        equals(['build/app/outputs/app-release.aab']),
      );
      expect(
        (json['artifacts'] as List).map((a) => (a as Map)['changes']),
        everyElement(startsWith('Part of the build: may be re-signed')),
      );
      expect(
        (json['supplement'] as Map)['changes'],
        startsWith('Written by Shorebird'),
      );
    });

    test('writes paths relative to the project', () {
      final json = writtenJson(manifest());
      expect(json['format_version'], equals(ReleaseManifest.formatVersion));
      expect(json['root'], equals('../..'));
      expect(
        json['files_to_carry'],
        equals([
          'build/shorebird/release-android.json',
          'build/app/outputs/app-release.aab',
          'build/android/shorebird',
        ]),
      );
      expect(
        (json['artifacts'] as List).map((a) => (a as Map)['path']),
        equals([
          'build/app/outputs/app-release.aab',
          'build/app/outputs/app-release.aab',
        ]),
      );
    });

    test('reads back what it wrote', () {
      final symbols = [
        (
          arch: 'aarch64',
          path: inProject(
            'build/shorebird/symbols/app.android-arm64.sbsymbols',
          ),
          sha256: 'symbols-hash',
        ),
      ];
      manifest(symbols: symbols).write();

      final read = ReleaseManifest.read(file);

      final written = manifest(symbols: symbols);
      expect(read.appId, equals(written.appId));
      expect(read.flavor, equals(written.flavor));
      expect(read.target, equals(written.target));
      expect(read.releaseType, equals(written.releaseType));
      expect(read.releaseVersion, equals(written.releaseVersion));
      expect(read.flutterRevision, equals(written.flutterRevision));
      expect(read.flutterVersion, equals(written.flutterVersion));
      expect(read.shorebirdVersion, equals(written.shorebirdVersion));
      expect(read.metadata, equals(written.metadata));
      expect(read.signing, equals(written.signing));
      expect(read.dartCode, equals(written.dartCode));
      expect(read.buildRunId, equals(42));
      expect(read.artifacts, equals(written.artifacts));
      expect(read.supplement, equals(written.supplement));
      expect(read.supplementSha256, equals('supplement-hash'));
      expect(read.symbols, equals(symbols));
    });

    test('reads a manifest moved with its project', () {
      manifest().write();
      final moved = Directory.systemTemp.createTempSync();
      final movedFile = File(
        p.join(moved.path, 'build', 'shorebird', 'release-android.json'),
      )..createSync(recursive: true);
      file.copySync(movedFile.path);

      final read = ReleaseManifest.read(movedFile);

      expect(
        read.artifacts.last.path,
        equals(
          p.join(moved.path, 'build', 'app', 'outputs', 'app-release.aab'),
        ),
      );
    });

    test('reads a manifest carried beside its files, with root .', () {
      final json = writtenJson(manifest())..['root'] = '.';
      final pack = Directory.systemTemp.createTempSync();
      final packed = File(p.join(pack.path, 'release-android.json'))
        ..writeAsStringSync(jsonEncode(json));

      final read = ReleaseManifest.read(packed);

      expect(read.root, equals('.'));
      expect(read.baseDirectory.path, equals(pack.absolute.path));
      expect(
        read.artifacts.last.path,
        equals(p.join(pack.path, 'build', 'app', 'outputs', 'app-release.aab')),
      );
      expect(read.relativeFilesToCarry.first, equals('release-android.json'));
    });

    test('withBuildRunId sets only the build run id', () {
      final updated = manifest().withBuildRunId(7);
      expect(updated.buildRunId, equals(7));
      expect(
        writtenJson(updated)..remove('build_run_id'),
        equals(writtenJson(manifest())..remove('build_run_id')),
      );
    });

    group('read', () {
      Matcher refusedWith(Object message) => throwsA(
        isA<ReleaseManifestException>().having(
          (e) => e.message,
          'message',
          message,
        ),
      );

      test('refuses a missing file', () {
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(startsWith('No file at')),
        );
      });

      test('refuses a file that is not JSON', () {
        file
          ..createSync(recursive: true)
          ..writeAsStringSync('not json');
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('is not a release manifest')),
        );
      });

      test('refuses JSON that is not a manifest', () {
        writeJson({'name': 'something else'});
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('is not a release manifest')),
        );
      });

      test('refuses a manifest from a newer CLI', () {
        writeJson(
          writtenJson(manifest())
            ..['format_version'] = ReleaseManifest.formatVersion + 1,
        );
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('was written by a newer Shorebird CLI')),
        );
      });

      test('refuses an unknown platform', () {
        writeJson(writtenJson(manifest())..['release_type'] = 'web');
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('unknown platform "web"')),
        );
      });

      test('refuses an unknown packaging', () {
        final json = writtenJson(manifest());
        ((json['artifacts'] as List).first as Map)['packaging'] = 'tarball';
        writeJson(json);
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('packaged as "tarball"')),
        );
      });

      for (final path in ['../outside', '/etc/passwd', 'a//b', r'a\b', './a']) {
        test('refuses the path $path', () {
          final json = writtenJson(manifest());
          ((json['artifacts'] as List).first as Map)['path'] = path;
          writeJson(json);
          expect(
            () => ReleaseManifest.read(file),
            refusedWith(
              contains(
                'which is not a path inside the directory it is relative to',
              ),
            ),
          );
        });
      }

      for (final zipName in ['../x', '/abs/x', 'a/b', r'a\b', '..', '']) {
        test('refuses the zip name "$zipName"', () {
          final json = writtenJson(manifest());
          (json['supplement'] as Map)['zip_name'] = zipName;
          writeJson(json);
          expect(
            () => ReleaseManifest.read(file),
            refusedWith(contains('which is not a plain file name')),
          );
        });
      }

      test('refuses symbols for an unknown architecture', () {
        final json = writtenJson(manifest());
        json['symbols'] = [
          {'arch': 'sparc', 'path': 'a', 'sha256': 'hash'},
        ];
        writeJson(json);
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('unknown architecture "sparc"')),
        );
      });

      test('refuses an archive entry with no entry named', () {
        final json = writtenJson(manifest());
        ((json['artifacts'] as List).first as Map)['entry'] = null;
        writeJson(json);
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('but not which entry')),
        );
      });

      for (final root in ['', 'build', '../x', '/', r'..\..']) {
        test('refuses the root "$root"', () {
          writeJson(writtenJson(manifest())..['root'] = root);
          expect(
            () => ReleaseManifest.read(file),
            refusedWith(contains('has root $root')),
          );
        });
      }

      test('refuses a manifest with no artifacts', () {
        writeJson(writtenJson(manifest(artifacts: [])));
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('lists no artifacts')),
        );
      });

      test('refuses a field of the wrong type', () {
        writeJson(writtenJson(manifest())..['app_id'] = 7);
        expect(
          () => ReleaseManifest.read(file),
          refusedWith(contains('could not be read as a release manifest')),
        );
      });
    });
  });
}

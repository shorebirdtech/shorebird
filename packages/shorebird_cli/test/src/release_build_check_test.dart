// cspell:words LINKEDIT
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_build_check.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A minimal 64-bit Mach-O binary: a `__TEXT` segment with one `__text`
/// section holding [text], and a `__LINKEDIT` segment holding [signature].
/// [extraCommands] adds that many 16-byte load commands, as signing an
/// unsigned binary adds LC_CODE_SIGNATURE.
Uint8List machO(String text, {String signature = '', int extraCommands = 0}) {
  const headerSize = 32;
  const textCommandSize = 72 + 80;
  const linkeditCommandSize = 72;
  final commandsSize =
      textCommandSize + linkeditCommandSize + 16 * extraCommands;
  final textOffset = headerSize + commandsSize;
  final linkeditOffset = textOffset + text.length;
  final bytes = Uint8List(linkeditOffset + signature.length);
  final data = ByteData.sublistView(bytes);
  void name(int offset, String value) =>
      bytes.setRange(offset, offset + value.length, value.codeUnits);

  data
    ..setUint32(0, 0xfeedfacf, Endian.little)
    ..setUint32(16, 2 + extraCommands, Endian.little)
    ..setUint32(20, commandsSize, Endian.little);

  var command = headerSize;
  data
    ..setUint32(command, 0x19, Endian.little)
    ..setUint32(command + 4, textCommandSize, Endian.little)
    ..setUint64(command + 48, linkeditOffset, Endian.little)
    ..setUint32(command + 64, 1, Endian.little);
  name(command + 8, '__TEXT');
  final section = command + 72;
  name(section, '__text');
  name(section + 16, '__TEXT');
  data
    ..setUint64(section + 40, text.length, Endian.little)
    ..setUint32(section + 48, textOffset, Endian.little);

  command += textCommandSize;
  data
    ..setUint32(command, 0x19, Endian.little)
    ..setUint32(command + 4, linkeditCommandSize, Endian.little)
    ..setUint64(command + 40, linkeditOffset, Endian.little)
    ..setUint64(command + 48, signature.length, Endian.little);
  name(command + 8, '__LINKEDIT');

  command += linkeditCommandSize;
  for (var i = 0; i < extraCommands; i++) {
    data
      ..setUint32(command, 0x1d, Endian.little)
      ..setUint32(command + 4, 16, Endian.little);
    command += 16;
  }

  bytes.setRange(textOffset, linkeditOffset, text.codeUnits);
  bytes.setRange(linkeditOffset, bytes.length, signature.codeUnits);
  return bytes;
}

/// A universal binary of [slices].
Uint8List fat(List<Uint8List> slices) {
  const alignment = 4096;
  final offsets = <int>[];
  var offset = alignment;
  for (final slice in slices) {
    offsets.add(offset);
    offset += (slice.length + alignment - 1) ~/ alignment * alignment;
  }
  final bytes = Uint8List(offset);
  final data = ByteData.sublistView(bytes)
    ..setUint32(0, 0xcafebabe)
    ..setUint32(4, slices.length);
  for (final (i, slice) in slices.indexed) {
    data
      ..setUint32(8 + i * 20 + 8, offsets[i])
      ..setUint32(8 + i * 20 + 12, slice.length);
    bytes.setRange(offsets[i], offsets[i] + slice.length, slice);
  }
  return bytes;
}

/// An engine binary that holds the Shorebird updater.
final shorebirdEngine = utf8.encode('engine https://api.shorebird.dev engine');

/// An engine binary without it.
final flutterEngine = utf8.encode('engine');

String plist(String version, String buildNumber, {bool xcarchive = false}) {
  final properties =
      '''
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$buildNumber</string>''';
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
${xcarchive ? '<key>ApplicationProperties</key><dict>$properties</dict>' : properties}
</dict></plist>''';
}

void main() {
  useTempWorkingDirectory();
  group(ReleaseBuildCheck, () {
    late Directory projectRoot;
    late ReleaseBuildCheck releaseBuildCheck;

    setUp(() {
      projectRoot = Directory.systemTemp.createTempSync();
      releaseBuildCheck = ReleaseBuildCheck();
    });

    File writeFile(String path, List<int> contents) =>
        File(p.join(projectRoot.path, path))
          ..createSync(recursive: true)
          ..writeAsBytesSync(contents);

    File writeZip(String path, Map<String, List<int>> entries) {
      final archive = Archive();
      for (final MapEntry(:key, :value) in entries.entries) {
        archive.addFile(ArchiveFile.bytes(key, value));
      }
      return writeFile(path, ZipEncoder().encode(archive));
    }

    String sha(List<int> bytes) => sha256.convert(bytes).toString();

    final manifestBytes = File(
      p.join(fixturesDirectory, 'android_manifests', 'proto_1.0.0+1.pb'),
    ).readAsBytesSync();

    Map<String, List<int>> aabEntries({
      List<int>? engine,
      String appId = 'app-id',
      List<int>? libapp,
    }) => {
      'base/lib/arm64-v8a/libapp.so': libapp ?? utf8.encode('dart code'),
      'base/lib/arm64-v8a/libflutter.so': engine ?? shorebirdEngine,
      'base/assets/flutter_assets/shorebird.yaml': utf8.encode(
        'app_id: $appId\n',
      ),
      'base/manifest/AndroidManifest.xml': manifestBytes,
    };

    ReleaseManifest manifestFor(
      ReleaseType releaseType,
      List<ReleaseArtifactSource> artifacts, {
      Map<String, String> dartCode = const {},
      List<ReleaseManifestSymbols> symbols = const [],
      ReleaseArtifactSource? supplement,
      String? supplementSha256,
      String releaseVersion = '1.0.0+1',
    }) => ReleaseManifest(
      file: ReleaseManifest.fileFor(
        projectRoot: projectRoot,
        releaseType: releaseType,
      ),
      appId: 'app-id',
      releaseType: releaseType,
      releaseVersion: releaseVersion,
      flutterRevision: 'deadbeef',
      shorebirdVersion: '1.6.0',
      metadata: const {},
      artifacts: artifacts,
      signing: const ArtifactSigningRequest(mode: ReleaseSigningMode.unsigned),
      dartCode: dartCode,
      symbols: symbols,
      supplement: supplement,
      supplementSha256: supplementSha256,
    );

    group('machOCodeHash', () {
      test('is the same however the binary is signed', () {
        expect(
          ReleaseBuildCheck.machOCodeHash(machO('code', signature: 'one')),
          equals(
            ReleaseBuildCheck.machOCodeHash(
              machO('code', signature: 'a longer signature', extraCommands: 1),
            ),
          ),
        );
      });

      test('differs when the code differs', () {
        expect(
          ReleaseBuildCheck.machOCodeHash(machO('code')),
          isNot(equals(ReleaseBuildCheck.machOCodeHash(machO('other code')))),
        );
      });

      test('covers each slice of a universal binary', () {
        final hash = ReleaseBuildCheck.machOCodeHash(
          fat([machO('arm64'), machO('x86_64')]),
        );
        expect(
          ReleaseBuildCheck.machOCodeHash(
            fat([
              machO('arm64', signature: 'signed'),
              machO('x86_64', extraCommands: 1),
            ]),
          ),
          equals(hash),
        );
        expect(
          ReleaseBuildCheck.machOCodeHash(
            fat([machO('arm64'), machO('x86_65')]),
          ),
          isNot(equals(hash)),
        );
      });

      test('throws a FormatException for a section past the end', () {
        final truncated = machO('code', signature: 'signature');
        expect(
          () => ReleaseBuildCheck.machOCodeHash(
            Uint8List.sublistView(truncated, 0, truncated.length - 14),
          ),
          throwsFormatException,
        );
      });

      test('throws a FormatException for a slice past the end', () {
        final bytes = fat([machO('arm64')]);
        ByteData.sublistView(bytes).setUint32(8 + 8, bytes.length + 1);
        expect(
          () => ReleaseBuildCheck.machOCodeHash(bytes),
          throwsFormatException,
        );
      });

      test('throws a FormatException for load commands past the end', () {
        final bytes = machO('code');
        ByteData.sublistView(bytes).setUint32(16, 1000, Endian.little);
        expect(
          () => ReleaseBuildCheck.machOCodeHash(bytes),
          throwsFormatException,
        );
      });

      test('throws a FormatException for a load command too small', () {
        final bytes = machO('code');
        ByteData.sublistView(bytes).setUint32(32 + 4, 4, Endian.little);
        expect(
          () => ReleaseBuildCheck.machOCodeHash(bytes),
          throwsFormatException,
        );
      });

      test('throws a FormatException for a file that is not Mach-O', () {
        expect(
          () => ReleaseBuildCheck.machOCodeHash(Uint8List(64)),
          throwsFormatException,
        );
      });
    });

    group('hasShorebirdUpdater', () {
      test('finds either marker', () {
        expect(
          ReleaseBuildCheck.hasShorebirdUpdater(
            Uint8List.fromList(shorebirdEngine),
          ),
          isTrue,
        );
        expect(
          ReleaseBuildCheck.hasShorebirdUpdater(
            Uint8List.fromList(utf8.encode('xx shorebird_init')),
          ),
          isTrue,
        );
      });

      test('is false without one, or with one cut short', () {
        expect(
          ReleaseBuildCheck.hasShorebirdUpdater(
            Uint8List.fromList(flutterEngine),
          ),
          isFalse,
        );
        expect(
          ReleaseBuildCheck.hasShorebirdUpdater(
            Uint8List.fromList(utf8.encode('shorebird_ini')),
          ),
          isFalse,
        );
      });
    });

    group('probe', () {
      Future<ReleaseBuildProbe> probe(ReleaseType type, String path) =>
          releaseBuildCheck.probe(releaseType: type, path: path);

      test('reads an app bundle', () async {
        final aab = writeZip('app.aab', aabEntries());
        final result = await probe(ReleaseType.android, aab.path);
        expect(result.hasShorebirdEngine, isTrue);
        expect(result.shorebirdYaml, equals('app_id: app-id\n'));
        expect(result.version, equals('1.0.0+1'));
        expect(
          result.dartCode,
          equals({'arm64-v8a': sha(utf8.encode('dart code'))}),
        );
      });

      test('reads no Dart code when not asked to', () async {
        final aab = writeZip('app.aab', aabEntries());
        final result = await releaseBuildCheck.probe(
          releaseType: ReleaseType.android,
          path: aab.path,
          dartCode: false,
        );
        expect(result.dartCode, isEmpty);
        expect(result.hasShorebirdEngine, isTrue);
      });

      test('says an app bundle with a stock engine was built without '
          'Shorebird', () async {
        final aab = writeZip('app.aab', aabEntries(engine: flutterEngine));
        final result = await probe(ReleaseType.android, aab.path);
        expect(result.hasShorebirdEngine, isFalse);
      });

      test('refuses an app bundle with no manifest', () async {
        final aab = writeZip(
          'app.aab',
          aabEntries()..remove('base/manifest/AndroidManifest.xml'),
        );
        await expectLater(
          probe(ReleaseType.android, aab.path),
          throwsA(
            isA<ReleaseBuildCheckException>()
                .having(
                  (e) => e.problem,
                  'problem',
                  contains('it has no AndroidManifest.xml'),
                )
                .having(
                  (e) => e.kind,
                  'kind',
                  ReleaseBuildCheckKind.unreadable,
                ),
          ),
        );
      });

      test(
        'reports an Error from a reader as unreadable, naming the file',
        () async {
          // A build number that is not a String makes the reader throw a
          // TypeError.
          writeFile('bundle/lib/libapp.so', utf8.encode('dart code'));
          writeFile(
            'bundle/data/flutter_assets/version.json',
            utf8.encode('{"version": "1.0.0", "build_number": 1}'),
          );
          await expectLater(
            probe(ReleaseType.linux, p.join(projectRoot.path, 'bundle')),
            throwsA(
              isA<ReleaseBuildCheckException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    ReleaseBuildCheckKind.unreadable,
                  )
                  .having((e) => e.problem, 'problem', contains('bundle')),
            ),
          );
        },
      );

      test('refuses a file that is not a zip', () async {
        final aab = writeFile('app.aab', utf8.encode('not a zip'));
        await expectLater(
          probe(ReleaseType.android, aab.path),
          throwsA(isA<ReleaseBuildCheckException>()),
        );
      });

      test(
        'reads an Android archive, which has no engine or version',
        () async {
          final aar = writeZip('module.aar', {
            'jni/arm64-v8a/libapp.so': utf8.encode('dart code'),
            'assets/flutter_assets/shorebird.yaml': utf8.encode('app_id: x'),
          });
          final result = await probe(ReleaseType.aar, aar.path);
          expect(result.hasShorebirdEngine, isNull);
          expect(result.version, isNull);
          expect(result.shorebirdYaml, equals('app_id: x'));
          expect(
            result.dartCode,
            equals({'arm64-v8a': sha(utf8.encode('dart code'))}),
          );
        },
      );

      test('reads an xcarchive', () async {
        const app = 'Runner.xcarchive/Products/Applications/Runner.app';
        writeFile(
          'Runner.xcarchive/Info.plist',
          utf8.encode(plist('1.0.0', '1', xcarchive: true)),
        );
        writeFile('$app/Frameworks/App.framework/App', machO('code'));
        writeFile(
          '$app/Frameworks/App.framework/flutter_assets/shorebird.yaml',
          utf8.encode('app_id: app-id'),
        );
        writeFile('$app/Frameworks/Flutter.framework/Flutter', shorebirdEngine);

        final result = await probe(
          ReleaseType.ios,
          p.join(projectRoot.path, 'Runner.xcarchive'),
        );

        expect(result.hasShorebirdEngine, isTrue);
        expect(result.shorebirdYaml, equals('app_id: app-id'));
        expect(result.version, equals('1.0.0+1'));
        expect(
          result.dartCode,
          equals({
            'App.framework': ReleaseBuildCheck.machOCodeHash(machO('code')),
          }),
        );
      });

      test('refuses an xcarchive with no app', () async {
        Directory(
          p.join(projectRoot.path, 'Runner.xcarchive'),
        ).createSync(recursive: true);
        await expectLater(
          probe(ReleaseType.ios, p.join(projectRoot.path, 'Runner.xcarchive')),
          throwsA(isA<ReleaseBuildCheckException>()),
        );
      });

      test('reads an xcframework, with the engine beside it', () async {
        for (final slice in ['ios-arm64', 'ios-arm64_x86_64-simulator']) {
          writeFile(
            'release/App.xcframework/$slice/App.framework/App',
            machO(slice),
          );
          writeFile(
            'release/ShorebirdFlutter.xcframework/$slice/Flutter.framework/'
            'Flutter',
            shorebirdEngine,
          );
        }
        writeFile(
          'release/App.xcframework/ios-arm64/App.framework/flutter_assets/'
          'shorebird.yaml',
          utf8.encode('app_id: app-id'),
        );

        final result = await probe(
          ReleaseType.iosFramework,
          p.join(projectRoot.path, 'release', 'App.xcframework'),
        );

        expect(result.hasShorebirdEngine, isTrue);
        expect(result.version, isNull);
        expect(
          result.dartCode.keys,
          unorderedEquals([
            'ios-arm64/App.framework',
            'ios-arm64_x86_64-simulator/App.framework',
          ]),
        );
      });

      test('finds no engine in an xcframework with none beside it', () async {
        writeFile(
          'release/App.xcframework/ios-arm64/App.framework/App',
          machO('a'),
        );
        final result = await probe(
          ReleaseType.iosFramework,
          p.join(projectRoot.path, 'release', 'App.xcframework'),
        );
        expect(result.hasShorebirdEngine, isNull);
        expect(result.carriesEngine, isTrue);
      });

      group('an xcframework engine', () {
        Future<bool?> hasShorebirdEngine({
          required List<int> simulator,
          List<int>? device,
        }) async {
          writeFile(
            'release/App.xcframework/ios-arm64/App.framework/App',
            machO('a'),
          );
          const engine = 'release/ShorebirdFlutter.xcframework';
          if (device != null) {
            writeFile('$engine/ios-arm64/Flutter.framework/Flutter', device);
          }
          writeFile(
            '$engine/ios-arm64_x86_64-simulator/Flutter.framework/Flutter',
            simulator,
          );
          final result = await probe(
            ReleaseType.iosFramework,
            p.join(projectRoot.path, 'release', 'App.xcframework'),
          );
          return result.hasShorebirdEngine;
        }

        // As Shorebird's Flutter 3.47.9 and later ship it.
        test('needs no updater in its simulator slice', () async {
          expect(
            await hasShorebirdEngine(
              device: shorebirdEngine,
              simulator: flutterEngine,
            ),
            isTrue,
          );
        });

        test('needs the updater in its device slice', () async {
          expect(
            await hasShorebirdEngine(
              device: flutterEngine,
              simulator: shorebirdEngine,
            ),
            isFalse,
          );
        });

        test('needs a device slice', () async {
          expect(
            await hasShorebirdEngine(simulator: shorebirdEngine),
            isNull,
          );
        });
      });

      test('refuses an xcframework with no App.framework', () async {
        Directory(
          p.join(projectRoot.path, 'release', 'App.xcframework'),
        ).createSync(recursive: true);
        await expectLater(
          probe(
            ReleaseType.iosFramework,
            p.join(projectRoot.path, 'release', 'App.xcframework'),
          ),
          throwsA(isA<ReleaseBuildCheckException>()),
        );
      });

      test('reads a macOS app', () async {
        const frameworks = 'Runner.app/Contents/Frameworks';
        writeFile(
          'Runner.app/Contents/Info.plist',
          utf8.encode(plist('2.0.0', '3')),
        );
        writeFile('$frameworks/App.framework/Versions/A/App', machO('code'));
        writeFile(
          '$frameworks/App.framework/Versions/A/Resources/flutter_assets/'
          'shorebird.yaml',
          utf8.encode('app_id: app-id'),
        );
        writeFile(
          '$frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS',
          flutterEngine,
        );

        final result = await probe(
          ReleaseType.macos,
          p.join(projectRoot.path, 'Runner.app'),
        );

        expect(result.hasShorebirdEngine, isFalse);
        expect(result.version, equals('2.0.0+3'));
        expect(result.dartCode.keys, equals(['App.framework']));
      });

      test('reads a Linux bundle', () async {
        writeFile('bundle/lib/libapp.so', utf8.encode('dart code'));
        writeFile('bundle/lib/libflutter_linux_gtk.so', shorebirdEngine);
        writeFile(
          'bundle/data/flutter_assets/version.json',
          utf8.encode(jsonEncode({'version': '1.2.3', 'build_number': '4'})),
        );

        final result = await probe(
          ReleaseType.linux,
          p.join(projectRoot.path, 'bundle'),
        );

        expect(result.hasShorebirdEngine, isTrue);
        expect(result.shorebirdYaml, isNull);
        expect(result.version, equals('1.2.3+4'));
        expect(
          result.dartCode,
          equals({'libapp.so': sha(utf8.encode('dart code'))}),
        );
      });

      test('reads a Linux bundle whose version has no build number', () async {
        writeFile('bundle/lib/libapp.so', utf8.encode('dart code'));
        writeFile(
          'bundle/data/flutter_assets/version.json',
          utf8.encode(jsonEncode({'version': '1.2.3'})),
        );
        final result = await probe(
          ReleaseType.linux,
          p.join(projectRoot.path, 'bundle'),
        );
        expect(result.version, equals('1.2.3'));
      });

      test('reads a Linux bundle with no version file', () async {
        writeFile('bundle/lib/libapp.so', utf8.encode('dart code'));
        final result = await probe(
          ReleaseType.linux,
          p.join(projectRoot.path, 'bundle'),
        );
        expect(result.version, isNull);
        expect(result.hasShorebirdEngine, isNull);
      });

      test('reads a Windows release, whose version it does not read', () async {
        writeFile('Release/data/app.so', utf8.encode('dart code'));
        writeFile('Release/flutter_windows.dll', shorebirdEngine);

        final result = await probe(
          ReleaseType.windows,
          p.join(projectRoot.path, 'Release'),
        );

        expect(result.hasShorebirdEngine, isTrue);
        expect(result.version, isNull);
        expect(
          result.dartCode,
          equals({'app.so': sha(utf8.encode('dart code'))}),
        );
      });
    });

    group('checkBuilt', () {
      late File aab;

      setUp(() {
        aab = writeZip('build/app.aab', aabEntries());
      });

      Future<void> checkBuilt() => releaseBuildCheck.checkBuilt(
        releaseType: ReleaseType.android,
        path: aab.path,
        appId: 'app-id',
      );

      Matcher refusedWith(
        ReleaseBuildCheckKind kind,
        Object problem, {
        String? builtAppId,
      }) => throwsA(
        isA<ReleaseBuildCheckException>()
            .having((e) => e.kind, 'kind', kind)
            .having((e) => e.problem, 'problem', problem)
            .having((e) => e.builtAppId, 'builtAppId', builtAppId)
            .having((e) => e.hint, 'hint', isNull),
      );

      test('passes the build just made', () async {
        await expectLater(checkBuilt(), completes);
      });

      test('passes whatever its Dart code', () async {
        writeZip('build/app.aab', aabEntries(libapp: utf8.encode('other')));
        await expectLater(checkBuilt(), completes);
      });

      test('finds a build without the Shorebird engine', () async {
        writeZip('build/app.aab', aabEntries(engine: flutterEngine));
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.engine,
            contains('was built without Shorebird'),
          ),
        );
      });

      test('finds a build with no engine', () async {
        writeZip(
          'build/app.aab',
          aabEntries()..remove('base/lib/arm64-v8a/libflutter.so'),
        );
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.unreadable,
            contains('Could not find the Flutter engine'),
          ),
        );
      });

      test("finds another app's build, even with no engine", () async {
        writeZip(
          'build/app.aab',
          aabEntries(appId: 'other-app')
            ..remove('base/lib/arm64-v8a/libflutter.so'),
        );
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.appId,
            contains('is a build of Shorebird app other-app'),
            builtAppId: 'other-app',
          ),
        );
      });

      test('passes an Android archive, which has no engine', () async {
        final aar = writeZip('build/flutter_release.aar', {
          'jni/arm64-v8a/libapp.so': utf8.encode('dart code'),
          'assets/flutter_assets/shorebird.yaml': utf8.encode('app_id: app-id'),
        });
        await expectLater(
          releaseBuildCheck.checkBuilt(
            releaseType: ReleaseType.aar,
            path: aar.path,
            appId: 'app-id',
          ),
          completes,
        );
      });

      test("finds another app's build", () async {
        writeZip('build/app.aab', aabEntries(appId: 'other-app'));
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.appId,
            contains('is a build of Shorebird app other-app'),
            builtAppId: 'other-app',
          ),
        );
      });

      test('finds a build with no app ID', () async {
        writeZip(
          'build/app.aab',
          aabEntries()
            ..['base/assets/flutter_assets/shorebird.yaml'] = utf8.encode(
              'base_url: x\n',
            ),
        );
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.appId,
            contains('has no Shorebird app ID'),
          ),
        );
      });

      // The release version was read from this same build.
      test("doesn't read the version", () async {
        writeZip(
          'build/app.aab',
          aabEntries()
            ..['base/manifest/AndroidManifest.xml'] = utf8.encode('garbage'),
        );
        await expectLater(checkBuilt(), completes);
      });

      test('finds a build it cannot read', () async {
        aab.writeAsStringSync('not a zip');
        await expectLater(
          checkBuilt(),
          refusedWith(
            ReleaseBuildCheckKind.unreadable,
            startsWith('Could not read'),
          ),
        );
      });
    });

    group('check', () {
      late File aab;

      setUp(() {
        aab = writeZip('build/app.aab', aabEntries());
      });

      ReleaseManifest androidManifest({
        List<ReleaseManifestSymbols> symbols = const [],
        ReleaseArtifactSource? supplement,
        String? supplementSha256,
        String releaseVersion = '1.0.0+1',
      }) => manifestFor(
        ReleaseType.android,
        [
          ReleaseArtifactSource(
            path: aab.path,
            packaging: ReleaseArtifactPackaging.zipEntry,
            entry: 'base/lib/arm64-v8a/libapp.so',
            name: 'aarch64',
            arch: 'aarch64',
            platform: ReleasePlatform.android,
            canSideload: false,
          ),
          ReleaseArtifactSource(
            path: aab.path,
            name: 'aab',
            arch: 'aab',
            platform: ReleasePlatform.android,
            canSideload: true,
          ),
        ],
        dartCode: {'arm64-v8a': sha(utf8.encode('dart code'))},
        symbols: symbols,
        supplement: supplement,
        supplementSha256: supplementSha256,
        releaseVersion: releaseVersion,
      );

      const rebuild = 'shorebird release android --no-upload';

      group('exported with --export-dir and moved', () {
        late Directory moved;

        setUp(() async {
          final supplementDir = Directory(
            p.join(projectRoot.path, 'build', 'android', 'shorebird'),
          )..createSync(recursive: true);
          File(
            p.join(supplementDir.path, 'mapping.txt'),
          ).writeAsStringSync('m');
          final manifest = androidManifest(
            supplement: ReleaseArtifactSource(
              path: supplementDir.path,
              packaging: ReleaseArtifactPackaging.zip,
              zipName: 'android_supplement',
              name: 'supplement',
              arch: 'android_supplement',
              platform: ReleasePlatform.android,
              canSideload: false,
            ),
            supplementSha256: await ReleaseManifest.sha256OfDirectory(
              supplementDir,
            ),
          )..write();
          final export = Directory(p.join(projectRoot.path, 'export'));
          manifest.exportTo(export);
          // Moved to another machine, with no project.
          moved = Directory.systemTemp.createTempSync();
          export.renameSync(p.join(moved.path, 'release'));
          projectRoot.deleteSync(recursive: true);
        });

        ReleaseManifest movedManifest() => ReleaseManifest.read(
          ReleaseManifest.find(p.join(moved.path, 'release')),
        );

        test('passes, re-signed in place', () async {
          final movedAab = File(
            p.join(moved.path, 'release', 'build', 'app.aab'),
          );
          final archive = Archive();
          for (final MapEntry(:key, :value) in {
            ...aabEntries(),
            'META-INF/CERT.RSA': utf8.encode('another signature'),
          }.entries) {
            archive.addFile(ArchiveFile.bytes(key, value));
          }
          movedAab.writeAsBytesSync(ZipEncoder().encode(archive));

          await expectLater(
            releaseBuildCheck.check(movedManifest()),
            completes,
          );
        });

        test('refuses another build put in its place', () async {
          final archive = Archive();
          for (final MapEntry(:key, :value) in aabEntries(
            libapp: utf8.encode('other code'),
          ).entries) {
            archive.addFile(ArchiveFile.bytes(key, value));
          }
          File(
            p.join(moved.path, 'release', 'build', 'app.aab'),
          ).writeAsBytesSync(ZipEncoder().encode(archive));

          await expectLater(
            releaseBuildCheck.check(movedManifest()),
            throwsA(
              isA<ReleaseBuildCheckException>().having(
                (e) => e.kind,
                'kind',
                ReleaseBuildCheckKind.dartCode,
              ),
            ),
          );
        });
      });

      Matcher refusedWith(
        ReleaseBuildCheckKind kind,
        Object problem, {
        Object hint = anything,
      }) => throwsA(
        isA<ReleaseBuildCheckException>()
            .having((e) => e.kind, 'kind', kind)
            .having((e) => e.problem, 'problem', problem)
            .having((e) => e.hint, 'hint', hint),
      );

      /// The hint to put the build back at [path], or build again.
      Matcher putBack(String path) => allOf(
        contains(
          'Put the build `shorebird release --no-upload` made back at '
          '${p.absolute(path)} (re-signed is fine)',
        ),
        contains(
          'build it again with `$rebuild` and the same options you used',
        ),
      );

      test('passes the build the manifest recorded', () async {
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          completes,
        );
      });

      test('passes a build signed again since', () async {
        // A re-signed .aab gains signature files; its code is unchanged.
        writeZip(
          'build/app.aab',
          aabEntries()..['META-INF/UPLOAD.RSA'] = utf8.encode('signature'),
        );
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          completes,
        );
      });

      test('refuses a missing file of the build', () async {
        aab.deleteSync();
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          refusedWith(
            ReleaseBuildCheckKind.files,
            allOf(contains(p.absolute(aab.path)), contains('is missing')),
            hint: putBack(aab.path),
          ),
        );
      });

      test('names a file inside the working directory relative to it', () {
        return IOOverrides.runZoned(
          () async {
            aab.deleteSync();
            await expectLater(
              releaseBuildCheck.check(androidManifest()),
              refusedWith(
                ReleaseBuildCheckKind.files,
                startsWith(
                  '${p.join('build', 'app.aab')} is missing. '
                  '${p.join('build', 'shorebird', 'release-android.json')} '
                  'lists it',
                ),
              ),
            );
          },
          getCurrentDirectory: () => projectRoot,
        );
      });

      test('refuses a missing supplement', () async {
        await expectLater(
          releaseBuildCheck.check(
            androidManifest(
              supplement: ReleaseArtifactSource(
                path: p.join(projectRoot.path, 'nowhere'),
                packaging: ReleaseArtifactPackaging.zip,
                name: 'supplement',
                arch: 'android_supplement',
                platform: ReleasePlatform.android,
                canSideload: false,
              ),
            ),
          ),
          refusedWith(
            ReleaseBuildCheckKind.files,
            allOf(contains('is missing'), contains('Shorebird wrote it')),
            hint: equals(
              'Build the release again with `$rebuild` and the same options '
              'you used.',
            ),
          ),
        );
      });

      test('refuses a supplement that changed', () async {
        final supplement = Directory(
          p.join(projectRoot.path, 'build', 'android', 'shorebird'),
        )..createSync(recursive: true);
        final map = File(p.join(supplement.path, 'map.json'))
          ..writeAsStringSync('{}');
        final source = ReleaseArtifactSource(
          path: supplement.path,
          packaging: ReleaseArtifactPackaging.zip,
          name: 'supplement',
          arch: 'android_supplement',
          platform: ReleasePlatform.android,
          canSideload: false,
        );
        final hash = await ReleaseManifest.sha256OfDirectory(supplement);
        await expectLater(
          releaseBuildCheck.check(
            androidManifest(supplement: source, supplementSha256: hash),
          ),
          completes,
        );

        map.writeAsStringSync('{"edited": true}');
        await expectLater(
          releaseBuildCheck.check(
            androidManifest(supplement: source, supplementSha256: hash),
          ),
          refusedWith(
            ReleaseBuildCheckKind.files,
            allOf(
              contains(p.absolute(supplement.path)),
              contains('changed since'),
              contains('must not change'),
            ),
            hint: equals(
              'Build the release again with `$rebuild` and the same options '
              'you used.',
            ),
          ),
        );
      });

      test('refuses missing or changed symbols', () async {
        final index = writeFile('symbols/a.sbsymbols', utf8.encode('index'));
        final symbols = [
          (arch: 'aarch64', path: index.path, sha256: sha(utf8.encode('x'))),
        ];
        await expectLater(
          releaseBuildCheck.check(androidManifest(symbols: symbols)),
          refusedWith(ReleaseBuildCheckKind.files, contains('changed since')),
        );
        index.deleteSync();
        await expectLater(
          releaseBuildCheck.check(androidManifest(symbols: symbols)),
          refusedWith(ReleaseBuildCheckKind.files, contains('is missing')),
        );
      });

      test('refuses a build it cannot read', () async {
        aab.writeAsStringSync('not a zip');
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          refusedWith(
            ReleaseBuildCheckKind.unreadable,
            startsWith('Could not read ${p.absolute(aab.path)}'),
            hint: putBack(aab.path),
          ),
        );
      });

      test('refuses a build without the Shorebird engine', () async {
        writeZip('build/app.aab', aabEntries(engine: flutterEngine));
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          refusedWith(
            ReleaseBuildCheckKind.engine,
            contains('was built without Shorebird'),
            hint: allOf(
              contains('not one from `flutter build` or Xcode'),
              contains('build it again with `$rebuild`'),
            ),
          ),
        );
      });

      test("refuses another app's build", () async {
        writeZip('build/app.aab', aabEntries(appId: 'other-app'));
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          refusedWith(
            ReleaseBuildCheckKind.appId,
            contains('is a build of Shorebird app other-app'),
            hint: putBack(aab.path),
          ),
        );
      });

      test('refuses another version', () async {
        await expectLater(
          releaseBuildCheck.check(androidManifest(releaseVersion: '2.0.0+1')),
          refusedWith(
            ReleaseBuildCheckKind.version,
            contains(
              'is version 1.0.0+1 (from its AndroidManifest.xml), but the '
              'release is 2.0.0+1',
            ),
            hint: putBack(aab.path),
          ),
        );
      });

      test('refuses a build whose Dart code changed', () async {
        writeZip('build/app.aab', aabEntries(libapp: utf8.encode('rebuilt')));
        await expectLater(
          releaseBuildCheck.check(androidManifest()),
          refusedWith(
            ReleaseBuildCheckKind.dartCode,
            allOf(
              contains('The compiled Dart code in'),
              contains('(arm64-v8a)'),
              contains('was rebuilt or replaced with another since'),
            ),
            hint: putBack(aab.path),
          ),
        );
      });
    });

    test('mainArtifact is the first that is not an entry of another', () {
      const entry = ReleaseArtifactSource(
        path: 'app.aab',
        packaging: ReleaseArtifactPackaging.zipEntry,
        entry: 'base/lib/arm64-v8a/libapp.so',
        name: 'aarch64',
        arch: 'aarch64',
        platform: ReleasePlatform.android,
        canSideload: false,
      );
      const aab = ReleaseArtifactSource(
        path: 'app.aab',
        name: 'aab',
        arch: 'aab',
        platform: ReleasePlatform.android,
        canSideload: true,
      );
      expect(ReleaseBuildCheck.mainArtifact([entry, aab]), equals(aab));
      expect(ReleaseBuildCheck.mainArtifact([entry]), equals(entry));
    });
  });
}

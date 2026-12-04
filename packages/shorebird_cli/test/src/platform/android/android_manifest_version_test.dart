import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/platform/android/android_manifest_version.dart';
import 'package:test/test.dart';

import '../../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(AndroidManifestVersion, () {
    final fixtures = p.join(fixturesDirectory, 'android_manifests');
    Uint8List fixture(String name) =>
        File(p.join(fixtures, name)).readAsBytesSync();

    for (final version in ['1.0.0+1', '1.2.3+42']) {
      test('reads $version from the binary XML of an .apk', () {
        expect(
          AndroidManifestVersion.releaseVersion(fixture('binary_$version.xml')),
          equals(version),
        );
      });

      test('reads $version from the protobuf of an .aab', () {
        expect(
          AndroidManifestVersion.releaseVersion(fixture('proto_$version.pb')),
          equals(version),
        );
      });
    }

    test('reads the manifest of an .aab Flutter built', () {
      final aab = File(p.join(fixturesDirectory, 'aabs', 'base.aab'));
      final manifest = ZipDecoder()
          .decodeBytes(aab.readAsBytesSync())
          .findFile('base/manifest/AndroidManifest.xml')!;
      expect(
        AndroidManifestVersion.releaseVersion(manifest.content),
        equals('1.0.0+1'),
      );
    });

    /// A protobuf length-delimited [field] holding [bytes].
    List<int> field(int field, List<int> bytes) => [
      field << 3 | 2,
      bytes.length,
      ...bytes,
    ];

    Uint8List manifest(List<List<int>> attributes) => Uint8List.fromList(
      field(1, [
        ...field(3, 'manifest'.codeUnits),
        for (final attribute in attributes) ...field(4, attribute),
      ]),
    );

    test('reads a version code that is only compiled', () {
      expect(
        AndroidManifestVersion.releaseVersion(
          manifest([
            [
              ...field(2, 'versionName'.codeUnits),
              ...field(3, '2.0.0'.codeUnits),
            ],
            [
              ...field(2, 'versionCode'.codeUnits),
              // compiled_item { prim { int_decimal_value: 7 } }
              ...field(6, field(7, [6 << 3, 7])),
            ],
          ]),
        ),
        equals('2.0.0+7'),
      );
    });

    // As `bundletool dump manifest` prints a missing attribute: nothing.
    test('reads a missing version name or code as empty, as bundletool '
        'does', () {
      expect(AndroidManifestVersion.releaseVersion(manifest([])), equals('+'));
      expect(
        AndroidManifestVersion.releaseVersion(
          manifest([
            [
              ...field(2, 'versionCode'.codeUnits),
              ...field(3, '4280'.codeUnits),
            ],
          ]),
        ),
        equals('+4280'),
      );
    });

    test('trims the version name, as bundletool output is trimmed', () {
      expect(
        AndroidManifestVersion.releaseVersion(
          manifest([
            [
              ...field(2, 'versionName'.codeUnits),
              ...field(3, ' 1.0.0 '.codeUnits),
            ],
            [
              ...field(2, 'versionCode'.codeUnits),
              ...field(3, '1'.codeUnits),
            ],
          ]),
        ),
        equals('1.0.0+1'),
      );
    });

    test('throws a FormatException for bytes that are neither', () {
      expect(
        () => AndroidManifestVersion.releaseVersion(
          Uint8List.fromList('<manifest/>'.codeUnits),
        ),
        throwsFormatException,
      );
    });

    test('throws a FormatException for truncated binary XML', () {
      final bytes = fixture('binary_1.0.0+1.xml');
      expect(
        () => AndroidManifestVersion.releaseVersion(
          Uint8List.sublistView(bytes, 0, bytes.length ~/ 2),
        ),
        throwsFormatException,
      );
    });

    test('throws a FormatException for truncated protobuf', () {
      final bytes = fixture('proto_1.0.0+1.pb');
      expect(
        () => AndroidManifestVersion.releaseVersion(
          Uint8List.sublistView(bytes, 0, bytes.length - 3),
        ),
        throwsFormatException,
      );
    });
  });
}

// cspell:words libfoo
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:shorebird_cli/src/asset_patching/executable_asset_check.dart';
import 'package:test/test.dart';

import '../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group(executableAssetReason, () {
    Uint8List bytes(List<int> b) => Uint8List.fromList(b);
    final png = bytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

    Uint8List zipOf(Map<String, List<int>> files) {
      final archive = Archive();
      for (final MapEntry(:key, :value) in files.entries) {
        archive.addFile(ArchiveFile.bytes(key, value));
      }
      return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    }

    group('allows ordinary assets', () {
      for (final (key, data) in [
        ('assets/logo.png', png),
        ('assets/data.json', bytes(utf8.encode('{"a":1}'))),
        ('assets/empty.bin', bytes([])),
        ('assets/tiny.bin', bytes([0x7f, 0x45, 0x4c])),
        ('assets/dex.txt', bytes(utf8.encode('dex\nnotes about dex files'))),
        ('assets/v.so.txt', bytes(utf8.encode('hi'))),
        ('assets/so/readme.txt', bytes(utf8.encode('hi'))),
        ('assets/my.framework.png', png),
        ('assets/Frameworks/notes.txt', bytes(utf8.encode('hi'))),
        ('assets/levels.zip', zipOf({'level1.json': utf8.encode('{}')})),
        ('assets/broken.zip', bytes([0x50, 0x4b, 0x03, 0x04, 0, 0])),
      ]) {
        test(key, () => expect(executableAssetReason(key, data), isNull));
      }
    });

    group('refuses by extension', () {
      for (final ext in executableAssetExtensions) {
        test(ext, () {
          expect(
            executableAssetReason('assets/lib$ext', png),
            contains('its $ext extension marks executable code'),
          );
        });
      }
      test('matches versioned shared libraries', () {
        expect(
          executableAssetReason('assets/libfoo.so.1.2', png),
          contains('its .so extension'),
        );
      });
      test('matches case-insensitively', () {
        expect(executableAssetReason('assets/LIB.SO', png), isNotNull);
      });
    });

    group('refuses files inside code bundles', () {
      for (final ext in executableBundleExtensions) {
        test(ext, () {
          expect(
            executableAssetReason('assets/Foo$ext/Info.plist', png),
            'it is inside a $ext bundle',
          );
        });
      }
    });

    group('refuses by content', () {
      for (final (name, magic, kind) in [
        ('ELF', [0x7f, 0x45, 0x4c, 0x46], 'ELF binary'),
        ('Mach-O 32', [0xfe, 0xed, 0xfa, 0xce], 'Mach-O binary'),
        ('Mach-O 64', [0xfe, 0xed, 0xfa, 0xcf], 'Mach-O binary'),
        ('Mach-O 32 LE', [0xce, 0xfa, 0xed, 0xfe], 'Mach-O binary'),
        ('Mach-O 64 LE', [0xcf, 0xfa, 0xed, 0xfe], 'Mach-O binary'),
        ('fat', [0xca, 0xfe, 0xba, 0xbe], 'universal Mach-O'),
        ('fat64', [0xca, 0xfe, 0xba, 0xbf], 'universal Mach-O'),
        ('fat LE', [0xbe, 0xba, 0xfe, 0xca], 'universal Mach-O'),
        ('fat64 LE', [0xbf, 0xba, 0xfe, 0xca], 'universal Mach-O'),
        ('DEX', utf8.encode('dex\n035\x00'), 'DEX'),
      ]) {
        test(name, () {
          expect(
            executableAssetReason('assets/innocent.bin', bytes([...magic, 0])),
            contains(kind),
          );
        });
      }

      test('a ZIP holding classes.dex (an APK)', () {
        expect(
          executableAssetReason(
            'assets/plugin.dat',
            zipOf({
              'AndroidManifest.xml': [1],
              'classes.dex': utf8.encode('dex\n035\x00'),
            }),
          ),
          'its content is a ZIP archive (such as an APK or JAR) holding '
          'classes.dex',
        );
      });

      test('a ZIP holding a native library', () {
        expect(
          executableAssetReason(
            'assets/plugin.dat',
            zipOf({
              'lib/arm64-v8a/libfoo.SO.1': [1],
            }),
          ),
          contains('lib/arm64-v8a/libfoo.SO.1'),
        );
      });
    });
  });
}

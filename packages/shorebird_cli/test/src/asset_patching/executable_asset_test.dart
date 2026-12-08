import 'dart:convert';
import 'dart:typed_data';

import 'package:shorebird_cli/src/asset_patching/executable_asset.dart';
import 'package:test/test.dart';

import '../helpers.dart';

/// A minimal stored (uncompressed) zip of [files]: local headers, central
/// directory and end record, as `zip -0` writes them.
Uint8List zipOf(Map<String, List<int>> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 0xff, v >> 8 & 0xff]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xff, v >> 8 & 0xff, v >> 16 & 0xff, v >> 24 & 0xff]);
  for (final MapEntry(key: name, value: data) in files.entries) {
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    u32(out, 0x04034b50);
    for (final v in [20, 0, 0, 0, 0]) {
      u16(out, v);
    }
    u32(out, 0); // crc (unchecked here)
    u32(out, data.length);
    u32(out, data.length);
    u16(out, nameBytes.length);
    u16(out, 0);
    out
      ..add(nameBytes)
      ..add(data);
    u32(central, 0x02014b50);
    for (final v in [20, 20, 0, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, 0);
    u32(central, data.length);
    u32(central, data.length);
    for (final v in [nameBytes.length, 0, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, 0);
    u32(central, offset);
    central.add(nameBytes);
  }
  final centralOffset = out.length;
  final centralBytes = central.takeBytes();
  out.add(centralBytes);
  u32(out, 0x06054b50);
  for (final v in [0, 0, files.length, files.length]) {
    u16(out, v);
  }
  u32(out, centralBytes.length);
  u32(out, centralOffset);
  u16(out, 0);
  return out.takeBytes();
}

String? scanInChunks(List<int> bytes, int size) {
  final scanner = ExecutableCodeScanner();
  for (var i = 0; i < bytes.length; i += size) {
    scanner.add(bytes.sublist(i, (i + size).clamp(0, bytes.length)));
  }
  return scanner.reason;
}

void main() {
  useTempWorkingDirectory();
  group('executablePathReason', () {
    test('refuses executable extensions, any case', () {
      for (final path in [
        'assets/libapp.so',
        'assets/libapp.so.1',
        'assets/libapp.so.1.2',
        'assets/LIBAPP.SO',
        'assets/foo.dylib',
        'assets/classes.dex',
        'assets/foo.odex',
        'assets/boot.oat',
        'assets/foo.jar',
        'assets/app.apk',
        'assets/app.aab',
        'classes.dex',
      ]) {
        expect(executablePathReason(path), contains('extension'), reason: path);
      }
      expect(
        executablePathReason('a/libapp.so'),
        'its .so extension marks a native library',
      );
    });

    test('refuses anything inside an Apple framework bundle', () {
      for (final path in [
        'assets/Foo.framework/Foo',
        'assets/Foo.framework/Info.plist',
        'assets/Foo.xcframework/ios-arm64/Foo.framework/Foo',
        'assets/Foo.XCFramework/Info.plist',
        'Foo.framework/',
      ]) {
        expect(
          executablePathReason(path),
          'it is inside an Apple framework bundle',
          reason: path,
        );
      }
      expect(
        executablePathReason('assets/Foo.framework'),
        'it is an Apple framework bundle',
      );
    });

    test('accepts ordinary assets that only look close', () {
      for (final path in [
        'assets/logo.png',
        'assets/also.txt',
        'assets/so/readme.md',
        'assets/dex.json',
        'assets/foo.sound',
        'assets/foo.so.bak',
        'assets/foo.jars',
        'assets/frameworks/list.json',
        'assets/my.framework.png',
        'fonts/Body.ttf',
        'packages/foo/assets/data.bin',
      ]) {
        expect(executablePathReason(path), isNull, reason: path);
      }
    });
  });

  group('executableContentReason', () {
    final png = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3];

    test('refuses native and Android bytecode magic numbers', () {
      final cases = {
        [0x7f, 0x45, 0x4c, 0x46]: 'it is an ELF binary (native code)',
        [0xfe, 0xed, 0xfa, 0xce]: 'it is a Mach-O binary (native code)',
        [0xfe, 0xed, 0xfa, 0xcf]: 'it is a Mach-O binary (native code)',
        [0xce, 0xfa, 0xed, 0xfe]: 'it is a Mach-O binary (native code)',
        [0xcf, 0xfa, 0xed, 0xfe]: 'it is a Mach-O binary (native code)',
        [0xca, 0xfe, 0xba, 0xbe]:
            'it is a Mach-O universal binary or Java class file',
        [0xca, 0xfe, 0xba, 0xbf]:
            'it is a Mach-O universal binary or Java class file',
        utf8.encode('dex\n035\x00'): 'it is Android DEX bytecode',
        utf8.encode('dey\n036\x00'): 'it is Android optimized DEX bytecode',
        utf8.encode('cdex001\x00'): 'it is Android compact DEX bytecode',
        utf8.encode('vdex027\x00'): 'it is Android verified DEX bytecode',
      };
      for (final MapEntry(key: magic, value: reason) in cases.entries) {
        final file = [...magic, ...List.filled(12 - magic.length, 0)];
        expect(executableContentReason(file), reason);
        // Split across chunks, one byte at a time.
        expect(scanInChunks(file, 1), reason);
      }
    });

    test('accepts text that only starts like a bytecode tag', () {
      expect(executableContentReason(utf8.encode('dex\nfoo\nbar\n')), isNull);
      expect(executableContentReason(utf8.encode('vdex is a word')), isNull);
    });

    test('accepts ordinary content, short files and empty files', () {
      expect(executableContentReason(png), isNull);
      expect(executableContentReason(utf8.encode('{"a": 1}')), isNull);
      expect(executableContentReason([0x7f, 0x45, 0x4c, 0x46, 0]), isNull);
      expect(executableContentReason(const []), isNull);
      expect(executableContentReason(utf8.encode('PK')), isNull);
    });

    test('refuses an archive holding DEX, native code or a framework', () {
      for (final name in [
        'classes.dex',
        'classes2.dex',
        'lib/arm64-v8a/libapp.so',
        'Foo.framework/Foo',
        'nested/inner.jar',
      ]) {
        final zip = zipOf({
          'res/a.png': png,
          name: const [1, 2, 3],
        });
        expect(
          executableContentReason(zip),
          'it is an archive containing $name',
        );
        for (final size in [1, 7, 64]) {
          expect(scanInChunks(zip, size), contains(name), reason: '$size');
        }
      }
    });

    test('finds an archive appended to other data', () {
      final zip = zipOf({
        'classes.dex': const [1],
      });
      expect(
        executableContentReason([...png, ...zip]),
        'it is an archive containing classes.dex',
      );
    });

    test('accepts an archive of ordinary files', () {
      final zip = zipOf({
        'animation.json': utf8.encode('{}'),
        'images/img_0.png': png,
      });
      expect(executableContentReason(zip), isNull);
      expect(scanInChunks(zip, 3), isNull);
    });

    test('refuses a stored entry that is a binary, whatever its name', () {
      final elf = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0, 0, 0];
      final zip = zipOf({'res/a.png': png, 'lib/payload.bin': elf});
      const reason = 'it is an archive whose entry lib/payload.bin is a binary';
      expect(executableContentReason(zip), reason);
      for (final size in [1, 7, 64]) {
        expect(scanInChunks(zip, size), reason, reason: '$size');
      }
    });

    test('a header that never completes does not hide what follows', () {
      // A local header claiming a 65535-byte name, then a real zip.
      final fake = [0x50, 0x4b, 0x03, 0x04, ...List.filled(22, 0), 0xff, 0xff];
      final zip = zipOf({
        'classes.dex': const [1],
      });
      const reason = 'it is an archive containing classes.dex';
      expect(executableContentReason([...fake, 0, 0, ...zip]), reason);
      for (final size in [1, 7, 64, 4096]) {
        expect(
          scanInChunks([...fake, 0, 0, ...zip], size),
          reason,
          reason: '$size',
        );
      }
    });

    test('refuses overlapping fake headers within bounded work', () {
      // 300 local headers, each claiming a 65535-byte name that covers the
      // ones after it: about 19 MiB of names in 74 KiB.
      final header = [
        0x50,
        0x4b,
        0x03,
        0x04,
        ...List.filled(22, 0),
        0xff,
        0xff,
      ];
      final bytes = [
        for (var i = 0; i < 300; i++) ...[...header, 0, 0],
        ...List.filled(0x10000, 0),
      ];
      const reason = 'it holds more zip entry names than can be checked';
      expect(executableContentReason(bytes), reason);
      expect(scanInChunks(bytes, 4096), reason);
    });

    test('refuses dense headers whose data never arrives', () {
      // Local headers 30 bytes apart, each with no name and a 65535-byte
      // extra field, so each waits on data about 64 KiB past it and is read
      // again with every chunk until then.
      final header = [
        0x50,
        0x4b,
        0x03,
        0x04,
        ...List.filled(22, 0),
        0,
        0,
        0xff,
        0xff,
      ];
      List<int> headers(int count) => [
        for (var i = 0; i < count; i++) ...header,
      ];
      // About 17 reads each at 4 KiB chunks: under the cap for 1 MiB.
      expect(scanInChunks(headers(35000), 4096), isNull);
      const reason = 'it holds more zip headers than can be checked';
      expect(scanInChunks(headers(280000), 4096), reason);
    });

    test('ignores headers whose name runs past the end', () {
      final zip = zipOf({
        'classes.dex': const [1],
      });
      // The first local header, cut off midway through its name.
      expect(executableContentReason(zip.sublist(0, 35)), isNull);
    });
  });
}

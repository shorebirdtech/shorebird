// cspell:words dataoff datasize dylibs fileoff filesize linkedit malloc ncmds
// cspell:words segname userland vmaddr
import 'dart:convert';
import 'dart:typed_data';

import 'package:macho/macho.dart';
import 'package:test/test.dart';

/// Finds the `(dataoff, datasize)` of `LC_DYLD_CHAINED_FIXUPS` in [bytes].
({int dataoff, int datasize})? _findChainedFixupsCommand(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final ncmds = data.getUint32(16, Endian.little);
  var offset = 32;
  for (var i = 0; i < ncmds; i++) {
    final cmd = data.getUint32(offset, Endian.little);
    final cmdsize = data.getUint32(offset + 4, Endian.little);
    if (cmd == MachOLoadCommandType.dyldChainedFixups) {
      expect(cmdsize, equals(16));
      return (
        dataoff: data.getUint32(offset + 8, Endian.little),
        datasize: data.getUint32(offset + 12, Endian.little),
      );
    }
    offset += cmdsize;
  }
  return null;
}

String _readCString(Uint8List bytes, int offset) {
  var end = offset;
  while (end < bytes.length && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(bytes.sublist(offset, end));
}

void main() {
  group(MachOChainedFixup, () {
    test('constructs rebase and bind models from package:macho/macho.dart', () {
      const rebase = MachOChainedFixup.rebase(
        address: 0x2000,
        target: 0x1040,
      );
      expect(rebase.address, equals(0x2000));
      expect(rebase.isBind, isFalse);
      expect(rebase.target, equals(0x1040));
      expect(rebase.symbolName, isNull);
      expect(rebase.addend, equals(0));
      expect(rebase.libOrdinal, equals(0));
      expect(rebase.isWeakImport, isFalse);

      const bind = MachOChainedFixup.bind(
        address: 0x2008,
        symbolName: '_objc_msgSend',
        addend: 16,
        libOrdinal: 2,
        isWeakImport: true,
      );
      expect(bind.address, equals(0x2008));
      expect(bind.isBind, isTrue);
      expect(bind.target, isNull);
      expect(bind.symbolName, equals('_objc_msgSend'));
      expect(bind.addend, equals(16));
      expect(bind.libOrdinal, equals(2));
      expect(bind.isWeakImport, isTrue);
    });

    test('exports LC_DYLD_CHAINED_FIXUPS load command constant', () {
      expect(MachOLoadCommandType.dyldChainedFixups, equals(0x80000034));
    });
  });

  group('MachOBuilder chained fixups encoding', () {
    const parser = MachOParser();

    test('emits LC_DYLD_CHAINED_FIXUPS, segment starts, imports, and '
        'DYLD_CHAINED_PTR_64_OFFSET rebase/bind pointer slots', () {
      final bytes = MachOBuilder.buildThin(
        constSections: {'__DATA,__const': Uint8List(32)},
        chainedFixups: const [
          MachOChainedFixup.bind(
            address: 0x2018,
            symbolName: '_malloc',
            addend: 8,
          ),
          MachOChainedFixup.rebase(
            address: 0x2000,
            target: 0x1004,
          ),
          MachOChainedFixup.bind(
            address: 0x2008,
            symbolName: '_malloc',
            addend: 4,
          ),
          MachOChainedFixup.bind(
            address: 0x2010,
            symbolName: '_weak_sym',
            libOrdinal: 2,
            isWeakImport: true,
          ),
        ],
      );

      final parsed = parser.parse(bytes);
      final slice = parsed.slices.single;
      final dataSeg = slice.segments.firstWhere((s) => s.name == '__DATA');
      final linkedit = slice.segments.firstWhere((s) => s.name == '__LINKEDIT');
      expect(dataSeg.vmaddr, equals(0x2000));

      final cmd = _findChainedFixupsCommand(bytes);
      expect(cmd, isNotNull);
      expect(cmd!.dataoff, greaterThanOrEqualTo(linkedit.fileoff));
      expect(
        cmd.dataoff + cmd.datasize,
        lessThanOrEqualTo(linkedit.fileoff + linkedit.filesize),
      );

      final fixupBlob = Uint8List.sublistView(
        bytes,
        cmd.dataoff,
        cmd.dataoff + cmd.datasize,
      );
      final header = ByteData.sublistView(fixupBlob);
      expect(header.getUint32(0, Endian.little), equals(0)); // version
      final startsOff = header.getUint32(4, Endian.little);
      final importsOff = header.getUint32(8, Endian.little);
      final symbolsOff = header.getUint32(12, Endian.little);
      final importsCount = header.getUint32(16, Endian.little);
      final importsFormat = header.getUint32(20, Endian.little);
      final symbolsFormat = header.getUint32(24, Endian.little);

      expect(importsCount, equals(2)); // _malloc deduplicated + _weak_sym
      expect(importsFormat, equals(1));
      expect(symbolsFormat, equals(0));

      // Verify dyld_chained_starts_in_image.
      final segCount = header.getUint32(startsOff, Endian.little);
      expect(segCount, equals(slice.segments.length));
      expect(header.getUint32(startsOff + 4, Endian.little), equals(0));
      final dataSegInfoRel = header.getUint32(startsOff + 8, Endian.little);
      expect(dataSegInfoRel, greaterThan(0));
      expect(header.getUint32(startsOff + 12, Endian.little), equals(0));

      // Verify dyld_chained_starts_in_segment for __DATA.
      final segOff = startsOff + dataSegInfoRel;
      expect(header.getUint16(segOff + 4, Endian.little), equals(0x4000));
      expect(header.getUint16(segOff + 6, Endian.little), equals(6));
      expect(
        header.getUint64(segOff + 8, Endian.little),
        equals(dataSeg.vmaddr),
      );
      expect(header.getUint32(segOff + 16, Endian.little), equals(0));
      expect(header.getUint16(segOff + 20, Endian.little), equals(1));
      expect(header.getUint16(segOff + 22, Endian.little), equals(0));

      // Verify DYLD_CHAINED_IMPORT table and symbol pool.
      final imp0 = header.getUint32(importsOff, Endian.little);
      expect(imp0 & 0xff, equals(1));
      expect((imp0 >>> 8) & 1, equals(0));
      expect(_readCString(fixupBlob, symbolsOff + (imp0 >>> 9)), '_malloc');

      final imp1 = header.getUint32(importsOff + 4, Endian.little);
      expect(imp1 & 0xff, equals(2));
      expect((imp1 >>> 8) & 1, equals(1));
      expect(_readCString(fixupBlob, symbolsOff + (imp1 >>> 9)), '_weak_sym');

      // Verify encoded pointer slots in __DATA,__const (4-byte stride).
      final dataBytes = ByteData.sublistView(
        bytes,
        dataSeg.fileoff,
        dataSeg.fileoff + 32,
      );
      // Slot 0x2000: rebase -> target 0x1004, next = 2 (8 bytes / 4).
      final p0 = dataBytes.getUint64(0, Endian.little);
      expect((p0 >>> 63) & 1, equals(0));
      expect((p0 >>> 51) & 0xfff, equals(2));
      expect(p0 & 0xfffffffff, equals(0x1004));

      // Slot 0x2008: bind -> ordinal 0 (_malloc), addend 4, next = 2.
      final p1 = dataBytes.getUint64(8, Endian.little);
      expect((p1 >>> 63) & 1, equals(1));
      expect((p1 >>> 51) & 0xfff, equals(2));
      expect((p1 >>> 24) & 0xff, equals(4));
      expect(p1 & 0xffffff, equals(0));

      // Slot 0x2010: bind -> ordinal 1 (_weak_sym), addend 0, next = 2.
      final p2 = dataBytes.getUint64(16, Endian.little);
      expect((p2 >>> 63) & 1, equals(1));
      expect((p2 >>> 51) & 0xfff, equals(2));
      expect((p2 >>> 24) & 0xff, equals(0));
      expect(p2 & 0xffffff, equals(1));

      // Slot 0x2018: bind -> ordinal 0 (_malloc), addend 8, next = 0 (end).
      final p3 = dataBytes.getUint64(24, Endian.little);
      expect((p3 >>> 63) & 1, equals(1));
      expect((p3 >>> 51) & 0xfff, equals(0));
      expect((p3 >>> 24) & 0xff, equals(8));
      expect(p3 & 0xffffff, equals(0));
    });

    test('encodes DYLD_CHAINED_IMPORT_ADDEND and DYLD_CHAINED_IMPORT_ADDEND64 '
        'with ARM64E and ARM64E_USERLAND24 pointer formats', () {
      // Format 2 (IMPORT_ADDEND) + ARM64E_USERLAND (9), stride 8.
      final bytesAddend = MachOBuilder.buildThin(
        constSections: {'__DATA,__const': Uint8List(24)},
        chainedPointerFormat: 9,
        chainedImportsFormat: 2,
        chainedFixups: const [
          MachOChainedFixup.rebase(address: 0x2000, target: 0x1008),
          MachOChainedFixup.bind(
            address: 0x2010,
            symbolName: '_sym_neg',
            addend: -16,
            libOrdinal: 3,
          ),
        ],
      );
      final cmd2 = _findChainedFixupsCommand(bytesAddend)!;
      final blob2 = Uint8List.sublistView(
        bytesAddend,
        cmd2.dataoff,
        cmd2.dataoff + cmd2.datasize,
      );
      final hdr2 = ByteData.sublistView(blob2);
      expect(hdr2.getUint32(16, Endian.little), equals(1));
      expect(hdr2.getUint32(20, Endian.little), equals(2));
      final impOff2 = hdr2.getUint32(8, Endian.little);
      final symOff2 = hdr2.getUint32(12, Endian.little);
      final impWord = hdr2.getUint32(impOff2, Endian.little);
      expect(impWord & 0xff, equals(3));
      expect(hdr2.getInt32(impOff2 + 4, Endian.little), equals(-16));
      expect(
        _readCString(blob2, symOff2 + (impWord >>> 9)),
        equals('_sym_neg'),
      );

      final dataSeg2 = parser
          .parse(bytesAddend)
          .slices
          .single
          .segments
          .firstWhere((s) => s.name == '__DATA');
      final slots2 = ByteData.sublistView(
        bytesAddend,
        dataSeg2.fileoff,
        dataSeg2.fileoff + 24,
      );
      // Rebase at 0x2000, next = 2 (16 bytes / 8-byte stride).
      final arm64eRebase = slots2.getUint64(0, Endian.little);
      expect((arm64eRebase >>> 62) & 0x3, equals(0));
      expect((arm64eRebase >>> 51) & 0x7ff, equals(2));
      expect(arm64eRebase & 0x7ffffffffff, equals(0x1008));

      // Bind at 0x2010: auth=0, bind=1 (bit 62), next=0, inline addend=0.
      final arm64eBind = slots2.getUint64(16, Endian.little);
      expect((arm64eBind >>> 63) & 1, equals(0));
      expect((arm64eBind >>> 62) & 1, equals(1));
      expect((arm64eBind >>> 51) & 0x7ff, equals(0));
      expect((arm64eBind >>> 32) & 0x7ffff, equals(0));
      expect(arm64eBind & 0xffff, equals(0));

      // Format 3 (IMPORT_ADDEND64) + ARM64E_USERLAND24 (12), stride 8.
      final bytesAddend64 = MachOBuilder.buildThin(
        constSections: {'__DATA,__const': Uint8List(16)},
        chainedPointerFormat: 12,
        chainedImportsFormat: 3,
        chainedFixups: const [
          MachOChainedFixup.bind(
            address: 0x2000,
            symbolName: '_sym64',
            addend: 0x100000020,
            libOrdinal: 4,
            isWeakImport: true,
          ),
        ],
      );
      final cmd3 = _findChainedFixupsCommand(bytesAddend64)!;
      final blob3 = Uint8List.sublistView(
        bytesAddend64,
        cmd3.dataoff,
        cmd3.dataoff + cmd3.datasize,
      );
      final hdr3 = ByteData.sublistView(blob3);
      expect(hdr3.getUint32(16, Endian.little), equals(1));
      expect(hdr3.getUint32(20, Endian.little), equals(3));
      final impOff3 = hdr3.getUint32(8, Endian.little);
      final symOff3 = hdr3.getUint32(12, Endian.little);
      final packed64 = hdr3.getUint64(impOff3, Endian.little);
      expect(packed64 & 0xffff, equals(4));
      expect((packed64 >>> 16) & 1, equals(1));
      expect(
        _readCString(blob3, symOff3 + (packed64 >>> 32)),
        equals('_sym64'),
      );
      expect(hdr3.getInt64(impOff3 + 8, Endian.little), equals(0x100000020));
    });

    test('emits DYLD_CHAINED_PTR_START_NONE for empty pages in multi-page '
        'segment', () {
      final bytes = MachOBuilder.buildThin(
        constSections: {'__DATA,__const': Uint8List(0x1020)},
        chainedPageSize: 0x1000,
        chainedPointerFormat: 2,
        chainedFixups: const [
          MachOChainedFixup.rebase(address: 0x3008, target: 0x1000),
        ],
      );

      final cmd = _findChainedFixupsCommand(bytes)!;
      final blob = Uint8List.sublistView(
        bytes,
        cmd.dataoff,
        cmd.dataoff + cmd.datasize,
      );
      final hdr = ByteData.sublistView(blob);
      expect(hdr.getUint32(16, Endian.little), equals(0)); // 0 imports
      final startsOff = hdr.getUint32(4, Endian.little);
      final segInfoRel = hdr.getUint32(startsOff + 8, Endian.little);
      final segOff = startsOff + segInfoRel;
      expect(hdr.getUint16(segOff + 4, Endian.little), equals(0x1000));
      expect(hdr.getUint16(segOff + 6, Endian.little), equals(2));
      expect(hdr.getUint16(segOff + 20, Endian.little), equals(2));
      expect(hdr.getUint16(segOff + 22, Endian.little), equals(0xffff));
      expect(hdr.getUint16(segOff + 24, Endian.little), equals(0x0008));
    });

    test('rejects invalid formats, page sizes, bounds, alignment, and '
        'overlaps', () {
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedPointerFormat: 99,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedImportsFormat: 4,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedPageSize: 0x2000,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x9000, target: 0x1000),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2002, target: 0x1000),
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
            MachOChainedFixup.rebase(address: 0x2004, target: 0x1004),
          ],
        ),
        throwsArgumentError,
      );
    });
  });
}

// cspell:words adrp cafebabe cafebabf chkstk cputype cpusubtype cstring
// cspell:words cstrings dataoff datasize dsym dsyms dysym dysymtab extdef
// cspell:words feedface feedfacf fieldmd fileoff filesize func funcs iextdefsym
// cspell:words ilocalsym indirectsymoff initprot insn insns iundefsym libobjc
// cspell:words linkedit malloc maxprot methname movz ncmds nextdefsym nfat
// cspell:words nindirectsyms nlist nlocalsym nreloc nsects nsyms nundefsym
// cspell:words objc pext pldl prfm reexp reexport reflstr reloff sectname
// cspell:words segname sizeofcmds stab stroff strsize strx symoff symtab
// cspell:words typeref uleb undf unterm userland vmaddr vmsize zerofill
import 'dart:typed_data';

import 'package:macho/macho.dart';
import 'package:test/test.dart';

void main() {
  group(MachOParser, () {
    const parser = MachOParser();

    group('isMachOBytes', () {
      test(
        'recognizes MH_MAGIC_64, MH_MAGIC, FAT_MAGIC, and FAT_MAGIC_64',
        () {
          expect(MachOParser.isMachOBytes(Uint8List(0)), isFalse);
          expect(
            MachOParser.isMachOBytes(Uint8List.fromList([1, 2, 3])),
            isFalse,
          );

          final mh64 = Uint8List(4);
          ByteData.sublistView(mh64).setUint32(
            0,
            MachOMagic.mhMagic64,
            Endian.little,
          );
          expect(MachOParser.isMachOBytes(mh64), isTrue);

          final mh32 = Uint8List(4);
          ByteData.sublistView(mh32).setUint32(
            0,
            MachOMagic.mhMagic32,
            Endian.little,
          );
          expect(MachOParser.isMachOBytes(mh32), isTrue);

          final fat32 = Uint8List(4);
          ByteData.sublistView(fat32).setUint32(
            0,
            MachOMagic.fatMagic,
          );
          expect(MachOParser.isMachOBytes(fat32), isTrue);

          final fat64 = Uint8List(4);
          ByteData.sublistView(fat64).setUint32(
            0,
            MachOMagic.fatMagic64,
          );
          expect(MachOParser.isMachOBytes(fat64), isTrue);

          final unknown = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46]);
          expect(MachOParser.isMachOBytes(unknown), isFalse);
        },
      );
    });

    group('thin 64-bit Mach-O parsing', () {
      test('parses segments, sections, symbols, exports, dylibs, ObjC, Swift, '
          'and function starts', () {
        final swiftTypes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
        final constData = Uint8List.fromList([0xaa, 0xbb, 0xcc, 0xdd]);
        final sigBytes = Uint8List.fromList([0xde, 0xad, 0xbe, 0xef]);

        final stubBytes = Uint8List(12);
        final bytes = MachOBuilder.buildThin(
          uuid: MachOBuilder.defaultUuid,
          textInstructions: [
            Arm64Encoder.movz(0, 42),
            // Branch to stub at 0x1040 from pc=0x1004 (offset +0x3c = 60).
            Arm64Encoder.bl(0x1040 - 0x1004),
            Arm64Encoder.ret(),
            Arm64Encoder.movz(0, 7),
            Arm64Encoder.ret(),
          ],
          objcClassNames: const ['AppDelegate', 'ViewController'],
          objcSelectors: const ['viewDidLoad', 'initWithFrame:'],
          swiftSections: {'__TEXT,__swift5_types': swiftTypes},
          cstrings: const ['hello_world', 'com.example.channel'],
          constSections: {'__DATA,__const': constData},
          dwarfStrings: const ['/Users/builder/project/ios'],
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__stubs',
              bytes: stubBytes,
              addr: 0x1040,
              flags: MachOSectionType.symbolStubs,
              reserved2: 12,
            ),
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__bss',
              bytes: Uint8List(16),
              flags: MachOSectionType.zerofill,
            ),
            MachOSectionSpec(
              segname: '__DWARF',
              sectname: '__debug_line_str',
              bytes: Uint8List.fromList('/Users/builder/line.swift'.codeUnits),
            ),
          ],
          symbols: const [
            MachOSymbolSpec(
              name: '_local_helper',
              nType: MachOSymbolType.nSect,
              nValue: 0x100c,
            ),
            MachOSymbolSpec(
              name: '_main',
            ),
            MachOSymbolSpec.undefined('_objc_msgSend'),
            MachOSymbolSpec.oso('/Users/builder/Runner.o'),
          ],
          indirectSymbols: const [
            2, // _objc_msgSend
            MachOSymbolType.indirectSymbolLocal,
            MachOSymbolType.indirectSymbolAbs,
          ],
          exportedSymbols: const [
            MachOExportedSymbol(name: '_main', flags: 0, offset: 0),
            MachOExportedSymbol(
              name: '_reexported_sym',
              flags: 0x08,
              offset: 0,
              reexportOrdinal: 1,
              importedName: '_orig_sym',
            ),
            MachOExportedSymbol(
              name: '_resolver_sym',
              flags: 0x10,
              offset: 0x0c,
            ),
          ],
          dylibs: const [
            MachODylib(
              name: '/usr/lib/libobjc.A.dylib',
              cmd: MachOLoadCommandType.loadDylib,
              timestamp: 2,
              currentVersion: 0x00010203,
              compatibilityVersion: 0x00010000,
            ),
            MachODylib(
              name: '@rpath/WeakSDK.framework/WeakSDK',
              cmd: MachOLoadCommandType.loadWeakDylib,
              timestamp: 2,
              currentVersion: 0x00020000,
              compatibilityVersion: 0x00010000,
            ),
            MachODylib(
              name: '@rpath/Reexport.framework/Reexport',
              cmd: MachOLoadCommandType.reexportDylib,
              timestamp: 2,
              currentVersion: 0x00010000,
              compatibilityVersion: 0x00010000,
            ),
          ],
          functionStartOffsets: const [0, 0x0c],
          codeSignatureBytes: sigBytes,
        );

        final parsed = parser.parse(bytes);
        expect(parsed.isFat, isFalse);
        expect(parsed.slices, hasLength(1));

        final slice = parsed.slices.single;
        expect(slice.header.cpuType, MachOCpuType.arm64);
        expect(slice.header.fileType, MachOFileType.execute);
        expect(slice.uuid, equals(MachOBuilder.defaultUuid));
        expect(slice.objcClassNames, ['AppDelegate', 'ViewController']);
        expect(slice.objcSelectors, ['viewDidLoad', 'initWithFrame:']);
        expect(
          slice.swiftSections['__TEXT,__swift5_types'],
          equals(swiftTypes),
        );
        expect(slice.cstrings, ['hello_world', 'com.example.channel']);
        expect(slice.constSections['__DATA,__const'], equals(constData));
        expect(
          slice.dwarfCompilePaths,
          containsAll([
            '/Users/builder/Runner.o',
            '/Users/builder/project/ios',
          ]),
        );
        expect(slice.functionStarts, [0x1000, 0x100c]);
        expect(slice.stubTargetNames[0x1040], '_objc_msgSend');
        expect(slice.callsSymbol('_objc_msgSend'), isTrue);
        expect(slice.callsSymbol('_main'), isFalse);

        expect(slice.dylibs, hasLength(3));
        expect(slice.dylibs[0].isWeak, isFalse);
        expect(slice.dylibs[0].isReexport, isFalse);
        expect(
          MachODylib.formatVersion(slice.dylibs[0].currentVersion),
          '1.2.3',
        );
        expect(slice.dylibs[1].isWeak, isTrue);
        expect(slice.dylibs[2].isReexport, isTrue);

        expect(slice.exportedSymbols, hasLength(3));
        final reexp = slice.exportedSymbols.firstWhere(
          (e) => e.name == '_reexported_sym',
        );
        expect(reexp.isReexport, isTrue);
        expect(reexp.reexportOrdinal, 1);
        expect(reexp.importedName, '_orig_sym');

        expect(slice.codeSignature, isNotNull);
        expect(slice.codeSignature!.dataoff, greaterThan(0));
        expect(slice.codeSignature!.datasize, sigBytes.length);
        expect(slice.codeSignature!.bytes, equals(sigBytes));

        const weakRefSym = MachOSymbol(
          name: '_weak_import',
          nType: 0x01,
          nSect: 0,
          nDesc: 0x0040,
          nValue: 0,
        );
        expect(weakRefSym.isWeakRef, isTrue);

        const emptyInsn = MachOCanonicalInstruction(address: 0, tokens: '');
        expect(emptyInsn.exceedsTokens(1), isFalse);

        final dysym = slice.dysymtab!;
        expect(dysym.ilocalsym, 0);
        expect(dysym.nlocalsym, 2);
        expect(dysym.iextdefsym, 2);
        expect(dysym.nextdefsym, 1);
        expect(dysym.iundefsym, 3);
        expect(dysym.nundefsym, 1);
        expect(dysym.indirectsymoff, greaterThan(0));
        expect(dysym.nindirectsyms, 3);

        final textSect = slice.textSection!;
        expect(textSect.offset, greaterThan(0));
        expect(textSect.align, 2);
        expect(textSect.reloff, 0);
        expect(textSect.nreloc, 0);
        expect(textSect.reserved3, 0);

        final textSeg = slice.segments.first;
        expect(textSeg.vmsize, greaterThan(0));
        expect(textSeg.maxprot, 5);
        expect(textSeg.initprot, 5);
        expect(textSeg.flags, 0);

        final firstSym = slice.symbols.first;
        expect(firstSym.nSect, 1);
        expect(firstSym.nDesc, 0);
        expect(firstSym.isWeakRef, isFalse);
      });

      test('parses exports from legacy LC_DYLD_INFO_ONLY command', () {
        final bytes = MachOBuilder.buildThin(
          exportedSymbols: const [
            MachOExportedSymbol(name: '_legacy_export', flags: 0, offset: 0),
            MachOExportedSymbol(
              name: '_same_name_reexport',
              flags: 0x08,
              offset: 0,
              reexportOrdinal: 1,
            ),
          ],
          useLegacyDyldInfo: true,
        );

        final slice = parser.parse(bytes).slices.single;
        expect(
          slice.exportedSymbols.map((e) => e.name),
          containsAll(['_legacy_export', '_same_name_reexport']),
        );
      });
    });

    group('Universal (fat) Mach-O parsing', () {
      test('parses 32-bit fat Mach-O (0xcafebabe) and sorts slices', () {
        final x86Slice = MachOBuilder.buildThin(
          cpuType: MachOCpuType.x86_64,
          textInstructions: [0x90909090],
        );
        final armSliceSub1 = MachOBuilder.buildThin(
          cpuSubtype: 1,
          textInstructions: [Arm64Encoder.ret()],
        );
        final armSliceSub0 = MachOBuilder.buildThin(
          textInstructions: [Arm64Encoder.ret()],
        );

        final fatBytes = MachOBuilder.buildFat([
          armSliceSub1,
          armSliceSub0,
          x86Slice,
        ]);
        final parsed = parser.parse(fatBytes);

        expect(parsed.isFat, isTrue);
        expect(parsed.slices, hasLength(3));
        expect(parsed.slices[0].header.cpuType, MachOCpuType.x86_64);
        expect(parsed.slices[1].header.cpuType, MachOCpuType.arm64);
        expect(parsed.slices[1].header.cpuSubtype, 0);
        expect(parsed.slices[2].header.cpuSubtype, 1);
      });

      test('parses 64-bit fat Mach-O (0xcafebabf)', () {
        final armSlice = MachOBuilder.buildThin(
          textInstructions: [Arm64Encoder.ret()],
        );
        final fat64Bytes = MachOBuilder.buildFat(
          [armSlice],
          is64BitFat: true,
        );
        final parsed = parser.parse(fat64Bytes);

        expect(parsed.isFat, isTrue);
        expect(parsed.slices, hasLength(1));
        expect(parsed.slices.single.header.cpuType, MachOCpuType.arm64);
      });
    });

    group('companion .dSYM resolution and instruction canonicalization', () {
      test('resolves stripped function names via companion dSYM and '
          'canonicalizes b, bl, and adrp instructions', () {
        // Stripped binary: no symbols in LC_SYMTAB, only LC_FUNCTION_STARTS
        // and __TEXT,__cstring at 0x2000.
        final binaryBytes = MachOBuilder.buildThin(
          cstrings: const ['greeting'],
          cstringVmaddr: 0x2000,
          textInstructions: [
            // 0x1000: func 0 (_first_func in dSYM)
            // ADRP x0, +1 page (0x2000) + ADD x0, x0, #0 -> resolves S:greeting
            Arm64Encoder.adrp(0, 1),
            Arm64Encoder.addImm(0, 0, 0),
            // Intra-function branch to +0xc (0x100c) from pc=0x1008 (+4)
            Arm64Encoder.b(4),
            Arm64Encoder.ret(),
            // 0x1010: func 1 (_second_func in dSYM)
            // Branch to func 0 at 0x1000 from pc=0x1010 (-16)
            Arm64Encoder.bl(-16),
            // ADRP xzr, +1 page without following ADD -> section-relative page
            Arm64Encoder.adrp(31, 1),
            // ADRP x1, -1 page -> page 0x0 (in __TEXT)
            Arm64Encoder.adrp(1, -1),
            // ADRP x2, +100 pages -> unmapped page
            Arm64Encoder.adrp(2, 100),
            // Branch to unmapped address 0x1800 from pc=0x1020
            Arm64Encoder.b(0x1800 - 0x1020),
          ],
          functionStartOffsets: const [0, 0x10],
        );

        final dsymBytes = MachOBuilder.buildDsym(
          textSize: 0x24,
          symbols: const [
            MachOSymbolSpec(name: '_first_func'),
            MachOSymbolSpec(name: '_second_func', nValue: 0x1010),
          ],
        );

        final binSlice = parser.parse(binaryBytes).slices.single;
        final dsymSlice = parser.parse(dsymBytes).slices.single;

        // Without dSYM, functions are named sub_0 and sub_1.
        final strippedFuncs = binSlice.resolveFunctions();
        expect(strippedFuncs.map((f) => f.name), ['sub_0', 'sub_1']);
        expect(strippedFuncs[0].isAnonymous, isTrue);

        // With dSYM, functions are named _first_func and _second_func.
        final resolvedFuncs = binSlice.resolveFunctions(dsymSlice: dsymSlice);
        expect(
          resolvedFuncs.map((f) => f.name),
          ['_first_func', '_second_func'],
        );
        expect(resolvedFuncs[0].isAnonymous, isFalse);
        expect(resolvedFuncs[0].tokensAt(0), 'adrp,x0,*,');
        expect(resolvedFuncs[0].tokensAt(1), 'add,x0,x0,S:greeting,');
        expect(resolvedFuncs[0].tokensAt(2), 'b,+0xc,');
        expect(resolvedFuncs[1].tokensAt(0), 'bl,_first_func,');
        expect(resolvedFuncs[1].tokensAt(1), 'adrp,xzr,__TEXT,__cstring+0x0,');
        expect(resolvedFuncs[1].tokensAt(2), 'adrp,x1,page(0x0),');
        expect(resolvedFuncs[1].tokensAt(3), 'adrp,x2,page(0x65000),');
        expect(resolvedFuncs[1].tokensAt(4), 'b,0x1800,');
      });

      test('handles non-ARM64 or unaligned text bytes', () {
        final slice = MachOSlice(
          header: const MachOHeader(
            cpuType: MachOCpuType.x86_64,
            cpuSubtype: 3,
            fileType: MachOFileType.execute,
            ncmds: 0,
            sizeofcmds: 0,
            flags: 0,
          ),
          uuid: null,
          segments: const [],
          sections: [
            MachOSection(
              segname: '__TEXT',
              sectname: '__text',
              addr: 0x1000,
              size: 5,
              offset: 0,
              align: 0,
              reloff: 0,
              nreloc: 0,
              flags: 0,
              reserved1: 0,
              reserved2: 0,
              reserved3: 0,
              bytes: Uint8List.fromList([0x55, 0x48, 0x89, 0xe5, 0xc3]),
            ),
          ],
          symbols: const [],
          dysymtab: null,
          exportedSymbols: const [],
          dylibs: const [],
          functionStarts: const [],
          codeSignature: null,
          linkeditPaddingBytes: Uint8List(0),
          objcClassNames: const [],
          objcSelectors: const [],
          swiftSections: const {},
          cstrings: const [],
          constSections: const {},
          dwarfCompilePaths: const [],
          stubTargetNames: const {},
          referencedSymbols: const {},
        );

        final funcs = slice.resolveFunctions();
        expect(funcs, hasLength(1));
        expect(funcs.single.name, '__TEXT,__text');
        expect(funcs.single.instructionCount, 2);
        expect(funcs.single.tokensAt(0), 'word,0xe5894855,');
        expect(funcs.single.tokensAt(1), 'byte,0xc3,');
      });
    });

    group('corruption and truncation handling', () {
      test('throws MachOFormatException on empty or tiny input', () {
        expect(
          () => parser.parse(Uint8List(0)),
          throwsA(isA<MachOFormatException>()),
        );
        expect(
          () => parser.parse(Uint8List(3)),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test('throws MachOFormatException on unrecognized magic', () {
        expect(
          () => parser.parse(Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46])),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test('throws MachOFormatException on truncated thin header', () {
        final bytes = Uint8List(16);
        ByteData.sublistView(bytes).setUint32(
          0,
          MachOMagic.mhMagic64,
          Endian.little,
        );
        expect(
          () => parser.parse(bytes),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test('throws MachOFormatException when sizeofcmds exceeds file size', () {
        final bytes = MachOBuilder.buildThin();
        ByteData.sublistView(bytes).setUint32(20, 999999, Endian.little);
        expect(
          () => parser.parse(bytes),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test(
        'throws MachOFormatException on truncated or invalid load command',
        () {
          final bytes = MachOBuilder.buildThin();
          // Set first load command cmdsize to 4 (< 8).
          ByteData.sublistView(bytes).setUint32(36, 4, Endian.little);
          expect(
            () => parser.parse(bytes),
            throwsA(isA<MachOFormatException>()),
          );
        },
      );

      test(
        'throws MachOFormatException on out-of-bounds segment or section',
        () {
          final bytes = MachOBuilder.buildThin();
          // Set __TEXT filesize (at offset 32 + 48 = 80) past end of file.
          ByteData.sublistView(bytes).setUint64(80, 999999, Endian.little);
          expect(
            () => parser.parse(bytes),
            throwsA(isA<MachOFormatException>()),
          );

          final bytes2 = MachOBuilder.buildThin();
          // Set __TEXT,__text section size (at 32 + 72 + 40 = 144) past EOF.
          ByteData.sublistView(bytes2).setUint64(144, 999999, Endian.little);
          expect(
            () => parser.parse(bytes2),
            throwsA(isA<MachOFormatException>()),
          );
        },
      );

      test('throws MachOFormatException on out-of-bounds symtab or strx', () {
        final bytes = MachOBuilder.buildThin(
          symbols: const [MachOSymbolSpec(name: '_main')],
        );
        final data = ByteData.sublistView(bytes);
        // Find LC_SYMTAB and corrupt n_strx or symoff.
        var off = 32;
        final ncmds = data.getUint32(16, Endian.little);
        for (var i = 0; i < ncmds; i++) {
          final cmd = data.getUint32(off, Endian.little);
          final cmdsize = data.getUint32(off + 4, Endian.little);
          if (cmd == MachOLoadCommandType.symtab) {
            final symoff = data.getUint32(off + 8, Endian.little);
            // Set symbol[0].n_strx out of bounds.
            data.setUint32(symoff, 999999, Endian.little);
            break;
          }
          off += cmdsize;
        }
        expect(
          () => parser.parse(bytes),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test(
        'throws MachOFormatException on cyclic or out-of-bounds export trie',
        () {
          final bytes = MachOBuilder.buildThin(
            exportedSymbols: const [
              MachOExportedSymbol(name: '_foo', flags: 0, offset: 0),
            ],
          );
          final data = ByteData.sublistView(bytes);
          var off = 32;
          final ncmds = data.getUint32(16, Endian.little);
          for (var i = 0; i < ncmds; i++) {
            final cmd = data.getUint32(off, Endian.little);
            final cmdsize = data.getUint32(off + 4, Endian.little);
            if (cmd == MachOLoadCommandType.dyldExportsTrie) {
              final trieOff = data.getUint32(off + 8, Endian.little);
              // Root has 0 terminalSize, 1 child "_foo\0", then child offset.
              // Set child offset to 0 (cycle back to root!).
              bytes[trieOff + 2 + 5] = 0;
              break;
            }
            off += cmdsize;
          }
          expect(
            () => parser.parse(bytes),
            throwsA(isA<MachOFormatException>()),
          );
        },
      );

      test('throws MachOFormatException on corrupted fat headers', () {
        // Truncated fat header (< 8 bytes).
        final tinyFat = Uint8List(6);
        ByteData.sublistView(tinyFat).setUint32(
          0,
          MachOMagic.fatMagic,
        );
        expect(
          () => parser.parse(tinyFat),
          throwsA(isA<MachOFormatException>()),
        );

        // nfat_arch == 0.
        final zeroFat = Uint8List(8);
        ByteData.sublistView(zeroFat).setUint32(
          0,
          MachOMagic.fatMagic,
        );
        expect(
          () => parser.parse(zeroFat),
          throwsA(isA<MachOFormatException>()),
        );

        // fat_arch table truncated.
        final truncTable = Uint8List(12);
        ByteData.sublistView(truncTable)
          ..setUint32(0, MachOMagic.fatMagic)
          ..setUint32(4, 2);
        expect(
          () => parser.parse(truncTable),
          throwsA(isA<MachOFormatException>()),
        );

        // fat_arch slice out of bounds.
        final armSlice = MachOBuilder.buildThin();
        final badSliceOff = MachOBuilder.buildFat([armSlice]);
        ByteData.sublistView(badSliceOff).setUint32(16, 999999);
        expect(
          () => parser.parse(badSliceOff),
          throwsA(isA<MachOFormatException>()),
        );

        // fat_arch CPU type mismatch with slice header.
        final mismatchCpu = MachOBuilder.buildFat([armSlice]);
        ByteData.sublistView(mismatchCpu).setUint32(
          8,
          MachOCpuType.x86_64,
        );
        expect(
          () => parser.parse(mismatchCpu),
          throwsA(isA<MachOFormatException>()),
        );

        // Slice inside fat binary has invalid magic.
        final badSliceMagic = MachOBuilder.buildFat([armSlice]);
        final sliceStart = ByteData.sublistView(badSliceMagic).getUint32(16);
        ByteData.sublistView(badSliceMagic).setUint32(
          sliceStart,
          0x12345678,
          Endian.little,
        );
        expect(
          () => parser.parse(badSliceMagic),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test('throws MachOFormatException on malformed load commands, '
          'excessive counts, and ULEB128 overflow', () {
        // Load command header truncated by sizeofcmds.
        final truncCmdHdr = MachOBuilder.buildThin();
        ByteData.sublistView(truncCmdHdr).setUint32(20, 4, Endian.little);
        expect(
          () => parser.parse(truncCmdHdr),
          throwsA(isA<MachOFormatException>()),
        );

        // Segment nsects requires more bytes than cmdsize.
        final badNsects = MachOBuilder.buildThin();
        ByteData.sublistView(badNsects).setUint32(32 + 64, 99, Endian.little);
        expect(
          () => parser.parse(badNsects),
          throwsA(isA<MachOFormatException>()),
        );

        // Excessive nsyms in LC_SYMTAB and nindirectsyms in LC_DYSYMTAB.
        final symBin = MachOBuilder.buildThin(
          symbols: const [MachOSymbolSpec(name: '_main')],
        );
        final symData = ByteData.sublistView(symBin);
        var off = 32;
        final ncmds = symData.getUint32(16, Endian.little);
        var symCmdOff = 0;
        var dysymCmdOff = 0;
        for (var i = 0; i < ncmds; i++) {
          final cmd = symData.getUint32(off, Endian.little);
          final cmdsize = symData.getUint32(off + 4, Endian.little);
          if (cmd == MachOLoadCommandType.symtab) symCmdOff = off;
          if (cmd == MachOLoadCommandType.dysymtab) dysymCmdOff = off;
          off += cmdsize;
        }
        final hugeSymBin = Uint8List.fromList(symBin);
        ByteData.sublistView(hugeSymBin).setUint32(
          symCmdOff + 12,
          2000000,
          Endian.little,
        );
        expect(
          () => parser.parse(hugeSymBin),
          throwsA(isA<MachOFormatException>()),
        );

        final hugeDysymBin = Uint8List.fromList(symBin);
        ByteData.sublistView(hugeDysymBin).setUint32(
          dysymCmdOff + 60,
          2000000,
          Endian.little,
        );
        expect(
          () => parser.parse(hugeDysymBin),
          throwsA(isA<MachOFormatException>()),
        );

        // Export trie out-of-bounds child offset, unterminated edge string,
        // and >64-bit ULEB128 overflow.
        final trieBin = MachOBuilder.buildThin(
          exportedSymbols: const [
            MachOExportedSymbol(name: '_foo', flags: 0, offset: 0),
          ],
        );
        final trieData = ByteData.sublistView(trieBin);
        var trieCmdOff = 0;
        off = 32;
        for (var i = 0; i < trieData.getUint32(16, Endian.little); i++) {
          final cmd = trieData.getUint32(off, Endian.little);
          final cmdsize = trieData.getUint32(off + 4, Endian.little);
          if (cmd == MachOLoadCommandType.dyldExportsTrie) trieCmdOff = off;
          off += cmdsize;
        }
        final trieOff = trieData.getUint32(trieCmdOff + 8, Endian.little);
        final trieSize = trieData.getUint32(trieCmdOff + 12, Endian.little);

        // Out-of-bounds child offset.
        final oobChild = Uint8List.fromList(trieBin);
        oobChild[trieOff + 2 + 5] = 0x7f;
        expect(
          () => parser.parse(oobChild),
          throwsA(isA<MachOFormatException>()),
        );

        // Unterminated edge string (fill trie with non-zero bytes after child
        // count).
        final untermEdge = Uint8List.fromList(trieBin);
        for (var i = trieOff + 2; i < trieOff + trieSize; i++) {
          untermEdge[i] = 0x41;
        }
        expect(
          () => parser.parse(untermEdge),
          throwsA(isA<MachOFormatException>()),
        );

        // ULEB128 > 64-bit overflow (10 continuation bytes with 0x80 set).
        final ulebOverflow = Uint8List.fromList(trieBin);
        for (var i = 0; i < 11 && trieOff + i < trieOff + trieSize; i++) {
          ulebOverflow[trieOff + i] = 0x81;
        }
        expect(
          () => parser.parse(ulebOverflow),
          throwsA(isA<MachOFormatException>()),
        );

        // dylib_command nameOffset out of bounds.
        final dylibBin = MachOBuilder.buildThin(
          dylibs: const [
            MachODylib(
              name: '/usr/lib/libSystem.B.dylib',
              cmd: MachOLoadCommandType.loadDylib,
              timestamp: 2,
              currentVersion: 1,
              compatibilityVersion: 1,
            ),
          ],
        );
        final dylibData = ByteData.sublistView(dylibBin);
        off = 32;
        for (var i = 0; i < dylibData.getUint32(16, Endian.little); i++) {
          final cmd = dylibData.getUint32(off, Endian.little);
          final cmdsize = dylibData.getUint32(off + 4, Endian.little);
          if (cmd == MachOLoadCommandType.loadDylib) {
            dylibData.setUint32(off + 8, 9999, Endian.little);
            break;
          }
          off += cmdsize;
        }
        expect(
          () => parser.parse(dylibBin),
          throwsA(isA<MachOFormatException>()),
        );

        // Non-null-terminated trailing string in __TEXT,__cstring and N_SO /
        // N_SOL stabs.
        final untermCstr = MachOBuilder.buildThin(
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__cstring',
              bytes: Uint8List.fromList([0x61, 0x62, 0x63]),
            ),
          ],
          symbols: const [
            MachOSymbolSpec(
              name: '/src/main.c',
              nType: MachOSymbolType.nSo,
              nSect: 0,
              nValue: 0,
            ),
            MachOSymbolSpec(
              name: '/src/header.h',
              nType: MachOSymbolType.nSol,
              nSect: 0,
              nValue: 0,
            ),
          ],
        );
        final untermSlice = parser.parse(untermCstr).slices.single;
        expect(untermSlice.cstrings, ['abc']);
        expect(
          untermSlice.dwarfCompilePaths,
          containsAll(['/src/main.c', '/src/header.h']),
        );
      });
    });

    group('ADRP-based data references', () {
      test('names ADD and load/store targets by section offset', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // adrp x8, 0x4000; add x8, x8, #0x10: a global's address.
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.addImm(8, 8, 0x10),
                  // adrp x9, 0x4000; ldr w10, [x9, #0x8]; str w10, [x9, #0xc]
                  Arm64Encoder.adrp(9, 3),
                  0xb9400928,
                  0xb9000d2a,
                  // adrp x11, 0x4000; ldr q0, [x11, #0x10]
                  Arm64Encoder.adrp(11, 3),
                  0x3dc00560,
                  // adrp x12, 0x1000; add x12, x12, #0: a function address.
                  Arm64Encoder.adrp(12, 0),
                  Arm64Encoder.addImm(12, 12, 0),
                  Arm64Encoder.ret(),
                ],
                extraSections: [
                  MachOSectionSpec(
                    segname: '__DATA',
                    sectname: '__data',
                    bytes: Uint8List(0x20),
                    addr: 0x4000,
                  ),
                ],
                symbols: const [MachOSymbolSpec(name: '_main')],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,*,');
        expect(func.tokensAt(1), 'add,x8,x8,__DATA,__data+0x10,');
        expect(func.tokensAt(2), 'adrp,x9,*,');
        expect(func.tokensAt(3), 'insn,0xb9400128,x9,__DATA,__data+0x8,');
        expect(func.tokensAt(4), 'insn,0xb900012a,x9,__DATA,__data+0xc,');
        expect(func.tokensAt(5), 'adrp,x11,*,');
        expect(func.tokensAt(6), 'insn,0x3dc00160,x11,__DATA,__data+0x10,');
        expect(func.tokensAt(7), 'adrp,x12,*,');
        expect(func.tokensAt(8), 'add,x12,x12,_main,');
      });

      test('keeps the page and the raw instruction for an address outside '
          'every section', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // adrp x8, 0x4000; add x8, x8, #0x40: past __data.
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.addImm(8, 8, 0x40),
                  // adrp x9, 0x4000; str x8, [x9]: x8 holds an address now,
                  // then x9's page is stored through x9 itself.
                  Arm64Encoder.adrp(9, 3),
                  0xf9000128,
                  0xf9000529,
                  Arm64Encoder.ret(),
                ],
                extraSections: [
                  MachOSectionSpec(
                    segname: '__DATA',
                    sectname: '__data',
                    bytes: Uint8List(0x20),
                    addr: 0x4000,
                  ),
                ],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,__DATA,__data+0x0,');
        expect(func.tokensAt(1), startsWith('insn,'));
        expect(func.tokensAt(2), 'adrp,x9,__DATA,__data+0x0,');
        expect(func.tokensAt(3), 'insn,0xf9000128,x9,__DATA,__data+0x0,');
        expect(func.tokensAt(4), 'insn,0xf9000129,x9,__DATA,__data+0x8,');
      });

      test('drops a page in x0-x18 at a call and keeps one in x19-x28', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // adrp x8; ldr w9, [x8, #0x8]; bl: x8 is clobbered.
                  Arm64Encoder.adrp(8, 3),
                  0xb9400909,
                  Arm64Encoder.bl(0x100),
                  // adrp x19; ldr w9, [x19, #0x8]; blr x16: x19 survives.
                  Arm64Encoder.adrp(19, 3),
                  0xb9400a69,
                  0xd63f0200,
                  Arm64Encoder.ret(),
                ],
                extraSections: [
                  MachOSectionSpec(
                    segname: '__DATA',
                    sectname: '__data',
                    bytes: Uint8List(0x20),
                    addr: 0x4000,
                  ),
                ],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,*,');
        expect(func.tokensAt(3), 'adrp,x19,__DATA,__data+0x0,');
      });

      test('keeps the page of an ADRP whose register is stored', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // adrp x8, 0x4000; adrp x9, 0x4000; str x8, [x9]
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.adrp(9, 3),
                  0xf9000128,
                  Arm64Encoder.ret(),
                ],
                extraSections: [
                  MachOSectionSpec(
                    segname: '__DATA',
                    sectname: '__data',
                    bytes: Uint8List(0x20),
                    addr: 0x4000,
                  ),
                ],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,__DATA,__data+0x0,');
        expect(func.tokensAt(1), 'adrp,x9,*,');
      });

      test('does not evict tracked registers on PRFM prefetch', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // adrp x0, 0x4000; adrp x9, 0x4000;
                  // prfm pldl1keep, [x9, #0x8]; ldr x10, [x0, #0x8]
                  Arm64Encoder.adrp(0, 3),
                  Arm64Encoder.adrp(9, 3),
                  0xf9800520,
                  Arm64Encoder.ldr(10, 0, 8),
                  Arm64Encoder.ret(),
                ],
                extraSections: [
                  MachOSectionSpec(
                    segname: '__DATA',
                    sectname: '__data',
                    bytes: Uint8List(0x20),
                    addr: 0x4000,
                  ),
                ],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x0,*,');
        expect(func.tokensAt(1), 'adrp,x9,*,');
        expect(func.tokensAt(2), 'insn,0xf9800120,x9,__DATA,__data+0x8,');
        expect(func.tokensAt(3), 'insn,0xf940000a,x0,__DATA,__data+0x8,');
      });

      test('parseSectionOffset parses resolved section+offset tokens and '
          'rejects non-offset or string-literal tokens', () {
        expect(
          MachOCanonicalInstruction.parseSectionOffset(
            'add,x8,x8,__TEXT,__const+0x4,',
          ),
          (
            prefix: 'add,x8,x8,__TEXT,__const',
            sectionName: '__TEXT,__const',
            offset: 0x4,
          ),
        );
        expect(
          MachOCanonicalInstruction.parseSectionOffset(
            'insn,0xf940012a,x9,__DATA,__data+0x10',
          ),
          (
            prefix: 'insn,0xf940012a,x9,__DATA,__data',
            sectionName: '__DATA,__data',
            offset: 0x10,
          ),
        );
        expect(
          MachOCanonicalInstruction.parseSectionOffset(
            'adrp,x8,__DATA,__data+0x1000,',
          ),
          (
            prefix: 'adrp,x8,__DATA,__data',
            sectionName: '__DATA,__data',
            offset: 0x1000,
          ),
        );

        for (final nonOffset in const [
          'add,x8,x8,S:__DATA%2C__const+0x4,',
          'bl,+0x8,',
          'insn,0x52800020,',
          'ldr,x8,x8,G:_objc_msgSend,',
          'add,x8,x8,__TEXT,__const+0x10000000000000000,',
        ]) {
          expect(
            MachOCanonicalInstruction.parseSectionOffset(nonOffset),
            isNull,
            reason: nonOffset,
          );
        }
      });
    });

    group('GOT slot canonicalization', () {
      test('names each GOT slot by the symbol bound to it', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                extraSections: [gotSection(slotCount: 3)],
                symbols: gotSymbols,
                indirectSymbols: const [
                  2,
                  1,
                  MachOSymbolType.indirectSymbolLocal,
                ],
              ),
            )
            .slices
            .single;
        expect(slice.gotSymbolNames, {
          0x4000: r'_$s8StoreKit7ProductVMn',
          0x4008: '_objc_msgSend',
        });
      });

      test('renders ADRP+LDR and LDR-literal GOT loads by symbol', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // 0x1000: adrp x8, 0x4000; ldr x8, [x8, #8]
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.ldr(8, 8, 8),
                  // 0x1008: ldr x9, 0x4000
                  Arm64Encoder.ldrLiteral(9, 0x4000 - 0x1008),
                  // 0x100c: adrp x10, 0x4000 whose page is also copied.
                  Arm64Encoder.adrp(10, 3),
                  Arm64Encoder.ldr(11, 10, 8),
                  // mov x12, x10
                  0xaa0a03ec,
                  Arm64Encoder.ret(),
                ],
                extraSections: [gotSection()],
                symbols: gotSymbols,
                indirectSymbols: const [2, 1],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,*,');
        expect(func.tokensAt(1), 'ldr,x8,x8,G:_objc_msgSend,');
        expect(func.tokensAt(2), r'ldr,x9,G:_$s8StoreKit7ProductVMn,');
        // The MOV copies the page, so the ADRP keeps it.
        expect(func.tokensAt(3), 'adrp,x10,__DATA_CONST,__got+0x0,');
        expect(func.tokensAt(4), 'ldr,x11,x10,G:_objc_msgSend,');
      });

      test('keeps the page of an ADRP whose register outlives a branch', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.ldr(9, 8, 8),
                  Arm64Encoder.b(4),
                  Arm64Encoder.ldr(10, 8, 0),
                  Arm64Encoder.ret(),
                ],
                extraSections: [gotSection()],
                symbols: gotSymbols,
                indirectSymbols: const [2, 1],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), 'adrp,x8,__DATA_CONST,__got+0x0,');
        expect(func.tokensAt(1), 'ldr,x9,x8,G:_objc_msgSend,');
        expect(func.tokensAt(3), startsWith('insn,'));
      });

      test('keeps loads that read no bound slot as raw instructions', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // ldr x9, 0x0ffc: a literal behind the function.
                  Arm64Encoder.ldrLiteral(9, -4),
                  // adrp x8, 0x4000; ldr x8, [x8, #0x10]: past the GOT.
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.ldr(8, 8, 0x10),
                  Arm64Encoder.ret(),
                ],
                extraSections: [gotSection()],
                symbols: gotSymbols,
                indirectSymbols: const [2, 1],
              ),
            )
            .slices
            .single;
        final func = slice.resolveFunctions().single;
        expect(func.tokensAt(0), startsWith('insn,'));
        expect(func.tokensAt(1), 'adrp,x8,__DATA_CONST,__got+0x0,');
        expect(func.tokensAt(2), startsWith('insn,'));
      });

      test('keeps absolute and unmapped type references', () {
        final bytes = Uint8List(16);
        ByteData.sublistView(bytes)
          ..setUint8(0, 0x01)
          // Points at 0x80000, outside every section.
          ..setInt32(1, 0x80000 - 0x2001, Endian.little)
          ..setUint8(5, 0x18)
          ..setUint64(6, 0x1234, Endian.little);
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                extraSections: [
                  MachOSectionSpec(
                    segname: '__TEXT',
                    sectname: '__swift5_typeref',
                    bytes: bytes,
                    addr: 0x2000,
                  ),
                ],
              ),
            )
            .slices
            .single;
        expect(
          slice.canonicalSwiftTypeRefs(),
          '{1:0x80000}{24:0x4660}\x00\x00',
        );
      });

      test('keeps the page of an ADRP stored, written back, or live at the '
          'end of a function', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                textInstructions: [
                  // _a: x8 falls through into _b.
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.ldr(9, 8, 8),
                  // _b at 0x1008: reads the page _a left in x8.
                  Arm64Encoder.ldr(10, 8, 0),
                  // str x8, [sp]: the page itself is stored.
                  Arm64Encoder.adrp(8, 3),
                  Arm64Encoder.ldr(9, 8, 8),
                  0xf90003e8,
                  // ldr x9, [x8, #8]!: x8 no longer holds the page after.
                  Arm64Encoder.adrp(8, 3),
                  0xf8408d09,
                  Arm64Encoder.ldr(10, 8, 0),
                  Arm64Encoder.ret(),
                ],
                extraSections: [gotSection()],
                symbols: const [
                  ...gotSymbols,
                  MachOSymbolSpec(name: '_b', nValue: 0x1008),
                ],
                indirectSymbols: const [2, 1],
                functionStartOffsets: const [0, 8],
              ),
            )
            .slices
            .single;
        final [a, b] = slice.resolveFunctions();
        expect(a.tokensAt(0), 'adrp,x8,__DATA_CONST,__got+0x0,');
        expect(a.tokensAt(1), 'ldr,x9,x8,G:_objc_msgSend,');
        expect(b.tokensAt(0), startsWith('insn,'));
        expect(b.tokensAt(1), 'adrp,x8,__DATA_CONST,__got+0x0,');
        expect(b.tokensAt(3), startsWith('insn,'));
        expect(b.tokensAt(4), 'adrp,x8,__DATA_CONST,__got+0x0,');
        expect(b.tokensAt(6), startsWith('insn,'));
      });

      test('renders __swift5_typeref symbolic references by target', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                extraSections: [
                  typeRefSection(slotAddr: 0x4008),
                  gotSection(),
                ],
                symbols: gotSymbols,
                indirectSymbols: const [2, 1],
              ),
            )
            .slices
            .single;
        expect(slice.canonicalSwiftTypeRefs(), '{2:G:_objc_msgSend}\x00');
      });

      test('renders a reference to an unbound slot by section offset', () {
        final slice = parser
            .parse(
              MachOBuilder.buildThin(
                extraSections: [
                  typeRefSection(slotAddr: 0x4008),
                  gotSection(),
                ],
                symbols: gotSymbols,
                indirectSymbols: const [
                  MachOSymbolType.indirectSymbolLocal,
                  MachOSymbolType.indirectSymbolLocal,
                ],
              ),
            )
            .slices
            .single;
        expect(
          slice.canonicalSwiftTypeRefs(),
          '{2:__DATA_CONST,__got+0x8}\x00',
        );
        expect(
          parser
              .parse(MachOBuilder.buildThin())
              .slices
              .single
              .canonicalSwiftTypeRefs(),
          isNull,
        );
      });

      test('drops 0xff alignment padding between mangled names', () {
        String? canonical(List<int> typeRefBytes) => parser
            .parse(
              MachOBuilder.buildThin(
                extraSections: [
                  MachOSectionSpec(
                    segname: '__TEXT',
                    sectname: '__swift5_typeref',
                    bytes: Uint8List.fromList(typeRefBytes),
                    addr: 0x2000,
                  ),
                ],
              ),
            )
            .slices
            .single
            .canonicalSwiftTypeRefs();
        const names = 'Si\x00Sb\x00';
        expect(canonical([0xff, 0xff, 0xff, ...names.codeUnits]), names);
        expect(canonical([0xff, ...names.codeUnits]), names);
      });
    });

    group('LC_DYLD_CHAINED_FIXUPS parsing', () {
      ({int cmdOff, int dataOff, int dataSize}) findChainedCmd(
        Uint8List bytes,
      ) {
        final data = ByteData.sublistView(bytes);
        final ncmds = data.getUint32(16, Endian.little);
        var off = 32;
        for (var i = 0; i < ncmds; i++) {
          final cmd = data.getUint32(off, Endian.little);
          final cmdsize = data.getUint32(off + 4, Endian.little);
          if (cmd == MachOLoadCommandType.dyldChainedFixups) {
            return (
              cmdOff: off,
              dataOff: data.getUint32(off + 8, Endian.little),
              dataSize: data.getUint32(off + 12, Endian.little),
            );
          }
          off += cmdsize;
        }
        fail('LC_DYLD_CHAINED_FIXUPS not found');
      }

      test('returns empty map when LC_DYLD_CHAINED_FIXUPS is absent', () {
        final slice = parser.parse(MachOBuilder.buildThin()).slices.single;
        expect(slice.chainedFixups, isEmpty);
      });

      test('decodes DYLD_CHAINED_PTR_64_OFFSET rebase and bind chains with '
          'DYLD_CHAINED_IMPORT', () {
        final bytes = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(32)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1004),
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
            MachOChainedFixup.bind(
              address: 0x2018,
              symbolName: '_malloc',
              addend: 8,
            ),
          ],
        );

        final slice = parser.parse(bytes).slices.single;
        expect(slice.chainedFixups.keys, [0x2000, 0x2008, 0x2010, 0x2018]);

        final f0 = slice.chainedFixups[0x2000]!;
        expect(f0.isBind, isFalse);
        expect(f0.target, 0x1004);
        expect(f0.symbolName, isNull);

        final f1 = slice.chainedFixups[0x2008]!;
        expect(f1.isBind, isTrue);
        expect(f1.symbolName, '_malloc');
        expect(f1.addend, 4);
        expect(f1.libOrdinal, 1);
        expect(f1.isWeakImport, isFalse);

        final f2 = slice.chainedFixups[0x2010]!;
        expect(f2.isBind, isTrue);
        expect(f2.symbolName, '_weak_sym');
        expect(f2.addend, 0);
        expect(f2.libOrdinal, 2);
        expect(f2.isWeakImport, isTrue);

        final f3 = slice.chainedFixups[0x2018]!;
        expect(f3.isBind, isTrue);
        expect(f3.symbolName, '_malloc');
        expect(f3.addend, 8);
      });

      test('applies textVmaddr to offset-based rebases and preserves raw '
          'addresses for DYLD_CHAINED_PTR_64 across multi-page segments', () {
        // Multi-page DYLD_CHAINED_PTR_64 (format 2) with empty page 0.
        final rawPtr64 = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(0x1020)},
          chainedPageSize: 0x1000,
          chainedPointerFormat: 2,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x3008, target: 0x1000),
          ],
        );
        // Set __TEXT.vmaddr = 0x100000000 and set high8 = 0xab on slot.
        final data64 = ByteData.sublistView(rawPtr64)
          ..setUint64(32 + 24, 0x100000000, Endian.little);
        final dataSeg = parser
            .parse(rawPtr64)
            .slices
            .single
            .segments
            .firstWhere((s) => s.name == '__DATA');
        final slotOff = dataSeg.fileoff + 0x1008;
        final origSlot = data64.getUint64(slotOff, Endian.little);
        data64.setUint64(slotOff, origSlot | (0xab << 36), Endian.little);

        final parsed64 = parser.parse(rawPtr64).slices.single;
        expect(parsed64.chainedFixups.keys, [0x3008]);
        expect(parsed64.chainedFixups[0x3008]!.target, (0xab << 56) | 0x1000);

        // DYLD_CHAINED_PTR_64_OFFSET (format 6) adds __TEXT.vmaddr.
        final offsetPtr64 = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(16)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1004),
          ],
        );
        ByteData.sublistView(
          offsetPtr64,
        ).setUint64(32 + 24, 0x100000000, Endian.little);
        final parsedOffset = parser.parse(offsetPtr64).slices.single;
        expect(parsedOffset.chainedFixups[0x2000]!.target, 0x100001004);
      });

      test('decodes ARM64E auth/non-auth rebases and binds, signed 19-bit '
          'addends, IMPORT_ADDEND, and IMPORT_ADDEND64', () {
        // ARM64E (1) + IMPORT (1): non-auth rebase, auth rebase, signed bind,
        // auth bind.
        final arm64eBytes = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(32)},
          chainedPointerFormat: 1,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1004),
            MachOChainedFixup.rebase(address: 0x2008, target: 0x1008),
            MachOChainedFixup.bind(
              address: 0x2010,
              symbolName: '_fn',
              addend: -16,
            ),
            MachOChainedFixup.bind(address: 0x2018, symbolName: '_fn'),
          ],
        );
        final arm64eData = ByteData.sublistView(arm64eBytes)
          ..setUint64(32 + 24, 0x100000000, Endian.little);
        final dataSeg = parser
            .parse(arm64eBytes)
            .slices
            .single
            .segments
            .firstWhere((s) => s.name == '__DATA');
        // Flip auth=1 on slot 0x2008 (auth rebase) and slot 0x2018 (auth bind).
        final authRebaseOff = dataSeg.fileoff + 8;
        arm64eData.setUint64(
          authRebaseOff,
          arm64eData.getUint64(authRebaseOff, Endian.little) | (1 << 63),
          Endian.little,
        );
        final authBindOff = dataSeg.fileoff + 24;
        arm64eData.setUint64(
          authBindOff,
          arm64eData.getUint64(authBindOff, Endian.little) | (1 << 63),
          Endian.little,
        );

        final arm64eSlice = parser.parse(arm64eBytes).slices.single;
        expect(arm64eSlice.chainedFixups[0x2000]!.target, 0x1004);
        expect(arm64eSlice.chainedFixups[0x2008]!.target, 0x100001008);
        expect(arm64eSlice.chainedFixups[0x2010]!.addend, -16);
        expect(arm64eSlice.chainedFixups[0x2018]!.isBind, isTrue);
        expect(arm64eSlice.chainedFixups[0x2018]!.symbolName, '_fn');
        expect(arm64eSlice.chainedFixups[0x2018]!.addend, 0);

        // ARM64E_USERLAND (9) + IMPORT_ADDEND (2).
        final addendBytes = MachOBuilder.buildThin(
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
        ByteData.sublistView(
          addendBytes,
        ).setUint64(32 + 24, 0x100000000, Endian.little);
        final addendSlice = parser.parse(addendBytes).slices.single;
        expect(addendSlice.chainedFixups[0x2000]!.target, 0x100001008);
        final negBind = addendSlice.chainedFixups[0x2010]!;
        expect(negBind.symbolName, '_sym_neg');
        expect(negBind.addend, -16);
        expect(negBind.libOrdinal, 3);

        // ARM64E_USERLAND24 (12) + IMPORT_ADDEND64 (3).
        final addend64Bytes = MachOBuilder.buildThin(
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
        final addend64Slice = parser.parse(addend64Bytes).slices.single;
        final bind64 = addend64Slice.chainedFixups[0x2000]!;
        expect(bind64.symbolName, '_sym64');
        expect(bind64.addend, 0x100000020);
        expect(bind64.libOrdinal, 4);
        expect(bind64.isWeakImport, isTrue);
      });

      test('decodes DYLD_CHAINED_PTR_START_MULTI multi-chain pages', () {
        // Build 2-page segment so segStructSize has room for 2 page_start
        // entries + 2 overflow multi-start entries when we rewrite page_count
        // to 1 and point page 0 at overflow index 1.
        final bytes = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(0x2020)},
          chainedPageSize: 0x1000,
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
            MachOChainedFixup.rebase(address: 0x2010, target: 0x1004),
            MachOChainedFixup.rebase(address: 0x4000, target: 0x1008),
          ],
        );
        final cmd = findChainedCmd(bytes);
        final data = ByteData.sublistView(bytes);
        final startsOff = data.getUint32(cmd.dataOff + 4, Endian.little);
        final startsBase = cmd.dataOff + startsOff;
        final segInfoOff =
            startsBase + data.getUint32(startsBase + 8, Endian.little);
        final dataSeg = parser
            .parse(bytes)
            .slices
            .single
            .segments
            .firstWhere((s) => s.name == '__DATA');

        // Break the chain between 0x2000 and 0x2010 (next = 0 on 0x2000), then
        // set page_count = 1, page_start[0] = 0x8001 (multi at index 1),
        // page_start[1] = 0x0000, page_start[2] = 0x8010 (last chain at 0x10).
        final slot0 = data.getUint64(dataSeg.fileoff, Endian.little);
        data
          ..setUint64(dataSeg.fileoff, slot0 & ~(0xfff << 51), Endian.little)
          ..setUint16(segInfoOff + 20, 1, Endian.little)
          ..setUint16(segInfoOff + 22, 0x8001, Endian.little)
          ..setUint16(segInfoOff + 24, 0x0000, Endian.little)
          ..setUint16(segInfoOff + 26, 0x8010, Endian.little);

        final slice = parser.parse(bytes).slices.single;
        expect(slice.chainedFixups.keys, [0x2000, 0x2010]);
        expect(slice.chainedFixups[0x2000]!.target, 0x1000);
        expect(slice.chainedFixups[0x2010]!.target, 0x1004);

        // Duplicate slot address via multi-start pointing twice to offset 0.
        final dup = Uint8List.fromList(bytes);
        ByteData.sublistView(
          dup,
        ).setUint16(segInfoOff + 26, 0x8000, Endian.little);
        expect(
          () => parser.parse(dup),
          throwsA(isA<MachOFormatException>()),
        );
      });

      test('rejects malformed and out-of-bounds LC_DYLD_CHAINED_FIXUPS '
          'tables', () {
        final base = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(32)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x1000),
            MachOChainedFixup.bind(address: 0x2008, symbolName: '_foo'),
          ],
        );
        final cmd = findChainedCmd(base);
        final baseData = ByteData.sublistView(base);
        final startsOff = baseData.getUint32(cmd.dataOff + 4, Endian.little);
        final importsOff = baseData.getUint32(cmd.dataOff + 8, Endian.little);
        final symbolsOff = baseData.getUint32(cmd.dataOff + 12, Endian.little);
        final startsBase = cmd.dataOff + startsOff;
        final segInfoOff =
            startsBase + baseData.getUint32(startsBase + 8, Endian.little);
        final dataSeg = parser
            .parse(base)
            .slices
            .single
            .segments
            .firstWhere((s) => s.name == '__DATA');

        void expectMalformed(void Function(Uint8List copy, ByteData d) mutate) {
          final copy = Uint8List.fromList(base);
          mutate(copy, ByteData.sublistView(copy));
          expect(
            () => parser.parse(copy),
            throwsA(isA<MachOFormatException>()),
          );
        }

        // cmdsize < 16.
        expectMalformed(
          (_, d) => d.setUint32(cmd.cmdOff + 4, 8, Endian.little),
        );
        // dataoff + datasize past EOF.
        expectMalformed(
          (_, d) => d.setUint32(cmd.cmdOff + 12, 999999, Endian.little),
        );
        // datasize < 28 (truncated header).
        expectMalformed(
          (_, d) => d.setUint32(cmd.cmdOff + 12, 16, Endian.little),
        );
        // Unsupported version / symbols_format / imports_format / huge count.
        expectMalformed((_, d) => d.setUint32(cmd.dataOff, 1, Endian.little));
        expectMalformed(
          (_, d) => d.setUint32(cmd.dataOff + 24, 1, Endian.little),
        );
        expectMalformed(
          (_, d) => d.setUint32(cmd.dataOff + 20, 4, Endian.little),
        );
        expectMalformed(
          (_, d) => d.setUint32(cmd.dataOff + 16, 2000000, Endian.little),
        );
        // starts_offset out of bounds.
        expectMalformed(
          (_, d) => d.setUint32(cmd.dataOff + 4, 8, Endian.little),
        );
        // importsCount == 0 with out-of-bounds imports/symbols offset.
        expectMalformed((_, d) {
          d
            ..setUint32(cmd.dataOff + 16, 0, Endian.little)
            ..setUint32(cmd.dataOff + 8, cmd.dataSize + 4, Endian.little);
        });
        // importsCount > 0 with out-of-bounds imports table.
        expectMalformed(
          (_, d) => d.setUint32(cmd.dataOff + 8, cmd.dataSize, Endian.little),
        );
        // Import name_offset out of bounds.
        expectMalformed(
          (_, d) => d.setUint32(
            cmd.dataOff + importsOff,
            (9999 << 9) | 1,
            Endian.little,
          ),
        );
        // Unterminated import symbol name.
        expectMalformed((c, _) {
          for (
            var i = cmd.dataOff + symbolsOff;
            i < cmd.dataOff + cmd.dataSize;
            i++
          ) {
            c[i] = 0x41;
          }
        });
        // seg_count > segments.length.
        expectMalformed((_, d) => d.setUint32(startsBase, 99, Endian.little));
        // seg_info_offset out of bounds.
        expectMalformed(
          (_, d) => d.setUint32(startsBase + 8, 99999, Endian.little),
        );
        // segStructSize too small.
        expectMalformed((_, d) => d.setUint32(segInfoOff, 16, Endian.little));
        // Invalid page_size (non-power-of-two).
        expectMalformed(
          (_, d) => d.setUint16(segInfoOff + 4, 0x3000, Endian.little),
        );
        // Unsupported pointer_format.
        expectMalformed(
          (_, d) => d.setUint16(segInfoOff + 6, 99, Endian.little),
        );
        // Multi-start index out of bounds.
        expectMalformed(
          (_, d) => d.setUint16(segInfoOff + 22, 0x80ff, Endian.little),
        );
        // Slot offset exceeds page_size.
        expectMalformed(
          (_, d) => d.setUint16(segInfoOff + 22, 0x3ffc, Endian.little),
        );
        // Slot offset exceeds segment.filesize.
        expectMalformed(
          (_, d) => d.setUint16(segInfoOff + 22, 0x0020, Endian.little),
        );
        // Bind ordinal out of bounds.
        expectMalformed((_, d) {
          final raw = d.getUint64(dataSeg.fileoff + 8, Endian.little);
          d.setUint64(
            dataSeg.fileoff + 8,
            (raw & ~0xffffff) | 5,
            Endian.little,
          );
        });
        // Overlapping next step (next = 1 with 4-byte stride -> 4 < 8).
        expectMalformed((_, d) {
          final raw = d.getUint64(dataSeg.fileoff, Endian.little);
          d.setUint64(
            dataSeg.fileoff,
            (raw & ~(0xfff << 51)) | (1 << 51),
            Endian.little,
          );
        });
      });
    });

    group('export-trie symbol resolution (shorebird#4630)', () {
      test(
        'resolves regular export-trie offsets relative to __TEXT image base',
        () {
          final bytes = MachOBuilder.buildThin(
            textSegmentVmaddr: 0x100000000,
            textVmaddr: 0x100001000,
            textInstructions: [
              // _exported_fn at 0x100001000 (image offset 0x1000).
              Arm64Encoder.movz(0, 1),
              Arm64Encoder.ret(),
              // _exported_helper at 0x100001008 (image offset 0x1008).
              Arm64Encoder.movz(0, 2),
              Arm64Encoder.ret(),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(
                name: '_exported_fn',
                flags: 0,
                offset: 0x1000,
              ),
              MachOExportedSymbol(
                name: '_exported_helper',
                flags: 0,
                offset: 0x1008,
              ),
              // Outside __TEXT,__text (header offset 0 and data offset) and
              // re-export / absolute exports must not pollute __text names.
              MachOExportedSymbol(name: '_header_sym', flags: 0, offset: 0),
              MachOExportedSymbol(
                name: '_data_sym',
                flags: 0,
                offset: 0x2000,
              ),
              MachOExportedSymbol(
                name: '_reexport_sym',
                flags: 0x08,
                offset: 0,
                reexportOrdinal: 1,
                importedName: '_orig',
              ),
              MachOExportedSymbol(
                name: '_abs_sym',
                flags: 0x02,
                offset: 0x1004,
              ),
            ],
          );

          final slice = parser.parse(bytes).slices.single;
          final funcs = slice.resolveFunctions();
          expect(funcs.map((f) => (f.name, f.address, f.size)), [
            ('_exported_fn', 0x100001000, 8),
            ('_exported_helper', 0x100001008, 8),
          ]);
        },
      );
    });
  });
}

/// A `__DATA_CONST,__got` of [slotCount] slots at [addr], bound by the
/// indirect symbol table from index 0.
MachOSectionSpec gotSection({int addr = 0x4000, int slotCount = 2}) =>
    MachOSectionSpec(
      segname: '__DATA_CONST',
      sectname: '__got',
      bytes: Uint8List(slotCount * 8),
      addr: addr,
      flags: MachOSectionType.nonLazySymbolPointers,
    );

/// A `__TEXT,__swift5_typeref` at [addr] holding one mangled name that is an
/// indirect (`0x02`) symbolic reference to the slot at [slotAddr].
MachOSectionSpec typeRefSection({required int slotAddr, int addr = 0x2000}) {
  final bytes = Uint8List(6);
  bytes[0] = 0x02;
  ByteData.sublistView(bytes).setInt32(1, slotAddr - (addr + 1), Endian.little);
  return MachOSectionSpec(
    segname: '__TEXT',
    sectname: '__swift5_typeref',
    bytes: bytes,
    addr: addr,
  );
}

const gotSymbols = [
  MachOSymbolSpec(name: '_main'),
  MachOSymbolSpec.undefined('_objc_msgSend'),
  MachOSymbolSpec.undefined(r'_$s8StoreKit7ProductVMn'),
];

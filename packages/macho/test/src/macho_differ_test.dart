// cspell:words adrp cafebabe cafebabf chkstk cstring cstrings dsym dsyms
// cspell:words dylib dylibs fieldmd func funcs insn insns linkedit methname
// cspell:words movz objc pext reexport symtab typeref
import 'dart:typed_data';

import 'package:macho/macho.dart';
import 'package:test/test.dart';

void main() {
  group(MachODiffer, () {
    const parser = MachOParser();
    const differ = MachODiffer();

    test('identical binaries produce MachODiffResult.identical', () {
      const identical = MachODiffResult.identical();
      expect(identical.isSafe, isTrue);
      expect(identical.differences, isEmpty);

      final bytes = MachOBuilder.buildThin(
        symbols: const [MachOSymbolSpec(name: '_main')],
        objcClassNames: const ['AppDelegate'],
        objcSelectors: const ['application:didFinishLaunchingWithOptions:'],
        cstrings: const ['hello'],
      );
      final result = differ.diffBytes(bytes, bytes);
      expect(result.isSafe, isTrue);
      expect(result.differences, isEmpty);
      expect(result.describe(), isEmpty);
    });

    group('safe differences (isSafe: true)', () {
      test('LC_UUID change is classified as safe (uuidChanged)', () {
        final oldBytes = MachOBuilder.buildThin(uuid: MachOBuilder.defaultUuid);
        final newBytes = MachOBuilder.buildThin(
          uuid: MachOBuilder.alternateUuid,
        );
        final noUuidBytes = MachOBuilder.buildThin(includeUuid: false);

        final result = differ.diffBytes(oldBytes, newBytes);
        expect(result.isSafe, isTrue);
        expect(result.safeDifferences, hasLength(1));
        expect(
          result.safeDifferences.single.kind,
          MachODifferenceKind.uuidChanged,
        );
        expect(result.describe(), contains('Safe differences (1):'));
        expect(result.describe(), contains('LC_UUID changed'));

        final resultNoUuid = differ.diffBytes(oldBytes, noUuidBytes);
        expect(resultNoUuid.isSafe, isTrue);
        expect(
          resultNoUuid.safeDifferences.single.kind,
          MachODifferenceKind.uuidChanged,
        );
        expect(resultNoUuid.describe(), contains('<none>'));
      });

      test('LC_CODE_SIGNATURE and __LINKEDIT trailing padding changes are '
          'classified as safe (codeSignaturePaddingChanged)', () {
        final unsignedBytes = MachOBuilder.buildThin(
          symbols: const [MachOSymbolSpec(name: '_main')],
          linkeditTrailingPadding: Uint8List.fromList([0, 0, 0, 0]),
        );
        final signedBytes = MachOBuilder.buildThin(
          symbols: const [MachOSymbolSpec(name: '_main')],
          linkeditTrailingPadding: Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 0]),
          codeSignatureBytes: Uint8List.fromList([0xfa, 0xde, 0x0c, 0x02]),
        );

        final result = differ.diffBytes(unsignedBytes, signedBytes);
        expect(result.isSafe, isTrue);
        expect(
          result.safeDifferences.map((d) => d.kind),
          contains(MachODifferenceKind.codeSignaturePaddingChanged),
        );
      });

      test('unused ___chkstk_darwin undefined symbol entry added or removed '
          'is classified as safe (chkstkDarwinChanged)', () {
        final withoutChkstk = MachOBuilder.buildThin(
          symbols: const [
            MachOSymbolSpec(name: '_main'),
          ],
        );
        final withChkstk = MachOBuilder.buildThin(
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec.undefined('___chkstk_darwin'),
          ],
        );

        final addedResult = differ.diffBytes(withoutChkstk, withChkstk);
        expect(addedResult.isSafe, isTrue);
        expect(
          addedResult.safeDifferences.single.kind,
          MachODifferenceKind.chkstkDarwinChanged,
        );

        final removedResult = differ.diffBytes(withChkstk, withoutChkstk);
        expect(removedResult.isSafe, isTrue);
        expect(
          removedResult.safeDifferences.single.kind,
          MachODifferenceKind.chkstkDarwinChanged,
        );
      });

      test('DWARF and N_OSO compile path changes are classified as safe '
          '(debugPathChanged)', () {
        final buildA = MachOBuilder.buildThin(
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec.oso('/Users/alice/work/Runner.o'),
          ],
          dwarfStrings: const ['/Users/alice/work'],
        );
        final buildB = MachOBuilder.buildThin(
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec.oso('/Users/bob/ci/Runner.o'),
          ],
          dwarfStrings: const ['/Users/bob/ci'],
        );

        final result = differ.diffBytes(buildA, buildB);
        expect(result.isSafe, isTrue);
        expect(
          result.safeDifferences.single.kind,
          MachODifferenceKind.debugPathChanged,
        );
      });

      test('PC-relative branch and ADRP target shifts that resolve to the '
          'same function/section produce no code diff', () {
        // Build 1: _helper at 0x1000, _main at 0x1008 calls _helper (-8 bytes)
        // and ADRPs __DATA,__const at 0x2000 (+1 page).
        final build1 = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.ret(),
            Arm64Encoder.nop(),
            // _main at 0x1008:
            Arm64Encoder.bl(-8),
            Arm64Encoder.adrp(0, 1),
            Arm64Encoder.ret(),
          ],
          constSections: {
            '__DATA,__const': Uint8List.fromList([1, 2, 3, 4]),
          },
          symbols: const [
            MachOSymbolSpec(name: '_helper'),
            MachOSymbolSpec(name: '_main', nValue: 0x1008),
          ],
          functionStartOffsets: const [0, 8],
        );

        // Build 2: _main is at 0x1000 and _helper is at 0x100c, so _main's
        // BL displacement is +12 instead of -8, but both call _helper!
        final build2 = MachOBuilder.buildThin(
          textInstructions: [
            // _main at 0x1000:
            Arm64Encoder.bl(12),
            Arm64Encoder.adrp(0, 1),
            Arm64Encoder.ret(),
            // _helper at 0x100c:
            Arm64Encoder.ret(),
            Arm64Encoder.nop(),
          ],
          constSections: {
            '__DATA,__const': Uint8List.fromList([1, 2, 3, 4]),
          },
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec(name: '_helper', nValue: 0x100c),
          ],
          functionStartOffsets: const [0, 12],
        );

        final result = differ.diffBytes(build1, build2);
        expect(result.isSafe, isTrue);
        expect(result.breakingDifferences, isEmpty);
      });
    });

    group('paired adversarial breaking differences (isSafe: false)', () {
      test('referenced ___chkstk_darwin or defined ___chkstk_darwin is '
          'classified as breaking (!isSafe)', () {
        final baseBytes = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.nop(),
            Arm64Encoder.ret(),
          ],
          symbols: const [
            MachOSymbolSpec(name: '_main'),
          ],
        );

        // Adversarial 1: ___chkstk_darwin is called via a symbol stub at
        // 0x1040.
        final calledChkstkBytes = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.bl(0x1040 - 0x1000),
            Arm64Encoder.ret(),
          ],
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__stubs',
              bytes: Uint8List(12),
              addr: 0x1040,
              flags: MachOSectionType.symbolStubs,
              reserved2: 12,
            ),
          ],
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec.undefined('___chkstk_darwin'),
          ],
          indirectSymbols: const [1],
        );

        final calledResult = differ.diffBytes(baseBytes, calledChkstkBytes);
        expect(calledResult.isSafe, isFalse);
        expect(
          calledResult.breakingDifferences.map((d) => d.kind),
          containsAll([
            MachODifferenceKind.symbolAdded,
            MachODifferenceKind.functionCodeChanged,
          ]),
        );

        // Adversarial 2: ___chkstk_darwin is a defined symbol rather than
        // undefined.
        final definedChkstkBytes = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.nop(),
            Arm64Encoder.ret(),
          ],
          symbols: const [
            MachOSymbolSpec(name: '_main'),
            MachOSymbolSpec(name: '___chkstk_darwin', nValue: 0x1004),
          ],
        );

        final definedResult = differ.diffBytes(baseBytes, definedChkstkBytes);
        expect(definedResult.isSafe, isFalse);
        expect(
          definedResult.breakingDifferences.map((d) => d.kind),
          contains(MachODifferenceKind.symbolAdded),
        );
      });

      test(
        'symbolAdded, symbolRemoved, and symbolBindingChanged are breaking',
        () {
          final oldBytes = MachOBuilder.buildThin(
            symbols: const [
              MachOSymbolSpec(name: '_keep_and_change'),
              MachOSymbolSpec(name: '_both_sym_and_exp'),
              MachOSymbolSpec(name: '_removed_sym', nValue: 0x1004),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(
                name: '_both_sym_and_exp',
                flags: 0,
                offset: 0,
              ),
              MachOExportedSymbol(name: '_export_only', flags: 0, offset: 0),
            ],
          );
          final newBytes = MachOBuilder.buildThin(
            symbols: const [
              // Changed from external to local + weak def.
              MachOSymbolSpec(
                name: '_keep_and_change',
                nType: MachOSymbolType.nSect | MachOSymbolType.nPext,
                nDesc: 0x0080,
              ),
              MachOSymbolSpec(name: '_both_sym_and_exp'),
              MachOSymbolSpec(name: '_added_sym', nValue: 0x1004),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(
                name: '_both_sym_and_exp',
                flags: 0x04,
                offset: 0,
              ),
              MachOExportedSymbol(name: '_export_only', flags: 0x04, offset: 0),
            ],
          );

          final result = differ.diffBytes(oldBytes, newBytes);
          expect(result.isSafe, isFalse);
          final kinds = result.breakingDifferences.map((d) => d.kind).toList();
          expect(
            kinds,
            containsAll([
              MachODifferenceKind.symbolAdded,
              MachODifferenceKind.symbolRemoved,
              MachODifferenceKind.symbolBindingChanged,
            ]),
          );
          expect(result.describe(), contains('Breaking differences'));
        },
      );

      test('objcClassAdded, objcClassRemoved, objcSelectorAdded, and '
          'objcSelectorRemoved are breaking', () {
        final oldBytes = MachOBuilder.buildThin(
          objcClassNames: const ['AppDelegate', 'OldView'],
          objcSelectors: const ['init', 'oldMethod:'],
        );
        final newBytes = MachOBuilder.buildThin(
          objcClassNames: const ['AppDelegate', 'NewView'],
          objcSelectors: const ['init', 'newMethod:'],
        );

        final result = differ.diffBytes(oldBytes, newBytes);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          containsAll([
            MachODifferenceKind.objcClassAdded,
            MachODifferenceKind.objcClassRemoved,
            MachODifferenceKind.objcSelectorAdded,
            MachODifferenceKind.objcSelectorRemoved,
          ]),
        );
      });

      test('modified __swift5_* sections emit swiftDescriptorChanged while '
          'added or removed ones emit sectionAdded/sectionRemoved', () {
        final oldBytes = MachOBuilder.buildThin(
          swiftSections: {
            '__TEXT,__swift5_types': Uint8List.fromList([1, 2, 3, 4]),
            '__TEXT,__swift5_proto': Uint8List.fromList([5, 6, 7, 8]),
          },
        );
        final newBytes = MachOBuilder.buildThin(
          swiftSections: {
            '__TEXT,__swift5_types': Uint8List.fromList([1, 2, 3, 99]),
            '__TEXT,__swift5_fieldmd': Uint8List.fromList([9, 10, 11, 12]),
          },
        );

        final result = differ.diffBytes(oldBytes, newBytes);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => (d.kind, d.description)),
          unorderedEquals([
            (
              MachODifferenceKind.sectionAdded,
              'Section added: __TEXT,__swift5_fieldmd',
            ),
            (
              MachODifferenceKind.sectionRemoved,
              'Section removed: __TEXT,__swift5_proto',
            ),
            (
              MachODifferenceKind.swiftDescriptorChanged,
              'Swift descriptor section changed: __TEXT,__swift5_types',
            ),
          ]),
        );
      });

      test('cstringLiteralChanged is breaking on added, removed, or reordered '
          'C strings', () {
        final oldBytes = MachOBuilder.buildThin(
          cstrings: const ['alpha', 'beta'],
        );
        final newBytes = MachOBuilder.buildThin(
          cstrings: const ['alpha', 'gamma'],
        );
        final reorderedBytes = MachOBuilder.buildThin(
          cstrings: const ['beta', 'alpha'],
        );

        final result = differ.diffBytes(oldBytes, newBytes);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          contains(MachODifferenceKind.cstringLiteralChanged),
        );
        expect(
          result.breakingDifferences.map((d) => d.description),
          containsAll([
            'C string literal added: string(len=5)',
            'C string literal removed: string(len=4)',
          ]),
        );
        expect(result.describe(), isNot(contains('gamma')));
        expect(result.describe(), isNot(contains('beta')));

        final reorderedResult = differ.diffBytes(oldBytes, reorderedBytes);
        expect(reorderedResult.isSafe, isFalse);
        expect(
          reorderedResult.breakingDifferences.single.kind,
          MachODifferenceKind.cstringLiteralChanged,
        );
      });

      test(
        'dylibAdded, dylibRemoved, and dylibVersionChanged are breaking',
        () {
          final oldBytes = MachOBuilder.buildThin(
            dylibs: const [
              MachODylib(
                name: '@rpath/PostHog.framework/PostHog',
                cmd: MachOLoadCommandType.loadDylib,
                timestamp: 2,
                currentVersion: 0x00030100,
                compatibilityVersion: 0x00010000,
              ),
              MachODylib(
                name: '@rpath/WeakChanged.framework/WeakChanged',
                cmd: MachOLoadCommandType.loadDylib,
                timestamp: 2,
                currentVersion: 0x00010000,
                compatibilityVersion: 0x00010000,
              ),
              MachODylib(
                name: '@rpath/Removed.framework/Removed',
                cmd: MachOLoadCommandType.loadDylib,
                timestamp: 2,
                currentVersion: 0x00010000,
                compatibilityVersion: 0x00010000,
              ),
            ],
          );
          final newBytes = MachOBuilder.buildThin(
            dylibs: const [
              MachODylib(
                name: '@rpath/PostHog.framework/PostHog',
                cmd: MachOLoadCommandType.loadDylib,
                timestamp: 2,
                currentVersion: 0x00030200,
                compatibilityVersion: 0x00010000,
              ),
              MachODylib(
                name: '@rpath/WeakChanged.framework/WeakChanged',
                cmd: MachOLoadCommandType.loadWeakDylib,
                timestamp: 2,
                currentVersion: 0x00010000,
                compatibilityVersion: 0x00010000,
              ),
              MachODylib(
                name: '@rpath/Added.framework/Added',
                cmd: MachOLoadCommandType.loadDylib,
                timestamp: 2,
                currentVersion: 0x00010000,
                compatibilityVersion: 0x00010000,
              ),
            ],
          );

          final result = differ.diffBytes(oldBytes, newBytes);
          expect(result.isSafe, isFalse);
          expect(
            result.breakingDifferences.map((d) => d.kind),
            containsAll([
              MachODifferenceKind.dylibAdded,
              MachODifferenceKind.dylibRemoved,
              MachODifferenceKind.dylibVersionChanged,
            ]),
          );
        },
      );

      test('sectionAdded, sectionRemoved, and dataChanged are breaking', () {
        final oldBytes = MachOBuilder.buildThin(
          constSections: {
            '__DATA,__const': Uint8List.fromList([1, 2, 3, 4]),
          },
          extraSections: [
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__old_custom',
              bytes: Uint8List.fromList([1]),
            ),
          ],
        );
        final newBytes = MachOBuilder.buildThin(
          constSections: {
            '__DATA,__const': Uint8List.fromList([1, 2, 3, 5]),
          },
          extraSections: [
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__new_custom',
              bytes: Uint8List.fromList([2]),
            ),
          ],
        );

        final result = differ.diffBytes(oldBytes, newBytes);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          containsAll([
            MachODifferenceKind.sectionAdded,
            MachODifferenceKind.sectionRemoved,
            MachODifferenceKind.dataChanged,
          ]),
        );
      });

      test('architectureChanged is breaking when fat slices or fileType '
          'differ', () {
        final armExec = MachOBuilder.buildThin();
        final armDylib = MachOBuilder.buildThin(
          fileType: MachOFileType.dylib,
        );
        final x86Exec = MachOBuilder.buildThin(
          cpuType: MachOCpuType.x86_64,
        );

        final fatBoth = MachOBuilder.buildFat([armExec, x86Exec]);
        final fatArmOnly = MachOBuilder.buildFat([armExec]);

        final addedSliceResult = differ.diffBytes(fatArmOnly, fatBoth);
        expect(addedSliceResult.isSafe, isFalse);
        expect(
          addedSliceResult.breakingDifferences.single.kind,
          MachODifferenceKind.architectureChanged,
        );

        final removedSliceResult = differ.diffBytes(fatBoth, fatArmOnly);
        expect(removedSliceResult.isSafe, isFalse);
        expect(
          removedSliceResult.breakingDifferences.single.kind,
          MachODifferenceKind.architectureChanged,
        );

        final fileTypeResult = differ.diffBytes(armExec, armDylib);
        expect(fileTypeResult.isSafe, isFalse);
        expect(
          fileTypeResult.breakingDifferences.single.kind,
          MachODifferenceKind.architectureChanged,
        );

        final customArch = MachOBuilder.buildThin(cpuType: 0x01000099);
        final customResult = differ.diffBytes(armExec, customArch);
        expect(customResult.isSafe, isFalse);
        expect(customResult.describe(), contains('cpu_0x1000099'));
      });

      test('unparseableBinary is breaking when old or new bytes are malformed, '
          'while malformed dSYM is ignored gracefully', () {
        final validBytes = MachOBuilder.buildThin();
        final corruptBytes = Uint8List.fromList([0x00, 0x01, 0x02, 0x03]);

        final badResult = differ.diffBytes(validBytes, corruptBytes);
        expect(badResult.isSafe, isFalse);
        expect(
          badResult.breakingDifferences.single.kind,
          MachODifferenceKind.unparseableBinary,
        );

        final badDsymResult = differ.diffBytes(
          validBytes,
          validBytes,
          oldDsymBytes: corruptBytes,
          newDsymBytes: corruptBytes,
        );
        expect(badDsymResult.isSafe, isTrue);
      });
    });

    group('functionCodeChanged and MachOCodeDiff rendering', () {
      test('detects single instruction mutation and names function via '
          'companion dSYM', () {
        final oldBin = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.movz(0, 1),
            Arm64Encoder.ret(),
          ],
          functionStartOffsets: const [0],
        );
        final newBin = MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.movz(0, 2),
            Arm64Encoder.ret(),
          ],
          functionStartOffsets: const [0],
        );
        final dsym = MachOBuilder.buildDsym(
          symbols: const [
            MachOSymbolSpec(
              name: '_[AppDelegate handleMethodCall:]',
            ),
          ],
        );

        final result = differ.diffBytes(
          oldBin,
          newBin,
          oldDsymBytes: dsym,
          newDsymBytes: dsym,
        );
        expect(result.isSafe, isFalse);
        expect(result.breakingDifferences, hasLength(1));
        final diff = result.breakingDifferences.single;
        expect(diff.kind, MachODifferenceKind.functionCodeChanged);
        expect(
          diff.description,
          contains('_[AppDelegate handleMethodCall:]'),
        );
        expect(diff.codeDiff!.oldRegion, hasLength(1));
        expect(diff.codeDiff!.newRegion, hasLength(1));
        expect(diff.codeDiff!.isDataOffsetOnly, isFalse);
        expect(result.describe(), contains('- 0x0000'));
        expect(result.describe(), contains('+ 0x0000'));
      });

      test(
        'detects anonymous function added or removed via LC_FUNCTION_STARTS',
        () {
          final oneFunc = MachOBuilder.buildThin(
            textInstructions: [
              Arm64Encoder.ret(),
            ],
            functionStartOffsets: const [0],
          );
          final twoFuncs = MachOBuilder.buildThin(
            textInstructions: [
              Arm64Encoder.ret(),
              Arm64Encoder.ret(),
            ],
            functionStartOffsets: const [0, 4],
          );

          final addedResult = differ.diff(
            parser.parse(oneFunc),
            parser.parse(twoFuncs),
          );
          expect(addedResult.isSafe, isFalse);
          expect(
            addedResult.describe(),
            contains('Function added in __TEXT,__text: sub_1'),
          );
          expect(addedResult.describe(), contains('function body added'));

          final removedResult = differ.diff(
            parser.parse(twoFuncs),
            parser.parse(oneFunc),
          );
          expect(removedResult.isSafe, isFalse);
          expect(
            removedResult.describe(),
            contains('Function removed from __TEXT,__text: sub_1'),
          );
          expect(removedResult.describe(), contains('function body removed'));
        },
      );

      test('hides all of a literal that holds commas in instructions', () {
        Uint8List build(int value, String literal) => MachOBuilder.buildThin(
          cstrings: [literal],
          cstringVmaddr: 0x2000,
          textInstructions: [
            Arm64Encoder.movz(0, value),
            Arm64Encoder.adrp(0, 1),
            Arm64Encoder.addImm(0, 0, 0),
            Arm64Encoder.movz(1, value),
          ],
        );

        final result = const MachODiffer().diffBytes(
          build(1, 'user,old-secret'),
          build(2, 'user,new-secret,100%2C'),
        );
        expect(result.hasHiddenCodeDiff, isTrue);
        // The instruction lines only: a changed literal is also named in full
        // by its own `C string literal added` or `removed` line.
        final hidden = result
            .describe()
            .split('\n')
            .where((line) => line.startsWith('      '))
            .join('\n');
        expect(hidden, contains('add x0 x0 string(len=15)'));
        expect(hidden, contains('add x0 x0 string(len=22)'));
        expect(hidden, isNot(contains('secret')));

        final full = result.describe(showFullCodeDiff: true);
        expect(full, contains('add x0 x0 S:user,old-secret'));
        expect(full, contains('add x0 x0 S:user,new-secret,100%2C'));
      });

      test('handles string literal redaction, token limits, and '
          'defaultDetailedFunctionLimit in describe()', () {
        const longInsn = MachOCanonicalInstruction(
          address: 0,
          tokens: 'adrp,x0,S:secret_api_key,extra1,extra2,',
        );
        expect(longInsn.hasStringLiteral, isTrue);
        expect(longInsn.exceedsTokens(4), isTrue);
        expect(
          longInsn.render(showLiterals: false, limit: 4),
          'adrp x0 string(len=14) extra1 ...',
        );
        expect(
          longInsn.render(showLiterals: true),
          'adrp x0 S:secret_api_key extra1 extra2',
        );

        final newRegionLongDiff = MachOCodeDiff(
          oldRegion: const [
            MachOCanonicalInstruction(address: 0, tokens: 'insn,0xd65f03c0,'),
          ],
          newRegion: [
            const MachOCanonicalInstruction(
              address: 0,
              tokens: 'adrp,x0,S:new_str,t1,t2,',
            ),
            for (var i = 1; i < 6; i++)
              MachOCanonicalInstruction(
                address: i * 4,
                tokens: 'insn,0xd503201f,',
              ),
          ],
        );
        expect(newRegionLongDiff.exceeds(4), isTrue);
        expect(newRegionLongDiff.hasStringLiterals, isTrue);

        const tokenExceedDiff = MachOCodeDiff(
          oldRegion: [
            MachOCanonicalInstruction(
              address: 0,
              tokens: 'a,b,c,d,e,',
            ),
          ],
        );
        expect(tokenExceedDiff.exceeds(4), isTrue);

        const shortLiteralDiff = MachOCodeDiff(
          oldRegion: [
            MachOCanonicalInstruction(
              address: 0,
              tokens: 'adrp,x0,S:short,',
            ),
          ],
        );
        const singleHiddenResult = MachODiffResult(
          differences: [
            MachODifference(
              kind: MachODifferenceKind.functionCodeChanged,
              description: 'Function code changed in _fn',
              codeDiff: shortLiteralDiff,
            ),
          ],
        );
        expect(singleHiddenResult.hasHiddenCodeDiff, isTrue);

        final manyInsnDiff = MachOCodeDiff(
          oldRegion: List.generate(
            6,
            (i) => MachOCanonicalInstruction(
              address: i * 4,
              tokens: i == 0 ? 'adrp,x0,S:hello,' : 'insn,0xd503201f,',
            ),
          ),
          newRegion: const [
            MachOCanonicalInstruction(address: 0, tokens: 'insn,0xd65f03c0,'),
          ],
          sizeChange: 'size 24 -> 4 bytes',
        );
        expect(manyInsnDiff.exceeds(4), isTrue);
        expect(manyInsnDiff.hasStringLiterals, isTrue);

        final diffs = List.generate(
          12,
          (i) => MachODifference(
            kind: MachODifferenceKind.functionCodeChanged,
            description: 'Function code changed in _fn_$i',
            codeDiff: manyInsnDiff,
          ),
        );
        final diffResult = MachODiffResult(differences: diffs);
        expect(diffResult.hasHiddenCodeDiff, isTrue);

        final defaultDesc = diffResult.describe();
        expect(defaultDesc, contains('size 24 -> 4 bytes'));
        expect(defaultDesc, contains('string(len=5)'));
        expect(defaultDesc, contains('- ... 2 more'));
        expect(
          defaultDesc,
          contains('... 2 more changed functions not detailed'),
        );

        final fullDesc = diffResult.describe(showFullCodeDiff: true);
        expect(fullDesc, contains('S:hello'));
        expect(fullDesc, isNot(contains('changed functions not detailed')));
      });

      group('MachOCodeDiff.isDataOffsetOnly', () {
        test('is true when every differing pair only changes a resolved '
            'section+0x offset', () {
          const offsetOnlyDiff = MachOCodeDiff(
            oldRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'adrp,x8,__DATA,__data+0x0,',
              ),
              MachOCanonicalInstruction(
                address: 0x4,
                tokens: 'insn,0xd503201f,',
              ),
              MachOCanonicalInstruction(
                address: 0x8,
                tokens: 'add,x8,x8,__TEXT,__const+0x4,',
              ),
              MachOCanonicalInstruction(
                address: 0xc,
                tokens: 'insn,0xf940012a,x9,__DATA,__data+0x8',
              ),
            ],
            newRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'adrp,x8,__DATA,__data+0x1000,',
              ),
              MachOCanonicalInstruction(
                address: 0x4,
                tokens: 'insn,0xd503201f,',
              ),
              MachOCanonicalInstruction(
                address: 0x8,
                tokens: 'add,x8,x8,__TEXT,__const+0x14,',
              ),
              MachOCanonicalInstruction(
                address: 0xc,
                tokens: 'insn,0xf940012a,x9,__DATA,__data+0x10',
              ),
            ],
          );

          expect(offsetOnlyDiff.isDataOffsetOnly, isTrue);
        });

        test('is false for empty, resized, length-mismatched, or identical '
            'regions', () {
          const emptyDiff = MachOCodeDiff();
          expect(emptyDiff.isDataOffsetOnly, isFalse);

          const resizedDiff = MachOCodeDiff(
            oldRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x4,',
              ),
            ],
            newRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x8,',
              ),
            ],
            sizeChange: 'size 8 -> 12 bytes',
          );
          expect(resizedDiff.isDataOffsetOnly, isFalse);

          const lengthMismatchDiff = MachOCodeDiff(
            oldRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x4,',
              ),
            ],
            newRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x8,',
              ),
              MachOCanonicalInstruction(
                address: 0x4,
                tokens: 'insn,0xd503201f,',
              ),
            ],
          );
          expect(lengthMismatchDiff.isDataOffsetOnly, isFalse);

          const identicalDiff = MachOCodeDiff(
            oldRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x4,',
              ),
            ],
            newRegion: [
              MachOCanonicalInstruction(
                address: 0x0,
                tokens: 'add,x8,x8,__TEXT,__const+0x4,',
              ),
            ],
          );
          expect(identicalDiff.isDataOffsetOnly, isFalse);
        });

        test('is false for opcode, operand, section, constant-immediate, '
            'branch, or string-literal edits', () {
          const cases = <String, MachOCodeDiff>{
            'constant immediate': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'insn,0x52800020,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'insn,0x52800040,',
                ),
              ],
            ),
            'opcode change': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'insn,0xf940012a,x9,__DATA,__data+0x8,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'insn,0xf900012a,x9,__DATA,__data+0x10,',
                ),
              ],
            ),
            'register operand change': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,__TEXT,__const+0x4,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x9,x8,__TEXT,__const+0x14,',
                ),
              ],
            ),
            'different section': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,__DATA,__const+0x4,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,__DATA,__data+0x4,',
                ),
              ],
            ),
            'branch offset': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'bl,+0x8,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'bl,+0x10,',
                ),
              ],
            ),
            'string literal': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,S:__DATA%2C__const+0x4,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,S:__DATA%2C__const+0x8,',
                ),
              ],
            ),
            'mixed offset and immediate': MachOCodeDiff(
              oldRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,__TEXT,__const+0x4,',
                ),
                MachOCanonicalInstruction(
                  address: 0x4,
                  tokens: 'insn,0x52800020,',
                ),
              ],
              newRegion: [
                MachOCanonicalInstruction(
                  address: 0x0,
                  tokens: 'add,x8,x8,__TEXT,__const+0x14,',
                ),
                MachOCanonicalInstruction(
                  address: 0x4,
                  tokens: 'insn,0x52800040,',
                ),
              ],
            ),
          };

          for (final entry in cases.entries) {
            expect(
              entry.value.isDataOffsetOnly,
              isFalse,
              reason: entry.key,
            );
          }
        });
      });
    });

    group('data layout', () {
      // The same code, linked twice: build B places __TEXT,__const and
      // __DATA,__data 16 bytes later, so every ADD and load immediate that
      // reaches them differs while each still names the same data.
      Uint8List build({
        required int shift,
        int globalOffset = 0x8,
        List<int> constBytes = const [1, 2, 3, 4],
      }) {
        final constAddr = 0x3000 + shift;
        final dataAddr = 0x4000 + shift;
        return MachOBuilder.buildThin(
          textInstructions: [
            Arm64Encoder.adrp(8, 2),
            Arm64Encoder.addImm(8, 8, (constAddr & 0xfff) + 0x4),
            Arm64Encoder.adrp(9, 3),
            // ldr x10, [x9, #(data + globalOffset)]
            Arm64Encoder.ldr(10, 9, (dataAddr & 0xfff) + globalOffset),
            Arm64Encoder.ret(),
          ],
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__const',
              bytes: Uint8List.fromList([...constBytes, ...List.filled(12, 0)]),
              addr: constAddr,
            ),
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__data',
              bytes: Uint8List(0x20),
              addr: dataAddr,
            ),
          ],
          symbols: const [MachOSymbolSpec(name: '_main')],
        );
      }

      test('equal code over shifted data is identical', () {
        final result = differ.diffBytes(build(shift: 0), build(shift: 0x10));
        expect(result.differences, isEmpty);
      });

      test('reading different data is a breaking code change', () {
        final result = differ.diffBytes(
          build(shift: 0),
          build(shift: 0x10, globalOffset: 0x10),
        );
        expect(result.isSafe, isFalse);
        final diff = result.breakingDifferences.single;
        expect(diff.kind, MachODifferenceKind.functionCodeChanged);
        expect(diff.codeDiff!.isDataOffsetOnly, isTrue);
      });

      group('content alignment for __const and __DATA,__data', () {
        const constA = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88];
        const constB = [0xa1, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8];
        const constC = [0xb1, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8];
        const constNew1 = [0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8];
        const constNew2 = [0xd1, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8];

        const dataChanged = MachODifferenceKind.dataChanged;
        const codeChanged = MachODifferenceKind.functionCodeChanged;

        Uint8List buildAligned(
          List<int> constBytes,
          List<int> constOffsets, {
          List<int>? dataBytes,
          List<int>? dataOffsets,
        }) => MachOBuilder.buildThin(
          textInstructions: [
            for (final off in constOffsets) ...[
              Arm64Encoder.adrp(8, 2),
              Arm64Encoder.addImm(8, 8, off),
            ],
            for (final off in dataOffsets ?? constOffsets) ...[
              Arm64Encoder.adrp(9, 3),
              Arm64Encoder.ldr(10, 9, off),
            ],
            Arm64Encoder.ret(),
          ],
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__const',
              bytes: Uint8List.fromList(constBytes),
              addr: 0x3000,
            ),
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__data',
              bytes: Uint8List.fromList(dataBytes ?? constBytes),
              addr: 0x4000,
            ),
          ],
          symbols: const [MachOSymbolSpec(name: '_main')],
        );

        List<MachODifferenceKind> breakingKinds(Uint8List a, Uint8List b) =>
            differ
                .diffBytes(a, b)
                .breakingDifferences
                .map((d) => d.kind)
                .toList();

        test('reordered blocks compare equal without code or data diffs', () {
          final result = differ.diffBytes(
            buildAligned(
              [...constA, ...constB],
              const [0x0, 0x8],
              dataBytes: [...constB, ...constC],
            ),
            buildAligned(
              [...constB, ...constA],
              const [0x8, 0x0],
              dataBytes: [...constC, ...constB],
            ),
          );
          expect(result.isSafe, isTrue);
          expect(result.differences, isEmpty);
        });

        test('inserted or edited constants report breaking dataChanged '
            'while shifted unchanged references avoid functionCodeChanged', () {
          // Non-uniform shifts (+8 for constA, +16 for constB/constC).
          expect(
            breakingKinds(
              buildAligned([...constA, ...constB, ...constC], const [0, 8, 16]),
              buildAligned(
                [...constNew1, ...constA, ...constNew2, ...constB, ...constC],
                const [8, 24, 32],
              ),
            ),
            [dataChanged, dataChanged],
          );

          const editedA = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x99];
          expect(
            breakingKinds(
              buildAligned([...constA, ...constB], const [0x0, 0x8]),
              buildAligned(
                [...editedA, ...constNew1, ...constB],
                const [0x0, 0x10],
              ),
            ),
            [dataChanged, dataChanged],
          );
        });

        test('redirecting a reference to an inserted, removed, or swapped '
            'constant reports functionCodeChanged', () {
          final base = buildAligned([...constA, ...constB], const [0x0]);
          final cases = [
            (
              'inserted',
              [...constNew1, ...constA, ...constB],
              [dataChanged, codeChanged],
            ),
            ('removed', [...constB], [dataChanged, codeChanged]),
            ('swapped', [...constB, ...constA], [codeChanged]),
          ];
          for (final (label, newConst, expectedKinds) in cases) {
            expect(
              breakingKinds(
                base,
                buildAligned(
                  newConst,
                  const [0x0],
                  dataBytes: [...constA, ...constB],
                ),
              ),
              expectedKinds,
              reason: label,
            );
          }
        });

        test('reordered constants sharing leading or trailing bytes compare '
            'equal', () {
          const leInt1 = [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00];
          const leInt2 = [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00];
          const sharedLead1 = [0x00, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66];
          const sharedLead2 = [0x00, 0x00, 0x99, 0x88, 0x77, 0x66, 0x55, 0x44];

          final result = differ.diffBytes(
            buildAligned(
              [...leInt1, ...leInt2],
              const [0x0, 0x8],
              dataBytes: [...sharedLead1, ...sharedLead2],
            ),
            buildAligned(
              [...leInt2, ...leInt1],
              const [0x8, 0x0],
              dataBytes: [...sharedLead2, ...sharedLead1],
            ),
          );
          expect(result.isSafe, isTrue);
          expect(result.differences, isEmpty);
        });

        test('inserting a constant at +0x0 that shares leading bytes with '
            'the shifted constant maps to the shifted offset', () {
          const oldConst = [0x00, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66];
          const inserted = [0x00, 0x00, 0x99, 0x88, 0x77, 0x66, 0x55, 0x44];
          final base = buildAligned(oldConst, const [0x0]);

          expect(
            breakingKinds(
              base,
              buildAligned([...inserted, ...oldConst], const [0x8]),
            ),
            [dataChanged, dataChanged],
          );
          expect(
            breakingKinds(
              base,
              buildAligned(
                [...inserted, ...oldConst],
                const [0x0],
                dataBytes: oldConst,
              ),
            ),
            [dataChanged, codeChanged],
          );
        });

        test('aligns zero-prefixed constants after many repeated zero '
            'windows', () {
          final zeros24 = List<int>.filled(24, 0);
          final leInts = [
            for (var v = 1; v <= 4; v++) ...[v, 0, 0, 0, 0, 0, 0, 0],
          ];
          const structA = [0x00, 0x00, 0x00, 0x00, 0xaa, 0xbb, 0xcc, 0xdd];

          // Pure reorder after 24 zeros and after 4 little-endian 64-bit ints.
          final reordered = differ.diffBytes(
            buildAligned(
              [...zeros24, ...structA, ...constB],
              const [0x18, 0x20],
              dataBytes: [...leInts, ...structA, ...constB],
              dataOffsets: const [0x20, 0x28],
            ),
            buildAligned(
              [...zeros24, ...constB, ...structA],
              const [0x20, 0x18],
              dataBytes: [...leInts, ...constB, ...structA],
              dataOffsets: const [0x28, 0x20],
            ),
          );
          expect(reordered.isSafe, isTrue);
          expect(reordered.differences, isEmpty);

          // Insertion before structA still maps its shifted reference cleanly.
          expect(
            breakingKinds(
              buildAligned([...zeros24, ...structA], const [0x18]),
              buildAligned(
                [...zeros24, ...constNew1, ...structA],
                const [0x20],
              ),
            ),
            [dataChanged, dataChanged],
          );
        });

        test('handles empty, short, duplicate, and exhausted runs', () {
          expect(
            breakingKinds(
              buildAligned(
                const [],
                const [],
                dataBytes: constA,
                dataOffsets: const [0x0],
              ),
              buildAligned(constA, const [], dataOffsets: const [0x0]),
            ),
            [dataChanged],
          );
          expect(
            breakingKinds(
              buildAligned(
                [...constA, ...constB, ...constA],
                const [0x0, 0x10],
                dataBytes: [...constA, 0x01],
                dataOffsets: const [0x0],
              ),
              buildAligned(
                [...constNew1, ...constA, ...constNew2],
                const [0x0, 0x10],
                dataBytes: [...constNew1, ...constB, 0x01],
                dataOffsets: const [0x0],
              ),
            ),
            containsAll([dataChanged, codeChanged]),
          );
        });
      });
    });

    group('GOT layout (shorebird#4492)', () {
      // The same code, linked twice: build B orders the GOT the other way
      // round and places it a page later, so every slot offset and page
      // differs while each load reads the same symbol.
      List<int> loads({required int pageDelta, required int msgSendOffset}) => [
        Arm64Encoder.adrp(8, pageDelta),
        Arm64Encoder.ldr(8, 8, msgSendOffset),
        Arm64Encoder.ldrLiteral(
          9,
          0x4000 + (pageDelta - 3) * 0x1000 + (8 - msgSendOffset) - 0x1008,
        ),
        Arm64Encoder.ret(),
      ];

      Uint8List build({
        required int gotAddr,
        required List<int> indirect,
        required int msgSendOffset,
        int? typeRefSlot,
      }) => MachOBuilder.buildThin(
        textInstructions: loads(
          pageDelta: (gotAddr - 0x1000) >> 12,
          msgSendOffset: msgSendOffset,
        ),
        extraSections: [
          typeRefSection(slotAddr: typeRefSlot ?? gotAddr + 8 - msgSendOffset),
          gotSection(addr: gotAddr),
        ],
        symbols: gotSymbols,
        indirectSymbols: indirect,
      );

      final buildA = build(
        gotAddr: 0x4000,
        indirect: const [2, 1],
        msgSendOffset: 8,
      );
      final buildB = build(
        gotAddr: 0x5000,
        indirect: const [1, 2],
        msgSendOffset: 0,
      );

      test('equal code over a re-laid-out GOT is identical', () {
        final result = differ.diffBytes(buildA, buildB);
        expect(result.differences, isEmpty);
      });

      test('loading a different symbol is a breaking code change', () {
        // Same layout as build A, but the ADRP+LDR reads the StoreKit slot.
        final other = build(
          gotAddr: 0x4000,
          indirect: const [2, 1],
          msgSendOffset: 0,
          typeRefSlot: 0x4000,
        );
        final result = differ.diffBytes(buildA, other);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          contains(MachODifferenceKind.functionCodeChanged),
        );
      });

      test('a type reference to a different symbol is breaking', () {
        final other = build(
          gotAddr: 0x4000,
          indirect: const [2, 1],
          msgSendOffset: 8,
          typeRefSlot: 0x4008,
        );
        final result = differ.diffBytes(buildA, other);
        expect(
          result.breakingDifferences.map((d) => d.description),
          ['Swift descriptor section changed: __TEXT,__swift5_typeref'],
        );
      });
    });

    group('chained-fixup pointer slots in __const and __DATA,__data', () {
      const libA = MachODylib(
        name: '/usr/lib/libA.dylib',
        cmd: MachOLoadCommandType.loadDylib,
        timestamp: 0,
        currentVersion: 0x00010000,
        compatibilityVersion: 0x00010000,
      );
      const libB = MachODylib(
        name: '/usr/lib/libB.dylib',
        cmd: MachOLoadCommandType.loadDylib,
        timestamp: 0,
        currentVersion: 0x00010000,
        compatibilityVersion: 0x00010000,
      );
      const constA = [0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80];
      const constB = [0x91, 0xa2, 0xb3, 0xc4, 0xd5, 0xe6, 0xf7, 0x08];
      const stubBytes = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

      Uint8List buildShifted({
        required int cstringBase,
        required int stubBase,
        required List<int> constBytes,
        required List<int> dataBytes,
        required List<MachOChainedFixup> fixups,
        required List<MachODylib> dylibs,
        required List<int> indirect,
        int leadingNopCount = 0,
        bool includeFuncSymbols = true,
      }) {
        const textBase = 0x1000;
        final funcAAddr = textBase + leadingNopCount * 4;
        final funcBAddr = funcAAddr + 8;
        return MachOBuilder.buildThin(
          textInstructions: [
            for (var i = 0; i < leadingNopCount; i++) Arm64Encoder.nop(),
            Arm64Encoder.movz(0, 1),
            Arm64Encoder.ret(),
            Arm64Encoder.movz(0, 2),
            Arm64Encoder.ret(),
          ],
          cstrings: const ['hello', 'world'],
          cstringVmaddr: cstringBase,
          dylibs: dylibs,
          chainedFixups: fixups,
          chainedImportsFormat: 2,
          functionStartOffsets: [funcAAddr, funcBAddr],
          symbols: [
            if (includeFuncSymbols) ...[
              MachOSymbolSpec(name: '_funcA', nValue: funcAAddr),
              MachOSymbolSpec(name: '_funcB', nValue: funcBAddr),
            ],
            const MachOSymbolSpec.undefined('_extA'),
            const MachOSymbolSpec.undefined('_extB'),
          ],
          exportedSymbols: includeFuncSymbols
              ? [
                  MachOExportedSymbol(
                    name: '_funcA',
                    flags: 0,
                    offset: funcAAddr - textBase,
                  ),
                ]
              : const [],
          indirectSymbols: indirect,
          extraSections: [
            MachOSectionSpec(
              segname: '__TEXT',
              sectname: '__stubs',
              bytes: Uint8List.fromList(stubBytes),
              addr: stubBase,
              flags: MachOSectionType.symbolStubs,
              reserved2: 12,
            ),
            MachOSectionSpec(
              segname: '__DATA_CONST',
              sectname: '__const',
              bytes: Uint8List.fromList(constBytes),
            ),
            MachOSectionSpec(
              segname: '__DATA',
              sectname: '__data',
              bytes: Uint8List.fromList(dataBytes),
            ),
            gotSection(addr: 0, slotCount: 1),
          ],
        );
      }

      test('rebase and bind pointers compare equal across shifted builds '
          'and reordered sections', () {
        // Build A: __TEXT ends at 0x3000 -> __DATA_CONST,__const at 0x3000
        // (32B), __DATA,__data at 0x3020 (40B), __DATA_CONST,__got at 0x3048.
        final oldBin = buildShifted(
          cstringBase: 0x2000,
          stubBase: 0x1800,
          constBytes: [...constA, ...constB, ...List.filled(16, 0)],
          dataBytes: List.filled(40, 0),
          dylibs: const [libA, libB],
          indirect: const [2, 3],
          fixups: const [
            MachOChainedFixup.rebase(address: 0x3010, target: 0x1000),
            MachOChainedFixup.bind(address: 0x3018, symbolName: '_extA'),
            MachOChainedFixup.rebase(address: 0x3020, target: 0x2000),
            MachOChainedFixup.rebase(address: 0x3028, target: 0x3000),
            MachOChainedFixup.rebase(address: 0x3030, target: 0x3048),
            MachOChainedFixup.rebase(address: 0x3038, target: 0x1800),
            MachOChainedFixup.bind(
              address: 0x3040,
              symbolName: '_extB',
              addend: 8,
              libOrdinal: 2,
              isWeakImport: true,
            ),
          ],
        );

        // Build B: cstring shifted to 0x3000 -> __DATA_CONST,__const at 0x4000
        // (reordered [constB, constA, ...]), __DATA,__data at 0x4020, GOT at
        // 0x4048, dylibs reversed so libOrdinal flips 1 <-> 2, and bind import
        // order reversed.
        final newBin = buildShifted(
          leadingNopCount: 2,
          cstringBase: 0x3000,
          stubBase: 0x1900,
          constBytes: [...constB, ...constA, ...List.filled(16, 0)],
          dataBytes: List.filled(40, 0),
          dylibs: const [libB, libA],
          indirect: const [2, 3],
          fixups: const [
            MachOChainedFixup.bind(
              address: 0x4040,
              symbolName: '_extB',
              addend: 8,
              isWeakImport: true,
            ),
            MachOChainedFixup.rebase(address: 0x4038, target: 0x1900),
            MachOChainedFixup.rebase(address: 0x4030, target: 0x4048),
            MachOChainedFixup.rebase(address: 0x4028, target: 0x4008),
            MachOChainedFixup.rebase(address: 0x4020, target: 0x3000),
            MachOChainedFixup.bind(
              address: 0x4018,
              symbolName: '_extA',
              libOrdinal: 2,
            ),
            MachOChainedFixup.rebase(address: 0x4010, target: 0x1008),
          ],
        );

        final result = differ.diffBytes(oldBin, newBin);
        expect(result.isSafe, isTrue);
        expect(result.breakingDifferences, isEmpty);
      });

      test('reordered structs with embedded chained fixups compare equal', () {
        final oldBin = buildShifted(
          cstringBase: 0x2000,
          stubBase: 0x1800,
          constBytes: [
            ...constA,
            ...List.filled(8, 0),
            ...constB,
            ...List.filled(8, 0),
          ],
          dataBytes: constA,
          dylibs: const [libA],
          indirect: const [2, 3],
          fixups: const [
            MachOChainedFixup.rebase(address: 0x3008, target: 0x1000),
            MachOChainedFixup.bind(address: 0x3018, symbolName: '_extA'),
          ],
        );

        final newBin = buildShifted(
          cstringBase: 0x3000,
          stubBase: 0x1800,
          constBytes: [
            ...constB,
            ...List.filled(8, 0),
            ...constA,
            ...List.filled(8, 0),
          ],
          dataBytes: constA,
          dylibs: const [libA],
          indirect: const [2, 3],
          fixups: const [
            MachOChainedFixup.bind(address: 0x4008, symbolName: '_extA'),
            MachOChainedFixup.rebase(address: 0x4018, target: 0x1000),
          ],
        );

        final result = differ.diffBytes(oldBin, newBin);
        expect(result.isSafe, isTrue);
        expect(result.differences, isEmpty);
      });

      test('swapped rebase, bind, and aligned targets report breaking '
          'dataChanged', () {
        Uint8List makeBin(
          List<MachOChainedFixup> fixups, {
          bool swapConst = false,
        }) => buildShifted(
          cstringBase: 0x2000,
          stubBase: 0x1800,
          constBytes: swapConst
              ? [...constB, ...constA, ...List.filled(16, 0)]
              : [...constA, ...constB, ...List.filled(16, 0)],
          dataBytes: List.filled(24, 0),
          dylibs: const [libA, libB],
          indirect: const [2, 3],
          fixups: fixups,
        );

        const baseFixups = [
          MachOChainedFixup.rebase(address: 0x3010, target: 0x1000),
          MachOChainedFixup.rebase(address: 0x3018, target: 0x1008),
          MachOChainedFixup.bind(address: 0x3020, symbolName: '_extA'),
          MachOChainedFixup.bind(
            address: 0x3028,
            symbolName: '_extB',
            libOrdinal: 2,
          ),
          MachOChainedFixup.rebase(address: 0x3030, target: 0x3000),
        ];
        final base = makeBin(baseFixups);

        // 1. Swapped rebase symbol targets in __DATA_CONST,__const.
        final swappedRebase = makeBin([
          const MachOChainedFixup.rebase(address: 0x3010, target: 0x1008),
          const MachOChainedFixup.rebase(address: 0x3018, target: 0x1000),
          ...baseFixups.skip(2),
        ]);
        expect(
          differ
              .diffBytes(base, swappedRebase)
              .breakingDifferences
              .map(
                (d) => (d.kind, d.description),
              ),
          [
            (
              MachODifferenceKind.dataChanged,
              'Data section payload changed: __DATA_CONST,__const',
            ),
          ],
        );

        // 2. Swapped bind targets in __DATA,__data.
        final swappedBind = makeBin([
          ...baseFixups.take(2),
          const MachOChainedFixup.bind(
            address: 0x3020,
            symbolName: '_extB',
            libOrdinal: 2,
          ),
          const MachOChainedFixup.bind(address: 0x3028, symbolName: '_extA'),
          baseFixups[4],
        ]);
        expect(
          differ
              .diffBytes(base, swappedBind)
              .breakingDifferences
              .map(
                (d) => (d.kind, d.description),
              ),
          [
            (
              MachODifferenceKind.dataChanged,
              'Data section payload changed: __DATA,__data',
            ),
          ],
        );

        // 3. Rebase into swapped const section now points to wrong constant.
        final swappedAligned = makeBin(baseFixups, swapConst: true);
        expect(
          differ
              .diffBytes(base, swappedAligned)
              .breakingDifferences
              .map(
                (d) => (d.kind, d.description),
              ),
          [
            (
              MachODifferenceKind.dataChanged,
              'Data section payload changed: __DATA,__data',
            ),
          ],
        );

        // 4. Rebase vs bind mismatch at the same slot.
        final kindFlip = makeBin([
          const MachOChainedFixup.bind(address: 0x3010, symbolName: '_extA'),
          ...baseFixups.skip(1),
        ]);
        expect(
          differ
              .diffBytes(base, kindFlip)
              .breakingDifferences
              .map(
                (d) => d.kind,
              ),
          [MachODifferenceKind.dataChanged],
        );

        // 5. High8 tag mismatch on rebase target (bits 36..43).
        final high8Flip = Uint8List.fromList(base);
        final constSect = const MachOParser()
            .parse(high8Flip)
            .slices
            .single
            .sections
            .firstWhere((s) => s.fullName == '__DATA_CONST,__const');
        final slotOff = constSect.offset + 0x10;
        final slotData = ByteData.sublistView(high8Flip);
        slotData.setUint64(
          slotOff,
          slotData.getUint64(slotOff, Endian.little) | (0x42 << 36),
          Endian.little,
        );
        expect(
          differ
              .diffBytes(base, high8Flip)
              .breakingDifferences
              .map(
                (d) => d.kind,
              ),
          [MachODifferenceKind.dataChanged],
        );

        // 6. Fixup slot replaced by literal zeros (no fixup) is breaking.
        final droppedFixup = makeBin(baseFixups.skip(1).toList());
        expect(
          differ
              .diffBytes(base, droppedFixup)
              .breakingDifferences
              .map(
                (d) => d.kind,
              ),
          [MachODifferenceKind.dataChanged],
        );

        // 7. Rebase into an edited (unmapped) constant reports dataChanged on
        // the edited section only, not redundantly on the pointer section.
        final editedConst = buildShifted(
          cstringBase: 0x2000,
          stubBase: 0x1800,
          constBytes: [
            0xff,
            0xee,
            0xdd,
            0xcc,
            0xbb,
            0xaa,
            0x99,
            0x88,
            ...constB,
            ...List.filled(16, 0),
          ],
          dataBytes: List.filled(24, 0),
          dylibs: const [libA, libB],
          indirect: const [2, 3],
          fixups: baseFixups,
        );
        expect(
          differ
              .diffBytes(base, editedConst)
              .breakingDifferences
              .map(
                (d) => (d.kind, d.description),
              ),
          [
            (
              MachODifferenceKind.dataChanged,
              'Data section payload changed: __DATA_CONST,__const',
            ),
          ],
        );
      });

      test('resolves companion dSYM, raw, and unmapped rebase targets', () {
        // Stripped binaries rely on companion dSYM to match shifted rebase
        // function pointers.
        final oldStripped = buildShifted(
          cstringBase: 0x2000,
          stubBase: 0x1800,
          constBytes: List.filled(16, 0),
          dataBytes: constA,
          dylibs: const [],
          indirect: const [0, 1],
          includeFuncSymbols: false,
          fixups: const [
            MachOChainedFixup.rebase(address: 0x3000, target: 0x1000),
            MachOChainedFixup.bind(address: 0x3008, symbolName: '_extA'),
          ],
        );
        final newStripped = buildShifted(
          leadingNopCount: 2,
          cstringBase: 0x3000,
          stubBase: 0x1800,
          constBytes: List.filled(16, 0),
          dataBytes: constA,
          dylibs: const [],
          indirect: const [0, 1],
          includeFuncSymbols: false,
          fixups: const [
            MachOChainedFixup.rebase(address: 0x4000, target: 0x1008),
            MachOChainedFixup.bind(address: 0x4008, symbolName: '_extA'),
          ],
        );
        final oldDsym = MachOBuilder.buildDsym(
          symbols: const [
            MachOSymbolSpec(name: '_funcA'),
            MachOSymbolSpec(name: '_funcB', nValue: 0x1008),
          ],
        );
        final newDsym = MachOBuilder.buildDsym(
          symbols: const [
            MachOSymbolSpec(name: '_funcA', nValue: 0x1008),
            MachOSymbolSpec(name: '_funcB', nValue: 0x1010),
          ],
        );

        final withDsym = differ.diffBytes(
          oldStripped,
          newStripped,
          oldDsymBytes: oldDsym,
          newDsymBytes: newDsym,
        );
        expect(withDsym.isSafe, isTrue);
        expect(withDsym.differences, isEmpty);

        // Without dSYM, shifted unmapped address in __TEXT,__text reports
        // dataChanged; raw address outside all sections compares by value.
        final withoutDsym = differ.diffBytes(oldStripped, newStripped);
        expect(
          withoutDsym.breakingDifferences.map((d) => d.kind),
          contains(MachODifferenceKind.dataChanged),
        );

        final rawA = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(8)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x999900),
          ],
        );
        final rawB = MachOBuilder.buildThin(
          constSections: {'__DATA,__const': Uint8List(8)},
          chainedFixups: const [
            MachOChainedFixup.rebase(address: 0x2000, target: 0x999908),
          ],
        );
        expect(differ.diffBytes(rawA, rawA).differences, isEmpty);
        expect(
          differ.diffBytes(rawA, rawB).breakingDifferences.map((d) => d.kind),
          [MachODifferenceKind.dataChanged],
        );
      });
    });

    group('export-trie image-base resolution (shorebird#4630)', () {
      test(
        'unchanged exported functions at 0x100000000 / 0x100001000 / 0x1000 '
        'compare equal and native instruction changes stay breaking',
        () {
          Uint8List build({
            required Uint8List uuid,
            required int imm,
          }) => MachOBuilder.buildThin(
            uuid: uuid,
            textSegmentVmaddr: 0x100000000,
            textVmaddr: 0x100001000,
            textInstructions: [
              Arm64Encoder.movz(0, imm),
              Arm64Encoder.ret(),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(
                name: '_exported_fn',
                flags: 0,
                offset: 0x1000,
              ),
            ],
          );

          final base = build(uuid: MachOBuilder.defaultUuid, imm: 1);
          final rebuilt = build(uuid: MachOBuilder.alternateUuid, imm: 1);
          final changed = build(uuid: MachOBuilder.alternateUuid, imm: 2);

          final equalResult = differ.diffBytes(base, rebuilt);
          expect(equalResult.isSafe, isTrue);
          expect(
            equalResult.safeDifferences.map((d) => d.kind),
            [MachODifferenceKind.uuidChanged],
          );

          final breakingResult = differ.diffBytes(base, changed);
          expect(breakingResult.isSafe, isFalse);
          expect(
            breakingResult.breakingDifferences.map((d) => d.kind),
            [MachODifferenceKind.functionCodeChanged],
          );
          expect(
            breakingResult.breakingDifferences.single.description,
            contains('_exported_fn'),
          );
        },
      );

      test(
        'chained-fixup rebase targets resolve shifted export-trie symbols '
        'against __TEXT image base',
        () {
          // Old: _exported_fn at 0x100001000 (offset 0x1000), _other at 0x1008.
          // New: _other at 0x100001000 (offset 0x1000), _exported_fn at 0x1008.
          final oldBytes = MachOBuilder.buildThin(
            textSegmentVmaddr: 0x100000000,
            textVmaddr: 0x100001000,
            textInstructions: [
              Arm64Encoder.movz(0, 1),
              Arm64Encoder.ret(),
              Arm64Encoder.movz(0, 2),
              Arm64Encoder.ret(),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(
                name: '_exported_fn',
                flags: 0,
                offset: 0x1000,
              ),
              MachOExportedSymbol(name: '_other', flags: 0, offset: 0x1008),
            ],
            constSections: {'__DATA,__const': Uint8List(8)},
            chainedFixups: const [
              MachOChainedFixup.rebase(address: 0x100002000, target: 0x1000),
            ],
          );
          final shiftedBytes = MachOBuilder.buildThin(
            textSegmentVmaddr: 0x100000000,
            textVmaddr: 0x100001000,
            textInstructions: [
              Arm64Encoder.movz(0, 2),
              Arm64Encoder.ret(),
              Arm64Encoder.movz(0, 1),
              Arm64Encoder.ret(),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(name: '_other', flags: 0, offset: 0x1000),
              MachOExportedSymbol(
                name: '_exported_fn',
                flags: 0,
                offset: 0x1008,
              ),
            ],
            constSections: {'__DATA,__const': Uint8List(8)},
            chainedFixups: const [
              MachOChainedFixup.rebase(address: 0x100002000, target: 0x1008),
            ],
          );
          final swappedTargetBytes = MachOBuilder.buildThin(
            textSegmentVmaddr: 0x100000000,
            textVmaddr: 0x100001000,
            textInstructions: [
              Arm64Encoder.movz(0, 2),
              Arm64Encoder.ret(),
              Arm64Encoder.movz(0, 1),
              Arm64Encoder.ret(),
            ],
            exportedSymbols: const [
              MachOExportedSymbol(name: '_other', flags: 0, offset: 0x1000),
              MachOExportedSymbol(
                name: '_exported_fn',
                flags: 0,
                offset: 0x1008,
              ),
            ],
            constSections: {'__DATA,__const': Uint8List(8)},
            chainedFixups: const [
              MachOChainedFixup.rebase(address: 0x100002000, target: 0x1000),
            ],
          );

          final shiftedResult = differ.diffBytes(oldBytes, shiftedBytes);
          expect(shiftedResult.isSafe, isTrue);
          expect(shiftedResult.differences, isEmpty);

          final swappedResult = differ.diffBytes(oldBytes, swappedTargetBytes);
          expect(swappedResult.isSafe, isFalse);
          expect(
            swappedResult.breakingDifferences.map((d) => d.kind),
            [MachODifferenceKind.dataChanged],
          );
        },
      );
    });

    group('__DATE__ and __TIME__ build timestamps (#4629)', () {
      Uint8List buildWithCstringRef({
        required List<String> cstrings,
        required int targetStringOffset,
        int cstringVmaddr = 0x4000,
        int extraMovzImm = 1,
        int addRd = 8,
        String funcName = '+[FIRDatabase buildVersion]',
      }) {
        // Function at 0x1000 loads cstring at cstringVmaddr +
        // targetStringOffset via ADRP x8 + ADD x<addRd>, x8, #pageOff.
        final pageDelta = (cstringVmaddr - 0x1000) >> 12;
        final pageOff = (cstringVmaddr + targetStringOffset) & 0xfff;
        return MachOBuilder.buildThin(
          cstringVmaddr: cstringVmaddr,
          cstrings: cstrings,
          textInstructions: [
            Arm64Encoder.movz(0, extraMovzImm),
            Arm64Encoder.adrp(8, pageDelta),
            Arm64Encoder.addImm(addRd, 8, pageOff),
            Arm64Encoder.ret(),
          ],
          symbols: [MachOSymbolSpec(name: funcName)],
        );
      }

      test('treats replaced __DATE__ literal and its function reference as '
          'safe across pages', () {
        final release = buildWithCstringRef(
          cstrings: const ['prefix', 'Dec  7 2026'],
          targetStringOffset: 7, // after "prefix\0"
        );
        final patch = buildWithCstringRef(
          cstrings: const ['prefix', 'Dec  8 2026'],
          targetStringOffset: 7,
          cstringVmaddr: 0x5000,
        );

        final result = differ.diffBytes(release, patch);
        expect(result.isSafe, isTrue);
        expect(result.breakingDifferences, isEmpty);
        expect(
          result.safeDifferences.map((d) => d.kind),
          [MachODifferenceKind.buildTimestampChanged],
        );
        expect(
          result.safeDifferences.single.description,
          'Build date C string literal changed: "Dec  7 2026" -> "Dec  8 2026"',
        );
      });

      test('treats replaced __TIME__ literal and its function reference as '
          'safe', () {
        final release = buildWithCstringRef(
          cstrings: const ['09:12:34'],
          targetStringOffset: 0,
        );
        final patch = buildWithCstringRef(
          cstrings: const ['14:55:01'],
          targetStringOffset: 0,
        );

        final result = differ.diffBytes(release, patch);
        expect(result.isSafe, isTrue);
        expect(result.breakingDifferences, isEmpty);
        expect(
          result.safeDifferences.map((d) => d.kind),
          [MachODifferenceKind.buildTimestampChanged],
        );
        expect(
          result.safeDifferences.single.description,
          'Build time C string literal changed: "09:12:34" -> "14:55:01"',
        );
      });

      test(
        'treats chained-fixup pointer to replaced __DATE__ cstring as safe',
        () {
          final release = MachOBuilder.buildThin(
            cstringVmaddr: 0x4000,
            cstrings: const ['Dec  7 2026'],
            constSections: {'__DATA,__const': Uint8List(8)},
            chainedFixups: const [
              MachOChainedFixup.rebase(address: 0x5000, target: 0x4000),
            ],
          );
          final patch = MachOBuilder.buildThin(
            cstringVmaddr: 0x4000,
            cstrings: const ['Dec  8 2026'],
            constSections: {'__DATA,__const': Uint8List(8)},
            chainedFixups: const [
              MachOChainedFixup.rebase(address: 0x5000, target: 0x4000),
            ],
          );

          final result = differ.diffBytes(release, patch);
          expect(result.isSafe, isTrue);
          expect(result.breakingDifferences, isEmpty);
          expect(
            result.safeDifferences.map((d) => d.kind),
            [MachODifferenceKind.buildTimestampChanged],
          );
        },
      );

      test('non-date string change stays breaking', () {
        final release = buildWithCstringRef(
          cstrings: const ['hello'],
          targetStringOffset: 0,
        );
        final patch = buildWithCstringRef(
          cstrings: const ['world'],
          targetStringOffset: 0,
        );

        final result = differ.diffBytes(release, patch);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          containsAll([
            MachODifferenceKind.cstringLiteralChanged,
            MachODifferenceKind.functionCodeChanged,
          ]),
        );
      });

      test('date string changed to non-date string or time string stays '
          'breaking', () {
        final release = buildWithCstringRef(
          cstrings: const ['Dec  7 2026'],
          targetStringOffset: 0,
        );
        final nonDate = buildWithCstringRef(
          cstrings: const ['custom text'],
          targetStringOffset: 0,
        );
        final timeInstead = buildWithCstringRef(
          cstrings: const ['09:12:34'],
          targetStringOffset: 0,
        );

        for (final candidate in [nonDate, timeInstead]) {
          final result = differ.diffBytes(release, candidate);
          expect(result.isSafe, isFalse);
          expect(
            result.breakingDifferences.map((d) => d.kind),
            containsAll([
              MachODifferenceKind.cstringLiteralChanged,
              MachODifferenceKind.functionCodeChanged,
            ]),
          );
        }
      });

      test('invalid __DATE__ and __TIME__ formats stay breaking', () {
        const invalidPairs = [
          ('Foo 99 2026', 'Bar 99 2026'),
          ('Dec 32 2026', 'Dec  8 2026'),
          ('Feb 30 2026', 'Feb 28 2026'),
          ('Dec 07 2026', 'Dec 08 2026'),
          ('24:00:00', '09:12:34'),
          ('12:60:00', '09:12:34'),
          ('Built Dec  7 2026', 'Built Dec  8 2026'),
        ];

        for (final (oldStr, newStr) in invalidPairs) {
          final release = buildWithCstringRef(
            cstrings: [oldStr],
            targetStringOffset: 0,
          );
          final patch = buildWithCstringRef(
            cstrings: [newStr],
            targetStringOffset: 0,
          );
          final result = differ.diffBytes(release, patch);
          expect(
            result.isSafe,
            isFalse,
            reason: 'Expected "$oldStr" -> "$newStr" to stay breaking',
          );
          expect(
            result.breakingDifferences.map((d) => d.kind),
            containsAll([
              MachODifferenceKind.cstringLiteralChanged,
              MachODifferenceKind.functionCodeChanged,
            ]),
          );
        }
      });

      test('adding a new __DATE__ string with no removed __DATE__ stays '
          'breaking', () {
        final release = MachOBuilder.buildThin(
          cstrings: const ['alpha'],
        );
        final patch = MachOBuilder.buildThin(
          cstrings: const ['alpha', 'Dec  8 2026'],
        );

        final result = differ.diffBytes(release, patch);
        expect(result.isSafe, isFalse);
        expect(
          result.breakingDifferences.map((d) => d.kind),
          [MachODifferenceKind.cstringLiteralChanged],
        );
        expect(
          result.breakingDifferences.single.description,
          'C string literal added: string(len=11)',
        );
      });

      test(
        'real function code change alongside __DATE__ change stays breaking',
        () {
          final release = buildWithCstringRef(
            cstrings: const ['Dec  7 2026'],
            targetStringOffset: 0,
          );
          final patchDifferentInsn = buildWithCstringRef(
            cstrings: const ['Dec  8 2026'],
            targetStringOffset: 0,
            extraMovzImm: 2,
          );
          final patchDifferentReg = buildWithCstringRef(
            cstrings: const ['Dec  8 2026'],
            targetStringOffset: 0,
            addRd: 9,
          );

          for (final patch in [patchDifferentInsn, patchDifferentReg]) {
            final result = differ.diffBytes(release, patch);
            expect(result.isSafe, isFalse);
            expect(
              result.breakingDifferences.map((d) => d.kind),
              [MachODifferenceKind.functionCodeChanged],
            );
            expect(
              result.safeDifferences.map((d) => d.kind),
              [MachODifferenceKind.buildTimestampChanged],
            );
          }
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

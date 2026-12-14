// cspell:words abbrev addrx exprloc lnct sbsymbols stmt strp strx udata uleb
import 'dart:convert';
import 'dart:typed_data';

import 'package:shorebird_cli/src/symbols/dwarf_subprograms.dart';
import 'package:test/test.dart';

import '../helpers.dart';

void main() {
  useTempWorkingDirectory();
  group('extractDwarfSubprograms', () {
    test('returns empty when debugInfo or debugAbbrev is empty', () {
      expect(
        extractDwarfSubprograms(
          debugInfo: Uint8List(0),
          debugAbbrev: Uint8List.fromList([1]),
        ),
        isEmpty,
      );
      expect(
        extractDwarfSubprograms(
          debugInfo: Uint8List.fromList([1, 2, 3, 4]),
          debugAbbrev: Uint8List(0),
        ),
        isEmpty,
      );
    });

    test('extracts DWARF v4 subprograms with addr and offset high_pc', () {
      final strTable = _StringTable();
      final mainNameOff = strTable.add('main');
      final helperNameOff = strTable.add('helper');

      final abbrev = BytesBuilder()
        // [1] DW_TAG_compile_unit (no attrs)
        ..add([1, 0x11, 1, 0, 0])
        // [2] DW_TAG_subprogram: name(strp), low_pc(addr), high_pc(addr)
        ..add([2, 0x2e, 0, 0x03, 0x0e, 0x11, 0x01, 0x12, 0x01, 0, 0])
        // [3] DW_TAG_subprogram: name(string), low_pc(addr), high_pc(data4)
        ..add([3, 0x2e, 0, 0x03, 0x08, 0x11, 0x01, 0x12, 0x06, 0, 0])
        // [4] DW_TAG_subprogram: linkage_name(strp), low_pc(addr),
        // high_pc(udata)
        ..add([4, 0x2e, 0, 0x6e, 0x0e, 0x11, 0x01, 0x12, 0x0f, 0, 0])
        // end of abbrev table
        ..addByte(0);

      final cuBody = BytesBuilder()
        ..add(_u16(4)) // version
        ..add(_u32(0)) // abbrev offset
        ..addByte(8) // address size
        // CU DIE
        ..addByte(1)
        // subprogram 1: absolute high_pc
        ..addByte(2)
        ..add(_u32(mainNameOff))
        ..add(_u64(0x1000))
        ..add(_u64(0x1040))
        // subprogram 2: inline string + relative data4 high_pc
        ..addByte(3)
        ..add(utf8.encode('inline_fn'))
        ..addByte(0)
        ..add(_u64(0x1040))
        ..add(_u32(0x20))
        // subprogram 3: linkage_name fallback + udata high_pc
        ..addByte(4)
        ..add(_u32(helperNameOff))
        ..add(_u64(0x1060))
        ..addByte(0x18)
        // end of CU children
        ..addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: abbrev.takeBytes(),
        debugStr: strTable.takeBytes(),
      );

      expect(
        ranges,
        equals(const [
          (start: 0x1000, size: 0x40, name: 'main'),
          (start: 0x1040, size: 0x20, name: 'inline_fn'),
          (start: 0x1060, size: 0x18, name: 'helper'),
        ]),
      );
    });

    test('extracts DWARF v5 subprograms using strx and addrx tables', () {
      final strTable = _StringTable();
      final cuNameOff = strTable.add('app.dart');
      final fnNameOff = strTable.add('runApp');

      // 8-byte DWARF32 header + two uint32 offsets
      final strOffsets = BytesBuilder()
        ..add(Uint8List(8))
        ..add(_u32(cuNameOff))
        ..add(_u32(fnNameOff));

      // 8-byte header + one uint64 address
      final debugAddr = BytesBuilder()
        ..add(Uint8List(8))
        ..add(_u64(0x2000));

      final abbrev = BytesBuilder()
        // [1] DW_TAG_compile_unit: name(strx), str_offsets_base(sec_offset),
        // addr_base(sec_offset)
        ..add([1, 0x11, 1, 0x03, 0x1a, 0x72, 0x17, 0x73, 0x17, 0, 0])
        // [2] DW_TAG_subprogram: low_pc(addrx), high_pc(implicit_const=0x30),
        // name(strx), external(flag_present), frame_base(exprloc)
        ..add([
          2, 0x2e, 0,
          0x11, 0x1b, // DW_AT_low_pc, DW_FORM_addrx
          0x12, 0x21, 0x30, // DW_AT_high_pc, DW_FORM_implicit_const (0x30)
          0x03, 0x1a, // DW_AT_name, DW_FORM_strx
          0x3f, 0x19, // DW_AT_external, DW_FORM_flag_present
          0x40, 0x18, // DW_AT_frame_base, DW_FORM_exprloc
          0, 0,
        ])
        ..addByte(0);

      final cuBody = BytesBuilder()
        ..add(_u16(5)) // version
        ..addByte(0x01) // DW_UT_compile
        ..addByte(8) // address size
        ..add(_u32(0)) // abbrev offset
        // CU DIE
        ..addByte(1)
        ..addByte(0) // strx index 0 (cuName)
        ..add(_u32(8)) // str_offsets_base
        ..add(_u32(8)) // addr_base
        // subprogram DIE
        ..addByte(2)
        ..addByte(0) // addrx index 0 -> 0x2000
        ..addByte(1) // strx index 1 -> 'runApp'
        ..add([1, 0x6f]) // exprloc length 1, 1 byte
        ..addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: abbrev.takeBytes(),
        debugStr: strTable.takeBytes(),
        debugStrOffsets: strOffsets.takeBytes(),
        debugAddr: debugAddr.takeBytes(),
      );

      expect(
        ranges,
        equals(const [(start: 0x2000, size: 0x30, name: 'runApp')]),
      );
    });

    test('names a concrete subprogram from its DW_AT_abstract_origin, as '
        "Dart's gen_snapshot emits them", () {
      final abbrev = BytesBuilder()
        // [1] DW_TAG_compile_unit (no attrs)
        ..add([1, 0x11, 1, 0, 0])
        // [2] abstract DW_TAG_subprogram: name(string), inline(data1)
        ..add([2, 0x2e, 0, 0x03, 0x08, 0x20, 0x0b, 0, 0])
        // [3] concrete DW_TAG_subprogram: abstract_origin(ref4),
        // low_pc(addr), high_pc(addr)
        ..add([3, 0x2e, 0, 0x31, 0x13, 0x11, 0x01, 0x12, 0x01, 0, 0])
        // [4] concrete DW_TAG_subprogram: specification(ref_addr),
        // low_pc(addr), high_pc(data4)
        ..add([4, 0x2e, 0, 0x47, 0x10, 0x11, 0x01, 0x12, 0x06, 0, 0])
        ..addByte(0);

      // DIE offsets count from the unit's header: 4 (length), 2 (version),
      // 4 (abbrev offset), 1 (address size), then the CU DIE at 11.
      const abstractBefore = 12; // 1 + 'before\0' + 1 = 9 bytes
      const concreteBefore = 21; // 1 + 4 + 8 + 8 = 21 bytes
      const concreteAfter = 42; // forward reference
      const abstractAfter = 63; // 1 + 'after\0' + 1 = 8 bytes
      const concreteSpec = 71; // ref_addr, v2: address-size wide
      final cuBody = BytesBuilder()
        ..add(_u16(2)) // version 2, as Dart's dSYMs
        ..add(_u32(0)) // abbrev offset
        ..addByte(8) // address size
        ..addByte(1); // CU DIE at 11
      expect(cuBody.length + 4, equals(abstractBefore));
      cuBody
        ..addByte(2)
        ..add(utf8.encode('before'))
        ..addByte(0)
        ..addByte(1); // DW_INL_inlined
      expect(cuBody.length + 4, equals(concreteBefore));
      cuBody
        ..addByte(3)
        ..add(_u32(abstractBefore))
        ..add(_u64(0x3000))
        ..add(_u64(0x3040));
      expect(cuBody.length + 4, equals(concreteAfter));
      cuBody
        ..addByte(3)
        ..add(_u32(abstractAfter))
        ..add(_u64(0x3040))
        ..add(_u64(0x3060));
      expect(cuBody.length + 4, equals(abstractAfter));
      cuBody
        ..addByte(2)
        ..add(utf8.encode('after'))
        ..addByte(0)
        ..addByte(1);
      expect(cuBody.length + 4, equals(concreteSpec));
      cuBody
        ..addByte(4)
        ..add(_u64(abstractBefore))
        ..add(_u64(0x3060))
        ..add(_u32(0x10))
        ..addByte(0); // end of CU children

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: abbrev.takeBytes(),
      );

      expect(
        ranges,
        equals(const [
          (start: 0x3000, size: 0x40, name: 'before'),
          (start: 0x3040, size: 0x20, name: 'after'),
          (start: 0x3060, size: 0x10, name: 'before'),
        ]),
      );
    });

    test(
      'resolves a unit-relative origin within its own unit, not the first',
      () {
        final abbrev = BytesBuilder()
          // [1] DW_TAG_compile_unit (no attrs)
          ..add([1, 0x11, 1, 0, 0])
          // [2] abstract DW_TAG_subprogram: name(string)
          ..add([2, 0x2e, 0, 0x03, 0x08, 0, 0])
          // [3] concrete DW_TAG_subprogram: abstract_origin(ref4),
          // low_pc(addr), high_pc(data4)
          ..add([3, 0x2e, 0, 0x31, 0x13, 0x11, 0x01, 0x12, 0x06, 0, 0])
          ..addByte(0);

        // Both units are laid out identically, so the concrete DIE's ref4 is
        // the same number in each; only the unit's own start tells them apart.
        Uint8List unit(String name, int lowPc) {
          final body = BytesBuilder()
            ..add(_u16(4))
            ..add(_u32(0))
            ..addByte(8)
            ..addByte(1) // CU DIE at 11 from the start of the unit
            ..addByte(2) // abstract DIE at 12
            ..add(utf8.encode(name))
            ..addByte(0)
            ..addByte(3)
            ..add(_u32(12))
            ..add(_u64(lowPc))
            ..add(_u32(0x10))
            ..addByte(0);
          return _wrapCu32(body.takeBytes());
        }

        final ranges = extractDwarfSubprograms(
          debugInfo:
              (BytesBuilder()
                    ..add(unit('alpha', 0x1000))
                    ..add(unit('bravo', 0x2000)))
                  .takeBytes(),
          debugAbbrev: abbrev.takeBytes(),
        );

        expect(
          ranges,
          equals(const [
            (start: 0x1000, size: 0x10, name: 'alpha'),
            (start: 0x2000, size: 0x10, name: 'bravo'),
          ]),
        );
      },
    );

    test('subtracts baseAddress and drops out-of-range or empty entries', () {
      final abbrev = BytesBuilder()
        ..add([1, 0x2e, 0, 0x03, 0x08, 0x11, 0x01, 0x12, 0x06, 0, 0])
        ..addByte(0);

      final cuBody = BytesBuilder()
        ..add(_u16(4))
        ..add(_u32(0))
        ..addByte(8)
        // Valid after subtracting 0x100000000 -> 0x4000
        ..addByte(1)
        ..add(utf8.encode('valid'))
        ..addByte(0)
        ..add(_u64(0x100004000))
        ..add(_u32(0x50))
        // Below baseAddress -> dropped
        ..addByte(1)
        ..add(utf8.encode('below'))
        ..addByte(0)
        ..add(_u64(0x100))
        ..add(_u32(0x10))
        // Zero size -> dropped
        ..addByte(1)
        ..add(utf8.encode('zero_size'))
        ..addByte(0)
        ..add(_u64(0x100005000))
        ..add(_u32(0))
        // Empty name -> dropped
        ..addByte(1)
        ..addByte(0)
        ..add(_u64(0x100006000))
        ..add(_u32(0x10))
        // Overflows uint32 even after baseAddress -> dropped
        ..addByte(1)
        ..add(utf8.encode('too_high'))
        ..addByte(0)
        ..add(_u64(0x300000000))
        ..add(_u32(0x10));

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: abbrev.takeBytes(),
        baseAddress: 0x100000000,
      );

      expect(
        ranges,
        equals(const [(start: 0x4000, size: 0x50, name: 'valid')]),
      );
    });

    test('reads multiple compilation units and skips unsupported ones', () {
      final abbrev = BytesBuilder()
        ..add([1, 0x2e, 0, 0x03, 0x08, 0x11, 0x01, 0x12, 0x06, 0, 0])
        ..addByte(0);

      final badCu = BytesBuilder()
        ..add(_u16(99)) // unsupported DWARF version
        ..add(_u32(0))
        ..addByte(8);

      final goodCu = BytesBuilder()
        ..add(_u16(4))
        ..add(_u32(0))
        ..addByte(8)
        ..addByte(1)
        ..add(utf8.encode('second_cu_fn'))
        ..addByte(0)
        ..add(_u64(0x300))
        ..add(_u32(0x10));

      final debugInfo = BytesBuilder()
        ..add(_wrapCu32(badCu.takeBytes()))
        ..add(_wrapCu32(goodCu.takeBytes()));

      final ranges = extractDwarfSubprograms(
        debugInfo: debugInfo.takeBytes(),
        debugAbbrev: abbrev.takeBytes(),
      );

      expect(
        ranges,
        equals(const [(start: 0x300, size: 0x10, name: 'second_cu_fn')]),
      );
    });

    test('returns gracefully on truncated debug info', () {
      final abbrev = BytesBuilder()
        ..add([1, 0x2e, 0, 0x03, 0x08, 0x11, 0x01, 0x12, 0x06, 0, 0])
        ..addByte(0);

      // Claims length 100 but only has 5 bytes.
      final truncated = BytesBuilder()
        ..add(_u32(100))
        ..add([4, 0, 0, 0, 0]);

      expect(
        extractDwarfSubprograms(
          debugInfo: truncated.takeBytes(),
          debugAbbrev: abbrev.takeBytes(),
        ),
        isEmpty,
      );
    });

    test('appends sanitized package, dart, and lib file:line from DWARF v4 '
        'debug_line and strips local paths', () {
      const cases = [
        (
          'pkgFn',
          'package:my_app/main.dart',
          0,
          42,
          'pkgFn (package:my_app/main.dart:42)',
        ),
        (
          'dartFn',
          'dart:core/object.dart',
          0,
          7,
          'dartFn (dart:core/object.dart:7)',
        ),
        (
          'libJoinFn',
          'widget.dart',
          1,
          19,
          'libJoinFn (lib/src/widget.dart:19)',
        ),
        ('winRelFn', r'.\lib\util.dart', 0, 0, 'winRelFn (lib/util.dart)'),
        (
          'pkgWithDirFn',
          'package:my_app/home.dart',
          2,
          12,
          'pkgWithDirFn (package:my_app/home.dart:12)',
        ),
        ('posixAbsFn', '/Users/alice/app/lib/secret.dart', 0, 10, 'posixAbsFn'),
        ('posixDirFn', 'lib/secret.dart', 2, 10, 'posixDirFn'),
        ('fileUriFn', 'file:///Users/alice/app/lib/a.dart', 0, 10, 'fileUriFn'),
        ('winAbsFn', r'C:\Users\alice\app\lib\a.dart', 0, 10, 'winAbsFn'),
        (
          'traversalFn',
          'package:my_app/../../secret.dart',
          0,
          10,
          'traversalFn',
        ),
        ('pkgSlashFn', 'package:/etc/passwd', 0, 10, 'pkgSlashFn'),
        ('dartSlashFn', 'dart:/etc/passwd', 0, 10, 'dartSlashFn'),
        ('libTraversalFn', 'lib/../secret.dart', 0, 10, 'libTraversalFn'),
        ('bareFn', 'main.dart', 0, 10, 'bareFn'),
        ('ctrlFn', 'lib/bad\nname.dart', 0, 10, 'ctrlFn'),
      ];

      final debugLine = _buildV4DebugLine(
        directories: const ['lib/src', '/Users/alice/app'],
        files: [for (final c in cases) (name: c.$2, dirIndex: c.$3)],
      );

      final cuBody = BytesBuilder()
        ..add(_u16(4))
        ..add(_u32(0))
        ..addByte(8)
        ..addByte(1)
        ..add(_u32(0)); // stmt_list = 0
      for (var i = 0; i < cases.length; i++) {
        final c = cases[i];
        cuBody
          ..addByte(2)
          ..add(utf8.encode(c.$1))
          ..addByte(0)
          ..add(_u64(0x100 + i * 0x10))
          ..add(_u32(0x10))
          ..add([i + 1, c.$4]);
      }
      cuBody.addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: _cuAndSubWithDeclAbbrev,
        debugLine: debugLine,
      );

      expect(
        ranges.map((r) => r.name).toList(),
        equals([for (final c in cases) c.$5]),
      );
      for (final range in ranges) {
        expect(range.name, isNot(contains('alice')));
        expect(range.name, isNot(contains('secret')));
        expect(range.name, isNot(contains('passwd')));
      }
    });

    test('inherits decl_file and decl_line across DW_AT_abstract_origin', () {
      final debugLine = _buildV4DebugLine(
        directories: const [],
        files: const [
          (name: 'package:my_app/counter.dart', dirIndex: 0), // 1
          (name: '/Users/alice/private.dart', dirIndex: 0), // 2 -> rejected
        ],
      );

      final abbrev =
          (BytesBuilder()
                ..add([1, 0x11, 1, 0x10, 0x06, 0, 0]) // CU: stmt_list(data4)
                ..add([2, 0x2e, 0, 0x03, 0x08, 0x3a, 0x0b, 0x3b, 0x0b, 0, 0])
                ..add([3, 0x2e, 0, 0x31, 0x13, 0x11, 0x01, 0x12, 0x06, 0, 0])
                ..add([
                  4,
                  0x2e,
                  0,
                  0x31,
                  0x13,
                  0x11,
                  0x01,
                  0x12,
                  0x06,
                  0x3a,
                  0x0b,
                  0x3b,
                  0x0b,
                  0,
                  0,
                ])
                ..addByte(0))
              .takeBytes();

      final cuBody = BytesBuilder()
        ..add(_u16(2)) // DWARF v2 as Dart gen_snapshot emits
        ..add(_u32(0))
        ..addByte(8)
        ..addByte(1)
        ..add(_u32(0));
      final abstractOffset = cuBody.length + 4;
      cuBody
        ..addByte(2)
        ..add(utf8.encode('increment'))
        ..addByte(0)
        ..add([1, 27]) // package:my_app/counter.dart:27
        ..addByte(3)
        ..add(_u32(abstractOffset))
        ..add(_u64(0x2000))
        ..add(_u32(0x20))
        ..addByte(4)
        ..add(_u32(abstractOffset))
        ..add(_u64(0x2020))
        ..add(_u32(0x20))
        ..add([2, 99]) // /Users/alice/private.dart -> rejected, no fallback
        ..addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: abbrev,
        debugLine: debugLine,
      );

      expect(
        ranges,
        equals(const [
          (
            start: 0x2000,
            size: 0x20,
            name: 'increment (package:my_app/counter.dart:27)',
          ),
          (start: 0x2020, size: 0x20, name: 'increment'),
        ]),
      );
    });

    test('extracts DWARF v5 0-indexed file:line using debug_line_str', () {
      final lineStr = _StringTable();
      final dirOff = lineStr.add('lib');
      final file0Off = lineStr.add('app.dart');
      final file1Off = lineStr.add('/Users/alice/native.c');

      final hdr = BytesBuilder()
        ..add([1, 1, 1, 0, 1, 1]) // header flags, opcode_base=1
        ..add([1, 1, 0x1f, 1]) // 1 dir: DW_LNCT_path(line_strp)
        ..add(_u32(dirOff))
        ..add([2, 1, 0x1f, 2, 0x0b, 2]) // 2 files: path(line_strp), dir(data1)
        ..add(_u32(file0Off))
        ..addByte(0)
        ..add(_u32(file1Off))
        ..addByte(0);
      final hdrBytes = hdr.takeBytes();
      final debugLine = _wrapCu32(
        (BytesBuilder()
              ..add(_u16(5))
              ..add([8, 0])
              ..add(_u32(hdrBytes.length))
              ..add(hdrBytes))
            .takeBytes(),
      );

      final cuBody = BytesBuilder()
        ..add(_u16(5))
        ..add([0x01, 8])
        ..add(_u32(0))
        ..addByte(1)
        ..add(_u32(0))
        ..addByte(2)
        ..add(utf8.encode('run'))
        ..addByte(0)
        ..add(_u64(0x400))
        ..add(_u32(0x10))
        ..add([0, 15]) // v5 0-based index -> lib/app.dart:15
        ..addByte(2)
        ..add(utf8.encode('nativeInit'))
        ..addByte(0)
        ..add(_u64(0x410))
        ..add(_u32(0x10))
        ..add([1, 8]) // /Users/alice/native.c -> rejected
        ..addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: _cuAndSubWithDeclAbbrev,
        debugLine: debugLine,
        debugLineStr: lineStr.takeBytes(),
      );

      expect(
        ranges,
        equals(const [
          (start: 0x400, size: 0x10, name: 'run (lib/app.dart:15)'),
          (start: 0x410, size: 0x10, name: 'nativeInit'),
        ]),
      );
    });

    test('falls back to plain names when debugLine is truncated', () {
      final cuBody = BytesBuilder()
        ..add(_u16(4))
        ..add(_u32(0))
        ..addByte(8)
        ..addByte(1)
        ..add(_u32(0))
        ..addByte(2)
        ..add(utf8.encode('main'))
        ..addByte(0)
        ..add(_u64(0x500))
        ..add(_u32(0x20))
        ..add([1, 9])
        ..addByte(0);

      final ranges = extractDwarfSubprograms(
        debugInfo: _wrapCu32(cuBody.takeBytes()),
        debugAbbrev: _cuAndSubWithDeclAbbrev,
        debugLine: Uint8List.fromList([0x64, 0, 0, 0, 4, 0]),
      );

      expect(
        ranges,
        equals(const [(start: 0x500, size: 0x20, name: 'main')]),
      );
    });
  });
}

// [1] CU: stmt_list(sec_offset)
// [2] subprogram: name(string), low_pc(addr), high_pc(data4),
//     decl_file(data1), decl_line(data1)
final _cuAndSubWithDeclAbbrev =
    (BytesBuilder()
          ..add([1, 0x11, 1, 0x10, 0x17, 0, 0])
          ..add([
            2,
            0x2e,
            0,
            0x03,
            0x08,
            0x11,
            0x01,
            0x12,
            0x06,
            0x3a,
            0x0b,
            0x3b,
            0x0b,
            0,
            0,
          ])
          ..addByte(0))
        .takeBytes();

Uint8List _buildV4DebugLine({
  required List<String> directories,
  required List<({String name, int dirIndex})> files,
}) {
  final hdr = BytesBuilder()..add([1, 1, 1, 0, 1, 1]);
  for (final dir in directories) {
    hdr
      ..add(utf8.encode(dir))
      ..addByte(0);
  }
  hdr.addByte(0);
  for (final file in files) {
    hdr
      ..add(utf8.encode(file.name))
      ..addByte(0)
      ..add([file.dirIndex, 0, 0]); // dirIndex, mtime, size
  }
  hdr.addByte(0);
  final hdrBytes = hdr.takeBytes();
  return _wrapCu32(
    (BytesBuilder()
          ..add(_u16(4))
          ..add(_u32(hdrBytes.length))
          ..add(hdrBytes))
        .takeBytes(),
  );
}

Uint8List _wrapCu32(Uint8List body) {
  return (BytesBuilder()
        ..add(_u32(body.length))
        ..add(body))
      .takeBytes();
}

Uint8List _u16(int v) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

Uint8List _u32(int v) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

Uint8List _u64(int v) =>
    Uint8List(8)..buffer.asByteData().setUint64(0, v, Endian.little);

class _StringTable {
  final _builder = BytesBuilder()..addByte(0);

  int add(String value) {
    final offset = _builder.length;
    _builder
      ..add(utf8.encode(value))
      ..addByte(0);
    return offset;
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

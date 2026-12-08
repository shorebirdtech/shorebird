// cspell:words abbrev addrx dsym exprloc loclistx rnglistx sbsymbols sleb strp
// cspell:words strx udata uleb
import 'dart:convert';
import 'dart:typed_data';

import 'package:shorebird_cli/src/symbols/sbsymbols.dart';

const _maxUint32 = 0xffffffff;

const _dwTagCompileUnit = 0x11;
const _dwTagSubprogram = 0x2e;
const _dwTagPartialUnit = 0x3c;

const _dwAtName = 0x03;
const _dwAtLowPc = 0x11;
const _dwAtHighPc = 0x12;
const _dwAtLinkageName = 0x6e;
const _dwAtAbstractOrigin = 0x31;
const _dwFormRefAddr = 0x10;
const _dwAtSpecification = 0x47;
const _dwAtStrOffsetsBase = 0x72;
const _dwAtAddrBase = 0x73;
const _dwAtMipsLinkageName = 0x2007;

const _dwFormAddr = 0x01;
const _dwFormIndirect = 0x16;
const _dwFormAddrx = 0x1b;
const _dwFormImplicitConst = 0x21;
const _dwFormAddrx1 = 0x29;
const _dwFormAddrx4 = 0x2c;

/// Extracts function address ranges from DWARF `DW_TAG_subprogram` entries in
/// [debugInfo] and [debugAbbrev], resolving string and address tables from
/// [debugStr], [debugStrOffsets], and [debugAddr].
///
/// When [baseAddress] is non-zero, it is subtracted from each subprogram's
/// `DW_AT_low_pc` so returned ranges are image-relative.
List<SbsymbolsRange> extractDwarfSubprograms({
  required Uint8List debugInfo,
  required Uint8List debugAbbrev,
  Uint8List? debugStr,
  Uint8List? debugStrOffsets,
  Uint8List? debugAddr,
  int baseAddress = 0,
}) {
  if (debugInfo.isEmpty || debugAbbrev.isEmpty) return const [];
  return _DwarfSubprogramParser(
    debugAbbrev: debugAbbrev,
    debugStr: debugStr,
    debugStrOffsets: debugStrOffsets,
    debugAddr: debugAddr,
    baseAddress: baseAddress,
  ).parse(debugInfo);
}

class _DwarfSubprogramParser {
  _DwarfSubprogramParser({
    required this.debugAbbrev,
    required this.debugStr,
    required this.debugStrOffsets,
    required this.debugAddr,
    required this.baseAddress,
  });

  final Uint8List debugAbbrev;
  final Uint8List? debugStr;
  final Uint8List? debugStrOffsets;
  final Uint8List? debugAddr;
  final int baseAddress;
  final _abbrevCache = <int, Map<int, _Abbrev>>{};

  /// Names of subprogram DIEs, by their offset in `.debug_info`.
  final _names = <int, String>{};

  /// For a nameless subprogram DIE, the DIE its name comes from.
  final _origins = <int, int>{};

  /// Ranges whose name is on another DIE (`DW_AT_abstract_origin` or
  /// `DW_AT_specification`). Dart's gen_snapshot emits every compiled
  /// function this way: the name on an abstract `DW_INL_inlined` DIE, the
  /// address range on a concrete DIE that points to it. Resolved once every
  /// unit is read, since the reference may point forward or into another
  /// unit.
  final _pending = <({int start, int size, int origin})>[];

  List<SbsymbolsRange> parse(Uint8List debugInfo) {
    final ranges = <SbsymbolsRange>[];
    final info = _DwarfReader(debugInfo);

    while (info.remaining >= 4) {
      final unitStart = info.offset;
      final int unitLength;
      final bool is64Bit;
      try {
        final initialLength = info.readUint32();
        if (initialLength == 0) break;
        if (initialLength == 0xffffffff) {
          is64Bit = true;
          unitLength = info.readUint64();
        } else if (initialLength >= 0xfffffff0) {
          break;
        } else {
          is64Bit = false;
          unitLength = initialLength;
        }
      } on _DwarfParseException {
        break;
      }

      final unitEnd = info.offset + unitLength;
      if (unitLength <= 0 ||
          unitEnd < info.offset ||
          unitEnd > debugInfo.length) {
        break;
      }
      final cu = _DwarfReader(debugInfo, info.offset, unitEnd);
      info.offset = unitEnd;
      _readUnit(cu, unitStart, is64Bit ? 8 : 4, ranges);
    }
    for (final pending in _pending) {
      final name = _resolveName(pending.origin);
      if (name != null) {
        ranges.add((start: pending.start, size: pending.size, name: name));
      }
    }
    return ranges;
  }

  /// The name of the DIE at [offset], following up to 8 nameless
  /// `DW_AT_abstract_origin`/`DW_AT_specification` links.
  String? _resolveName(int offset) {
    var current = offset;
    for (var hops = 0; hops < 8; hops++) {
      final name = _names[current];
      if (name != null) return name;
      final next = _origins[current];
      if (next == null) return null;
      current = next;
    }
    return null;
  }

  void _readUnit(
    _DwarfReader cu,
    int unitStart,
    int offsetSize,
    List<SbsymbolsRange> ranges,
  ) {
    try {
      final version = cu.readUint16();
      if (version < 2 || version > 5) return;

      final int abbrevOffset;
      final int addressSize;
      if (version == 5) {
        final unitType = cu.readUint8();
        addressSize = cu.readUint8();
        abbrevOffset = cu.readOffset(offsetSize);
        if (unitType == 0x04 || unitType == 0x05) {
          cu.skip(8); // DW_UT_skeleton / DW_UT_split_compile dwo_id
        } else if (unitType == 0x02 || unitType == 0x06) {
          cu.skip(8 + offsetSize); // DW_UT_type / DW_UT_split_type
        }
      } else {
        abbrevOffset = cu.readOffset(offsetSize);
        addressSize = cu.readUint8();
      }
      if (addressSize != 4 && addressSize != 8) return;

      final abbrevs = _abbrevCache.putIfAbsent(
        abbrevOffset,
        () => _parseAbbrevTable(debugAbbrev, abbrevOffset),
      );
      if (abbrevs.isEmpty) return;

      var strOffsetsBase = 0;
      var addrBase = 0;

      while (!cu.isAtEnd) {
        final dieOffset = cu.offset;
        final code = cu.readUleb128();
        if (code == 0) continue;
        final abbrev = abbrevs[code];
        if (abbrev == null) return;

        final isCu =
            abbrev.tag == _dwTagCompileUnit || abbrev.tag == _dwTagPartialUnit;
        final isSub = abbrev.tag == _dwTagSubprogram;

        String? name;
        String? linkageName;
        int? origin;
        int? lowPc;
        int? highPc;
        var highPcIsAddress = false;

        for (final attr in abbrev.attributes) {
          var form = attr.form;
          while (form == _dwFormIndirect) {
            form = cu.readUleb128();
          }
          final want =
              (isCu &&
                  (attr.name == _dwAtStrOffsetsBase ||
                      attr.name == _dwAtAddrBase)) ||
              (isSub &&
                  (attr.name == _dwAtName ||
                      attr.name == _dwAtLinkageName ||
                      attr.name == _dwAtMipsLinkageName ||
                      attr.name == _dwAtAbstractOrigin ||
                      attr.name == _dwAtSpecification ||
                      attr.name == _dwAtLowPc ||
                      attr.name == _dwAtHighPc));

          final value = _readForm(
            cu,
            form,
            attr.implicitConst,
            version,
            addressSize,
            offsetSize,
            want,
            strOffsetsBase,
            addrBase,
          );
          if (!want) continue;
          if (isCu) {
            if (attr.name == _dwAtStrOffsetsBase && value is int) {
              strOffsetsBase = value;
            } else if (attr.name == _dwAtAddrBase && value is int) {
              addrBase = value;
            }
          } else if (isSub) {
            switch (attr.name) {
              case _dwAtName when value is String:
                name = value;
              case (_dwAtLinkageName || _dwAtMipsLinkageName)
                  when value is String:
                linkageName = value;
              case (_dwAtAbstractOrigin || _dwAtSpecification)
                  when value is int && origin == null:
                // ref_addr is an offset into .debug_info; the other
                // reference forms are relative to the unit's header.
                origin = form == _dwFormRefAddr ? value : unitStart + value;
              case _dwAtLowPc when value is int:
                lowPc = value;
              case _dwAtHighPc when value is int:
                highPc = value;
                highPcIsAddress = _isAddressForm(form);
            }
          }
        }

        if (!isSub) continue;
        final ownName = (name != null && name.isNotEmpty) ? name : linkageName;
        final resolvedName = (ownName == null || ownName.isEmpty)
            ? null
            : ownName;
        if (resolvedName != null) {
          _names[dieOffset] = resolvedName;
        } else if (origin != null) {
          _origins[dieOffset] = origin;
        }
        if (lowPc == null || highPc == null) continue;
        if (resolvedName == null && origin == null) continue;
        final size = highPcIsAddress ? highPc - lowPc : highPc;
        final start = baseAddress > 0 ? lowPc - baseAddress : lowPc;
        if (start >= 0 &&
            start <= _maxUint32 &&
            size > 0 &&
            size <= _maxUint32) {
          if (resolvedName != null) {
            ranges.add((start: start, size: size, name: resolvedName));
          } else {
            _pending.add((start: start, size: size, origin: origin!));
          }
        }
      }
    } on _DwarfParseException {
      return;
    }
  }

  Object? _readForm(
    _DwarfReader cu,
    int form,
    int implicitConst,
    int version,
    int addressSize,
    int offsetSize,
    bool want,
    int strOffsetsBase,
    int addrBase,
  ) {
    switch (form) {
      case _dwFormAddr:
        return cu.readOffset(addressSize);
      case 0x0b: // data1
        return cu.readUint8();
      case 0x05: // data2
        return cu.readUint16();
      case 0x06: // data4
        return cu.readUint32();
      case 0x07: // data8
        return cu.readUint64();
      case 0x1e: // data16
        cu.skip(16);
      case 0x0d: // sdata
        return cu.readSleb128();
      case 0x0f: // udata
        return cu.readUleb128();
      case _dwFormImplicitConst:
        return implicitConst;
      case 0x17: // sec_offset
        return cu.readOffset(offsetSize);
      case 0x08: // string
        return want ? cu.readCString() : cu.skipCString();
      case 0x0e: // strp
        final off = cu.readOffset(offsetSize);
        return want ? _readCStringAt(debugStr, off) : null;
      case 0x1a || 0x25 || 0x26 || 0x27 || 0x28: // strx, strx1..4
        final idx = _readIndex(cu, form);
        if (!want) return null;
        final off = _readTableInt(
          debugStrOffsets,
          strOffsetsBase,
          idx,
          offsetSize,
        );
        return off == null ? null : _readCStringAt(debugStr, off);
      case _dwFormAddrx || 0x29 || 0x2a || 0x2b || 0x2c: // addrx, addrx1..4
        final idx = _readIndex(cu, form);
        return want
            ? _readTableInt(debugAddr, addrBase, idx, addressSize)
            : null;
      case 0x0a: // block1
        cu.skip(cu.readUint8());
      case 0x03: // block2
        cu.skip(cu.readUint16());
      case 0x04: // block4
        cu.skip(cu.readUint32());
      case 0x09 || 0x18: // block, exprloc
        cu.skip(cu.readUleb128());
      case 0x0c: // flag
        cu.skip(1);
      case 0x11: // ref1
        return cu.readUint8();
      case 0x19: // flag_present
        return null;
      case 0x12: // ref2
        return cu.readUint16();
      case 0x13: // ref4
        return cu.readUint32();
      case 0x1c: // ref_sup4
        cu.skip(4);
      case 0x14: // ref8
        return cu.readUint64();
      case 0x20 || 0x24: // ref_sig8, ref_sup8
        cu.skip(8);
      case 0x15: // ref_udata
        return cu.readUleb128();
      case 0x22 || 0x23: // loclistx, rnglistx
        cu.readUleb128();
      case _dwFormRefAddr:
        return cu.readOffset(version == 2 ? addressSize : offsetSize);
      case 0x1d || 0x1f: // strp_sup, line_strp
        cu.skip(offsetSize);
      default:
        throw const _DwarfParseException();
    }
    return null;
  }
}

bool _isAddressForm(int form) =>
    form == _dwFormAddr ||
    form == _dwFormAddrx ||
    (form >= _dwFormAddrx1 && form <= _dwFormAddrx4);

int _readIndex(_DwarfReader cu, int form) => switch (form) {
  0x1a || _dwFormAddrx => cu.readUleb128(),
  0x25 || 0x29 => cu.readUint8(),
  0x26 || 0x2a => cu.readUint16(),
  0x27 || 0x2b => cu.readUint24(),
  0x28 || 0x2c => cu.readUint32(),
  _ => throw const _DwarfParseException(),
};

Map<int, _Abbrev> _parseAbbrevTable(Uint8List bytes, int startOffset) {
  if (startOffset < 0 || startOffset >= bytes.length) return const {};
  final reader = _DwarfReader(bytes, startOffset);
  final table = <int, _Abbrev>{};
  try {
    while (!reader.isAtEnd) {
      final code = reader.readUleb128();
      if (code == 0) break;
      final tag = reader.readUleb128();
      reader.skip(1);
      final attrs = <_AttrSpec>[];
      while (true) {
        final name = reader.readUleb128();
        final form = reader.readUleb128();
        if (name == 0 && form == 0) break;
        final ic = form == _dwFormImplicitConst ? reader.readSleb128() : 0;
        attrs.add(_AttrSpec(name, form, ic));
      }
      table[code] = _Abbrev(tag, attrs);
    }
  } on _DwarfParseException {
    return table;
  }
  return table;
}

String? _readCStringAt(Uint8List? section, int offset) {
  if (section == null || offset < 0 || offset >= section.length) return null;
  var end = offset;
  while (end < section.length && section[end] != 0) {
    end++;
  }
  return utf8.decode(section.sublist(offset, end), allowMalformed: true);
}

int? _readTableInt(Uint8List? section, int base, int index, int size) {
  if (section == null || base < 0 || index < 0) return null;
  if (index > (section.length - base) ~/ size) return null;
  final offset = base + index * size;
  if (offset + size > section.length) return null;
  final data = ByteData.sublistView(section);
  return size == 8
      ? data.getUint64(offset, Endian.little)
      : data.getUint32(offset, Endian.little);
}

class _Abbrev {
  const _Abbrev(this.tag, this.attributes);
  final int tag;
  final List<_AttrSpec> attributes;
}

class _AttrSpec {
  const _AttrSpec(this.name, this.form, this.implicitConst);
  final int name;
  final int form;
  final int implicitConst;
}

class _DwarfParseException implements Exception {
  const _DwarfParseException();
}

class _DwarfReader {
  _DwarfReader(this.bytes, [this.offset = 0, int? end])
    : end = end ?? bytes.length,
      _data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _data;
  final int end;
  int offset;

  int get remaining => end - offset;
  bool get isAtEnd => offset >= end;

  void _require(int count) {
    if (count < 0 || offset + count > end) throw const _DwarfParseException();
  }

  void skip(int count) {
    _require(count);
    offset += count;
  }

  int readUint8() {
    _require(1);
    return bytes[offset++];
  }

  int readUint16() {
    _require(2);
    final v = _data.getUint16(offset, Endian.little);
    offset += 2;
    return v;
  }

  int readUint24() {
    _require(3);
    final v =
        bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16);
    offset += 3;
    return v;
  }

  int readUint32() {
    _require(4);
    final v = _data.getUint32(offset, Endian.little);
    offset += 4;
    return v;
  }

  int readUint64() {
    _require(8);
    final v = _data.getUint64(offset, Endian.little);
    offset += 8;
    return v;
  }

  int readOffset(int size) => size == 8 ? readUint64() : readUint32();

  int readUleb128() {
    var result = 0;
    var shift = 0;
    while (shift < 64) {
      final byte = readUint8();
      result |= (byte & 0x7f) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
    }
    throw const _DwarfParseException();
  }

  int readSleb128() {
    var result = 0;
    var shift = 0;
    while (shift < 64) {
      final byte = readUint8();
      result |= (byte & 0x7f) << shift;
      shift += 7;
      if ((byte & 0x80) == 0) {
        if (shift < 64 && (byte & 0x40) != 0) result |= ~0 << shift;
        return result;
      }
    }
    throw const _DwarfParseException();
  }

  String readCString() {
    final start = offset;
    while (offset < end && bytes[offset] != 0) {
      offset++;
    }
    if (offset >= end) throw const _DwarfParseException();
    final value = utf8.decode(
      bytes.sublist(start, offset),
      allowMalformed: true,
    );
    offset++;
    return value;
  }

  Null skipCString() {
    while (offset < end && bytes[offset] != 0) {
      offset++;
    }
    if (offset >= end) throw const _DwarfParseException();
    offset++;
    return null;
  }
}

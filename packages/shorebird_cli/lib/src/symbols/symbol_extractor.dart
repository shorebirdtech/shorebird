// cspell:words abbrev dsym dsymutil dynsym nlist sbsymbols symtab vmaddr
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:elf/elf.dart';
import 'package:macho/macho.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/symbols/dwarf_subprograms.dart';
import 'package:shorebird_cli/src/symbols/sbsymbols.dart';

/// A start offset and size in SBSY v1 are each a `uint32`.
const _maxUint32 = 0xffffffff;

/// `S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS`.
const _machoInstructionSectionFlags = 0x80000400;

final _machoTempLabel = RegExp(r'^[lL]tmp\d+$');

/// A reference to a [SymbolExtractor] instance.
final symbolExtractorRef = create(SymbolExtractor.new);

/// The [SymbolExtractor] instance available in the current zone.
SymbolExtractor get symbolExtractor => read(symbolExtractorRef);

/// {@template symbol_extractor}
/// Turns the debug info a Dart build leaves behind into the symbol index
/// crash symbolication reads.
/// {@endtemplate}
class SymbolExtractor {
  /// {@macro symbol_extractor}
  const SymbolExtractor();

  /// Writes the SBSY v1 index of the functions in [debugInfo] to [output],
  /// measured against [image], and returns it.
  ///
  /// Returns null when [debugInfo] names no functions, such as an unparseable
  /// file or a dSYM with neither DWARF subprograms nor `LC_SYMTAB` symbols. A
  /// release with no index is symbolicated as raw offsets rather than failing.
  File? writeIndex({
    required File debugInfo,
    required File output,
    required SymbolImage image,
  }) => writeIndexes(debugInfoByImage: {image: debugInfo}, output: output);

  /// Writes a single SBSY v1 index combining every non-empty image in
  /// [debugInfoByImage] to [output], and returns it.
  ///
  /// Returns null when none of the inputs name any functions.
  File? writeIndexes({
    required Map<SymbolImage, File> debugInfoByImage,
    required File output,
  }) {
    final rangesByImage = <SymbolImage, List<SbsymbolsRange>>{};
    for (final MapEntry(key: image, value: debugInfo)
        in debugInfoByImage.entries) {
      final ranges = _readRanges(debugInfo, image: image);
      if (ranges.isNotEmpty) rangesByImage[image] = ranges;
    }
    if (rangesByImage.isEmpty) return null;
    output.parent.createSync(recursive: true);
    return output..writeAsBytesSync(encodeSbsymbols(rangesByImage));
  }

  /// Writes [source] gzipped to [destination] and returns it.
  File compress({required File source, required File destination}) {
    destination.parent.createSync(recursive: true);
    return destination..writeAsBytesSync(gzip.encode(source.readAsBytesSync()));
  }

  /// The address ranges of the functions [debugInfo] names.
  ///
  /// For ELF files, read DWARF `DW_TAG_subprogram` entries when present and
  /// fill uncovered ranges from `.symtab`. For [SymbolImage.release] and
  /// [SymbolImage.vmcode], `.dynsym` is deliberately not a fallback: it names
  /// the snapshot's blobs rather than its functions, and a range covering a
  /// whole blob would answer every offset inside it with the blob's name. For
  /// [SymbolImage.host] (native app `.so` libraries), `.dynsym` is used as a
  /// fallback when neither DWARF nor `.symtab` yields functions.
  ///
  /// For Mach-O dSYMs and binaries, read `DW_TAG_subprogram` entries from
  /// `__DWARF,__debug_info` and fill uncovered executable ranges (such as Dart
  /// AOT stubs like `InvokeDartCode` or stripped host binaries) from
  /// `LC_SYMTAB`, shifted by `__TEXT.vmaddr` so ranges stay image-relative.
  List<SbsymbolsRange> _readRanges(
    File debugInfo, {
    required SymbolImage image,
  }) {
    final bytes = debugInfo.readAsBytesSync();
    final elfRanges = _readElfRanges(bytes, image: image);
    if (elfRanges != null) return elfRanges;

    final machoRanges = _readMachORanges(bytes, debugInfo.path);
    if (machoRanges != null) return machoRanges;

    return const [];
  }

  List<SbsymbolsRange>? _readElfRanges(
    Uint8List bytes, {
    required SymbolImage image,
  }) {
    final ElfFile elf;
    try {
      elf = const ElfParser().parse(bytes);
    } on FormatException {
      return null;
    }
    final debugInfo = elf.debugSections['.debug_info'];
    final debugAbbrev = elf.debugSections['.debug_abbrev'];
    final dwarfRanges = (debugInfo != null && debugAbbrev != null)
        ? extractDwarfSubprograms(
            debugInfo: debugInfo,
            debugAbbrev: debugAbbrev,
            debugStr: elf.debugSections['.debug_str'],
            debugStrOffsets: elf.debugSections['.debug_str_offsets'],
            debugAddr: elf.debugSections['.debug_addr'],
            debugLine: elf.debugSections['.debug_line'],
            debugLineStr: elf.debugSections['.debug_line_str'],
          )
        : const <SbsymbolsRange>[];

    var fallbackRanges = _elfFunctionRanges(elf.staticSymbols);
    if (dwarfRanges.isEmpty &&
        fallbackRanges.isEmpty &&
        image == SymbolImage.host) {
      fallbackRanges = _elfFunctionRanges(elf.dynamicSymbols);
    }
    return _mergeFallbackRanges(
      primary: dwarfRanges,
      fallback: fallbackRanges,
    );
  }

  List<SbsymbolsRange> _elfFunctionRanges(List<ElfSymbol> symbols) => [
    for (final symbol in symbols)
      if (symbol.isFunction &&
          symbol.size > 0 &&
          symbol.name.isNotEmpty &&
          !_isSnapshotBoundarySymbol(symbol.name))
        (start: symbol.value, size: symbol.size, name: symbol.name),
  ];

  List<SbsymbolsRange>? _readMachORanges(Uint8List bytes, String path) {
    final MachOFile macho;
    try {
      macho = const MachOParser().parse(bytes);
    } on FormatException catch (error) {
      logger.detail('$path is not readable as an ELF or Mach-O: $error');
      return null;
    }
    for (final slice in macho.slices) {
      final textVmaddr = _textVmaddr(slice);
      final dwarfRanges = _readSliceDwarfRanges(slice, textVmaddr: textVmaddr);
      final symtabRanges = _readSliceSymtabRanges(
        slice,
        textVmaddr: textVmaddr,
      );
      final merged = _mergeFallbackRanges(
        primary: dwarfRanges,
        fallback: symtabRanges,
      );
      if (merged.isNotEmpty) return merged;
    }
    return const [];
  }

  int _textVmaddr(MachOSlice slice) {
    for (final segment in slice.segments) {
      if (segment.name == '__TEXT') return segment.vmaddr;
    }
    return 0;
  }

  List<SbsymbolsRange> _readSliceDwarfRanges(
    MachOSlice slice, {
    required int textVmaddr,
  }) {
    Uint8List? debugInfo;
    Uint8List? debugAbbrev;
    Uint8List? debugStr;
    Uint8List? debugStrOffsets;
    Uint8List? debugAddr;
    Uint8List? debugLine;
    Uint8List? debugLineStr;
    for (final section in slice.sections) {
      if (section.segname != '__DWARF') continue;
      switch (section.sectname) {
        case '__debug_info':
          debugInfo = section.bytes;
        case '__debug_abbrev':
          debugAbbrev = section.bytes;
        case '__debug_str':
          debugStr = section.bytes;
        // Mach-O section names are capped at 16 bytes, so `__debug_str_offsets`
        // is stored as `__debug_str_offs`.
        case '__debug_str_offs' || '__debug_str_offsets':
          debugStrOffsets = section.bytes;
        case '__debug_addr':
          debugAddr = section.bytes;
        case '__debug_line':
          debugLine = section.bytes;
        case '__debug_line_str':
          debugLineStr = section.bytes;
      }
    }
    if (debugInfo == null || debugAbbrev == null) return const [];

    return extractDwarfSubprograms(
      debugInfo: debugInfo,
      debugAbbrev: debugAbbrev,
      debugStr: debugStr,
      debugStrOffsets: debugStrOffsets,
      debugAddr: debugAddr,
      debugLine: debugLine,
      debugLineStr: debugLineStr,
      baseAddress: textVmaddr,
    );
  }

  /// Derives image-relative ranges from `LC_SYMTAB` symbols in executable
  /// `__TEXT` sections, sizing each symbol up to the next symbol or section
  /// end since Mach-O `nlist_64` records no symbol size.
  List<SbsymbolsRange> _readSliceSymtabRanges(
    MachOSlice slice, {
    required int textVmaddr,
  }) {
    if (slice.symbols.isEmpty) return const [];
    final symbolsBySection = <int, List<MachOSymbol>>{};
    for (final symbol in slice.symbols) {
      if (!symbol.isDefinedInSection || symbol.name.isEmpty) continue;
      if (_isIgnoredMachOSymbol(symbol.name)) continue;
      final sectionIndex = symbol.nSect - 1;
      if (sectionIndex < 0 || sectionIndex >= slice.sections.length) continue;
      final section = slice.sections[sectionIndex];
      if (!_isExecutableTextSection(section)) continue;
      if (symbol.nValue < section.addr ||
          symbol.nValue >= section.addr + section.size) {
        continue;
      }
      (symbolsBySection[sectionIndex] ??= []).add(symbol);
    }

    final ranges = <SbsymbolsRange>[];
    for (final MapEntry(key: sectionIndex, value: symbols)
        in symbolsBySection.entries) {
      final section = slice.sections[sectionIndex];
      final sectionEnd = section.addr + section.size;
      // Prefer external symbols over local labels when two share an address.
      symbols.sort((a, b) {
        final cmp = a.nValue.compareTo(b.nValue);
        if (cmp != 0) return cmp;
        if (a.isExternal != b.isExternal) return a.isExternal ? -1 : 1;
        return 0;
      });

      final deduped = <MachOSymbol>[];
      for (final symbol in symbols) {
        if (deduped.isEmpty || deduped.last.nValue != symbol.nValue) {
          deduped.add(symbol);
        }
      }

      for (var i = 0; i < deduped.length; i++) {
        final symbol = deduped[i];
        final nextAddr = i + 1 < deduped.length
            ? deduped[i + 1].nValue
            : sectionEnd;
        final start = symbol.nValue - textVmaddr;
        final size = nextAddr - symbol.nValue;
        if (start < 0 || start > _maxUint32 || size <= 0 || size > _maxUint32) {
          continue;
        }
        ranges.add((
          start: start,
          size: size,
          name: _normalizeMachOSymbolName(symbol.name),
        ));
      }
    }
    return ranges;
  }

  /// Keeps every range in [primary] and adds any range in [fallback] whose
  /// start is not already covered by [primary], clamping its end to the next
  /// [primary] range so fallback entries never overlap DWARF subprograms.
  List<SbsymbolsRange> _mergeFallbackRanges({
    required List<SbsymbolsRange> primary,
    required List<SbsymbolsRange> fallback,
  }) {
    if (primary.isEmpty) return fallback;
    if (fallback.isEmpty) return primary;

    final sortedPrimary = [...primary]
      ..sort((a, b) => a.start.compareTo(b.start));
    final sortedFallback = [...fallback]
      ..sort((a, b) => a.start.compareTo(b.start));

    final merged = [...primary];
    var primaryIdx = 0;
    var maxPrimaryEnd = 0;
    for (final range in sortedFallback) {
      while (primaryIdx < sortedPrimary.length &&
          sortedPrimary[primaryIdx].start <= range.start) {
        maxPrimaryEnd = math.max(
          maxPrimaryEnd,
          sortedPrimary[primaryIdx].start + sortedPrimary[primaryIdx].size,
        );
        primaryIdx++;
      }
      if (range.start < maxPrimaryEnd) continue;
      var end = range.start + range.size;
      if (primaryIdx < sortedPrimary.length) {
        end = math.min(end, sortedPrimary[primaryIdx].start);
      }
      final size = end - range.start;
      if (size > 0) {
        merged.add((start: range.start, size: size, name: range.name));
      }
    }
    return merged;
  }

  static bool _isExecutableTextSection(MachOSection section) =>
      section.segname == '__TEXT' &&
      (section.sectname == '__text' ||
          (section.flags & _machoInstructionSectionFlags) != 0);

  static bool _isSnapshotBoundarySymbol(String name) {
    final bare = name.startsWith('_') ? name.substring(1) : name;
    return bare == 'kDartVmSnapshotInstructions' ||
        bare == 'kDartIsolateSnapshotInstructions' ||
        bare == 'kDartVmSnapshotData' ||
        bare == 'kDartIsolateSnapshotData';
  }

  static bool _isIgnoredMachOSymbol(String name) =>
      _isSnapshotBoundarySymbol(name) || _machoTempLabel.hasMatch(name);

  static String _normalizeMachOSymbolName(String name) =>
      name.startsWith('_') && name.length > 1 ? name.substring(1) : name;
}

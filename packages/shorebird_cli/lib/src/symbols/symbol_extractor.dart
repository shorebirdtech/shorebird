// cspell:words abbrev dsym dsymutil sbsymbols symtab vmaddr
import 'dart:io';
import 'dart:typed_data';

import 'package:elf/elf.dart';
import 'package:macho/macho.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/symbols/dwarf_subprograms.dart';
import 'package:shorebird_cli/src/symbols/sbsymbols.dart';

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
  /// file or a dSYM with no `__DWARF,__debug_info` section. A release with no
  /// index is symbolicated as raw offsets rather than failing.
  File? writeIndex({
    required File debugInfo,
    required File output,
    required SymbolImage image,
  }) {
    final ranges = _readRanges(debugInfo);
    if (ranges.isEmpty) return null;
    output.parent.createSync(recursive: true);
    return output..writeAsBytesSync(encodeSbsymbols({image: ranges}));
  }

  /// Writes [source] gzipped to [destination] and returns it.
  File compress({required File source, required File destination}) {
    destination.parent.createSync(recursive: true);
    return destination..writeAsBytesSync(gzip.encode(source.readAsBytesSync()));
  }

  /// The address ranges of the functions [debugInfo] names.
  ///
  /// For ELF files, read from `.symtab`, which gen_snapshot's debug output
  /// carries one entry in per compiled function, with the same addresses as the
  /// snapshot it was built beside. `.dynsym` is deliberately not a fallback: it
  /// names the snapshot's blobs rather than its functions, and a range covering
  /// a whole blob would answer every offset inside it with the blob's name.
  ///
  /// For Mach-O dSYMs, read from `DW_TAG_subprogram` entries in
  /// `__DWARF,__debug_info`, shifted by `__TEXT.vmaddr` so ranges stay
  /// image-relative.
  List<SbsymbolsRange> _readRanges(File debugInfo) {
    final bytes = debugInfo.readAsBytesSync();
    final elfRanges = _readElfRanges(bytes);
    if (elfRanges != null) return elfRanges;

    final machoRanges = _readMachORanges(bytes, debugInfo.path);
    if (machoRanges != null) return machoRanges;

    return const [];
  }

  List<SbsymbolsRange>? _readElfRanges(Uint8List bytes) {
    final ElfFile elf;
    try {
      elf = const ElfParser().parse(bytes);
    } on FormatException {
      return null;
    }
    return [
      for (final symbol in elf.staticSymbols)
        if (symbol.isFunction && symbol.size > 0 && symbol.name.isNotEmpty)
          (start: symbol.value, size: symbol.size, name: symbol.name),
    ];
  }

  List<SbsymbolsRange>? _readMachORanges(Uint8List bytes, String path) {
    final MachOFile macho;
    try {
      macho = const MachOParser().parse(bytes);
    } on FormatException catch (error) {
      logger.detail('$path is not readable as an ELF or Mach-O: $error');
      return null;
    }
    for (final slice in macho.slices) {
      final ranges = _readSliceDwarfRanges(slice);
      if (ranges.isNotEmpty) return ranges;
    }
    return const [];
  }

  List<SbsymbolsRange> _readSliceDwarfRanges(MachOSlice slice) {
    Uint8List? debugInfo;
    Uint8List? debugAbbrev;
    Uint8List? debugStr;
    Uint8List? debugStrOffsets;
    Uint8List? debugAddr;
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
      }
    }
    if (debugInfo == null || debugAbbrev == null) return const [];

    var textVmaddr = 0;
    for (final segment in slice.segments) {
      if (segment.name == '__TEXT') {
        textVmaddr = segment.vmaddr;
        break;
      }
    }
    return extractDwarfSubprograms(
      debugInfo: debugInfo,
      debugAbbrev: debugAbbrev,
      debugStr: debugStr,
      debugStrOffsets: debugStrOffsets,
      debugAddr: debugAddr,
      baseAddress: textVmaddr,
    );
  }
}

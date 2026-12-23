// cspell:words adrp chkstk cstring cstrings dsym dsyms dylib dylibs funcs
// cspell:words linkedit ltmp methname objc pext reexport symtab typeref
// cspell:words undetailed vmaddr
import 'dart:convert';
import 'dart:typed_data';

import 'package:macho/src/macho_parser.dart';
import 'package:meta/meta.dart';

/// The classification of a semantic difference between two Mach-O binaries.
enum MachODifferenceKind {
  /// `LC_UUID` changed (safe — regenerated per build).
  uuidChanged,

  /// `LC_CODE_SIGNATURE` or `__LINKEDIT` trailing alignment padding changed
  /// (safe — signing/linker layout noise).
  codeSignaturePaddingChanged,

  /// Unused `___chkstk_darwin` undefined symbol entry added or removed
  /// (safe — non-deterministic Xcode linker emission when unreferenced).
  chkstkDarwinChanged,

  /// DWARF / `N_OSO` compile-directory or object-file path string changed
  /// (safe — build machine path difference).
  debugPathChanged,

  /// A C `__DATE__` or `__TIME__` literal in `__TEXT,__cstring` was replaced
  /// by another literal of the same timestamp kind. Safe build clock noise.
  buildTimestampChanged,

  /// A defined or imported symbol was added.
  symbolAdded,

  /// A defined or imported symbol was removed.
  symbolRemoved,

  /// A symbol's binding, visibility, type, or defining section changed.
  symbolBindingChanged,

  /// Machine code instructions in `__TEXT,__text` changed.
  functionCodeChanged,

  /// An Objective-C class (`__objc_classname`) was added.
  objcClassAdded,

  /// An Objective-C class (`__objc_classname`) was removed.
  objcClassRemoved,

  /// An Objective-C selector (`__objc_methname`) was added.
  objcSelectorAdded,

  /// An Objective-C selector (`__objc_methname`) was removed.
  objcSelectorRemoved,

  /// A Swift nominal type, protocol, or field descriptor section
  /// (`__swift5_*`) was modified.
  swiftDescriptorChanged,

  /// A C string literal in `__TEXT,__cstring` was added, removed, or modified.
  cstringLiteralChanged,

  /// A linked dynamic library (`LC_LOAD_DYLIB`, etc.) was added.
  dylibAdded,

  /// A linked dynamic library (`LC_LOAD_DYLIB`, etc.) was removed.
  dylibRemoved,

  /// A linked dynamic library's version or linkage kind changed.
  dylibVersionChanged,

  /// A Mach-O section was added.
  sectionAdded,

  /// A Mach-O section was removed.
  sectionRemoved,

  /// Constant or initialized data (`__DATA,__const`, `__DATA,__data`, etc.)
  /// changed.
  dataChanged,

  /// A CPU architecture slice was added/removed or file type changed.
  architectureChanged,

  /// One or both binaries could not be parsed as valid Mach-O.
  unparseableBinary;

  /// Whether this kind of difference is safe to ignore during a patch check.
  bool get isSafe =>
      this == uuidChanged ||
      this == codeSignaturePaddingChanged ||
      this == chkstkDarwinChanged ||
      this == debugPathChanged ||
      this == buildTimestampChanged;
}

/// {@template macho_difference}
/// A single semantic difference found between two Mach-O binaries.
/// {@endtemplate}
class MachODifference {
  /// {@macro macho_difference}
  const MachODifference({
    required this.kind,
    required this.description,
    this.codeDiff,
  });

  /// The classification of this difference.
  final MachODifferenceKind kind;

  /// A human-readable description of the difference.
  final String description;

  /// Instruction-level diff window when [kind] is
  /// [MachODifferenceKind.functionCodeChanged].
  final MachOCodeDiff? codeDiff;
}

/// {@template macho_code_diff}
/// Where two function bodies in `__TEXT,__text` disagree.
///
/// Spans from the end of the longest common instruction prefix to the start of
/// the longest common instruction suffix.
/// {@endtemplate}
class MachOCodeDiff {
  /// {@macro macho_code_diff}
  const MachOCodeDiff({
    this.oldRegion = const [],
    this.newRegion = const [],
    this.sizeChange,
  });

  /// Canonical instructions from the old function in the differing window.
  final List<MachOCanonicalInstruction> oldRegion;

  /// Canonical instructions from the new function in the differing window.
  final List<MachOCanonicalInstruction> newRegion;

  /// Optional summary when the function body size changed or was added/removed.
  final String? sizeChange;

  /// Default number of tokens rendered per instruction unless full output is
  /// requested.
  static const int defaultTokenLimit = 4;

  /// Whether rendering with [limit] would truncate instructions or tokens.
  bool exceeds(int limit) =>
      oldRegion.length > limit ||
      newRegion.length > limit ||
      [...oldRegion, ...newRegion].any(
        (i) => i.exceedsTokens(defaultTokenLimit),
      );

  /// Whether either region carries a resolved string literal.
  bool get hasStringLiterals =>
      oldRegion.any((i) => i.hasStringLiteral) ||
      newRegion.any((i) => i.hasStringLiteral);

  /// Whether every differing instruction pair keeps the same opcode and
  /// operands and differs solely in a resolved `<segname>,<sectname>+0x<hex>`
  /// offset.
  bool get isDataOffsetOnly {
    if (sizeChange != null ||
        oldRegion.isEmpty ||
        oldRegion.length != newRegion.length) {
      return false;
    }

    var hasDifference = false;
    for (var i = 0; i < oldRegion.length; i++) {
      final oldInstruction = oldRegion[i];
      final newInstruction = newRegion[i];
      if (oldInstruction.tokens == newInstruction.tokens) continue;
      hasDifference = true;
      if (!_differsOnlyBySectionOffset(oldInstruction, newInstruction)) {
        return false;
      }
    }
    return hasDifference;
  }

  static bool _differsOnlyBySectionOffset(
    MachOCanonicalInstruction oldInstruction,
    MachOCanonicalInstruction newInstruction,
  ) {
    final oldRef = MachOCanonicalInstruction.parseSectionOffset(
      oldInstruction.tokens,
    );
    if (oldRef == null) return false;
    final newRef = MachOCanonicalInstruction.parseSectionOffset(
      newInstruction.tokens,
    );
    return newRef != null && oldRef.prefix == newRef.prefix;
  }

  /// Renders the instruction diff window as indented `-`/`+` lines.
  String describe({int? limit, bool showStringLiterals = false}) {
    final buffer = StringBuffer();

    if (sizeChange != null) {
      buffer.writeln('      $sizeChange');
    }

    void writeSide(String marker, List<MachOCanonicalInstruction> region) {
      final shown = limit == null || region.length <= limit
          ? region
          : region.take(limit).toList();
      for (final instruction in shown) {
        final address = instruction.address.toRadixString(16).padLeft(4, '0');
        final tokens = instruction.render(
          showLiterals: showStringLiterals,
          limit: showStringLiterals ? null : defaultTokenLimit,
        );
        buffer.writeln('      $marker 0x$address  $tokens');
      }
      final hidden = region.length - shown.length;
      if (hidden > 0) {
        buffer.writeln('      $marker ... $hidden more');
      }
    }

    writeSide('-', oldRegion);
    writeSide('+', newRegion);

    return buffer.toString().trimRight();
  }
}

/// {@template macho_diff_result}
/// The result of comparing two Mach-O binaries.
/// {@endtemplate}
class MachODiffResult {
  /// {@macro macho_diff_result}
  const MachODiffResult({required this.differences});

  /// Creates an empty (identical) diff result.
  const MachODiffResult.identical() : differences = const [];

  /// All differences found between the two Mach-O binaries.
  final List<MachODifference> differences;

  /// Differences that are safe build noise (e.g. `LC_UUID`, signature padding).
  Iterable<MachODifference> get safeDifferences =>
      differences.where((d) => d.kind.isSafe);

  /// Differences that indicate breaking native changes.
  Iterable<MachODifference> get breakingDifferences =>
      differences.where((d) => !d.kind.isSafe);

  /// Whether all differences are safe to ignore.
  bool get isSafe => breakingDifferences.isEmpty;

  /// Default number of instructions shown per side for a changed function.
  static const int defaultCodeDiffLimit = 4;

  /// Default number of changed functions detailed unless full output is
  /// requested.
  static const int defaultDetailedFunctionLimit = 10;

  /// Whether [describe] hides detail that `showFullCodeDiff: true` would show.
  bool get hasHiddenCodeDiff {
    final detailed = differences.where((d) => d.codeDiff != null).toList();
    return detailed.length > defaultDetailedFunctionLimit ||
        detailed.any(
          (d) =>
              d.codeDiff!.exceeds(defaultCodeDiffLimit) ||
              d.codeDiff!.hasStringLiterals,
        );
  }

  /// Formats a human-readable summary of safe and breaking differences.
  String describe({bool showFullCodeDiff = false}) {
    final buffer = StringBuffer();
    final safe = safeDifferences.toList();
    final breaking = breakingDifferences.toList();

    var detailed = 0;
    var undetailed = 0;

    void writeDifference(MachODifference diff) {
      buffer.writeln('  - ${diff.description}');
      final codeDiff = diff.codeDiff;
      if (codeDiff == null) return;
      if (!showFullCodeDiff && detailed >= defaultDetailedFunctionLimit) {
        undetailed++;
        return;
      }
      detailed++;
      final detail = codeDiff.describe(
        limit: showFullCodeDiff ? null : defaultCodeDiffLimit,
        showStringLiterals: showFullCodeDiff,
      );
      if (detail.isNotEmpty) buffer.writeln(detail);
    }

    if (safe.isNotEmpty) {
      buffer.writeln('Safe differences (${safe.length}):');
      safe.forEach(writeDifference);
    }

    if (breaking.isNotEmpty) {
      buffer.writeln('Breaking differences (${breaking.length}):');
      breaking.forEach(writeDifference);
    }

    if (undetailed > 0) {
      buffer.writeln('  ... $undetailed more changed functions not detailed');
    }

    return buffer.toString().trimRight();
  }
}

/// {@template macho_differ}
/// Compares two Mach-O binaries and produces a [MachODiffResult] classifying
/// every semantic difference as safe build noise or a breaking native change.
/// {@endtemplate}
class MachODiffer {
  /// {@macro macho_differ}
  const MachODiffer();

  /// Parses [oldBytes] and [newBytes] and compares them.
  ///
  /// If either binary fails to parse, returns a breaking [MachODiffResult]
  /// containing [MachODifferenceKind.unparseableBinary] rather than throwing.
  MachODiffResult diffBytes(
    Uint8List oldBytes,
    Uint8List newBytes, {
    Uint8List? oldDsymBytes,
    Uint8List? newDsymBytes,
    MachOParser parser = const MachOParser(),
  }) {
    final MachOFile oldFile;
    final MachOFile newFile;
    try {
      oldFile = parser.parse(oldBytes);
      newFile = parser.parse(newBytes);
      // Catch all format/parse errors so malformed binaries fail closed.
      // ignore: avoid_catches_without_on_clauses
    } catch (e) {
      return MachODiffResult(
        differences: [
          MachODifference(
            kind: MachODifferenceKind.unparseableBinary,
            description: 'Unparseable Mach-O binary: $e',
          ),
        ],
      );
    }

    MachOFile? oldDsym;
    MachOFile? newDsym;
    if (oldDsymBytes != null) {
      try {
        oldDsym = parser.parse(oldDsymBytes);
        // Ignore malformed companion dSYM without weakening binary diff.
        // ignore: avoid_catches_without_on_clauses
      } catch (_) {}
    }
    if (newDsymBytes != null) {
      try {
        newDsym = parser.parse(newDsymBytes);
        // Ignore malformed companion dSYM without weakening binary diff.
        // ignore: avoid_catches_without_on_clauses
      } catch (_) {}
    }

    return diff(oldFile, newFile, oldDsym: oldDsym, newDsym: newDsym);
  }

  /// Compares two parsed [MachOFile]s (with optional companion [oldDsym] and
  /// [newDsym] debug symbol files) and returns a [MachODiffResult].
  MachODiffResult diff(
    MachOFile oldFile,
    MachOFile newFile, {
    MachOFile? oldDsym,
    MachOFile? newDsym,
  }) {
    final differences = <MachODifference>[];

    final oldSlices = {
      for (final s in oldFile.slices)
        _archKey(s.header.cpuType, s.header.cpuSubtype): s,
    };
    final newSlices = {
      for (final s in newFile.slices)
        _archKey(s.header.cpuType, s.header.cpuSubtype): s,
    };
    final oldDsymSlices = {
      if (oldDsym != null)
        for (final s in oldDsym.slices)
          _archKey(s.header.cpuType, s.header.cpuSubtype): s,
    };
    final newDsymSlices = {
      if (newDsym != null)
        for (final s in newDsym.slices)
          _archKey(s.header.cpuType, s.header.cpuSubtype): s,
    };

    final oldKeys = oldSlices.keys.toSet();
    final newKeys = newSlices.keys.toSet();

    for (final added in newKeys.difference(oldKeys)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.architectureChanged,
          description: 'Architecture slice added: $added',
        ),
      );
    }

    for (final removed in oldKeys.difference(newKeys)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.architectureChanged,
          description: 'Architecture slice removed: $removed',
        ),
      );
    }

    for (final key in oldKeys.intersection(newKeys)) {
      _diffSlices(
        oldSlices[key]!,
        newSlices[key]!,
        oldDsymSlice: oldDsymSlices[key],
        newDsymSlice: newDsymSlices[key],
        differences: differences,
      );
    }

    return MachODiffResult(differences: differences);
  }

  void _diffSlices(
    MachOSlice oldSlice,
    MachOSlice newSlice, {
    required MachOSlice? oldDsymSlice,
    required MachOSlice? newDsymSlice,
    required List<MachODifference> differences,
  }) {
    if (oldSlice.header.fileType != newSlice.header.fileType) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.architectureChanged,
          description:
              'Mach-O file type changed from '
              '0x${oldSlice.header.fileType.toRadixString(16)} to '
              '0x${newSlice.header.fileType.toRadixString(16)}',
        ),
      );
    }

    // 1. Safe checks: LC_UUID, DWARF compile paths, __LINKEDIT padding.
    if (!_nullableBytesEqual(oldSlice.uuid, newSlice.uuid)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.uuidChanged,
          description:
              'LC_UUID changed from ${_formatUuid(oldSlice.uuid)} to '
              '${_formatUuid(newSlice.uuid)}',
        ),
      );
    }

    final oldDwarfPaths = [
      ...oldSlice.dwarfCompilePaths,
      if (oldDsymSlice != null) ...oldDsymSlice.dwarfCompilePaths,
    ];
    final newDwarfPaths = [
      ...newSlice.dwarfCompilePaths,
      if (newDsymSlice != null) ...newDsymSlice.dwarfCompilePaths,
    ];
    if (!_listEquals(oldDwarfPaths, newDwarfPaths)) {
      differences.add(
        const MachODifference(
          kind: MachODifferenceKind.debugPathChanged,
          description: 'DWARF compile path strings changed',
        ),
      );
    }

    if (!_bytesEqual(
          oldSlice.linkeditPaddingBytes,
          newSlice.linkeditPaddingBytes,
        ) ||
        (oldSlice.codeSignature == null) != (newSlice.codeSignature == null)) {
      differences.add(
        const MachODifference(
          kind: MachODifferenceKind.codeSignaturePaddingChanged,
          description:
              'LC_CODE_SIGNATURE or __LINKEDIT alignment padding changed',
        ),
      );
    }

    // 2. Linked dylibs.
    _compareDylibs(oldSlice.dylibs, newSlice.dylibs, differences);

    // 3. Structural sections (excluding DWARF and symbol stubs).
    _compareSections(oldSlice.sections, newSlice.sections, differences);

    // 4. Objective-C classes and selectors.
    _compareStringSet(
      oldItems: oldSlice.objcClassNames,
      newItems: newSlice.objcClassNames,
      addedKind: MachODifferenceKind.objcClassAdded,
      removedKind: MachODifferenceKind.objcClassRemoved,
      label: 'Objective-C class',
      differences: differences,
    );

    _compareStringSet(
      oldItems: oldSlice.objcSelectors,
      newItems: newSlice.objcSelectors,
      addedKind: MachODifferenceKind.objcSelectorAdded,
      removedKind: MachODifferenceKind.objcSelectorRemoved,
      label: 'Objective-C selector',
      differences: differences,
    );

    // 5. Swift descriptors (__swift5_*).
    _compareSwiftSections(oldSlice, newSlice, differences);

    // 6. C string literals (__TEXT,__cstring).
    _compareCstrings(oldSlice.cstrings, newSlice.cstrings, differences);

    // 7. Constant and initialized data (__DATA,__const, __DATA,__data, etc.).
    final constAlignments = _compareConstSections(
      oldSlice: oldSlice,
      newSlice: newSlice,
      oldDsymSlice: oldDsymSlice,
      newDsymSlice: newDsymSlice,
      differences: differences,
    );

    // 8. Symbol table & export trie (with unused ___chkstk_darwin filter).
    final reportedSymbols = _compareSymbols(
      oldSlice: oldSlice,
      newSlice: newSlice,
      differences: differences,
    );

    // 9. Per-function __TEXT,__text instructions.
    _compareFunctions(
      oldSlice: oldSlice,
      newSlice: newSlice,
      oldDsymSlice: oldDsymSlice,
      newDsymSlice: newDsymSlice,
      reportedSymbols: reportedSymbols,
      sectionAlignments: constAlignments,
      differences: differences,
    );
  }

  void _compareDylibs(
    List<MachODylib> oldDylibs,
    List<MachODylib> newDylibs,
    List<MachODifference> differences,
  ) {
    final oldMap = {for (final d in oldDylibs) d.name: d};
    final newMap = {for (final d in newDylibs) d.name: d};

    final oldNames = oldMap.keys.toSet();
    final newNames = newMap.keys.toSet();

    for (final added in newNames.difference(oldNames)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.dylibAdded,
          description: 'Linked dylib added: $added',
        ),
      );
    }

    for (final removed in oldNames.difference(newNames)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.dylibRemoved,
          description: 'Linked dylib removed: $removed',
        ),
      );
    }

    for (final name in oldNames.intersection(newNames)) {
      final oldDylib = oldMap[name]!;
      final newDylib = newMap[name]!;
      if (oldDylib.currentVersion != newDylib.currentVersion ||
          oldDylib.compatibilityVersion != newDylib.compatibilityVersion ||
          oldDylib.cmd != newDylib.cmd) {
        final oldVer = MachODylib.formatVersion(oldDylib.currentVersion);
        final newVer = MachODylib.formatVersion(newDylib.currentVersion);
        final oldCompat = MachODylib.formatVersion(
          oldDylib.compatibilityVersion,
        );
        final newCompat = MachODylib.formatVersion(
          newDylib.compatibilityVersion,
        );
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.dylibVersionChanged,
            description:
                'Linked dylib changed: $name '
                '(version $oldVer -> $newVer, '
                'compat $oldCompat -> $newCompat, '
                'cmd 0x${oldDylib.cmd.toRadixString(16)} -> '
                '0x${newDylib.cmd.toRadixString(16)})',
          ),
        );
      }
    }
  }

  void _compareSections(
    List<MachOSection> oldSections,
    List<MachOSection> newSections,
    List<MachODifference> differences,
  ) {
    bool isTrackedSeparately(MachOSection s) =>
        s.segname == '__DWARF' ||
        s.sectname == '__stubs' ||
        s.sectname == '__auth_stubs' ||
        s.sectname == '__stub_helper';

    final oldNames = {
      for (final s in oldSections)
        if (!isTrackedSeparately(s)) s.fullName,
    };
    final newNames = {
      for (final s in newSections)
        if (!isTrackedSeparately(s)) s.fullName,
    };

    for (final added in newNames.difference(oldNames)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.sectionAdded,
          description: 'Section added: $added',
        ),
      );
    }

    for (final removed in oldNames.difference(newNames)) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.sectionRemoved,
          description: 'Section removed: $removed',
        ),
      );
    }
  }

  void _compareStringSet({
    required List<String> oldItems,
    required List<String> newItems,
    required MachODifferenceKind addedKind,
    required MachODifferenceKind removedKind,
    required String label,
    required List<MachODifference> differences,
  }) {
    final oldSet = oldItems.toSet();
    final newSet = newItems.toSet();

    for (final added in newSet.difference(oldSet)) {
      differences.add(
        MachODifference(
          kind: addedKind,
          description: '$label added: $added',
        ),
      );
    }

    for (final removed in oldSet.difference(newSet)) {
      differences.add(
        MachODifference(
          kind: removedKind,
          description: '$label removed: $removed',
        ),
      );
    }
  }

  void _compareSwiftSections(
    MachOSlice oldSlice,
    MachOSlice newSlice,
    List<MachODifference> differences,
  ) {
    final oldSwift = oldSlice.swiftSections;
    final newSwift = newSlice.swiftSections;
    final commonKeys = oldSwift.keys.toSet().intersection(
      newSwift.keys.toSet(),
    );

    for (final key in commonKeys) {
      // Type references point at descriptors and GOT slots by relative
      // offset, which change when the linker lays those out differently;
      // compare what they point at.
      final equal = key == '__TEXT,__swift5_typeref'
          ? oldSlice.canonicalSwiftTypeRefs() ==
                newSlice.canonicalSwiftTypeRefs()
          : _bytesEqual(oldSwift[key]!, newSwift[key]!);
      if (!equal) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.swiftDescriptorChanged,
            description: 'Swift descriptor section changed: $key',
          ),
        );
      }
    }
  }

  void _compareCstrings(
    List<String> oldCstrings,
    List<String> newCstrings,
    List<MachODifference> differences,
  ) {
    final oldSet = oldCstrings.toSet();
    final newSet = newCstrings.toSet();

    final addedDates = <String>[];
    final addedTimes = <String>[];
    final addedOther = <String>[];
    for (final added in newSet.difference(oldSet)) {
      switch (_classifyBuildTimestamp(added)) {
        case _BuildTimestampKind.date:
          addedDates.add(added);
        case _BuildTimestampKind.time:
          addedTimes.add(added);
        case null:
          addedOther.add(added);
      }
    }

    final removedDates = <String>[];
    final removedTimes = <String>[];
    final removedOther = <String>[];
    for (final removed in oldSet.difference(newSet)) {
      switch (_classifyBuildTimestamp(removed)) {
        case _BuildTimestampKind.date:
          removedDates.add(removed);
        case _BuildTimestampKind.time:
          removedTimes.add(removed);
        case null:
          removedOther.add(removed);
      }
    }

    void pairTimestamps(
      List<String> removed,
      List<String> added,
      String label,
    ) {
      removed.sort();
      added.sort();
      final pairs = removed.length < added.length
          ? removed.length
          : added.length;
      for (var i = 0; i < pairs; i++) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.buildTimestampChanged,
            description:
                '$label C string literal changed: '
                '"${removed[i]}" -> "${added[i]}"',
          ),
        );
      }
      for (var i = pairs; i < added.length; i++) {
        addedOther.add(added[i]);
      }
      for (var i = pairs; i < removed.length; i++) {
        removedOther.add(removed[i]);
      }
    }

    pairTimestamps(removedDates, addedDates, 'Build date');
    pairTimestamps(removedTimes, addedTimes, 'Build time');

    // Print the length, not the text: a literal is the app's own constant and
    // can be a URL or an embedded key, and this output lands in CI logs.
    for (final added in addedOther) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.cstringLiteralChanged,
          description:
              'C string literal added: '
              'string(len=${added.length})',
        ),
      );
    }

    for (final removed in removedOther) {
      differences.add(
        MachODifference(
          kind: MachODifferenceKind.cstringLiteralChanged,
          description:
              'C string literal removed: '
              'string(len=${removed.length})',
        ),
      );
    }

    if (addedOther.isEmpty &&
        removedOther.isEmpty &&
        oldSet.length == newSet.length &&
        !_cstringListsEqualIgnoringTimestamps(oldCstrings, newCstrings)) {
      differences.add(
        const MachODifference(
          kind: MachODifferenceKind.cstringLiteralChanged,
          description: 'C string literals in __TEXT,__cstring changed',
        ),
      );
    }
  }

  Map<String, _SectionByteAlignment> _compareConstSections({
    required MachOSlice oldSlice,
    required MachOSlice newSlice,
    required MachOSlice? oldDsymSlice,
    required MachOSlice? newDsymSlice,
    required List<MachODifference> differences,
  }) {
    final oldConsts = oldSlice.constSections;
    final newConsts = newSlice.constSections;
    final alignments = <String, _SectionByteAlignment>{};
    final commonKeys = oldConsts.keys.toSet().intersection(
      newConsts.keys.toSet(),
    );
    final hasFixups =
        oldSlice.chainedFixups.isNotEmpty || newSlice.chainedFixups.isNotEmpty;
    final sectionFixups =
        <String, (Map<int, MachOChainedFixup>, Map<int, MachOChainedFixup>)>{};

    for (final key in commonKeys) {
      final oldBytes = oldConsts[key]!;
      final newBytes = newConsts[key]!;
      Uint8List? oldSlotPos;
      Uint8List? newSlotPos;
      if (hasFixups) {
        final oldMap = _sectionFixups(oldSlice, key, oldBytes.length);
        final newMap = _sectionFixups(newSlice, key, newBytes.length);
        if (oldMap.isNotEmpty || newMap.isNotEmpty) {
          sectionFixups[key] = (oldMap, newMap);
          oldSlotPos = _buildSlotMask(oldBytes.length, oldMap.keys);
          newSlotPos = _buildSlotMask(newBytes.length, newMap.keys);
        }
      }
      alignments[key] = _SectionByteAlignment.align(
        oldBytes,
        newBytes,
        oldSlotPos: oldSlotPos,
        newSlotPos: newSlotPos,
      );
    }

    _FixupTargetContext? oldCtx;
    _FixupTargetContext? newCtx;
    for (final key in commonKeys) {
      final alignment = alignments[key]!;
      var equal = alignment.isCompleteMatch;
      final fixupPair = sectionFixups[key];
      if (equal && fixupPair != null) {
        oldCtx ??= _FixupTargetContext(oldSlice, dsymSlice: oldDsymSlice);
        newCtx ??= _FixupTargetContext(newSlice, dsymSlice: newDsymSlice);
        equal = _sectionFixupsMatch(
          fixupPair.$1,
          fixupPair.$2,
          alignment,
          oldCtx,
          newCtx,
          alignments,
        );
      }
      if (!equal) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.dataChanged,
            description: 'Data section payload changed: $key',
          ),
        );
      }
    }
    return alignments;
  }

  static Map<int, MachOChainedFixup> _sectionFixups(
    MachOSlice slice,
    String sectionKey,
    int byteLength,
  ) {
    if (slice.chainedFixups.isEmpty) return const {};
    for (final s in slice.sections) {
      if (s.fullName != sectionKey) continue;
      final start = s.addr;
      final end = start + byteLength;
      return {
        for (final f in slice.chainedFixups.values)
          if (f.address >= start && f.address + 8 <= end) f.address - start: f,
      };
    }
    return const {};
  }

  static Uint8List _buildSlotMask(int length, Iterable<int> slotOffsets) {
    final mask = Uint8List(length);
    for (final offset in slotOffsets) {
      for (var k = 0; k < 8; k++) {
        mask[offset + k] = k + 1;
      }
    }
    return mask;
  }

  static bool _sectionFixupsMatch(
    Map<int, MachOChainedFixup> oldFixups,
    Map<int, MachOChainedFixup> newFixups,
    _SectionByteAlignment alignment,
    _FixupTargetContext oldCtx,
    _FixupTargetContext newCtx,
    Map<String, _SectionByteAlignment> alignments,
  ) {
    for (final MapEntry(key: oldOff, value: oldFixup) in oldFixups.entries) {
      final newFixup = newFixups[alignment.mapOldToNew(oldOff)!]!;
      if (!_fixupsEqual(oldFixup, newFixup, oldCtx, newCtx, alignments)) {
        return false;
      }
    }
    return true;
  }

  static bool _fixupsEqual(
    MachOChainedFixup oldFixup,
    MachOChainedFixup newFixup,
    _FixupTargetContext oldCtx,
    _FixupTargetContext newCtx,
    Map<String, _SectionByteAlignment> alignments,
  ) {
    if (oldFixup.isBind != newFixup.isBind) return false;
    if (oldFixup.isBind) {
      return oldFixup.symbolName == newFixup.symbolName &&
          oldFixup.addend == newFixup.addend &&
          oldFixup.isWeakImport == newFixup.isWeakImport &&
          oldCtx.resolveLib(oldFixup.libOrdinal) ==
              newCtx.resolveLib(newFixup.libOrdinal);
    }
    final oldTarget = oldFixup.target!;
    final newTarget = newFixup.target!;
    if ((oldTarget >>> 56) != (newTarget >>> 56)) return false;
    const low56Mask = (1 << 56) - 1;
    final oldRes = oldCtx.resolveAddress(oldTarget & low56Mask);
    final newRes = newCtx.resolveAddress(newTarget & low56Mask);
    if (oldRes.kind != newRes.kind) return false;
    if (oldRes.name != newRes.name) {
      if (oldRes.kind == _RebaseTargetKind.cstring) {
        final oldKind = _classifyBuildTimestamp(oldRes.name);
        if (oldKind != null &&
            oldKind == _classifyBuildTimestamp(newRes.name)) {
          return oldRes.offset == newRes.offset;
        }
      }
      return false;
    }
    if (oldRes.kind == _RebaseTargetKind.sectionOffset) {
      final alignment = alignments[oldRes.name];
      if (alignment != null) {
        final mappedNew = alignment.mapOldToNew(oldRes.offset);
        if (mappedNew != null) return mappedNew == newRes.offset;
        return oldRes.offset == newRes.offset &&
            !alignment.isNewOffsetMapped(newRes.offset);
      }
    }
    return oldRes.offset == newRes.offset;
  }

  Set<String> _compareSymbols({
    required MachOSlice oldSlice,
    required MachOSlice newSlice,
    required List<MachODifference> differences,
  }) {
    final oldMap = _collectSemanticSymbols(oldSlice);
    final newMap = _collectSemanticSymbols(newSlice);

    final oldNames = oldMap.keys.toSet();
    final newNames = newMap.keys.toSet();
    final reported = <String>{};

    for (final added in newNames.difference(oldNames)) {
      final sym = newMap[added]!;
      if (_isUnusedChkstkDarwin(sym, oldSlice, newSlice)) {
        differences.add(
          const MachODifference(
            kind: MachODifferenceKind.chkstkDarwinChanged,
            description: 'Unused ___chkstk_darwin undefined symbol entry added',
          ),
        );
      } else {
        reported.add(added);
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.symbolAdded,
            description: 'Symbol added: $added',
          ),
        );
      }
    }

    for (final removed in oldNames.difference(newNames)) {
      final sym = oldMap[removed]!;
      if (_isUnusedChkstkDarwin(sym, oldSlice, newSlice)) {
        differences.add(
          const MachODifference(
            kind: MachODifferenceKind.chkstkDarwinChanged,
            description:
                'Unused ___chkstk_darwin undefined symbol entry removed',
          ),
        );
      } else {
        reported.add(removed);
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.symbolRemoved,
            description: 'Symbol removed: $removed',
          ),
        );
      }
    }

    for (final name in oldNames.intersection(newNames)) {
      final oldSym = oldMap[name]!;
      final newSym = newMap[name]!;
      final oldDesc = oldSym.describe();
      final newDesc = newSym.describe();
      if (oldDesc != newDesc) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.symbolBindingChanged,
            description: 'Symbol binding changed: $name ($oldDesc -> $newDesc)',
          ),
        );
      }
    }

    return reported;
  }

  bool _isUnusedChkstkDarwin(
    _SemanticSymbol sym,
    MachOSlice oldSlice,
    MachOSlice newSlice,
  ) {
    return sym.name == '___chkstk_darwin' &&
        sym.isUndefined &&
        !sym.isExported &&
        !oldSlice.callsSymbol('___chkstk_darwin') &&
        !newSlice.callsSymbol('___chkstk_darwin');
  }

  Map<String, _SemanticSymbol> _collectSemanticSymbols(MachOSlice slice) {
    final result = <String, _SemanticSymbol>{};

    for (final sym in slice.symbols) {
      if (sym.isDebugStab || sym.name.isEmpty || sym.name.startsWith('ltmp')) {
        continue;
      }
      result[sym.name] = _SemanticSymbol(
        name: sym.name,
        isUndefined: sym.isUndefined,
        isExternal: sym.isExternal,
        isPrivateExternal: sym.isPrivateExternal,
        isWeakDef: sym.isWeakDef,
        sectionName: sym.sectionName,
        isExported: false,
        exportFlags: 0,
        reexportOrdinal: null,
        importedName: null,
      );
    }

    for (final exp in slice.exportedSymbols) {
      if (exp.name.isEmpty) continue;
      final existing = result[exp.name];
      if (existing != null) {
        result[exp.name] = existing.withExport(
          exportFlags: exp.flags,
          reexportOrdinal: exp.reexportOrdinal,
          importedName: exp.importedName,
        );
      } else {
        result[exp.name] = _SemanticSymbol(
          name: exp.name,
          isUndefined: false,
          isExternal: true,
          isPrivateExternal: false,
          isWeakDef: (exp.flags & 0x04) != 0,
          sectionName: exp.isReexport ? null : '__TEXT,__text',
          isExported: true,
          exportFlags: exp.flags,
          reexportOrdinal: exp.reexportOrdinal,
          importedName: exp.importedName,
        );
      }
    }

    return result;
  }

  void _compareFunctions({
    required MachOSlice oldSlice,
    required MachOSlice newSlice,
    required MachOSlice? oldDsymSlice,
    required MachOSlice? newDsymSlice,
    required Set<String> reportedSymbols,
    required Map<String, _SectionByteAlignment> sectionAlignments,
    required List<MachODifference> differences,
  }) {
    final oldFuncs = {
      for (final f in oldSlice.resolveFunctions(dsymSlice: oldDsymSlice))
        f.name: f,
    };
    final newFuncs = {
      for (final f in newSlice.resolveFunctions(dsymSlice: newDsymSlice))
        f.name: f,
    };

    final oldNames = oldFuncs.keys.toSet();
    final newNames = newFuncs.keys.toSet();

    for (final added in newNames.difference(oldNames)) {
      if (!reportedSymbols.contains(added)) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.functionCodeChanged,
            description: 'Function added in __TEXT,__text: $added',
            codeDiff: const MachOCodeDiff(
              sizeChange: 'function body added',
            ),
          ),
        );
      }
    }

    for (final removed in oldNames.difference(newNames)) {
      if (!reportedSymbols.contains(removed)) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.functionCodeChanged,
            description: 'Function removed from __TEXT,__text: $removed',
            codeDiff: const MachOCodeDiff(
              sizeChange: 'function body removed',
            ),
          ),
        );
      }
    }

    for (final name in oldNames.intersection(newNames)) {
      final codeDiff = _diffFunctionBodies(
        oldFuncs[name]!,
        newFuncs[name]!,
        sectionAlignments: sectionAlignments,
      );
      if (codeDiff != null) {
        differences.add(
          MachODifference(
            kind: MachODifferenceKind.functionCodeChanged,
            description: 'Function code changed in $name',
            codeDiff: codeDiff,
          ),
        );
      }
    }
  }

  static MachOCodeDiff? _diffFunctionBodies(
    MachOFunction oldFunc,
    MachOFunction newFunc, {
    required Map<String, _SectionByteAlignment> sectionAlignments,
  }) {
    final sizeChange = oldFunc.size != newFunc.size
        ? 'size ${oldFunc.size} -> ${newFunc.size} bytes'
        : null;

    final oldCount = oldFunc.instructionCount;
    final newCount = newFunc.instructionCount;
    final shortest = oldCount < newCount ? oldCount : newCount;

    var head = 0;
    while (head < shortest &&
        _tokensEqual(
          oldFunc.tokensAt(head),
          newFunc.tokensAt(head),
          sectionAlignments,
        )) {
      head++;
    }

    var tail = 0;
    while (tail < shortest - head &&
        _tokensEqual(
          oldFunc.tokensAt(oldCount - 1 - tail),
          newFunc.tokensAt(newCount - 1 - tail),
          sectionAlignments,
        )) {
      tail++;
    }

    final oldRegion = [
      for (var i = head; i < oldCount - tail; i++) oldFunc.instructionAt(i),
    ];
    final newRegion = [
      for (var i = head; i < newCount - tail; i++) newFunc.instructionAt(i),
    ];

    if (oldRegion.isEmpty && newRegion.isEmpty && sizeChange == null) {
      return null;
    }

    return MachOCodeDiff(
      oldRegion: oldRegion,
      newRegion: newRegion,
      sizeChange: sizeChange,
    );
  }

  static bool _tokensEqual(
    String oldTokens,
    String newTokens,
    Map<String, _SectionByteAlignment> sectionAlignments,
  ) {
    if (sectionAlignments.isNotEmpty) {
      final oldRef = MachOCanonicalInstruction.parseSectionOffset(oldTokens);
      if (oldRef != null && !oldRef.prefix.startsWith('adrp,')) {
        final alignment = sectionAlignments[oldRef.sectionName];
        if (alignment != null) {
          final newRef = MachOCanonicalInstruction.parseSectionOffset(
            newTokens,
          );
          if (newRef == null || oldRef.prefix != newRef.prefix) return false;
          final mappedNew = alignment.mapOldToNew(oldRef.offset);
          if (mappedNew != null) return mappedNew == newRef.offset;
          return oldRef.offset == newRef.offset &&
              !alignment.isNewOffsetMapped(newRef.offset);
        }
      }
    }
    if (oldTokens == newTokens) return true;
    return _differsOnlyByBuildTimestamp(oldTokens, newTokens);
  }

  static final RegExp _buildDatePattern = RegExp(
    '^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) '
    r'( [1-9]|[12][0-9]|3[01]) [0-9]{4}$',
  );

  static final RegExp _buildTimePattern = RegExp(
    r'^([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$',
  );

  static const Map<String, int> _daysInMonth = {
    'Jan': 31,
    'Feb': 29,
    'Mar': 31,
    'Apr': 30,
    'May': 31,
    'Jun': 30,
    'Jul': 31,
    'Aug': 31,
    'Sep': 30,
    'Oct': 31,
    'Nov': 30,
    'Dec': 31,
  };

  static _BuildTimestampKind? _classifyBuildTimestamp(String literal) {
    if (literal.length == 11) {
      final match = _buildDatePattern.firstMatch(literal);
      if (match == null) return null;
      final month = match.group(1)!;
      final day = int.parse(match.group(2)!.trimLeft());
      return day <= _daysInMonth[month]! ? _BuildTimestampKind.date : null;
    }
    if (literal.length == 8 && _buildTimePattern.hasMatch(literal)) {
      return _BuildTimestampKind.time;
    }
    return null;
  }

  static bool _differsOnlyByBuildTimestamp(String oldTokens, String newTokens) {
    final oldIdx = oldTokens.indexOf(',S:');
    if (oldIdx < 0 || !oldTokens.endsWith(',')) return false;
    final newIdx = newTokens.indexOf(',S:');
    if (newIdx != oldIdx || !newTokens.endsWith(',')) return false;
    if (oldTokens.substring(0, oldIdx) != newTokens.substring(0, newIdx)) {
      return false;
    }
    final oldLiteral = oldTokens.substring(oldIdx + 3, oldTokens.length - 1);
    final newLiteral = newTokens.substring(newIdx + 3, newTokens.length - 1);
    final oldKind = _classifyBuildTimestamp(oldLiteral);
    return oldKind != null && oldKind == _classifyBuildTimestamp(newLiteral);
  }

  static bool _cstringListsEqualIgnoringTimestamps(
    List<String> a,
    List<String> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] == b[i]) continue;
      final aKind = _classifyBuildTimestamp(a[i]);
      if (aKind == null || aKind != _classifyBuildTimestamp(b[i])) {
        return false;
      }
    }
    return true;
  }

  static String _archKey(int cpuType, int cpuSubtype) {
    final archName = switch (cpuType) {
      MachOCpuType.arm64 => 'arm64',
      MachOCpuType.x86_64 => 'x86_64',
      _ => 'cpu_0x${cpuType.toRadixString(16)}',
    };
    return '$archName(0x${cpuSubtype.toRadixString(16)})';
  }

  static String _formatUuid(Uint8List? uuid) {
    if (uuid == null || uuid.length != 16) return '<none>';
    String hex(int start, int end) => [
      for (var i = start; i < end; i++)
        uuid[i].toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-'
        '${hex(8, 10)}-${hex(10, 16)}';
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _nullableBytesEqual(Uint8List? a, Uint8List? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    return _bytesEqual(a, b);
  }

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

@immutable
class _SemanticSymbol {
  const _SemanticSymbol({
    required this.name,
    required this.isUndefined,
    required this.isExternal,
    required this.isPrivateExternal,
    required this.isWeakDef,
    required this.sectionName,
    required this.isExported,
    required this.exportFlags,
    required this.reexportOrdinal,
    required this.importedName,
  });

  final String name;
  final bool isUndefined;
  final bool isExternal;
  final bool isPrivateExternal;
  final bool isWeakDef;
  final String? sectionName;
  final bool isExported;
  final int exportFlags;
  final int? reexportOrdinal;
  final String? importedName;

  _SemanticSymbol withExport({
    required int exportFlags,
    required int? reexportOrdinal,
    required String? importedName,
  }) {
    return _SemanticSymbol(
      name: name,
      isUndefined: isUndefined,
      isExternal: isExternal,
      isPrivateExternal: isPrivateExternal,
      isWeakDef: isWeakDef,
      sectionName: sectionName,
      isExported: true,
      exportFlags: exportFlags,
      reexportOrdinal: reexportOrdinal,
      importedName: importedName,
    );
  }

  String describe() {
    final parts = <String>[
      if (isUndefined) 'undef' else 'def(${sectionName ?? "abs"})',
      if (isExternal) 'ext' else 'local',
      if (isPrivateExternal) 'pext',
      if (isWeakDef) 'weak',
      if (isExported) 'export(0x${exportFlags.toRadixString(16)})',
      if (reexportOrdinal != null) 'reexport($reexportOrdinal:$importedName)',
    ];
    return parts.join(',');
  }
}

enum _BuildTimestampKind { date, time }

enum _RebaseTargetKind { cstring, got, symbol, sectionOffset, raw }

typedef _ResolvedRebaseTarget = ({
  _RebaseTargetKind kind,
  String name,
  int offset,
});

class _FixupTargetContext {
  _FixupTargetContext(MachOSlice slice, {MachOSlice? dsymSlice})
    : _slice = slice,
      _cstringByAddr = _buildCstringMap(slice),
      _symbolByAddr = _buildSymbolMap(slice, dsymSlice: dsymSlice);

  final MachOSlice _slice;
  final Map<int, String> _cstringByAddr;
  final Map<int, String> _symbolByAddr;

  String resolveLib(int libOrdinal) =>
      libOrdinal >= 1 && libOrdinal <= _slice.dylibs.length
      ? _slice.dylibs[libOrdinal - 1].name
      : '#$libOrdinal';

  _ResolvedRebaseTarget resolveAddress(int addr) {
    final cstring = _cstringByAddr[addr];
    if (cstring != null) {
      return (kind: _RebaseTargetKind.cstring, name: cstring, offset: 0);
    }
    final gotName = _slice.gotSymbolNames[addr];
    if (gotName != null) {
      return (kind: _RebaseTargetKind.got, name: gotName, offset: 0);
    }
    final symName = _slice.stubTargetNames[addr] ?? _symbolByAddr[addr];
    if (symName != null) {
      return (kind: _RebaseTargetKind.symbol, name: symName, offset: 0);
    }
    for (final s in _slice.sections) {
      if (addr >= s.addr && addr < s.addr + s.size) {
        return (
          kind: _RebaseTargetKind.sectionOffset,
          name: s.fullName,
          offset: addr - s.addr,
        );
      }
    }
    return (kind: _RebaseTargetKind.raw, name: '', offset: addr);
  }

  static Map<int, String> _buildCstringMap(MachOSlice slice) {
    final result = <int, String>{};
    for (final s in slice.sections) {
      if (s.segname != '__TEXT' || s.sectname != '__cstring') continue;
      var start = 0;
      for (var i = 0; i < s.bytes.length; i++) {
        if (s.bytes[i] != 0) continue;
        result[s.addr + start] = utf8.decode(
          s.bytes.sublist(start, i),
          allowMalformed: true,
        );
        start = i + 1;
      }
    }
    return result;
  }

  static Map<int, String> _buildSymbolMap(
    MachOSlice slice, {
    MachOSlice? dsymSlice,
  }) {
    final result = <int, String>{};
    var textSegVmaddr = 0;
    for (final seg in slice.segments) {
      if (seg.name == '__TEXT') {
        textSegVmaddr = seg.vmaddr;
        break;
      }
    }
    void addSymbols(List<MachOSymbol> symbols) {
      for (final externalPass in const [false, true]) {
        for (final sym in symbols) {
          if (sym.isDefinedInSection &&
              sym.isExternal == externalPass &&
              sym.name.isNotEmpty &&
              !sym.name.startsWith('ltmp')) {
            result[sym.nValue] = sym.name;
          }
        }
      }
    }

    addSymbols(slice.symbols);
    for (final exp in slice.exportedSymbols) {
      if (!exp.isReexport && !exp.isAbsolute && exp.name.isNotEmpty) {
        result[textSegVmaddr + exp.offset] = exp.name;
      }
    }
    if (dsymSlice != null) addSymbols(dsymSlice.symbols);
    return result;
  }
}

typedef _AlignedRun = ({int oldStart, int newStart, int length});

class _SectionByteAlignment {
  _SectionByteAlignment._({
    required List<_AlignedRun> runsByOld,
    required List<_AlignedRun> runsByNew,
    required this.isCompleteMatch,
  }) : _runsByOld = runsByOld,
       _runsByNew = runsByNew;

  factory _SectionByteAlignment.align(
    Uint8List oldBytes,
    Uint8List newBytes, {
    Uint8List? oldSlotPos,
    Uint8List? newSlotPos,
  }) {
    final hasMask = oldSlotPos != null && newSlotPos != null;
    final directEqual = hasMask
        ? _maskedEqual(oldBytes, newBytes, oldSlotPos, newSlotPos)
        : MachODiffer._bytesEqual(oldBytes, newBytes);
    if (directEqual) {
      final runs = oldBytes.isEmpty
          ? const <_AlignedRun>[]
          : [(oldStart: 0, newStart: 0, length: oldBytes.length)];
      return _SectionByteAlignment._(
        runsByOld: runs,
        runsByNew: runs,
        isCompleteMatch: true,
      );
    }
    if (oldBytes.length < _minBlockSize || newBytes.length < _minBlockSize) {
      return _SectionByteAlignment._(
        runsByOld: const [],
        runsByNew: const [],
        isCompleteMatch: false,
      );
    }

    final runs = _alignRuns(oldBytes, newBytes, oldSlotPos, newSlotPos);
    final matched = runs.fold(0, (sum, r) => sum + r.length);
    final runsByNew = List<_AlignedRun>.of(runs)
      ..sort((a, b) => a.newStart.compareTo(b.newStart));
    return _SectionByteAlignment._(
      runsByOld: runs,
      runsByNew: runsByNew,
      isCompleteMatch: matched == oldBytes.length && matched == newBytes.length,
    );
  }

  static const int _minBlockSize = 4;

  final List<_AlignedRun> _runsByOld;
  final List<_AlignedRun> _runsByNew;
  final bool isCompleteMatch;

  static int _windowKey(Uint8List bytes, Uint8List slotPos, int p) {
    var key = 0;
    for (var k = 0; k < 4; k++) {
      final s = slotPos[p + k];
      key |= (s != 0 ? (0x100 | s) : bytes[p + k]) << (k * 9);
    }
    return key;
  }

  static bool _maskedEqual(
    Uint8List oldBytes,
    Uint8List newBytes,
    Uint8List oldMask,
    Uint8List newMask,
  ) {
    if (oldBytes.length != newBytes.length) return false;
    for (var i = 0; i < oldBytes.length; i++) {
      final os = oldMask[i];
      if (os != newMask[i] || (os == 0 && oldBytes[i] != newBytes[i])) {
        return false;
      }
    }
    return true;
  }

  static List<_AlignedRun> _alignRuns(
    Uint8List oldBytes,
    Uint8List newBytes,
    Uint8List? oldMask,
    Uint8List? newMask,
  ) {
    final oldLen = oldBytes.length;
    final newLen = newBytes.length;
    final oldData = ByteData.sublistView(oldBytes);
    final newData = ByteData.sublistView(newBytes);
    bool matchAt(int i, int j) {
      if (oldMask != null) {
        final os = oldMask[i];
        if (os != newMask![j]) return false;
        if (os != 0) return true;
      }
      return oldBytes[i] == newBytes[j];
    }

    final index = <int, List<int>>{};
    for (var j = 0; j <= newLen - _minBlockSize; j++) {
      final key = newMask == null
          ? newData.getUint32(j, Endian.little)
          : _windowKey(newBytes, newMask, j);
      index.putIfAbsent(key, () => <int>[]).add(j);
    }

    final runs = <_AlignedRun>[];
    final usedNew = Uint8List(newLen);
    var i = 0;
    while (i <= oldLen - _minBlockSize) {
      final key = oldMask == null
          ? oldData.getUint32(i, Endian.little)
          : _windowKey(oldBytes, oldMask, i);
      final candidates = index[key];
      if (candidates == null || candidates.isEmpty) {
        i++;
        continue;
      }

      final pos = _lowerBound(candidates, i);
      var left = pos - 1;
      var right = pos;
      var bestJ = -1;
      var bestLen = 0;
      var skippedUsed = 0;
      while (left >= 0 || right < candidates.length) {
        final useRight =
            left < 0 ||
            (right < candidates.length &&
                (candidates[right] - i) < (i - candidates[left]));
        final j = useRight ? candidates[right++] : candidates[left--];
        if (usedNew[j] != 0) {
          skippedUsed++;
          continue;
        }
        // Candidates are visited in non-decreasing distance from i, so once a
        // match exists a later candidate can only win by strictly beating it.
        if (bestLen >= _minBlockSize) {
          if (i + bestLen >= oldLen) break;
          if (j + bestLen >= newLen) {
            if (useRight) right = candidates.length;
            continue;
          }
          if (usedNew[j + bestLen] != 0 || !matchAt(i + bestLen, j + bestLen)) {
            continue;
          }
        }
        var len = 0;
        while (i + len < oldLen &&
            j + len < newLen &&
            usedNew[j + len] == 0 &&
            matchAt(i + len, j + len)) {
          len++;
        }
        if (len >= _minBlockSize && len > bestLen) {
          bestJ = j;
          bestLen = len;
        }
      }
      if (skippedUsed > 0 && skippedUsed * 2 >= candidates.length) {
        candidates.removeWhere((j) => usedNew[j] != 0);
      }

      if (bestJ >= 0) {
        runs.add((oldStart: i, newStart: bestJ, length: bestLen));
        usedNew.fillRange(bestJ, bestJ + bestLen, 1);
        i += bestLen;
      } else {
        i++;
      }
    }
    return runs;
  }

  static int _lowerBound(List<int> sorted, int target) {
    var low = 0;
    var high = sorted.length;
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (sorted[mid] < target) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  int? mapOldToNew(int oldOffset) {
    final run = _findRun(_runsByOld, oldOffset, (r) => r.oldStart);
    return run == null ? null : run.newStart + (oldOffset - run.oldStart);
  }

  bool isNewOffsetMapped(int newOffset) =>
      _findRun(_runsByNew, newOffset, (r) => r.newStart) != null;

  static _AlignedRun? _findRun(
    List<_AlignedRun> runs,
    int offset,
    int Function(_AlignedRun) startOf,
  ) {
    var low = 0;
    var high = runs.length - 1;
    while (low <= high) {
      final mid = (low + high) >>> 1;
      final run = runs[mid];
      final start = startOf(run);
      if (offset < start) {
        high = mid - 1;
      } else if (offset >= start + run.length) {
        low = mid + 1;
      } else {
        return run;
      }
    }
    return null;
  }
}

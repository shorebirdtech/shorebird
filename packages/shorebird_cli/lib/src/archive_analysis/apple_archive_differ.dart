// cspell:words xcframeworks xcasset unsign codesign assetutil pubspec
// cspell:words xcassets actool bplist dsym dsyms propertylistserialization
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:macho/macho.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:shorebird_cli/src/archive_analysis/archive_differ.dart';
import 'package:shorebird_cli/src/archive_analysis/bundle_dependencies.dart';
import 'package:shorebird_cli/src/archive_analysis/file_set_diff.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/platform/apple/macho.dart';
import 'package:shorebird_cli/src/platform/apple/plist.dart';

/// A [FileSetDiff] that also carries semantic Mach-O diff results and embedded
/// framework version changes.
class AppleFileSetDiff extends FileSetDiff {
  /// Creates an [AppleFileSetDiff] with Mach-O diff results and framework
  /// version changes.
  const AppleFileSetDiff({
    required super.addedPaths,
    required super.removedPaths,
    required super.changedPaths,
    this.machODiffResults = const {},
    this.frameworkVersionChanges = const [],
  });

  /// Mach-O diff results for breaking changes, keyed by file path.
  final Map<String, MachODiffResult> machODiffResults;

  /// Embedded `.framework` bundles whose `Info.plist` versions differ between
  /// the two archives.
  final List<DependencyVersionChange> frameworkVersionChanges;

  /// Whether every native difference in [nativeDiff] is limited to Apple
  /// layout-noise kinds (`dataChanged`, `swiftDescriptorChanged`, or
  /// `functionCodeChanged` with `isDataOffsetOnly`) and no embedded framework
  /// versions changed.
  bool isLayoutNoiseOnly(FileSetDiff nativeDiff) {
    if (frameworkVersionChanges.isNotEmpty) return false;
    if (nativeDiff.addedPaths.isNotEmpty ||
        nativeDiff.removedPaths.isNotEmpty) {
      return false;
    }
    if (nativeDiff.changedPaths.isEmpty) return false;

    for (final path in nativeDiff.changedPaths) {
      final result = machODiffResults[path];
      if (result == null) return false;
      final breaking = result.breakingDifferences;
      if (breaking.isEmpty || !breaking.every(_isLayoutNoiseDifference)) {
        return false;
      }
    }
    return true;
  }

  static bool _isLayoutNoiseDifference(MachODifference difference) =>
      switch (difference.kind) {
        MachODifferenceKind.dataChanged ||
        MachODifferenceKind.swiftDescriptorChanged => true,
        MachODifferenceKind.functionCodeChanged =>
          difference.codeDiff?.isDataOffsetOnly ?? false,
        _ => false,
      };

  /// Returns a privacy-safe summary of the Mach-O differences in this diff, or
  /// `null` if no Mach-O diff results are present.
  ///
  /// Contains only integer counts per `MachODifferenceKind.name` and booleans;
  /// never symbol names, C strings, section names, file paths, or binary bytes.
  Map<String, dynamic>? nativeDiffSummary({
    required FileSetDiff nativeDiff,
    required bool warnedOnly,
  }) {
    if (machODiffResults.isEmpty) return null;
    final breakingCounts = <String, int>{};
    final safeCounts = <String, int>{};
    for (final result in machODiffResults.values) {
      for (final diff in result.breakingDifferences) {
        breakingCounts[diff.kind.name] =
            (breakingCounts[diff.kind.name] ?? 0) + 1;
      }
      for (final diff in result.safeDifferences) {
        safeCounts[diff.kind.name] = (safeCounts[diff.kind.name] ?? 0) + 1;
      }
    }
    return <String, dynamic>{
      'breaking_counts': breakingCounts,
      'safe_counts': safeCounts,
      'is_layout_noise_only': isLayoutNoiseOnly(nativeDiff),
      'warned_only': warnedOnly,
    };
  }
}

/// {@template apple_archive_differ}
/// Finds differences between two IPAs, zipped Xcframeworks, or zipped macOS
/// .apps. Note that, due to a quirk in how macOS .app zips are handled by
/// package:archive, they must *not* include the top-level .app directory (i.e.,
/// they should unzip to a Contents directory).
///
/// Asset changes will be in the `Assets.car` file (which is a combination of
/// the `.xcasset` catalogs in the Xcode project) and the `flutter_assets`
/// directory.
///
/// Native changes will appear in the Runner.app/Runner executable and non
///   Flutter.framework or App.framework files.
///
/// Dart changes will appear in the App.framework/App executable.
/// {@endtemplate}
class AppleArchiveDiffer extends ArchiveDiffer {
  /// {@macro apple_archive_differ}
  const AppleArchiveDiffer();

  String _hash(List<int> bytes) => sha256.convert(bytes).toString();

  static final _binaryFilePatterns = {
    RegExp(r'App.framework/App$'),
    RegExp(r'Flutter.framework/Flutter$'),
  };

  /// Framework names owned by Flutter/Shorebird rather than native plugins or
  /// SDKs.
  static const _flutterFrameworkNames = {
    'App',
    'Flutter',
    'ShorebirdFlutter',
  };

  /// The regex pattern for identifying app files within an xcarchive.
  static final RegExp xcFrameworkAppRegex = RegExp(
    r'^Products/Applications/[\w\-. ]+.app/[\w\- ]+$',
  );

  /// The regex pattern for identifying executable files within a macOS .app.
  static final RegExp macosAppRegex = RegExp(r'^Contents/MacOS/.+$');

  /// The regex pattern for identifying embedded `.framework` binary files:
  /// matches both flat iOS/tvOS frameworks (`Frameworks/<Name>.framework/<Name>`)
  /// and versioned macOS frameworks
  /// (`Frameworks/<Name>.framework/Versions/<Ver>/<Name>`).
  static final RegExp embeddedFrameworkBinaryRegex = RegExp(
    r'(?:^|/)Frameworks/([\w\-. ]+)\.framework/(?:Versions/[^/]+/)?([\w\-. ]+)$',
  );

  /// The regex pattern for identifying embedded `.framework` `Info.plist`
  /// files: matches both flat (`Frameworks/<Name>.framework/Info.plist`) and
  /// versioned macOS
  /// (`Frameworks/<Name>.framework/Versions/<Ver>/Resources/Info.plist` or
  /// `Frameworks/<Name>.framework/Resources/Info.plist`) layouts.
  static final RegExp embeddedFrameworkPlistRegex = RegExp(
    r'(?:^|/)Frameworks/([\w\-. ]+)\.framework/'
    r'(?:Versions/[^/]+/)?(?:Resources/)?Info\.plist$',
  );

  /// The regex pattern for identifying companion `.dSYM` DWARF Mach-O files.
  static final RegExp _dsymDwarfRegex = RegExp(
    r'(?:^|/)dSYMs/[\w\-. ]+\.dSYM/Contents/Resources/DWARF/([\w\-. ]+)$',
  );

  static bool _isInFlutterAssets(String filePath) =>
      p.split(filePath).contains('flutter_assets');

  /// Whether [filePath] is a non-Flutter embedded `.framework` binary.
  static bool isEmbeddedFrameworkBinaryPath(String filePath) {
    if (_isInFlutterAssets(filePath)) return false;
    final match = embeddedFrameworkBinaryRegex.firstMatch(filePath);
    if (match == null) return false;
    final frameworkName = match.group(1)!;
    final binaryName = match.group(2)!;
    return frameworkName == binaryName &&
        !_flutterFrameworkNames.contains(frameworkName);
  }

  static bool _isMachOBinaryPath(String filePath) =>
      !_isInFlutterAssets(filePath) &&
      (xcFrameworkAppRegex.hasMatch(filePath) ||
          macosAppRegex.hasMatch(filePath) ||
          isEmbeddedFrameworkBinaryPath(filePath));

  /// Returns the non-Flutter framework name if [filePath] is an embedded
  /// framework `Info.plist`, or `null` otherwise.
  static String? embeddedFrameworkNameForPlistPath(String filePath) {
    if (_isInFlutterAssets(filePath)) return null;
    final match = embeddedFrameworkPlistRegex.firstMatch(filePath);
    if (match == null) return null;
    final frameworkName = match.group(1)!;
    if (_flutterFrameworkNames.contains(frameworkName)) return null;
    return frameworkName;
  }

  /// Files that have been added, removed, or that have changed between the
  /// archives at the two provided paths. This method will also unsign mach-o
  /// binaries in the archives before computing the diff, and semantically diff
  /// native Mach-O binaries via [MachODiffer].
  @override
  Future<AppleFileSetDiff> changedFiles(
    String oldArchivePath,
    String newArchivePath,
  ) async {
    var oldPathHashes = await fileHashes(File(oldArchivePath));
    var newPathHashes = await fileHashes(File(newArchivePath));

    oldPathHashes = await _updateHashes(
      archivePath: oldArchivePath,
      pathHashes: oldPathHashes,
    );
    newPathHashes = await _updateHashes(
      archivePath: newArchivePath,
      pathHashes: newPathHashes,
    );

    final fileSetDiff = FileSetDiff.fromPathHashes(
      oldPathHashes: oldPathHashes,
      newPathHashes: newPathHashes,
    );

    final candidateMachOPaths = fileSetDiff.changedPaths
        .where(_isMachOBinaryPath)
        .toList();

    final oldPlistPaths = oldPathHashes.keys
        .where((p) => embeddedFrameworkNameForPlistPath(p) != null)
        .toList();
    final newPlistPaths = newPathHashes.keys
        .where((p) => embeddedFrameworkNameForPlistPath(p) != null)
        .toList();
    final allPlistPaths = {...oldPlistPaths, ...newPlistPaths};

    final changedPlistPaths = allPlistPaths
        .where((p) => oldPathHashes[p] != newPathHashes[p])
        .toSet();

    if (candidateMachOPaths.isEmpty && changedPlistPaths.isEmpty) {
      return AppleFileSetDiff(
        addedPaths: fileSetDiff.addedPaths,
        removedPaths: fileSetDiff.removedPaths,
        changedPaths: fileSetDiff.changedPaths,
      );
    }

    final oldDsymPaths = oldPathHashes.keys.where(
      (path) => !isFlutterAssetFilePath(path) && _dsymDwarfRegex.hasMatch(path),
    );
    final newDsymPaths = newPathHashes.keys.where(
      (path) => !isFlutterAssetFilePath(path) && _dsymDwarfRegex.hasMatch(path),
    );

    final oldExtracted = _extractFiles(oldArchivePath, {
      ...candidateMachOPaths,
      ...oldDsymPaths,
      ...allPlistPaths,
    });
    final newExtracted = _extractFiles(newArchivePath, {
      ...candidateMachOPaths,
      ...newDsymPaths,
      ...allPlistPaths,
    });

    final oldDsymByBinary = <String, Uint8List>{
      for (final path in oldDsymPaths)
        _dsymDwarfRegex.firstMatch(path)!.group(1)!: ?oldExtracted[path],
    };
    final newDsymByBinary = <String, Uint8List>{
      for (final path in newDsymPaths)
        _dsymDwarfRegex.firstMatch(path)!.group(1)!: ?newExtracted[path],
    };

    const differ = MachODiffer();
    final safePaths = <String>{};
    final machODiffResults = <String, MachODiffResult>{};

    for (final path in candidateMachOPaths) {
      final oldBytes = oldExtracted[path];
      final newBytes = newExtracted[path];
      if (oldBytes == null || newBytes == null) continue;

      final binaryName = p.basename(path);
      final result = differ.diffBytes(
        oldBytes,
        newBytes,
        oldDsymBytes: oldDsymByBinary[binaryName],
        newDsymBytes: newDsymByBinary[binaryName],
      );

      if (result.isSafe) {
        safePaths.add(path);
      } else {
        machODiffResults[path] = result;
      }
    }

    final frameworkVersionChanges = _diffFrameworkVersions(
      oldExtracted: oldExtracted,
      newExtracted: newExtracted,
      oldPlistPaths: oldPlistPaths,
      newPlistPaths: newPlistPaths,
    );

    final changedVersionNames = frameworkVersionChanges
        .map((c) => c.name)
        .toSet();
    for (final path in changedPlistPaths) {
      final name = embeddedFrameworkNameForPlistPath(path);
      if (name != null && !changedVersionNames.contains('$name.framework')) {
        safePaths.add(path);
      }
    }

    final changedPaths = fileSetDiff.changedPaths.difference(safePaths);

    return AppleFileSetDiff(
      addedPaths: fileSetDiff.addedPaths,
      removedPaths: fileSetDiff.removedPaths,
      changedPaths: changedPaths,
      machODiffResults: machODiffResults,
      frameworkVersionChanges: frameworkVersionChanges,
    );
  }

  List<DependencyVersionChange> _diffFrameworkVersions({
    required Map<String, Uint8List> oldExtracted,
    required Map<String, Uint8List> newExtracted,
    required Iterable<String> oldPlistPaths,
    required Iterable<String> newPlistPaths,
  }) {
    final oldVersions = _parseFrameworkVersions(oldExtracted, oldPlistPaths);
    final newVersions = _parseFrameworkVersions(newExtracted, newPlistPaths);
    return diffDependencyVersions(oldVersions, newVersions);
  }

  Map<String, String> _parseFrameworkVersions(
    Map<String, Uint8List> extracted,
    Iterable<String> plistPaths,
  ) {
    final versions = <String, String>{};
    for (final path in plistPaths) {
      final frameworkName = embeddedFrameworkNameForPlistPath(path);
      final bytes = extracted[path];
      if (frameworkName == null || bytes == null) continue;
      final version = _readPlistVersion(bytes);
      if (version != null) {
        versions['$frameworkName.framework'] = version;
      }
    }
    return versions;
  }

  static String? _readPlistVersion(Uint8List bytes) {
    try {
      final isBinary =
          bytes.length >= 6 &&
          bytes[0] == 0x62 && // 'b'
          bytes[1] == 0x70 && // 'p'
          bytes[2] == 0x6c && // 'l'
          bytes[3] == 0x69 && // 'i'
          bytes[4] == 0x73 && // 's'
          bytes[5] == 0x74; // 't'
      final properties =
          (isBinary
                  ? PropertyListSerialization.propertyListWithData(
                      ByteData.sublistView(bytes),
                    )
                  : PropertyListSerialization.propertyListWithString(
                      utf8.decode(bytes),
                    ))
              as Map<String, Object>;
      final shortVersion = properties[Plist.releaseVersionKey] as String?;
      final buildNumber = properties[Plist.buildNumberKey] as String?;
      if (shortVersion == null && buildNumber == null) return null;
      if (shortVersion == null) return buildNumber;
      if (buildNumber == null || buildNumber == shortVersion) {
        return shortVersion;
      }
      return '$shortVersion+$buildNumber';
      // Malformed Info.plist files are ignored when computing version labels.
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      return null;
    }
  }

  Map<String, Uint8List> _extractFiles(
    String archivePath,
    Set<String> paths,
  ) {
    if (paths.isEmpty) return const {};
    final result = <String, Uint8List>{};
    final input = InputFileStream(archivePath);
    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      for (final file in archive.files) {
        if (file.isFile && paths.contains(file.name)) {
          result[file.name] = Uint8List.fromList(file.content);
        }
      }
    } finally {
      input.closeSync();
    }
    return result;
  }

  /// Replaces crc32s from zip file headers where needed. This currently
  /// includes:
  ///   - Signed files (those with a .app extension or embedded frameworks)
  ///   - Compiled asset catalogs (those with a .car extension)
  Future<PathHashes> _updateHashes({
    required String archivePath,
    required PathHashes pathHashes,
  }) async {
    // Resolved here because the isolate below does not inherit IOOverrides.
    final tempRoot = Directory.systemTemp.path;
    return Isolate.run(
      () => _withArchive(archivePath, (archive) async {
        for (final file in _filesToUnsign(archive)) {
          pathHashes[file.name] = await _unsignedFileHash(file, tempRoot);
        }

        for (final file in _carFiles(archive)) {
          pathHashes[file.name] = await _sanitizedCarFileHash(file, tempRoot);
        }

        return pathHashes;
      }),
    );
  }

  /// Decodes the zip at [archivePath], runs [body] on it, and closes the
  /// underlying file afterwards.
  ///
  /// [ArchiveFile] contents are read lazily from the open file, so all work
  /// that reads file contents must happen inside [body].
  static Future<T> _withArchive<T>(
    String archivePath,
    Future<T> Function(Archive archive) body,
  ) async {
    final input = InputFileStream(archivePath);
    try {
      return await body(ZipDecoder().decodeStream(input, verify: true));
    } finally {
      await input.close();
    }
  }

  List<ArchiveFile> _filesToUnsign(Archive archive) {
    return archive.files
        .where((file) => file.isFile)
        .where((file) => !isFlutterAssetFilePath(file.name))
        .where(
          (file) =>
              _binaryFilePatterns.any(
                (pattern) => pattern.hasMatch(file.name),
              ) ||
              xcFrameworkAppRegex.hasMatch(file.name) ||
              macosAppRegex.hasMatch(file.name) ||
              isEmbeddedFrameworkBinaryPath(file.name),
        )
        .toList();
  }

  List<ArchiveFile> _carFiles(Archive archive) {
    return archive.files
        .where((file) => file.isFile && p.basename(file.name) == 'Assets.car')
        .toList();
  }

  /// Deletes [dir], ignoring failure. Used in place of
  /// `deleteTemporarySync` inside `Isolate.run`, where scoped deps such as
  /// `logger` are unavailable, so logging a failed delete would throw.
  static void _deleteInIsolate(Directory dir) {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  }

  Future<String> _unsignedFileHash(ArchiveFile file, String tempRoot) async {
    final tempDir = Directory(tempRoot).createTempSync();
    try {
      return await _hashUnsignedCopy(file, p.join(tempDir.path, file.name));
    } finally {
      _deleteInIsolate(tempDir);
    }
  }

  Future<String> _hashUnsignedCopy(ArchiveFile file, String outPath) async {
    final outputStream = OutputFileStream(outPath);
    file.writeContent(outputStream);
    await outputStream.close();

    if (Platform.isMacOS) {
      // coverage:ignore-start
      Process.runSync('codesign', ['--remove-signature', outPath]);
      // coverage:ignore-end
    }

    final outFile = File(outPath);
    final Uint8List bytes;
    if (outFile.lengthSync() >= 32 && MachO.isMachOFile(outFile)) {
      bytes = MachO.bytesWithZeroedUUID(outFile);
    } else {
      bytes = outFile.readAsBytesSync();
    }

    return _hash(bytes);
  }

  /// Writes a .car file and a json description of it into [outDir] and
  /// returns the json [File].
  ///
  /// Equivalent of running `xcrun assetutil --info /path/to/Assets.car > outfile.json`.
  Future<File> _carJsonFile(ArchiveFile file, Directory outDir) async {
    final outPath = p.join(outDir.path, file.name);
    final outputStream = OutputFileStream(outPath);
    file.writeContent(outputStream);
    await outputStream.close();

    final assetInfoPath = '$outPath.json';

    if (Platform.isMacOS) {
      Process.runSync('assetutil', ['--info', outPath, '-o', assetInfoPath]);
    }

    return File(assetInfoPath);
  }

  /// Uses assetutil to write a json description of a .car file to disk and
  /// hashes the contents of that file, less the values that vary
  /// build-to-build for reasons unrelated to asset content.
  Future<String> _sanitizedCarFileHash(
    ArchiveFile file,
    String tempRoot,
  ) async {
    final tempDir = Directory(tempRoot).createTempSync();
    try {
      final jsonFile = await _carJsonFile(file, tempDir);
      return _hash(sanitizeCarJson(jsonFile.readAsStringSync()).codeUnits);
    } finally {
      _deleteInIsolate(tempDir);
    }
  }

  /// Keys in the `assetutil --info` header block that describe the toolchain
  /// that compiled the asset catalog rather than its contents. Xcode 26.3
  /// bumped `CoreUIVersion` from 972 to 973, for example, which changes every
  /// one of these strings without changing a single asset.
  ///
  /// `PlatformVersion` and `SchemaVersion` are deliberately not here. They
  /// describe the catalog a developer asked for, not the tool that built it,
  /// so a change in either is worth reporting.
  static const _toolchainVersionKeys = {
    'AssetStorageVersion',
    'Authoring Tool',
    'CoreUIVersion',
    'DumpToolVersion',
    'MainVersion',
  };

  static final _uuidRegex = RegExp(
    '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-'
    '[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}',
  );

  /// The per-build UUID suffix `actool` appends to the rendition file names it
  /// generates for iOS 18+ layered icon (`.icon`) bundles
  /// (`_<uuid>-<pid>-<counter>`) and Xcode 16+ appearance renditions
  /// (`_UIAppearance<Variant>_<uuid>` / `_ISAppearance<Variant>_<uuid>`).
  /// Every part of the generated suffix is regenerated per build.
  static final _generatedRenditionSuffixRegex = RegExp(
    '_(?:(?:UIAppearance|ISAppearance)[A-Za-z]+_)?'
    '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-'
    '[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'
    r'(?:-\d+-[0-9A-Fa-f]+)?',
  );

  static final _appearanceRenditionSuffixRegex = RegExp(
    '(_(?:UIAppearance|ISAppearance)[A-Za-z]+)'
    '_[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-'
    '[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}'
    r'(?:-\d+-[0-9A-Fa-f]+)?',
  );

  /// Strips non-deterministic content from an `assetutil --info` JSON dump so
  /// two builds of the same assets hash the same. Currently removes:
  ///
  ///   * `Timestamp`, which records when the .car file was built.
  ///   * The toolchain version keys in the header block, which record the
  ///     versions of Xcode and CoreUI that compiled the catalog rather than
  ///     anything about the assets themselves. They move on every Xcode
  ///     upgrade, so leaving them in makes an unchanged catalog look changed
  ///     to any developer who upgrades between a release and its patch. A
  ///     re-encode that actually alters a rendition still shows up, because
  ///     `SizeOnDisk`, `Encoding`, `Compression`, both dimensions and
  ///     `SHA1Digest` are all still compared.
  ///   * The generated suffix in the rendition file names of iOS 18 layered
  ///     icon (.icon) bundles and Xcode 16+ appearance renditions, which
  ///     `actool` regenerates every build.
  ///   * `SHA1Digest` on those renditions only. Two builds of one unchanged
  ///     icon produce byte-identical payloads but different digests, so the
  ///     digest covers a region that includes the generated name and cannot
  ///     be compared. The other rendition attributes still are, including
  ///     `SizeOnDisk`, `Encoding`, `Compression` and both dimensions. A real
  ///     edit therefore goes unreported only if it preserves every one of
  ///     them, down to the exact compressed byte count.
  ///
  /// Keys are sorted so the hash does not depend on the order assetutil
  /// happens to emit fields in. `assetutil` writes a JSON array, but its
  /// output is not part of any documented contract, so content that does not
  /// parse is hashed verbatim rather than failing the patch.
  @visibleForTesting
  static String sanitizeCarJson(String contents) {
    final Object? decoded;
    try {
      decoded = jsonDecode(contents);
    } on FormatException {
      return contents;
    }
    return jsonEncode(_sanitizeJson(decoded));
  }

  static Object? _sanitizeJson(Object? value) {
    switch (value) {
      case final Map<String, dynamic> map:
        final renditionName = map['RenditionName'];
        final isGenerated =
            renditionName is String &&
            _generatedRenditionSuffixRegex.hasMatch(renditionName);
        // Keys are assetutil's fixed field names, so they are ordered but
        // not sanitized. Normalizing them would leave keys that normalize
        // alike tied under the sort, falling back to assetutil's emission
        // order, and would let two such keys collapse into one.
        final keys =
            map.keys
                .where((key) => key != 'Timestamp')
                .where((key) => !_toolchainVersionKeys.contains(key))
                .where((key) => !(isGenerated && key == 'SHA1Digest'))
                .toList()
              ..sort();
        return <String, Object?>{
          for (final key in keys) key: _sanitizeJson(map[key]),
        };
      case final List<dynamic> list:
        return list.map(_sanitizeJson).toList();
      case final String string:
        return _sanitizeString(string);
      case _:
        return value;
    }
  }

  // The generated-suffix patterns are applied first because they are the more
  // specific patterns and contain a uuid of their own.
  static String _sanitizeString(String value) => value
      .replaceAllMapped(
        _appearanceRenditionSuffixRegex,
        (match) => '${match.group(1)}_<generated>',
      )
      .replaceAll(_generatedRenditionSuffixRegex, '_<generated>')
      .replaceAll(_uuidRegex, '<uuid>');

  @override
  Future<String> availableAssetDiffs({
    required FileSetDiff fileSetDiff,
    required String oldArchivePath,
    required String newArchivePath,
  }) async {
    final diffs = <String>[];
    for (final changedPath in fileSetDiff.changedPaths) {
      if (changedPath.endsWith('.car')) {
        final tempDir = Directory.systemTemp.createTempSync();
        try {
          final oldCarJsonFile = await _withArchive(
            oldArchivePath,
            (archive) => _carJsonFile(
              archive.files.firstWhere((file) => file.name == changedPath),
              Directory(p.join(tempDir.path, 'old')),
            ),
          );
          final newCarJsonFile = await _withArchive(
            newArchivePath,
            (archive) => _carJsonFile(
              archive.files.firstWhere((file) => file.name == changedPath),
              Directory(p.join(tempDir.path, 'new')),
            ),
          );
          final diffResult = await diff.run(
            oldCarJsonFile.path,
            newCarJsonFile.path,
            colorMode: DiffColorMode.always,
            unified: true,
          );
          diffs.add(diffResult.stdout as String);
        } finally {
          tempDir.deleteTemporarySync();
        }
      }
    }
    return diffs.join('\n');
  }

  @override
  bool isAssetFilePath(String filePath) {
    /// The flutter_assets directory contains the assets listed in the assets
    ///   section of the pubspec.yaml file.
    /// Assets.car is the compiled asset catalog(s) (.xcassets files).
    return p.basename(filePath) == 'Assets.car' ||
        p.split(filePath).contains('flutter_assets');
  }

  @override
  bool isDartFilePath(String filePath) =>
      filePath.endsWith('App.framework/App');

  @override
  bool isNativeFilePath(String filePath) =>
      !isFlutterAssetFilePath(filePath) &&
      (_isMachOBinaryPath(filePath) ||
          embeddedFrameworkNameForPlistPath(filePath) != null);
}

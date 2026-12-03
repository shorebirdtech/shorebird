// cspell:words LINKEDIT
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/platform/android/android_manifest_version.dart';
import 'package:shorebird_cli/src/platform/apple/plist.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:yaml/yaml.dart';

/// A reference to a [ReleaseBuildCheck] instance.
final releaseBuildCheckRef = create(ReleaseBuildCheck.new);

/// The [ReleaseBuildCheck] instance available in the current zone.
ReleaseBuildCheck get releaseBuildCheck => read(releaseBuildCheckRef);

/// {@template release_build_check_exception}
/// Thrown when the files a [ReleaseManifest] points at are not the build it
/// recorded.
/// {@endtemplate}
class ReleaseBuildCheckException implements Exception {
  /// {@macro release_build_check_exception}
  const ReleaseBuildCheckException(this.message);

  /// What is wrong, said so it stands alone.
  final String message;

  @override
  String toString() => message;
}

/// {@template release_build_probe}
/// What a release's main artifact (its .aab, .xcarchive, .app, ...) holds
/// that [ReleaseBuildCheck] compares. A field is null where the artifact
/// doesn't hold it (an Android archive carries no engine and no version).
/// {@endtemplate}
class ReleaseBuildProbe {
  /// {@macro release_build_probe}
  const ReleaseBuildProbe({
    required this.dartCode,
    this.hasShorebirdEngine,
    this.shorebirdYaml,
    this.version,
  });

  /// Whether every Flutter engine in the build holds the Shorebird updater.
  final bool? hasShorebirdEngine;

  /// The generated (bundled) shorebird.yaml, if the build has one.
  final String? shorebirdYaml;

  /// The release version the build reports (`<name>+<number>`).
  final String? version;

  /// A SHA-256 of each part of the build's compiled Dart code, by where it
  /// is in the build. See [ReleaseManifest.dartCode].
  final Map<String, String> dartCode;
}

/// Checks that the files a [ReleaseManifest] points at are still the build
/// it recorded, before they are published.
///
/// The build may be changed in place after `shorebird release --no-upload`
/// (re-signed, or post-processed), so signatures and whole-file hashes of
/// the build's own output are never compared. In order, it checks that:
///
/// 1. every file the manifest lists is there, and the ones Shorebird wrote
///    are unchanged;
/// 2. the build was made with Shorebird: its Flutter engine holds the
///    Shorebird updater;
/// 3. it is for the manifest's Shorebird app, at the manifest's version;
/// 4. its compiled Dart code is the code the manifest recorded.
///
/// This catches accidents, such as a build rebuilt or overwritten since
/// the manifest was written, not tampering.
class ReleaseBuildCheck {
  /// The artifact of [artifacts] that is the build's own output and that
  /// [probe] reads: the first one Shorebird didn't write.
  static ReleaseArtifactSource mainArtifact(
    List<ReleaseArtifactSource> artifacts,
  ) => artifacts.firstWhere(
    (artifact) => artifact.sha256 == null,
    orElse: () => artifacts.first,
  );

  /// Reads what [path], the main artifact of a [releaseType] build, holds.
  ///
  /// Throws a [ReleaseBuildCheckException] if it can't be read.
  Future<ReleaseBuildProbe> probe({
    required ReleaseType releaseType,
    required String path,
  }) async {
    try {
      return switch (releaseType) {
        ReleaseType.android => await Isolate.run(() => _probeAab(path)),
        ReleaseType.aar => await Isolate.run(() => _probeAar(path)),
        ReleaseType.ios => await Isolate.run(() => _probeXcarchive(path)),
        ReleaseType.iosFramework => await Isolate.run(
          () => _probeXcframework(path),
        ),
        ReleaseType.macos => await Isolate.run(() => _probeMacosApp(path)),
        ReleaseType.linux => await Isolate.run(() => _probeLinuxBundle(path)),
        ReleaseType.windows => await Isolate.run(
          () => _probeWindowsRelease(path),
        ),
      };
    } on ReleaseBuildCheckException {
      rethrow;
    } on Exception catch (error) {
      throw ReleaseBuildCheckException('Could not read $path ($error).');
    }
  }

  /// Checks the files [manifest] points at, as the class describes.
  ///
  /// Throws a [ReleaseBuildCheckException] saying what is wrong.
  Future<void> check(ReleaseManifest manifest) async {
    final rebuildHint =
        'Build it again with `shorebird release '
        '${manifest.releaseType.cliName} --no-upload`, or publish it from the '
        'project directory it was built in.';

    // 1. Every file is there; the ones Shorebird wrote are unchanged.
    final listed = [
      ...manifest.artifacts,
      ?manifest.supplement,
    ];
    for (final artifact in listed) {
      final exists = artifact.packaging == ReleaseArtifactPackaging.file
          ? File(artifact.path).existsSync()
          : Directory(artifact.path).existsSync();
      if (!exists) {
        throw ReleaseBuildCheckException(
          '${artifact.path}, which ${manifest.file.path} lists, is missing. '
          '$rebuildHint',
        );
      }
      if (artifact.sha256 case final expected?) {
        final actual = artifact.packaging == ReleaseArtifactPackaging.file
            ? await sha256OfFile(File(artifact.path))
            : await ReleaseManifest.sha256OfDirectory(Directory(artifact.path));
        if (actual != expected) {
          throw ReleaseBuildCheckException(
            '${artifact.path} changed since ${manifest.file.path} was '
            'written. $rebuildHint',
          );
        }
      }
    }
    for (final symbols in manifest.symbols) {
      final file = File(symbols.path);
      if (!file.existsSync()) {
        throw ReleaseBuildCheckException(
          '${symbols.path}, which ${manifest.file.path} lists, is missing. '
          '$rebuildHint',
        );
      }
      if (await sha256OfFile(file) != symbols.sha256) {
        throw ReleaseBuildCheckException(
          '${symbols.path} changed since ${manifest.file.path} was written. '
          '$rebuildHint',
        );
      }
    }

    final main = mainArtifact(manifest.artifacts);
    final probed = await probe(
      releaseType: manifest.releaseType,
      path: main.path,
    );
    final name = main.path;

    // 2. Built with Shorebird.
    if (probed.hasShorebirdEngine == false) {
      throw ReleaseBuildCheckException(
        '$name was built without Shorebird: its Flutter engine has no '
        'Shorebird updater, so it could never take a patch. Publish the '
        'build `shorebird release --no-upload` made, not one from '
        '`flutter build` or Xcode.',
      );
    }

    // 3. The manifest's app and version.
    if (probed.shorebirdYaml case final yaml?) {
      final appId = _appIdIn(yaml);
      if (appId != manifest.appId) {
        throw ReleaseBuildCheckException(
          '$name is a build of Shorebird app $appId, but '
          '${manifest.file.path} is for app ${manifest.appId}. $rebuildHint',
        );
      }
    }
    if (probed.version case final version?) {
      if (version != manifest.releaseVersion) {
        throw ReleaseBuildCheckException(
          '$name is version $version, but ${manifest.file.path} is release '
          '${manifest.releaseVersion}. $rebuildHint',
        );
      }
    }

    // 4. The manifest's compiled Dart code.
    final expected = manifest.dartCode;
    final actual = probed.dartCode;
    final differences = [
      for (final part in {...expected.keys, ...actual.keys})
        if (expected[part] != actual[part]) part,
    ];
    if (differences.isNotEmpty) {
      throw ReleaseBuildCheckException(
        'The compiled Dart code in $name (${differences.join(', ')}) is not '
        'the code ${manifest.file.path} recorded: the build was rebuilt or '
        'replaced since. $rebuildHint',
      );
    }
  }

  static String? _appIdIn(String yaml) {
    try {
      return switch (loadYaml(yaml)) {
        final YamlMap map => map['app_id']?.toString(),
        _ => null,
      };
    } on YamlException {
      return null;
    }
  }

  static final _aabLibapp = RegExp(r'^base/lib/([^/]+)/libapp\.so$');
  static final _aabLibflutter = RegExp(r'^base/lib/([^/]+)/libflutter\.so$');
  static const _aabShorebirdYaml = 'base/assets/flutter_assets/shorebird.yaml';
  static const _aabManifest = 'base/manifest/AndroidManifest.xml';
  static final _aarLibapp = RegExp(r'^jni/([^/]+)/libapp\.so$');
  static const _aarShorebirdYaml = 'assets/flutter_assets/shorebird.yaml';

  static ReleaseBuildProbe _probeAab(String path) {
    final input = InputFileStream(path);
    try {
      final dartCode = <String, String>{};
      final engines = <bool>[];
      String? shorebirdYaml;
      Uint8List? manifest;
      for (final entry
          in ZipDecoder().decodeStream(input, verify: true).files) {
        if (!entry.isFile) continue;
        final name = entry.name;
        if (_aabLibapp.firstMatch(name) case final match?) {
          dartCode[match.group(1)!] = sha256.convert(entry.content).toString();
        } else if (_aabLibflutter.hasMatch(name)) {
          engines.add(hasShorebirdUpdater(entry.content));
        } else if (name == _aabShorebirdYaml) {
          shorebirdYaml = utf8.decode(entry.content, allowMalformed: true);
        } else if (name == _aabManifest) {
          manifest = entry.content;
        }
      }
      if (manifest == null) {
        throw const FormatException('it has no AndroidManifest.xml');
      }
      return ReleaseBuildProbe(
        dartCode: dartCode,
        hasShorebirdEngine: engines.isNotEmpty && engines.every((e) => e),
        shorebirdYaml: shorebirdYaml,
        version: AndroidManifestVersion.releaseVersion(manifest),
      );
    } finally {
      input.closeSync();
    }
  }

  /// An Android archive carries neither the engine (a separate Maven
  /// artifact) nor a version (the module's version is `--release-version`).
  static ReleaseBuildProbe _probeAar(String path) {
    final input = InputFileStream(path);
    try {
      final dartCode = <String, String>{};
      String? shorebirdYaml;
      for (final entry
          in ZipDecoder().decodeStream(input, verify: true).files) {
        if (!entry.isFile) continue;
        final name = entry.name;
        if (_aarLibapp.firstMatch(name) case final match?) {
          dartCode[match.group(1)!] = sha256.convert(entry.content).toString();
        } else if (name == _aarShorebirdYaml) {
          shorebirdYaml = utf8.decode(entry.content, allowMalformed: true);
        }
      }
      return ReleaseBuildProbe(
        dartCode: dartCode,
        shorebirdYaml: shorebirdYaml,
      );
    } finally {
      input.closeSync();
    }
  }

  static ReleaseBuildProbe _probeXcarchive(String path) {
    final applications = Directory(p.join(path, 'Products', 'Applications'));
    final app = applications.existsSync()
        ? applications
              .listSync()
              .whereType<Directory>()
              .where((d) => p.extension(d.path) == '.app')
              .firstOrNull
        : null;
    if (app == null) {
      throw const FormatException('it has no Products/Applications/*.app');
    }
    final frameworks = p.join(app.path, 'Frameworks');
    final appFramework = p.join(frameworks, 'App.framework');
    return ReleaseBuildProbe(
      dartCode: {
        'App.framework': machOCodeHash(
          File(p.join(appFramework, 'App')).readAsBytesSync(),
        ),
      },
      hasShorebirdEngine: _engineHasUpdater(
        p.join(frameworks, 'Flutter.framework', 'Flutter'),
      ),
      shorebirdYaml: _readIfExists(
        p.join(appFramework, 'flutter_assets', 'shorebird.yaml'),
      ),
      version: Plist(file: File(p.join(path, 'Info.plist'))).versionNumber,
    );
  }

  /// A module's version is `--release-version`, so it has none to check.
  static ReleaseBuildProbe _probeXcframework(String path) {
    final slices = Directory(path)
        .listSync()
        .whereType<Directory>()
        .where(
          (slice) =>
              File(p.join(slice.path, 'App.framework', 'App')).existsSync(),
        )
        .toList();
    if (slices.isEmpty) {
      throw const FormatException('it has no App.framework');
    }
    // `shorebird release ios-framework` puts the engine beside the app's
    // xcframework, renamed ShorebirdFlutter.xcframework.
    final engine = p.join(p.dirname(path), 'ShorebirdFlutter.xcframework');
    return ReleaseBuildProbe(
      dartCode: {
        for (final slice in slices)
          '${p.basename(slice.path)}/App.framework': machOCodeHash(
            File(p.join(slice.path, 'App.framework', 'App')).readAsBytesSync(),
          ),
      },
      hasShorebirdEngine: _xcframeworkEngineHasUpdater(engine),
      shorebirdYaml: _readIfExists(
        p.join(
          slices.first.path,
          'App.framework',
          'flutter_assets',
          'shorebird.yaml',
        ),
      ),
    );
  }

  static ReleaseBuildProbe _probeMacosApp(String path) {
    final frameworks = p.join(path, 'Contents', 'Frameworks');
    final appFramework = p.join(frameworks, 'App.framework', 'Versions', 'A');
    return ReleaseBuildProbe(
      dartCode: {
        'App.framework': machOCodeHash(
          File(p.join(appFramework, 'App')).readAsBytesSync(),
        ),
      },
      hasShorebirdEngine: _engineHasUpdater(
        p.join(
          frameworks,
          'FlutterMacOS.framework',
          'Versions',
          'A',
          'FlutterMacOS',
        ),
      ),
      shorebirdYaml: _readIfExists(
        p.join(appFramework, 'Resources', 'flutter_assets', 'shorebird.yaml'),
      ),
      version: Plist(
        file: File(p.join(path, 'Contents', 'Info.plist')),
      ).versionNumber,
    );
  }

  static ReleaseBuildProbe _probeLinuxBundle(String path) {
    final versionJson = File(
      p.join(path, 'data', 'flutter_assets', 'version.json'),
    );
    String? version;
    if (versionJson.existsSync()) {
      final json = jsonDecode(versionJson.readAsStringSync()) as Map;
      version = '${json['version']}+${json['build_number']}';
    }
    return ReleaseBuildProbe(
      dartCode: {'libapp.so': _sha256(p.join(path, 'lib', 'libapp.so'))},
      hasShorebirdEngine: _engineHasUpdater(
        p.join(path, 'lib', 'libflutter_linux_gtk.so'),
      ),
      shorebirdYaml: _readIfExists(
        p.join(path, 'data', 'flutter_assets', 'shorebird.yaml'),
      ),
      version: version,
    );
  }

  /// A Windows build's version is in its .exe's resources, which only
  /// Windows can read, so it is not checked here.
  static ReleaseBuildProbe _probeWindowsRelease(String path) =>
      ReleaseBuildProbe(
        dartCode: {'app.so': _sha256(p.join(path, 'data', 'app.so'))},
        hasShorebirdEngine: _engineHasUpdater(
          p.join(path, 'flutter_windows.dll'),
        ),
        shorebirdYaml: _readIfExists(
          p.join(path, 'data', 'flutter_assets', 'shorebird.yaml'),
        ),
      );

  /// Whether the engine xcframework at [path] has a slice, and every slice
  /// holds the Shorebird updater.
  static bool _xcframeworkEngineHasUpdater(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) return false;
    final engines = [
      for (final slice in directory.listSync().whereType<Directory>())
        p.join(slice.path, 'Flutter.framework', 'Flutter'),
    ].where((engine) => File(engine).existsSync()).toList();
    return engines.isNotEmpty && engines.every(_engineHasUpdater);
  }

  static String? _readIfExists(String path) {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  static bool _engineHasUpdater(String path) {
    final file = File(path);
    return file.existsSync() && hasShorebirdUpdater(file.readAsBytesSync());
  }

  static String _sha256(String path) =>
      sha256.convert(File(path).readAsBytesSync()).toString();

  /// Strings only the Shorebird updater puts in a Flutter engine: a function
  /// it exports, and the server it talks to by default.
  static final _updaterMarkers = [
    'shorebird_init'.codeUnits,
    'api.shorebird.dev'.codeUnits,
  ];

  /// Whether the engine binary [bytes] holds the Shorebird updater.
  static bool hasShorebirdUpdater(Uint8List bytes) =>
      _updaterMarkers.any((marker) => _contains(bytes, marker));

  static bool _contains(Uint8List bytes, List<int> marker) {
    final first = marker.first;
    for (
      var i = bytes.indexOf(first);
      i >= 0;
      i = bytes.indexOf(first, i + 1)
    ) {
      if (i + marker.length > bytes.length) return false;
      var matches = true;
      for (var j = 1; j < marker.length; j++) {
        if (bytes[i + j] != marker[j]) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    return false;
  }

  /// A SHA-256 of the Mach-O binary [bytes] that signing doesn't change: the
  /// contents of every section outside `__LINKEDIT` (which holds the code
  /// signature), and not the header or load commands (which signing
  /// rewrites). For a universal binary, of each slice in turn.
  ///
  /// Throws a [FormatException] if [bytes] is not a 64-bit Mach-O binary or
  /// a universal binary of them.
  static String machOCodeHash(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final code = BytesBuilder(copy: false);
    // Universal (fat) binaries are big-endian; the slices are little-endian.
    const fatMagic = 0xcafebabe;
    if (bytes.length >= 8 && data.getUint32(0) == fatMagic) {
      final count = data.getUint32(4);
      _checkInBounds(bytes, 8 + count * 20);
      for (var i = 0; i < count; i++) {
        final arch = 8 + i * 20;
        final offset = data.getUint32(arch + 8);
        final end = offset + data.getUint32(arch + 12);
        _checkInBounds(bytes, end);
        _addMachOCode(Uint8List.sublistView(bytes, offset, end), code);
      }
    } else {
      _addMachOCode(bytes, code);
    }
    return sha256.convert(code.takeBytes()).toString();
  }

  /// Throws a [FormatException] if [end] is past the end of [bytes]: a load
  /// command, section or slice that points outside a truncated or damaged
  /// binary.
  static void _checkInBounds(Uint8List bytes, int end) {
    if (end > bytes.length) {
      throw const FormatException('truncated or malformed Mach-O binary');
    }
  }

  static void _addMachOCode(Uint8List bytes, BytesBuilder code) {
    const magic64 = 0xfeedfacf;
    const segment64 = 0x19;
    const headerSize = 32;
    const segmentCommandSize = 72;
    const sectionSize = 80;
    // Section types with no bytes in the file.
    const zeroFillTypes = {0x1, 0xc, 0x12};
    final data = ByteData.sublistView(bytes);
    if (bytes.length < headerSize ||
        data.getUint32(0, Endian.little) != magic64) {
      throw const FormatException('not a 64-bit Mach-O binary');
    }
    String name(int offset) => String.fromCharCodes(
      bytes.sublist(offset, offset + 16).takeWhile((c) => c != 0),
    );

    final commandCount = data.getUint32(16, Endian.little);
    var command = headerSize;
    for (var i = 0; i < commandCount; i++) {
      _checkInBounds(bytes, command + 8);
      final type = data.getUint32(command, Endian.little);
      final size = data.getUint32(command + 4, Endian.little);
      if (size < 8) {
        throw const FormatException('truncated or malformed Mach-O binary');
      }
      _checkInBounds(bytes, command + size);
      if (type == segment64 && size >= segmentCommandSize) {
        if (name(command + 8) == '__LINKEDIT') {
          command += size;
          continue;
        }
        final sectionCount = data.getUint32(command + 64, Endian.little);
        _checkInBounds(
          bytes,
          command + segmentCommandSize + sectionCount * sectionSize,
        );
        for (var j = 0; j < sectionCount; j++) {
          final section = command + segmentCommandSize + j * sectionSize;
          final length = data.getUint64(section + 40, Endian.little);
          final offset = data.getUint32(section + 48, Endian.little);
          final flags = data.getUint32(section + 64, Endian.little);
          if (zeroFillTypes.contains(flags & 0xff) || length == 0) continue;
          _checkInBounds(bytes, offset + length);
          code
            ..add('${name(section + 16)},${name(section)}'.codeUnits)
            ..add(Uint8List.sublistView(bytes, offset, offset + length));
        }
      }
      command += size;
    }
  }
}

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
import 'package:shorebird_cli/src/platform/linux/linux.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:yaml/yaml.dart';

/// A reference to a [ReleaseBuildCheck] instance.
final releaseBuildCheckRef = create(ReleaseBuildCheck.new);

/// The [ReleaseBuildCheck] instance available in the current zone.
ReleaseBuildCheck get releaseBuildCheck => read(releaseBuildCheckRef);

/// Which of [ReleaseBuildCheck]'s checks found a problem.
enum ReleaseBuildCheckKind {
  /// A file the manifest lists is missing, or one Shorebird wrote changed.
  files('files'),

  /// The build's Flutter engine has no Shorebird updater.
  engine('engine'),

  /// The build is for another Shorebird app.
  appId('app_id'),

  /// The build is another version.
  version('version'),

  /// The build's compiled Dart code is not the code the manifest recorded.
  dartCode('dart_code'),

  /// The build could not be read.
  unreadable('unreadable');

  const ReleaseBuildCheckKind(this.jsonName);

  /// The kind's name in build history.
  final String jsonName;
}

/// {@template release_build_check_exception}
/// Thrown when a build is not the one a release is for: what [kind] of
/// check found it, the [problem], and, publishing a release manifest, what
/// to do about it.
/// {@endtemplate}
class ReleaseBuildCheckException implements Exception {
  /// {@macro release_build_check_exception}
  const ReleaseBuildCheckException(
    this.kind,
    this.problem, {
    this.hint,
    this.builtAppId,
  });

  /// Which check found the problem.
  final ReleaseBuildCheckKind kind;

  /// What is wrong, said so it stands alone.
  final String problem;

  /// What to do about it, for `shorebird release --upload-from`. Null for a
  /// build just made, where there is nothing to put back.
  final String? hint;

  /// The Shorebird app the build is for, for [ReleaseBuildCheckKind.appId].
  /// Null if the build names none.
  final String? builtAppId;

  @override
  String toString() => problem;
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
    this.carriesEngine = true,
    this.shorebirdYaml,
    this.version,
    this.versionSource,
  });

  /// Whether every Flutter engine in the build that runs on a device holds
  /// the Shorebird updater (an xcframework also has one for the simulator,
  /// which is never patched). Null if no engine was found.
  final bool? hasShorebirdEngine;

  /// Whether a build of this kind has an engine to find: an Android archive
  /// doesn't.
  final bool carriesEngine;

  /// The generated (bundled) shorebird.yaml, if the build has one.
  final String? shorebirdYaml;

  /// The release version the build reports (`<name>+<number>`).
  final String? version;

  /// Where in the build [version] comes from (e.g. `its Info.plist`).
  final String? versionSource;

  /// A SHA-256 of each part of the build's compiled Dart code, by where it
  /// is in the build. See [ReleaseManifest.dartCode].
  final Map<String, String> dartCode;
}

/// Checks that a build is the release Shorebird is publishing.
///
/// Publishing a release manifest (`shorebird release --upload-from`), [check]
/// checks that the files the manifest points at are still the build it
/// recorded. The build may be changed in place after `shorebird release
/// --no-upload` (re-signed, or post-processed), so signatures and whole-file
/// hashes of the build's own output are never compared. In order, it checks
/// that:
///
/// 1. every file the manifest lists is there, and the ones Shorebird wrote
///    (the supplement, symbol indexes) are unchanged;
/// 2. the build was made with Shorebird: its Flutter engine holds the
///    Shorebird updater;
/// 3. it is for the manifest's Shorebird app, at the manifest's version;
/// 4. its compiled Dart code is the code the manifest recorded.
///
/// Right after a build, [checkBuilt] runs only 2 and 3: the others can't
/// fail then.
///
/// This catches accidents, such as a build rebuilt or overwritten since
/// the manifest was written, not tampering.
class ReleaseBuildCheck {
  /// The artifact of [artifacts] that is the build's own output and that
  /// [probe] reads: the first one that isn't an entry of another (each
  /// Android architecture's libapp.so, in the .aab).
  static ReleaseArtifactSource mainArtifact(
    List<ReleaseArtifactSource> artifacts,
  ) => artifacts.firstWhere(
    (artifact) => artifact.packaging != ReleaseArtifactPackaging.zipEntry,
    orElse: () => artifacts.first,
  );

  /// [path] as it is shown: relative to the working directory if it is
  /// inside it (the project, or the export, a release is published from),
  /// otherwise absolute (a manifest given by its full path).
  static String _display(String path) {
    if (!p.isWithin(p.current, p.absolute(path))) return p.absolute(path);
    try {
      return p.relative(path);
    } on p.PathException {
      return path;
    }
  }

  /// Reads what [path], the main artifact of a [releaseType] build, holds:
  /// with [dartCode], the hashes of its compiled Dart code too, and with
  /// [version], the version it reports.
  ///
  /// Throws a [ReleaseBuildCheckException] of
  /// [ReleaseBuildCheckKind.unreadable] if it can't be read.
  Future<ReleaseBuildProbe> probe({
    required ReleaseType releaseType,
    required String path,
    bool dartCode = true,
    bool version = true,
  }) async {
    try {
      return switch (releaseType) {
        ReleaseType.android => await Isolate.run(
          () => _probeAab(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.aar => await Isolate.run(
          () => _probeAar(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.ios => await Isolate.run(
          () => _probeXcarchive(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.iosFramework => await Isolate.run(
          () => _probeXcframework(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.macos => await Isolate.run(
          () => _probeMacosApp(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.linux => await Isolate.run(
          () => _probeLinuxBundle(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
        ReleaseType.windows => await Isolate.run(
          () => _probeWindowsRelease(
            path,
            hashDartCode: dartCode,
            readVersion: version,
          ),
        ),
      };
    } on Object catch (error) {
      // An Error too (a TypeError or RangeError from a malformed file): the
      // readers are new, and a build they can't read is reported as that.
      throw ReleaseBuildCheckException(
        ReleaseBuildCheckKind.unreadable,
        'Could not read ${_display(path)} ($error).',
      );
    }
  }

  /// Checks the build `shorebird release` just made, whose main artifact is
  /// at [path]: that its engine has the Shorebird updater, and that it is
  /// for app [appId]. Reads [path] (see [probe]), but not its compiled Dart
  /// code or its version: `shorebird release` read the release version from
  /// this same build, so they can't differ.
  ///
  /// Throws a [ReleaseBuildCheckException], with no hint, saying what is
  /// wrong.
  Future<void> checkBuilt({
    required ReleaseType releaseType,
    required String path,
    required String appId,
  }) async {
    final probed = await probe(
      releaseType: releaseType,
      path: path,
      dartCode: false,
      version: false,
    );
    _checkProbe(probed, path: path, appId: appId);
  }

  /// Checks the files [manifest] points at, as the class describes.
  ///
  /// Throws a [ReleaseBuildCheckException] saying what is wrong, and what to
  /// do about it.
  Future<void> check(ReleaseManifest manifest) async {
    final manifestPath = _display(manifest.file.path);
    final rebuild =
        'build it again with `${manifest.rebuildCommand}` and the same '
        'options you used';
    String putBack(String path) =>
        'Put the build `shorebird release --no-upload` made back at '
        '${_display(path)} (re-signed is fine), or $rebuild.';
    final rebuildHint =
        'Build the release again with `${manifest.rebuildCommand}` and the '
        'same options you used.';

    // 1. Every file is there; the ones Shorebird wrote are unchanged.
    for (final artifact in manifest.artifacts) {
      final exists = switch (artifact.packaging) {
        ReleaseArtifactPackaging.file ||
        ReleaseArtifactPackaging.zipEntry => File(artifact.path).existsSync(),
        _ => Directory(artifact.path).existsSync(),
      };
      if (!exists) {
        throw ReleaseBuildCheckException(
          ReleaseBuildCheckKind.files,
          '${_display(artifact.path)} is missing. $manifestPath lists it as '
          'part of the build.',
          hint: putBack(artifact.path),
        );
      }
    }
    Future<void> checkUnchanged(
      String path, {
      required String? expected,
      required bool directory,
    }) async {
      final exists = directory
          ? Directory(path).existsSync()
          : File(path).existsSync();
      if (!exists) {
        throw ReleaseBuildCheckException(
          ReleaseBuildCheckKind.files,
          '${_display(path)} is missing. Shorebird wrote it when it built '
          'the release $manifestPath describes.',
          hint: rebuildHint,
        );
      }
      if (expected == null) return;
      final actual = directory
          ? await ReleaseManifest.sha256OfDirectory(Directory(path))
          : await ReleaseManifest.sha256OfFile(File(path));
      if (actual != expected) {
        throw ReleaseBuildCheckException(
          ReleaseBuildCheckKind.files,
          '${_display(path)} changed since $manifestPath was written. '
          'Shorebird wrote it when it built this release, and it must not '
          'change: a later `shorebird release` or `shorebird patch` may have '
          'rewritten it.',
          hint: rebuildHint,
        );
      }
    }

    if (manifest.supplement case final supplement?) {
      await checkUnchanged(
        supplement.path,
        expected: manifest.supplementSha256,
        directory: true,
      );
    }
    for (final symbols in manifest.symbols) {
      await checkUnchanged(
        symbols.path,
        expected: symbols.sha256,
        directory: false,
      );
    }

    final main = mainArtifact(manifest.artifacts).path;
    final ReleaseBuildProbe probed;
    try {
      probed = await probe(releaseType: manifest.releaseType, path: main);
    } on ReleaseBuildCheckException catch (error) {
      throw ReleaseBuildCheckException(
        error.kind,
        error.problem,
        hint: putBack(main),
      );
    }

    // 2 and 3. Built with Shorebird, for the manifest's app and version.
    try {
      _checkProbe(
        probed,
        path: main,
        appId: manifest.appId,
        releaseVersion: manifest.releaseVersion,
      );
    } on ReleaseBuildCheckException catch (error) {
      throw ReleaseBuildCheckException(
        error.kind,
        error.problem,
        hint: error.kind == ReleaseBuildCheckKind.engine
            ? 'Put the build `shorebird release --no-upload` made back at '
                  '${_display(main)} (re-signed is fine), not one from '
                  '`flutter build` or Xcode, or $rebuild.'
            : putBack(main),
      );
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
        ReleaseBuildCheckKind.dartCode,
        'The compiled Dart code in ${_display(main)} '
        '(${differences.join(', ')}) is not the code $manifestPath '
        'recorded: the build was rebuilt or replaced with another since. '
        "(Re-signing it doesn't change its code.)",
        hint: putBack(main),
      );
    }
  }

  /// Checks [probed], read from the build at [path], has the Shorebird
  /// engine and is app [appId], and, if [releaseVersion] is given, at that
  /// version where it says.
  static void _checkProbe(
    ReleaseBuildProbe probed, {
    required String path,
    required String appId,
    String? releaseVersion,
  }) {
    final name = _display(path);
    if (probed.hasShorebirdEngine == false) {
      throw ReleaseBuildCheckException(
        ReleaseBuildCheckKind.engine,
        '$name was built without Shorebird: its Flutter engine has no '
        'Shorebird updater, so it could never take a patch.',
      );
    }
    if (probed.shorebirdYaml case final yaml?) {
      final builtAppId = _appIdIn(yaml);
      if (builtAppId != appId) {
        throw ReleaseBuildCheckException(
          ReleaseBuildCheckKind.appId,
          builtAppId == null
              ? '$name has no Shorebird app ID in its shorebird.yaml, but '
                    'the release is for app $appId.'
              : '$name is a build of Shorebird app $builtAppId, but the '
                    'release is for app $appId.',
          builtAppId: builtAppId,
        );
      }
    }
    if ((probed.version, releaseVersion) case (
      final version?,
      final releaseVersion?,
    )) {
      if (version != releaseVersion) {
        throw ReleaseBuildCheckException(
          ReleaseBuildCheckKind.version,
          '$name is version $version (from ${probed.versionSource}), but '
          'the release is $releaseVersion.',
        );
      }
    }
    // Last, so that it hides none of the problems above. It says only that
    // the engine isn't where Flutter puts it, not that it is a stock one.
    if (probed.carriesEngine && probed.hasShorebirdEngine == null) {
      throw ReleaseBuildCheckException(
        ReleaseBuildCheckKind.unreadable,
        'Could not find the Flutter engine in $name.',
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

  static ReleaseBuildProbe _probeAab(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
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
          if (!hashDartCode) continue;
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
        hasShorebirdEngine: engines.isEmpty ? null : engines.every((e) => e),
        shorebirdYaml: shorebirdYaml,
        version: readVersion
            ? AndroidManifestVersion.releaseVersion(manifest)
            : null,
        versionSource: 'its AndroidManifest.xml',
      );
    } finally {
      input.closeSync();
    }
  }

  /// An Android archive carries neither the engine (a separate Maven
  /// artifact) nor a version (the module's version is `--release-version`).
  static ReleaseBuildProbe _probeAar(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
    final input = InputFileStream(path);
    try {
      final dartCode = <String, String>{};
      String? shorebirdYaml;
      for (final entry
          in ZipDecoder().decodeStream(input, verify: true).files) {
        if (!entry.isFile) continue;
        final name = entry.name;
        if (_aarLibapp.firstMatch(name) case final match?) {
          if (!hashDartCode) continue;
          dartCode[match.group(1)!] = sha256.convert(entry.content).toString();
        } else if (name == _aarShorebirdYaml) {
          shorebirdYaml = utf8.decode(entry.content, allowMalformed: true);
        }
      }
      return ReleaseBuildProbe(
        dartCode: dartCode,
        carriesEngine: false,
        shorebirdYaml: shorebirdYaml,
      );
    } finally {
      input.closeSync();
    }
  }

  static ReleaseBuildProbe _probeXcarchive(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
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
        if (hashDartCode)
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
      version: readVersion
          ? Plist(file: File(p.join(path, 'Info.plist'))).versionNumber
          : null,
      versionSource: 'its Info.plist',
    );
  }

  /// A module's version is `--release-version`, so it has none to check.
  static ReleaseBuildProbe _probeXcframework(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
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
        if (hashDartCode)
          for (final slice in slices)
            '${p.basename(slice.path)}/App.framework': machOCodeHash(
              File(
                p.join(slice.path, 'App.framework', 'App'),
              ).readAsBytesSync(),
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

  static ReleaseBuildProbe _probeMacosApp(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
    final frameworks = p.join(path, 'Contents', 'Frameworks');
    final appFramework = p.join(frameworks, 'App.framework', 'Versions', 'A');
    return ReleaseBuildProbe(
      dartCode: {
        if (hashDartCode)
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
      version: readVersion
          ? Plist(
              file: File(p.join(path, 'Contents', 'Info.plist')),
            ).versionNumber
          : null,
      versionSource: 'its Info.plist',
    );
  }

  static ReleaseBuildProbe _probeLinuxBundle(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) {
    // Not the scoped `linux`: this runs in another isolate.
    final linux = Linux();
    final bundleRoot = Directory(path);
    final hasVersion = linux.linuxBundleVersionFile(bundleRoot).existsSync();
    return ReleaseBuildProbe(
      dartCode: {
        if (hashDartCode)
          'libapp.so': _sha256(p.join(path, 'lib', 'libapp.so')),
      },
      hasShorebirdEngine: _engineHasUpdater(
        p.join(path, 'lib', 'libflutter_linux_gtk.so'),
      ),
      shorebirdYaml: _readIfExists(
        p.join(path, 'data', 'flutter_assets', 'shorebird.yaml'),
      ),
      version: readVersion && hasVersion
          ? linux.versionFromLinuxBundle(bundleRoot: bundleRoot)
          : null,
      versionSource: 'its data/flutter_assets/version.json',
    );
  }

  /// A Windows build's version is in its .exe's resources, which only
  /// Windows can read, so it is not checked here.
  static ReleaseBuildProbe _probeWindowsRelease(
    String path, {
    required bool hashDartCode,
    required bool readVersion,
  }) => ReleaseBuildProbe(
    dartCode: {
      if (hashDartCode) 'app.so': _sha256(p.join(path, 'data', 'app.so')),
    },
    hasShorebirdEngine: _engineHasUpdater(
      p.join(path, 'flutter_windows.dll'),
    ),
    shorebirdYaml: _readIfExists(
      p.join(path, 'data', 'flutter_assets', 'shorebird.yaml'),
    ),
  );

  /// Whether every device slice of the engine xcframework at [path] holds the
  /// Shorebird updater, or null if it has none. Shorebird's simulator engines
  /// have had no updater since Flutter 3.47.9.
  static bool? _xcframeworkEngineHasUpdater(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) return null;
    final engines = [
      for (final slice in directory.listSync().whereType<Directory>())
        if (!p.basename(slice.path).endsWith('-simulator'))
          ?_engineHasUpdater(
            p.join(slice.path, 'Flutter.framework', 'Flutter'),
          ),
    ];
    return engines.isEmpty ? null : engines.every((e) => e);
  }

  static String? _readIfExists(String path) {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  /// Whether the engine binary at [path] holds the Shorebird updater, or null
  /// if there is none there.
  static bool? _engineHasUpdater(String path) {
    final file = File(path);
    return file.existsSync()
        ? hasShorebirdUpdater(file.readAsBytesSync())
        : null;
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

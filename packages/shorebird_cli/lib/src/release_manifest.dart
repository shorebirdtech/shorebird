import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// {@template release_manifest_exception}
/// Thrown when a file can't be read as a [ReleaseManifest].
/// {@endtemplate}
class ReleaseManifestException implements Exception {
  /// {@macro release_manifest_exception}
  const ReleaseManifestException(this.message);

  /// What is wrong with the manifest, said so it stands alone.
  final String message;

  @override
  String toString() => message;
}

/// One architecture's SBSY v1 symbol index: what crash symbolication reads
/// to name a crash report's frames. `arch` is the name the server knows the
/// architecture by (e.g. `aarch64`).
/// `sha256` is the index's SHA-256, set in a manifest that is written, so
/// publishing it can tell the index was rewritten since.
typedef ReleaseManifestSymbols = ({String arch, String path, String? sha256});

/// {@template release_manifest}
/// A release that was built, as `shorebird release` publishes it: the files
/// the build left, where it left them, with everything known when it was
/// built.
///
/// `shorebird release` publishes one as soon as it is built, from memory.
/// `shorebird release --no-upload` writes it instead, as a small JSON file
/// under `build/shorebird/`, and `shorebird release --upload-from <manifest>`
/// publishes it later, from the same project directory (or a copy of it),
/// after the build's own files may have been re-signed or replaced in place.
/// Nothing is copied out of the build: a file Shorebird uploads that is
/// derived from the build (each architecture's libapp.so, in an .aab) is
/// taken from it when it is published.
///
/// Paths are relative to the manifest's base directory, [baseDirectory]:
/// [root], said relative to the manifest's own directory. `shorebird release
/// --no-upload` writes the manifest under `build/shorebird/`, with root
/// `../..`, the project. A manifest and the files it lists can be carried
/// elsewhere together, at the same paths relative to that base directory
/// (it need not be a project), and published from there. A manifest beside
/// its files has root `.`, as one `--export-dir <dir>` writes (see
/// [exportTo]). [formatVersion] is the stable contract
/// between the CLI that writes a manifest and the one that reads it.
///
/// The checks on a manifest catch accidents (a file rebuilt or overwritten
/// since the manifest was written), not tampering: the manifest is not
/// signed.
/// {@endtemplate}
class ReleaseManifest {
  /// {@macro release_manifest}
  const ReleaseManifest({
    required this.file,
    required this.appId,
    required this.releaseType,
    required this.releaseVersion,
    required this.flutterRevision,
    required this.shorebirdVersion,
    required this.artifacts,
    required this.signing,
    required this.dartCode,
    this.root = defaultRoot,
    this.flutterVersion,
    this.flavor,
    this.target,
    this.metadata,
    this.supplement,
    this.supplementSha256,
    this.symbols = const [],
    this.buildRunId,
    this.postReleaseInstructions,
  });

  /// The version of the manifest format this CLI writes and reads. Bump it
  /// when a change would make an older CLI misread a manifest.
  static const formatVersion = 1;

  /// Where `shorebird release` writes the manifest of a [releaseType] build
  /// of the project at [projectRoot]: `build/shorebird/<name>.json`, where
  /// the name says what was built (e.g. `release-android`,
  /// `release-windows-arm64`, `release-android.staging`). The flavor follows
  /// a `.`, so an `ios` build of a flavor named `framework` can't share a
  /// name with an `ios-framework` build.
  static File fileFor({
    required Directory projectRoot,
    required ReleaseType releaseType,
    String? suffix,
    String? flavor,
  }) {
    String safe(String value) =>
        value.replaceAll(RegExp('[^A-Za-z0-9+_-]'), '_');
    final name = [
      safe(['release', releaseType.cliName, ?suffix].join('-')),
      if (flavor != null) safe(flavor),
    ].join('.');
    return File(p.join(projectRoot.path, 'build', 'shorebird', '$name.json'));
  }

  /// The manifest file. Paths in it are relative to [baseDirectory].
  final File file;

  /// The [root] of a manifest `shorebird release --no-upload` writes under
  /// `build/shorebird/`: the project, two directories above it.
  static const defaultRoot = '../..';

  /// The directory paths in the manifest are relative to, said relative to
  /// the directory [file] is in, `/`-separated: `.` or `..` segments only,
  /// so the base directory is [file]'s directory or one above it.
  final String root;

  /// The directory paths in the manifest are relative to: [root], resolved
  /// against the directory [file] is in.
  Directory get baseDirectory =>
      Directory(_resolve(file.absolute.parent, root));

  /// The Shorebird app ID the release belongs to.
  final String appId;

  /// The flavor the release was built with, if any.
  final String? flavor;

  /// The entrypoint the release was built from (`--target`), if not the
  /// default.
  final String? target;

  /// What was built (e.g. android, ios, aar).
  final ReleaseType releaseType;

  /// The version of the release (e.g. `1.0.0+1`).
  final String releaseVersion;

  /// The Flutter revision the release was built with.
  final String flutterRevision;

  /// The Flutter version [flutterRevision] is (e.g. `3.35.0`), if known.
  final String? flutterVersion;

  /// The version of the Shorebird CLI that built the release.
  final String shorebirdVersion;

  /// The release metadata sent when the release is marked active. Null for a
  /// release published as soon as it is built, whose metadata is made when
  /// it is activated, so it covers the upload.
  final Json? metadata;

  /// The artifacts to upload.
  final List<ReleaseArtifactSource> artifacts;

  /// The supplement artifact (e.g. obfuscation map), if the build made one,
  /// where it was assembled (`build/<platform>/shorebird/`).
  final ReleaseArtifactSource? supplement;

  /// The SHA-256 of [supplement] (see [sha256OfDirectory]), set in a manifest
  /// that is written, so publishing it can tell it was rewritten since (by a
  /// later build of the same platform, say).
  final String? supplementSha256;

  /// How the build is signed for patch signing, recorded on each artifact.
  final ArtifactSigningRequest signing;

  /// The symbol indexes to upload when the app has crash reporting on, one
  /// per architecture.
  final List<ReleaseManifestSymbols> symbols;

  /// A SHA-256 of each part of the build's compiled Dart code, by where it
  /// is in the build (e.g. `arm64-v8a` or `App.framework`), computed so that
  /// re-signing the build doesn't change it. Publishing checks the build
  /// still holds this code.
  final Map<String, String> dartCode;

  /// The id the server gave the build's record in the app's build history,
  /// if it recorded one. Publishing links it to the release.
  final int? buildRunId;

  /// What to do with the build once it is published (e.g. upload the .aab
  /// to the Play Store), as the platform said when it was built.
  final String? postReleaseInstructions;

  /// The platform of the release.
  ReleasePlatform get platform => releaseType.releasePlatform;

  /// This manifest, with [buildRunId] set to [id].
  ReleaseManifest withBuildRunId(int? id) => ReleaseManifest(
    file: file,
    root: root,
    appId: appId,
    flavor: flavor,
    target: target,
    releaseType: releaseType,
    releaseVersion: releaseVersion,
    flutterRevision: flutterRevision,
    flutterVersion: flutterVersion,
    shorebirdVersion: shorebirdVersion,
    metadata: metadata,
    artifacts: artifacts,
    supplement: supplement,
    supplementSha256: supplementSha256,
    signing: signing,
    symbols: symbols,
    dartCode: dartCode,
    buildRunId: id,
    postReleaseInstructions: postReleaseInstructions,
  );

  /// [path], relative to [baseDirectory] and `/`-separated.
  String _relative(String path) =>
      p.split(p.relative(path, from: baseDirectory.path)).join('/');

  /// [path], as stored in a manifest, resolved against the directory
  /// [base].
  static String _resolve(Directory base, String path) =>
      p.normalize(p.joinAll([base.path, ...path.split('/')]));

  /// The files of the build that may be re-signed or replaced in place
  /// before it is published: the paths of [artifacts], without those inside
  /// another (an iOS build's Runner.app, inside its .xcarchive) or listed
  /// twice (an Android build's .aab, which its libapp.so entries also name).
  List<String> get filesToSign {
    final paths = <String>[];
    for (final artifact in artifacts) {
      final path = artifact.path;
      if (paths.any((other) => other == path || p.isWithin(other, path))) {
        continue;
      }
      paths.add(path);
    }
    return paths;
  }

  /// [filesToSign], as the manifest lists them: relative to
  /// [baseDirectory], `/`-separated.
  List<String> get relativeFilesToSign => [
    for (final path in filesToSign) _relative(path),
  ];

  /// What publishing the manifest reads besides the manifest, relative to
  /// [baseDirectory] and `/`-separated: [filesToSign], the supplement and
  /// the symbol indexes. [exportTo] copies them.
  List<String> get relativeFilesToExport => [
    ...relativeFilesToSign,
    if (supplement case final supplement?) _relative(supplement.path),
    for (final entry in symbols) _relative(entry.path),
  ];

  /// Copies this manifest and every file it lists into [directory], at the
  /// same paths relative to it as to [baseDirectory], and returns the copy:
  /// a manifest in [directory] with root `.`, which publishes from there
  /// with nothing else (`shorebird release --no-upload --export-dir`).
  /// Links inside a copied directory (an .xcarchive's frameworks) are copied
  /// as links.
  ReleaseManifest exportTo(Directory directory) {
    final base = baseDirectory.path;
    final target = directory.absolute.path;
    String moved(String path) => p.join(target, p.relative(path, from: base));
    for (final relative in relativeFilesToExport) {
      final parts = relative.split('/');
      final source = p.joinAll([base, ...parts]);
      if (p.isWithin(source, target) || p.equals(source, target)) {
        throw FileSystemException(
          'The export directory is inside a directory it copies',
          source,
        );
      }
    }
    for (final relative in relativeFilesToExport) {
      final parts = relative.split('/');
      _copy(p.joinAll([base, ...parts]), p.joinAll([target, ...parts]));
    }
    ReleaseArtifactSource movedArtifact(ReleaseArtifactSource artifact) =>
        ReleaseArtifactSource(
          path: moved(artifact.path),
          packaging: artifact.packaging,
          zipName: artifact.zipName,
          entry: artifact.entry,
          name: artifact.name,
          arch: artifact.arch,
          platform: artifact.platform,
          canSideload: artifact.canSideload,
          podfileLockHash: artifact.podfileLockHash,
          packageResolvedHash: artifact.packageResolvedHash,
          nativePluginsHash: artifact.nativePluginsHash,
        );
    final exported = ReleaseManifest(
      file: File(p.join(target, p.basename(file.path))),
      root: '.',
      appId: appId,
      flavor: flavor,
      target: this.target,
      releaseType: releaseType,
      releaseVersion: releaseVersion,
      flutterRevision: flutterRevision,
      flutterVersion: flutterVersion,
      shorebirdVersion: shorebirdVersion,
      metadata: metadata,
      artifacts: artifacts.map(movedArtifact).toList(),
      supplement: switch (supplement) {
        null => null,
        final supplement => movedArtifact(supplement),
      },
      supplementSha256: supplementSha256,
      signing: signing,
      symbols: [
        for (final entry in symbols)
          (arch: entry.arch, path: moved(entry.path), sha256: entry.sha256),
      ],
      dartCode: dartCode,
      buildRunId: buildRunId,
      postReleaseInstructions: postReleaseInstructions,
    )..write();
    return exported;
  }

  /// Copies the file, link or directory at [from] to [to], creating [to]'s
  /// parents. Links are copied as links, not followed.
  static void _copy(String from, String to) {
    Directory(p.dirname(to)).createSync(recursive: true);
    switch (FileSystemEntity.typeSync(from, followLinks: false)) {
      case FileSystemEntityType.link:
        Link(to).createSync(Link(from).targetSync());
      case FileSystemEntityType.directory:
        Directory(to).createSync();
        for (final entity in Directory(from).listSync(followLinks: false)) {
          _copy(entity.path, p.join(to, p.basename(entity.path)));
        }
      case FileSystemEntityType.file:
        File(from).copySync(to);
      case FileSystemEntityType.notFound:
      case FileSystemEntityType.pipe:
      case FileSystemEntityType.unixDomainSock:
        throw FileSystemException('Not a file or directory', from);
    }
  }

  /// The command that builds a release of this platform without publishing
  /// it. Which options the release was built with isn't recorded, so
  /// messages that suggest it say to add the same options.
  String get rebuildCommand =>
      'shorebird release ${releaseType.cliName} --no-upload';

  static const _mayChange =
      'Part of the build: may be re-signed or replaced at this path before '
      'publishing.';
  static const _mustNotChange =
      'Written by Shorebird when the release was built: must not change.';

  Json _describe(ReleaseArtifactSource artifact, {required String changes}) => {
    'path': _relative(artifact.path),
    'changes': changes,
    'packaging': artifact.packaging.jsonName,
    'entry': artifact.entry,
    'zip_name': artifact.zipName,
    'name': artifact.name,
    'arch': artifact.arch,
    'can_sideload': artifact.canSideload,
    'podfile_lock_hash': artifact.podfileLockHash,
    'package_resolved_hash': artifact.packageResolvedHash,
    'native_plugins_hash': artifact.nativePluginsHash,
  };

  /// This manifest as JSON. The first fields are for a person who opens it.
  Json toJson() {
    final manifestPath = _relative(file.path);
    final where = root == defaultRoot
        ? 'In the project directory'
        : 'In the directory this manifest is in';
    final release =
        'release $releaseVersion (${releaseType.cliName}) of Shorebird app '
        '$appId';
    return {
      'about':
          'A Shorebird release manifest, written by `$rebuildCommand`: '
          '$release, built but not yet published to Shorebird. It lists the '
          'files that are published, where the build left them.',
      'to_publish':
          '$where, run: shorebird release --upload-from $manifestPath',
      'files_to_sign': relativeFilesToSign,
      're_signing':
          'You may re-sign or replace the files_to_sign before publishing: put '
          'each back at the same path. Every other file listed must not '
          'change.',
      'format_version': formatVersion,
      'root': root,
      'app_id': appId,
      'flavor': flavor,
      'target': target,
      'release_type': releaseType.cliName,
      'release_version': releaseVersion,
      'flutter_revision': flutterRevision,
      'flutter_version': flutterVersion,
      'shorebird_version': shorebirdVersion,
      'build_run_id': buildRunId,
      'patch_signing': signing.toJson(),
      'dart_code': dartCode,
      'artifacts': [
        for (final artifact in artifacts)
          _describe(artifact, changes: _mayChange),
      ],
      'supplement': switch (supplement) {
        null => null,
        final supplement => {
          ..._describe(supplement, changes: _mustNotChange),
          'sha256': supplementSha256,
        },
      },
      'symbols': [
        for (final entry in symbols)
          {
            'arch': entry.arch,
            'path': _relative(entry.path),
            'changes': _mustNotChange,
            'sha256': entry.sha256,
          },
      ],
      'post_release_instructions': postReleaseInstructions,
      'metadata': metadata,
    };
  }

  /// Writes this manifest to [file], replacing any manifest there.
  void write() {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n',
    );
  }

  /// The manifest [path] names: [path] itself, or, if it is a directory,
  /// the one manifest in it (such as a directory a build was carried to)
  /// or else in its `build/shorebird/` (a project).
  ///
  /// Throws a [ReleaseManifestException] if a directory holds no manifest,
  /// or several.
  static File find(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) return File(path);
    // Only release manifests: a project has other .json files
    // (firebase.json, package.json, ...).
    bool isManifest(File file) {
      try {
        final json = jsonDecode(file.readAsStringSync());
        return json is Json &&
            json.containsKey('format_version') &&
            json.containsKey('release_type');
      } on Exception {
        return false;
      }
    }

    List<File> manifestsIn(Directory directory) => directory.existsSync()
        ? (directory
              .listSync()
              .whereType<File>()
              .where((file) => p.extension(file.path) == '.json')
              .where(isManifest)
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path)))
        : const [];
    var found = manifestsIn(directory);
    if (found.isEmpty) {
      found = manifestsIn(
        Directory(p.join(directory.path, 'build', 'shorebird')),
      );
    }
    return switch (found) {
      [final manifest] => manifest,
      [] => throw ReleaseManifestException(
        '$path holds no release manifest, in it or in its build/shorebird/. '
        'Pass the .json file `shorebird release --no-upload` wrote, or the '
        'directory holding it.',
      ),
      _ => throw ReleaseManifestException(
        '$path holds ${found.length} release manifests '
        '(${found.map((file) => p.basename(file.path)).join(', ')}). Pass '
        'the one to publish.',
      ),
    };
  }

  /// Reads the manifest at [file].
  ///
  /// Throws a [ReleaseManifestException] if [file] isn't a release manifest
  /// this CLI can read. Doesn't look at the files it lists; see
  /// `ReleaseBuildCheck`.
  static ReleaseManifest read(File file) {
    if (!file.existsSync()) {
      throw ReleaseManifestException('No file at ${file.path}.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } on FormatException catch (error) {
      throw ReleaseManifestException(
        '${file.path} is not a release manifest (${error.message}). Pass the '
        '.json file `shorebird release --no-upload` wrote under '
        'build/shorebird/.',
      );
    }
    if (decoded is! Json || !decoded.containsKey('format_version')) {
      throw ReleaseManifestException(
        '${file.path} is not a release manifest. Pass the .json file '
        '`shorebird release --no-upload` wrote under build/shorebird/.',
      );
    }
    final manifest = decoded;
    try {
      final version = manifest['format_version'] as int;
      if (version > formatVersion) {
        throw ReleaseManifestException(
          '${file.path} was written by a newer Shorebird CLI (manifest '
          'format $version; this CLI reads up to $formatVersion). Run '
          '`shorebird upgrade` and try again.',
        );
      }
      final releaseTypeName = manifest['release_type'] as String;
      final releaseType = ReleaseType.values.firstWhere(
        (type) => type.cliName == releaseTypeName,
        orElse: () => throw ReleaseManifestException(
          '${file.path} is for an unknown platform "$releaseTypeName". Run '
          '`shorebird upgrade` and try again.',
        ),
      );
      final platform = releaseType.releasePlatform;
      final root = manifest['root'] as String;
      if (root.isEmpty ||
          !root.split('/').every((part) => part == '.' || part == '..')) {
        throw ReleaseManifestException(
          '${file.path} has root $root, which is not `.` or a directory '
          'above the manifest (such as `../..`).',
        );
      }
      final base = Directory(_resolve(file.absolute.parent, root));

      String resolvePath(Json json) {
        final path = json['path'] as String;
        if (!_isSafeRelativePath(path)) {
          throw ReleaseManifestException(
            '${file.path} lists $path, which is not a path inside the '
            'directory it is relative to.',
          );
        }
        return _resolve(base, path);
      }

      ReleaseArtifactSource readArtifact(Json json) {
        final packagingName = json['packaging'] as String;
        final packaging = ReleaseArtifactPackaging.values.firstWhere(
          (value) => value.jsonName == packagingName,
          orElse: () => throw ReleaseManifestException(
            '${file.path} lists an artifact packaged as "$packagingName", '
            'which this CLI does not know. Run `shorebird upgrade` and try '
            'again.',
          ),
        );
        final entry = json['entry'] as String?;
        if (packaging == ReleaseArtifactPackaging.zipEntry && entry == null) {
          throw ReleaseManifestException(
            '${file.path} lists ${json['name']} as an entry of an archive, '
            'but not which entry.',
          );
        }
        final zipName = json['zip_name'] as String?;
        // The zip is written to staging under this name.
        if (zipName != null &&
            (!_isSafeRelativePath(zipName) || zipName.contains('/'))) {
          throw ReleaseManifestException(
            '${file.path} lists the zip name $zipName, which is not a plain '
            'file name.',
          );
        }
        return ReleaseArtifactSource(
          path: resolvePath(json),
          packaging: packaging,
          zipName: zipName,
          entry: entry,
          name: json['name'] as String,
          arch: json['arch'] as String,
          platform: platform,
          canSideload: json['can_sideload'] as bool,
          podfileLockHash: json['podfile_lock_hash'] as String?,
          packageResolvedHash: json['package_resolved_hash'] as String?,
          nativePluginsHash: json['native_plugins_hash'] as String?,
        );
      }

      final artifacts = [
        for (final artifact in manifest['artifacts'] as List<dynamic>)
          readArtifact(artifact as Json),
      ];
      if (artifacts.isEmpty) {
        throw ReleaseManifestException(
          '${file.path} lists no artifacts. Build the release again.',
        );
      }
      // The arch is sent to the server as is, so only one Shorebird knows.
      final knownArchs = {for (final arch in Arch.values) arch.arch};
      final symbols = <ReleaseManifestSymbols>[];
      for (final entry in manifest['symbols'] as List<dynamic>) {
        final json = entry as Json;
        final arch = json['arch'] as String;
        if (!knownArchs.contains(arch)) {
          throw ReleaseManifestException(
            '${file.path} lists symbols for an unknown architecture "$arch". '
            'Run `shorebird upgrade` and try again.',
          );
        }
        symbols.add((
          arch: arch,
          path: resolvePath(json),
          sha256: json['sha256'] as String?,
        ));
      }
      final supplementJson = manifest['supplement'] as Json?;
      return ReleaseManifest(
        file: file,
        root: root,
        appId: manifest['app_id'] as String,
        flavor: manifest['flavor'] as String?,
        target: manifest['target'] as String?,
        releaseType: releaseType,
        releaseVersion: manifest['release_version'] as String,
        flutterRevision: manifest['flutter_revision'] as String,
        flutterVersion: manifest['flutter_version'] as String?,
        shorebirdVersion: manifest['shorebird_version'] as String,
        buildRunId: manifest['build_run_id'] as int?,
        signing: ArtifactSigningRequest.fromJson(
          manifest['patch_signing'] as Json,
        ),
        dartCode: (manifest['dart_code'] as Json).cast<String, String>(),
        artifacts: artifacts,
        supplement: supplementJson == null
            ? null
            : readArtifact(supplementJson),
        supplementSha256: supplementJson?['sha256'] as String?,
        symbols: symbols,
        postReleaseInstructions:
            manifest['post_release_instructions'] as String?,
        metadata: manifest['metadata'] as Json?,
      );
    } on ReleaseManifestException {
      rethrow;
    } on Object catch (error) {
      // A field missing or of the wrong type.
      throw ReleaseManifestException(
        '${file.path} could not be read as a release manifest ($error). '
        'Build the release again.',
      );
    }
  }

  /// Whether [path] is a relative, `/`-separated path that stays inside the
  /// directory it is resolved against: no root, no `..`, no `.` or empty
  /// segments.
  static bool _isSafeRelativePath(String path) {
    if (path.contains(r'\') || p.isAbsolute(path)) return false;
    // Split by hand: p.split drops empty segments, which would hide `a//b`
    // and a leading `/`.
    return path
        .split('/')
        .every(
          (segment) => segment.isNotEmpty && segment != '.' && segment != '..',
        );
  }

  /// The SHA-256 of [file]'s contents.
  static Future<String> sha256OfFile(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  /// A SHA-256 of the directory at [directory]: of each file's path (relative
  /// to it) and contents, in path order, so a file added, removed, renamed or
  /// changed changes it.
  static Future<String> sha256OfDirectory(Directory directory) async {
    final files =
        directory
            .listSync(recursive: true)
            .whereType<File>()
            .map(
              (file) => (
                path: p
                    .split(p.relative(file.path, from: directory.path))
                    .join('/'),
                file: file,
              ),
            )
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    final listing = StringBuffer();
    for (final entry in files) {
      listing.writeln('${await sha256OfFile(entry.file)}  ${entry.path}');
    }
    return sha256.convert(utf8.encode(listing.toString())).toString();
  }
}

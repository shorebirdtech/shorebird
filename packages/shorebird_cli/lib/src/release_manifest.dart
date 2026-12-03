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
typedef ReleaseManifestSymbols = ({String arch, String path, String sha256});

/// {@template release_manifest}
/// A release that was built, as `shorebird release` publishes it: a small
/// JSON file under `build/shorebird/` that points at the files the build
/// left (where Flutter left them, and Shorebird's own files beside the
/// manifest), with everything known when it was built.
///
/// `shorebird release` writes one for each platform it builds and publishes
/// from it. With `--no-upload` it stops once the manifest is written, and
/// `shorebird release --bundle <manifest>` publishes it later, from the same
/// project directory (or a copy of it).
///
/// Paths are relative to the project, which is two directories above the
/// manifest. [formatVersion] is the stable contract between the CLI that
/// writes a manifest and the one that reads it.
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
    required this.metadata,
    required this.artifacts,
    required this.signing,
    required this.dartCode,
    this.flutterVersion,
    this.flavor,
    this.target,
    this.supplement,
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

  /// The manifest file. Paths in it are relative to [projectRoot].
  final File file;

  /// The project the build was made in: two directories above [file].
  Directory get projectRoot => file.absolute.parent.parent.parent;

  /// The directory beside [file] holding the files Shorebird wrote for this
  /// build (copies of each architecture's compiled Dart code, symbol
  /// indexes, the supplement).
  Directory get extrasDirectory => extrasDirectoryFor(file);

  /// The [extrasDirectory] of the manifest at [file].
  static Directory extrasDirectoryFor(File file) =>
      Directory(p.withoutExtension(file.absolute.path));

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

  /// The release metadata sent when the release is marked active.
  final Json metadata;

  /// The artifacts to upload.
  final List<ReleaseArtifactSource> artifacts;

  /// The supplement artifact (e.g. obfuscation map), if the build made one.
  final ReleaseArtifactSource? supplement;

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
    signing: signing,
    symbols: symbols,
    dartCode: dartCode,
    buildRunId: id,
    postReleaseInstructions: postReleaseInstructions,
  );

  /// [path], relative to [projectRoot] and `/`-separated.
  String _relative(String path) =>
      p.split(p.relative(path, from: projectRoot.path)).join('/');

  /// [path], as stored in a manifest, resolved against the project at
  /// [projectRoot].
  static String _resolve(Directory projectRoot, String path) =>
      p.normalize(p.joinAll([projectRoot.path, ...path.split('/')]));

  Json _describe(ReleaseArtifactSource artifact) => {
    'path': _relative(artifact.path),
    'packaging': artifact.packaging.jsonName,
    'zip_name': artifact.zipName,
    'name': artifact.name,
    'arch': artifact.arch,
    'can_sideload': artifact.canSideload,
    'podfile_lock_hash': artifact.podfileLockHash,
    'sha256': artifact.sha256,
  };

  /// This manifest as JSON.
  Json toJson() => {
    'format_version': formatVersion,
    'app_id': appId,
    'flavor': flavor,
    'target': target,
    'release_type': releaseType.cliName,
    'release_version': releaseVersion,
    'flutter_revision': flutterRevision,
    'flutter_version': flutterVersion,
    'shorebird_version': shorebirdVersion,
    'build_run_id': buildRunId,
    'signing': signing.toJson(),
    'dart_code': dartCode,
    'artifacts': [for (final artifact in artifacts) _describe(artifact)],
    'supplement': supplement == null ? null : _describe(supplement!),
    'symbols': [
      for (final entry in symbols)
        {
          'arch': entry.arch,
          'path': _relative(entry.path),
          'sha256': entry.sha256,
        },
    ],
    'post_release_instructions': postReleaseInstructions,
    'metadata': metadata,
  };

  /// Writes this manifest to [file], replacing any manifest there.
  void write() {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n',
    );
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
      final projectRoot = file.absolute.parent.parent.parent;

      String resolvePath(Json json) {
        final path = json['path'] as String;
        if (!_isSafeRelativePath(path)) {
          throw ReleaseManifestException(
            '${file.path} lists $path, which is not a path inside the '
            'project.',
          );
        }
        return _resolve(projectRoot, path);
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
          name: json['name'] as String,
          arch: json['arch'] as String,
          platform: platform,
          canSideload: json['can_sideload'] as bool,
          podfileLockHash: json['podfile_lock_hash'] as String?,
          sha256: json['sha256'] as String?,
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
          sha256: json['sha256'] as String,
        ));
      }
      final supplementJson = manifest['supplement'] as Json?;
      return ReleaseManifest(
        file: file,
        appId: manifest['app_id'] as String,
        flavor: manifest['flavor'] as String?,
        target: manifest['target'] as String?,
        releaseType: releaseType,
        releaseVersion: manifest['release_version'] as String,
        flutterRevision: manifest['flutter_revision'] as String,
        flutterVersion: manifest['flutter_version'] as String?,
        shorebirdVersion: manifest['shorebird_version'] as String,
        buildRunId: manifest['build_run_id'] as int?,
        signing: ArtifactSigningRequest.fromJson(manifest['signing'] as Json),
        dartCode: (manifest['dart_code'] as Json).cast<String, String>(),
        artifacts: artifacts,
        supplement: supplementJson == null
            ? null
            : readArtifact(supplementJson),
        symbols: symbols,
        postReleaseInstructions:
            manifest['post_release_instructions'] as String?,
        metadata: manifest['metadata'] as Json,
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

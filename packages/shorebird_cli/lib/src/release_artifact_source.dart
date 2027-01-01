import 'package:equatable/equatable.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// How a [ReleaseArtifactSource] becomes the file that is uploaded.
enum ReleaseArtifactPackaging {
  /// Uploaded as is.
  file('file'),

  /// A directory, zipped.
  zip('zip'),

  /// An .xcarchive, zipped without its .dylib files.
  xcarchive('xcarchive'),

  /// A macOS .app, archived with `ditto` so its symbolic links and extended
  /// attributes survive.
  ditto('ditto'),

  /// The file [ReleaseArtifactSource.entry] inside the zip archive at
  /// [ReleaseArtifactSource.path] (e.g. an architecture's libapp.so in an
  /// .aab), extracted when it is uploaded. So it is always taken from the
  /// archive as it is then, re-signed or replaced included, and nothing is
  /// copied out of the build before.
  zipEntry('zip_entry');

  const ReleaseArtifactPackaging(this.jsonName);

  /// The name of this packaging in a release manifest.
  final String jsonName;
}

/// {@template release_artifact_source}
/// One artifact of a release as the build left it: a file or directory, how
/// it is packaged for upload, and what the server is told about it.
/// {@endtemplate}
class ReleaseArtifactSource extends Equatable {
  /// {@macro release_artifact_source}
  const ReleaseArtifactSource({
    required this.path,
    required this.name,
    required this.arch,
    required this.platform,
    required this.canSideload,
    this.packaging = ReleaseArtifactPackaging.file,
    this.zipName,
    this.entry,
    this.podfileLockHash,
    this.packageResolvedHash,
    this.nativePluginsHash,
  });

  /// The absolute path of the file or directory.
  final String path;

  /// The artifact's name in log and error messages.
  final String name;

  /// The artifact's arch on the server (e.g. `aab`, `aarch64`).
  final String arch;

  /// The platform of the release the artifact belongs to.
  final ReleasePlatform platform;

  /// Whether the artifact can be installed on a device as is.
  final bool canSideload;

  /// How [path] becomes the file that is uploaded.
  final ReleaseArtifactPackaging packaging;

  /// The name of the zip [ReleaseArtifactPackaging.zip] makes, without its
  /// extension, if not the directory's name.
  final String? zipName;

  /// For [ReleaseArtifactPackaging.zipEntry], the name of the entry in the
  /// archive at [path] that is uploaded (e.g. `base/lib/arm64-v8a/libapp.so`).
  final String? entry;

  /// The hash of the Podfile.lock the release was built with, if any.
  final String? podfileLockHash;

  /// The hash of the pins in the Swift Package Manager Package.resolved, if
  /// present and relevant.
  final String? packageResolvedHash;

  /// The hash of the Flutter plugins with native code and their versions, if
  /// relevant.
  final String? nativePluginsHash;

  @override
  List<Object?> get props => [
    path,
    name,
    arch,
    platform,
    canSideload,
    packaging,
    zipName,
    entry,
    podfileLockHash,
    packageResolvedHash,
    nativePluginsHash,
  ];
}

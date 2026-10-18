import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/artifact_signing.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template release_artifact}
/// An artifact contains metadata about the contents of a specific
/// release for a specific platform and architecture.
/// {@endtemplate}
@immutable
class ReleaseArtifact {
  /// {@macro release_artifact}
  const ReleaseArtifact({
    required this.id,
    required this.releaseId,
    required this.arch,
    required this.platform,
    required this.hash,
    required this.size,
    required this.url,
    required this.canSideload,
    this.podfileLockHash,
    this.packageResolvedHash,
    this.pluginSwiftPackageHash,
    this.signing,
  });

  /// Converts a `Map<String, dynamic>` to a [ReleaseArtifact].
  factory ReleaseArtifact.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'ReleaseArtifact',
      json,
      () => ReleaseArtifact(
        id: json['id'] as int,
        releaseId: json['release_id'] as int,
        arch: json['arch'] as String,
        platform: ReleasePlatform.fromJson(json['platform'] as String),
        hash: json['hash'] as String,
        size: json['size'] as int,
        url: json['url'] as String,
        podfileLockHash: json['podfile_lock_hash'] as String?,
        packageResolvedHash: json['package_resolved_hash'] as String?,
        pluginSwiftPackageHash: json['plugin_swift_package_hash'] as String?,
        canSideload: json['can_sideload'] as bool,
        signing: ArtifactSigning.maybeFromJson(
          json['signing'] as Map<String, dynamic>?,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static ReleaseArtifact? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return ReleaseArtifact.fromJson(json);
  }

  /// The ID of the artifact.
  final int id;

  /// The ID of the release.
  final int releaseId;

  /// The arch of the artifact.
  final String arch;

  /// The platform of the artifact.
  final ReleasePlatform platform;

  /// The hash of the artifact.
  final String hash;

  /// The size of the artifact in bytes.
  final int size;

  /// The url of the artifact.
  final String url;

  /// sha256 of the CocoaPods Podfile.lock used to create the artifact (iOS
  /// and macOS only).
  final String? podfileLockHash;

  /// sha256 of the pins in the Swift Package Manager Package.resolved used to
  /// create the artifact, or `none` if there was no Package.resolved (iOS and
  /// macOS only).
  final String? packageResolvedHash;

  /// sha256 of the Swift package Flutter generates for the app's Swift
  /// Package Manager plugins
  /// (FlutterGeneratedPluginSwiftPackage/Package.swift, with each plugin path
  /// reduced to its last component, which names the plugin and its version),
  /// or `none` if there was none (iOS and macOS only).
  final String? pluginSwiftPackageHash;

  /// Whether the artifact can be sideloaded onto a device.
  final bool canSideload;

  /// How the artifact's binary is signed. Absent for an artifact
  /// uploaded before the CLI reported it, which is unsigned or signed
  /// with a key the server never saw.
  final ArtifactSigning? signing;

  /// Converts a [ReleaseArtifact] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'release_id': releaseId,
      'arch': arch,
      'platform': platform.toJson(),
      'hash': hash,
      'size': size,
      'url': url,
      'podfile_lock_hash': ?podfileLockHash,
      'package_resolved_hash': ?packageResolvedHash,
      'plugin_swift_package_hash': ?pluginSwiftPackageHash,
      'can_sideload': canSideload,
      'signing': ?signing?.toJson(),
    };
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    releaseId,
    arch,
    platform,
    hash,
    size,
    url,
    podfileLockHash,
    packageResolvedHash,
    pluginSwiftPackageHash,
    canSideload,
    signing,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ReleaseArtifact &&
        id == other.id &&
        releaseId == other.releaseId &&
        arch == other.arch &&
        platform == other.platform &&
        hash == other.hash &&
        size == other.size &&
        url == other.url &&
        podfileLockHash == other.podfileLockHash &&
        packageResolvedHash == other.packageResolvedHash &&
        pluginSwiftPackageHash == other.pluginSwiftPackageHash &&
        canSideload == other.canSideload &&
        signing == other.signing;
  }
}

import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/messages/artifact_signing_request.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template create_release_artifact_request}
/// Metadata for a new release artifact. POST to
/// /apps/{appId}/releases/{releaseId}/artifacts and use the
/// returned signed upload URL to upload the artifact bytes
/// separately.
/// {@endtemplate}
@immutable
class CreateReleaseArtifactRequest {
  /// {@macro create_release_artifact_request}
  const CreateReleaseArtifactRequest({
    required this.arch,
    required this.platform,
    required this.hash,
    required this.filename,
    required this.size,
    this.canSideload,
    this.podfileLockHash,
    this.packageResolvedHash,
    this.pluginSwiftPackageHash,
    this.signing,
  });

  /// Converts a `Map<String, dynamic>` to a [CreateReleaseArtifactRequest].
  factory CreateReleaseArtifactRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CreateReleaseArtifactRequest',
      json,
      () => CreateReleaseArtifactRequest(
        arch: json['arch'] as String,
        platform: ReleasePlatform.fromJson(json['platform'] as String),
        hash: json['hash'] as String,
        filename: json['filename'] as String,
        canSideload: json['can_sideload'] as bool?,
        size: json['size'] as int,
        podfileLockHash: json['podfile_lock_hash'] as String?,
        packageResolvedHash: json['package_resolved_hash'] as String?,
        pluginSwiftPackageHash: json['plugin_swift_package_hash'] as String?,
        signing: ArtifactSigningRequest.maybeFromJson(
          json['signing'] as Map<String, dynamic>?,
        ),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreateReleaseArtifactRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CreateReleaseArtifactRequest.fromJson(json);
  }

  /// The arch of the artifact.
  final String arch;

  /// The platform of the artifact.
  final ReleasePlatform platform;

  /// The hash of the artifact.
  final String hash;

  /// The name of the file.
  final String filename;

  /// Whether the artifact can installed and run on a device/emulator as-is.
  final bool? canSideload;

  /// The size of the artifact in bytes.
  final int size;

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

  /// How the CLI signed the artifact's binary. Older CLIs omit it.
  /// In a multipart/form-data body it is one field holding the
  /// JSON-encoded object.
  final ArtifactSigningRequest? signing;

  /// Converts a [CreateReleaseArtifactRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'arch': arch,
      'platform': platform.toJson(),
      'hash': hash,
      'filename': filename,
      'can_sideload': ?canSideload,
      'size': size,
      'podfile_lock_hash': ?podfileLockHash,
      'package_resolved_hash': ?packageResolvedHash,
      'plugin_swift_package_hash': ?pluginSwiftPackageHash,
      'signing': ?signing?.toJson(),
    };
  }

  @override
  int get hashCode => Object.hashAll([
    arch,
    platform,
    hash,
    filename,
    canSideload,
    size,
    podfileLockHash,
    packageResolvedHash,
    pluginSwiftPackageHash,
    signing,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreateReleaseArtifactRequest &&
        arch == other.arch &&
        platform == other.platform &&
        hash == other.hash &&
        filename == other.filename &&
        canSideload == other.canSideload &&
        size == other.size &&
        podfileLockHash == other.podfileLockHash &&
        packageResolvedHash == other.packageResolvedHash &&
        pluginSwiftPackageHash == other.pluginSwiftPackageHash &&
        signing == other.signing;
  }
}

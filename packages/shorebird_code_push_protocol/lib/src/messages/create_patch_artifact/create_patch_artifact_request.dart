import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';
import 'package:shorebird_code_push_protocol/src/models/release_platform.dart';

/// {@template create_patch_artifact_request}
/// Metadata for a new patch artifact. POST to
/// /apps/{appId}/patches/{patchId}/artifacts and use the returned
/// signed upload URL to upload the artifact bytes separately.
/// {@endtemplate}
@immutable
class CreatePatchArtifactRequest {
  /// {@macro create_patch_artifact_request}
  const CreatePatchArtifactRequest({
    required this.arch,
    required this.platform,
    required this.hash,
    required this.size,
    this.hashSignature,
    this.podfileLockHash,
    this.packageResolvedHash,
    this.pluginSwiftPackageHash,
  });

  /// Converts a `Map<String, dynamic>` to a [CreatePatchArtifactRequest].
  factory CreatePatchArtifactRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'CreatePatchArtifactRequest',
      json,
      () => CreatePatchArtifactRequest(
        arch: json['arch'] as String,
        platform: ReleasePlatform.fromJson(json['platform'] as String),
        hash: json['hash'] as String,
        hashSignature: json['hash_signature'] as String?,
        podfileLockHash: json['podfile_lock_hash'] as String?,
        packageResolvedHash: json['package_resolved_hash'] as String?,
        pluginSwiftPackageHash: json['plugin_swift_package_hash'] as String?,
        size: json['size'] as int,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreatePatchArtifactRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return CreatePatchArtifactRequest.fromJson(json);
  }

  /// The arch of the artifact.
  final String arch;

  /// The platform of the artifact.
  final ReleasePlatform platform;

  /// The hash of the artifact.
  final String hash;

  /// The signature of the [hash], for a release whose binary embeds the
  /// customer's own key. Null for an unsigned patch. Refused (400) for a
  /// release whose binary embeds a managed key: the server signs those
  /// patches itself, and fails the request rather than store an unsigned one.
  final String? hashSignature;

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

  /// The size of the artifact in bytes.
  final int size;

  /// Converts a [CreatePatchArtifactRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'arch': arch,
      'platform': platform.toJson(),
      'hash': hash,
      'hash_signature': ?hashSignature,
      'podfile_lock_hash': ?podfileLockHash,
      'package_resolved_hash': ?packageResolvedHash,
      'plugin_swift_package_hash': ?pluginSwiftPackageHash,
      'size': size,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    arch,
    platform,
    hash,
    hashSignature,
    podfileLockHash,
    packageResolvedHash,
    pluginSwiftPackageHash,
    size,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreatePatchArtifactRequest &&
        arch == other.arch &&
        platform == other.platform &&
        hash == other.hash &&
        hashSignature == other.hashSignature &&
        podfileLockHash == other.podfileLockHash &&
        packageResolvedHash == other.packageResolvedHash &&
        pluginSwiftPackageHash == other.pluginSwiftPackageHash &&
        size == other.size;
  }
}

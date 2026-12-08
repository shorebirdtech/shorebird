import 'package:equatable/equatable.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:shorebird_cli/src/metadata/build_environment_metadata.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

part 'create_patch_metadata.g.dart';

/// {@template create_patch_metadata}
/// Information about a patch, used for debugging purposes.
///
/// Collection of this information is done to help Shorebird users debug any
/// later failures in their builds.
///
/// We do not collect Personally Identifying Information (e.g. no paths,
/// argument lists, etc.) in accordance with our privacy policy:
/// https://shorebird.dev/privacy/
/// {@endtemplate}
@JsonSerializable()
class CreatePatchMetadata extends Equatable {
  /// {@macro create_patch_metadata}
  const CreatePatchMetadata({
    required this.releasePlatform,
    required this.usedIgnoreAssetChangesFlag,
    required this.hasAssetChanges,
    required this.usedIgnoreNativeChangesFlag,
    required this.hasNativeChanges,
    required this.inferredReleaseVersion,
    required this.environment,
    required this.isSigned,
    this.usedDefaultTrack = false,
    this.linkPercentage,
    this.linkMetadata,
    this.buildTraceSummary,
    this.attemptedAssetBytes,
    this.nativeDiffSummary,
  });

  // coverage:ignore-start
  /// Creates a [CreatePatchMetadata] with overridable default values for
  /// testing purposes.
  factory CreatePatchMetadata.forTest({
    ReleasePlatform releasePlatform = ReleasePlatform.android,
    bool usedIgnoreAssetChangesFlag = false,
    bool hasAssetChanges = false,
    bool usedIgnoreNativeChangesFlag = false,
    bool hasNativeChanges = false,
    bool inferredReleaseVersion = false,
    bool isSigned = false,
    bool usedDefaultTrack = false,
    double? linkPercentage,
    Json? linkMetadata,
    Json? buildTraceSummary,
    int? attemptedAssetBytes,
    Json? nativeDiffSummary,
    BuildEnvironmentMetadata? environment,
  }) => CreatePatchMetadata(
    releasePlatform: releasePlatform,
    usedIgnoreAssetChangesFlag: usedIgnoreAssetChangesFlag,
    hasAssetChanges: hasAssetChanges,
    usedIgnoreNativeChangesFlag: usedIgnoreNativeChangesFlag,
    hasNativeChanges: hasNativeChanges,
    isSigned: isSigned,
    usedDefaultTrack: usedDefaultTrack,
    inferredReleaseVersion: inferredReleaseVersion,
    linkPercentage: linkPercentage,
    linkMetadata: linkMetadata,
    buildTraceSummary: buildTraceSummary,
    attemptedAssetBytes: attemptedAssetBytes,
    nativeDiffSummary: nativeDiffSummary,
    environment: environment ?? BuildEnvironmentMetadata.forTest(),
  );
  // coverage:ignore-end

  /// Converts a `Map<String, dynamic>` to a [CreatePatchMetadata]
  factory CreatePatchMetadata.fromJson(Map<String, dynamic> json) =>
      _$CreatePatchMetadataFromJson(json);

  /// Converts a [CreatePatchMetadata] to a `Map<String, dynamic>`
  Map<String, dynamic> toJson() => _$CreatePatchMetadataToJson(this);

  /// Returns a copy of this [CreatePatchMetadata] with the given fields
  /// replaced by the new values.
  CreatePatchMetadata copyWith({
    ReleasePlatform? releasePlatform,
    bool? usedIgnoreAssetChangesFlag,
    bool? hasAssetChanges,
    bool? usedIgnoreNativeChangesFlag,
    bool? hasNativeChanges,
    bool? inferredReleaseVersion,
    bool? isSigned,
    bool? usedDefaultTrack,
    double? linkPercentage,
    Json? linkMetadata,
    Json? buildTraceSummary,
    int? attemptedAssetBytes,
    Json? nativeDiffSummary,
    BuildEnvironmentMetadata? environment,
  }) => CreatePatchMetadata(
    releasePlatform: releasePlatform ?? this.releasePlatform,
    usedIgnoreAssetChangesFlag:
        usedIgnoreAssetChangesFlag ?? this.usedIgnoreAssetChangesFlag,
    hasAssetChanges: hasAssetChanges ?? this.hasAssetChanges,
    usedIgnoreNativeChangesFlag:
        usedIgnoreNativeChangesFlag ?? this.usedIgnoreNativeChangesFlag,
    hasNativeChanges: hasNativeChanges ?? this.hasNativeChanges,
    inferredReleaseVersion:
        inferredReleaseVersion ?? this.inferredReleaseVersion,
    isSigned: isSigned ?? this.isSigned,
    usedDefaultTrack: usedDefaultTrack ?? this.usedDefaultTrack,
    linkPercentage: linkPercentage ?? this.linkPercentage,
    linkMetadata: linkMetadata ?? this.linkMetadata,
    buildTraceSummary: buildTraceSummary ?? this.buildTraceSummary,
    attemptedAssetBytes: attemptedAssetBytes ?? this.attemptedAssetBytes,
    nativeDiffSummary: nativeDiffSummary ?? this.nativeDiffSummary,
    environment: environment ?? this.environment,
  );

  /// The platform for which the patch was created.
  final ReleasePlatform releasePlatform;

  /// Whether the `--allow-asset-diffs` flag was used.
  ///
  /// Reason: this helps us understand how often prevalent the need to ignore
  /// asset changes is.
  final bool usedIgnoreAssetChangesFlag;

  /// Whether asset changes were detected in the patch.
  ///
  /// Reason: shorebird does not support asset changes in patches, and knowing
  /// that asset changes were detected can help explain unexpected behavior in
  /// a patch.
  final bool hasAssetChanges;

  /// Whether the `--allow-native-diffs` flag was used.
  ///
  /// Reason: this helps us understand how often prevalent the need to ignore
  /// native code changes is.
  final bool usedIgnoreNativeChangesFlag;

  /// Whether native code changes were detected in the patch.
  ///
  /// Reason: shorebird does not support native code changes in patches, and
  /// knowing that native code changes were detected can help explain unexpected
  /// behavior in a patch.
  final bool hasNativeChanges;

  /// Whether the release version had to be inferred by Shorebird because
  /// it was not explicitly specified via the --release-version flag.
  final bool inferredReleaseVersion;

  /// The percentage of code that was linked in the patch.
  /// Generally, the higher the percentage, the better the patch performance
  /// since more code will be run on the CPU as opposed to the simulator.
  /// Note: link percentage is currently only available for iOS patches.
  final double? linkPercentage;

  /// Metadata from the linker, if available.
  final Json? linkMetadata;

  /// Whether the patch was signed.
  ///
  /// Reason: this helps us understand how often users are signing their
  /// patches, and helps us provide better support for users who encounter
  /// issues.
  final bool isSigned;

  /// Whether the patch went to the stable track only because no --track was
  /// given and the CLI could not ask for one.
  ///
  /// Reason: that default is deprecated; this counts who still relies on it
  /// before it becomes an error.
  final bool usedDefaultTrack;

  /// Properties about the environment in which the patch was created.
  ///
  /// Reason: see [BuildEnvironmentMetadata].
  final BuildEnvironmentMetadata environment;

  /// Privacy-safe aggregate timings from the Flutter build, produced by
  /// `BuildTraceSummary.toJson()`. Shape: integer millisecond counters +
  /// small categorical fields; see `BuildTraceSummary` for the schema.
  /// Null when no trace was captured (older Flutter pin, user opted out,
  /// trace file malformed). Stored as [Json] here to avoid this class
  /// having a compile-time dep on `BuildTraceSummary`'s type — the
  /// server consumes the blob as-is.
  final Json? buildTraceSummary;

  /// Total unique changed asset bytes planned for this patch, if any.
  final int? attemptedAssetBytes;

  /// Privacy-safe aggregate summary of Apple Mach-O native differences, if any.
  ///
  /// Contains only integer counts per `MachODifferenceKind.name`
  /// (`breaking_counts`, `safe_counts`) and booleans (`is_layout_noise_only`,
  /// `warned_only`). Never contains symbol names, C strings, section names,
  /// file paths, or binary bytes.
  final Json? nativeDiffSummary;

  @override
  List<Object?> get props => [
    releasePlatform,
    usedIgnoreAssetChangesFlag,
    hasAssetChanges,
    usedIgnoreNativeChangesFlag,
    hasNativeChanges,
    linkPercentage,
    linkMetadata,
    inferredReleaseVersion,
    usedDefaultTrack,
    isSigned,
    environment,
    buildTraceSummary,
    attemptedAssetBytes,
    nativeDiffSummary,
  ];
}

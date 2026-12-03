import 'package:pub_semver/pub_semver.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// Floor comparison for Flutter versions.
extension FlutterVersionFloor on Version {
  /// Whether this version meets the [floor].
  ///
  /// Shorebird cuts a side version of an upstream Flutter version by tagging
  /// it with an `sb` pre-release, so `3.32.6-sb.1` carries everything `3.32.6`
  /// carries. Semver sorts any pre-release below its release, which would
  /// refuse a side version at a floor its own upstream version clears.
  /// Upstream's own pre-releases (`3.32.6-0.1.pre`) really are earlier, so
  /// they keep falling below the floor.
  bool satisfiesFloor(Version floor) =>
      (_isSideVersion ? Version(major, minor, patch) : this) >= floor;

  bool get _isSideVersion => preRelease.isNotEmpty && preRelease.first == 'sb';
}

/// The minimum allowed Flutter version for Android releases.
///
/// Patches are not checked, so existing releases on older versions can still
/// be patched.
final minimumSupportedAndroidFlutterVersion = Version(3, 24, 0);

/// The minimum allowed Flutter version for iOS releases.
final minimumSupportedIosFlutterVersion = Version(3, 24, 0);

/// The minimum Flutter version an iOS release must have been built with to be
/// patched.
///
/// Patched iOS apps on Flutter 3.19.5 through 3.22.1 do not always run the
/// `catch` block after an exception is thrown.
final minimumPatchableIosFlutterVersion = Version(3, 22, 2);

/// The minimum allowed Flutter version for macOS releases and patches.
///
/// macOS code push support was introduced later than iOS and requires
/// Flutter engine changes that were first available in this version.
final minimumSupportedMacosFlutterVersion = Version(3, 27, 4);

/// The minimum allowed Flutter version for Linux releases and patches.
///
/// Linux code push support requires Flutter engine changes that were first
/// available in this version.
final minimumSupportedLinuxFlutterVersion = Version(3, 27, 4);

/// The minimum allowed Flutter version for Windows releases and patches.
///
/// Windows code push support requires Flutter engine changes that were first
/// available in this version.
final minimumSupportedWindowsFlutterVersion = Version(3, 32, 6);

/// The minimum Flutter version to release or patch a Windows app built for
/// arm64.
///
/// 3.47.9 is the first Shorebird Flutter whose windows-arm64 engine is built
/// by Shorebird (shorebirdtech/flutter#279), so it has the updater. Earlier
/// versions serve upstream Flutter's windows-arm64 engine, which builds and
/// runs but never checks for patches.
final minimumSupportedWindowsArm64FlutterVersion = Version(3, 47, 9);

/// The first Flutter version that builds an add-to-app module's
/// `--release-version` into its generated (bundled) shorebird.yaml
/// (shorebirdtech/flutter#333). With an earlier Flutter, a module release's
/// version must equal the version of the app that embeds it.
final minimumModuleReleaseVersionFlutterVersion = Version(3, 47, 9);

/// The minimum allowed Flutter version for a new release of [releaseType].
Version minimumReleaseFlutterVersion(ReleaseType releaseType) =>
    switch (releaseType) {
      ReleaseType.android ||
      ReleaseType.aar => minimumSupportedAndroidFlutterVersion,
      ReleaseType.ios ||
      ReleaseType.iosFramework => minimumSupportedIosFlutterVersion,
      ReleaseType.linux => minimumSupportedLinuxFlutterVersion,
      ReleaseType.macos => minimumSupportedMacosFlutterVersion,
      ReleaseType.windows => minimumSupportedWindowsFlutterVersion,
    };

/// Minimum Flutter version whose gen_snapshot supports
/// `--load-obfuscation-map`, which builds an obfuscated patch with the same
/// renamed identifiers as its release.
///
/// Only platforms where [patchesLinkAgainstRelease] need this: their patches
/// are linked against the release snapshot, so the names must match. Other
/// platforms' patches are complete snapshots and can be obfuscated
/// independently on any Flutter version.
final minimumObfuscationFlutterVersion = Version(3, 41, 2);

/// Whether patches for [platform] are linked against the release snapshot
/// (iOS, including iOS frameworks), so an obfuscated release on [platform]
/// requires [minimumObfuscationFlutterVersion].
bool patchesLinkAgainstRelease(ReleasePlatform platform) =>
    platform == ReleasePlatform.ios;

/// A Flutter support rule that combines a minimum version floor with an
/// allowlist of specific Shorebird-fork engine revisions below the floor
/// that also satisfy the rule.
///
/// Shorebird ships its own Flutter fork, and a single upstream Flutter
/// version can back multiple Shorebird-fork engine revisions. When a
/// feature first lands in a Shorebird-fork revision of version N before
/// upstream produces N+1, a pure min-version gate of N+1 would reject
/// users on those perfectly-good N revisions. The allowlist is a bridge
/// for exactly that window: list the engine revisions of version N that
/// include the feature, and once upstream produces N+1 the allowlist
/// stops mattering.
///
/// Append a hash to [allowedRevisions] every time Shorebird re-ships the
/// pre-floor Flutter version with the feature still included.
///
/// The reverse also happens: a feature lands in a re-cut of version N, so
/// the floor is N, and the earlier cuts of N that lack it are listed in
/// [excludedRevisions].
class FlutterSupportConstraint {
  /// Creates a constraint with the given [minVersion] floor and optional
  /// [allowedRevisions] bridge and [excludedRevisions].
  const FlutterSupportConstraint({
    required this.minVersion,
    this.allowedRevisions = const {},
    this.excludedRevisions = const {},
  });

  /// Minimum Flutter version that satisfies this constraint.
  final Version minVersion;

  /// Shorebird-fork engine revisions below [minVersion] that also satisfy
  /// this constraint.
  final Set<String> allowedRevisions;

  /// Shorebird-fork engine revisions at or above [minVersion] that don't
  /// satisfy this constraint: cuts of the floor version made before the
  /// feature landed.
  final Set<String> excludedRevisions;

  /// Whether the given [version]/[revision] pair satisfies this constraint.
  bool isSatisfiedBy({required Version version, required String revision}) =>
      !excludedRevisions.contains(revision) &&
      (version.satisfiesFloor(minVersion) ||
          allowedRevisions.contains(revision));
}

/// Flutter versions that include the fix for a bug where Android apps that
/// start secondary Flutter engines (such as via
/// `package:flutter_foreground_task`) could erroneously uninstall patches. See
/// https://docs.shorebird.dev/getting-started/flutter-version/#flutter-version-notes
///
/// The fix shipped in Shorebird's second Flutter 3.24.1 engine revision
/// (`a25b7cdfb9ef79f7d6dae48a6334a415f024a0a8`, Shorebird 1.3.1) and in
/// Flutter 3.24.2 onward.
final updaterPatchErrorFixConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 24, 2),
  allowedRevisions: {
    'a25b7cdfb9ef79f7d6dae48a6334a415f024a0a8',
  },
);

/// Flutter support for downloading the `patch-darwin-arm64.zip` artifact
/// on Apple Silicon. The arm64 upload was added in shorebirdtech/flutter#129
/// (merged 2026-04-09); the tip of `flutter_release/3.41.7` and every
/// subsequent release branch ships with it.
///
/// Pre-floor pins fall back to `patch-darwin-x64.zip`, which works on
/// Apple Silicon when Rosetta is installed.
final arm64PatchSupportConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 41, 7),
);

/// Flutter support for `flutter build --shorebird-trace=<path>` for emitting
/// Chrome Trace Event Format build traces.
///
/// Added in shorebirdtech/flutter#116, which shipped in
/// `flutter_release/3.41.7` and every subsequent release branch.
final buildTraceSupportConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 41, 7),
);

/// Flutter versions where the Android Gradle Plugin (AGP) is the entity
/// responsible for stripping `libapp.so` and emitting the matching
/// `libapp.so.sym` companion into the AAB's BUNDLE-METADATA.
///
/// Background: upstream Flutter PR
/// https://github.com/flutter/flutter/pull/181275 (merged 2026-01-26, first
/// shipped in 3.44) inverted the strip responsibility. Before 3.44, Flutter
/// stripped `libapp.so` itself before bundling. From 3.44 onward, Flutter
/// leaves debug symbols in `libapp.so` and expects AGP's
/// `stripReleaseDebugSymbols` task to strip them and produce a `.sym`
/// companion file used by Play Console for native crash symbolication.
/// flutter_tools adds a post-build verification that fatal-errors when the
/// `.sym` companion is missing.
final libappStrippedByAgpConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 44, 0),
);

/// Flutter versions whose macOS arm64 engine runs patches through the
/// interpreter, as iOS does, rather than loading the patch's machine code
/// (shorebirdtech/flutter#395). An Apple Silicon-only app on these versions
/// doesn't need the `allow-unsigned-executable-memory` entitlement; an app
/// that includes x86_64 still does, since x86_64 loads the patch directly.
///
/// #395 first ships in a re-cut of 3.50.1, so the 3.50.1 revisions a CLI
/// has pinned from before it are excluded by revision.
final macosArm64InterpreterConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 50, 1),
  excludedRevisions: {
    // Pinned by Shorebird 1.6.146.
    'dacfe2e5552bec9b1aa88591fc159fe9665e1a81',
    macosArm64InterpreterFirst3501Revision,
  },
);

/// The first flutter_release/3.50.1 head (pinned from Shorebird 1.6.152),
/// cut before shorebirdtech/flutter#395: its macOS arm64 engine loads patch
/// machine code.
const macosArm64InterpreterFirst3501Revision =
    'f869ab46a4cd881c9d7ce688d17614d530a8711f';

/// Flutter versions that build iOS snapshots with `aot_tools gen-snapshot`
/// (shorebirdtech/flutter#245, shorebirdtech/dart-sdk#899), which runs the
/// Dynamic Dispatch (DD) table pass by default with Dart's own cap. On these
/// versions DD needs nothing from the CLI: an Xcode or fastlane rebuild gets
/// the same table as `shorebird release`.
///
/// Older versions (the DD pass shipped in 3.44.0) run the DD pass only when
/// `SHOREBIRD_DD_MAX_BYTES` is set, and hand `--extra-gen-snapshot-options`
/// to gen_snapshot as is, which rejects `--dd_max_bytes` as an unrecognized
/// flag.
///
/// Every 3.50 release carries it (9fe1f8220 on flutter_release/3.50.0). So do
/// the re-cuts of 3.47.9 from d8f20aeb3 on, but not its first cut (e2c965f)
/// or 3.47.9-sb.1, and all of them resolve to 3.47.9, so those re-cuts are
/// named by revision.
final aotToolsGenSnapshotConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 50, 0),
  allowedRevisions: {
    // flutter_release/3.47.9 heads, in order; b628c8a is the current one.
    '3e11c8746f3066d504142b266b883b73cdb3eb8d',
    '6f0092351b8eac9446132ebcafb82fde73f305f7',
    'f64038e45154038c38c3d8f22242cc80278f3c1f',
    'b628c8acb78d46883cbbb94fe8af68909064f5a1',
  },
);

/// Flutter versions whose engine reads the generated (bundled)
/// shorebird.yaml's `patch_public_key` as a DER SubjectPublicKeyInfo (SPKI,
/// RFC 5280) as well as a bare PKCS#1 RSAPublicKey
/// (shorebirdtech/flutter#402). SPKI names the key's algorithm, so a later
/// release can add signature algorithms without changing how the key is
/// written.
///
/// Builds embed SPKI only on a revision known to carry #402 (see
/// `ShorebirdFlutter.patchPublicKeyEncoding`): one of `allowedRevisions`, or
/// the head of a release branch whose version is at least `minVersion`.
/// `minVersion` must be a version every cut of which carries #402; list the
/// heads of an earlier version that carry it in `allowedRevisions`.
///
/// #402 first shipped in 3.50.3: all three of its cuts (ef45a25, 25b2484,
/// 9b4e0da) carry it, checked 2026-12-22. The 3.50.2-sb.1 re-cut carries it
/// too (eb139ef25) but resolves to a version below the floor.
final spkiPatchPublicKeyConstraint = FlutterSupportConstraint(
  minVersion: Version(3, 50, 3),
  allowedRevisions: {
    // flutter_release/3.50.2-sb.1 head.
    'fa91498fadf369b52d3a0960f30ca4857b71bce6',
  },
);

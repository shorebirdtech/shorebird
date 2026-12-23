// cspell:words endtemplate aabs ipas appbundle bryanoltman codesign xcarchive
// cspell:words xcframework
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_build_trace/shorebird_build_trace.dart';
import 'package:shorebird_cli/src/artifact_builder/build_environment.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_summary.dart';
import 'package:shorebird_cli/src/artifact_builder/legacy_flutter_jar.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart' as scoped_platform;
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';

/// {@template artifact_build_exception}
/// Thrown when a build fails.
/// {@endtemplate}
class ArtifactBuildException implements Exception {
  /// {@macro artifact_build_exception}
  ArtifactBuildException(this.message, {this.fixRecommendation});

  /// Information about the build failure.
  final String message;

  /// An optional tip to help the user fix the build failure.
  final String? fixRecommendation;
}

/// {@template apple_build_result}
/// Metadata about the result of a `flutter build` invocation for an apple
/// target.
/// {@endtemplate}
class AppleBuildResult {
  /// {@macro apple_build_result}
  AppleBuildResult({required this.kernelFile});

  /// The app.dill file produced.
  final File kernelFile;
}

/// A reference to a [ArtifactBuilder] instance.
final artifactBuilderRef = create(ArtifactBuilder.new);

/// The [ArtifactBuilder] instance available in the current zone.
ArtifactBuilder get artifactBuilder => read(artifactBuilderRef);

/// Builds the environment map for Flutter build subprocesses.
///
/// Merges the public key (if present) with any additional environment
/// variables (e.g. DD table configuration).
///
/// Environment variables are used (rather than command-line flags) for
/// backwards compatibility: older Flutter builds that don't recognize a
/// variable will silently ignore it, whereas an unknown flag would cause
/// a build failure.
///
/// [releaseVersion] is an add-to-app module's release version (aar and
/// ios-framework only). Flutter bakes it into the module's compiled
/// shorebird.yaml, and the updater reports it as the release version instead
/// of the host app's version.
///
/// [releaseSupplementDir] is the downloaded supplement of the release a patch
/// is built against. Flutter's Android build reads the release's object order
/// from it, so the patch's snapshot objects keep their release ids and the
/// patch diffs smaller. Its iOS and macOS kernel compile reads the release's
/// TFA facts from it, so code the patch didn't change compiles as the
/// release's did and stays linked.
///
/// [appId] is the app ID an add-to-app module (aar and ios-framework only) is
/// built with in place of the checked-in shorebird.yaml's top-level `app_id`:
/// the app ID of the Shorebird `--flavor` it is released with. A module has
/// no Gradle product flavors or Xcode schemes, so it can't be built with
/// Flutter's `--flavor` (shorebird#3746).
Map<String, String>? buildEnvironment({
  String? base64PublicKey,
  int? ddMaxBytes,
  String? releaseVersion,
  String? releaseSupplementDir,
  String? appId,
}) {
  final env = <String, String>{};
  if (base64PublicKey != null) {
    env['SHOREBIRD_PUBLIC_KEY'] = base64PublicKey;
  }
  if (releaseVersion != null) {
    env['SHOREBIRD_RELEASE_VERSION'] = releaseVersion;
  }
  if (appId != null) {
    env['SHOREBIRD_APP_ID'] = appId;
  }
  if (ddMaxBytes != null) {
    env['SHOREBIRD_DD_MAX_BYTES'] = ddMaxBytes.toString();
  }
  if (releaseSupplementDir != null) {
    env['SHOREBIRD_RELEASE_SUPPLEMENT_DIR'] = releaseSupplementDir;
  }
  return env.isEmpty ? null : env;
}

/// @{template artifact_builder}
/// Builds aabs, ipas, and other artifacts produced by `flutter build`.
/// @{endtemplate}
class ArtifactBuilder {
  /// A general recommendation when building artifacts fails.
  static String runVanillaFlutterBuildRecommendation(String buildCommand) =>
      '''

${styleBold.wrap('💡 Fix Recommendations')}

• Check that running `flutter build` with the same command-line arguments
completes successfully by running the following command:

${lightCyan.wrap(buildCommand)}

If the above command fails, then this is likely not a Shorebird issue and
the underlying `flutter build` failure must be resolved for Shorebird to
build a release.

• If `flutter build` completes successfully, please ensure that you are
providing the desired flutter version to the release command via
the `--flutter-version` option. If you do not specify a `--flutter-version`
Shorebird will default to the latest stable version of Flutter.
We strongly encourage always specifying an explicit Flutter version:

${lightCyan.wrap('shorebird release <platform> --flutter-version=3.29.0')}

• If `flutter build` completes successfully and `shorebird release`
fails when using the same flutter version, please file an issue:
${link(uri: Uri.parse('https://github.com/shorebirdtech/shorebird/issues/new'))}
''';

  /// The fix recommendation for a failed Android build.
  ///
  /// Prepends a targeted hint to [runVanillaFlutterBuildRecommendation] when a
  /// plugin in the project still references the legacy `flutter.jar` artifact
  /// (see [LegacyFlutterJarReference]), which is the most common cause of an
  /// Android build that succeeds under `flutter build` but fails under
  /// `shorebird release`.
  String _androidBuildFixRecommendation(String buildCommand) {
    final vanilla = runVanillaFlutterBuildRecommendation(buildCommand);
    final projectRoot = shorebirdEnv.getShorebirdProjectRoot();
    if (projectRoot == null) return vanilla;
    final offenders = LegacyFlutterJarReference.findInProject(projectRoot);
    if (offenders.isEmpty) return vanilla;
    return '${LegacyFlutterJarReference.recommendation(offenders)}\n$vanilla';
  }

  /// Cache of `flutter build <command>` help output checks for
  /// `--shorebird-trace` support, keyed by `(flutterRevision, command)` so
  /// switching Flutter revisions in one CLI run re-probes.
  final _traceSupport = <(String, String), bool>{};

  /// Cache of `flutter build <command>` help output checks for the native
  /// cache option, keyed by Flutter revision and command.
  final _nativeCacheSupport = <(String, String), bool>{};

  // Flutter's ArgParser formats negatable flags as
  // `--[no-]shorebird-native-cache`.
  static final _nativeCacheFlagPattern = RegExp(
    r'--(?:\[no-\])?shorebird-native-cache\b',
  );

  /// Returns whether `flutter build <command>` accepts `--shorebird-trace`.
  ///
  /// Probes the command's help output and caches the result per Flutter
  /// revision and [command] so subsequent calls for the same pair are free.
  /// Returns `false` if the help check fails for any reason.
  ///
  /// The probe uses verbose help (`-h -v`): `--shorebird-trace` is registered
  /// with `hide: !verboseHelp` in Flutter, so it does not appear in plain
  /// `-h` output. Probing with `-h` alone therefore returned `false` even on
  /// Flutter versions that fully support the flag, silently disabling build
  /// tracing for everyone. `-h -v` lists hidden options so support is
  /// detected correctly.
  Future<bool> _supportsTraceFlag(String command) async {
    final key = (shorebirdEnv.flutterRevision, command);
    if (_traceSupport.containsKey(key)) return _traceSupport[key]!;

    try {
      final result = await process.run(
        'flutter',
        ['build', command, '-h', '-v'],
        runInShell: false,
      );
      final supported = result.stdout.toString().contains('--shorebird-trace');
      _traceSupport[key] = supported;
      return supported;
    } on Exception {
      _traceSupport[key] = false;
      return false;
    }
  }

  /// Returns whether `flutter build <command>` accepts the native cache flag.
  Future<bool> _supportsNativeCacheFlag(String command) async {
    final key = (shorebirdEnv.flutterRevision, command);
    if (_nativeCacheSupport.containsKey(key)) return _nativeCacheSupport[key]!;

    try {
      final result = await process.run(
        'flutter',
        ['build', command, '-h', '-v'],
        runInShell: false,
      );
      final supported = _nativeCacheFlagPattern.hasMatch(
        result.stdout.toString(),
      );
      _nativeCacheSupport[key] = supported;
      return supported;
    } on Exception {
      _nativeCacheSupport[key] = false;
      return false;
    }
  }

  /// Rewrites Shorebird's opt-in flag to Flutter's flag when supported.
  Future<List<String>> _nativeCacheArgs(
    String command,
    List<String> args,
  ) async {
    if (!args.remove('--native-cache')) return args;
    if (!await _supportsNativeCacheFlag(command)) return args;
    return [...args, '--shorebird-native-cache'];
  }

  /// Returns the `--shorebird-trace` argument if the current
  /// [BuildTraceSession] has a trace file and the given [command]
  /// supports it, or an empty list otherwise.
  Future<List<String>> _traceArgs(String command) async {
    final traceFile = buildTraceSession.traceFile;
    if (traceFile == null || !buildTraceSession.flutterTraces) {
      return const [];
    }
    if (!await _supportsTraceFlag(command)) return const [];
    return ['--shorebird-trace=${traceFile.path}'];
  }

  /// Builds an aab using `flutter build appbundle`.
  Future<File> buildAppBundle({
    String? flavor,
    String? target,
    Iterable<Arch>? targetPlatforms,
    List<String> args = const [],
    String? base64PublicKey,
    String? releaseSupplementDir,
  }) async {
    final targetPlatformArgs = targetPlatforms?.targetPlatformArg;
    await _runFlutterBuild(
      command: 'appbundle',
      description: 'AAB',
      flags: [
        '--release',
        if (flavor != null) '--flavor=$flavor',
        if (target != null) '--target=$target',
        if (targetPlatformArgs != null) '--target-platform=$targetPlatformArgs',
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      releaseSupplementDir: releaseSupplementDir,
      fixRecommendation: _androidBuildFixRecommendation,
    );

    final projectRoot = shorebirdEnv.getShorebirdProjectRoot()!;
    return _findBuiltArtifact(
      'AAB',
      () => shorebirdAndroidArtifacts.findAab(
        project: projectRoot,
        flavor: flavor,
      ),
    );
  }

  /// Builds an APK using `flutter build apk`.
  Future<File> buildApk({
    String? flavor,
    String? target,
    Iterable<Arch>? targetPlatforms,
    bool splitPerAbi = false,
    List<String> args = const [],
    String? base64PublicKey,
  }) async {
    final targetPlatformArgs = targetPlatforms?.targetPlatformArg;
    await _runFlutterBuild(
      command: 'apk',
      description: 'APK',
      flags: [
        '--release',
        if (flavor != null) '--flavor=$flavor',
        if (target != null) '--target=$target',
        if (targetPlatformArgs != null) '--target-platform=$targetPlatformArgs',
        // TODO(bryanoltman): reintroduce coverage when we can support this.
        // See https://github.com/shorebirdtech/shorebird/issues/1141.
        // coverage:ignore-start
        if (splitPerAbi) '--split-per-abi',
        // coverage:ignore-end
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      fixRecommendation: _androidBuildFixRecommendation,
    );

    final projectRoot = shorebirdEnv.getShorebirdProjectRoot()!;
    return _findBuiltArtifact(
      'APK',
      () => shorebirdAndroidArtifacts.findApk(
        project: projectRoot,
        flavor: flavor,
      ),
    );
  }

  /// Builds an AAR using `flutter build aar`.
  ///
  /// [releaseVersion] and [appId] are baked into the module (see
  /// [buildEnvironment]).
  Future<void> buildAar({
    required String buildNumber,
    String? releaseVersion,
    String? appId,
    Iterable<Arch>? targetPlatforms,
    List<String> args = const [],
    String? base64PublicKey,
    String? releaseSupplementDir,
  }) async {
    final targetPlatformArgs = targetPlatforms?.targetPlatformArg;
    await _runFlutterBuild(
      command: 'aar',
      description: 'AAR',
      flags: [
        '--no-debug',
        '--no-profile',
        '--build-number=$buildNumber',
        if (targetPlatformArgs != null) '--target-platform=$targetPlatformArgs',
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      releaseVersion: releaseVersion,
      releaseSupplementDir: releaseSupplementDir,
      appId: appId,
      fixRecommendation: _androidBuildFixRecommendation,
    );
  }

  /// Builds a Linux desktop application by running `flutter build linux
  /// --release` with Shorebird's fork of Flutter.
  Future<void> buildLinuxApp({
    String? target,
    List<String> args = const [],
    String? base64PublicKey,
  }) async {
    await _runFlutterBuild(
      command: 'linux',
      description: 'linux app',
      flags: ['--release', if (target != null) '--target=$target'],
      args: args,
      base64PublicKey: base64PublicKey,
    );
  }

  /// Builds a macOS app using `flutter build macos`.
  ///
  /// The app is signed by the Xcode project's settings: `flutter build macos`
  /// has no `--no-codesign` flag.
  Future<AppleBuildResult> buildMacos({
    String? flavor,
    String? target,
    List<String> args = const [],
    String? base64PublicKey,
    String? releaseSupplementDir,
  }) {
    return _buildAppleKernel(
      command: 'macos',
      description: 'macOS app',
      platformSubdir: 'macos',
      aotTargetName: 'compile_macos_framework',
      flags: [
        '--release',
        if (flavor != null) '--flavor=$flavor',
        if (target != null) '--target=$target',
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      releaseSupplementDir: releaseSupplementDir,
    );
  }

  /// Calls `flutter build ipa`. If [codesign] is false, this will only build
  /// an .xcarchive and _not_ an .ipa.
  Future<AppleBuildResult> buildIpa({
    bool codesign = true,
    String? flavor,
    String? target,
    List<String> args = const [],
    String? base64PublicKey,
    int? ddMaxBytes,
    bool applyLegacyDdDefault = false,
    String? releaseSupplementDir,
  }) async {
    final dd = await _iosDdSettings(
      ddMaxBytes,
      applyLegacyDdDefault: applyLegacyDdDefault,
    );
    return _buildAppleKernel(
      command: 'ipa',
      description: 'IPA',
      platformSubdir: 'ios',
      aotTargetName: 'aot_assembly_release',
      flags: [
        '--release',
        if (flavor != null) '--flavor=$flavor',
        if (target != null) '--target=$target',
        if (!codesign) '--no-codesign',
        ...dd.flags,
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      ddMaxBytes: dd.envDdMaxBytes,
      releaseSupplementDir: releaseSupplementDir,
    );
  }

  /// How an iOS `flutter build` gets the user's `--dd-max-bytes`
  /// ([ddMaxBytes], null when they set none; `0` turns DD off): flags to add,
  /// and the `SHOREBIRD_DD_MAX_BYTES` value to set ([buildEnvironment]).
  ///
  /// On Flutter versions with `aot_tools gen-snapshot`
  /// ([aotToolsGenSnapshotConstraint]) DD is on by default with Dart's cap,
  /// and a setting rides in `--extra-gen-snapshot-options`, which Flutter
  /// also records in `Generated.xcconfig` so Xcode rebuilds keep it.
  ///
  /// Everything else here is a quirk of the Flutter versions before that,
  /// 3.44.0 through 3.47.9's early cuts, and this is the only place in the
  /// CLI that decides it: they run the DD pass only when
  /// `SHOREBIRD_DD_MAX_BYTES` is set, so the CLI sets it, and their
  /// gen_snapshot rejects `--dd_max_bytes` as an unknown flag. Release builds
  /// ([applyLegacyDdDefault]) default it to 10000. Patch builds pass neither
  /// (a patch's `--dd-max-bytes` goes to `aot_tools link`), so they set
  /// nothing, as they always have: the patch's DD table comes from the
  /// release. A revision
  /// whose version is unknown (a pinned dev revision) is treated as one of
  /// these: newer versions ignore the variable, while the flag would break an
  /// older build. Delete this branch once those versions are out of support.
  Future<({List<String> flags, int? envDdMaxBytes})> _iosDdSettings(
    int? ddMaxBytes, {
    required bool applyLegacyDdDefault,
  }) async {
    final revision = shorebirdEnv.flutterRevision;
    final version = await shorebirdFlutter.resolveFlutterVersion(revision);
    final usesAotToolsGenSnapshot = aotToolsGenSnapshotConstraint.isSatisfiedBy(
      version: version ?? Version.none,
      revision: revision,
    );
    if (usesAotToolsGenSnapshot) {
      return (
        flags: [
          if (ddMaxBytes != null)
            '--extra-gen-snapshot-options=--dd_max_bytes=$ddMaxBytes',
        ],
        envDdMaxBytes: null,
      );
    }
    const legacyDefaultDdMaxBytes = 10000;
    final legacyDdMaxBytes =
        ddMaxBytes ?? (applyLegacyDdDefault ? legacyDefaultDdMaxBytes : null);
    return (
      flags: const <String>[],
      envDdMaxBytes: (legacyDdMaxBytes ?? 0) > 0 ? legacyDdMaxBytes : null,
    );
  }

  /// Builds a release iOS framework (.xcframework) for the current project.
  ///
  /// [releaseVersion] and [appId] are baked into the module (see
  /// [buildEnvironment]).
  Future<AppleBuildResult> buildIosFramework({
    String? releaseVersion,
    String? appId,
    String? target,
    List<String> args = const [],
    String? base64PublicKey,
    int? ddMaxBytes,
    bool applyLegacyDdDefault = false,
    String? releaseSupplementDir,
  }) async {
    _deleteForeignModuleXcodeProperties(
      shorebirdEnv.getShorebirdProjectRoot()!,
    );
    final dd = await _iosDdSettings(
      ddMaxBytes,
      applyLegacyDdDefault: applyLegacyDdDefault,
    );
    return _buildAppleKernel(
      command: 'ios-framework',
      description: 'iOS framework',
      platformSubdir: 'ios',
      aotTargetName: 'aot_assembly_release',
      flags: [
        '--no-debug',
        '--no-profile',
        if (target != null) '--target=$target',
        ...dd.flags,
      ],
      args: args,
      base64PublicKey: base64PublicKey,
      ddMaxBytes: dd.envDdMaxBytes,
      releaseVersion: releaseVersion,
      appId: appId,
      releaseSupplementDir: releaseSupplementDir,
    );
  }

  /// Runs `flutter build [command]` with [flags], the tracing args and [args],
  /// using Shorebird's fork of Flutter.
  ///
  /// Throws an [ArtifactBuildException] naming [description] if the build
  /// fails, with [fixRecommendation] applied to the full command. Returns the
  /// time just before `flutter` was spawned, so callers can find the files the
  /// build produced.
  Future<DateTime> _runFlutterBuild({
    required String command,
    required String description,
    required List<String> flags,
    required List<String> args,
    required String? base64PublicKey,
    int? ddMaxBytes,
    String? releaseVersion,
    String? releaseSupplementDir,
    String? appId,
    String Function(String buildCommand) fixRecommendation =
        runVanillaFlutterBuildRecommendation,
  }) async {
    const executable = 'flutter';
    final buildArgs = await _nativeCacheArgs(command, [...args]);
    final arguments = [
      'build',
      command,
      ...flags,
      ...await _traceArgs(command),
      ...buildArgs,
    ];

    final buildStart = clock.now();
    // The span covers the whole process: flutter_tools' own `flutter build`
    // span starts only after its pub get and artifact downloads, which
    // would otherwise count as Shorebird's time in the trace summary.
    final exitCode = await shorebirdTracer.span(
      name: TraceNames.flutterProcessSpanName,
      category: TraceCategory.subprocess.wireName,
      args: {'command': command},
      body: () => process.stream(
        executable,
        arguments,
        environment: buildEnvironment(
          base64PublicKey: base64PublicKey,
          ddMaxBytes: ddMaxBytes,
          releaseVersion: releaseVersion,
          releaseSupplementDir: releaseSupplementDir,
          appId: appId,
        ),
        // Never run in shell because we always have a fully resolved
        // executable path.
        runInShell: false,
        onStart: _emitFlutterSpawnFlow,
      ),
    );

    if (exitCode != ExitCode.success.code) {
      throw ArtifactBuildException(
        '''
Failed to build $description.
Command: $executable ${arguments.join(' ')}
Reason: Exited with code $exitCode.''',
        fixRecommendation: fixRecommendation(
          [executable, ...arguments].join(' '),
        ),
      );
    }

    return buildStart;
  }

  /// Runs an Apple `flutter build [command]` (see [_runFlutterBuild]) and
  /// returns the app.dill it produced. [platformSubdir] is the directory under
  /// `build/` Flutter writes this platform's outputs to (e.g. 'ios'), which is
  /// also the platform's name in Flutter's build target names.
  /// [aotTargetName] is the Flutter build target that compiles this
  /// platform's release app.dill to machine code (see [_findAppDill]).
  ///
  /// Another build may be running in the same project at the same time (e.g.
  /// `shorebird patch android` next to `shorebird patch ios`), so this only
  /// touches the parts of `.dart_tool/flutter_build` that belong to this
  /// platform's builds.
  Future<AppleBuildResult> _buildAppleKernel({
    required String command,
    required String description,
    required String platformSubdir,
    required String aotTargetName,
    required List<String> flags,
    required List<String> args,
    required String? base64PublicKey,
    int? ddMaxBytes,
    String? releaseVersion,
    String? appId,
    String? releaseSupplementDir,
  }) async {
    final projectRoot = shorebirdEnv.getShorebirdProjectRoot()!;
    // Make every target of this platform's builds re-run. On a Flutter that
    // doesn't copy its kernel (see [_shorebirdKernelFile]) we find the kernel
    // by the AOT target's stamp, which a skipped target would not rewrite. A
    // cached build would also be stale on older Flutters: there the
    // SHOREBIRD_PUBLIC_KEY, SHOREBIRD_RELEASE_VERSION, SHOREBIRD_APP_ID and (on
    // iOS only; the macOS DD pass is skipped) SHOREBIRD_DD_MAX_BYTES
    // environment variables
    // change the build's output but are not inputs Flutter's build system
    // tracks.
    _deleteBuildStamps(projectRoot: projectRoot, platform: platformSubdir);
    // Delete the kernel copy a previous build left, so that a build with a
    // Flutter that doesn't write one can't be handed an old kernel.
    final shorebirdKernelFile = _shorebirdKernelFile(
      projectRoot: projectRoot,
      platformSubdir: platformSubdir,
    );
    if (shorebirdKernelFile.parent.existsSync()) {
      shorebirdKernelFile.parent.deleteSync(recursive: true);
    }
    // Delete .dart_tool/version so `flutter build` runs `pub get` with
    // Shorebird's Flutter. The developer's own Flutter (from an IDE or the
    // terminal) may have resolved packages last, and Flutter skips `pub get`
    // when this file matches its version, which can be shared by several
    // Flutter checkouts.
    // The rest of .dart_tool (build_runner and native asset caches) is kept.
    final dartToolVersionFile = File(
      p.join(projectRoot.path, '.dart_tool', 'version'),
    );
    if (dartToolVersionFile.existsSync()) {
      dartToolVersionFile.deleteSync();
    }

    String? appDillPath;
    final buildStart = await _runFlutterBuild(
      command: command,
      description: description,
      flags: flags,
      args: args,
      base64PublicKey: base64PublicKey,
      ddMaxBytes: ddMaxBytes,
      releaseVersion: releaseVersion,
      releaseSupplementDir: releaseSupplementDir,
      appId: appId,
    );
    if (shorebirdKernelFile.existsSync()) {
      appDillPath = shorebirdKernelFile.path;
      logger.detail('Using the kernel Flutter copied: $appDillPath');
    } else {
      appDillPath = _findAppDill(
        projectRoot: projectRoot,
        aotTargetName: aotTargetName,
        description: description,
        after: buildStart,
      );
      if (appDillPath != null) {
        logger.detail('Found the kernel $aotTargetName used: $appDillPath');
      }
    }

    if (appDillPath == null) {
      throw ArtifactBuildException(
        'Unable to find app.dill file.',
        fixRecommendation:
            '''Please file a bug at https://github.com/shorebirdtech/shorebird/issues/new with the logs for this command.''',
      );
    }

    return AppleBuildResult(kernelFile: File(appDillPath));
  }

  /// Returns the artifact found by [find], turning a missing or ambiguous
  /// [name] (e.g. "AAB") into an [ArtifactBuildException].
  File _findBuiltArtifact(String name, File Function() find) {
    try {
      return find();
    } on MultipleArtifactsFoundException catch (error) {
      throw ArtifactBuildException(
        'Build succeeded, but it generated multiple ${name}s in the '
        'build directory. ${error.foundArtifacts.map((e) => e.path)}',
      );
    } on ArtifactNotFoundException catch (error) {
      throw ArtifactBuildException(
        'Build succeeded, but could not find the $name in the build directory. '
        'Expected to find ${error.artifactName}',
      );
    }
  }

  /// Prepares build tracing for the current command invocation. Populates
  /// [BuildTraceSession.traceFile] and [BuildTraceSession.platform] so that
  /// downstream `flutter build`, `aot_tools`, and gen_snapshot calls can
  /// emit into the same trace file — and so [writeBuildTraceSummary] can
  /// pick up the right platform later.
  ///
  /// Call from the outer `release_command` / `patch_command` once per
  /// platform, *after* the target Flutter revision has been installed and
  /// the `shorebirdEnv` override is active so the version gate checks the
  /// correct revision.
  ///
  /// On older Flutter pins that don't support `--shorebird-trace`, the
  /// trace still holds shorebird_cli's own spans (the flutter process,
  /// network, aot_tools runs) and the summary its environment; only the
  /// spans from inside Flutter and aot_tools are missing
  /// ([BuildTraceSession.flutterTraces] is false).
  Future<void> prepareBuildTrace({required String platform}) async {
    buildTraceSession.platform = platform;
    final revision = shorebirdEnv.flutterRevision;
    final flutterVersion = await shorebirdFlutter.resolveFlutterVersion(
      revision,
    );
    // Treat an unknown version (e.g. a pinned dev revision) as new enough,
    // matching the pattern used for other version-gated features.
    final supportsTrace = buildTraceSupportConstraint.isSatisfiedBy(
      version: flutterVersion ?? buildTraceSupportConstraint.minVersion,
      revision: revision,
    );
    buildTraceSession.flutterTraces = supportsTrace;

    final traceFile = File(
      p.join(
        shorebirdEnv.buildDirectory.path,
        'shorebird',
        'debug',
        'build-trace-$platform.json',
      ),
    );
    traceFile.parent.createSync(recursive: true);
    _deleteStaleTraces(traceFile: traceFile, platform: platform);
    buildTraceSession.traceFile = traceFile;
  }

  /// Deletes trace files a previous command left in the build directory.
  ///
  /// Every trace writer merges into the file it finds (flutter_tools,
  /// [ShorebirdTracer.mergeInto]), and Flutter's assemble step writes an
  /// intermediate that flutter_tools merges back in on each build, so
  /// without this each summary sums every run since the last
  /// `flutter clean` (shorebirdtech/_shorebird#5890).
  ///
  /// The intermediates are where the Flutter fork writes them:
  /// - Android: `build/intermediates/shorebird/`
  ///   `shorebird_assemble_trace_<task>.json` (the project's top-level
  ///   build directory, which is also Android's)
  /// - iOS/macOS: `build/<ios|macos>/shorebird_assemble_trace.json`
  void _deleteStaleTraces({
    required File traceFile,
    required String platform,
  }) {
    final buildDir = shorebirdEnv.buildDirectory.path;
    final stale = <File>[
      traceFile,
      File(p.join(traceFile.parent.path, 'build-trace-$platform-summary.json')),
      File(p.join(buildDir, 'ios', 'shorebird_assemble_trace.json')),
      File(p.join(buildDir, 'macos', 'shorebird_assemble_trace.json')),
    ];
    final android = Directory(p.join(buildDir, 'intermediates', 'shorebird'));
    if (android.existsSync()) {
      stale.addAll(
        android.listSync().whereType<File>().where(
          (f) => p.basename(f.path).startsWith('shorebird_assemble_trace_'),
        ),
      );
    }
    for (final file in stale) {
      if (file.existsSync()) file.deleteSync();
    }
  }

  /// Emits a flow-start event (`ph: "s"`) on the shorebird_cli tracer
  /// tied to the spawned flutter process's real pid. When flutter builds
  /// with `--shorebird-trace`, it records a flow-end with its own pid as
  /// the flow id — Perfetto draws an arrow from our spawn point into
  /// flutter's first span.
  void _emitFlutterSpawnFlow(Process flutter) {
    shorebirdTracer.addSpawnFlowStart(id: flutter.pid, at: clock.now());
  }

  /// Returns the user's home directory as understood by the OS, or
  /// null if neither `HOME` nor `USERPROFILE` is set. Reads from the
  /// scoped `platform` (same pattern as e.g. `android_studio.dart`)
  /// rather than static `Platform.environment` so tests can inject a
  /// fake environment.
  Directory? _homeDirectory() {
    final env = scoped_platform.platform.environment;
    final h = env['HOME'] ?? env['USERPROFILE'];
    if (h == null || h.isEmpty) return null;
    return Directory(h);
  }

  /// Writes a privacy-safe summary JSON (`build-trace-<platform>-summary.json`)
  /// next to [BuildTraceSession.traceFile]. Best-effort: logs at detail level
  /// on failure. Caches the parsed summary on [BuildTraceSession.summary] so
  /// `release_command` / `patch_command` can attach it to the outgoing
  /// metadata blob without re-parsing the trace file.
  ///
  /// Uses [BuildTraceSession.windowStartedAt] to derive the wall-clock time
  /// Shorebird itself spent around the Flutter build, subtracting the time
  /// the `flutter build` processes ran.
  ///
  /// Call from the outer `release_command` / `patch_command` *after* all
  /// post-flutter-build work (aot_tools, gen_snapshot, artifact uploads) has
  /// completed, so their events are included in the aggregates.
  void writeBuildTraceSummary() {
    final traceFile = buildTraceSession.traceFile;
    final buildPlatform = buildTraceSession.platform;
    if (traceFile == null || buildPlatform == null) return;

    // Merge Shorebird-side events (HTTP calls, subprocess spans, phase
    // markers accumulated since `main()`) into Flutter's trace file so
    // both local Perfetto viewing and the aggregate summary see the
    // complete picture.
    shorebirdTracer.mergeInto(traceFile);

    final events = BuildTraceSummary.tryReadEvents(traceFile);
    if (events == null) {
      logger.detail(
        'Skipping build trace summary: ${traceFile.path} missing or malformed.',
      );
      return;
    }

    // First pass: measure Flutter's reported build wall clock so we can
    // derive Shorebird's overhead. Second pass (below) then bakes overhead
    // and environment into the final summary. Parsed events are reused so
    // the (often multi-megabyte) trace file is only read once.
    final flutterBuild = BuildTraceSummary.fromEvents(
      events,
      platform: buildPlatform,
    ).flutterBuild;
    final totalElapsed = clock.now().difference(
      buildTraceSession.windowStartedAt,
    );
    final shorebirdOverhead = totalElapsed - flutterBuild;
    // Snapshot the build environment (caching config, CI provider, ...).
    // This is what lets us tell, in field data, whether a slow build is
    // "no caching configured" vs "slow despite caching being on".
    final environment = BuildEnvironment.detect(
      environment: scoped_platform.platform.environment,
      homeDir: _homeDirectory(),
      projectRoot: shorebirdEnv.getShorebirdProjectRoot(),
    );
    // If the trace reports a longer build than the command has been running
    // (clock skew, malformed trace), treat overhead as zero rather than
    // negative.
    final summary = BuildTraceSummary.fromEvents(
      events,
      platform: buildPlatform,
      shorebirdOverhead: shorebirdOverhead.isNegative
          ? Duration.zero
          : shorebirdOverhead,
      environment: environment,
      flutterTraced: buildTraceSession.flutterTraces,
    );

    // Cache for the release/patch metadata uploader to read without
    // re-parsing the trace file.
    buildTraceSession.summary = summary;

    final summaryPath = p.join(
      p.dirname(traceFile.path),
      'build-trace-$buildPlatform-summary.json',
    );
    File(summaryPath).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(summary.toJson()),
    );
    logger.detail('Build trace summary written to $summaryPath');
  }

  /// Creates an AOT snapshot of the given [appDillPath] at [outFilePath] and
  /// returns the resulting file.
  Future<File> buildElfAotSnapshot({
    required String appDillPath,
    required String outFilePath,
    required ShorebirdArtifact genSnapshotArtifact,
    List<String> additionalArgs = const [],
  }) async {
    final arguments = [
      '--deterministic',
      '--snapshot-kind=app-aot-elf',
      '--elf=$outFilePath',
      ...additionalArgs,
      appDillPath,
    ];

    // Record a span on the shorebird_cli row so gen_snapshot time shows up
    // in Perfetto and rolls into the trace summary's subprocess bucket.
    // gen_snapshot itself doesn't emit a trace; this is the best signal we
    // have for how long native codegen took during patching.
    final result = await shorebirdTracer.span<ShorebirdProcessResult>(
      name: 'gen_snapshot',
      category: 'subprocess',
      body: () => process.run(
        shorebirdArtifacts.getArtifactPath(artifact: genSnapshotArtifact),
        arguments,
        // Never run in shell because we always have a fully resolved
        // executable path.
        runInShell: false,
      ),
    );

    // gen_snapshot isn't interactive, so its output is captured and shown
    // here, less the warnings flutter_tools also hides
    // (packages/flutter_tools/lib/src/base/build.dart, kIgnoredWarnings).
    _genSnapshotOutputLines(result.stdout).forEach(logger.info);
    _genSnapshotOutputLines(result.stderr).forEach(logger.err);

    if (result.exitCode != ExitCode.success.code) {
      throw ArtifactBuildException('Failed to create snapshot');
    }

    return File(outFilePath);
  }

  /// Builds a windows app and returns its Release directory
  /// ([ArtifactManager.getWindowsReleaseDirectory]).
  Future<Directory> buildWindowsApp({
    String? target,
    List<String> args = const [],
    String? base64PublicKey,
  }) async {
    await _runFlutterBuild(
      command: 'windows',
      description: 'windows app',
      flags: ['--release', if (target != null) '--target=$target'],
      args: args,
      base64PublicKey: base64PublicKey,
    );

    return artifactManager.getWindowsReleaseDirectory();
  }

  /// Deletes a module's generated `.ios/Flutter/Generated.xcconfig` and
  /// `flutter_export_environment.sh` when they name a Flutter other than
  /// Shorebird's, so `flutter build ios-framework` writes them again.
  ///
  /// Another Flutter that runs in the project (such as an IDE's) writes its
  /// own FLUTTER_ROOT there. Flutter only rewrites these files when they are
  /// older than its own flutter_tools stamp, so Shorebird's Flutter keeps the
  /// other Flutter's files and `pod install` builds against that Flutter's
  /// engine, or fails when it has no iOS artifacts. `flutter build ios` and
  /// `ipa` always rewrite them; `ios-framework` doesn't.
  void _deleteForeignModuleXcodeProperties(Directory projectRoot) {
    final flutterDir = p.join(projectRoot.path, '.ios', 'Flutter');
    final xcconfig = File(p.join(flutterDir, 'Generated.xcconfig'));
    if (!xcconfig.existsSync()) return;
    final flutterRoot = xcconfig
        .readAsLinesSync()
        .firstWhereOrNull((line) => line.startsWith('FLUTTER_ROOT='))
        ?.substring('FLUTTER_ROOT='.length);
    final vendedRoot = shorebirdEnv.flutterDirectory.path;
    if (flutterRoot != null && p.equals(flutterRoot, vendedRoot)) return;

    logger.detail(
      '${xcconfig.path} names FLUTTER_ROOT=$flutterRoot, not $vendedRoot; '
      'deleting it so Flutter regenerates it.',
    );
    xcconfig.deleteSync();
    final exportEnvironment = File(
      p.join(flutterDir, 'flutter_export_environment.sh'),
    );
    if (exportEnvironment.existsSync()) exportEnvironment.deleteSync();
  }

  /// The directory under [projectRoot] where Flutter's build system keeps its
  /// cache and intermediate outputs, including app.dill.
  Directory _flutterBuildDirectory(Directory projectRoot) =>
      Directory(p.join(projectRoot.path, '.dart_tool', 'flutter_build'));

  /// The copy of the kernel an Apple AOT build compiled, which Shorebird's
  /// Flutter writes to `build/<platformSubdir>/shorebird_kernel/app.dill`
  /// (Flutter's `copyShorebirdKernel`). It is the exact app.dill passed to
  /// gen_snapshot. Flutter versions from before it was added don't write it.
  File _shorebirdKernelFile({
    required Directory projectRoot,
    required String platformSubdir,
  }) => File(
    p.join(
      projectRoot.path,
      'build',
      platformSubdir,
      'shorebird_kernel',
      'app.dill',
    ),
  );

  /// Deletes the stamp files in the `flutter_build` hash folders of [platform]
  /// builds (e.g. 'ios'), so that Flutter re-runs every target there. Flutter
  /// always re-runs a target whose stamp is missing.
  ///
  /// Flutter keeps each build configuration in its own hash folder. A folder
  /// belongs to [platform] when one of its stamps names a target of that
  /// platform: Flutter's iOS targets have `ios` in their name (e.g.
  /// `release_unpack_ios`), macOS ones `macos`. Other platforms' folders are
  /// left alone, because a build for another platform may be using them right
  /// now. A folder of this platform without such a stamp has no stamp for the
  /// targets the untracked environment variables affect either (the AOT target
  /// depends on the unpack target, and the asset bundle target has the
  /// platform in its name), so those targets re-run anyway.
  ///
  /// Only stamps are deleted; Flutter overwrites the outputs when it re-runs.
  void _deleteBuildStamps({
    required Directory projectRoot,
    required String platform,
  }) {
    final flutterBuildDir = _flutterBuildDirectory(projectRoot);
    if (!flutterBuildDir.existsSync()) return;
    for (final hashDir in flutterBuildDir.listSync().whereType<Directory>()) {
      final stamps = hashDir
          .listSync()
          .whereType<File>()
          .where((file) => p.extension(file.path) == '.stamp')
          .toList();
      final isPlatformBuild = stamps.any(
        (stamp) => p
            .basenameWithoutExtension(stamp.path)
            .split('_')
            .contains(platform),
      );
      if (!isPlatformBuild) continue;
      for (final stamp in stamps) {
        stamp.deleteSync();
      }
    }
  }

  /// Finds the app.dill this build compiled, for Flutter versions that don't
  /// write [_shorebirdKernelFile].
  ///
  /// The kernel is the input of [aotTargetName] (`aot_assembly_release` for
  /// iOS, `compile_macos_framework` for macOS), the target that compiles it to
  /// machine code, which reads it from its own `flutter_build/<hash>/app.dill`.
  /// Flutter writes `<hash>/<aotTargetName>.stamp` each time that target runs,
  /// so the hash folder whose stamp was modified after [after] is this
  /// build's. Returns null if there is none.
  ///
  /// The app.dill's own modification time can't tell builds apart: a build
  /// for another platform running at the same time (e.g. Android) writes its
  /// app.dill to its own hash folder, and picking that kernel ships a patch
  /// compiled for the wrong OS. Debug kernels (e.g. the simulator slice of
  /// `ios-framework`) are skipped as well, because no AOT target runs for
  /// them.
  ///
  /// Throws an [ArtifactBuildException] naming [description] when more than
  /// one folder has a new stamp, which means another build for this platform
  /// ran in the project at the same time.
  String? _findAppDill({
    required Directory projectRoot,
    required String aotTargetName,
    required String description,
    required DateTime after,
  }) {
    final flutterBuildDir = _flutterBuildDirectory(projectRoot);
    if (!flutterBuildDir.existsSync()) return null;
    final stamps = flutterBuildDir
        .listSync()
        .whereType<Directory>()
        .map((dir) => File(p.join(dir.path, '$aotTargetName.stamp')))
        .where(
          (stamp) =>
              stamp.existsSync() && stamp.statSync().modified.isAfter(after),
        )
        .toList();
    if (stamps.length > 1) {
      final hashes =
          stamps.map((stamp) => p.basename(stamp.parent.path)).toList()..sort();
      throw ArtifactBuildException(
        'Found kernels from more than one $description build in '
        '${flutterBuildDir.path}: ${hashes.join(', ')}.',
        fixRecommendation:
            'Another build for this platform ran in this project at the same '
            'time. Wait for it to finish, then run this command again.',
      );
    }
    final stamp = stamps.singleOrNull;
    if (stamp == null) return null;
    final appDill = File(p.join(stamp.parent.path, 'app.dill'));
    return appDill.existsSync() ? appDill.path : null;
  }
}

/// gen_snapshot warnings that say nothing actionable, the same set
/// flutter_tools' `GenSnapshot.kIgnoredWarnings` drops.
const _ignoredGenSnapshotWarnings = <String>{
  // --strip on an ELF snapshot.
  'Warning: Generating ELF library without DWARF debugging information.',
  // --obfuscate, in two lines.
  _obfuscationWarning,
  '         See dartbug.com/30524 for more information.',
};

const _obfuscationWarning =
    'Warning: This VM has been configured to obfuscate symbol information '
    'which violates the Dart standard.';

/// The non-empty lines of gen_snapshot's [output], less
/// [_ignoredGenSnapshotWarnings].
Iterable<String> _genSnapshotOutputLines(Object? output) => const LineSplitter()
    .convert(output as String? ?? '')
    .where(
      (line) => line.isNotEmpty && !_ignoredGenSnapshotWarnings.contains(line),
    );

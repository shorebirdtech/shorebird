import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/extensions/version.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';

/// A reference to a [AotTools] instance.
final aotToolsRef = create(AotTools.new);

/// The [AotTools] instance available in the current zone.
AotTools get aotTools => read(aotToolsRef);

/// Revisions of Flutter that were released before the linker was enabled.
const _preLinkerFlutterRevisions = <String>{
  '45d609090a2313d47a4e657d449ff25710abc853',
  '0b0086ffa92c25c22f50cbadc3851054f08a9cd8',
  'a3d5f7c614aa1cc4d6cb1506e74fd1c81678e68e',
  'b7ad8d5759c4889ea323948fe589c69a39c26135',
  '49b602f7fae8f5bcd8de9547f31928058cbd768e',
  '6116674ab0d6449104f9f342d96cef0abe30a9a1',
  'ba444de6ceb9313320a70563d7b6203344e0cd87',
  '0671f4f9fb2589055d64537e03d7733448b3488b',
  '1cf1fef6a503672b919a4390ed61320daac07139',
  '5de12cedfe6002b79183bc59af04561a98c8aa82',
  '9486b6431e6c808c4e131f134b5d88017b3c32ab',
  '2e05c41803943a1e81360ae97c75a229c1fb55ef',
  '0e2d280277cf9f60f7ba802a59f9fd187ffdd050',
  '628a3eba4e0aba5e6f92c87b320f3c99afb85e61',
  '3612c8dc659dd7866578b19396efcb63cad71bef',
  'd84d466eacbeb47d6e81e960c22c6fdfe5a3917d',
  '8576da53c568d904f464b8aeac105c8790285d32',
  'd93eb3686c60b626691c8020d7353ea22a0f5ea2',
  '39df2792f537b1fc62a9c668a6990f585bd91456',
  '03e895ee09dfbb9c18681d103f4b27671ff65429',
  'b9b23902966504a9778f4c07e3a3487fa84dcb2a',
  '02454bae6bf3bef150171c9ce299279e8b875b2e',
  '8861a600668dbc4d9ca131f5158871bc0523f428',
  'ef4b661ddc0c71b738432ae59c6bc573e917854b',
  '47db6d73cfe3227129a510445dd82c45c2dbe347',
  '7b63f1bac9879c2b00f02bc8d404ffc4c7f24ca2',
  '012153de178d4a51cd6f9adc792ad63ae3cfb1b3',
  '83305b5088e6fe327fb3334a73ff190828d85713',
  '225beb5302e2f03603a775d23be11d96ae253ab1',
  '402424409c29c28ed69e14cbb39f0a7424a47e16',
  'b27620fa7dca89c742c12b1277571f7a0d6a9740',
  '447487a4d2f1a73376e82c61e708f75e315cdaa5',
  'c0e52af9097e779671591ea105031920f24da4d5',
  '211d78f6d673fdc6f728217c8f999827c040cd23',
  'efce3391b9c729e2899e4e1383df718c4445c3ae',
  '0f62afa7ad2eaa2fa44ff28278d6c6eaf81f327e',
  '0fc414cbc33ee017ad509671009e8b242539ea16',
  '6b9b5ff45af7a1ef864038dd7d0c32b620b357c6',
  '7cd77f78a51576652edc337817152abf4217a257',
  '5567fb431a2ddbb70c05ff7cd8fcd58bb91f2dbc',
  '914d5b5fcacc794fd0319f2928ceb514e1e0da33',
  'e744c831b8355bcb9f3b541d42431d9145eea677',
  '1a6115bebe31e63508c312d14e69e973e1a59dbf',
};

/// {@template aot_tools_execution_failure}
/// Exception thrown when aot_tools execution exits with a non-zero exit code.
/// {@endtemplate}
class AotToolsExecutionFailure implements Exception {
  /// {@macro aot_tools_execution_failure}
  const AotToolsExecutionFailure({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.command,
  });

  /// The exit code of the failed aot_tools execution.
  final int exitCode;

  /// The standard output of the failed aot_tools execution.
  final String stdout;

  /// The standard error of the failed aot_tools execution.
  final String stderr;

  /// The command that was executed.
  final String command;

  @override
  String toString() {
    return '''
$command failed with exit code $exitCode
stdout: $stdout
stderr: $stderr''';
  }
}

/// {@template link_failure_exception}
/// Exception thrown when `aot_tools link` reports a structured `link_failure`
/// in its JSON output. Wraps the underlying [execFailure] and augments it
/// with a remediation hint when the failure has a recognizable signature.
/// {@endtemplate}
class LinkFailureException implements Exception {
  /// {@macro link_failure_exception}
  const LinkFailureException({
    required this.execFailure,
    required this.linkFailure,
  });

  /// The underlying non-zero-exit failure from aot_tools.
  final AotToolsExecutionFailure execFailure;

  /// The parsed `link_failure` event from the link JSONL output.
  final Map<String, dynamic> linkFailure;

  /// Returns a remediation hint when the failure matches a known pattern,
  /// or null otherwise.
  String? get hint {
    final details = linkFailure['details'];
    if (details is! Map) return null;
    if (details['dart_version'] is Map || details['snapshot_version'] is Map) {
      return '''
The release and the patch were compiled by different Dart SDKs. `shorebird
patch` builds against the release's Flutter revision, so this usually means the
release's revision is no longer resolvable, or a local engine is in use.''';
    }
    if (details['features'] is Map) {
      return '''
The release and the patch were built with different build flags. The reason
above names which flags differ. These come from the build configuration
(for example --dwarf-stack-traces), not from your Dart source.

Re-run `shorebird patch` with the same build flags used for the release.''';
    }
    return null;
  }

  @override
  String toString() {
    final reason = linkFailure['reason'] ?? 'aot_tools link reported a failure';
    final buffer = StringBuffer('$reason')..writeln();
    final hint = this.hint;
    if (hint != null) {
      buffer
        ..writeln()
        ..writeln(hint);
    }
    buffer.write(execFailure);
    return buffer.toString();
  }
}

/// Wrapper around the shorebird `aot-tools` executable.
class AotTools {
  /// Returns true if the linker should be used for the given Flutter revision.
  static bool usesLinker(String flutterRevision) {
    // We always use the linker when we have a localEngine build.
    // This will be wrong if we ever need new shorebird to work with old local
    // engine build.
    if (engineConfig.localEngine != null) {
      return true;
    }
    // We could also probably just check if aot_tools exists in the flutter
    // revision, although I think we released a couple versions of Flutter that
    // included a broken aot_tools before we enabled the linker.
    return !_preLinkerFlutterRevisions.contains(flutterRevision);
  }

  /// Runs the `aot-tools` executable with the given [command] and await for
  /// its completion.
  ///
  /// If the command exits with a non-zero exit code, an
  /// [AotToolsExecutionFailure] is thrown.
  Future<ShorebirdProcessResult> _exec(
    List<String> command, {
    String? workingDirectory,
    bool throwOnError = true,
  }) async {
    await cache.updateAll();

    // Thread the build-trace file through to aot_tools via its global
    // --trace flag so its subprocess spans (and sub-subprocess spans like
    // gen_snapshot invoked by the linker) merge into the same Chrome
    // Trace Event Format file as Flutter and shorebird_cli. Prepended
    // because --trace is global (must precede the subcommand).
    final traceFile = buildTraceSession.traceFile;
    final tracedCommand = <String>[
      if (traceFile != null && buildTraceSession.flutterTraces)
        '--trace=${traceFile.path}',
      ...command,
    ];

    // This will be a path to either a kernel (.dill) file or a Dart script if
    // we're running with a local engine.
    final artifactPath = shorebirdArtifacts.getArtifactPath(
      artifact: ShorebirdArtifact.aotTools,
    );

    final ShorebirdProcessResult result;

    // Similar to [ShorebirdProcess.run] but uses [ShorebirdProcess.start]
    // instead and captures the live stdout and stderr of the process.
    Future<ShorebirdProcessResult> execute(
      String exe,
      List<String> args, {
      String? workingDirectory,
    }) async {
      final subprocess = await process.start(
        exe,
        args,
        workingDirectory: workingDirectory,
      );

      final stdout = StringBuffer();
      final stderr = StringBuffer();

      // Decode as a stream so a multi-byte character split across chunks is
      // reassembled, and wait for both streams to finish so no trailing output
      // is lost.
      const decoder = Utf8Decoder(allowMalformed: true);
      final streamsDone = Future.wait([
        subprocess.stdout.transform<String>(decoder).listen((data) {
          logger.detail(data);
          stdout.write(data);
        }).asFuture<void>(),
        subprocess.stderr.transform<String>(decoder).listen((data) {
          logger.detail(data);
          stderr.write(data);
        }).asFuture<void>(),
      ]);

      final exitCode = await subprocess.exitCode;
      await streamsDone;

      return ShorebirdProcessResult(
        exitCode: exitCode,
        stdout: stdout.toString(),
        stderr: stderr.toString(),
      );
    }

    // Fallback behavior for older versions of shorebird where aot-tools was
    // distributed as an executable.
    final extension = p.extension(artifactPath);
    if (extension != '.dill' && extension != '.dart') {
      result = await execute(
        artifactPath,
        tracedCommand,
        workingDirectory: workingDirectory,
      );
    } else {
      // Local engine versions use .dart and we distribute aot-tools as a .dill.
      // The .dill runs directly rather than through `dart run`: `dart run`
      // runs the build hooks of the package that holds the working directory
      // (the app's), and Dart 3.10 prints "Running build hooks..." to stdout
      // while doing so, which corrupts the JSON `link_metadata` prints.
      // https://github.com/dart-lang/sdk/issues/61996
      result = await execute(shorebirdEnv.dartBinaryFile.path, [
        if (extension == '.dart') 'run',
        artifactPath,
        ...tracedCommand,
      ], workingDirectory: workingDirectory);
    }

    if (throwOnError && result.exitCode != 0) {
      throw AotToolsExecutionFailure(
        exitCode: result.exitCode,
        stdout: result.stdout.toString(),
        stderr: result.stderr.toString(),
        command: ['aot_tools', ...tracedCommand].join(' '),
      );
    }

    return result;
  }

  Future<bool> _linkerUsesGenSnapshot() async {
    final version = await getVersion();
    return version >= Version(0, 0, 1);
  }

  /// Returns the version of the aot_tools executable.
  @visibleForTesting
  Future<Version> getVersion() async {
    // Use 0.0.0 to allow callers to easily compare w/o checking for null.
    // If callers need to care about null, we can change this function to
    // return Version?.
    final noVersion = Version(0, 0, 0);
    final result = await _exec(['--version'], throwOnError: false);
    if (result.exitCode != ExitCode.success.code) {
      return noVersion;
    }
    final version = result.stdout
        .toString()
        // Hack to work around https://github.com/dart-lang/sdk/issues/61996
        // for local engine builds, which still run aot_tools via `dart run`.
        // It typically ends in a newline, but trim() will remove it.
        .replaceAll('Running build hooks...', '')
        .trim();
    return tryParseVersion(version) ?? noVersion;
  }

  /// Whether the current analyze_snapshot executable supports the
  /// `--dump-debug-info` flag.
  Future<bool> isLinkDebugInfoSupported() async {
    final result = await _exec(['link', '--help']);
    return result.stdout.toString().contains('dump-debug-info');
  }

  /// Whether the current aot_tools has the `link_metadata` command, added in
  /// Flutter 3.29.3. Older versions (back to 3.19.6) support
  /// `--dump-debug-info` but fail on `link_metadata` as an unknown command.
  Future<bool> isLinkMetadataSupported() async {
    final result = await _exec(['--help']);
    return result.stdout.toString().contains('link_metadata');
  }

  /// Whether the current aot_tools' `link_metadata` takes
  /// `--obfuscation-map`, which names the interpreted framework functions of
  /// an obfuscated patch. Older versions reject the flag as unknown.
  Future<bool> isLinkMetadataObfuscationMapSupported() async {
    final result = await _exec(['link_metadata', '--help']);
    return result.stdout.toString().contains('obfuscation-map');
  }

  /// Dump json metadata from a link debug result.
  ///
  /// [obfuscationMapPath] is the release's obfuscation map, for an obfuscated
  /// patch. It is passed on only when this aot_tools takes it (see
  /// [isLinkMetadataObfuscationMapSupported]); without it, an obfuscated
  /// patch's metadata leaves out the interpreted framework summary.
  // Added in Flutter 3.29.3
  Future<Map<String, dynamic>> getLinkMetadata({
    required String debugDir,
    String? workingDirectory,
    String? obfuscationMapPath,
  }) async {
    final passObfuscationMap =
        obfuscationMapPath != null &&
        await isLinkMetadataObfuscationMapSupported();
    final result = await _exec([
      'link_metadata',
      if (passObfuscationMap) '--obfuscation-map=$obfuscationMapPath',
      debugDir,
    ], workingDirectory: workingDirectory);
    final stdout = result.stdout.toString();
    final metadata = jsonDecode(stdout);
    if (metadata is! Map<String, dynamic>) {
      throw FormatException('Expected a JSON object', stdout);
    }
    return metadata;
  }

  /// Generate a link vmcode file from two AOT snapshots.
  Future<double?> link({
    required String base,
    required String patch,
    required String analyzeSnapshot,
    required String genSnapshot,
    required String kernel,
    required String outputPath,
    String? workingDirectory,
    String? dumpDebugInfoPath,
    int? ddMaxBytes,
    List<String> additionalArgs = const [],
  }) async {
    // We use the json lines format. https://jsonlines.org
    const linkJson = 'link.jsonl';
    final outputDir = p.dirname(outputPath);
    // aot-tools resolves --redirect-to against its own working directory, so
    // read the report back from the same place it was written.
    final linkJsonFile = File(
      p.join(workingDirectory ?? '', outputDir, linkJson),
    );
    final linkerUsesGenSnapshot = await _linkerUsesGenSnapshot();
    try {
      await _exec([
        'link',
        '--base=$base',
        '--patch=$patch',
        '--analyze-snapshot=$analyzeSnapshot',
        '--output=$outputPath',
        '--verbose',
        if (linkerUsesGenSnapshot) ...[
          '--gen-snapshot=$genSnapshot',
          '--kernel=$kernel',
          '--reporter=json',
          '--redirect-to=${p.join(outputDir, linkJson)}',
        ],
        if (ddMaxBytes != null) '--dd-max-bytes=$ddMaxBytes',
        if (dumpDebugInfoPath != null) '--dump-debug-info=$dumpDebugInfoPath',
        if (additionalArgs.isNotEmpty) ...['--', ...additionalArgs],
      ], workingDirectory: workingDirectory);
    } on AotToolsExecutionFailure catch (e) {
      if (linkerUsesGenSnapshot) {
        final linkFailure = _extractLinkFailure(linkJsonFile);
        if (linkFailure != null) {
          throw LinkFailureException(execFailure: e, linkFailure: linkFailure);
        }
      }
      rethrow;
    }

    return linkerUsesGenSnapshot ? _extractLinkPercentage(linkJsonFile) : null;
  }

  /// Returns the first `link_failure` event in the link JSONL output, or
  /// null if the file is missing, malformed, or contains no such event.
  Map<String, dynamic>? _extractLinkFailure(File file) {
    if (!file.existsSync()) return null;
    try {
      return const LineSplitter()
          .convert(file.readAsStringSync())
          .where((line) => line.isNotEmpty)
          .map(json.decode)
          .cast<Map<String, dynamic>>()
          .firstWhereOrNull((line) => line['type'] == 'link_failure');
    } on FormatException {
      return null;
    }
  }

  double? _extractLinkPercentage(File file) {
    if (!file.existsSync()) return null;
    final status = const LineSplitter()
        .convert(file.readAsStringSync())
        .map(json.decode)
        .cast<Map<String, dynamic>>()
        .toList();

    final linkSuccess = status.firstWhereOrNull(
      (line) => line['type'] == 'link_success',
    );
    return linkSuccess?['link_percentage'] as double?;
  }

  /// Whether the current analyze_snapshot executable supports the
  /// `--dump-blobs` flag.
  Future<bool> isGeneratePatchDiffBaseSupported() async {
    // This will always return a non-zero exit code because the input is a
    // (presumably) nonexistent file. If the --dump-blobs flag is supported,
    // the error message will contain something like: "Snapshot file does not
    // exist". If the flag is not supported, the error message will contain
    // "Unrecognized flags: dump_blobs"
    final result = await _exec(['--help']);
    return result.stdout.toString().contains('dump_blobs');
  }

  /// Uses the analyze_snapshot executable to write the data and isolate
  /// snapshots contained in [releaseSnapshot]. Returns the generated diff base
  /// file, written into [outputDirectory].
  ///
  /// [outputDirectory] must already exist. It is owned by the caller, which
  /// deletes it once the diff base is no longer needed.
  Future<File> generatePatchDiffBase({
    required File releaseSnapshot,
    required String analyzeSnapshotPath,
    required Directory outputDirectory,
  }) async {
    final outFile = File(p.join(outputDirectory.path, 'diff_base'));
    await _exec([
      'dump_blobs',
      '--analyze-snapshot=$analyzeSnapshotPath',
      '--output=${outFile.path}',
      '--snapshot=${releaseSnapshot.path}',
    ]);

    if (!outFile.existsSync()) {
      throw Exception(
        'Failed to generate patch diff base: output file does not exist',
      );
    }

    return outFile;
  }
}

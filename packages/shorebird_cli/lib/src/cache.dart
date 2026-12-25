import 'dart:ffi' show Abi;
import 'dart:io' hide Platform;

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:retry/retry.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/abi.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/cache_pruning.dart';
import 'package:shorebird_cli/src/checksum_checker.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/flutter_version_constraints.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/pinned_checksums.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_process.dart';

/// {@template cache_update_failure}
/// Thrown when a cache update fails.
/// This can occur if the artifact is unreachable or
/// if the download is interrupted.
/// {@endtemplate}
class CacheUpdateFailure implements Exception {
  /// {@macro cache_update_failure}
  const CacheUpdateFailure(this.message);

  /// The error message.
  final String message;

  @override
  String toString() => 'CacheUpdateFailure: $message';
}

/// A reference to a [Cache] instance.
final cacheRef = create(Cache.new);

/// The [Cache] instance available in the current zone.
Cache get cache => read(cacheRef);

/// {@template cache}
/// A class that manages the artifacts cached by Shorebird.
/// This class handles fetching and unpacking artifacts from various sources.
///
/// To access specific artifacts, it's generally recommended to use
/// [ShorebirdArtifacts] since uses the current Shorebird environment.
/// {@endtemplate}
class Cache {
  /// {@macro cache}
  Cache() {
    registerArtifact(PatchArtifact(cache: this, platform: platform));
    registerArtifact(BundleToolArtifact(cache: this, platform: platform));
    registerArtifact(AotToolsArtifact(cache: this, platform: platform));
    if (platform.isMacOS) {
      for (final targetArch in AnalyzeSnapshotMacosArtifact.targetArchs) {
        registerArtifact(
          AnalyzeSnapshotMacosArtifact(
            cache: this,
            platform: platform,
            targetArch: targetArch,
          ),
        );
      }
    }
  }

  /// Register a new [CachedArtifact] with the cache.
  void registerArtifact(CachedArtifact artifact) => _artifacts.add(artifact);

  /// Update all artifacts in the cache.
  ///
  /// [retryDelayFactor] is the delay between retries that doubles after every
  /// attempt. The default from the retry package is 200ms. This is settable for
  /// testing.
  Future<void> updateAll([
    Duration retryDelayFactor = const Duration(milliseconds: 200),
  ]) async {
    // Traced as a whole rather than per-artifact: the individual
    // downloads already show up as `network` spans, and what the summary
    // needs here is the total cold-cache cost including validation,
    // extraction and retries. Callers invoke this more than once per
    // command; the later calls no-op and contribute ~0ms.
    await shorebirdTracer.setupSpan(
      phase: SetupPhase.shorebirdCache,
      body: () async {
        for (final artifact in _artifacts) {
          if (!await artifact.isValid()) {
            await retry(
              artifact.update,
              maxAttempts: 3,
              delayFactor: retryDelayFactor,
              onRetry: (e) {
                logger
                  ..detail('Failed to update ${artifact.fileName}, retrying...')
                  ..detail(e.toString());
              },
            );
          }
          _markRevisionUsed(artifact);
        }
      },
    );
  }

  /// Records the use of [artifact]'s per-engine-revision directory, if it
  /// has one, so [pruneUnusedArtifacts] keeps it.
  void _markRevisionUsed(CachedArtifact artifact) {
    final directory = artifact.file.parent;
    if (!revisionDirectoryPattern.hasMatch(p.basename(directory.path))) return;
    if (directory.existsSync()) markUsed(directory);
  }

  /// Removes per-engine-revision artifact directories (for example
  /// `bin/cache/artifacts/aot-tools/<engine revision>`) that have not been
  /// used within [unusedCacheMaxAge], and returns the paths removed.
  ///
  /// Never removes the pinned Flutter's engine revision, and records it as
  /// used, so it gets the full [unusedCacheMaxAge] once it stops being
  /// pinned. Reads the pin from [shorebirdEnv], so call this outside any
  /// `flutterRevisionOverride` scope. Does nothing when the pinned engine
  /// revision cannot be read, since it cannot then be protected.
  ///
  /// Artifacts that live directly in their artifact directory (`patch`,
  /// `bundletool`) are replaced in place on update and are never pruned. A
  /// partially deleted revision directory fails [CachedArtifact.isValid] and
  /// is downloaded again on its next use.
  List<String> pruneUnusedArtifacts() {
    final artifactsDirectory = shorebirdArtifactsDirectory;
    if (!artifactsDirectory.existsSync()) return const [];

    final String pinned;
    try {
      pinned = shorebirdEnv.shorebirdEngineRevision;
    } on CacheCorruptedException catch (error) {
      logger.detail('Not pruning artifacts: $error');
      return const [];
    }

    final removed = <String>[];
    for (final artifactDirectory
        in artifactsDirectory.listSync().whereType<Directory>()) {
      for (final revisionDirectory
          in artifactDirectory.listSync().whereType<Directory>()) {
        if (p.basename(revisionDirectory.path) == pinned) {
          markUsed(revisionDirectory);
          continue;
        }
        if (!isUnusedRevisionDirectory(revisionDirectory)) continue;
        if (deleteIgnoringErrors(revisionDirectory)) {
          removed.add(revisionDirectory.path);
        }
      }
    }
    return removed;
  }

  /// Get a named directory from with the cache's artifact directory;
  /// for example, `foo` would return `bin/cache/artifacts/foo`.
  Directory getArtifactDirectory(String name) {
    return Directory(
      p.join(shorebirdArtifactsDirectory.path, p.withoutExtension(name)),
    );
  }

  /// Get a named directory from with the cache's preview directory;
  /// for example, `foo` would return `bin/cache/previews/foo`.
  Directory getPreviewDirectory(String name) {
    return Directory(
      p.join(shorebirdPreviewsDirectory.path, p.withoutExtension(name)),
    );
  }

  /// Suffix of the marker recording when a cached preview artifact was last
  /// used.
  ///
  /// The marker sits beside the artifact rather than inside it: an extra file
  /// in an `.app` bundle's root would break its code signature.
  static const previewLastUsedSuffix = '.shorebird_last_used';

  /// Records that the preview artifact at [artifactPath] was used just now.
  void markPreviewUsed(String artifactPath) =>
      touchStamp(File('$artifactPath$previewLastUsedSuffix'));

  /// The most previews [pruneUnusedPreviews] keeps, however recently used.
  static const maxCachedPreviews = 10;

  /// Removes cached previews (`bin/cache/previews/<app>/<artifact>`) beyond
  /// the [maxCachedPreviews] most recently used, any not used within
  /// [unusedCacheMaxAge], and stale staging directories left behind by runs
  /// that stopped, and returns the paths removed.
  ///
  /// A preview is every artifact sharing a name up to its extension, see
  /// [_previewName], so an Android release's `.aab` and the `.apks` built
  /// from it count once. Also
  /// removes markers whose artifact is gone and app directories left empty.
  /// A pruned preview is downloaded again on its next run.
  List<String> pruneUnusedPreviews() {
    final previewsDirectory = shorebirdPreviewsDirectory;
    if (!previewsDirectory.existsSync()) return const [];
    final appDirectories = previewsDirectory
        .listSync()
        .whereType<Directory>()
        .toList();

    final downloadCutoff = clock.now().subtract(releaseArtifactDownloadMaxAge);
    final removed = <String>[];
    final previews = <String, List<FileSystemEntity>>{};
    for (final appDirectory in appDirectories) {
      for (final artifact in appDirectory.listSync()) {
        if (artifact.path.endsWith(previewLastUsedSuffix)) continue;
        if (p
            .basename(artifact.path)
            .startsWith(
              releaseArtifactDownloadPrefix,
            )) {
          if (!artifact.statSync().modified.isAfter(downloadCutoff) &&
              deleteIgnoringErrors(artifact)) {
            removed.add(artifact.path);
          }
          continue;
        }
        previews
            .putIfAbsent(_previewName(artifact.path), () => [])
            .add(artifact);
      }
    }

    DateTime lastUsedOf(List<FileSystemEntity> artifacts) => artifacts
        .map(
          (artifact) => stampedTime(
            stamp: File('${artifact.path}$previewLastUsedSuffix'),
            fallback: artifact,
          ),
        )
        .reduce((a, b) => a.isAfter(b) ? a : b);

    final byRecency = [
      for (final artifacts in previews.values)
        (artifacts: artifacts, lastUsed: lastUsedOf(artifacts)),
    ]..sort((a, b) => b.lastUsed.compareTo(a.lastUsed));

    for (final (index, preview) in byRecency.indexed) {
      if (index < maxCachedPreviews && !isUnusedSince(preview.lastUsed)) {
        continue;
      }
      for (final artifact in preview.artifacts) {
        if (deleteIgnoringErrors(artifact)) removed.add(artifact.path);
      }
    }

    for (final appDirectory in appDirectories) {
      for (final stamp in appDirectory.listSync().whereType<File>()) {
        if (!stamp.path.endsWith(previewLastUsedSuffix)) continue;
        final artifactPath = stamp.path.substring(
          0,
          stamp.path.length - previewLastUsedSuffix.length,
        );
        if (FileSystemEntity.typeSync(artifactPath) ==
            FileSystemEntityType.notFound) {
          deleteIgnoringErrors(stamp);
        }
      }
      if (appDirectory.listSync().isEmpty) deleteIgnoringErrors(appDirectory);
    }
    return removed;
  }

  /// The preview a cached artifact at [path] belongs to: its path without the
  /// file extension, if it has one.
  ///
  /// Names are `<platform>_<version>_<artifact id>[.<extension>]`, and the
  /// version has dots of its own, so `linux_1.0.0_42` has no extension to
  /// strip. Only a purely alphabetic suffix (`.aab`, `.apks`, `.app`, `.exe`)
  /// is one.
  static String _previewName(String path) {
    final extension = p.extension(path);
    return _previewExtension.hasMatch(extension)
        ? path.substring(0, path.length - extension.length)
        : path;
  }

  static final _previewExtension = RegExp(r'^\.[a-z]+$');

  /// The Shorebird cache directory.
  static Directory get shorebirdCacheDirectory {
    return Directory(p.join(shorebirdEnv.shorebirdRoot.path, 'bin', 'cache'));
  }

  /// The Shorebird cached previews directory.
  static Directory get shorebirdPreviewsDirectory {
    return Directory(p.join(shorebirdCacheDirectory.path, 'previews'));
  }

  /// The Shorebird cached artifacts directory.
  static Directory get shorebirdArtifactsDirectory {
    return Directory(p.join(shorebirdCacheDirectory.path, 'artifacts'));
  }

  /// Where release artifacts downloaded by `shorebird patch` are kept between
  /// runs (see [ArtifactManager.downloadReleaseArtifact]).
  static Directory get shorebirdReleaseArtifactsDirectory {
    return Directory(p.join(shorebirdCacheDirectory.path, 'release_artifacts'));
  }

  /// Prefix of the temporary directory each release artifact download is
  /// written to before it moves into place.
  static const releaseArtifactDownloadPrefix = 'download-';

  /// How long a release artifact download's temporary directory is kept. One
  /// older than this was left by a run that stopped mid-download.
  static const releaseArtifactDownloadMaxAge = Duration(days: 1);

  /// Removes cached release artifacts not used within [unusedCacheMaxAge],
  /// and downloads left behind by runs that stopped, and returns the paths
  /// removed. A pruned release artifact is downloaded again by the next patch
  /// that needs it.
  List<String> pruneUnusedReleaseArtifacts() {
    final directory = shorebirdReleaseArtifactsDirectory;
    if (!directory.existsSync()) return const [];
    final downloadCutoff = clock.now().subtract(releaseArtifactDownloadMaxAge);
    final removed = <String>[];
    // Removing another run's download directory breaks the rule that only
    // the function that created a temporary directory deletes it, but a run
    // that stopped mid-download leaves one behind with nobody to delete it,
    // and a live download is never this old.
    for (final entry in directory.listSync()) {
      final modified = entry.statSync().modified;
      final isStale =
          p.basename(entry.path).startsWith(releaseArtifactDownloadPrefix)
          ? !modified.isAfter(downloadCutoff)
          : isUnusedSince(modified);
      if (isStale && deleteIgnoringErrors(entry)) removed.add(entry.path);
    }
    return removed;
  }

  final List<CachedArtifact> _artifacts = [];

  /// Where the Shorebird tools for the current engine revision are
  /// downloaded from: `shorebird/<engine revision>/` under
  /// [ShorebirdEnv.downloadUrl].
  String get shorebirdToolsBaseUrl =>
      '${shorebirdEnv.downloadUrl}/shorebird/${shorebirdEnv.shorebirdEngineRevision}';

  /// Clear the cache.
  Future<void> clear() async {
    final cacheDir = shorebirdCacheDirectory;
    if (cacheDir.existsSync()) {
      await cacheDir.delete(recursive: true);
    }
  }
}

/// {@template cached_artifact}
/// An artifact which is cached by Shorebird.
/// {@endtemplate}
abstract class CachedArtifact {
  /// {@macro cached_artifact}
  CachedArtifact({required this.cache, required this.platform});

  /// The cache instance to use.
  final Cache cache;

  /// The platform to use.
  final NativePlatform platform;

  /// The on-disk name of the artifact.
  String get fileName;

  /// Should the artifact be marked executable.
  bool get isExecutable;

  /// The URL from which the artifact can be downloaded. Returned as a
  /// future so subclasses can resolve runtime context (e.g. the active
  /// Flutter version) before deciding which artifact to fetch.
  Future<String> get storageUrl;

  /// Whether the artifact is required for Shorebird to function.
  /// If we fail to fetch it we will exit with an error.
  bool get required => true;

  /// The SHA256 checksum of the artifact binary.
  ///
  /// When null, the checksum is not verified and the downloaded artifact
  /// is assumed to be correct. Separately, [update] checks a download against
  /// the checksum the Flutter checkout pins for its URL, if any (see
  /// [pinnedChecksumFor]).
  String? get checksum;

  /// Extract the artifact from the provided [stream] to the [outputPath].
  Future<void> extractArtifact(http.ByteStream stream, String outputPath) {
    final file = File(p.join(outputPath, fileName))
      ..createSync(recursive: true);
    return stream.pipe(file.openWrite());
  }

  /// The artifact file on disk.
  File get file =>
      File(p.join(cache.getArtifactDirectory(fileName).path, fileName));

  /// Used to validate that the artifact was fully downloaded and extracted.
  File get stampFile => File('${file.path}.stamp');

  /// Whether the artifact is valid (has a matching checksum).
  Future<bool> isValid() async {
    if (!file.existsSync() || !stampFile.existsSync()) {
      return false;
    }

    if (checksum == null) {
      logger.detail(
        '''No checksum provided for $fileName, skipping file corruption validation''',
      );
      return true;
    }

    return checksumChecker.checkFile(file, checksum!);
  }

  /// Re-fetch the artifact from the storage URL.
  Future<void> update() async {
    // Clear any existing artifact files.
    await _delete();

    final updateProgress = logger.progress('Downloading $fileName...');

    final url = await storageUrl;
    // Looked up before the request, so a damaged list fails without one.
    final PinnedChecksum? pinned;
    try {
      pinned = pinnedChecksumFor(url);
    } catch (_) {
      updateProgress.fail();
      rethrow;
    }
    final request = http.Request('GET', Uri.parse(url));
    // Not for bundletool, which another host serves.
    if (url.startsWith('${shorebirdEnv.downloadUrl}/')) {
      if (flutterDownloadAccess.token case final token?) {
        request.headers[HttpHeaders.authorizationHeader] = 'Bearer $token';
      }
    }
    final http.StreamedResponse response;
    try {
      response = await httpClient.send(request);
    } catch (error) {
      updateProgress.fail();
      throw CacheUpdateFailure('''
Failed to download $fileName: $error
If you're behind a firewall/proxy, please, make sure shorebird_cli is
allowed to access $url.''');
    }

    if (response.statusCode != HttpStatus.ok) {
      if (!required && response.statusCode == HttpStatus.notFound) {
        logger.detail(
          '[cache] optional artifact: "$fileName" was not found, skipping...',
        );
        updateProgress.cancel();
        return;
      }

      updateProgress.fail();
      throw CacheUpdateFailure(
        '''Failed to download $fileName from $url: ${response.statusCode} ${response.reasonPhrase}''',
      );
    }

    updateProgress.complete();

    final extractProgress = logger.progress('Extracting $fileName...');
    final artifactDirectory = Directory(p.dirname(file.path));
    Directory? downloadDirectory;
    try {
      var stream = response.stream;
      if (pinned != null) {
        // Check the bytes as served (for the patch tool, the zip) before
        // extracting any of them.
        final directory = downloadDirectory = Directory.systemTemp
            .createTempSync();
        final download = File(p.join(directory.path, 'download'));
        await stream.pipe(download.openWrite());
        if (!checksumChecker.checkFile(download, pinned.sha256)) {
          throw CacheUpdateFailure(
            '''Failed to download $fileName from $url: checksum mismatch. ${pinned.source.path} pins ${pinned.path} to sha256 ${pinned.sha256}.''',
          );
        }
        stream = http.ByteStream(download.openRead());
      }
      await extractArtifact(stream, artifactDirectory.path);
    } catch (_) {
      extractProgress.fail();
      rethrow;
    } finally {
      downloadDirectory?.deleteTemporarySync();
    }

    final expectedChecksum = checksum;
    if (expectedChecksum == null) {
      logger.detail(
        '''No checksum provided for $fileName, skipping file corruption validation''',
      );
    } else if (!checksumChecker.checkFile(file, expectedChecksum)) {
      extractProgress.fail();
      // Delete the artifact directory, so if the download is retried, it will
      // be re-downloaded.
      artifactDirectory.deleteSync(recursive: true);
      throw CacheUpdateFailure(
        '''Failed to download $fileName from $url: checksum mismatch''',
      );
    }

    if (!platform.isWindows && isExecutable) {
      final result = await process.start('chmod', ['+x', file.path]);
      final exitCode = await result.exitCode;
      if (exitCode != 0) {
        extractProgress.fail('Failed to make $fileName executable');
        // No stamp is written, so the next run downloads the artifact again.
        throw CacheUpdateFailure(
          '''Failed to make $fileName executable: chmod exited with code $exitCode''',
        );
      }
    }

    extractProgress.complete();
    _writeStampFile();
  }

  // Writes a 0-byte file to indicate that the artifact was successfully
  // installed.
  void _writeStampFile() {
    stampFile.createSync(recursive: true);
  }

  Future<void> _delete() async {
    if (file.existsSync()) {
      await file.delete();
    }

    if (stampFile.existsSync()) {
      await stampFile.delete();
    }
  }
}

/// {@template aot_tools_artifact}
/// The aot_tools.dill artifact.
/// Used for linking and generating optimized AOT snapshots.
/// {@endtemplate}
class AotToolsArtifact extends CachedArtifact {
  /// {@macro aot_tools_artifact}
  AotToolsArtifact({required super.cache, required super.platform});

  @override
  String get fileName => 'aot-tools.dill';

  @override
  bool get isExecutable => false;

  /// The aot-tools are only available for revisions that support mixed-mode.
  @override
  bool get required => false;

  @override
  File get file => File(
    p.join(
      cache.getArtifactDirectory(fileName).path,
      shorebirdEnv.shorebirdEngineRevision,
      fileName,
    ),
  );

  @override
  Future<String> get storageUrl async =>
      '${cache.shorebirdToolsBaseUrl}/$fileName';

  @override
  String? get checksum => null;
}

/// {@template analyze_snapshot_macos_artifact}
/// The macOS analyze_snapshot executable for one target architecture.
/// Used to extract the Dart snapshot regions of a macOS release, which macOS
/// patches are diffed against.
/// {@endtemplate}
class AnalyzeSnapshotMacosArtifact extends CachedArtifact {
  /// {@macro analyze_snapshot_macos_artifact}
  AnalyzeSnapshotMacosArtifact({
    required super.cache,
    required super.platform,
    required this.targetArch,
  });

  /// The target architectures with a published analyze_snapshot.
  static const targetArchs = ['arm64', 'x64'];

  /// The architecture of the snapshots this executable reads.
  final String targetArch;

  /// The artifact name for the given [targetArch].
  static String fileNameFor(String targetArch) =>
      'analyze-snapshot-macos-$targetArch';

  @override
  String get fileName => fileNameFor(targetArch);

  @override
  bool get isExecutable => true;

  /// Only published for engines whose updater patches macOS against the Dart
  /// snapshot regions rather than the whole App binary.
  @override
  bool get required => false;

  @override
  File get file => File(
    p.join(
      cache.getArtifactDirectory(fileName).path,
      shorebirdEnv.shorebirdEngineRevision,
      fileName,
    ),
  );

  @override
  Future<String> get storageUrl async =>
      '${cache.shorebirdToolsBaseUrl}/$fileName';

  @override
  String? get checksum => null;
}

/// {@template patch_artifact}
/// The patch artifact which is used to apply binary patches.
/// {@endtemplate}
class PatchArtifact extends CachedArtifact {
  /// {@macro patch_artifact}
  PatchArtifact({required super.cache, required super.platform});

  @override
  String get fileName => platform.isWindows ? 'patch.exe' : 'patch';

  @override
  bool get isExecutable => true;

  @override
  Future<void> extractArtifact(
    http.ByteStream stream,
    String outputPath,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync();
    try {
      final artifactPath = p.join(tempDir.path, '$fileName.zip');
      await stream.pipe(File(artifactPath).openWrite());
      await artifactManager.extractZip(
        zipFile: File(artifactPath),
        outputDirectory: Directory(outputPath),
      );
    } finally {
      // Only the downloaded zip lives here; it's extracted to [outputPath].
      tempDir.deleteTemporarySync();
    }
  }

  @override
  Future<String> get storageUrl async {
    var artifactName = 'patch-';
    if (platform.isMacOS) {
      final useArm64 =
          abi.current == Abi.macosArm64 && await _supportsArm64Patch();
      artifactName += useArm64 ? 'darwin-arm64.zip' : 'darwin-x64.zip';
    } else if (platform.isLinux) {
      artifactName += 'linux-x64.zip';
    } else if (platform.isWindows) {
      artifactName += 'windows-x64.zip';
    }

    return '${cache.shorebirdToolsBaseUrl}/$artifactName';
  }

  Future<bool> _supportsArm64Patch() async {
    final revision = shorebirdEnv.flutterRevision;
    final version = await shorebirdFlutter.resolveFlutterVersion(revision);
    return arm64PatchSupportConstraint.isSatisfiedBy(
      version: version ?? arm64PatchSupportConstraint.minVersion,
      revision: revision,
    );
  }

  @override
  String? get checksum => null;
}

/// {@template bundle_tool_artifact}
/// The bundletool.jar artifact.
/// Used for interacting with Android app bundles (aab).
/// {@endtemplate}
class BundleToolArtifact extends CachedArtifact {
  /// {@macro bundle_tool_artifact}
  BundleToolArtifact({required super.cache, required super.platform});

  /// The pinned bundletool release.
  ///
  /// Bump this and [sha256] together with `scripts/update_bundletool.sh`,
  /// which the weekly `update_bundletool` workflow runs for us.
  static const version = '1.18.3';

  /// SHA-256 checksum of `bundletool-all-<version>.jar`.
  static const sha256 =
      'a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29';

  @override
  String get fileName => 'bundletool.jar';

  @override
  bool get isExecutable => false;

  @override
  Future<String> get storageUrl async => shorebirdEnv.bundletoolUrl;

  @override
  String? get checksum => sha256;
}

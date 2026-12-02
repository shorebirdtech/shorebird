import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/release_bundle.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/store_binary_check.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// {@template upload_command}
/// `shorebird upload <bundle>`
/// Publishes a release that `shorebird release --no-upload` built and saved.
/// {@endtemplate}
class UploadCommand extends ShorebirdCommand {
  /// {@macro upload_command}
  UploadCommand() {
    argParser.addOption(
      'verify',
      valueHelp: 'path',
      help:
          'The .aab, .apk or .ipa you ship to the store for this release. '
          'Before publishing, checks that it was built from the same build '
          'as the bundle: patches are built against the published release, '
          'and a device running a different build rejects them all.',
    );
  }

  @override
  String get name => 'upload';

  @override
  String get invocation => 'shorebird upload <bundle>';

  @override
  String get description =>
      'Publishes a release that `shorebird release --no-upload` built.\n\n'
      '`shorebird release --no-upload` builds a release, checks it, and saves '
      'it as a bundle (a zip under build/shorebird/) instead of uploading it. '
      'This command uploads that bundle and publishes the release, exactly as '
      '`shorebird release` would have. It does not need the project or a '
      'rebuild, so a release can be built before QA or signing, or on another '
      'machine, and published once it is approved. Patches can be made for '
      'the release once it is published.\n\n'
      'Pass --verify with the .aab, .apk or .ipa you ship to the store to '
      'check that it matches the bundle before anything is published.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird upload build/shorebird/release-1.0.0+1-android.zip '
        '--json',
      )}';

  @override
  Future<int> run() async {
    if (results.rest.length != 1) {
      return reportError(
        message: 'Pass the path of one release bundle to upload.',
        hint:
            'Usage: $invocation. `shorebird release --no-upload` prints the '
            "bundle's path when it saves one.",
      );
    }

    try {
      await shorebirdValidator.validatePreconditions(
        checkUserIsAuthenticated: true,
      );
    } on PreconditionFailedException catch (error) {
      return reportPreconditionFailure(error);
    }

    final bundleFile = File(results.rest.single);
    if (!bundleFile.existsSync()) {
      return reportError(
        message: 'No file at ${bundleFile.path}.',
        hint:
            '`shorebird release --no-upload` prints the path of the bundle it '
            'saves.',
        exitCode: ExitCode.noInput.code,
      );
    }
    final extractDirectory = Directory.systemTemp.createTempSync();
    try {
      final ReleaseBundle bundle;
      final readProgress = logger.progress('Reading release bundle');
      try {
        bundle = await ReleaseBundle.extract(
          file: bundleFile,
          directory: extractDirectory,
        );
      } on ReleaseBundleException catch (error) {
        readProgress.fail();
        return reportError(
          message: error.message,
          exitCode: ExitCode.data.code,
        );
      }
      readProgress.complete();
      if (results['verify'] case final String storeBinaryPath) {
        final exitCode = await _verify(bundle, File(storeBinaryPath));
        if (exitCode != null) return exitCode;
      }
      return await _publish(bundle);
    } finally {
      extractDirectory.deleteTemporarySync();
    }
  }

  /// Checks that [storeBinary] was built from the same build as [bundle].
  /// Returns null if it was, or the exit code to stop with if not.
  Future<int?> _verify(ReleaseBundle bundle, File storeBinary) async {
    if (!storeBinary.existsSync()) {
      return reportError(
        message: 'No file at ${storeBinary.path}.',
        hint:
            'Pass --verify the .aab, .apk or .ipa you ship to the store for '
            'this release.',
        exitCode: ExitCode.noInput.code,
      );
    }
    final progress = logger.progress(
      'Checking ${p.basename(storeBinary.path)} against the bundle',
    );
    final List<String> differences;
    try {
      differences = await StoreBinaryCheck.differences(
        bundle: bundle,
        storeBinary: storeBinary,
      );
    } on StoreBinaryException catch (error) {
      progress.fail();
      return reportError(message: error.message, exitCode: ExitCode.data.code);
    }
    if (differences.isEmpty) {
      progress.complete(
        '${p.basename(storeBinary.path)} matches the bundle',
      );
      return null;
    }
    progress.fail();
    return reportError(
      message:
          '${storeBinary.path} was not built from the same build as this '
          'bundle, so patches for release ${bundle.releaseVersion} would not '
          'install on devices running it:\n'
          '${differences.map((line) => '  - $line').join('\n')}',
      hint:
          'Upload the bundle that `shorebird release --no-upload` saved in '
          'the same run that built ${p.basename(storeBinary.path)}, or '
          'rebuild and ship both from one build. Nothing was published.',
      code: JsonErrorCode.preconditionFailed,
      exitCode: ExitCode.data.code,
    );
  }

  /// Creates or reuses the release [bundle] is for, uploads its artifacts and
  /// marks it active: what `shorebird release` does once it has built.
  Future<int> _publish(ReleaseBundle bundle) async {
    final appId = bundle.appId;
    final platform = bundle.platform;
    final app = await codePushClientWrapper.getApp(appId: appId);

    // As `shorebird release` checks before building: the server refuses an
    // unsigned release when the app's enterprise requires patch signing, and
    // the policy may have changed since the bundle was built.
    final signingMode = bundle.signing?.mode ?? ReleaseSigningMode.unsigned;
    if ((app.patchSigningRequired ?? false) &&
        signingMode == ReleaseSigningMode.unsigned) {
      return reportError(
        message:
            '${app.enterpriseName ?? 'Your enterprise'} requires patch '
            'signing, but this bundle was built without it.',
        hint:
            'Build the bundle again without --no-patch-signing: '
            'shorebird release --no-upload.',
        exitCode: ExitCode.noPerm.code,
      );
    }

    final existingRelease = await codePushClientWrapper.maybeGetRelease(
      appId: appId,
      releaseVersion: bundle.releaseVersion,
    );
    final isActive = existingRelease?.isActiveOn(platform) ?? false;
    if (existingRelease != null) {
      if (!isActive || !await _addsToActiveRelease(existingRelease, bundle)) {
        codePushClientWrapper.ensureReleaseIsNotActive(
          release: existingRelease,
          platform: platform,
        );
      }
      // All artifacts of a release must be built with the same Flutter
      // revision.
      if (existingRelease.flutterRevision != bundle.flutterRevision) {
        final existingFlutter = [
          ?existingRelease.flutterVersion,
          '(${existingRelease.flutterRevision})',
        ].join(' ');
        return reportError(
          message:
              'Release ${bundle.releaseVersion} already exists, built with '
              'Flutter $existingFlutter, '
              'but this bundle was '
              'built with Flutter revision ${bundle.flutterRevision}. All '
              'platforms of a release must be built with the same Flutter '
              'revision.',
          hint:
              'Rebuild the bundle with '
              '--flutter-version=${existingRelease.flutterRevision}, or bump '
              'the release version.',
          code: JsonErrorCode.softwareError,
          exitCode: ExitCode.software.code,
        );
      }
    }

    logger.info('''

${styleBold.wrap(lightGreen.wrap('🚀 Ready to publish a release!'))}

📱 App: ${lightCyan.wrap(app.displayName)} ${lightCyan.wrap('($appId)')}
${bundle.flavor == null ? '' : '🍧 Flavor: ${lightCyan.wrap(bundle.flavor)}\n'}📦 Release Version: ${lightCyan.wrap(bundle.releaseVersion)}
🕹️  Platform: ${lightCyan.wrap(platform.name)}
🐦 Flutter Revision: ${lightCyan.wrap(bundle.flutterRevision)}
${switch (bundle.signing?.mode) {
      ReleaseSigningMode.managed => '🔏 Patch Signing: ${lightCyan.wrap('Shorebird-managed key')}\n',
      ReleaseSigningMode.customer => '🔏 Patch Signing: ${lightCyan.wrap('your key')}\n',
      ReleaseSigningMode.unsigned => '🔏 Patch Signing: ${yellow.wrap('off')}\n',
      null => '',
    }}''');

    final release =
        existingRelease ??
        await codePushClientWrapper.createRelease(
          appId: appId,
          version: bundle.releaseVersion,
          flutterRevision: bundle.flutterRevision,
          flutterVersion: bundle.flutterVersion,
          platform: platform,
        );
    // A release already active on this platform (one this bundle adds an
    // architecture to) stays active, so its devices keep getting patches
    // while this uploads, as with `shorebird release`.
    if (!isActive) {
      await codePushClientWrapper.updateReleaseStatus(
        appId: appId,
        releaseId: release.id,
        platform: platform,
        status: ReleaseStatus.draft,
      );
    }
    await codePushClientWrapper.uploadReleaseArtifacts(
      appId: appId,
      releaseId: release.id,
      artifacts: bundle.artifacts,
      signing: bundle.signing,
    );
    if (bundle.supplement case final supplement?) {
      await codePushClientWrapper.uploadReleaseArtifacts(
        appId: appId,
        releaseId: release.id,
        artifacts: [supplement],
        signing: bundle.signing,
        message: 'Uploading supplement artifacts',
      );
    }
    // The bundle holds symbols only if crash reporting was on when it was
    // built; `shorebird release` uploads them only while it is still on.
    if (app.crashReportingEnabled) {
      for (final symbols in bundle.symbols) {
        await codePushClientWrapper.createReleaseSymbols(
          appId: appId,
          releaseId: release.id,
          platform: platform,
          arch: symbols.arch,
          format: SymbolsFormat.sbsymbols,
          symbols: symbols.file,
        );
      }
    }
    await codePushClientWrapper.updateReleaseStatus(
      appId: appId,
      releaseId: release.id,
      platform: platform,
      status: ReleaseStatus.active,
      metadata: bundle.metadata,
    );

    if (isJsonMode) {
      // The same shape as `shorebird release --json`, with the release as it
      // is now. Best-effort: the release is published, so a failed refresh
      // falls back to the release in hand rather than failing the run.
      Release? refreshed;
      try {
        refreshed = await codePushClientWrapper.maybeGetRelease(
          appId: appId,
          releaseVersion: bundle.releaseVersion,
        );
      } on Exception {
        refreshed = null;
      }
      emitJsonSuccess({
        'app_id': appId,
        'platforms': [platform.name],
        'releases': [(refreshed ?? release).toJson()],
      });
      return ExitCode.success.code;
    }

    final patchCommand = [
      'shorebird patch',
      '--platforms=${bundle.releaseType.cliName}',
      if (bundle.flavor case final flavor?) '--flavor=$flavor',
      if (bundle.target case final target?) '--target=$target',
      '--release-version=${bundle.releaseVersion}',
    ].join(' ');
    logger
      ..success('\n✅ Published Release ${bundle.releaseVersion}!')
      ..info(
        'To create a patch for this release, run '
        '${lightCyan.wrap(patchCommand)}',
      );
    return ExitCode.success.code;
  }

  /// Whether [bundle] may add its artifacts to [release], which is already
  /// active on the bundle's platform: the rule `shorebird release` applies
  /// (`Releaser.addsToActiveRelease`). Windows builds one architecture per
  /// machine, so a bundle may add an architecture the release doesn't have
  /// yet; any other platform's release is complete once active.
  Future<bool> _addsToActiveRelease(
    Release release,
    ReleaseBundle bundle,
  ) async {
    if (bundle.platform != ReleasePlatform.windows) return false;
    for (final artifact in bundle.artifacts) {
      final existing = await codePushClientWrapper.maybeGetReleaseArtifact(
        appId: release.appId,
        releaseId: release.id,
        arch: artifact.arch,
        platform: bundle.platform,
      );
      if (existing != null) return false;
    }
    return true;
  }
}

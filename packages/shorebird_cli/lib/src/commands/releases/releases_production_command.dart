import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/app_scoped_command.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// The platforms whose releases can be production, the ones an app store
/// reports on, each with its field in [ReleaseProduction].
final _productionPlatforms =
    <ReleasePlatform, ReleasePlatformProduction? Function(ReleaseProduction)>{
      ReleasePlatform.android: (production) => production.android,
      ReleasePlatform.ios: (production) => production.ios,
    };

/// `--set` values, mapped to the API's settings.
const _settings = {
  'production': ReleaseProductionSetting.production,
  'not-production': ReleaseProductionSetting.notProduction,
  'automatic': ReleaseProductionSetting.automatic,
};

/// The API's production sources, as the CLI names them.
const _sources = {'app_store': 'App Store', 'google_play': 'Google Play'};

/// {@template releases_production_command}
/// `shorebird releases production`
/// Show or set whether a release is production on each platform.
/// {@endtemplate}
class ReleasesProductionCommand extends ShorebirdCommand with AppScopedCommand {
  /// {@macro releases_production_command}
  ReleasesProductionCommand() {
    argParser
      ..addOption(
        CommonArguments.releaseVersionArg.name,
        help: CommonArguments.releaseVersionArg.description,
        mandatory: true,
      )
      ..addOption(
        'platform',
        allowed: _productionPlatforms.keys.map((p) => p.value),
        help:
            'Show or set only this platform. When omitted, every Android and '
            'iOS platform the release has.',
      )
      ..addOption(
        'set',
        allowed: _settings.keys,
        allowedHelp: {
          'production': 'Mark the release production.',
          'not-production': 'Mark the release not production.',
          'automatic':
              'Let the App Store or Google Play status decide (the default).',
        },
        help: 'Change the production setting. When omitted, shows it.',
      );
    addAppScopeOptions();
  }

  @override
  String get name => 'production';

  @override
  String get description =>
      'Show or set whether a release is production on each platform.\n\n'
      'A release platform is production when the App Store says the version '
      'went live, when Google Play says the version code was published, or '
      'when someone marked it production. Marking it production or not '
      'production overrides the store; automatic lets the store decide '
      'again.\n\n'
      'Example output:\n'
      '  android:  production (Google Play)\n'
      '  ios:      not production (automatic)\n\n'
      'Examples:\n'
      '  shorebird releases production --release-version 1.0.0+1\n'
      '  shorebird releases production --release-version 1.0.0+1 '
      '--platform ios --set production\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird releases production --app-id <id> '
        '--release-version 1.0.0+1 --json',
      )}';

  @override
  Future<int> run() async {
    final (:appId, :errorCode) = await resolveAppId();
    if (errorCode != null) return errorCode;

    final releaseVersion =
        results[CommonArguments.releaseVersionArg.name] as String;
    final platform = ReleasePlatform.maybeFromJson(
      results['platform'] as String?,
    );
    final setArg = results['set'] as String?;
    final setting = setArg == null ? null : _settings[setArg];

    Release? maybeRelease;
    final fetchError = await guardApiCall(
      () async => maybeRelease = await codePushClientWrapper.maybeGetRelease(
        appId: appId,
        releaseVersion: releaseVersion,
      ),
      code: JsonErrorCode.fetchFailed,
      message: 'Failed to fetch releases for app "$appId".',
    );
    if (fetchError != null) return fetchError;

    final release = maybeRelease;
    if (release == null) {
      return reportError(
        message: 'No release with version "$releaseVersion" for app "$appId".',
        hint:
            'Run "shorebird releases list --app-id $appId" to see its '
            'release versions.',
      );
    }

    final platforms = [
      for (final p in _productionPlatforms.keys)
        if (release.hasPlatform(p) && (platform == null || p == platform)) p,
    ];
    if (platforms.isEmpty) {
      final releasePlatforms =
          release.platforms.keys.map((p) => p.value).toList()..sort();
      final available = releasePlatforms.isEmpty
          ? 'none'
          : releasePlatforms.join(', ');
      return reportError(
        message: platform == null
            ? 'Release "$releaseVersion" has no Android or iOS platform.'
            : 'Release "$releaseVersion" has no ${platform.value} platform.',
        hint: 'Platforms on this release: $available',
      );
    }

    final answers = <ReleasePlatform, ReleasePlatformProduction>{};
    if (setting == null) {
      late final ReleaseProduction production;
      final getError = await guardApiCall(
        () async =>
            production = await codePushClientWrapper.getReleaseProduction(
              appId: appId,
              releaseId: release.id,
            ),
        code: JsonErrorCode.fetchFailed,
        message:
            'Failed to fetch the production state of release '
            '"$releaseVersion".',
      );
      if (getError != null) return getError;
      for (final p in platforms) {
        if (_productionPlatforms[p]!(production) case final answer?) {
          answers[p] = answer;
        } else if (!isJsonMode) {
          logger.warn(
            'The server sent no production answer for ${p.value}.',
          );
        }
      }
    } else {
      for (final p in platforms) {
        // A platform set before this one stays set when this one fails.
        // Setting is idempotent, so rerunning the command is safe.
        final alreadySet = answers.isEmpty
            ? ''
            : ' ${answers.keys.map((p) => p.value).join(', ')} was already '
                  'set to $setArg; rerunning the command is safe.';
        final int? setError;
        try {
          setError = await guardApiCall(
            () async => answers[p] = await codePushClientWrapper
                .setReleasePlatformProduction(
                  appId: appId,
                  releaseId: release.id,
                  platform: p,
                  setting: setting,
                ),
            code: JsonErrorCode.softwareError,
            message:
                'Failed to set the ${p.value} production setting of release '
                '"$releaseVersion".$alreadySet',
          );
        } on ProcessExit {
          if (alreadySet.isNotEmpty) logger.warn(alreadySet.trim());
          rethrow;
        }
        if (setError != null) return setError;
      }
    }

    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': appId,
        'release_id': release.id,
        'release_version': releaseVersion,
        'production': {
          for (final MapEntry(key: p, value: answer) in answers.entries)
            p.value: answer.toJson(),
        },
      });
      return ExitCode.success.code;
    }

    if (setArg != null) {
      logger.success(
        'Set the production setting of release "$releaseVersion" to $setArg.',
      );
    }
    for (final MapEntry(key: p, value: answer) in answers.entries) {
      logger.info('${'${p.value}:'.padRight(10)}${describe(answer)}');
    }
    return ExitCode.success.code;
  }

  /// Describes [answer] in one line: whether the platform is production and
  /// why.
  ///
  /// A marked setting decides on its own; otherwise the platform is
  /// production when the server names a store as the source.
  static String describe(ReleasePlatformProduction answer) => switch ((
    answer.setting,
    answer.source,
  )) {
    ('production', _) => 'production (marked production)',
    ('not_production', _) => 'not production (marked not production)',
    (final setting, null) => 'not production ($setting)',
    (_, final String source) => 'production (${_sources[source] ?? source})',
  };
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:retry/retry.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/oidc_credential_source.dart';
import 'package:shorebird_cli/src/auth/shorebird_oauth.dart' as shorebird_oauth;
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';

/// The environment variable a gated Flutter reads its download token from,
/// and sends as a bearer token to `FLUTTER_STORAGE_BASE_URL`.
const downloadTokenEnvVar = 'SHOREBIRD_DOWNLOAD_TOKEN';

/// The `audience` of the token exchange that mints a download token.
const downloadTokenAudience = 'https://download.shorebird.dev';

/// The `subject_token_type` naming an OAuth access token (RFC 8693 section 3).
const accessTokenType = 'urn:ietf:params:oauth:token-type:access_token';

/// The `subject_token_type` naming a Shorebird API key.
const apiKeyTokenType = 'urn:shorebird:params:oauth:token-type:api_key';

/// A reference to a [FlutterDownloadAccess] instance.
final flutterDownloadAccessRef = create(FlutterDownloadAccess.new);

/// The [FlutterDownloadAccess] instance available in the current zone.
FlutterDownloadAccess get flutterDownloadAccess =>
    read(flutterDownloadAccessRef);

/// Access to builds of gated Flutter lines (such as `3.44-lts`),
/// which the download host serves only to an account whose organization has
/// access to the line.
///
/// [authorize] checks that access and gets the token to download with. The
/// token lasts an hour, is kept in memory only, and must never be logged.
class FlutterDownloadAccess {
  /// Creates a [FlutterDownloadAccess] with no tokens yet.
  FlutterDownloadAccess({
    this.exchangeTimeout = const Duration(seconds: 10),
    this.refreshTimeout = const Duration(seconds: 30),
  });

  final _gated = <String>{};
  final _tokens = <String, _DownloadToken>{};

  /// How long the auth service may take to answer an exchange. One that
  /// accepts a connection and never answers must not hang every `flutter` run.
  final Duration exchangeTimeout;

  /// How long it may take to refresh the login first. Longer, since abandoning
  /// a refresh can cost the login: it replaces the refresh token.
  final Duration refreshTimeout;

  /// How long a token must still last to be used for another build: longer
  /// than a build takes to download what it needs.
  static const _minimumLifetime = Duration(minutes: 15);

  /// Whether [authorize] found Flutter [revision] to be a gated build.
  bool isGated(String revision) => _gated.contains(revision);

  /// The token to download the active Flutter's artifacts with, or null when
  /// it isn't gated or [authorize] got none.
  String? get token =>
      _tokens.isEmpty ? null : _tokens[shorebirdEnv.flutterRevision]?.value;

  /// Gets the download token for Flutter [revision], which is checked out, if
  /// it is a gated build, and does nothing for any other.
  ///
  /// Throws a [CommandError] saying why when nobody is signed in or no
  /// organization of theirs has access. When the auth service can't be
  /// reached, a Flutter that [isInstalled] runs without a token, so it works
  /// offline as any installed Flutter does.
  Future<void> authorize({
    required String revision,
    required bool isInstalled,
  }) async {
    final current = _tokens[revision];
    if (current != null &&
        clock.now().isBefore(current.expiresAt.subtract(_minimumLifetime))) {
      return;
    }
    final line = shorebirdFlutter.accessLine(revision: revision);
    if (line == null) return;
    _gated.add(revision);
    if (!_sendsTokens) {
      logger.detail(
        'Flutter $line needs a download token, which is never sent to '
        '${shorebirdEnv.downloadUrl}.',
      );
      return;
    }

    if (!auth.isAuthenticated) {
      final problem = notSignedInProblem();
      throw CommandError(
        message:
            "Flutter $line is part of Shorebird's Flutter LTS, which needs you "
            'to be signed in.',
        hint: [
          if (auth.unavailableCredentialsReason != null) problem.message,
          ?problem.hint,
        ].join('\n'),
        exitCode: ExitCode.noUser,
      );
    }

    final _DownloadToken token;
    try {
      token = await _mint();
    } on _AuthUnreachable catch (error) {
      if (isInstalled) {
        // The failed refresh has printed an error that reads as final.
        if (error.isReported) {
          logger.info('Running the installed Flutter $line anyway.');
        }
        logger.detail('Running Flutter $line without a new token: $error');
        return;
      }
      throw CommandError(
        message: 'Could not check your access to Flutter $line: $error',
        exitCode: ExitCode.tempFail,
      );
    } on _MintRefused catch (error) {
      throw CommandError(
        message: 'Could not check your access to Flutter $line: $error',
        hint: error.isCredentialRefused ? _newCredentialHint : null,
        exitCode: error.isCredentialRefused
            ? ExitCode.noUser
            : ExitCode.software,
      );
    }

    if (!_linesOf(token.value).contains(line)) {
      throw CommandError(
        message:
            "Flutter $line is part of Shorebird's Flutter LTS. Your "
            "organization doesn't have access to it.",
        hint: 'Contact josh@shorebird.dev to add it.',
        exitCode: ExitCode.noPerm,
      );
    }
    _tokens[revision] = token;
  }

  /// What to do about a credential the auth service refused, or null for a
  /// CI job's OIDC sign-in, which is new each time.
  static String? get _newCredentialHint {
    if (auth.isUsingApiKey) {
      return 'Set $shorebirdTokenEnvVar to a new service account key: '
          '$serviceAccountsUrl';
    }
    return auth.isUsingGitHubActionsOidc ? null : 'Run: shorebird login';
  }

  /// Whether the download host may be sent a token: Shorebird's own, never a
  /// `SHOREBIRD_DOWNLOAD_URL` mirror. A token from the dev auth service opens
  /// nothing but dev's downloads, whose host has no fixed name, so it may go
  /// to whichever https host is set.
  bool get _sendsTokens =>
      shorebirdEnv.downloadUrl == defaultDownloadUrl ||
      (shorebirdEnv.downloadUrl.startsWith('https://') &&
          shorebirdEnv.authServiceUri == Uri.parse(devAuthServiceUrl));

  /// Exchanges the credential the CLI signs in with for a download token
  /// (RFC 8693).
  Future<_DownloadToken> _mint() async {
    final String credential;
    try {
      credential = await auth.accessToken().timeout(refreshTimeout);
    } on TimeoutException {
      throw const _AuthUnreachable('the auth service did not answer.');
    } on ProcessExit catch (error) {
      // It has said what failed.
      if (error.exitCode != ExitCode.tempFail.code) rethrow;
      throw const _AuthUnreachable(
        'your login could not be refreshed.',
        isReported: true,
      );
    }
    final requestedAt = clock.now();
    // The shared client never repeats a POST. Repeating this one is safe:
    // neither credential is single-use.
    final response = await retry(
      () => _exchange(credential),
      retryIf: (error) => error is _AuthUnreachable && error.isRetryable,
      maxAttempts: 3,
    );

    final Object? json;
    try {
      json = jsonDecode(response.body);
    } on FormatException {
      throw _MintRefused(
        'the auth service sent an unexpected answer (${response.statusCode}).',
      );
    }
    if (response.statusCode == HttpStatus.ok) {
      if (json case {
        'access_token': final String value,
        'expires_in': final int expiresIn,
      }) {
        return (
          value: value,
          expiresAt: requestedAt.add(Duration(seconds: expiresIn)),
        );
      }
      throw const _MintRefused('the auth service sent no token.');
    }
    final error = json is Map ? json['error'] : null;
    final description = json is Map ? json['error_description'] : null;
    throw _MintRefused(
      '${description ?? error ?? response.statusCode}',
      isCredentialRefused: error == 'invalid_grant',
    );
  }

  Future<http.Response> _exchange(String credential) async {
    final http.Response response;
    try {
      response = await httpClient
          .post(
            shorebird_oauth.tokenEndpointFor(shorebirdEnv.authServiceUri),
            body: {
              'grant_type': tokenExchangeGrantType,
              'audience': downloadTokenAudience,
              'subject_token_type': auth.isUsingApiKey
                  ? apiKeyTokenType
                  : accessTokenType,
              'subject_token': credential,
            },
          )
          .timeout(exchangeTimeout);
    } on TimeoutException {
      throw const _AuthUnreachable('the auth service did not answer.');
    } on Exception catch (error, stackTrace) {
      throw _AuthUnreachable(
        'the auth service could not be reached ($error).',
        isRetryable: isRetryableException(error, stackTrace),
      );
    }
    if (isRetryableResponse(response) ||
        response.statusCode == HttpStatus.tooManyRequests) {
      throw _AuthUnreachable(
        'the auth service answered ${response.statusCode}.',
        isRetryable: true,
      );
    }
    return response;
  }

  /// The lines [token], a JWT, says its account may download. Read without
  /// checking the signature: the download host does that, and this only
  /// decides which message to show.
  static List<Object?> _linesOf(String token) {
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(token.split('.')[1])),
      );
      if (jsonDecode(payload) case {'flutter_lines': final List<Object?> it}) {
        return it;
      }
    } on Exception catch (error) {
      logger.detail('Could not read the download token: ${error.runtimeType}');
      // `split('.')[1]` of something that isn't a JWT.
      // ignore: avoid_catching_errors
    } on RangeError {
      logger.detail('The download token is not a JWT.');
    }
    return const [];
  }
}

/// A download token and when it expires.
typedef _DownloadToken = ({String value, DateTime expiresAt});

/// The auth service gave no answer about the account's access.
class _AuthUnreachable implements Exception {
  const _AuthUnreachable(
    this.message, {
    this.isRetryable = false,
    this.isReported = false,
  });
  final String message;

  /// Whether asking again now may work.
  final bool isRetryable;

  /// Whether the user has been shown an error about it already.
  final bool isReported;
  @override
  String toString() => message;
}

/// The auth service refused the exchange.
class _MintRefused implements Exception {
  const _MintRefused(this.message, {this.isCredentialRefused = false});
  final String message;

  /// Whether signing in again may help: the login or API key is no longer
  /// good.
  final bool isCredentialRefused;
  @override
  String toString() => message;
}

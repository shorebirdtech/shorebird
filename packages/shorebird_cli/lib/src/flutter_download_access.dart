import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:retry/retry.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/oidc_credential_source.dart';
import 'package:shorebird_cli/src/auth/shorebird_oauth.dart' as shorebird_oauth;
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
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
  final _gated = <String>{};
  final _tokens = <String, String>{};

  /// Whether [authorize] found Flutter [revision] to be a gated build.
  bool isGated(String revision) => _gated.contains(revision);

  /// The token to download the active Flutter's artifacts with, or null when
  /// it isn't gated or [authorize] got none.
  String? get token =>
      _tokens.isEmpty ? null : _tokens[shorebirdEnv.flutterRevision];

  /// Gets the download token for Flutter [revision] if it is a gated build,
  /// and does nothing for any other.
  ///
  /// Reports why and throws a [ProcessExit] when nobody is signed in or no
  /// organization of theirs has access. When the auth service can't be
  /// reached, a Flutter that [isInstalled] runs without a token, so it works
  /// offline as any installed Flutter does.
  Future<void> authorize({
    required String revision,
    required bool isInstalled,
  }) async {
    if (_tokens.containsKey(revision)) return;
    final line = await shorebirdFlutter.ltsLineForRevision(revision);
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
      logger.err(
        "Flutter $line is part of Shorebird's Flutter LTS, which needs you "
        'to be signed in.',
      );
      final reason = auth.unavailableCredentialsReason;
      logger.info(
        reason == null
            ? _signInHint
            : [reason.message, ?reason.hint].join('\n'),
      );
      throw ProcessExit(ExitCode.noUser.code);
    }

    final String token;
    try {
      token = await _mint();
    } on _AuthUnreachable catch (error) {
      if (isInstalled) {
        logger.detail('Running Flutter $line without a token: $error');
        return;
      }
      logger.err('Could not check your access to Flutter $line: $error');
      throw ProcessExit(ExitCode.tempFail.code);
    } on _MintRefused catch (error) {
      logger.err('Could not check your access to Flutter $line: $error');
      if (!error.isCredentialRefused) {
        throw ProcessExit(ExitCode.software.code);
      }
      logger.info(_signInHint);
      throw ProcessExit(ExitCode.noUser.code);
    }

    if (!_linesOf(token).contains(line)) {
      logger
        ..err(
          "Flutter $line is part of Shorebird's Flutter LTS. Your "
          "organization doesn't have access to it.",
        )
        ..info('Contact josh@shorebird.dev to add it.');
      throw ProcessExit(ExitCode.noPerm.code);
    }
    _tokens[revision] = token;
  }

  static const _signInHint =
      'Run: shorebird login\n'
      'In CI, set $shorebirdTokenEnvVar.';

  /// Whether the download host may be sent a token: Shorebird's own, never a
  /// `SHOREBIRD_DOWNLOAD_URL` mirror. A token from the dev auth service opens
  /// nothing but dev's downloads, whose host has no fixed name, so it may go
  /// to whichever host is set.
  bool get _sendsTokens =>
      shorebirdEnv.downloadUrl == defaultDownloadUrl ||
      shorebirdEnv.hostedEnvironment == devEnvironment;

  /// Exchanges the credential the CLI signs in with for a download token
  /// (RFC 8693).
  Future<String> _mint() async {
    final String credential;
    try {
      credential = await auth.accessToken();
    } on ProcessExit catch (error) {
      // It has said what failed.
      if (error.exitCode != ExitCode.tempFail.code) rethrow;
      throw const _AuthUnreachable('your login could not be refreshed.');
    }
    // Repeating the exchange is safe: neither credential is single-use.
    final response = await retry(
      () => _exchange(credential),
      retryIf: (error) => error is _AuthUnreachable,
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
      if (json case {'access_token': final String token}) return token;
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
      response = await httpClient.post(
        shorebird_oauth.tokenEndpointFor(shorebirdEnv.authServiceUri),
        body: {
          'grant_type': tokenExchangeGrantType,
          'audience': downloadTokenAudience,
          'subject_token_type': auth.isUsingApiKey
              ? apiKeyTokenType
              : accessTokenType,
          'subject_token': credential,
        },
      );
    } on Exception catch (error) {
      throw _AuthUnreachable('the auth service could not be reached ($error).');
    }
    if (response.statusCode >= HttpStatus.internalServerError ||
        response.statusCode == HttpStatus.tooManyRequests) {
      throw _AuthUnreachable(
        'the auth service answered ${response.statusCode}.',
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

/// The auth service gave no answer about the account's access.
class _AuthUnreachable implements Exception {
  const _AuthUnreachable(this.message);
  final String message;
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

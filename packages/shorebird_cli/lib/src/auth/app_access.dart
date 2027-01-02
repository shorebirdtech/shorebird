import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';

/// The server's error code when an app does not exist, or the account that
/// asked has no role in its organization. It does not say which.
const appNotFoundCode = 'app_not_found';

/// The server's error code when the account that asked can see the app but
/// its role does not allow the request.
const appPermissionsInsufficientCode =
    'app_permissions_insufficient_permissions';

/// A reference to an [AppAccess] instance.
final appAccessRef = create(AppAccess.new);

/// The [AppAccess] instance available in the current zone, or a new one,
/// which knows of no refusals, where none is provided.
AppAccess get appAccess => read(appAccessRef, orElse: AppAccess.new);

/// Who was refused an app, and who could use it instead.
class AppRefusal {
  /// Creates an [AppRefusal].
  const AppRefusal({required this.account, this.other});

  /// What the refused request was authenticated with, such as the email of
  /// an account.
  final String account;

  /// The email of another account logged in on this machine that can see the
  /// app, and how to use it, or null when none can.
  final ({String email, String howToUse})? other;

  /// Names the other account that can see the app and says how to use it, or
  /// null when there is none.
  String? get otherAccount => switch (other) {
    (:final email, :final howToUse) =>
      '$email, also logged in on this machine, can see it. $howToUse',
    null => null,
  };

  /// What to add to the server's own error, whose code is [code].
  String explanationFor(Object? code) => [
    'Tried as $account.',
    if (code == appPermissionsInsufficientCode)
      // Who can see the app is known, not whose role is enough.
      ?switch (other) {
        (:final email, :final howToUse) =>
          '$email, also logged in on this machine, can see the app too, and '
              'may have another role. $howToUse',
        null => null,
      }
    else
      ?otherAccount,
  ].join('\n');
}

/// Explains requests about an app that the server refused, for someone who
/// may be using the wrong one of several accounts.
///
/// [watch] notices a refusal as the response arrives, when it can still ask
/// the server about the other accounts, and whatever reports the error adds
/// [explanationFor] it.
class AppAccess {
  /// One check per app, as requests made together are refused together, and
  /// refreshing an account's login twice at once could end its session.
  final _checks = <String, Future<AppRefusal>>{};

  AppRefusal? _latest;

  /// What to add to an error of the server whose code is [code], or null when
  /// it refused no app.
  String? explanationFor(Object? code) =>
      _isRefusal(code) ? _latest?.explanationFor(code) : null;

  static bool _isRefusal(Object? code) =>
      code == appNotFoundCode || code == appPermissionsInsufficientCode;

  /// Finds who was refused the app with [appId], and who else can see it.
  Future<AppRefusal> check(String appId) async =>
      _latest = await (_checks[appId] ??= _check(appId));

  static Future<AppRefusal> _check(String appId) async {
    switch (auth.credentialKind) {
      // Another account would not be used while one of these is.
      case CredentialKind.apiKey:
        return const AppRefusal(
          account: 'the API key in $shorebirdTokenEnvVar',
        );
      case CredentialKind.gitHubActionsOidc:
        return const AppRefusal(
          account: "this job's GitHub Actions OIDC sign-in",
        );
      case CredentialKind.login || null:
        // Fetching the email stores it, so only a server of ours may say it: a
        // project's shorebird.yaml can name any other.
        final email = shorebirdEnv.hostedEnvironment == null
            ? auth.email
            : await auth.fetchEmail();
        final other = await auth.findOtherAccountFor(appId: appId);
        return AppRefusal(
          account: email ?? unknownAccount,
          other: other == null
              ? null
              : (email: other, howToUse: _howToUse(other)),
        );
    }
  }

  /// How to use the account with [email] instead of the one in use. A choice
  /// for the folder would give way to one named for the command or the shell.
  static String _howToUse(String email) => switch (auth.namedAccount?.by) {
    null =>
      'To use it for this folder:\n'
          '  shorebird account switch $email --local',
    shorebirdAccountEnvVar =>
      'To use it, set $shorebirdAccountEnvVar to $email.',
    _ => 'To use it, pass --$accountOptionName $email.',
  };

  /// A client that sends requests with [client] and [check]s the app of each
  /// one the server refuses.
  http.Client watch(http.Client client) => _WatchingClient(client, check);
}

class _WatchingClient extends http.BaseClient {
  _WatchingClient(this._client, this._check);

  final http.Client _client;
  final Future<AppRefusal> Function(String appId) _check;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _client.send(request);
    if (response.statusCode != HttpStatus.notFound &&
        response.statusCode != HttpStatus.forbidden) {
      return response;
    }
    final appId = _appId(request.url);
    if (appId == null) return response;

    final body = await response.stream.toBytes();
    if (AppAccess._isRefusal(_errorCode(body))) await _check(appId);
    return http.StreamedResponse(
      Stream.value(body),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// The app a request to [url] is about: `<id>` in `/api/v1/apps/<id>/...`.
  static String? _appId(Uri url) {
    final List<String> segments;
    try {
      segments = url.pathSegments;
    } on FormatException {
      // Such as `%FF`, which is not text, in a path given to `shorebird api`.
      return null;
    }
    final apps = segments.indexOf('apps');
    if (apps < 1 || segments[apps - 1] != 'v1') return null;
    return segments.elementAtOrNull(apps + 1);
  }

  static Object? _errorCode(List<int> body) {
    try {
      final json = jsonDecode(utf8.decode(body));
      return json is Map ? json['code'] : null;
    } on FormatException {
      return null;
    }
  }

  @override
  void close() {
    _client.close();
    super.close();
  }
}

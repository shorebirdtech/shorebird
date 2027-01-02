import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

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
  const AppRefusal({required this.account, this.otherAccount});

  /// What the refused request was authenticated with, such as the email of
  /// an account.
  final String account;

  /// How to use another account logged in on this machine that can see the
  /// app, naming it, or null when none can.
  final String? otherAccount;

  /// What to add to the server's own error.
  String get explanation => ['Tried as $account.', ?otherAccount].join('\n');
}

/// Explains requests about an app that the server refused, for someone who
/// may be using the wrong one of several accounts.
///
/// [watch] notices a refusal as the response arrives, when it can still ask
/// the server about the other accounts, and whatever reports the error looks
/// it up with [refusalFor].
class AppAccess {
  /// One check per app, as requests made together are refused together, and
  /// refreshing an account's login twice at once could end its session.
  final _checks = <String, Future<AppRefusal>>{};

  AppRefusal? _latest;

  /// The refusal behind [error], or null when it is some other error.
  AppRefusal? refusalFor(CodePushException error) =>
      _isRefusal(error.code) ? _latest : null;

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
        final account = await auth.fetchEmail() ?? 'your account';
        final other = await auth.findOtherAccountFor(appId: appId);
        return AppRefusal(
          account: account,
          otherAccount: other == null ? null : _howToUse(other),
        );
    }
  }

  /// Says that [email] can see the app, and how to use it given how the
  /// account in use was chosen: a choice for the folder would give way to
  /// one named for the command or the shell.
  static String _howToUse(String email) {
    final how = switch (auth.namedAccount?.by) {
      null =>
        'To use it for this folder:\n'
            '  shorebird account switch $email --local',
      shorebirdAccountEnvVar =>
        'To use it, set $shorebirdAccountEnvVar to $email.',
      _ => 'To use it, pass --$accountOptionName $email.',
    };
    return '$email, also logged in on this machine, can see it. $how';
  }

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
    final segments = url.pathSegments;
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

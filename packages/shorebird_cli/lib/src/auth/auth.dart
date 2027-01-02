import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:oauth2/oauth2.dart' as oauth2;
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/account_store.dart';
import 'package:shorebird_cli/src/auth/credential_source.dart';
import 'package:shorebird_cli/src/auth/github_actions_oidc.dart';
import 'package:shorebird_cli/src/auth/oidc_credential_source.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/auth/shorebird_oauth.dart' as shorebird_oauth;
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// A reference to an [Auth] instance.
final authRef = create(Auth.new);

/// The [Auth] instance available in the current zone.
Auth get auth => read(authRef);

/// The environment variable that holds a Shorebird API key for CI.
const shorebirdTokenEnvVar = 'SHOREBIRD_TOKEN';

/// The environment variable that names the account to use, by email, when
/// several are logged in.
const shorebirdAccountEnvVar = 'SHOREBIRD_ACCOUNT';

/// The global option that names the account to use for one command.
const accountOptionName = 'account';

/// A reference to the email passed with the `--account` global option.
final accountOptionRef = create<String?>(() => null);

/// The email passed with the `--account` global option, or null.
String? get accountOption => read(accountOptionRef, orElse: () => null);

/// The prefix every Shorebird API key starts with.
const apiKeyPrefix = 'sb_api_';

/// A kind of credential the CLI authenticates requests with.
enum CredentialKind {
  /// An API key from [shorebirdTokenEnvVar]: a personal access token or a
  /// service account key.
  apiKey(
    jsonName: 'api_key',
    description: 'API key ($shorebirdTokenEnvVar)',
  ),

  /// A Shorebird access token exchanged for this GitHub Actions job's OIDC
  /// token.
  gitHubActionsOidc(
    jsonName: 'github_actions_oidc',
    description: 'GitHub Actions OIDC',
  ),

  /// The login `shorebird login` stored.
  login(jsonName: 'login', description: 'Login (shorebird login)');

  const CredentialKind({required this.jsonName, required this.description});

  /// How `--json` output names this kind.
  final String jsonName;

  /// How text output names this kind.
  final String description;
}

/// Callback for obtaining Shorebird access credentials via loopback login.
typedef ObtainCredentialsViaLoopbackLogin =
    Future<oauth2.Credentials> Function({
      required http.Client httpClient,
      required Uri authBaseUrl,
      required void Function(String) userPrompt,
      Duration timeout,
      Future<void> Function(oauth2.Credentials credentials)? completeLogin,
    });

/// Callback for obtaining Shorebird access credentials via the device
/// authorization grant.
typedef ObtainCredentialsViaDeviceLogin =
    Future<oauth2.Credentials> Function({
      required http.Client httpClient,
      required Uri authBaseUrl,
      required void Function(shorebird_oauth.DeviceAuthorization) userPrompt,
    });

/// A login as the credentials file stores it: the `credentials`, and the
/// `email` of the user they belong to when it is known.
typedef _StoredLogin = ({oauth2.Credentials credentials, String? email});

/// Runs a process synchronously, as [Process.runSync] does.
typedef RunProcessSync =
    ProcessResult Function(String executable, List<String> arguments);

/// The login `shorebird login` stored, sent as its access token.
///
/// Refreshes the access token first when it expires within
/// [accessTokenRefreshMargin] (see `Auth._currentClient`). A refresh the auth
/// service answers with an OAuth error fails with instructions to log in
/// again. Any other failure to refresh keeps sending the current access token
/// while it has not expired, and once it has, fails as a temporary failure
/// ([ExitCode.tempFail]), leaving the stored credentials in place.
class StoredLoginSource extends CredentialSource {
  /// Creates a [StoredLoginSource] for the login [currentClient] returns,
  /// refreshed if it needs to be, available while [isLoggedIn].
  /// [noAccountReason] says why there is no telling which login to use, and
  /// [email] whose it is, when that is known.
  StoredLoginSource({
    required bool Function() isLoggedIn,
    required Future<oauth2.Client> Function() currentClient,
    required CredentialSourceException? Function() noAccountReason,
    required String? Function() email,
  }) : _isLoggedIn = isLoggedIn,
       _currentClient = currentClient,
       _noAccountReason = noAccountReason,
       _email = email;

  final bool Function() _isLoggedIn;
  final Future<oauth2.Client> Function() _currentClient;
  final CredentialSourceException? Function() _noAccountReason;
  final String? Function() _email;

  @override
  bool get isAvailable => _isLoggedIn();

  @override
  CredentialSourceException? get unavailableReason => _noAccountReason();

  static final _logInAgain =
      'Run ${lightCyan.wrap('shorebird login')} to log in again.';

  /// Names the account to log in to again, which may be one of several.
  String get _forAccount => switch (_email()) {
    final email? => ' for $email',
    null => '',
  };

  @override
  Future<String> authorization() async {
    final oauth2.Client client;
    try {
      client = await _currentClient();
    } on oauth2.AuthorizationException catch (e, s) {
      // The auth service answered with an OAuth error: these credentials
      // will not refresh again, whichever error code it was.
      logger
        ..detail(e.toString())
        ..detail(s.toString());
      throw CredentialSourceException(
        'The Shorebird auth service rejected your stored credentials'
        '$_forAccount (${_describeOAuthError(e)}).',
        hint: _logInAgain,
      );
    } on oauth2.ExpirationException catch (e, s) {
      logger
        ..detail(e.toString())
        ..detail(s.toString());
      throw CredentialSourceException(
        'Your Shorebird login$_forAccount has expired.',
        hint: _logInAgain,
      );
    } on Exception catch (e, s) {
      // No OAuth answer: no answer at all, a 5xx, a 429, or a body that is
      // not a token response. That says nothing about the stored
      // credentials, so keep them and let the next command try again.
      logger
        ..detail(e.toString())
        ..detail(s.toString());
      throw CredentialSourceException(
        'Could not refresh your Shorebird credentials: '
        '${_describeTransientFailure(e)}',
        hint:
            'Your login is unchanged. Check your network connection and try '
            'again.',
        exitCode: ExitCode.tempFail,
      );
    }
    return 'Bearer ${client.credentials.accessToken}';
  }

  /// Throws [oauth2.AuthorizationException] for a 401 whose bearer
  /// challenge names an OAuth error, such as `invalid_token`, as
  /// `oauth2.Client.send` does: the stored access token was refused.
  @override
  void checkResponse(http.BaseResponse response) {
    if (response.statusCode != HttpStatus.unauthorized) return;
    final header = response.headers['www-authenticate'];
    if (header == null) return;

    final List<AuthenticationChallenge> challenges;
    try {
      challenges = AuthenticationChallenge.parseHeader(header);
    } on FormatException {
      return;
    }
    final challenge = challenges
        .where((challenge) => challenge.scheme == 'bearer')
        .firstOrNull;
    final error = challenge?.parameters['error'];
    if (error == null) return;

    // A token from an auth service the server does not trust is refused
    // like an expired one, so say which to set when that may be why.
    final description = [
      ?challenge!.parameters['error_description'],
      ?shorebirdEnv.authServiceMismatch,
    ].join(' ');
    final uri = challenge.parameters['error_uri'];
    throw oauth2.AuthorizationException(
      error,
      description.isEmpty ? null : description,
      uri == null ? null : Uri.parse(uri),
    );
  }
}

/// The OAuth `error` code of [error], with its `error_description` where the
/// auth service sent one.
String _describeOAuthError(oauth2.AuthorizationException error) {
  final description = error.description;
  return [error.error, if (description != null) ': $description'].join();
}

/// Why a refresh got no OAuth answer, as a sentence, without echoing a
/// response body.
///
/// `package:oauth2` reports any answer that is neither a token response nor
/// an RFC 6749 section 5.2 error response (a 5xx, a 429, a page from a proxy)
/// as a [FormatException].
String _describeTransientFailure(Exception error) => error is FormatException
    ? 'The Shorebird auth service sent an unexpected answer.'
    : 'Could not reach the Shorebird auth service.';

/// A Shorebird API key from [shorebirdTokenEnvVar], sent as is. The server
/// validates it on every request; there is nothing to refresh.
class ApiKeySource extends CredentialSource {
  /// Creates an [ApiKeySource] that sends [apiKey].
  const ApiKeySource(this.apiKey);

  /// The API key from [shorebirdTokenEnvVar] in [environment], or null when
  /// it is not set or is empty.
  ///
  /// Ends the command when it is set to something that is not an API key.
  static ApiKeySource? fromEnvironment(Map<String, String> environment) {
    final envToken = environment[shorebirdTokenEnvVar];
    if (envToken == null) return null;

    final trimmed = envToken.trim();
    // GitHub Actions sets a variable to an empty string when the secret it
    // names does not exist, so removing the secret is enough to unset it.
    if (trimmed.isEmpty) {
      logger.detail('[env] $shorebirdTokenEnvVar is empty, ignoring it');
      return null;
    }
    logger.detail('[env] $shorebirdTokenEnvVar detected');

    if (!trimmed.startsWith(apiKeyPrefix)) {
      // Most likely a CI token from the removed `shorebird login:ci`, which
      // the server no longer accepts.
      logger
        ..err(
          '$shorebirdTokenEnvVar is not a Shorebird API key '
          '(API keys start with $apiKeyPrefix).',
        )
        ..info(
          '''CI tokens from `shorebird login:ci` are no longer supported. Create a service account key (${serviceAccountsUrl.toLink()}) and set it as your ${lightCyan.wrap(shorebirdTokenEnvVar)} environment variable.''',
        );
      throw ProcessExit(ExitCode.config.code);
    }

    logger.detail('[env] $shorebirdTokenEnvVar parsed as API key');
    return ApiKeySource(trimmed);
  }

  /// The API key.
  final String apiKey;

  @override
  bool get isAvailable => true;

  @override
  Future<String> authorization() async => 'Bearer $apiKey';
}

/// An OAuth 2.0 authentication provider.
class Auth {
  /// Creates a new [Auth] instance.
  Auth({
    http.Client? httpClient,
    String? credentialsDir,
    Uri? authServiceUri,
    ObtainCredentialsViaLoopbackLogin? obtainCredentialsViaLoopbackLogin,
    ObtainCredentialsViaDeviceLogin? obtainCredentialsViaDeviceLogin,
    http.Client? attemptHttpClient,
    CodePushClientBuilder? buildCodePushClient,
    RunProcessSync? runProcessSync,
  }) : _httpClient = httpClient ?? _defaultHttpClient,
       _attemptHttpClient = attemptHttpClient ?? nonRetryingHttpClient,
       _apiKeySource = ApiKeySource.fromEnvironment(platform.environment),
       _runProcessSync = runProcessSync ?? Process.runSync,
       _credentialsDir = credentialsDir ?? shorebirdEnv.configDirectory.path,
       _authServiceUri = authServiceUri ?? shorebirdEnv.authServiceUri,
       _obtainCredentialsViaLoopbackLogin =
           obtainCredentialsViaLoopbackLogin ??
           shorebird_oauth.obtainCredentialsViaLoopbackLogin,
       _obtainCredentialsViaDeviceLogin =
           obtainCredentialsViaDeviceLogin ??
           shorebird_oauth.obtainCredentialsViaDeviceLogin,
       _buildCodePushClient = buildCodePushClient ?? CodePushClient.new {
    _loadCredentials();
  }

  static http.Client get _defaultHttpClient => httpClient;

  final http.Client _httpClient;

  /// Sends each attempt of an authenticated request, and the OIDC exchange,
  /// without retrying: [AuthenticatedClient] retries itself, resolving the
  /// `Authorization` header again for each attempt. [_httpClient] sends
  /// everything else: unauthenticated requests and the OAuth flows.
  final http.Client _attemptHttpClient;
  final String _credentialsDir;
  final Uri _authServiceUri;
  final ObtainCredentialsViaLoopbackLogin _obtainCredentialsViaLoopbackLogin;
  final ObtainCredentialsViaDeviceLogin _obtainCredentialsViaDeviceLogin;
  final CodePushClientBuilder _buildCodePushClient;
  final RunProcessSync _runProcessSync;
  final ApiKeySource? _apiKeySource;

  /// Signs in with the CI provider's OIDC token, when this is a CI job that
  /// can and there is no API key.
  late final OidcCredentialSource? _oidcSource;

  /// How requests are authenticated: the sources in the order they are
  /// tried. A stored login comes last, so that a CI job granted an OIDC
  /// token for another tool on a runner that is logged in keeps working when
  /// signing in with OIDC fails. Once OIDC has signed in, the chain does not
  /// fall back from it (see [CredentialChain]).
  late final CredentialChain _credentials = CredentialChain([
    ?_apiKeySource,
    ?_oidcSource,
    StoredLoginSource(
      isLoggedIn: () => _oauthClient != null,
      currentClient: _currentClient,
      noAccountReason: () => _noAccountReason,
      email: () => _email,
    ),
  ]);

  /// The path to the credentials file of the account this process uses with
  /// the current auth service: [oauth2.Credentials] as JSON, with an `email`
  /// field naming the user they belong to.
  ///
  /// Chosen once, when this [Auth] is created, so a command finishes as the
  /// account it started with (see [AccountStore] for how).
  ///
  /// Each auth service has a login of its own, as `gh` keeps one per host,
  /// so that switching between them with `AUTH_SERVICE_URL` neither sends
  /// one service's tokens to another nor overwrites its login. The default
  /// auth service's login is in `credentials-v2.json`, where CLIs that kept a
  /// single login stored it; any other's is in a file named for its host
  /// (see [_credentialsFilePathFor]). Logins added beside that one are in
  /// files of their own.
  String get credentialsFilePath => _credentialsFilePath;
  late String _credentialsFilePath = _accounts.primaryPath;

  /// Why the account to use here has no credentials file, or there is no
  /// telling which account that is, so [credentialsFilePath] is not this
  /// process's to change. Null when there is an account to use.
  CredentialSourceException? _noAccountReason;

  /// The email of the account chosen from several, even when its login cannot
  /// be read.
  String? _chosenEmail;

  /// The logins for the current auth service on this machine.
  late final AccountStore _accounts = AccountStore(
    primaryPath: _credentialsFilePathFor(_authServiceUri),
    directory: p.join(
      _credentialsDir,
      'accounts',
      _authServiceKey(_authServiceUri),
    ),
    readAccount: (path) {
      final login = _readLogin(File(path));
      if (login == null || !_isForAuthService(login.credentials)) return null;
      return (path: path, email: login.email);
    },
    writeFile: _replaceFile,
  );

  /// Whether the account in use is the one in the file CLIs that kept a
  /// single login use.
  bool get _isPrimaryAccount => credentialsFilePath == _accounts.primaryPath;

  /// The path of the credentials file for the auth service at [authUri]: the
  /// default one's is `credentials-v2.json`, and any other's is
  /// `credentials-v2-<host>.json`, with its port when it has one, such as
  /// `credentials-v2-auth-dev.shorebird.dev.json` or
  /// `credentials-v2-localhost_8080.json`.
  String _credentialsFilePathFor(Uri authUri) {
    final key = _authServiceKey(authUri);
    final name = key == _defaultAuthServiceKey
        ? 'credentials-v2.json'
        : 'credentials-v2-$key.json';
    return p.join(_credentialsDir, name);
  }

  /// Names the auth service at [uri] (or an endpoint of it) by its host and
  /// port, in a form that can be part of a file name on any platform: `:`,
  /// as in an IPv6 address, cannot be on Windows.
  static String _authServiceKey(Uri uri) => [
    uri.host,
    if (uri.hasPort) '${uri.port}',
  ].join('_').replaceAll(':', '_');

  static final _defaultAuthServiceKey = _authServiceKey(
    Uri.parse(defaultAuthServiceUrl),
  );

  /// Whether [credentials] were issued by the current auth service, so may be
  /// sent to it and to the API that trusts it. Credentials that do not name
  /// their token endpoint are taken to belong to the file they are in.
  bool _isForAuthService(oauth2.Credentials credentials) {
    final tokenEndpoint = credentials.tokenEndpoint;
    return tokenEndpoint == null ||
        _authServiceKey(tokenEndpoint) == _authServiceKey(_authServiceUri);
  }

  /// Whether the current auth service is the default one, whose login is in
  /// `credentials-v2.json`.
  bool get _isDefaultAuthService =>
      _authServiceKey(_authServiceUri) == _defaultAuthServiceKey;

  /// The path of the credentials file CLIs before `package:oauth2` wrote, in
  /// `package:googleapis_auth`'s format. Read once, to carry a login over to
  /// [credentialsFilePath] for the default auth service (see
  /// [_migrateLegacyCredentials]).
  String get legacyCredentialsFilePath {
    return p.join(_credentialsDir, 'credentials.json');
  }

  /// Whether there is a login in [legacyCredentialsFilePath] that belongs in
  /// [credentialsFilePath].
  bool get _hasLegacyLogin =>
      _isDefaultAuthService &&
      _isPrimaryAccount &&
      File(legacyCredentialsFilePath).existsSync();

  /// The HTTP client for requests to the Shorebird API: an
  /// [AuthenticatedClient] when there are credentials to send, and the plain
  /// HTTP client otherwise. It sends credentials only to the origins of the
  /// Shorebird API and the auth service (which `shorebird account` reads).
  http.Client get client {
    if (!_credentials.isAvailable) return _httpClient;
    return AuthenticatedClient(
      credentials: _credentials,
      httpClient: _attemptHttpClient,
      trustedUris: [
        shorebirdEnv.hostedUri ?? Uri.parse(productionEnvironment.hostedUrl),
        _authServiceUri,
      ],
    );
  }

  /// The [oauth2.Client] for the stored credentials, refreshed first if its
  /// access token expires within [accessTokenRefreshMargin].
  ///
  /// Never presents a refresh token another shorebird process has already
  /// rotated. The auth service rotates the refresh token on every refresh and
  /// treats a rotated one presented again, more than a short grace window
  /// later, as a sign it was stolen, revoking the session. Shorebird processes
  /// started from one login share that refresh token through the credentials
  /// file, and a long-running command may refresh long after another has
  /// rotated it. So before refreshing, adopt whatever the file holds now: an
  /// access token another process stored that is not about to expire is used
  /// as is; otherwise the refresh uses the refresh token on
  /// disk, which is the newest one. The client's `onCredentialsRefreshed`
  /// writes the rotated tokens back.
  ///
  /// Two processes that refresh at the same moment both present the same
  /// token, which the grace window allows.
  ///
  /// Throws [oauth2.AuthorizationException] when the auth service answers the
  /// refresh with an OAuth error, and [oauth2.ExpirationException] when the
  /// credentials have expired and hold no refresh token.
  Future<oauth2.Client> _currentClient() async {
    var client = _oauthClient!;
    if (!_needsRefresh(client.credentials)) return client;

    final stored = _readCredentialsFile();
    if (stored != null &&
        !_isAnotherAccount(stored) &&
        stored.credentials.accessToken != client.credentials.accessToken) {
      client = _useLogin(stored);
    }
    if (!_needsRefresh(client.credentials)) return client;
    final stillValid = !_hasExpired(client.credentials);
    if (stillValid &&
        client.credentials.accessToken == _earlyRefreshFailedFor) {
      return client;
    }
    if (!client.credentials.canRefresh) {
      // Without a refresh token, send the access token until it expires.
      if (stillValid) return client;
      throw oauth2.ExpirationException(client.credentials);
    }
    try {
      await client.refreshCredentials();
    } on oauth2.AuthorizationException {
      rethrow;
    } on Exception catch (error) {
      // An early refresh that could not reach the auth service leaves the
      // current token in use until it expires, without trying again for it:
      // an unreachable auth service could hold up every request.
      if (!stillValid) rethrow;
      _earlyRefreshFailedFor = client.credentials.accessToken;
      logger.detail(
        'Could not refresh the access token early ($error); using it until '
        'it expires.',
      );
    }
    return client;
  }

  /// Whether [credentials]' access token expires within
  /// [accessTokenRefreshMargin], so should be refreshed before it is sent.
  /// Credentials with no expiration never need it.
  static bool _needsRefresh(oauth2.Credentials credentials) {
    final expiration = credentials.expiration;
    if (expiration == null) return false;
    return !clock.now().isBefore(expiration.subtract(accessTokenRefreshMargin));
  }

  /// Whether [credentials]' access token has expired, as
  /// [oauth2.Credentials.isExpired] says but by [clock].
  static bool _hasExpired(oauth2.Credentials credentials) {
    final expiration = credentials.expiration;
    return expiration != null && !clock.now().isBefore(expiration);
  }

  /// Whether [login] belongs to a user other than this process's: someone
  /// logged out and in as another while this command ran.
  bool _isAnotherAccount(_StoredLogin login) {
    final (ours, theirs) = (_email, login.email);
    return ours != null && theirs != null && !isSameEmail(ours, theirs);
  }

  /// Makes [login]'s credentials the ones this process sends.
  oauth2.Client _useLogin(_StoredLogin login) {
    _email = login.email ?? _email;
    return _oauthClient = _clientFor(login.credentials);
  }

  /// An [oauth2.Client] that sends [credentials] and refreshes them as
  /// `shorebird-cli`, saving each refresh to the credentials file.
  oauth2.Client _clientFor(oauth2.Credentials credentials) {
    return oauth2.Client(
      credentials,
      identifier: shorebird_oauth.shorebirdCliClientId,
      httpClient: _httpClient,
      onCredentialsRefreshed: _saveRefreshedCredentials,
    );
  }

  void _saveRefreshedCredentials(oauth2.Credentials credentials) {
    // Logged out while this command ran. Storing the login again would undo
    // that. A legacy login that could not be moved has no file yet.
    if (FileSystemEntity.typeSync(credentialsFilePath) ==
            FileSystemEntityType.notFound &&
        !_hasLegacyLogin) {
      logger.detail(
        '$credentialsFilePath is gone; not storing the login again.',
      );
      return;
    }
    final stored = _readLogin(File(credentialsFilePath));
    if (stored != null && _isAnotherAccount(stored)) {
      logger.detail(
        '$credentialsFilePath now holds the login of another account; '
        'leaving it as it is.',
      );
      return;
    }
    try {
      _flushCredentials(credentials);
    } on FileSystemException catch (error) {
      // The refresh succeeded, so this command can carry on with the new
      // credentials. The file still holds the rotated refresh token, which
      // the auth service will reject once its grace window has passed.
      logger
        ..warn(
          'Could not save your refreshed Shorebird credentials to '
          '$credentialsFilePath. You may need to run '
          '${lightCyan.wrap('shorebird login')} again.',
        )
        ..detail(error.toString());
    }
  }

  /// Logs in the user via the Shorebird loopback OAuth flow.
  Future<void> login({required void Function(String) prompt}) {
    return _login(
      (client, completeLogin) => _obtainCredentialsViaLoopbackLogin(
        httpClient: client,
        authBaseUrl: _authServiceUri,
        userPrompt: prompt,
        completeLogin: completeLogin,
      ),
    );
  }

  /// Logs in the user via the device authorization grant (RFC 8628), which
  /// needs no browser on this machine: [prompt] is shown a code to approve
  /// in a browser on any device.
  ///
  /// Stores credentials exactly as [login] does, so refresh and [logout]
  /// work the same either way.
  Future<void> loginWithDeviceCode({
    required void Function(shorebird_oauth.DeviceAuthorization) prompt,
  }) {
    return _login(
      (client, completeLogin) async => completeLogin(
        await _obtainCredentialsViaDeviceLogin(
          httpClient: client,
          authBaseUrl: _authServiceUri,
          userPrompt: prompt,
        ),
      ),
    );
  }

  /// Runs [obtainCredentials], which must call the `completeLogin` it is
  /// given with the credentials it obtains. `completeLogin` looks up the
  /// user and stores the credentials, so a loopback login can tell the
  /// browser how the whole login went, not only the token exchange.
  Future<void> _login(
    Future<void> Function(
      http.Client client,
      Future<void> Function(oauth2.Credentials credentials) completeLogin,
    )
    obtainCredentials,
  ) async {
    final client = UserAgentClient(httpClient: http.Client());
    try {
      await obtainCredentials(client, (credentials) async {
        final oauthClient = _clientFor(credentials);

        final codePushClient = _buildCodePushClient(
          httpClient: oauthClient,
          hostedUri: shorebirdEnv.hostedUri,
        );

        final user = await codePushClient.getCurrentUser();
        if (user == null) throw UserNotFoundException();

        _oauthClient = oauthClient;
        _email = user.email;
        _credentialsFilePath = _accounts.pathToStore(user.email);
        _noAccountReason = null;
        // First, so that stopping in between leaves this account logged out
        // rather than another one in use.
        _accounts.setActive(user.email, path: _credentialsFilePath);
        _flushCredentials(oauthClient.credentials);
      });
    } finally {
      client.close();
    }
  }

  /// Logs out the account with [email], or, without one, the account whose
  /// stored login is used here.
  ///
  /// Revokes the stored refresh token with the auth service, which ends the
  /// server-side session, then clears local credentials. Local credentials
  /// are cleared even if revocation fails. Returns whether the auth service
  /// confirmed the revocation (true when there was nothing to revoke).
  ///
  /// Another account may be used here afterwards: see [nextAccount].
  Future<bool> logout({String? email}) async {
    final stored = _oauthClient == null && _noAccountReason == null
        // Not loaded when an API key is used instead.
        ? _readCredentialsFile()
        : null;
    final inUse = _email ?? _chosenEmail ?? stored?.email;
    if (email != null && (inUse == null || !isSameEmail(email, inUse))) {
      return _logoutStored(email);
    }
    if (_noAccountReason != null) return true;
    // So that clearCredentials keeps the login of someone else who logs in
    // while the session is revoked.
    _email = inUse;
    final revoked = await _revokeSession(
      (_oauthClient?.credentials ?? stored?.credentials)?.refreshToken,
    );
    clearCredentials();
    if (inUse == null) return revoked;

    // The same account again, which an older CLI logged in to.
    return await _logoutStored(inUse) && revoked;
  }

  /// Revokes and deletes every login stored for [email], and forgets the
  /// choices made for it.
  Future<bool> _logoutStored(String email) async {
    var revoked = true;
    for (final account in _accounts.findAll(email)) {
      final file = File(account.path);
      final refreshToken = _readLogin(file)?.credentials.refreshToken;
      revoked = await _revokeSession(refreshToken) && revoked;
      // Someone else may have logged in there while the session was revoked.
      final now = _readLogin(file)?.email;
      if (now != null && isSameEmail(now, email)) file.deleteSync();
    }
    try {
      _accounts.forget(email);
    } on FileSystemException catch (error) {
      // The login itself is gone.
      logger.warn(
        'Could not forget the choices made for $email: ${error.message} '
        '(${error.path}).',
      );
    }
    return revoked;
  }

  /// Logs out every account on this machine for the current auth service, as
  /// [logout] does one.
  Future<bool> logoutAll() async {
    var revoked = true;
    // Again until none is left, so a login stored or refreshed while another
    // is revoked is revoked too, not only deleted.
    for (
      var accounts = _accounts.accounts;
      accounts.isNotEmpty;
      accounts = _accounts.accounts
    ) {
      for (final account in accounts) {
        final file = File(account.path);
        final token = _readLogin(file)?.credentials.refreshToken;
        revoked = await _revokeSession(token) && revoked;
        final now = _readLogin(file)?.credentials.refreshToken;
        if (now == token && file.existsSync()) file.deleteSync();
      }
    }
    _accounts.deleteAll();
    final legacyFile = File(legacyCredentialsFilePath);
    if (_isDefaultAuthService && legacyFile.existsSync()) {
      final legacy = _readLegacyCredentials();
      revoked = await _revokeSession(legacy?.refreshToken) && revoked;
      legacyFile.deleteSync();
    }
    _oauthClient = null;
    _email = null;
    _chosenEmail = null;
    return revoked;
  }

  /// The accounts logged in on this machine, each once. A login that does not
  /// name its user has a null email: see [fetchEmail].
  List<StoredAccount> get accounts {
    final seen = <String>{};
    return [
      for (final account in _accounts.accounts)
        if (account.email == null || seen.add(account.email!.toLowerCase()))
          account,
    ];
  }

  /// The login on this machine used here, or, when an API key or GitHub
  /// Actions OIDC is used, the one that would be without it. Null when that
  /// account is not logged in.
  StoredAccount? get storedLogin {
    if (_noAccountReason != null) return null;
    final login = _readCredentialsFile();
    if (login == null) return null;
    return (path: credentialsFilePath, email: login.email);
  }

  /// The account commands use where no other is chosen, or null when none is.
  StoredAccount? get activeAccount {
    try {
      return _accounts.activeAccount;
    } on FileSystemException catch (error) {
      logger.detail('Could not read which account is active: $error');
      return null;
    }
  }

  /// The account chosen for the current folder or the nearest one above it.
  FolderChoice? get folderChoice {
    try {
      return _accounts.folderChoice(Directory.current.path);
    } on FileSystemException catch (error) {
      logger.detail('Could not read the choice for this folder: $error');
      return null;
    }
  }

  /// The account this process was told to use, rather than finding it from
  /// the folder or the active account.
  NamedAccount? get namedAccount => switch (accountOption?.trim()) {
    final email? => (email: email, by: '--$accountOptionName'),
    null => environmentAccount,
  };

  /// The account [shorebirdAccountEnvVar] names, or null when it is not set
  /// or is empty.
  NamedAccount? get environmentAccount {
    final email = platform.environment[shorebirdAccountEnvVar]?.trim();
    if (email == null || email.isEmpty) return null;
    return (email: email, by: shorebirdAccountEnvVar);
  }

  /// The account the next command run here uses, as the files say now and
  /// without this command's `--account`. Its email is null when its login
  /// does not name its user.
  ///
  /// Throws a [CredentialSourceException] when there is no telling.
  StoredAccount nextAccount() {
    final account = _accounts.accountFor(
      currentFolder: () => Directory.current,
      named: environmentAccount,
    );
    if (account.email != null) return account;
    return (path: account.path, email: _readLogin(File(account.path))?.email);
  }

  /// Makes the logged-in account with [email] the active one, or, with a
  /// [folder], the one used in that folder and those below it.
  ///
  /// This process keeps the account it started with.
  void switchAccount(String email, {String? folder}) {
    final account = _accounts.find(email)!;
    _changeChoices(
      () => folder == null
          ? _accounts.setActive(account.email!, path: account.path)
          : _accounts.setFolderChoice(folder, account.email),
    );
  }

  /// Forgets the account chosen for [folder] itself.
  void forgetFolderChoice(String folder) =>
      _changeChoices(() => _accounts.setFolderChoice(folder, null));

  static void _changeChoices(void Function() change) {
    try {
      change();
    } on FileSystemException catch (error) {
      throw CommandError(
        message:
            'Could not save which account to use: ${error.message} '
            '(${error.path}).',
        exitCode: ExitCode.ioError,
      );
    }
  }

  /// Revokes [refreshToken] through the auth service's RFC 7009
  /// revocation endpoint. Returns whether the server confirmed it, or true
  /// when there is no refresh token to revoke. A failure is logged at detail
  /// level and otherwise swallowed, so that local logout always succeeds.
  Future<bool> _revokeSession(String? refreshToken) async {
    if (refreshToken == null) return true;

    try {
      await shorebird_oauth.revokeShorebirdRefreshToken(
        refreshToken,
        _httpClient,
        authBaseUrl: _authServiceUri,
      );
      return true;
    } on Exception catch (e) {
      logger.detail('Failed to revoke session: $e');
      return false;
    }
  }

  oauth2.Client? _oauthClient;

  /// The access token an early refresh failed to replace, which is sent
  /// until it expires without refreshing again.
  String? _earlyRefreshFailedFor;

  String? _email;

  /// The current user's email, when it is known without asking the API:
  /// stored with the credentials at login. Null when authenticated with an
  /// API key. See [fetchEmail].
  String? get email => _email;

  /// Whether the user is authenticated: with an API key, with GitHub Actions
  /// OIDC, or with stored credentials, which the auth service may still
  /// reject.
  bool get isAuthenticated => _credentials.isAvailable;

  /// Whether requests are authenticated with an API key from
  /// [shorebirdTokenEnvVar], which takes priority over stored credentials.
  bool get isUsingApiKey => _apiKeySource != null;

  /// Whether requests are authenticated with GitHub Actions OIDC: this is a
  /// GitHub Actions job granted `permissions: id-token: write`,
  /// [shorebirdProjectIdEnvVar] is a project id, and [shorebirdTokenEnvVar]
  /// is not set. Takes priority over stored credentials, which are used
  /// instead if signing in with OIDC fails before it has ever succeeded in
  /// this run.
  bool get isUsingGitHubActionsOidc => _oidcSource?.isAvailable ?? false;

  /// The kind of credential requests are authenticated with: the one that
  /// authenticated the last request, or, before any, the first one that will
  /// be tried. Null when there is none.
  CredentialKind? get credentialKind {
    final source =
        _credentials.lastResolvedSource ??
        _credentials.sources.where((source) => source.isAvailable).firstOrNull;
    return switch (source) {
      null => null,
      ApiKeySource() => CredentialKind.apiKey,
      OidcCredentialSource() => CredentialKind.gitHubActionsOidc,
      _ => CredentialKind.login,
    };
  }

  /// The access token the next request would send, refreshed or exchanged
  /// first if it needs to be. For an API key, the key itself.
  ///
  /// Ends the command, as any request would, when no credential can
  /// authenticate.
  Future<String> accessToken() async {
    final (:source, :authorization) = await _credentials.resolve();
    return authorization.replaceFirst(RegExp('^Bearer '), '');
  }

  /// When the access token from [accessToken] expires, when known: for a
  /// login or GitHub Actions OIDC, after a request or [accessToken]. Null for
  /// an API key, which the server checks on every request.
  DateTime? get accessTokenExpiresAt =>
      switch (_credentials.lastResolvedSource) {
        final OidcCredentialSource source => source.accessTokenExpiresAt,
        StoredLoginSource() => _oauthClient?.credentials.expiration,
        _ => null,
      };

  /// Why a way of authenticating this environment was meant to use cannot
  /// be used, such as GitHub Actions OIDC without
  /// [shorebirdProjectIdEnvVar], or null.
  CredentialSourceException? get unavailableCredentialsReason =>
      _credentials.unavailableReason;

  /// The current user's email, fetched from the Shorebird API and saved with
  /// the credentials when they were stored without one, as credentials
  /// carried over from an older CLI are.
  ///
  /// Null when authenticated with an API key, when not logged in, or when
  /// the user could not be fetched. The access token is opaque to the CLI,
  /// so the API is the only place to learn who it belongs to.
  Future<String?> fetchEmail() async {
    if (_email != null || _apiKeySource != null || _oauthClient == null) {
      return _email;
    }

    final String email;
    try {
      final user = await _buildCodePushClient(
        httpClient: await _currentClient(),
        hostedUri: shorebirdEnv.hostedUri,
      ).getCurrentUser();
      if (user == null) return null;
      email = user.email;
    } on Exception catch (error) {
      logger.detail('Could not fetch the current user: $error');
      return null;
    }
    _email = email;

    // Add the email to the login on disk only while it is still this
    // process's login; another process may have stored a newer one.
    final stored = _readCredentialsFile();
    if (stored != null &&
        stored.credentials.accessToken ==
            _oauthClient?.credentials.accessToken) {
      try {
        _flushCredentials(stored.credentials);
      } on FileSystemException catch (error) {
        logger.detail(
          'Could not save your email to $credentialsFilePath: $error',
        );
      }
    }
    return email;
  }

  /// Learns whose each login stored without an email is and stores it, as
  /// [fetchEmail] does for the one in use, whichever account is in use.
  /// Accounts are told apart by email, so one without could be stored twice.
  ///
  /// Returns whether every login left names its user. With [dropRejected],
  /// deletes one that no longer works rather than leave it nameless.
  Future<bool> nameStoredLogins({bool dropRejected = false}) async {
    var allNamed = true;
    for (final (:path, :email) in _accounts.accounts) {
      if (email != null) continue;
      final file = File(path);
      final login = _readLogin(file);
      if (login == null) continue;
      final (:client, :isUnchanged, :store) = _clientForStored(path, login);
      try {
        final user = await _buildCodePushClient(
          httpClient: client,
          hostedUri: shorebirdEnv.hostedUri,
        ).getCurrentUser();
        // Null for any 404, such as from a wrong SHOREBIRD_HOSTED_URL, so
        // it does not say that the login no longer works.
        if (user != null) store(client.credentials, email: user.email);
      } on Exception catch (error) {
        logger.detail('Could not fetch whose login is in $path: $error');
        if (dropRejected && await _isRejected(client) && isUnchanged()) {
          file.deleteSync();
        }
      }
      if (file.existsSync() && _readLogin(file)?.email == null) {
        allNamed = false;
      }
    }

    // Take up what was learned.
    if (_noAccountReason != null) {
      _noAccountReason = null;
      _chooseAccount();
    }
    if (_apiKeySource == null && _noAccountReason == null) {
      final login = _readCredentialsFile();
      login == null ? _oauthClient = null : _useLogin(login);
    }
    return allNamed;
  }

  /// The email of an account logged in on this machine, other than the one
  /// in use, that can see the app with [appId], or null when none can or
  /// there is no telling, such as when its login has expired.
  Future<String?> findOtherAccountFor({required String appId}) async {
    // A project's shorebird.yaml can name any server. That one gets the
    // account in use, never every login on this machine.
    final environment = shorebirdEnv.hostedEnvironment;
    if (environment == null) return null;
    for (final (:path, :email) in accounts) {
      if (email == null || path == credentialsFilePath) continue;
      if (_email case final inUse? when isSameEmail(email, inUse)) continue;
      final login = _readLogin(File(path));
      // Another process may have stored someone else's since.
      if (login?.email != email || !_isForAuthService(login!.credentials)) {
        continue;
      }
      try {
        final app = await _buildCodePushClient(
          httpClient: _clientForStored(path, login).client,
          hostedUri: Uri.parse(environment.hostedUrl),
        ).getApp(appId: appId);
        if (app != null) return email;
      } on Exception catch (error) {
        logger.detail('Could not tell whether $email can see $appId: $error');
      }
    }
    return null;
  }

  /// A client that sends [login], stored in the file at [path], whichever
  /// account is in use, and stores each refresh there.
  ///
  /// `isUnchanged` says whether the file still holds the login: another
  /// process may have refreshed it, or stored someone else's, meanwhile.
  /// `store` replaces it while it does.
  ({
    oauth2.Client client,
    bool Function() isUnchanged,
    void Function(oauth2.Credentials credentials, {String? email}) store,
  })
  _clientForStored(String path, _StoredLogin login) {
    var held = login.credentials;
    bool isUnchanged() {
      final now = _readLogin(File(path));
      return now != null &&
          now.email == login.email &&
          now.credentials.accessToken == held.accessToken;
    }

    void store(oauth2.Credentials credentials, {String? email}) {
      if (!isUnchanged()) return;
      try {
        _replaceFile(
          path,
          _encodeLogin(credentials, email: email ?? login.email),
        );
        held = credentials;
      } on FileSystemException catch (error) {
        logger.detail('Could not save the login in $path: $error');
        // With an email, only that is lost. Without, this is a refresh, and
        // the file still holds the refresh token it replaced.
        if (email == null) {
          logger.warn(
            'Could not save the refreshed login of '
            '${login.email ?? 'an account'} to $path. You may need to run '
            '${lightCyan.wrap('shorebird login')} for it again.',
          );
        }
      }
    }

    return (
      client: oauth2.Client(
        held,
        identifier: shorebird_oauth.shorebirdCliClientId,
        httpClient: _httpClient,
        onCredentialsRefreshed: store,
      ),
      isUnchanged: isUnchanged,
      store: store,
    );
  }

  /// Whether the auth service says [client]'s login will not work again,
  /// rather than giving no answer.
  Future<bool> _isRejected(oauth2.Client client) async {
    if (!client.credentials.canRefresh) return client.credentials.isExpired;
    try {
      await client.refreshCredentials();
      return false;
    } on oauth2.AuthorizationException {
      return true;
    } on Exception {
      return false;
    }
  }

  void _loadCredentials() {
    final gitHubActions = GitHubActionsSubjectTokenSupplier.fromEnvironment(
      platform.environment,
      audience: _authServiceUri,
      httpClient: _httpClient,
    );

    // An API key takes priority, so neither OIDC nor the stored login is
    // used.
    if (_apiKeySource != null) {
      _oidcSource = null;
      _rejectAccountOption(
        'while $shorebirdTokenEnvVar is set',
        hint:
            'Unset $shorebirdTokenEnvVar to use an account logged in on this '
            'machine.',
      );
      // `shorebird logout` still logs out the stored login.
      _chooseAccount();
      if (gitHubActions != null) {
        // In --json mode, info goes to stderr, never into the envelope.
        logger.info(
          'This job can sign in with GitHub Actions OIDC instead: add a '
          'GitHub Actions trust rule at ${ShorebirdWebConsole.baseUri}, set '
          '$shorebirdProjectIdEnvVar to the id of its project, and remove '
          '$shorebirdTokenEnvVar to stop storing a long-lived secret.',
        );
      }
      return;
    }

    final oidcSource = gitHubActions == null
        ? null
        : OidcCredentialSource(
            subjectTokenSupplier: gitHubActions,
            projectId: platform.environment[shorebirdProjectIdEnvVar],
            authBaseUrl: _authServiceUri,
            // The source retries with a new ID token itself; a retrying
            // client would send a used one again.
            exchangeClient: _attemptHttpClient,
          );
    _oidcSource = oidcSource;
    if (oidcSource != null) {
      if (oidcSource.isAvailable) {
        _rejectAccountOption(
          'in a job that signs in with GitHub Actions OIDC',
          hint:
              'Unset $shorebirdProjectIdEnvVar to use an account logged in on '
              'this machine.',
        );
        logger.detail(
          '[env] $actionsIdTokenRequestUrlEnvVar detected, signing in with '
          'GitHub Actions OIDC',
        );
      } else {
        // The chain moves on to the next source, such as a stored login.
        final projectId = platform.environment[shorebirdProjectIdEnvVar];
        final problem = projectId == null || projectId.trim().isEmpty
            ? 'is not set'
            : 'is not a project id';
        logger.detail(
          '[oidc] GitHub Actions OIDC is available but '
          '$shorebirdProjectIdEnvVar $problem; skipping',
        );
      }
    }

    _moveLoginForAnotherAuthService();
    _chooseAccount();
    if (_noAccountReason != null) return;
    final login = _readCredentialsFile(warn: true);
    if (login == null) return;
    _useLogin(login);
  }

  /// Ends the command when `--account` was passed: whoever typed it must not
  /// act as the credential that takes priority over it.
  void _rejectAccountOption(String why, {required String hint}) {
    if (accountOption == null) return;
    throw CommandError(
      message: '--$accountOptionName cannot be used $why.',
      hint: hint,
    );
  }

  /// Settles which account's login this process uses (see [AccountStore]).
  void _chooseAccount() {
    final named = namedAccount;
    // A named account is looked for among the logins, so carry over one an
    // older CLI stored first.
    if (named != null) _readCredentialsFile();
    // Such as `--account "$UNSET"` in a script.
    if (named != null && named.email.isEmpty) {
      throw CommandError(
        message: '--$accountOptionName needs the email of an account.',
      );
    }
    try {
      final account = _accounts.accountFor(
        currentFolder: () => Directory.current,
        named: named,
      );
      _credentialsFilePath = account.path;
      _chosenEmail = account.email;
    } on CredentialSourceException catch (reason) {
      logger.detail(reason.message);
      _noAccountReason = reason;
    }
  }

  /// Moves a login for an auth service other than the default one out of
  /// `credentials-v2.json` and into that service's own file (see
  /// [credentialsFilePath]), unless it already has one.
  ///
  /// CLIs that kept a single login stored whichever auth service the user
  /// last logged in to in `credentials-v2.json`. Moving it, rather than
  /// leaving it for the default auth service to ignore, keeps that login for
  /// its own service, and leaves the default service logged out, as it was.
  void _moveLoginForAnotherAuthService() {
    final defaultFile = File(
      _credentialsFilePathFor(Uri.parse(defaultAuthServiceUrl)),
    );
    final tokenEndpoint = _readLogin(defaultFile)?.credentials.tokenEndpoint;
    if (tokenEndpoint == null ||
        _authServiceKey(tokenEndpoint) == _defaultAuthServiceKey) {
      return;
    }

    final destination = _credentialsFilePathFor(tokenEndpoint);
    if (File(destination).existsSync()) return;
    try {
      // A rename keeps the file's owner-only permissions.
      defaultFile.renameSync(destination);
    } on FileSystemException catch (error) {
      logger.detail(
        'Could not move ${defaultFile.path} to $destination: $error',
      );
    }
  }

  /// Reads the credentials file, returning null when it is missing or cannot
  /// be parsed. With [warn], tells the user why unreadable credentials were
  /// ignored.
  ///
  /// When there is no credentials file for the default auth service but a
  /// legacy one, carries its login over first (see
  /// [_migrateLegacyCredentials]).
  ///
  /// Ignores a login another auth service issued, so that its tokens are
  /// never sent to this one.
  _StoredLogin? _readCredentialsFile({bool warn = false}) {
    final credentialsFile = File(credentialsFilePath);
    if (!credentialsFile.existsSync()) {
      if (!_hasLegacyLogin) return null;
      final credentials = _migrateLegacyCredentials(warn: warn);
      if (credentials == null) return null;
      return (credentials: credentials, email: null);
    }

    final login = _readLogin(credentialsFile, warn: warn);
    if (login == null) return null;
    if (!_isForAuthService(login.credentials)) {
      if (warn) {
        logger.warn(
          'Your stored credentials in $credentialsFilePath are for '
          '${login.credentials.tokenEndpoint!.host}, not '
          '${_authServiceUri.host}. Run ${lightCyan.wrap('shorebird login')} '
          'to sign in to ${_authServiceUri.host}.',
        );
      }
      return null;
    }
    return login;
  }

  /// Reads the login stored in [file], returning null when it is missing or
  /// cannot be parsed. With [warn], tells the user why unreadable credentials
  /// were ignored.
  _StoredLogin? _readLogin(File file, {bool warn = false}) {
    try {
      final contents = file.readAsStringSync();
      // fromJson ignores fields it does not know, such as `email`.
      final credentials = oauth2.Credentials.fromJson(contents);
      final email = (jsonDecode(contents) as Map)['email'];
      return (credentials: credentials, email: email is String ? email : null);
    } on PathNotFoundException {
      return null;
    } on Exception {
      if (warn) _warnUnreadableCredentials();
      return null;
      // A field fromJson does not validate, such as a missing `scopes`,
      // surfaces as a TypeError.
      // ignore: avoid_catching_errors
    } on TypeError {
      if (warn) _warnUnreadableCredentials();
      return null;
    }
  }

  /// Carries a login stored in [legacyCredentialsFilePath], in
  /// `package:googleapis_auth`'s `AccessCredentials` format, over to
  /// [credentialsFilePath], then deletes the legacy file.
  ///
  /// The legacy file is deleted rather than left for older CLIs on this
  /// machine: the two files would hold one session, and once this CLI rotated
  /// its refresh token, an older CLI presenting the old one would look like a
  /// stolen token to the auth service, which revokes the session for both.
  /// An older CLI finds itself logged out instead, and `shorebird login`
  /// there starts a session of its own.
  ///
  /// The credentials are used even if they cannot be written to the new
  /// file, in which case the legacy file is kept and read again next time.
  oauth2.Credentials? _migrateLegacyCredentials({required bool warn}) {
    final credentials = _readLegacyCredentials();
    if (credentials == null) {
      if (warn) _warnUnreadableCredentials();
      return null;
    }

    try {
      _flushCredentials(credentials);
      File(legacyCredentialsFilePath).deleteSync();
    } on FileSystemException catch (error) {
      logger.detail(
        'Could not move $legacyCredentialsFilePath to '
        '$credentialsFilePath: $error',
      );
    }
    return credentials;
  }

  /// The login in [legacyCredentialsFilePath], or null when it is not one.
  oauth2.Credentials? _readLegacyCredentials() {
    try {
      final json = jsonDecode(
        File(legacyCredentialsFilePath).readAsStringSync(),
      );
      if (json case {
        'accessToken': {
          'data': final String accessToken,
          'expiry': final String expiry,
        },
      } when json['refreshToken'] is String?) {
        return oauth2.Credentials(
          accessToken,
          refreshToken: json['refreshToken'] as String?,
          tokenEndpoint: shorebird_oauth.tokenEndpointFor(_authServiceUri),
          scopes: [shorebird_oauth.shorebirdCliScope],
          expiration: DateTime.parse(expiry),
        );
      }
    } on FormatException catch (error) {
      logger.detail('Could not read $legacyCredentialsFilePath: $error');
    } on FileSystemException catch (error) {
      // Such as a file that is not text.
      logger.detail('Could not read $legacyCredentialsFilePath: $error');
    }
    return null;
  }

  // Treat an unreadable credentials file as logged out rather than crashing,
  // so `shorebird login` and `shorebird logout` still work.
  void _warnUnreadableCredentials() {
    logger.warn(
      '''Your stored credentials could not be read. Run ${lightCyan.wrap('shorebird login')} to sign in again.''',
    );
  }

  /// Writes [credentials], with the current user's email when it is known,
  /// to the credentials file (see [_replaceFile]).
  void _flushCredentials(oauth2.Credentials credentials) => _replaceFile(
    credentialsFilePath,
    _encodeLogin(credentials, email: _email),
  );

  static String _encodeLogin(oauth2.Credentials credentials, {String? email}) =>
      jsonEncode({
        ...jsonDecode(credentials.toJson()) as Map<String, Object?>,
        'email': ?email,
      });

  /// Writes [contents] to the file at [path], readable by its owner only,
  /// atomically: to a temporary file in the same directory, then renamed over
  /// it. Other shorebird processes read these files at any time, so they must
  /// see either the old contents or the new ones, never a partial write.
  ///
  /// Deletes the temporary file if the write fails, since it may hold a
  /// refresh token.
  void _replaceFile(String path, String contents) {
    final temp = File('$path.$pid.tmp')..createSync(recursive: true);
    try {
      _writeAndRename(temp, path, contents);
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }

  void _writeAndRename(File temp, String path, String contents) {
    // The file may hold a refresh token. Restrict it to the owner before the
    // token is written, so it is never readable by others, even briefly. This
    // checks the real host, not the scoped platform, because it is a real
    // file. Windows has no chmod; files under the user profile are already
    // private to the user. A missing chmod throws, so the token is never
    // written without the restriction having been attempted.
    if (!Platform.isWindows) {
      final result = _runProcessSync('chmod', ['600', temp.path]);
      if (result.exitCode != 0) {
        logger.detail(
          'Failed to restrict permissions on $path '
          '(chmod exited ${result.exitCode}): ${result.stderr}',
        );
      }
    }
    temp.writeAsStringSync(contents, flush: true);
    try {
      temp.renameSync(path);
    } on FileSystemException catch (error) {
      // Windows refuses to replace a file another process has open, such as
      // another shorebird command reading it or an antivirus scanner. Write
      // in place instead, which Windows allows, rather than lose credentials
      // the auth service has already rotated. A process reading at that
      // moment may see a partial file, which it treats as unreadable.
      logger.detail(
        'Could not replace $path ($error); writing it in place.',
      );
      File(path).writeAsStringSync(contents, flush: true);
    }
  }

  /// Deletes the locally stored credentials without revoking the server-side
  /// session.
  ///
  /// Deletes only the login in use: other accounts, and logins for other auth
  /// services, stay. For the default auth service, deletes a legacy
  /// credentials file too, which an older CLI may have written since, so that
  /// this CLI does not carry that login over again.
  ///
  /// The account stays the active one, or the one chosen for a folder, so
  /// logging in to it again picks up where it was. [logout] forgets that too.
  void clearCredentials() {
    if (_noAccountReason != null) return;
    final stored = _readLogin(File(credentialsFilePath));
    final isAnotherAccounts = stored != null && _isAnotherAccount(stored);
    _oauthClient = null;
    _email = null;
    if (isAnotherAccounts) return;

    for (final path in [
      credentialsFilePath,
      if (_isDefaultAuthService && _isPrimaryAccount) legacyCredentialsFilePath,
    ]) {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
  }

  /// Closes the underlying HTTP client.
  void close() {
    _httpClient.close();
  }
}

/// Thrown when the credentials a login obtained belong to no Shorebird
/// user: fetching the current user results in a 404.
class UserNotFoundException implements Exception {}

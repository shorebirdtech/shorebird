import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/http_client/retrying_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';

/// How long before its expiry an access token is refreshed (or, for OIDC,
/// exchanged again), so that a request is never sent with a token that may
/// expire before the server checks it: an upload or a retry can reach the
/// server minutes after the header was set. Shorebird access tokens last 15
/// minutes, so this refreshes one about every 10.
const accessTokenRefreshMargin = Duration(minutes: 5);

/// A way of authenticating requests to the Shorebird API: an API key, a
/// stored login, and so on.
///
/// A source answers one question, the `Authorization` header value to send
/// with the next request, and owns how it gets there: what it caches, when
/// it refreshes or exchanges a token, and whether it retries. This is the
/// shape of the AWS SDK's credential providers and google-auth-library's
/// credentials.
abstract class CredentialSource {
  /// Creates a [CredentialSource].
  const CredentialSource();

  /// Whether this source has credentials to offer, judged without a network
  /// request: an API key is set, a login is stored, and so on. A source that
  /// is available may still fail in [authorization].
  bool get isAvailable;

  /// Why this source is not available although the environment shows it was
  /// meant to be, such as a CI job missing a variable the source needs, or
  /// null. Reported when no source can authenticate.
  CredentialSourceException? get unavailableReason => null;

  /// The `Authorization` header value for the next request, such as
  /// `Bearer <token>`. Refreshes or exchanges credentials first if they
  /// need it.
  ///
  /// Throws a [CredentialSourceException] when this source cannot provide
  /// credentials after all, so that the next source in a [CredentialChain]
  /// is tried instead.
  Future<String> authorization();

  /// Checks the response to a request sent with this source's
  /// [authorization], before the caller sees it, and throws if this source
  /// treats it as a failure. Most sources accept every response.
  void checkResponse(http.BaseResponse response) {}
}

/// Thrown by a [CredentialSource] that cannot provide credentials. A
/// [CredentialChain] tries the next available source, or, when there is
/// none, reports [message] and [hint] and ends the command with [exitCode].
///
/// Neither [message] nor [hint] may contain a credential.
class CredentialSourceException implements Exception {
  /// Creates a [CredentialSourceException].
  const CredentialSourceException(
    this.message, {
    this.hint,
    this.exitCode = ExitCode.software,
  });

  /// What went wrong.
  final String message;

  /// What the user can do about it, if anything.
  final String? hint;

  /// How the command ends when no other source can authenticate:
  /// [ExitCode.tempFail] for a failure that may not recur.
  final ExitCode exitCode;

  @override
  String toString() => 'CredentialSourceException: $message';
}

/// The source that authenticates a request, and the `Authorization` header
/// value it answered.
typedef ResolvedCredential = ({CredentialSource source, String authorization});

/// [CredentialSource]s in the order they are tried.
///
/// Each request is authenticated by the first available source. A source
/// that throws a [CredentialSourceException] before it has authenticated any
/// request is skipped for the rest of the run, and the next available one is
/// used instead; when there is none, the failure ends the command, reported
/// with the chain's [unavailableReason].
///
/// Once a source has authenticated a request, a later failure of that source
/// ends the command instead of falling back, so that one run never switches
/// identity partway through, such as from a CI service account to the person
/// whose login is stored on the runner.
class CredentialChain {
  /// Creates a [CredentialChain] that tries [sources] in order.
  CredentialChain(List<CredentialSource> sources)
    : _sources = List.unmodifiable(sources);

  final List<CredentialSource> _sources;

  /// Sources that threw a [CredentialSourceException] and are not tried
  /// again.
  final Set<CredentialSource> _failed = Set.identity();

  /// Sources that have authenticated a request, which are never fallen back
  /// from.
  final Set<CredentialSource> _succeeded = Set.identity();

  /// The sources this chain tries, in order.
  List<CredentialSource> get sources => _sources;

  /// The source that authenticated the last request, or null before any.
  CredentialSource? get lastResolvedSource => _lastResolvedSource;
  CredentialSource? _lastResolvedSource;

  /// Whether any source has credentials to offer.
  bool get isAvailable => _sources.any((source) => source.isAvailable);

  /// The [CredentialSource.unavailableReason] of the first source that has
  /// one, or null.
  CredentialSourceException? get unavailableReason {
    for (final source in _sources) {
      if (source.unavailableReason case final reason?) return reason;
    }
    return null;
  }

  /// The first available source that can authenticate the next request, and
  /// the `Authorization` header value it answered.
  Future<ResolvedCredential> resolve() async {
    for (final (index, source) in _sources.indexed) {
      if (!source.isAvailable || _failed.contains(source)) continue;
      try {
        final authorization = await source.authorization();
        _succeeded.add(source);
        _lastResolvedSource = source;
        return (source: source, authorization: authorization);
      } on CredentialSourceException catch (e) {
        final hasNext =
            !_succeeded.contains(source) &&
            _sources
                .skip(index + 1)
                .any((next) => next.isAvailable && !_failed.contains(next));
        if (!hasNext) {
          logger.err(e.message);
          if (e.hint case final hint?) logger.info(hint);
          if (unavailableReason case final reason?) {
            logger.info(reason.message);
            if (reason.hint case final hint?) logger.info(hint);
          }
          throw ProcessExit(e.exitCode.code);
        }
        logger.detail('${e.message} Trying the next way to authenticate.');
        _failed.add(source);
      }
    }
    throw StateError('No credential source is available.');
  }
}

/// The HTTP client for authenticated requests to the Shorebird API.
///
/// Retries as [retryingHttpClient] does, and sets each attempt's
/// `Authorization` header to what the [CredentialChain] resolves for that
/// attempt, so that a retry sent after the token was refreshed sends the new
/// token rather than the one the first attempt did. The source that answered
/// checks each attempt's response. The `httpClient` it is created with sends
/// each attempt and must not retry itself.
class AuthenticatedClient extends http.BaseClient {
  /// Creates an [AuthenticatedClient] that authenticates requests to the
  /// origins of [trustedUris] with [credentials] and sends each attempt
  /// through [httpClient].
  AuthenticatedClient({
    required CredentialChain credentials,
    required http.Client httpClient,
    required Iterable<Uri> trustedUris,
  }) : _retrying = retryingHttpClient(
         _AuthorizingClient(
           credentials: credentials,
           httpClient: httpClient,
           trustedUris: trustedUris,
         ),
       );

  final http.Client _retrying;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _retrying.send(request);
}

/// Sends one attempt of a request, with the `Authorization` header its
/// [CredentialChain] resolves now when the request is for a trusted origin.
class _AuthorizingClient extends http.BaseClient {
  _AuthorizingClient({
    required CredentialChain credentials,
    required http.Client httpClient,
    required Iterable<Uri> trustedUris,
  }) : _credentials = credentials,
       _httpClient = httpClient,
       _trustedUris = trustedUris.toList();

  final CredentialChain _credentials;
  final http.Client _httpClient;
  final List<Uri> _trustedUris;

  /// Whether [url] is on the origin (scheme, host and port) of one of
  /// [_trustedUris], the only places the user's credentials may go.
  /// `Uri.parse` lowercases the scheme and host and fills in default ports,
  /// so differently spelled URLs for one origin compare equal.
  bool _isTrusted(Uri url) => _trustedUris.any(
    (trusted) =>
        url.scheme == trusted.scheme &&
        url.host == trusted.host &&
        url.port == trusted.port,
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Credentials go only to Shorebird's own services. Anything else, such
    // as the signed storage URLs artifacts upload to, is sent without them.
    if (!_isTrusted(request.url)) return _httpClient.send(request);
    final (:source, :authorization) = await _credentials.resolve();
    request.headers['Authorization'] = authorization;
    final response = await _httpClient.send(request);
    source.checkResponse(response);
    return response;
  }
}

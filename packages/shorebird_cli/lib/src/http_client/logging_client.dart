import 'package:http/http.dart' as http;
import 'package:shorebird_cli/src/logging/logging.dart';

/// An http client that logs request at the verbose level.
class LoggingClient extends http.BaseClient {
  /// Creates a new [LoggingClient] wrapping [httpClient].
  LoggingClient({required http.Client httpClient}) : _baseClient = httpClient;

  final http.Client _baseClient;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    logger.detail('[HTTP] ${request.method} ${_redact(request.url)}');
    return _baseClient.send(request);
  }

  /// Replaces query parameter values (e.g. signed upload URL signatures) so
  /// that `--verbose` output is safe to share. Parameter names are kept.
  Uri _redact(Uri url) {
    if (!url.hasQuery) return url;
    final query = url.query
        .split('&')
        .map((pair) {
          final index = pair.indexOf('=');
          return index == -1 ? pair : '${pair.substring(0, index)}=REDACTED';
        })
        .join('&');
    return url.replace(query: query);
  }
}

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:test/test.dart';

import '../fakes.dart';
import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(LoggingClient, () {
    late http.Client httpClient;
    late ShorebirdLogger logger;
    late LoggingClient loggingClient;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(body, values: {loggerRef.overrideWith(() => logger)});
    }

    setUpAll(() {
      registerFallbackValue(FakeBaseRequest());
    });

    setUp(() {
      httpClient = MockHttpClient();
      logger = MockShorebirdLogger();
      loggingClient = LoggingClient(httpClient: httpClient);

      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
      );
    });

    test('logs request', () async {
      final uri = Uri.parse('https://example.com');
      final request = http.Request('GET', uri);

      await runWithOverrides(() => loggingClient.send(request));

      verify(() => logger.detail('[HTTP] GET https://example.com'));
    });

    test('redacts query parameter values', () async {
      const base = 'https://storage.example.com/a.zip';
      final request = http.Request(
        'PUT',
        Uri.parse('$base?X-Goog-Signature=secret&token=abc&flag'),
      );

      await runWithOverrides(() => loggingClient.send(request));

      verify(
        () => logger.detail(
          '[HTTP] PUT $base?X-Goog-Signature=REDACTED&token=REDACTED&flag',
        ),
      ).called(1);
      verify(() => httpClient.send(request)).called(1);
    });
  });
}

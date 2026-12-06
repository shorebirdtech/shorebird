import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/network_checker.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(NetworkChecker, () {
    late ArtifactManager artifactManager;
    late CodePushClientWrapper codePushClientWrapper;
    late http.Client httpClient;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdLogger logger;
    late Progress progress;
    late NetworkChecker networkChecker;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        () => body(),
        values: {
          artifactManagerRef.overrideWith(() => artifactManager),
          codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
          httpClientRef.overrideWith(() => httpClient),
          loggerRef.overrideWith(() => logger),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(FakeBaseRequest());
      registerFallbackValue(Uri());
    });

    setUp(() {
      artifactManager = MockArtifactManager();
      codePushClientWrapper = MockCodePushClientWrapper();
      httpClient = MockHttpClient();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      progress = MockProgress();

      when(() => logger.progress(any())).thenReturn(progress);
      when(() => shorebirdEnv.hostedUri).thenReturn(null);
      when(
        () => shorebirdEnv.authServiceUrl,
      ).thenReturn(defaultAuthServiceUrl);
      when(() => shorebirdEnv.downloadUrl).thenReturn(defaultDownloadUrl);

      networkChecker = NetworkChecker();
    });

    /// The URLs probed when nothing overrides the defaults.
    final defaultUrls = [
      'https://api.shorebird.dev',
      'https://auth.shorebird.dev',
      'https://console.shorebird.dev',
      'https://download.shorebird.dev',
      'https://storage.googleapis.com',
      'https://cdn.shorebird.cloud',
    ];

    group('urlsToCheck', () {
      test('probes the default hosts', () {
        expect(
          runWithOverrides(() => networkChecker.urlsToCheck),
          equals(defaultUrls),
        );
      });

      test('probes the configured hosts in place of the defaults', () {
        when(
          () => shorebirdEnv.hostedUri,
        ).thenReturn(Uri.parse('https://api.example.com'));
        when(
          () => shorebirdEnv.authServiceUrl,
        ).thenReturn('https://auth.example.com');
        when(
          () => shorebirdEnv.downloadUrl,
        ).thenReturn('https://mirror.example.com/shorebird');

        expect(
          runWithOverrides(() => networkChecker.urlsToCheck),
          equals(
            [
              'https://api.example.com',
              'https://auth.example.com',
              'https://console.shorebird.dev',
              'https://mirror.example.com/shorebird',
              'https://storage.googleapis.com',
              'https://cdn.shorebird.cloud',
            ],
          ),
        );
      });
    });

    group('checkReachability', () {
      group('when endpoints are reachable', () {
        setUp(() {
          when(
            () => httpClient.get(any()),
          ).thenAnswer((_) async => http.Response('', HttpStatus.ok));
        });

        test('logs reachability for each checked url', () async {
          await runWithOverrides(networkChecker.checkReachability);

          verify(
            () => progress.complete(any(that: contains('OK'))),
          ).called(defaultUrls.length);
        });
      });

      group('when endpoints are not reachable', () {
        setUp(() {
          when(() => httpClient.get(any())).thenThrow(Exception('oops'));
        });

        test('logs reachability for each checked url', () async {
          await runWithOverrides(networkChecker.checkReachability);

          verify(
            () => progress.fail(any(that: contains('unreachable'))),
          ).called(defaultUrls.length);
        });
      });
    });

    group('reachability', () {
      test(
        'reports each url, counting any HTTP response as reachable',
        () async {
          // A bare GET to some of these hosts answers 404; that still means the
          // network lets us reach them.
          when(() => httpClient.get(any())).thenAnswer((invocation) async {
            final url = invocation.positionalArguments.first as Uri;
            if ('$url' == defaultUrls[1]) throw Exception('oops');
            return http.Response('', HttpStatus.notFound);
          });

          final results = await runWithOverrides(networkChecker.reachability);

          expect(
            results.map((r) => r.url),
            equals(defaultUrls),
          );
          expect(
            results.map((r) => r.reachable),
            equals([
              for (final url in defaultUrls) url != defaultUrls[1],
            ]),
          );
          expect(results[1].error, isA<Exception>());
          expect(
            results[1].toJson(),
            equals({
              'url': defaultUrls[1],
              'reachable': false,
            }),
          );
          verifyNever(() => logger.progress(any()));
        },
      );

      test('reports a malformed url as unreachable', () async {
        when(() => shorebirdEnv.downloadUrl).thenReturn('mirror.example.com');
        when(
          () => httpClient.get(any()),
        ).thenThrow(ArgumentError('No host specified in URI'));

        final results = await runWithOverrides(networkChecker.reachability);

        expect(results.map((r) => r.reachable), everyElement(isFalse));
        expect(results[3].url, equals('mirror.example.com'));
        expect(results[3].error, isA<ArgumentError>());
      });

      test('reports an override that does not parse as unreachable', () async {
        when(
          () => shorebirdEnv.authServiceUrl,
        ).thenReturn('://missing-scheme');
        when(
          () => httpClient.get(any()),
        ).thenAnswer((_) async => http.Response('', HttpStatus.ok));

        final results = await runWithOverrides(networkChecker.reachability);

        expect(results, hasLength(defaultUrls.length));
        expect(results[1].url, equals('://missing-scheme'));
        expect(results[1].error, isA<FormatException>());
        expect(
          results.map((r) => r.reachable),
          equals([for (var i = 0; i < defaultUrls.length; i++) i != 1]),
        );

        await runWithOverrides(networkChecker.checkReachability);
        verify(() => progress.fail('://missing-scheme unreachable')).called(1);
      });
    });

    group('performGCPDownloadSpeedTest', () {
      final gcpUri = Uri.parse('http://localhost');

      setUp(() {
        when(
          () => codePushClientWrapper.getGCPDownloadSpeedTestUrl(),
        ).thenAnswer((_) async => gcpUri);
      });

      group('when download fails', () {
        setUp(() {
          when(
            () => artifactManager.downloadFile(
              any(),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenThrow(Exception('oops'));
        });

        test('throws an Exception', () async {
          await expectLater(
            runWithOverrides(networkChecker.performGCPDownloadSpeedTest),
            throwsA(
              isA<Exception>().having(
                (e) => e.toString(),
                'exception',
                contains('oops'),
              ),
            ),
          );
        });
      });

      group('when download times out', () {
        const downloadTimeout = Duration(milliseconds: 1);
        setUp(() {
          // Use a Completer that never completes so the timeout always fires,
          // regardless of how slow the CI machine is.
          when(
            () => artifactManager.downloadFile(
              any(),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) => Completer<File>().future);
        });

        test('throws a NetworkCheckerException', () async {
          await expectLater(
            () => runWithOverrides(
              () => networkChecker.performGCPDownloadSpeedTest(
                timeout: downloadTimeout,
              ),
            ),
            throwsA(
              isA<NetworkCheckerException>().having(
                (e) => e.message,
                'message',
                equals('Download timed out'),
              ),
            ),
          );
        });
      });

      group('when download size differs', () {
        setUp(() {
          when(
            () => artifactManager.downloadFile(
              any(),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => File(''));
        });

        test('throws a NetworkCheckerException', () async {
          await expectLater(
            () => runWithOverrides(
              () => networkChecker.performGCPDownloadSpeedTest(),
            ),
            throwsA(
              isA<NetworkCheckerException>().having(
                (e) => e.message,
                'message',
                contains('Unexpected file size.'),
              ),
            ),
          );
        });
      });

      group('when download succeeds', () {
        late File file;
        setUp(() {
          file = MockFile();
          when(() => file.existsSync()).thenReturn(true);
          when(() => file.lengthSync()).thenReturn(16000000);
          when(
            () => artifactManager.downloadFile(
              any(),
              outputPath: any(named: 'outputPath'),
            ),
          ).thenAnswer((_) async => file);
        });

        test('returns upload rate in MB/s', () async {
          /// 2024-10-16 00:00:00
          final start = DateTime.fromMillisecondsSinceEpoch(1729051200000);

          /// 2024-10-16 00:00:01
          final end = DateTime.fromMillisecondsSinceEpoch(1729051201000);
          var hasReturnedStart = false;

          final clock = Clock(() {
            if (hasReturnedStart) {
              return end;
            } else {
              hasReturnedStart = true;
              return start;
            }
          });
          await withClock(clock, () async {
            final speed = await runWithOverrides(
              networkChecker.performGCPDownloadSpeedTest,
            );
            // Our 16MB file took 1 second to download, so our speed is 16 MB/s.
            expect(speed, equals(16.0));
          });
        });
      });
    });

    group('performGCPUploadSpeedTest', () {
      final gcpUri = Uri.parse('http://localhost');

      setUp(() {
        when(
          () => codePushClientWrapper.getGCPUploadSpeedTestUrl(),
        ).thenAnswer((_) async => gcpUri);
      });

      group('when upload fails', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.badGateway,
            ),
          );
        });

        test('throws a NetworkCheckerException', () async {
          await expectLater(
            runWithOverrides(networkChecker.performGCPUploadSpeedTest),
            throwsA(
              isA<NetworkCheckerException>().having(
                (e) => e.message,
                'message',
                contains('Failed to upload file'),
              ),
            ),
          );
        });
      });

      group('when upload times out', () {
        const uploadTimeout = Duration(milliseconds: 1);
        setUp(() {
          // Use a Completer that never completes so the timeout always fires,
          // regardless of how slow the CI machine is.
          when(
            () => httpClient.send(any()),
          ).thenAnswer((_) => Completer<http.StreamedResponse>().future);
        });

        test('throws a NetworkCheckerException', () async {
          await expectLater(
            () => runWithOverrides(
              () => networkChecker.performGCPUploadSpeedTest(
                timeout: uploadTimeout,
              ),
            ),
            throwsA(
              isA<NetworkCheckerException>().having(
                (e) => e.message,
                'message',
                equals('Upload timed out'),
              ),
            ),
          );
        });
      });

      group('when upload succeeds', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.noContent,
            ),
          );
        });

        test('returns upload rate in MB/s', () async {
          /// 2024-10-16 00:00:00
          final start = DateTime.fromMillisecondsSinceEpoch(1729051200000);

          /// 2024-10-16 00:00:01
          final end = DateTime.fromMillisecondsSinceEpoch(1729051201000);
          var hasReturnedStart = false;

          final clock = Clock(() {
            if (hasReturnedStart) {
              return end;
            } else {
              hasReturnedStart = true;
              return start;
            }
          });
          await withClock(clock, () async {
            final speed = await runWithOverrides(
              networkChecker.performGCPUploadSpeedTest,
            );
            // Our 5MB file took 1 second to upload, so our speed is 5 MB/s.
            expect(speed, equals(5.0));

            final capturedRequest =
                verify(() => httpClient.send(captureAny())).captured.last
                    as http.MultipartRequest;
            expect(capturedRequest.method, equals('POST'));
            expect(capturedRequest.url, equals(gcpUri));
          });
        });
      });
    });
  });
}

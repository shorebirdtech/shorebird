import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as path;
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

class _MockHttpClient extends Mock implements http.Client {}

class _FakeBaseRequest extends Fake implements http.BaseRequest {}

/// A `GET /plan` body shaped as the server sends it, with explicit nulls.
Map<String, dynamic> _planJson() => {
  'name': 'Pro',
  'currency': 'usd',
  'base_price': 2000,
  'base_install_count': 50000,
  'patch_install_credit': 0,
  'patch_overage_limit': null,
  'price_per_overage_install': null,
  'current_period_start': '2026-12-01T00:00:00.000Z',
  'current_period_end': '2027-01-01T00:00:00.000Z',
  'cancel_at_period_end': false,
  'is_tiered': false,
  'is_trial': false,
  'base_standing': 'paid',
  'overage_standing': 'none',
  'overage_state': 'unavailable',
  'overage_blocked_by': null,
  'overage_period_start': null,
  'overage_period_end': null,
  'features': <String>[],
  'level': 'pro',
  'minimum_releases_kept': null,
  'max_team_size': null,
  'available_roles': ['owner'],
  'billing_interval': 'month',
  'billing_interval_count': 1,
  'subscriber_since': null,
  'app_overage_cents_per_app': 2000,
  'patch_overage_enabled': false,
  'app_overage_enabled': false,
  'overage_spend_cap_cents': 50000,
};

void main() {
  group(CodePushClient, () {
    const appId = 'app-id';
    const flutterRevision = '83305b5088e6fe327fb3334a73ff190828d85713';
    const flutterVersion = '3.22.0';
    const displayName = 'shorebird-example';
    const organizationId = 1234;
    const errorResponse = ErrorResponse(
      code: 'test_code',
      message: 'test message',
      details: 'test details',
    );
    const customHeaders = {'x-custom-header': 'custom-value'};
    final expectedHeaders = {
      ...CodePushClient.standardHeaders,
      ...customHeaders,
    };
    const podfileLockHash = 'podfile-lock-hash';

    late http.Client httpClient;
    late CodePushClient codePushClient;

    Uri v1(String endpoint) {
      return Uri.parse('${codePushClient.hostedUri}/api/v1/$endpoint');
    }

    setUpAll(() {
      registerFallbackValue(_FakeBaseRequest());
      registerFallbackValue(Uri());
    });

    setUp(() {
      httpClient = _MockHttpClient();
      codePushClient = CodePushClient(
        httpClient: httpClient,
        customHeaders: customHeaders,
        // Disable backoff delays so retry paths run instantly under test.
        uploadRetryBaseDelay: Duration.zero,
      );
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
      );
    });

    test('can be instantiated', () {
      expect(CodePushClient(), isNotNull);
    });

    test('apiBaseUri is the hosted uri followed by /api/v1', () {
      expect(
        codePushClient.apiBaseUri,
        equals(Uri.parse('https://api.shorebird.dev/api/v1')),
      );
    });

    group('notices', () {
      late List<String> notices;

      setUp(() {
        notices = [];
        codePushClient = CodePushClient(
          httpClient: httpClient,
          customHeaders: customHeaders,
          onNotice: notices.add,
        );
      });

      void respondWith(Map<String, String> headers) {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode({'id': 1, 'number': 1}))),
            HttpStatus.created,
            headers: headers,
          ),
        );
      }

      Future<void> createPatch() => codePushClient.createPatch(
        appId: appId,
        releaseId: 1,
        metadata: {},
      );

      test('passes a notice header to onNotice', () async {
        respondWith({CodePushClient.noticeHeader: '"Patches are paused."'});
        await createPatch();
        expect(notices, equals(['Patches are paused.']));
      });

      test('calls nothing when there is no notice', () async {
        respondWith({});
        await createPatch();
        expect(notices, isEmpty);
      });

      test('ignores an empty notice', () async {
        respondWith({CodePushClient.noticeHeader: ''});
        await createPatch();
        expect(notices, isEmpty);
      });

      test('passes each notice in the list', () async {
        respondWith({
          CodePushClient.noticeHeader:
              '"Patches are paused.", "Upgrade, soon."',
        });
        await createPatch();
        expect(notices, equals(['Patches are paused.', 'Upgrade, soon.']));
      });

      test('ignores a notice from a host other than the API', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.ok,
            headers: {CodePushClient.noticeHeader: 'Not ours.'},
          ),
        );
        await codePushClient.send(
          http.Request('PUT', Uri.parse('https://storage.googleapis.com/x')),
        );
        expect(notices, isEmpty);
      });

      test('tolerates no onNotice', () async {
        codePushClient = CodePushClient(httpClient: httpClient);
        respondWith({CodePushClient.noticeHeader: '"Patches are paused."'});
        await expectLater(createPatch(), completes);
      });
    });

    group('send', () {
      test('sends the request with the standard and custom headers', () async {
        final request = http.Request('POST', v1('apps'))..body = '{}';
        final response = await codePushClient.send(request);
        expect(response.statusCode, equals(HttpStatus.ok));
        final sent =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(sent, same(request));
        expect(sent.hasHeaders(expectedHeaders), isTrue);
      });

      test('returns error responses without throwing', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.notFound),
        );
        final response = await codePushClient.send(
          http.Request('GET', v1('apps/missing')),
        );
        expect(response.statusCode, equals(HttpStatus.notFound));
      });
    });

    group('checkSuccess', () {
      test('returns for a 2xx response', () {
        for (final statusCode in [200, 204, 299]) {
          expect(
            () => codePushClient.checkSuccess(http.Response('', statusCode)),
            returnsNormally,
            reason: '$statusCode',
          );
        }
      });

      test('throws just outside the 2xx range', () {
        for (final statusCode in [199, 300]) {
          expect(
            () => codePushClient.checkSuccess(http.Response('', statusCode)),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.statusCode,
                'statusCode',
                statusCode,
              ),
            ),
          );
        }
      });

      test(
        'surfaces a JSON object that is not an ErrorResponse as details',
        () {
          expect(
            () => codePushClient.checkSuccess(
              http.Response('{"error": "x"}', HttpStatus.badGateway),
            ),
            throwsA(
              isA<CodePushException>()
                  .having((e) => e.details, 'details', '{"error": "x"}')
                  .having((e) => e.response, 'response', isNull),
            ),
          );
        },
      );

      test("throws the server's error for any other response", () {
        expect(
          () => codePushClient.checkSuccess(
            http.Response(
              json.encode(errorResponse.toJson()),
              HttpStatus.notFound,
            ),
          ),
          throwsA(
            isA<CodePushNotFoundException>().having(
              (e) => e.response,
              'response',
              errorResponse,
            ),
          ),
        );
      });
    });

    group('CodePushException', () {
      test('toString is correct', () {
        const exceptionWithDetails = CodePushException(
          message: 'message',
          details: 'details',
        );
        const exceptionWithoutDetails = CodePushException(message: 'message');

        expect(exceptionWithDetails.toString(), 'message\ndetails');
        expect(exceptionWithoutDetails.toString(), 'message');
      });
    });

    test('exceptions carry the ErrorResponse code', () async {
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
          HttpStatus.failedDependency,
        ),
      );

      await expectLater(
        codePushClient.getApps(),
        throwsA(
          isA<CodePushException>()
              .having((e) => e.code, 'code', errorResponse.code)
              .having((e) => e.details, 'details', errorResponse.details)
              .having(
                (e) => e.statusCode,
                'statusCode',
                HttpStatus.failedDependency,
              )
              .having((e) => e.response, 'response', errorResponse),
        ),
      );
    });

    test('throws CodePushUpgradeRequiredException on 426 response', () async {
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          const Stream.empty(),
          HttpStatus.upgradeRequired,
        ),
      );

      expect(
        codePushClient.getApps(),
        throwsA(isA<CodePushUpgradeRequiredException>()),
      );
    });

    test('throws CodePushForbiddenException on 403 response', () async {
      when(() => httpClient.send(any())).thenAnswer(
        (_) async =>
            http.StreamedResponse(const Stream.empty(), HttpStatus.forbidden),
      );

      expect(
        codePushClient.getApps(),
        throwsA(isA<CodePushForbiddenException>()),
      );
    });

    group('getCurrentUser', () {
      const user = PrivateUser(
        id: 123,
        email: 'tester@shorebird.dev',
        jwtIssuer: 'https://accounts.google.com',
      );

      test('makes the correct request', () async {
        codePushClient.getCurrentUser().ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('users/me')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('returns null if response is a 404', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.notFound),
        );
        expect(await codePushClient.getCurrentUser(), isNull);
      });

      test('throws exception if the http request fails', () {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.getCurrentUser(),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      group('when the error body is not JSON', () {
        test('surfaces the status code and the body as details', () {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(
                utf8.encode('<html><body>\n  502 Bad Gateway\n</body></html>'),
              ),
              HttpStatus.badGateway,
            ),
          );

          expect(
            codePushClient.getCurrentUser(),
            throwsA(
              isA<CodePushException>()
                  .having(
                    (e) => e.message,
                    'message',
                    CodePushClient.unknownErrorMessageFor(
                      HttpStatus.badGateway,
                    ),
                  )
                  .having(
                    (e) => e.details,
                    'details',
                    '<html><body> 502 Bad Gateway </body></html>',
                  )
                  .having(
                    (e) => e.statusCode,
                    'statusCode',
                    HttpStatus.badGateway,
                  )
                  .having((e) => e.response, 'response', isNull),
            ),
          );
        });

        test('surfaces a JSON body that is not an object as details', () {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode('["Bad Gateway"]')),
              HttpStatus.badGateway,
            ),
          );

          expect(
            codePushClient.getCurrentUser(),
            throwsA(
              isA<CodePushException>()
                  .having(
                    (e) => e.message,
                    'message',
                    CodePushClient.unknownErrorMessageFor(
                      HttpStatus.badGateway,
                    ),
                  )
                  .having((e) => e.details, 'details', '["Bad Gateway"]')
                  .having((e) => e.response, 'response', isNull),
            ),
          );
        });

        test('truncates a long body', () {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode('x' * 500)),
              HttpStatus.badGateway,
            ),
          );

          expect(
            codePushClient.getCurrentUser(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.details,
                'details',
                '${'x' * 200}...',
              ),
            ),
          );
        });

        test('omits details when the body is empty', () {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode('   \n  ')),
              HttpStatus.badGateway,
            ),
          );

          expect(
            codePushClient.getCurrentUser(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.details,
                'details',
                isNull,
              ),
            ),
          );
        });
      });

      test('returns a deserialize user if the request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(user.toJson()))),
            HttpStatus.ok,
          ),
        );

        final responseUser = await codePushClient.getCurrentUser();
        expect(responseUser, equals(user));
      });
    });

    group('createPatchArtifact', () {
      const patchId = 0;
      const arch = 'aarch64';
      const platform = ReleasePlatform.android;
      const hash = 'test-hash';
      const size = 42;

      test('makes the correct request', () async {
        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        try {
          await codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          );
        } on Exception {
          // ignore
        }

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.MultipartRequest;
        expect(request.method, equals('POST'));
        expect(
          request.url,
          equals(v1('apps/$appId/patches/$patchId/artifacts')),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          request.fields,
          equals({
            'arch': arch,
            'platform': platform.name,
            'hash': hash,
            'size': '${fixture.readAsBytesSync().lengthInBytes}',
          }),
        );
      });

      group('when a hash signature is provided', () {
        const hashSignature = 'hash_signature';
        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync();

          try {
            await codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: fixture.path,
              patchId: patchId,
              arch: arch,
              platform: platform,
              hash: hash,
              hashSignature: hashSignature,
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patches/$patchId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(
            request.fields,
            equals({
              'arch': arch,
              'platform': platform.name,
              'hash': hash,
              'size': '${fixture.readAsBytesSync().lengthInBytes}',
              'hash_signature': hashSignature,
            }),
          );
        });
      });

      group('when a podfile lock hash is provided', () {
        const podfileLockHash = 'podfile-lock-hash';

        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync();

          try {
            await codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: fixture.path,
              patchId: patchId,
              arch: arch,
              platform: platform,
              hash: hash,
              podfileLockHash: podfileLockHash,
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patches/$patchId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(request.fields['podfile_lock_hash'], equals(podfileLockHash));
        });
      });

      group('when a package resolved hash is provided', () {
        const packageResolvedHash = 'package-resolved-hash';

        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync();

          try {
            await codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: fixture.path,
              patchId: patchId,
              arch: arch,
              platform: platform,
              hash: hash,
              packageResolvedHash: packageResolvedHash,
              nativePluginsHash: 'native-plugins-hash',
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patches/$patchId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(
            request.fields['package_resolved_hash'],
            equals(packageResolvedHash),
          );
          expect(
            request.fields['native_plugins_hash'],
            equals('native-plugins-hash'),
          );
        });
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer((_) async {
          return http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          );
        });

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        expect(
          codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer((_) async {
          return http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          );
        });

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        expect(
          codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('throws CodePushUploadException if the upload fails', () async {
        const artifactId = 42;
        const uploadUrl = 'https://example.com';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreatePatchArtifactResponse(
                    id: artifactId,
                    patchId: patchId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: uploadUrl,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          // A storage 409 must not read as an API conflict.
          http.StreamedResponse(const Stream.empty(), HttpStatus.conflict),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        await expectLater(
          codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          ),
          throwsA(
            isA<CodePushUploadException>()
                .having(
                  (e) => e.message,
                  'message',
                  contains('Failed to upload artifact'),
                )
                .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
                .having(
                  (e) => e,
                  'exception',
                  isNot(isA<CodePushConflictException>()),
                ),
          ),
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.last
                as http.BaseRequest;
        expect(request.url, equals(Uri.parse(uploadUrl)));
        expect(
          (request as http.MultipartRequest).files.single.length,
          equals(fixture.readAsBytesSync().lengthInBytes),
        );
      });

      test('completes when request succeeds', () async {
        const artifactId = 42;
        const uploadUrl = 'https://example.com';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreatePatchArtifactResponse(
                    id: artifactId,
                    patchId: patchId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: uploadUrl,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        await expectLater(
          codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          ),
          completes,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.first
                as http.MultipartRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(
            path: '/api/v1/apps/$appId/patches/$patchId/artifacts',
          ),
        );
      });

      test('uploads via a resumable session when the server '
          'selects resumable', () async {
        const artifactId = 42;
        const sessionUrl = 'https://storage.googleapis.com/session?upload_id=a';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreatePatchArtifactResponse(
                    id: artifactId,
                    patchId: patchId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: sessionUrl,
                    uploadMethod: ArtifactUploadMethod.resumable,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'patch.txt'))
          ..writeAsBytesSync([1, 2, 3, 4, 5]);

        await expectLater(
          codePushClient.createPatchArtifact(
            appId: appId,
            artifactPath: fixture.path,
            patchId: patchId,
            arch: arch,
            platform: platform,
            hash: hash,
          ),
          completes,
        );

        final requests = verify(
          () => httpClient.send(captureAny()),
        ).captured.cast<http.BaseRequest>();
        expect(requests, hasLength(2));
        final uploadRequest = requests.last;
        expect(uploadRequest.method, equals('PUT'));
        expect(uploadRequest.url, equals(Uri.parse(sessionUrl)));
        expect(uploadRequest.headers['content-range'], equals('bytes 0-4/5'));
      });
    });

    group('createReleaseArtifact', () {
      const appId = 'test-app-id';
      const releaseId = 0;
      const arch = 'aarch64';
      const platform = ReleasePlatform.android;
      const hash = 'test-hash';
      const size = 5;
      const canSideload = true;

      // Multipart form fields are always strings on the wire, so the
      // expected payloads are spelled out as Map<String, String>.
      // CreateReleaseArtifactRequest.toJson() returns JSON types (bool,
      // int, enum→string, etc.); the client stringifies at the multipart
      // boundary and drops null-valued keys (see createReleaseArtifact
      // in code_push_client.dart).
      group('when podfileLockHash is null', () {
        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync()
            ..writeAsStringSync('hello');

          try {
            await codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: null,
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/releases/$releaseId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(request.fields, <String, String>{
            'arch': arch,
            'platform': platform.name,
            'hash': hash,
            'filename': 'release.txt',
            'can_sideload': 'true',
            'size': '$size',
            // podfile_lock_hash absent.
          });
        });
      });

      group('when signing is provided', () {
        test('sends it as one JSON-encoded field', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync()
            ..writeAsStringSync('hello');

          try {
            await codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: null,
              signing: const ArtifactSigningRequest(
                mode: ReleaseSigningMode.managed,
                keyId: 7,
              ),
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(
            request.fields['signing'],
            equals('{"mode":"managed","key_id":7}'),
          );
        });
      });

      group('when podfileLockHash is provided', () {
        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync()
            ..writeAsStringSync('hello');

          try {
            await codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: podfileLockHash,
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/releases/$releaseId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(request.fields, <String, String>{
            'arch': arch,
            'platform': platform.name,
            'hash': hash,
            'filename': 'release.txt',
            'can_sideload': 'true',
            'size': '$size',
            'podfile_lock_hash': podfileLockHash,
          });
        });
      });

      group('when packageResolvedHash is provided', () {
        test('makes the correct request', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync()
            ..writeAsStringSync('hello');

          try {
            await codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: podfileLockHash,
              packageResolvedHash: 'package-resolved-hash',
              nativePluginsHash: 'native-plugins-hash',
            );
          } on Exception {
            // ignore
          }

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.MultipartRequest;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/releases/$releaseId/artifacts')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(request.fields, <String, String>{
            'arch': arch,
            'platform': platform.name,
            'hash': hash,
            'filename': 'release.txt',
            'can_sideload': 'true',
            'size': '$size',
            'podfile_lock_hash': podfileLockHash,
            'package_resolved_hash': 'package-resolved-hash',
            'native_plugins_hash': 'native-plugins-hash',
          });
        });
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer((_) async {
          return http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          );
        });

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        expect(
          codePushClient.createReleaseArtifact(
            appId: appId,
            artifactPath: fixture.path,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            hash: hash,
            canSideload: canSideload,
            podfileLockHash: null,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test(
        'throws a CodePushNotFoundException if the http response code is 404',
        () {
          when(() => httpClient.send(any())).thenAnswer((_) async {
            return http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
              HttpStatus.notFound,
            );
          });

          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync();

          expect(
            codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: null,
            ),
            throwsA(isA<CodePushNotFoundException>()),
          );
        },
      );

      test(
        'throws a CodePushConflictException if the http response code is 409',
        () {
          when(() => httpClient.send(any())).thenAnswer((_) async {
            return http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
              HttpStatus.conflict,
            );
          });

          final tempDir = Directory.systemTemp.createTempSync();
          final fixture = File(path.join(tempDir.path, 'release.txt'))
            ..createSync();

          expect(
            codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: fixture.path,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: null,
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        },
      );

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer((_) async {
          return http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          );
        });

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        expect(
          codePushClient.createReleaseArtifact(
            appId: appId,
            artifactPath: fixture.path,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            hash: hash,
            canSideload: canSideload,
            podfileLockHash: null,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('throws an exception if the upload fails', () async {
        const artifactId = 42;
        const uploadUrl = 'https://example.com';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreateReleaseArtifactResponse(
                    id: artifactId,
                    releaseId: releaseId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: uploadUrl,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          http.StreamedResponse(const Stream.empty(), HttpStatus.badRequest),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        await expectLater(
          codePushClient.createReleaseArtifact(
            appId: appId,
            artifactPath: fixture.path,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            hash: hash,
            canSideload: canSideload,
            podfileLockHash: null,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              contains('Failed to upload artifact'),
            ),
          ),
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.last
                as http.BaseRequest;
        expect(request.url, equals(Uri.parse(uploadUrl)));
        expect(
          (request as http.MultipartRequest).files.single.length,
          equals(fixture.readAsBytesSync().lengthInBytes),
        );
      });

      test('completes when request succeeds', () async {
        const artifactId = 42;
        const uploadUrl = 'https://example.com';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreateReleaseArtifactResponse(
                    id: artifactId,
                    releaseId: releaseId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: uploadUrl,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..createSync();

        await expectLater(
          codePushClient.createReleaseArtifact(
            appId: appId,
            artifactPath: fixture.path,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            hash: hash,
            canSideload: canSideload,
            podfileLockHash: podfileLockHash,
          ),
          completes,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.first
                as http.MultipartRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(
            path: '/api/v1/apps/$appId/releases/$releaseId/artifacts',
          ),
        );
      });

      test('uploads via a resumable session when the server '
          'selects resumable', () async {
        const artifactId = 42;
        const sessionUrl = 'https://storage.googleapis.com/session?upload_id=a';
        final responses = [
          http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreateReleaseArtifactResponse(
                    id: artifactId,
                    releaseId: releaseId,
                    arch: arch,
                    platform: platform,
                    hash: hash,
                    size: size,
                    url: sessionUrl,
                    uploadMethod: ArtifactUploadMethod.resumable,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
          http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final tempDir = Directory.systemTemp.createTempSync();
        final fixture = File(path.join(tempDir.path, 'release.txt'))
          ..writeAsBytesSync([1, 2, 3, 4, 5]);

        await expectLater(
          codePushClient.createReleaseArtifact(
            appId: appId,
            artifactPath: fixture.path,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            hash: hash,
            canSideload: canSideload,
            podfileLockHash: podfileLockHash,
          ),
          completes,
        );

        final requests = verify(
          () => httpClient.send(captureAny()),
        ).captured.cast<http.BaseRequest>();
        expect(requests, hasLength(2));
        final uploadRequest = requests.last;
        expect(uploadRequest.method, equals('PUT'));
        expect(uploadRequest.url, equals(Uri.parse(sessionUrl)));
        expect(uploadRequest.headers['content-range'], equals('bytes 0-4/5'));
      });

      group('resumable upload driver', () {
        const sessionUrl = 'https://storage.googleapis.com/session?id=abc';

        http.StreamedResponse resumableMeta() => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              json.encode(
                const CreateReleaseArtifactResponse(
                  id: 42,
                  releaseId: releaseId,
                  arch: arch,
                  platform: platform,
                  hash: hash,
                  size: size,
                  url: sessionUrl,
                  uploadMethod: ArtifactUploadMethod.resumable,
                ),
              ),
            ),
          ),
          HttpStatus.ok,
        );

        String fiveByteFixture() {
          final dir = Directory.systemTemp.createTempSync();
          return (File(
            path.join(dir.path, 'release.txt'),
          )..writeAsBytesSync([1, 2, 3, 4, 5])).path;
        }

        void stubActions(
          List<Future<http.StreamedResponse> Function()> actions,
        ) {
          when(
            () => httpClient.send(any()),
          ).thenAnswer((_) => actions.removeAt(0)());
        }

        Future<void> upload(String artifactPath) =>
            codePushClient.createReleaseArtifact(
              appId: appId,
              artifactPath: artifactPath,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
              hash: hash,
              canSideload: canSideload,
              podfileLockHash: null,
            );

        List<http.BaseRequest> capturedPuts() =>
            verify(
                  () => httpClient.send(captureAny()),
                ).captured
                .cast<http.BaseRequest>()
                .where((r) => r.method == 'PUT')
                .toList();

        test('continues to the next chunk on a 308 response', () async {
          stubActions([
            () async => resumableMeta(),
            () async => http.StreamedResponse(
              const Stream.empty(),
              308,
              headers: const {'range': 'bytes=0-2'},
            ),
            () async =>
                http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
          ]);

          await expectLater(upload(fiveByteFixture()), completes);

          final puts = capturedPuts();
          expect(puts, hasLength(2));
          expect(puts[0].headers['content-range'], 'bytes 0-4/5');
          expect(puts[1].headers['content-range'], 'bytes 3-4/5');
        });

        test('throws when a chunk returns an error status', () async {
          stubActions([
            () async => resumableMeta(),
            () async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.badRequest,
            ),
          ]);

          await expectLater(
            upload(fiveByteFixture()),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                contains('Failed to upload artifact'),
              ),
            ),
          );
        });

        test(
          'queries the offset and resumes after a network failure',
          () async {
            stubActions([
              () async => resumableMeta(),
              () async => throw http.ClientException('connection reset'),
              () async => http.StreamedResponse(
                const Stream.empty(),
                308,
                headers: const {'range': 'bytes=0-1'},
              ),
              () async =>
                  http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
            ]);

            await expectLater(upload(fiveByteFixture()), completes);

            final puts = capturedPuts();
            // failed chunk, status query, resumed chunk from offset 2.
            expect(puts, hasLength(3));
            expect(puts[1].headers['content-range'], 'bytes */5');
            expect(puts[2].headers['content-range'], 'bytes 2-4/5');
          },
        );

        test('throws when the status query returns an error', () async {
          stubActions([
            () async => resumableMeta(),
            () async => throw http.ClientException('connection reset'),
            () async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.badRequest,
            ),
          ]);

          await expectLater(
            upload(fiveByteFixture()),
            throwsA(isA<CodePushException>()),
          );
        });

        test('restarts from the beginning on a 308 with no range', () async {
          stubActions([
            () async => resumableMeta(),
            // 308 without a `range` header: GCS stored nothing, restart at 0.
            () async => http.StreamedResponse(const Stream.empty(), 308),
            () async =>
                http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
          ]);

          await expectLater(upload(fiveByteFixture()), completes);

          final puts = capturedPuts();
          expect(puts, hasLength(2));
          expect(puts[0].headers['content-range'], 'bytes 0-4/5');
          // Restarts from offset 0 rather than advancing.
          expect(puts[1].headers['content-range'], 'bytes 0-4/5');
        });

        test('throws when a 308 never makes forward progress', () async {
          // A session stuck at offset 0 keeps returning a 308 with no range;
          // the upload must give up rather than spin forever.
          stubActions([
            () async => resumableMeta(),
            for (var i = 0; i < 6; i++)
              () async => http.StreamedResponse(const Stream.empty(), 308),
          ]);

          await expectLater(
            upload(fiveByteFixture()),
            throwsA(isA<CodePushException>()),
          );
        });

        test('queries the offset and resumes after a 5xx', () async {
          stubActions([
            () async => resumableMeta(),
            () async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.serviceUnavailable,
            ),
            () async => http.StreamedResponse(
              const Stream.empty(),
              308,
              headers: const {'range': 'bytes=0-1'},
            ),
            () async =>
                http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
          ]);

          await expectLater(upload(fiveByteFixture()), completes);

          final puts = capturedPuts();
          // failed chunk, status query, resumed chunk from offset 2.
          expect(puts, hasLength(3));
          expect(puts[0].headers['content-range'], 'bytes 0-4/5');
          expect(puts[1].headers['content-range'], 'bytes */5');
          expect(puts[2].headers['content-range'], 'bytes 2-4/5');
        });

        test('throws when a 5xx persists through the status query', () async {
          stubActions([
            () async => resumableMeta(),
            () async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.serviceUnavailable,
            ),
            // The status query also fails, so we surface the error.
            () async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.serviceUnavailable,
            ),
          ]);

          await expectLater(
            upload(fiveByteFixture()),
            throwsA(isA<CodePushException>()),
          );
        });

        test('throws after exhausting retries on repeated 5xx', () async {
          // Each chunk PUT fails with a 5xx while the status query reports no
          // forward progress, so failures accumulate until we give up.
          final actions = <Future<http.StreamedResponse> Function()>[
            () async => resumableMeta(),
          ];
          for (var i = 0; i < 6; i++) {
            actions
              ..add(
                () async => http.StreamedResponse(
                  const Stream.empty(),
                  HttpStatus.serviceUnavailable,
                ),
              )
              ..add(
                () async => http.StreamedResponse(
                  const Stream.empty(),
                  308,
                  headers: const {'range': 'bytes=0-1'},
                ),
              );
          }
          stubActions(actions);

          await expectLater(
            upload(fiveByteFixture()),
            throwsA(isA<CodePushException>()),
          );
        });
      });
    });

    group('symbols', () {
      const releaseId = 7;
      const patchId = 11;
      const arch = 'aarch64';
      const platform = ReleasePlatform.android;
      const sessionUrl = 'https://storage.googleapis.com/session?upload_id=s';

      late File symbols;

      setUp(() {
        final tempDir = Directory.systemTemp.createTempSync();
        symbols = File(path.join(tempDir.path, 'app.sbsymbols'))
          ..writeAsBytesSync([1, 2, 3, 4, 5, 6]);
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreateSymbolsResponse(
                    url: sessionUrl,
                    uploadMethod: ArtifactUploadMethod.resumable,
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
        );
      });

      Future<List<http.BaseRequest>> capturedRequests() async {
        return verify(
          () => httpClient.send(captureAny()),
        ).captured.cast<http.BaseRequest>();
      }

      group('createReleaseSymbols', () {
        test('declares the symbols and PUTs them to the session', () async {
          await expectLater(
            codePushClient.createReleaseSymbols(
              appId: appId,
              releaseId: releaseId,
              platform: platform,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              compression: SymbolsCompression.gzip,
              symbolsPath: symbols.path,
            ),
            completes,
          );

          final requests = await capturedRequests();
          expect(requests, hasLength(2));
          final create = requests.first as http.Request;
          expect(create.method, equals('POST'));
          expect(
            create.url,
            equals(v1('apps/$appId/releases/$releaseId/symbols')),
          );
          expect(create.hasHeaders(expectedHeaders), isTrue);
          expect(
            json.decode(create.body),
            equals({
              'platform': platform.name,
              'arch': arch,
              'format': 'sbsymbols',
              'compression': 'gzip',
              'size': 6,
            }),
          );
          final upload = requests.last;
          expect(upload.method, equals('PUT'));
          expect(upload.url, equals(Uri.parse(sessionUrl)));
          expect(upload.headers['content-range'], equals('bytes 0-5/6'));
        });

        test('throws when the server refuses the symbols', () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse))),
              HttpStatus.forbidden,
            ),
          );

          expect(
            codePushClient.createReleaseSymbols(
              appId: appId,
              releaseId: releaseId,
              platform: platform,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              compression: SymbolsCompression.gzip,
              symbolsPath: symbols.path,
            ),
            throwsA(
              isA<CodePushException>().having(
                (exception) => exception.statusCode,
                'statusCode',
                equals(HttpStatus.forbidden),
              ),
            ),
          );
        });
      });

      group('createPatchSymbols', () {
        test('declares the symbols and PUTs them to the session', () async {
          await expectLater(
            codePushClient.createPatchSymbols(
              appId: appId,
              patchId: patchId,
              platform: platform,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              compression: SymbolsCompression.gzip,
              symbolsPath: symbols.path,
            ),
            completes,
          );

          final requests = await capturedRequests();
          expect(requests, hasLength(2));
          final create = requests.first as http.Request;
          expect(create.method, equals('POST'));
          expect(
            create.url,
            equals(v1('apps/$appId/patches/$patchId/symbols')),
          );
          expect(
            json.decode(create.body),
            equals({
              'platform': platform.name,
              'arch': arch,
              'format': 'sbsymbols',
              'compression': 'gzip',
              'size': 6,
            }),
          );
          expect(requests.last.method, equals('PUT'));
        });
      });
    });

    group('patch assets', () {
      const patchId = 11;
      const blobHash =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      const sessionUrl = 'https://storage.googleapis.com/session?upload_id=a';

      group('createPatchAssetUploads', () {
        test('requests upload sessions and decodes the response', () async {
          const upload = PatchAssetBlobUpload(
            hash: blobHash,
            url: sessionUrl,
            uploadMethod: ArtifactUploadMethod.resumable,
          );
          const expectedResponse = CreatePatchAssetUploadsResponse(
            uploads: [upload],
          );
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(expectedResponse))),
              HttpStatus.ok,
            ),
          );

          final result = await codePushClient.createPatchAssetUploads(
            appId: appId,
            patchId: patchId,
            blobs: const [
              PatchAssetBlobUploadRequest(hash: blobHash, size: 128),
            ],
          );

          expect(result, equals(expectedResponse));
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patches/$patchId/assets/uploads')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(
            json.decode(request.body),
            equals({
              'blobs': [
                {'hash': blobHash, 'size': 128},
              ],
            }),
          );
        });

        test('throws CodePushException when request fails', () async {
          const limitError = ErrorResponse(
            code: 'patch_asset_limit_exceeded',
            message: 'Asset byte limit exceeded',
          );
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(limitError))),
              HttpStatus.requestEntityTooLarge,
            ),
          );

          await expectLater(
            codePushClient.createPatchAssetUploads(
              appId: appId,
              patchId: patchId,
              blobs: const [
                PatchAssetBlobUploadRequest(hash: blobHash, size: 128),
              ],
            ),
            throwsA(
              isA<CodePushException>()
                  .having(
                    (e) => e.statusCode,
                    'statusCode',
                    equals(HttpStatus.requestEntityTooLarge),
                  )
                  .having(
                    (e) => e.code,
                    'code',
                    equals('patch_asset_limit_exceeded'),
                  ),
            ),
          );
        });
      });

      group('uploadPatchAssetBlob', () {
        test('PUTs the blob bytes to the resumable session', () async {
          final tempDir = Directory.systemTemp.createTempSync();
          addTearDown(() => tempDir.deleteSync(recursive: true));
          final blobFile = File(path.join(tempDir.path, 'blob.bin'))
            ..writeAsBytesSync([1, 2, 3, 4]);
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.ok,
            ),
          );

          await expectLater(
            codePushClient.uploadPatchAssetBlob(
              upload: const PatchAssetBlobUpload(
                hash: blobHash,
                url: sessionUrl,
                uploadMethod: ArtifactUploadMethod.resumable,
              ),
              path: blobFile.path,
            ),
            completes,
          );

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('PUT'));
          expect(request.url, equals(Uri.parse(sessionUrl)));
          expect(request.headers['content-range'], equals('bytes 0-3/4'));
        });

        test(
          'PUTs an empty body with Content-Range bytes */0 for a 0-byte blob',
          () async {
            final tempDir = Directory.systemTemp.createTempSync();
            addTearDown(() => tempDir.deleteSync(recursive: true));
            final blobFile = File(path.join(tempDir.path, 'empty.bin'))
              ..writeAsBytesSync(const []);
            when(() => httpClient.send(any())).thenAnswer(
              (_) async => http.StreamedResponse(
                const Stream.empty(),
                HttpStatus.ok,
              ),
            );

            await expectLater(
              codePushClient.uploadPatchAssetBlob(
                upload: const PatchAssetBlobUpload(
                  hash: blobHash,
                  url: sessionUrl,
                  uploadMethod: ArtifactUploadMethod.resumable,
                ),
                path: blobFile.path,
              ),
              completes,
            );

            final request =
                verify(() => httpClient.send(captureAny())).captured.single
                    as http.Request;
            expect(request.method, equals('PUT'));
            expect(request.url, equals(Uri.parse(sessionUrl)));
            expect(request.bodyBytes, isEmpty);
            expect(request.headers['content-range'], equals('bytes */0'));
          },
        );

        test(
          'retries a 0-byte blob upload on transient 5xx failure',
          () async {
            final tempDir = Directory.systemTemp.createTempSync();
            addTearDown(() => tempDir.deleteSync(recursive: true));
            final blobFile = File(path.join(tempDir.path, 'empty.bin'))
              ..writeAsBytesSync(const []);
            final responses = <http.StreamedResponse>[
              http.StreamedResponse(
                const Stream.empty(),
                HttpStatus.serviceUnavailable,
              ),
              http.StreamedResponse(
                const Stream.empty(),
                HttpStatus.ok,
              ),
            ];
            when(
              () => httpClient.send(any()),
            ).thenAnswer((_) async => responses.removeAt(0));

            await expectLater(
              codePushClient.uploadPatchAssetBlob(
                upload: const PatchAssetBlobUpload(
                  hash: blobHash,
                  url: sessionUrl,
                  uploadMethod: ArtifactUploadMethod.resumable,
                ),
                path: blobFile.path,
              ),
              completes,
            );

            final requests = verify(
              () => httpClient.send(captureAny()),
            ).captured.cast<http.Request>();
            expect(requests, hasLength(2));
            for (final request in requests) {
              expect(request.method, equals('PUT'));
              expect(request.url, equals(Uri.parse(sessionUrl)));
              expect(request.bodyBytes, isEmpty);
              expect(request.headers['content-range'], equals('bytes */0'));
            }
          },
        );
      });

      group('commitPatchAssets', () {
        const assets = {
          'assets/logo.png': PatchAssetManifestEntry(
            hash: blobHash,
            size: 128,
            encoding: 'whole',
          ),
        };

        test('commits the manifest and decodes the response', () async {
          const expectedResponse = CommitPatchAssetManifestResponse(
            hash: blobHash,
            assetBytes: 128,
            hashSignature: 'sig-123',
          );
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(expectedResponse))),
              HttpStatus.ok,
            ),
          );

          final result = await codePushClient.commitPatchAssets(
            appId: appId,
            patchId: patchId,
            assets: assets,
          );

          expect(result, equals(expectedResponse));
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patches/$patchId/assets/commit')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
          expect(
            json.decode(request.body),
            equals({
              'assets': {
                'assets/logo.png': {
                  'hash': blobHash,
                  'size': 128,
                  'encoding': 'whole',
                },
              },
            }),
          );
        });

        test('includes hash_signature when provided', () async {
          const expectedResponse = CommitPatchAssetManifestResponse(
            hash: blobHash,
            assetBytes: 128,
            hashSignature: 'customer-sig',
          );
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(expectedResponse))),
              HttpStatus.ok,
            ),
          );

          final result = await codePushClient.commitPatchAssets(
            appId: appId,
            patchId: patchId,
            assets: assets,
            hashSignature: 'customer-sig',
          );

          expect(result, equals(expectedResponse));
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(
            json.decode(request.body),
            equals({
              'assets': {
                'assets/logo.png': {
                  'hash': blobHash,
                  'size': 128,
                  'encoding': 'whole',
                },
              },
              'hash_signature': 'customer-sig',
            }),
          );
        });

        test('throws CodePushException when commit fails', () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse))),
              HttpStatus.conflict,
            ),
          );

          await expectLater(
            codePushClient.commitPatchAssets(
              appId: appId,
              patchId: patchId,
              assets: assets,
            ),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.statusCode,
                'statusCode',
                equals(HttpStatus.conflict),
              ),
            ),
          );
        });
      });
    });

    group('createApp', () {
      test('makes the correct request', () async {
        codePushClient
            .createApp(organizationId: organizationId, displayName: displayName)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.createApp(
            organizationId: organizationId,
            displayName: displayName,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.createApp(
            organizationId: organizationId,
            displayName: displayName,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(const App(id: appId, displayName: displayName)),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.createApp(
            organizationId: organizationId,
            displayName: displayName,
          ),
          completion(
            equals(
              isA<App>()
                  .having((a) => a.id, 'id', appId)
                  .having((a) => a.displayName, 'displayName', displayName),
            ),
          ),
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(path: '/api/v1/apps'),
        );
      });
    });

    group('createChannel', () {
      const channel = 'stable';

      test('makes the correct request', () async {
        codePushClient.createChannel(appId: appId, channel: channel).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/channels')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.createChannel(appId: appId, channel: channel),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.createChannel(appId: appId, channel: channel),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        const channelId = 0;
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const Channel(id: channelId, appId: appId, name: channel),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.createChannel(appId: appId, channel: channel),
          completion(
            equals(
              isA<Channel>()
                  .having((c) => c.id, 'id', channelId)
                  .having((c) => c.appId, 'appId', appId)
                  .having((c) => c.name, 'name', channel),
            ),
          ),
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(
            path: '/api/v1/apps/$appId/channels',
          ),
        );
      });
    });

    group('createPatch', () {
      const releaseId = 0;

      test('makes the correct request', () async {
        codePushClient
            .createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/patches')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('sends the link fields when given', () async {
        codePushClient
            .createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
              platform: ReleasePlatform.ios,
              linkKey: 'abc123',
              gitSha: 'abc123',
              gitDirty: false,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'release_id': releaseId,
            'metadata': {'foo': 'bar'},
            'platform': 'ios',
            'link_key': 'abc123',
            'git_sha': 'abc123',
            'git_dirty': false,
          }),
        );
      });

      test('omits the link fields when not given', () async {
        codePushClient
            .createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'release_id': releaseId,
            'metadata': {'foo': 'bar'},
          }),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.createPatch(
            appId: appId,
            releaseId: releaseId,
            metadata: {'foo': 'bar'},
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.createPatch(
            appId: appId,
            releaseId: releaseId,
            metadata: {'foo': 'bar'},
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        const patchId = 0;
        const patchNumber = 1;
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const CreatePatchResponse(id: patchId, number: patchNumber),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.createPatch(
            appId: appId,
            releaseId: releaseId,
            metadata: {'foo': 'bar'},
          ),
          completion(
            equals(
              isA<CreatePatchResponse>()
                  .having((c) => c.id, 'id', patchId)
                  .having((c) => c.number, 'number', patchNumber),
            ),
          ),
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(path: '/api/v1/apps/$appId/patches'),
        );
      });
    });

    group('createRelease', () {
      const version = '1.0.0';

      test('makes the correct request', () async {
        codePushClient
            .createRelease(
              appId: appId,
              version: version,
              flutterRevision: flutterRevision,
              flutterVersion: flutterVersion,
              displayName: displayName,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/releases')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('includes patch_groups when provided', () async {
        final expectedRelease = Release(
          id: 1,
          appId: appId,
          version: version,
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersion,
          displayName: displayName,
          platforms: const {},
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          patchGroups: const ['supported', 'v1.0'],
        );
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  CreateReleaseResponse(release: expectedRelease).toJson(),
                ),
              ),
            ),
            HttpStatus.created,
          ),
        );

        final release = await codePushClient.createRelease(
          appId: appId,
          version: version,
          flutterRevision: flutterRevision,
          flutterVersion: flutterVersion,
          displayName: displayName,
          patchGroups: const ['supported', 'v1.0'],
        );

        expect(release.patchGroups, equals(['supported', 'v1.0']));
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          containsPair('patch_groups', ['supported', 'v1.0']),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.createRelease(
            appId: appId,
            version: version,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: displayName,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.createRelease(
            appId: appId,
            version: version,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: displayName,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        const releaseId = 0;
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  CreateReleaseResponse(
                    release: Release(
                      id: releaseId,
                      appId: appId,
                      version: version,
                      flutterRevision: flutterRevision,
                      flutterVersion: flutterVersion,
                      displayName: displayName,
                      platforms: const {},
                      createdAt: DateTime.utc(2023),
                      updatedAt: DateTime.utc(2023),
                    ),
                  ),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.createRelease(
            appId: appId,
            version: version,
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: displayName,
          ),
          completion(
            equals(
              isA<Release>()
                  .having((r) => r.id, 'id', releaseId)
                  .having((r) => r.appId, 'appId', appId)
                  .having((r) => r.version, 'version', version)
                  .having(
                    (r) => r.flutterRevision,
                    'flutterRevision',
                    flutterRevision,
                  )
                  .having(
                    (r) => r.flutterVersion,
                    'flutterVersion',
                    flutterVersion,
                  )
                  .having((r) => r.displayName, 'displayName', displayName)
                  .having(
                    (r) => r.platforms,
                    'platforms',
                    isEmpty,
                  ),
            ),
          ),
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(
            path: '/api/v1/apps/$appId/releases',
          ),
        );
      });
    });

    group('createBuildRun', () {
      const appId = 'test-app-id';
      final request = CreateBuildRunRequest(
        runId: 'run-id',
        command: BuildRunCommand.patch,
        platform: ReleasePlatform.ios,
        outcome: BuildRunOutcome.failed,
        reason: BuildRunFailureReason.linkPercentage,
        releaseId: 1,
        startedAt: DateTime.utc(2026, 11, 10),
        durationMs: 1000,
        dryRun: false,
      );

      test('posts the run to the app', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode({
                  'id': 7,
                  'artifact_uploads': [
                    {
                      'id': 3,
                      'kind': 'debug_bundle',
                      'shared_by': 'flag',
                      'upload_url': 'https://storage.example/session',
                    },
                  ],
                }),
              ),
            ),
            HttpStatus.created,
          ),
        );

        final response = await codePushClient.createBuildRun(
          appId: appId,
          request: request,
        );

        expect(
          response,
          equals(
            CreateBuildRunResponse(
              id: 7,
              artifactUploads: [
                RunArtifactUpload(
                  id: 3,
                  kind: RunArtifactKind.debugBundle,
                  sharedBy: RunArtifactSharedBy.flag,
                  uploadUrl: Uri.parse('https://storage.example/session'),
                ),
              ],
            ),
          ),
        );

        final sent =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(sent.method, equals('POST'));
        expect(sent.url, equals(v1('apps/$appId/runs')));
        expect(sent.hasHeaders(expectedHeaders), isTrue);
        expect(json.decode(sent.body), equals(request.toJson()));
      });

      test('throws a CodePushException when the server refuses', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.forbidden),
        );

        await expectLater(
          codePushClient.createBuildRun(appId: appId, request: request),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('updateBuildRun', () {
      const appId = 'test-app-id';

      test('links the run to the release', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await codePushClient.updateBuildRun(
          appId: appId,
          runId: 7,
          releaseId: 42,
        );

        final sent =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(sent.method, equals('PATCH'));
        expect(sent.url, equals(v1('apps/$appId/runs/7')));
        expect(sent.hasHeaders(expectedHeaders), isTrue);
        expect(json.decode(sent.body), equals({'release_id': 42}));
      });

      test('throws a CodePushException when the server refuses', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.conflict),
        );

        await expectLater(
          codePushClient.updateBuildRun(appId: appId, runId: 7, releaseId: 42),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('uploadRunArtifact', () {
      test('puts the file to the upload session', () async {
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/patch-debug.zip')
          ..writeAsBytesSync([1, 2, 3]);
        final upload = RunArtifactUpload(
          id: 3,
          kind: RunArtifactKind.debugBundle,
          sharedBy: RunArtifactSharedBy.setting,
          uploadUrl: Uri.parse('https://storage.example/session'),
        );
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
        );

        await codePushClient.uploadRunArtifact(
          upload: upload,
          path: file.path,
        );

        final sent =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(sent.method, equals('PUT'));
        expect(sent.url, equals(upload.uploadUrl));
        expect(sent.headers['content-range'], equals('bytes 0-2/3'));
        expect(sent.bodyBytes, equals([1, 2, 3]));
      });
    });

    group('updateReleaseStatus', () {
      const appId = 'test-app-id';
      const releaseId = 42;
      const platform = ReleasePlatform.android;

      test('makes the correct request', () async {
        codePushClient
            .updateReleaseStatus(
              appId: appId,
              releaseId: releaseId,
              platform: platform,
              status: ReleaseStatus.active,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('apps/$appId/releases/$releaseId')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the response is not a 204', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.updateReleaseStatus(
            appId: appId,
            releaseId: releaseId,
            platform: platform,
            status: ReleaseStatus.active,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('completes when the server responds with a 204', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        expect(
          codePushClient.updateReleaseStatus(
            appId: appId,
            releaseId: releaseId,
            platform: platform,
            status: ReleaseStatus.active,
          ),
          completes,
        );
      });

      test('includes patch_groups when provided', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.updateReleaseStatus(
          appId: appId,
          releaseId: releaseId,
          platform: platform,
          status: ReleaseStatus.active,
          patchGroups: const ['supported'],
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          containsPair('patch_groups', ['supported']),
        );
      });
    });

    group('deleteApp', () {
      test('makes the correct request', () async {
        codePushClient.deleteApp(appId: appId).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('DELETE'));
        expect(request.url, equals(v1('apps/$appId')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.deleteApp(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.deleteApp(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.deleteApp(appId: appId);

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(path: '/api/v1/apps/$appId'),
        );
      });
    });

    group('updateApp', () {
      const displayName = 'New Name';

      test('makes the correct request', () async {
        codePushClient
            .updateApp(appId: appId, displayName: displayName)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('apps/$appId')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(json.decode(request.body), equals({'name': displayName}));
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.updateApp(appId: appId, displayName: displayName),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
        );

        await expectLater(
          codePushClient.updateApp(appId: appId, displayName: displayName),
          completes,
        );
      });
    });

    group('archiveApp', () {
      test('makes the correct request', () async {
        codePushClient.archiveApp(appId: appId).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/archive')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.archiveApp(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(codePushClient.archiveApp(appId: appId), completes);
      });
    });

    group('unarchiveApp', () {
      test('makes the correct request', () async {
        codePushClient.unarchiveApp(appId: appId).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/unarchive')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.unarchiveApp(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(codePushClient.unarchiveApp(appId: appId), completes);
      });
    });

    group('updateCurrentUser', () {
      test('makes the correct request', () async {
        codePushClient.updateCurrentUser(displayName: 'Jane Doe').ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('users/me')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          json.decode(request.body),
          equals({'display_name': 'Jane Doe'}),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.updateCurrentUser(displayName: 'Jane Doe'),
          throwsA(isA<CodePushException>()),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.updateCurrentUser(displayName: 'Jane Doe'),
          completes,
        );
      });
    });

    group('getEmailNotificationsEnabled', () {
      test('makes the correct request', () async {
        codePushClient.getEmailNotificationsEnabled().ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('users/me/notification_preferences')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getEmailNotificationsEnabled(),
          throwsA(isA<CodePushException>()),
        );
      });

      test('returns the setting', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode({
                  'preferences': {'are_email_notifications_enabled': false},
                }),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.getEmailNotificationsEnabled(),
          completion(isFalse),
        );
      });
    });

    group('setEmailNotificationsEnabled', () {
      test('makes the correct request', () async {
        codePushClient.setEmailNotificationsEnabled(enabled: false).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('users/me/notification_preferences')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          json.decode(request.body),
          equals({'are_email_notifications_enabled': false}),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.setEmailNotificationsEnabled(enabled: true),
          throwsA(isA<CodePushException>()),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.setEmailNotificationsEnabled(enabled: true),
          completes,
        );
      });
    });

    group('transferApp', () {
      const organizationId = 42;

      test('makes the correct request', () async {
        codePushClient
            .transferApp(organizationId: organizationId, appId: appId)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('organizations/$organizationId/apps')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        // Sent as snake_case; do not "fix" this to camelCase.
        expect(json.decode(request.body), equals({'app_id': appId}));
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.transferApp(
            organizationId: organizationId,
            appId: appId,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.ok),
        );

        await expectLater(
          codePushClient.transferApp(
            organizationId: organizationId,
            appId: appId,
          ),
          completes,
        );
      });
    });

    group('deleteChannel', () {
      const channelId = 7;

      test('makes the correct request', () async {
        codePushClient
            .deleteChannel(appId: appId, channelId: channelId)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('DELETE'));
        expect(request.url, equals(v1('apps/$appId/channels/$channelId')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.deleteChannel(appId: appId, channelId: channelId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.deleteChannel(appId: appId, channelId: channelId),
          completes,
        );
      });
    });

    group('deleteRelease', () {
      const releaseId = 42;

      test('makes the correct request', () async {
        codePushClient
            .deleteRelease(appId: appId, releaseId: releaseId)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('DELETE'));
        expect(request.url, equals(v1('apps/$appId/releases/$releaseId')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws CodePushForbiddenException on 403', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );

        expect(
          codePushClient.deleteRelease(appId: appId, releaseId: releaseId),
          throwsA(
            isA<CodePushForbiddenException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('throws CodePushNotFoundException on 404', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.notFound,
          ),
        );

        expect(
          codePushClient.deleteRelease(appId: appId, releaseId: releaseId),
          throwsA(isA<CodePushNotFoundException>()),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.deleteRelease(appId: appId, releaseId: releaseId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.deleteRelease(appId: appId, releaseId: releaseId),
          completes,
        );
      });
    });

    group('deleteReleaseArtifacts', () {
      const releaseId = 42;

      test('makes the correct request', () async {
        codePushClient
            .deleteReleaseArtifacts(
              appId: appId,
              releaseId: releaseId,
              platform: ReleasePlatform.ios,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('DELETE'));
        expect(
          request.url,
          equals(v1('apps/$appId/releases/$releaseId/artifacts?platform=ios')),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws CodePushForbiddenException on 403', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );

        expect(
          codePushClient.deleteReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.ios,
          ),
          throwsA(
            isA<CodePushForbiddenException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('throws CodePushNotFoundException on 404', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.notFound,
          ),
        );

        expect(
          codePushClient.deleteReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.ios,
          ),
          throwsA(isA<CodePushNotFoundException>()),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.deleteReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.ios,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.deleteReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.ios,
          ),
          completes,
        );
      });
    });

    group('getReleaseProduction', () {
      const releaseId = 42;
      const production = ReleaseProduction(
        ios: ReleasePlatformProduction(
          setting: 'automatic',
          source: 'app_store',
        ),
        android: ReleasePlatformProduction(setting: 'not_production'),
      );

      test('makes the correct request', () async {
        codePushClient
            .getReleaseProduction(appId: appId, releaseId: releaseId)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(
          request.url,
          equals(v1('apps/$appId/releases/$releaseId/production')),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws CodePushForbiddenException on 403', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );

        expect(
          codePushClient.getReleaseProduction(
            appId: appId,
            releaseId: releaseId,
          ),
          throwsA(isA<CodePushForbiddenException>()),
        );
      });

      test('returns the production answer on success', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(production.toJson()))),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.getReleaseProduction(
            appId: appId,
            releaseId: releaseId,
          ),
          completion(equals(production)),
        );
      });
    });

    group('setReleasePlatformProduction', () {
      const releaseId = 42;
      const answer = ReleasePlatformProduction(
        setting: 'production',
        source: 'user',
      );

      test('makes the correct request', () async {
        codePushClient
            .setReleasePlatformProduction(
              appId: appId,
              releaseId: releaseId,
              platform: ReleasePlatform.android,
              setting: ReleaseProductionSetting.production,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PUT'));
        expect(
          request.url,
          equals(v1('apps/$appId/releases/$releaseId/production/android')),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          json.decode(request.body),
          equals({'setting': 'production'}),
        );
      });

      test('throws CodePushForbiddenException on 403', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );

        expect(
          codePushClient.setReleasePlatformProduction(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.android,
            setting: ReleaseProductionSetting.production,
          ),
          throwsA(
            isA<CodePushForbiddenException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('throws CodePushNotFoundException on 404', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.notFound,
          ),
        );

        expect(
          codePushClient.setReleasePlatformProduction(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.ios,
            setting: ReleaseProductionSetting.automatic,
          ),
          throwsA(isA<CodePushNotFoundException>()),
        );
      });

      test('returns the platform answer on success', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(answer.toJson()))),
            HttpStatus.ok,
          ),
        );

        await expectLater(
          codePushClient.setReleasePlatformProduction(
            appId: appId,
            releaseId: releaseId,
            platform: ReleasePlatform.android,
            setting: ReleaseProductionSetting.production,
          ),
          completion(equals(answer)),
        );
      });
    });

    group('getApp', () {
      final app = AppMetadata(
        appId: 'app-id',
        displayName: 'Shorebird Example',
        createdAt: DateTime.utc(2022),
        updatedAt: DateTime.utc(2023),
      );

      test('makes the correct request', () async {
        codePushClient.getApp(appId: 'app-id').ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('apps/app-id')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('returns null if the response is a 404', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.notFound),
        );

        expect(await codePushClient.getApp(appId: 'app-id'), isNull);
      });

      test('throws an exception if the http request fails', () {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getApp(appId: 'app-id'),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('returns the app when the request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(app))),
            HttpStatus.ok,
          ),
        );

        expect(await codePushClient.getApp(appId: 'app-id'), equals(app));
      });
    });

    group('getSigningKey', () {
      const signingKey = SigningKey(id: 7, publicKeyPem: 'pem');

      test('makes the correct request', () async {
        codePushClient.getSigningKey(appId: 'app-id').ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('apps/app-id/signing-key')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails', () {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.serviceUnavailable,
          ),
        );

        expect(
          codePushClient.getSigningKey(appId: 'app-id'),
          throwsA(isA<CodePushException>()),
        );
      });

      test('returns the key when the request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(
                  const GetSigningKeyResponse(signingKey: signingKey),
                ),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        expect(
          await codePushClient.getSigningKey(appId: 'app-id'),
          equals(signingKey),
        );
      });
    });

    group('getApps', () {
      group('makes the correct request', () {
        test('when includeArchived is not specified', () async {
          codePushClient.getApps().ignore();
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(request.url, equals(v1('apps')));
          expect(request.hasHeaders(expectedHeaders), isTrue);
        });

        test('when includeArchived is true', () async {
          codePushClient.getApps(includeArchived: true).ignore();
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(request.url, equals(v1('apps?includeArchived=true')));
          expect(request.hasHeaders(expectedHeaders), isTrue);
        });
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getApps(),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.getApps(),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds (empty)', () async {
        final expected = <AppMetadata>[];
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(json.encode(GetAppsResponse(apps: expected))),
            ),
            HttpStatus.ok,
          ),
        );

        final apps = await codePushClient.getApps();
        expect(apps, isEmpty);
      });

      test('completes when request succeeds (populated)', () async {
        final expected = [
          AppMetadata(
            appId: '1',
            displayName: 'Shorebird Example',
            createdAt: DateTime.utc(2022),
            updatedAt: DateTime.utc(2023),
          ),
          AppMetadata(
            appId: '2',
            displayName: 'Shorebird Clock',
            createdAt: DateTime.utc(2022),
            updatedAt: DateTime.utc(2023),
          ),
        ];

        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(json.encode(GetAppsResponse(apps: expected))),
            ),
            HttpStatus.ok,
          ),
        );

        final actual = await codePushClient.getApps();
        expect(json.encode(actual), equals(json.encode(expected)));
      });
    });

    group('getChannels', () {
      const appId = 'test-app-id';

      test('makes the correct request', () async {
        codePushClient.getChannels(appId: appId).ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('apps/$appId/channels')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getChannels(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getChannels(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds (empty)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode([]))),
            HttpStatus.ok,
          ),
        );

        final apps = await codePushClient.getChannels(appId: appId);
        expect(apps, isEmpty);
      });

      test('completes when request succeeds (populated)', () async {
        final expected = [
          const Channel(id: 0, appId: '1', name: 'stable'),
          const Channel(id: 1, appId: '2', name: 'development'),
        ];

        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(expected))),
            HttpStatus.ok,
          ),
        );

        final actual = await codePushClient.getChannels(appId: appId);
        expect(json.encode(actual), equals(json.encode(expected)));
      });
    });

    group('getReleases', () {
      const appId = 'test-app-id';

      group('makes the correct request', () {
        test('when sideloadableOnly is not specified', () async {
          codePushClient.getReleases(appId: appId).ignore();
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(request.url, equals(v1('apps/$appId/releases')));
          expect(request.hasHeaders(expectedHeaders), isTrue);
        });

        test('when sideloadableOnly is true', () async {
          codePushClient
              .getReleases(appId: appId, sideloadableOnly: true)
              .ignore();
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(
            request.url,
            equals(v1('apps/$appId/releases?sideloadable=true')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
        });
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getReleases(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getReleases(appId: appId),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds (empty)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(json.encode(const GetReleasesResponse(releases: []))),
            ),
            HttpStatus.ok,
          ),
        );

        final releases = await codePushClient.getReleases(appId: appId);
        expect(releases, isEmpty);
      });

      test('completes when request succeeds (populated)', () async {
        final expected = [
          Release(
            id: 0,
            appId: '1',
            version: '1.0.0',
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: 'v1.0.0',
            platforms: const {
              ReleasePlatform.android: ReleasePlatformDetails(
                status: ReleaseStatus.draft,
              ),
            },
            createdAt: DateTime.utc(2022),
            updatedAt: DateTime.utc(2023),
          ),
          Release(
            id: 1,
            appId: '2',
            version: '1.0.1',
            flutterRevision: flutterRevision,
            flutterVersion: flutterVersion,
            displayName: 'v1.0.1',
            platforms: const {},
            createdAt: DateTime.utc(2022),
            updatedAt: DateTime.utc(2023),
          ),
        ];

        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(json.encode(GetReleasesResponse(releases: expected))),
            ),
            HttpStatus.ok,
          ),
        );

        final actual = await codePushClient.getReleases(appId: appId);
        expect(json.encode(actual), equals(json.encode(expected)));
      });
    });

    group('getPatches', () {
      group('when request is not successful', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getPatches(appId: appId, releaseId: 123),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when request is successful', () {
        late GetReleasePatchesResponse response;
        late ReleasePatch patch;

        setUp(() {
          patch = const ReleasePatch(
            id: 0,
            number: 1,
            channel: 'stable',
            isRolledBack: false,
            artifacts: [],
          );
          response = GetReleasePatchesResponse(patches: [patch]);
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(response))),
              HttpStatus.ok,
            ),
          );
        });

        test('deserializes GetReleasePatchesResponse', () async {
          final patches = await codePushClient.getPatches(
            appId: appId,
            releaseId: 123,
          );
          expect(patches, equals([patch]));
        });
      });
    });

    group('getReleaseArtifacts', () {
      const appId = 'test-app-id';
      const releaseId = 0;
      const arch = 'aarch64';
      const platform = ReleasePlatform.android;

      test('makes the correct request', () async {
        codePushClient
            .getReleaseArtifacts(
              appId: appId,
              releaseId: releaseId,
              arch: arch,
              platform: platform,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(
          request.url,
          equals(
            v1(
              'apps/$appId/releases/$releaseId/artifacts?arch=$arch&platform=${platform.name}',
            ),
          ),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(
                HttpStatus.failedDependency,
              ),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getReleaseArtifacts(
            appId: appId,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        final expected = [
          const ReleaseArtifact(
            id: 0,
            releaseId: releaseId,
            arch: arch,
            platform: platform,
            url: 'https://example.com',
            hash: '#',
            size: 42,
            canSideload: true,
          ),
        ];

        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode(GetReleaseArtifactsResponse(artifacts: expected)),
              ),
            ),
            HttpStatus.ok,
          ),
        );

        final actual = await codePushClient.getReleaseArtifacts(
          appId: appId,
          releaseId: releaseId,
          arch: arch,
          platform: platform,
        );
        expect(json.encode(actual), equals(json.encode(expected)));
      });
    });

    group('promotePatch', () {
      const patchId = 0;
      const channelId = 0;

      test('makes the correct request', () async {
        codePushClient
            .promotePatch(appId: appId, patchId: patchId, channelId: channelId)
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('apps/$appId/patches/promote')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          json.decode(request.body),
          equals({'patch_id': patchId, 'channel_id': channelId}),
        );
      });

      test('sends rollout_percentage when given', () async {
        codePushClient
            .promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channelId,
              rolloutPercentage: 12.5,
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'patch_id': patchId,
            'channel_id': channelId,
            'rollout_percentage': 12.5,
          }),
        );
      });

      test('sends the timed rollout schedule when given', () async {
        codePushClient
            .promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channelId,
              rolloutSteps: const [
                RolloutStep(percentage: 1, durationMinutes: 240),
                RolloutStep(percentage: 100),
              ],
              rolloutPauseWeekends: true,
              rolloutTimezone: 'America/New_York',
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'patch_id': patchId,
            'channel_id': channelId,
            'rollout_steps': [
              {'percentage': 1, 'duration_minutes': 240},
              {'percentage': 100},
            ],
            'rollout_pause_weekends': true,
            'rollout_timezone': 'America/New_York',
          }),
        );
      });

      test('sends platforms when given', () async {
        codePushClient
            .promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channelId,
              platforms: [ReleasePlatform.android],
            )
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'patch_id': patchId,
            'channel_id': channelId,
            'platforms': ['android'],
          }),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.promotePatch(
            appId: appId,
            patchId: patchId,
            channelId: channelId,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.promotePatch(
            appId: appId,
            patchId: patchId,
            channelId: channelId,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.created),
        );

        await expectLater(
          codePushClient.promotePatch(
            appId: appId,
            patchId: patchId,
            channelId: channelId,
          ),
          completes,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;

        expect(
          request.url,
          codePushClient.hostedUri.replace(
            path: '/api/v1/apps/$appId/patches/promote',
          ),
        );
      });
    });

    group('setPatchRollout', () {
      const releaseId = 7;
      const patchId = 11;

      Future<void> setPatchRollout() => codePushClient.setPatchRollout(
        appId: appId,
        releaseId: releaseId,
        patchId: patchId,
        request: const SetPatchRolloutPercentageRequest(rolloutPercentage: 50),
      );

      test('makes the correct request', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await setPatchRollout();

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PUT'));
        expect(
          request.url,
          equals(
            v1('apps/$appId/releases/$releaseId/patches/$patchId/rollout'),
          ),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(
          json.decode(request.body),
          equals({'rollout_percentage': 50}),
        );
      });

      test('sends the timed rollout schedule when given', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await codePushClient.setPatchRollout(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
          request: const SetPatchRolloutScheduleRequest(
            rolloutSteps: [
              RolloutStep(percentage: 10, durationMinutes: 720),
              RolloutStep(percentage: 100),
            ],
            rolloutPauseWeekends: true,
            rolloutTimezone: 'America/New_York',
          ),
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'rollout_steps': [
              {'percentage': 10, 'duration_minutes': 720},
              {'percentage': 100},
            ],
            'rollout_pause_weekends': true,
            'rollout_timezone': 'America/New_York',
          }),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          setPatchRollout(),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test('throws a conflict exception on 409', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.conflict,
          ),
        );

        expect(
          setPatchRollout(),
          throwsA(
            isA<CodePushConflictException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });
    });

    group('rollbackPatch', () {
      const releaseId = 7;
      const patchId = 11;

      test('makes the correct request', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await codePushClient.rollbackPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(
          request.url,
          equals(
            v1('apps/$appId/releases/$releaseId/patches/$patchId/rollback'),
          ),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('sends no body without platforms', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.rollbackPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.body, isEmpty);
      });

      test('sends platforms when given', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.rollbackPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
          platforms: [ReleasePlatform.ios],
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'platforms': ['ios'],
          }),
        );
      });

      test('returns false on 304 Not Modified (idempotent)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.notModified,
          ),
        );

        await expectLater(
          codePushClient.rollbackPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          completion(isFalse),
        );
      });

      test('returns true on 204 No Content', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await expectLater(
          codePushClient.rollbackPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          completion(isTrue),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.rollbackPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test(
        'throws a parsed exception on a structured error response',
        () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
              HttpStatus.failedDependency,
            ),
          );

          expect(
            codePushClient.rollbackPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
            ),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                errorResponse.message,
              ),
            ),
          );
        },
      );
    });

    group('rollforwardPatch', () {
      const releaseId = 7;
      const patchId = 11;

      test('makes the correct request', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await codePushClient.rollforwardPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('POST'));
        expect(
          request.url,
          equals(
            v1('apps/$appId/releases/$releaseId/patches/$patchId/rollforward'),
          ),
        );
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('sends no body without platforms', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.rollforwardPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.body, isEmpty);
      });

      test('sends platforms when given', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await codePushClient.rollforwardPatch(
          appId: appId,
          releaseId: releaseId,
          patchId: patchId,
          platforms: [ReleasePlatform.ios],
        );

        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(
          json.decode(request.body),
          equals({
            'platforms': ['ios'],
          }),
        );
      });

      test('returns false on 304 Not Modified (idempotent)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.notModified,
          ),
        );

        await expectLater(
          codePushClient.rollforwardPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          completion(isFalse),
        );
      });

      test('returns true on 204 No Content', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.noContent,
          ),
        );

        await expectLater(
          codePushClient.rollforwardPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          completion(isTrue),
        );
      });

      test('throws an exception if the http request fails (unknown)', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.badRequest,
          ),
        );

        expect(
          codePushClient.rollforwardPatch(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              CodePushClient.unknownErrorMessageFor(HttpStatus.badRequest),
            ),
          ),
        );
      });

      test(
        'throws a parsed exception on a structured error response',
        () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
              HttpStatus.failedDependency,
            ),
          );

          expect(
            codePushClient.rollforwardPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
            ),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                errorResponse.message,
              ),
            ),
          );
        },
      );
    });

    group('getOrganizationMemberships', () {
      group('when response is not success', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getOrganizationMemberships(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when response is successful', () {
        late GetOrganizationsResponse response;
        late OrganizationMembership membership;

        setUp(() {
          membership = OrganizationMembership(
            role: Role.admin,
            organization: organizationForTest(),
          );
          response = GetOrganizationsResponse(organizations: [membership]);
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(response))),
              HttpStatus.ok,
            ),
          );
        });

        test('deserializes GetOrganizationMembershipsResponse', () async {
          final memberships = await codePushClient.getOrganizationMemberships();
          expect(memberships, equals([membership]));
        });
      });
    });

    group('createOrganization', () {
      test('makes the correct request', () async {
        codePushClient.createOrganization(name: 'Acme Corp').ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('organizations')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(json.decode(request.body), equals({'name': 'Acme Corp'}));
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.createOrganization(name: 'Acme Corp'),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('returns the created organization', () async {
        final organization = organizationForTest();
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(organization.toJson()))),
            HttpStatus.created,
          ),
        );

        await expectLater(
          codePushClient.createOrganization(name: organization.name),
          completion(equals(organization)),
        );
      });
    });

    group('updateOrganization', () {
      test('makes the correct request', () async {
        codePushClient
            .updateOrganization(organizationId: 42, name: 'Acme Corp')
            .ignore();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('organizations/42')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
        expect(json.decode(request.body), equals({'name': 'Acme Corp'}));
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.updateOrganization(
            organizationId: 42,
            name: 'Acme Corp',
          ),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.message,
              'message',
              errorResponse.message,
            ),
          ),
        );
      });

      test('completes when the request succeeds', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );

        await expectLater(
          codePushClient.updateOrganization(
            organizationId: 42,
            name: 'Acme Corp',
          ),
          completes,
        );
      });
    });

    group('organization members', () {
      const organizationId = 42;
      const member = OrganizationUser(
        user: PublicUser(id: 7, email: 'bob@acme.com'),
        role: Role.developer,
      );
      final invite = InvitationSummary(
        id: 'inv-1',
        email: 'carol@acme.com',
        role: Role.viewer,
        createdAt: DateTime.utc(2026, 10),
        expiresAt: DateTime.utc(2026, 10, 15),
      );

      void respond(Object? body, int status) {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            body == null
                ? const Stream.empty()
                : Stream.value(utf8.encode(json.encode(body))),
            status,
          ),
        );
      }

      http.Request lastRequest() =>
          verify(() => httpClient.send(captureAny())).captured.last
              as http.Request;

      final failsWithServerMessage = throwsA(
        isA<CodePushException>().having(
          (e) => e.message,
          'message',
          errorResponse.message,
        ),
      );

      group('getOrganizationUsers', () {
        test('returns the members', () async {
          respond(
            const GetOrganizationUsersResponse(users: [member]).toJson(),
            HttpStatus.ok,
          );
          await expectLater(
            codePushClient.getOrganizationUsers(organizationId: organizationId),
            completion(equals([member])),
          );
          final request = lastRequest();
          expect(request.method, 'GET');
          expect(request.url, v1('organizations/42/users'));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.getOrganizationUsers(organizationId: organizationId),
            failsWithServerMessage,
          );
        });
      });

      group('getOrganizationInvitations', () {
        test('follows every page', () async {
          final pages = [
            GetInvitationsResponse(invitations: [invite], nextCursor: 'c2'),
            GetInvitationsResponse(invitations: [invite]),
          ];
          var call = 0;
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(pages[call++].toJson()))),
              HttpStatus.ok,
            ),
          );
          await expectLater(
            codePushClient.getOrganizationInvitations(
              organizationId: organizationId,
            ),
            completion(equals([invite, invite])),
          );
          final urls = verify(
            () => httpClient.send(captureAny()),
          ).captured.map((r) => (r as http.Request).url).toList();
          expect(urls[0].path, endsWith('organizations/42/invitations'));
          expect(urls[0].queryParameters, {'per_page': '100'});
          expect(urls[1].queryParameters, {'per_page': '100', 'cursor': 'c2'});
        });

        test('stops on an empty page that carries a cursor', () async {
          respond(
            const GetInvitationsResponse(
              invitations: [],
              nextCursor: 'again',
            ).toJson(),
            HttpStatus.ok,
          );
          await expectLater(
            codePushClient.getOrganizationInvitations(
              organizationId: organizationId,
            ),
            completion(isEmpty),
          );
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.getOrganizationInvitations(
              organizationId: organizationId,
            ),
            failsWithServerMessage,
          );
        });
      });

      group('createOrganizationInvitation', () {
        test('sends the email and role, and returns the outcome', () async {
          respond(
            const AddedMemberResponse(
              email: 'bob@acme.com',
              role: Role.admin,
            ).toJson(),
            HttpStatus.created,
          );
          await expectLater(
            codePushClient.createOrganizationInvitation(
              organizationId: organizationId,
              email: 'bob@acme.com',
              role: Role.admin,
            ),
            completion(isA<AddedMemberResponse>()),
          );
          final request = lastRequest();
          expect(request.method, 'POST');
          expect(request.url, v1('organizations/42/invitations'));
          expect(json.decode(request.body), {
            'email': 'bob@acme.com',
            'role': 'admin',
          });
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.badRequest);
          expect(
            codePushClient.createOrganizationInvitation(
              organizationId: organizationId,
              email: 'bob@acme.com',
              role: Role.admin,
            ),
            failsWithServerMessage,
          );
        });
      });

      group('revokeOrganizationInvitation', () {
        test('deletes the invitation', () async {
          respond(null, HttpStatus.noContent);
          await codePushClient.revokeOrganizationInvitation(
            organizationId: organizationId,
            invitationId: 'inv-1',
          );
          final request = lastRequest();
          expect(request.method, 'DELETE');
          expect(request.url, v1('organizations/42/invitations/inv-1'));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.notFound);
          expect(
            codePushClient.revokeOrganizationInvitation(
              organizationId: organizationId,
              invitationId: 'inv-1',
            ),
            failsWithServerMessage,
          );
        });
      });

      group('updateOrganizationUser', () {
        test('sends the role', () async {
          respond(null, HttpStatus.noContent);
          await codePushClient.updateOrganizationUser(
            organizationId: organizationId,
            userId: 7,
            role: Role.appManager,
          );
          final request = lastRequest();
          expect(request.method, 'PATCH');
          expect(request.url, v1('organizations/42/users/7'));
          expect(json.decode(request.body), {'role': 'appManager'});
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.updateOrganizationUser(
              organizationId: organizationId,
              userId: 7,
              role: Role.admin,
            ),
            failsWithServerMessage,
          );
        });
      });

      group('removeOrganizationUser', () {
        test('deletes the member', () async {
          respond(null, HttpStatus.noContent);
          await codePushClient.removeOrganizationUser(
            organizationId: organizationId,
            userId: 7,
          );
          final request = lastRequest();
          expect(request.method, 'DELETE');
          expect(request.url, v1('organizations/42/users/7'));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.removeOrganizationUser(
              organizationId: organizationId,
              userId: 7,
            ),
            failsWithServerMessage,
          );
        });
      });
    });

    group('getOrganizationAuditLogs', () {
      const page = GetOrganizationAuditLogsResponse(
        data: [],
        nextCursor: 'next',
      );

      setUp(() {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(page.toJson()))),
            HttpStatus.ok,
          ),
        );
      });

      test('sends only the filters given', () async {
        await codePushClient.getOrganizationAuditLogs(organizationId: 42);
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('organizations/42/audit-logs')));
        expect(request.hasHeaders(expectedHeaders), isTrue);
      });

      test('sends every filter as a query parameter', () async {
        await codePushClient.getOrganizationAuditLogs(
          organizationId: 42,
          perPage: 100,
          cursor: 'abc',
          order: AuditLogOrder.asc,
          startDate: DateTime.utc(2026, 10),
          endDate: DateTime.utc(2026, 10, 2),
          appId: 'app',
          actorId: 12,
          operation: 'organization.rename',
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.url.queryParameters, {
          'per_page': '100',
          'cursor': 'abc',
          'order': 'asc',
          'startDate': '2026-10-01T00:00:00.000Z',
          'endDate': '2026-10-02T00:00:00.000Z',
          'appId': 'app',
          'actorId': '12',
          'operation': 'organization.rename',
        });
      });

      test('returns the page', () async {
        await expectLater(
          codePushClient.getOrganizationAuditLogs(organizationId: 42),
          completion(equals(page)),
        );
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );
        expect(
          codePushClient.getOrganizationAuditLogs(organizationId: 42),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('getOrganizationUsage', () {
      const usage = GetUsageResponse(
        apps: [AppUsage(id: 'app', name: 'Acme', patchInstallCount: 5)],
        position: AccountPosition(
          includedInstalls: 100,
          installs: 5,
          includedInstallsUsed: 5,
          includedExhausted: false,
          overageInstalls: 0,
          installCeiling: 100,
          remainingInstalls: 95,
          atCeiling: false,
          nearingLimit: false,
          consumingOverage: false,
          accruedOverageAmount: null,
        ),
        reportedOverage: null,
      );

      test('makes the correct request and returns the usage', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(usage.toJson()))),
            HttpStatus.ok,
          ),
        );
        await expectLater(
          codePushClient.getOrganizationUsage(organizationId: 42),
          completion(equals(usage)),
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('organizations/42/usage')));
      });

      test('throws an exception if the http request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );
        expect(
          codePushClient.getOrganizationUsage(organizationId: 42),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('service accounts', () {
      const organizationId = 42;
      const serviceAccountId = 383;
      final account = ServiceAccount(
        id: serviceAccountId,
        organizationId: organizationId,
        name: 'release-bot',
        label: 'release-bot[bot]',
        role: ServiceAccountRole.developer,
        createdAt: DateTime.utc(2026, 10),
        createdByUserId: 1,
        createdByEmail: 'admin@acme.com',
        lastAuthAt: null,
      );
      final key = ServiceAccountKey(
        id: 12,
        name: 'ci',
        createdAt: DateTime.utc(2026, 10),
        lastUsedAt: null,
        expiresAt: DateTime.utc(2027, 10),
        scopes: const [],
      );
      const accountPath =
          'organizations/$organizationId/service-accounts/$serviceAccountId';
      const ruleRequest = CreateServiceAccountTrustRuleRequest(
        provider: TrustRuleProvider.github,
        repositoryOwner: 'acme',
        repositoryName: 'app',
        workflowPath: '.github/workflows/release.yml',
        refPattern: 'refs/heads/main',
      );
      final rule = ServiceAccountTrustRule(
        id: 7,
        provider: TrustRuleProvider.github,
        createdAt: DateTime.utc(2026, 10),
        createdByUserId: null,
        lastUsedAt: null,
        github: const GithubTrustRule(
          repositoryOwner: 'acme',
          repositoryOwnerId: 1,
          repositoryName: 'app',
          workflowPath: '.github/workflows/release.yml',
          environment: null,
          refPattern: 'refs/heads/main',
        ),
      );

      void respondWith(Object? body, int status) {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            body == null
                ? const Stream.empty()
                : Stream.value(utf8.encode(json.encode(body))),
            status,
          ),
        );
      }

      Future<http.Request> sentRequest(Future<Object?> Function() call) async {
        await call();
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.hasHeaders(expectedHeaders), isTrue);
        return request;
      }

      final failingCalls = <String, Future<Object?> Function()>{
        'getServiceAccounts': () => codePushClient.getServiceAccounts(
          organizationId: organizationId,
        ),
        'createServiceAccount': () => codePushClient.createServiceAccount(
          organizationId: organizationId,
          name: 'release-bot',
        ),
        'updateServiceAccount': () => codePushClient.updateServiceAccount(
          organizationId: organizationId,
          serviceAccountId: serviceAccountId,
          role: ServiceAccountRole.viewer,
        ),
        'deleteServiceAccount': () => codePushClient.deleteServiceAccount(
          organizationId: organizationId,
          serviceAccountId: serviceAccountId,
        ),
        'getServiceAccountKeys': () => codePushClient.getServiceAccountKeys(
          organizationId: organizationId,
          serviceAccountId: serviceAccountId,
        ),
        'revokeServiceAccountKey': () => codePushClient.revokeServiceAccountKey(
          organizationId: organizationId,
          serviceAccountId: serviceAccountId,
          keyId: 12,
        ),
        'getServiceAccountTrustRules': () =>
            codePushClient.getServiceAccountTrustRules(
              organizationId: organizationId,
              serviceAccountId: serviceAccountId,
            ),
        'createServiceAccountTrustRule': () =>
            codePushClient.createServiceAccountTrustRule(
              organizationId: organizationId,
              serviceAccountId: serviceAccountId,
              rule: ruleRequest,
            ),
        'deleteServiceAccountTrustRule': () =>
            codePushClient.deleteServiceAccountTrustRule(
              organizationId: organizationId,
              serviceAccountId: serviceAccountId,
              ruleId: 7,
            ),
      };
      for (final MapEntry(key: name, value: call) in failingCalls.entries) {
        test('$name throws the server error when the request fails', () {
          respondWith(errorResponse.toJson(), HttpStatus.failedDependency);
          expect(
            call(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                errorResponse.message,
              ),
            ),
          );
        });
      }

      test('getServiceAccounts lists the accounts', () async {
        respondWith(
          GetServiceAccountsResponse(serviceAccounts: [account]).toJson(),
          HttpStatus.ok,
        );
        late List<ServiceAccount> accounts;
        final request = await sentRequest(
          () async => accounts = await codePushClient.getServiceAccounts(
            organizationId: organizationId,
          ),
        );
        expect(request.method, 'GET');
        expect(
          request.url,
          v1('organizations/$organizationId/service-accounts'),
        );
        expect(accounts, [account]);
      });

      test('createServiceAccount sends the name and role', () async {
        respondWith(account.toJson(), HttpStatus.created);
        late ServiceAccount created;
        final request = await sentRequest(
          () async => created = await codePushClient.createServiceAccount(
            organizationId: organizationId,
            name: 'release-bot',
            role: ServiceAccountRole.appManager,
          ),
        );
        expect(request.method, 'POST');
        expect(
          request.url,
          v1('organizations/$organizationId/service-accounts'),
        );
        expect(json.decode(request.body), {
          'name': 'release-bot',
          'role': 'appManager',
        });
        expect(created, account);
      });

      test('updateServiceAccount sends the role', () async {
        respondWith(account.toJson(), HttpStatus.ok);
        final request = await sentRequest(
          () => codePushClient.updateServiceAccount(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
            role: ServiceAccountRole.viewer,
          ),
        );
        expect(request.method, 'PATCH');
        expect(request.url, v1(accountPath));
        expect(json.decode(request.body), {'role': 'viewer'});
      });

      test('deleteServiceAccount deletes the account', () async {
        respondWith(null, HttpStatus.noContent);
        final request = await sentRequest(
          () => codePushClient.deleteServiceAccount(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
          ),
        );
        expect(request.method, 'DELETE');
        expect(request.url, v1(accountPath));
      });

      test('getServiceAccountKeys lists the keys', () async {
        respondWith(
          GetServiceAccountKeysResponse(keys: [key]).toJson(),
          HttpStatus.ok,
        );
        late List<ServiceAccountKey> keys;
        final request = await sentRequest(
          () async => keys = await codePushClient.getServiceAccountKeys(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
          ),
        );
        expect(request.method, 'GET');
        expect(request.url, v1('$accountPath/keys'));
        expect(keys, [key]);
      });

      test('getServiceAccountTrustRules lists the rules', () async {
        respondWith(
          GetServiceAccountTrustRulesResponse(trustRules: [rule]).toJson(),
          HttpStatus.ok,
        );
        late List<ServiceAccountTrustRule> rules;
        final request = await sentRequest(
          () async => rules = await codePushClient.getServiceAccountTrustRules(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
          ),
        );
        expect(request.method, 'GET');
        expect(request.url, v1('$accountPath/trust-rules'));
        expect(rules, [rule]);
      });

      test('createServiceAccountTrustRule sends a flat body', () async {
        respondWith(rule.toJson(), HttpStatus.created);
        late ServiceAccountTrustRule created;
        final request = await sentRequest(
          () async =>
              created = await codePushClient.createServiceAccountTrustRule(
                organizationId: organizationId,
                serviceAccountId: serviceAccountId,
                rule: ruleRequest,
              ),
        );
        expect(request.method, 'POST');
        expect(request.url, v1('$accountPath/trust-rules'));
        expect(json.decode(request.body), {
          'provider': 'github',
          'repository_owner': 'acme',
          'repository_name': 'app',
          'workflow_path': '.github/workflows/release.yml',
          'environment': null,
          'ref_pattern': 'refs/heads/main',
        });
        expect(created, rule);
      });

      test('deleteServiceAccountTrustRule deletes the rule', () async {
        respondWith(null, HttpStatus.noContent);
        final request = await sentRequest(
          () => codePushClient.deleteServiceAccountTrustRule(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
            ruleId: 7,
          ),
        );
        expect(request.method, 'DELETE');
        expect(request.url, v1('$accountPath/trust-rules/7'));
      });

      test('revokeServiceAccountKey deletes the key', () async {
        respondWith(null, HttpStatus.noContent);
        final request = await sentRequest(
          () => codePushClient.revokeServiceAccountKey(
            organizationId: organizationId,
            serviceAccountId: serviceAccountId,
            keyId: 12,
          ),
        );
        expect(request.method, 'DELETE');
        expect(request.url, v1('$accountPath/keys/12'));
      });
    });

    group('getOrganizationApps', () {
      const organizationId = 42;

      group('when response is not success', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getOrganizationApps(
              organizationId: organizationId,
            ),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when response is successful', () {
        final app = AppMetadata(
          appId: 'app-id',
          displayName: 'My App',
          createdAt: DateTime.utc(2023),
          updatedAt: DateTime.utc(2023),
        );

        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  json.encode(GetOrganizationAppsResponse(apps: [app])),
                ),
              ),
              HttpStatus.ok,
            ),
          );
        });

        test('requests the organization apps and returns them', () async {
          final apps = await codePushClient.getOrganizationApps(
            organizationId: organizationId,
          );
          expect(apps, equals([app]));
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(
            request.url,
            equals(v1('organizations/$organizationId/apps')),
          );
        });
      });
    });

    group('enterprises', () {
      const enterpriseId = 7;

      void respond(Object? body, int status) {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            body == null
                ? const Stream.empty()
                : Stream.value(utf8.encode(json.encode(body))),
            status,
          ),
        );
      }

      void respondPages(List<Map<String, dynamic>> pages) {
        var call = 0;
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(pages[call++]))),
            HttpStatus.ok,
          ),
        );
      }

      List<http.Request> requests() => verify(
        () => httpClient.send(captureAny()),
      ).captured.cast<http.Request>();

      final failsWithServerMessage = throwsA(
        isA<CodePushException>().having(
          (e) => e.message,
          'message',
          errorResponse.message,
        ),
      );

      const membership = {'id': 7, 'name': 'Acme', 'role': 'admin'};
      const team = {
        'id': 42,
        'name': 'Mobile',
        'member_count': 3,
        'app_count': 1,
        'default_role': null,
        'apps': [
          {'id': 'app-1', 'display_name': 'Acme App'},
        ],
      };
      const member = {
        'user_id': 9,
        'email': 'bob@acme.com',
        'display_name': 'Bob',
        'kind': 'user',
        'role': 'member',
        'teams': [
          {'team_id': 42, 'role': 'developer'},
        ],
        'app_grants': <Object>[],
        'sign_in_method': null,
        'signed_in_at': null,
        'last_active_at': null,
        'removed_at': null,
        'removed_by_email': null,
      };

      group('getEnterprises', () {
        test('follows every page', () async {
          respondPages([
            {
              'enterprises': [membership],
              'total_count': 2,
              'next_cursor': 'c2',
            },
            {
              'enterprises': [membership],
              'total_count': 2,
            },
          ]);
          final enterprises = await codePushClient.getEnterprises();
          expect(enterprises.map((e) => e.role), [
            EnterpriseRole.admin,
            EnterpriseRole.admin,
          ]);
          final urls = requests().map((r) => r.url).toList();
          expect(urls[0].path, endsWith('/api/v1/enterprises'));
          expect(urls[0].queryParameters, {'per_page': '100'});
          expect(urls[1].queryParameters, {'per_page': '100', 'cursor': 'c2'});
        });

        test('stops on an empty page that carries a cursor', () async {
          respond({
            'enterprises': <Object>[],
            'total_count': 0,
            'next_cursor': 'again',
          }, HttpStatus.ok);
          await expectLater(
            codePushClient.getEnterprises(),
            completion(isEmpty),
          );
          expect(requests(), hasLength(1));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(codePushClient.getEnterprises(), failsWithServerMessage);
        });
      });

      group('getEnterprise', () {
        test('returns the enterprise', () async {
          respond({
            'id': 7,
            'name': 'Acme',
            'domains': ['acme.com'],
          }, HttpStatus.ok);
          final enterprise = await codePushClient.getEnterprise(
            enterpriseId: enterpriseId,
          );
          expect(enterprise.domains, ['acme.com']);
          expect(requests().single.url, v1('enterprises/7'));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.notFound);
          expect(
            codePushClient.getEnterprise(enterpriseId: enterpriseId),
            failsWithServerMessage,
          );
        });
      });

      test('getEnterpriseOrganizations returns every organization', () async {
        respond({
          'organizations': [team],
          'total_count': 1,
        }, HttpStatus.ok);
        final organizations = await codePushClient.getEnterpriseOrganizations(
          enterpriseId: enterpriseId,
        );
        expect(organizations.single.memberCount, 3);
        expect(
          requests().single.url.path,
          endsWith('enterprises/7/organizations'),
        );
      });

      test('getEnterpriseApps returns every app', () async {
        respond({
          'apps': [
            {
              'organization_id': 42,
              'organization_name': 'Mobile',
              'app_id': 'app-1',
              'app_display_name': 'Acme App',
            },
          ],
          'total_count': 1,
        }, HttpStatus.ok);
        final apps = await codePushClient.getEnterpriseApps(
          enterpriseId: enterpriseId,
        );
        expect(apps.single.appId, 'app-1');
        expect(requests().single.url.path, endsWith('enterprises/7/apps'));
      });

      test('getEnterpriseMembers returns the directory', () async {
        respond({
          'members': [member],
          'teams': [team],
          'apps': <Object>[],
          'member_count': 1,
          'removed_count': 0,
          'total_count': 1,
        }, HttpStatus.ok);
        final members = await codePushClient.getEnterpriseMembers(
          enterpriseId: enterpriseId,
        );
        expect(members.single.email, 'bob@acme.com');
        expect(requests().single.url.path, endsWith('enterprises/7/members'));
      });

      test('getEnterpriseGuests returns the guests', () async {
        respond({
          'guests': [
            {
              'user_id': 10,
              'email': 'eve@contractor.com',
              'display_name': null,
              'kind': 'user',
              'outside_guest_policy': true,
              'teams': <Object>[],
              'app_grants': <Object>[],
              'sign_in_method': null,
              'signed_in_at': null,
              'last_active_at': null,
            },
          ],
          'teams': <Object>[],
          'apps': <Object>[],
          'outside_guest_policy_count': 1,
          'total_count': 1,
        }, HttpStatus.ok);
        final guests = await codePushClient.getEnterpriseGuests(
          enterpriseId: enterpriseId,
        );
        expect(guests.single.outsideGuestPolicy, isTrue);
        expect(requests().single.url.path, endsWith('enterprises/7/guests'));
      });

      group('setEnterpriseMemberRole', () {
        test('patches the role', () async {
          respond({'user_id': 9, 'role': 'admin'}, HttpStatus.ok);
          await codePushClient.setEnterpriseMemberRole(
            enterpriseId: enterpriseId,
            userId: 9,
            role: EnterpriseRole.admin,
          );
          final request = requests().single;
          expect(request.method, 'PATCH');
          expect(request.url, v1('enterprises/7/members/9'));
          expect(json.decode(request.body), {'role': 'admin'});
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.setEnterpriseMemberRole(
              enterpriseId: enterpriseId,
              userId: 9,
              role: EnterpriseRole.admin,
            ),
            failsWithServerMessage,
          );
        });
      });

      test('getEnterpriseServiceAccounts returns every account', () async {
        respond({
          'service_accounts': [
            {
              'user_id': 11,
              'name': 'ci',
              // An account the enterprise owns directly has no team.
              'team_id': null,
              'role': 'developer',
              'created_at': '2026-10-01T00:00:00.000Z',
              'last_auth_at': null,
              'created_by_email': null,
            },
          ],
          'teams': [team],
          'apps': <Object>[],
          'total_count': 1,
        }, HttpStatus.ok);
        final accounts = await codePushClient.getEnterpriseServiceAccounts(
          enterpriseId: enterpriseId,
        );
        expect(accounts.single.userId, 11);
        expect(
          requests().single.url.path,
          endsWith('enterprises/7/service-accounts'),
        );
      });

      group('getEnterpriseAuditLogs', () {
        test('sends the filters', () async {
          respond({'data': <Object>[]}, HttpStatus.ok);
          await codePushClient.getEnterpriseAuditLogs(
            enterpriseId: enterpriseId,
            perPage: 50,
            cursor: 'c2',
            order: AuditLogOrder.asc,
            startDate: DateTime.utc(2026, 10),
            appId: 'app-1',
            actorId: 9,
            operation: 'app.create',
          );
          final url = requests().single.url;
          expect(url.path, endsWith('enterprises/7/audit-logs'));
          expect(url.queryParameters, {
            'per_page': '50',
            'cursor': 'c2',
            'order': 'asc',
            'startDate': '2026-10-01T00:00:00.000Z',
            'appId': 'app-1',
            'actorId': '9',
            'operation': 'app.create',
          });
        });

        test('sends no query without filters', () async {
          respond({'data': <Object>[]}, HttpStatus.ok);
          await codePushClient.getEnterpriseAuditLogs(
            enterpriseId: enterpriseId,
          );
          expect(requests().single.url, v1('enterprises/7/audit-logs'));
        });

        // An event above any organization, such as the enterprise's own
        // creation, belongs to the enterprise alone and has no tenant_uid.
        test('reads an entry with no organization', () async {
          respond({
            'data': [
              {
                'class_uid': 6003,
                'category_uid': 6,
                'activity_id': 1,
                'type_uid': 600301,
                'time': 1792500000000,
                'severity_id': 1,
                'status_id': 1,
                'metadata': {
                  'version': '1.9.0',
                  'product': {'name': 'Shorebird', 'vendor_name': 'Shorebird'},
                  'uid': '501',
                  'log_name': 'audit',
                },
                'api': {'operation': 'enterprise.create'},
                'actor': {
                  'user': {
                    'uid': '9',
                    'email_addr': 'alice@acme.com',
                    'type_id': 1,
                    'type': 'User',
                  },
                },
                'src_endpoint': {'name': 'unknown'},
                'resources': [
                  {'type': 'enterprise', 'uid': '7'},
                ],
                'unmapped': {'enterprise_id': '7'},
              },
            ],
          }, HttpStatus.ok);
          final page = await codePushClient.getEnterpriseAuditLogs(
            enterpriseId: enterpriseId,
          );
          final entry = page.data.single;
          expect(entry.metadata.tenantUid, isNull);
          expect(entry.api.operation, 'enterprise.create');
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.badRequest);
          expect(
            codePushClient.getEnterpriseAuditLogs(enterpriseId: enterpriseId),
            failsWithServerMessage,
          );
        });
      });

      group('getEnterpriseBilling', () {
        test('returns the billing', () async {
          respond({
            'has_billing_account': false,
            'plan': null,
            'position': null,
          }, HttpStatus.ok);
          final billing = await codePushClient.getEnterpriseBilling(
            enterpriseId: enterpriseId,
          );
          expect(billing.hasBillingAccount, isFalse);
          expect(requests().single.url, v1('enterprises/7/billing'));
        });

        test('throws on failure', () {
          respond(errorResponse.toJson(), HttpStatus.forbidden);
          expect(
            codePushClient.getEnterpriseBilling(enterpriseId: enterpriseId),
            failsWithServerMessage,
          );
        });
      });

      test(
        'getEnterpriseBillingOrganizations returns each organization',
        () async {
          respond({
            'organizations': [
              {
                'id': 42,
                'name': 'Mobile',
                'app_count': 1,
                'patch_installs': 120,
              },
            ],
            'total_count': 1,
          }, HttpStatus.ok);
          final organizations = await codePushClient
              .getEnterpriseBillingOrganizations(enterpriseId: enterpriseId);
          expect(organizations.single.patchInstalls, 120);
          expect(
            requests().single.url.path,
            endsWith('enterprises/7/billing/organizations'),
          );
        },
      );
    });

    group('getReceivedInvitations', () {
      ReceivedInvitation invitation(String id) => ReceivedInvitation(
        id: id,
        organizationId: 1,
        targetName: 'Acme',
        inviterEmail: 'admin@shorebird.dev',
        role: Role.developer,
        createdAt: DateTime.utc(2026, 4, 20),
        expiresAt: DateTime.utc(2026, 5, 4),
      );

      http.StreamedResponse page(
        List<ReceivedInvitation> invitations, {
        String? nextCursor,
      }) => http.StreamedResponse(
        Stream.value(
          utf8.encode(
            json.encode(
              GetReceivedInvitationsResponse(
                invitations: invitations,
                nextCursor: nextCursor,
              ).toJson(),
            ),
          ),
        ),
        HttpStatus.ok,
      );

      test('throws when the response is not success', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );

        expect(
          codePushClient.getReceivedInvitations,
          throwsA(isA<CodePushException>()),
        );
      });

      test('stops at an empty page even if it carries a cursor', () async {
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => page([], nextCursor: 'again'));

        final invitations = await codePushClient.getReceivedInvitations();

        expect(invitations, isEmpty);
        verify(() => httpClient.send(any())).called(1);
      });

      test('follows next_cursor through every page', () async {
        final responses = [
          page([invitation('a')], nextCursor: 'next'),
          page([invitation('b')]),
        ];
        when(
          () => httpClient.send(any()),
        ).thenAnswer((_) async => responses.removeAt(0));

        final invitations = await codePushClient.getReceivedInvitations();

        expect(invitations.map((i) => i.id), equals(['a', 'b']));
        final requests = verify(
          () => httpClient.send(captureAny()),
        ).captured.cast<http.BaseRequest>();
        expect(requests.map((r) => r.method), everyElement(equals('GET')));
        expect(
          requests.map((r) => r.url),
          equals([
            v1('invitations').replace(queryParameters: {'per_page': '100'}),
            v1('invitations').replace(
              queryParameters: {'per_page': '100', 'cursor': 'next'},
            ),
          ]),
        );
      });
    });

    for (final (name, call) in [
      (
        'acceptInvitation',
        (CodePushClient client) => client.acceptInvitation(invitationId: 'id'),
      ),
      (
        'declineInvitation',
        (CodePushClient client) => client.declineInvitation(invitationId: 'id'),
      ),
    ]) {
      group(name, () {
        final action = name.replaceAll('Invitation', '');

        test('posts to the invitation', () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.noContent,
            ),
          );

          await call(codePushClient);

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('POST'));
          expect(request.url, equals(v1('invitations/id/$action')));
        });

        test('throws the API error when the response is not success', () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  json.encode(
                    const ErrorResponse(
                      code: 'invitation_gone',
                      message: 'This invitation is no longer valid.',
                    ).toJson(),
                  ),
                ),
              ),
              HttpStatus.gone,
            ),
          );

          expect(
            () => call(codePushClient),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.code,
                'code',
                'invitation_gone',
              ),
            ),
          );
        });
      });
    }

    group('getPlan', () {
      test('throws when the request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            const Stream.empty(),
            HttpStatus.failedDependency,
          ),
        );
        expect(codePushClient.getPlan(), throwsA(isA<CodePushException>()));
      });

      test('returns the plan', () async {
        final plan = Plan(
          name: 'Pro',
          currency: 'usd',
          basePrice: 2000,
          baseInstallCount: 50000,
          patchInstallCredit: 0,
          patchOverageLimit: null,
          pricePerOverageInstall: null,
          currentPeriodStart: DateTime.utc(2026, 12),
          currentPeriodEnd: DateTime.utc(2027),
          cancelAtPeriodEnd: false,
          isTiered: false,
          isTrial: false,
          baseStanding: 'paid',
          overageStanding: 'paid',
          overageState: 'capped',
          overageBlockedBy: null,
          overagePeriodStart: null,
          overagePeriodEnd: null,
          features: const [],
          level: 'pro',
          minimumReleasesKept: null,
          maxTeamSize: null,
          availableRoles: const [Role.owner],
          billingInterval: 'month',
          billingIntervalCount: 1,
          subscriberSince: null,
          appOverageCentsPerApp: 2000,
          patchOverageEnabled: true,
          appOverageEnabled: false,
          overageSpendCapCents: 50000,
        );
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(plan.toJson()))),
            HttpStatus.ok,
          ),
        );
        expect(await codePushClient.getPlan(), equals(plan));
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.BaseRequest;
        expect(request.method, equals('GET'));
        expect(request.url, equals(v1('plan')));
      });
    });

    test('getPlan parses an explicit null spend cap', () async {
      final body = _planJson()..['overage_spend_cap_cents'] = null;
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.value(utf8.encode(json.encode(body))),
          HttpStatus.ok,
        ),
      );
      expect((await codePushClient.getPlan()).overageSpendCapCents, isNull);
    });

    group('updateOverageSettings', () {
      setUp(() {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async =>
              http.StreamedResponse(const Stream.empty(), HttpStatus.noContent),
        );
      });

      test('sends only the settings given', () async {
        await codePushClient.updateOverageSettings(
          patchOverageEnabled: true,
          overageSpendCapCents: 50000,
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('PATCH'));
        expect(request.url, equals(v1('users/me')));
        expect(json.decode(request.body), {
          'patch_overage_enabled': true,
          'overage_spend_cap_cents': 50000,
        });
      });

      test('removes the spend cap', () async {
        await codePushClient.updateOverageSettings(
          appOverageEnabled: false,
          removeOverageSpendCap: true,
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(json.decode(request.body), {
          'app_overage_enabled': false,
          'remove_overage_spend_cap': true,
        });
      });

      test('throws when the request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.forbidden,
          ),
        );
        expect(
          codePushClient.updateOverageSettings(patchOverageEnabled: true),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('createBillingPortalSession', () {
      final returnUrl = Uri.parse('https://console.shorebird.dev/account/plan');

      setUp(() {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(
              utf8.encode(
                json.encode({'url': 'https://billing.stripe.com/p/session/x'}),
              ),
            ),
            HttpStatus.ok,
          ),
        );
      });

      test('returns the session URL', () async {
        final url = await codePushClient.createBillingPortalSession(
          returnUrl: returnUrl,
        );
        expect(url, Uri.parse('https://billing.stripe.com/p/session/x'));
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(request.method, equals('POST'));
        expect(request.url, equals(v1('users/me/billing/portal')));
        expect(json.decode(request.body), {'return_url': '$returnUrl'});
      });

      test('asks for the payment method form', () async {
        await codePushClient.createBillingPortalSession(
          returnUrl: returnUrl,
          paymentMethodUpdate: true,
        );
        final request =
            verify(() => httpClient.send(captureAny())).captured.single
                as http.Request;
        expect(json.decode(request.body), {
          'return_url': '$returnUrl',
          'flow': 'payment_method_update',
        });
      });

      test('throws when the request fails', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(errorResponse.toJson()))),
            HttpStatus.conflict,
          ),
        );
        expect(
          codePushClient.createBillingPortalSession(returnUrl: returnUrl),
          throwsA(isA<CodePushException>()),
        );
      });
    });

    group('getPlanLevel', () {
      group('when request fails', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getPlanLevel(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when request succeeds', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode('{"level": "enterprise"}')),
              HttpStatus.ok,
            ),
          );
        });

        test('returns the level', () async {
          expect(await codePushClient.getPlanLevel(), equals('enterprise'));
        });
      });

      group('when the response has no level', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode('{}')),
              HttpStatus.ok,
            ),
          );
        });

        test('returns null', () async {
          expect(await codePushClient.getPlanLevel(), isNull);
        });
      });
    });

    group('getGCPUploadSpeedTestUrl', () {
      group('when request fails', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getGCPUploadSpeedTestUrl(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when request succeeds', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(
                utf8.encode('{"upload_url": "https://example.com"}'),
              ),
              HttpStatus.ok,
            ),
          );
        });

        test('returns upload_url as parsed Uri', () async {
          final url = await codePushClient.getGCPUploadSpeedTestUrl();
          expect(url, equals(Uri.parse('https://example.com')));
        });
      });
    });

    group('getGCPDownloadSpeedTestUrl', () {
      group('when request fails', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.failedDependency,
            ),
          );
        });

        test('throws exception', () async {
          expect(
            () async => codePushClient.getGCPDownloadSpeedTestUrl(),
            throwsA(
              isA<CodePushException>().having(
                (e) => e.message,
                'message',
                CodePushClient.unknownErrorMessageFor(
                  HttpStatus.failedDependency,
                ),
              ),
            ),
          );
        });
      });

      group('when request succeeds', () {
        setUp(() {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(
                utf8.encode('{"download_url": "https://example.com"}'),
              ),
              HttpStatus.ok,
            ),
          );
        });

        test('returns download_url as parsed Uri', () async {
          final url = await codePushClient.getGCPDownloadSpeedTestUrl();
          expect(url, equals(Uri.parse('https://example.com')));
        });
      });
    });

    group('metrics', () {
      const releaseId = 42;
      final asOf = DateTime.utc(2026, 10, 15);
      final range = MetricsRange(
        start: DateTime.utc(2026, 9, 17),
        end: DateTime.utc(2026, 10, 15),
      );
      final patchMetricResponse = GetPatchMetricResponse(
        asOf: asOf,
        granularity: null,
        current: PatchMetricCurrentWindow(count: 10, range: range),
      );
      final uniqueUsersResponse = GetUniqueUsersResponse(
        asOf: asOf,
        granularity: null,
        current: UniqueUsersCurrentWindow(uniqueUsers: 5, range: range),
        previous: null,
      );
      final versionDistributionResponse = GetVersionDistributionResponse(
        entries: const [
          VersionDistributionEntry(
            releaseVersion: '1.0.0+1',
            deviceCount: 3,
            percentage: 1,
          ),
        ],
        totalDevices: 3,
        activeWindowDays: 28,
        asOf: asOf,
      );
      final newDevicesResponse = GetNewDevicesResponse(
        current: 7,
        previous: 4,
        windowDays: 28,
        asOf: asOf,
      );
      final patchAdoptionResponse = GetPatchAdoptionResponse(
        releaseVersion: '1.0.0+1',
        isLatest: true,
        granularity: null,
        range: range,
        asOf: asOf,
        patches: const [
          PatchAdoptionEntry(
            patchNumber: 1,
            targetPlatforms: [ReleasePlatform.android],
            isRolledBack: false,
            series: [
              PatchAdoptionPoint(
                period: null,
                devices: 1,
                target: 2,
                adoptionPct: .5,
              ),
            ],
          ),
        ],
      );
      final activeHoursResponse = GetActiveHoursResponse(
        hourly: const [ActiveHourEntry(hourUtc: 0, averageActiveDevices: 1.5)],
        recommendedWindowStartUtc: 3,
        recommendedWindowLengthHours: 2,
        busiestHourUtc: 14,
        lookbackDays: 28,
        asOf: asOf,
      );
      final activityHeatmapResponse = GetActivityHeatmapResponse(
        cells: const [
          ActivityHeatmapCell(
            dayOfWeekUtc: 1,
            hourUtc: 0,
            averageActiveDevices: 2,
          ),
        ],
        busiestDayOfWeekUtc: 1,
        busiestHourUtc: 0,
        lookbackDays: 28,
        asOf: asOf,
      );

      // Each case: the request with no optional arguments, the path it
      // should hit, a response body, and how to read it back as JSON.
      final cases =
          <
            ({
              String name,
              Future<Object> Function() call,
              String path,
              Map<String, dynamic> body,
            })
          >[
            (
              name: 'getAppPatchInstalls',
              call: () => codePushClient.getAppPatchInstalls(appId: appId),
              path: 'apps/$appId/metrics/patch-installs',
              body: patchMetricResponse.toJson(),
            ),
            (
              name: 'getReleasePatchInstalls',
              call: () => codePushClient.getReleasePatchInstalls(
                appId: appId,
                releaseId: releaseId,
              ),
              path: 'apps/$appId/releases/$releaseId/metrics/patch-installs',
              body: patchMetricResponse.toJson(),
            ),
            (
              name: 'getAppPatchDownloads',
              call: () => codePushClient.getAppPatchDownloads(appId: appId),
              path: 'apps/$appId/metrics/patch-downloads',
              body: patchMetricResponse.toJson(),
            ),
            (
              name: 'getReleasePatchDownloads',
              call: () => codePushClient.getReleasePatchDownloads(
                appId: appId,
                releaseId: releaseId,
              ),
              path: 'apps/$appId/releases/$releaseId/metrics/patch-downloads',
              body: patchMetricResponse.toJson(),
            ),
            (
              name: 'getUniqueUsers',
              call: () => codePushClient.getUniqueUsers(appId: appId),
              path: 'apps/$appId/metrics/unique-users',
              body: uniqueUsersResponse.toJson(),
            ),
            (
              name: 'getVersionDistribution',
              call: () => codePushClient.getVersionDistribution(appId: appId),
              path: 'apps/$appId/metrics/version-distribution',
              body: versionDistributionResponse.toJson(),
            ),
            (
              name: 'getNewDevices',
              call: () => codePushClient.getNewDevices(appId: appId),
              path: 'apps/$appId/metrics/new-devices',
              body: newDevicesResponse.toJson(),
            ),
            (
              name: 'getPatchAdoption',
              call: () => codePushClient.getPatchAdoption(appId: appId),
              path: 'apps/$appId/metrics/patch-adoption',
              body: patchAdoptionResponse.toJson(),
            ),
            (
              name: 'getActiveHours',
              call: () => codePushClient.getActiveHours(appId: appId),
              path: 'apps/$appId/metrics/active-hours',
              body: activeHoursResponse.toJson(),
            ),
            (
              name: 'getActivityHeatmap',
              call: () => codePushClient.getActivityHeatmap(appId: appId),
              path: 'apps/$appId/metrics/activity-heatmap',
              body: activityHeatmapResponse.toJson(),
            ),
          ];

      for (final c in cases) {
        group(c.name, () {
          test('makes the correct request', () async {
            c.call().ignore();
            final request =
                verify(() => httpClient.send(captureAny())).captured.single
                    as http.BaseRequest;
            expect(request.method, equals('GET'));
            expect(request.url, equals(v1(c.path)));
            expect(request.hasHeaders(expectedHeaders), isTrue);
          });

          test('parses the response', () async {
            when(() => httpClient.send(any())).thenAnswer(
              (_) async => http.StreamedResponse(
                Stream.value(utf8.encode(json.encode(c.body))),
                HttpStatus.ok,
              ),
            );
            final result = await c.call();
            expect((result as dynamic).toJson(), equals(c.body));
          });

          test('throws with the server error code on failure', () async {
            when(() => httpClient.send(any())).thenAnswer(
              (_) async => http.StreamedResponse(
                Stream.value(
                  utf8.encode(
                    json.encode(
                      ErrorResponse(
                        code: 'shorebird_plan_insufficient_tier',
                        message: 'upgrade required',
                        documentationUrl: Uri.parse(
                          'https://docs.shorebird.dev/account/api/',
                        ),
                      ).toJson(),
                    ),
                  ),
                ),
                HttpStatus.forbidden,
              ),
            );
            await expectLater(
              c.call(),
              throwsA(
                isA<CodePushForbiddenException>()
                    .having((e) => e.message, 'message', 'upgrade required')
                    .having(
                      (e) => e.code,
                      'code',
                      'shorebird_plan_insufficient_tier',
                    )
                    .having(
                      (e) => e.documentationUrl,
                      'documentationUrl',
                      Uri.parse('https://docs.shorebird.dev/account/api/'),
                    ),
              ),
            );
          });
        });
      }

      group('query parameters', () {
        final start = DateTime.utc(2026, 9);
        final end = DateTime.utc(2026, 10);

        Future<Uri> capturedUrl(Future<Object> Function() call) async {
          call().ignore();
          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          return request.url;
        }

        test('patch metrics send start, end, granularity and group_by', () {
          final calls = <Future<Object> Function(), String>{
            () => codePushClient.getAppPatchInstalls(
              appId: appId,
              start: start,
              end: end,
              granularity: 'day',
              groupBy: 'release',
            ): 'release',
            () => codePushClient.getReleasePatchInstalls(
              appId: appId,
              releaseId: releaseId,
              start: start,
              end: end,
              granularity: 'day',
              groupBy: 'patch',
            ): 'patch',
            () => codePushClient.getAppPatchDownloads(
              appId: appId,
              start: start,
              end: end,
              granularity: 'day',
              groupBy: 'release',
            ): 'release',
            () => codePushClient.getReleasePatchDownloads(
              appId: appId,
              releaseId: releaseId,
              start: start,
              end: end,
              granularity: 'day',
              groupBy: 'patch',
            ): 'patch',
          };
          for (final MapEntry(key: call, value: groupBy) in calls.entries) {
            clearInteractions(httpClient);
            expect(
              capturedUrl(call),
              completion(
                isA<Uri>().having((u) => u.queryParameters, 'query', {
                  'start': '2026-09-01T00:00:00.000Z',
                  'end': '2026-10-01T00:00:00.000Z',
                  'granularity': 'day',
                  'group_by': groupBy,
                }),
              ),
            );
          }
        });

        test('getUniqueUsers sends start, end, granularity and group_by', () {
          expect(
            capturedUrl(
              () => codePushClient.getUniqueUsers(
                appId: appId,
                start: start,
                end: end,
                granularity: 'week',
                groupBy: 'platform',
              ),
            ),
            completion(
              isA<Uri>().having((u) => u.queryParameters, 'query', {
                'start': '2026-09-01T00:00:00.000Z',
                'end': '2026-10-01T00:00:00.000Z',
                'granularity': 'week',
                'group_by': 'platform',
              }),
            ),
          );
        });

        test('getPatchAdoption sends release_version and window', () {
          expect(
            capturedUrl(
              () => codePushClient.getPatchAdoption(
                appId: appId,
                releaseVersion: '1.0.0+1',
                start: start,
                end: end,
                granularity: 'hour',
              ),
            ),
            completion(
              isA<Uri>().having((u) => u.queryParameters, 'query', {
                'release_version': '1.0.0+1',
                'start': '2026-09-01T00:00:00.000Z',
                'end': '2026-10-01T00:00:00.000Z',
                'granularity': 'hour',
              }),
            ),
          );
        });

        test('converts non-UTC times to UTC', () {
          final local = DateTime.utc(2026, 9).toLocal();
          expect(
            capturedUrl(
              () => codePushClient.getUniqueUsers(appId: appId, start: local),
            ),
            completion(
              isA<Uri>().having((u) => u.queryParameters, 'query', {
                'start': '2026-09-01T00:00:00.000Z',
              }),
            ),
          );
        });
      });
    });

    group('patch groups', () {
      const groupName = 'release/v1.0';
      const encodedGroupName = 'release%2Fv1.0';
      final sampleGroup = PatchGroup(
        id: 1,
        appId: appId,
        name: groupName,
        createdAt: DateTime.utc(2026, 12, 11),
        releases: const [],
      );

      void respondJson(Object body, [int statusCode = HttpStatus.ok]) {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode(json.encode(body))),
            statusCode,
          ),
        );
      }

      group('getPatchGroups', () {
        test('follows every page', () async {
          final secondGroup = PatchGroup(
            id: 2,
            appId: appId,
            name: 'supported',
            createdAt: DateTime.utc(2026, 12, 10),
            releases: const [],
          );
          final pages = [
            GetPatchGroupsResponse(
              patchGroups: [sampleGroup],
              nextCursor: 'cursor-2',
            ).toJson(),
            GetPatchGroupsResponse(
              patchGroups: [secondGroup],
            ).toJson(),
          ];
          var index = 0;
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              Stream.value(utf8.encode(json.encode(pages[index++]))),
              HttpStatus.ok,
            ),
          );

          final groups = await codePushClient.getPatchGroups(appId: appId);
          expect(groups, equals([sampleGroup, secondGroup]));

          final requests = verify(
            () => httpClient.send(captureAny()),
          ).captured.cast<http.BaseRequest>();
          expect(requests, hasLength(2));
          expect(requests[0].method, equals('GET'));
          expect(
            requests[0].url.path,
            endsWith('/api/v1/apps/$appId/patch-groups'),
          );
          expect(requests[0].url.queryParameters, equals({'per_page': '100'}));
          expect(
            requests[1].url.queryParameters,
            equals({'per_page': '100', 'cursor': 'cursor-2'}),
          );
        });

        test('stops on an empty page that carries a cursor', () async {
          respondJson(
            const GetPatchGroupsResponse(
              patchGroups: [],
              nextCursor: 'cursor-again',
            ).toJson(),
          );

          final groups = await codePushClient.getPatchGroups(appId: appId);
          expect(groups, isEmpty);
          verify(() => httpClient.send(any())).called(1);
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.badRequest);
          await expectLater(
            codePushClient.getPatchGroups(appId: appId),
            throwsA(isA<CodePushException>()),
          );
        });
      });

      group('getPatchGroup', () {
        test('fetches and parses the patch group', () async {
          respondJson(GetPatchGroupResponse(patchGroup: sampleGroup).toJson());

          final group = await codePushClient.getPatchGroup(
            appId: appId,
            groupName: groupName,
          );
          expect(group, equals(sampleGroup));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('GET'));
          expect(
            request.url,
            equals(v1('apps/$appId/patch-groups/$encodedGroupName')),
          );
          expect(request.hasHeaders(expectedHeaders), isTrue);
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.notFound);
          await expectLater(
            codePushClient.getPatchGroup(appId: appId, groupName: groupName),
            throwsA(isA<CodePushNotFoundException>()),
          );
        });
      });

      group('addReleasesToPatchGroup', () {
        test(
          'sends release_ids and release_versions and returns PatchGroup',
          () async {
            respondJson(
              AddPatchGroupReleasesResponse(patchGroup: sampleGroup).toJson(),
            );

            final group = await codePushClient.addReleasesToPatchGroup(
              appId: appId,
              groupName: groupName,
              releaseIds: const [10, 11],
              releaseVersions: const ['1.0.0+1'],
            );
            expect(group, equals(sampleGroup));

            final request =
                verify(() => httpClient.send(captureAny())).captured.single
                    as http.Request;
            expect(request.method, equals('POST'));
            expect(
              request.url,
              equals(v1('apps/$appId/patch-groups/$encodedGroupName/releases')),
            );
            expect(
              json.decode(request.body),
              equals({
                'release_ids': [10, 11],
                'release_versions': ['1.0.0+1'],
              }),
            );
          },
        );

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.conflict);
          await expectLater(
            codePushClient.addReleasesToPatchGroup(
              appId: appId,
              groupName: groupName,
              releaseIds: const [10],
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        });
      });

      group('removeReleaseFromPatchGroup', () {
        test('sends DELETE and completes on 204', () async {
          when(() => httpClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              const Stream.empty(),
              HttpStatus.noContent,
            ),
          );

          await codePushClient.removeReleaseFromPatchGroup(
            appId: appId,
            groupName: groupName,
            releaseId: 42,
          );

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.BaseRequest;
          expect(request.method, equals('DELETE'));
          expect(
            request.url,
            equals(
              v1('apps/$appId/patch-groups/$encodedGroupName/releases/42'),
            ),
          );
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.notFound);
          await expectLater(
            codePushClient.removeReleaseFromPatchGroup(
              appId: appId,
              groupName: groupName,
              releaseId: 42,
            ),
            throwsA(isA<CodePushNotFoundException>()),
          );
        });
      });

      group('promotePatchGroup', () {
        test('sends POST body and parses response', () async {
          const expected = PromotePatchGroupResponse(
            patchIds: [1, 2],
            channel: 'stable',
            releaseVersions: ['1.0.0+1', '1.0.0+2'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.promotePatchGroup(
            appId: appId,
            groupName: groupName,
            channel: 'stable',
            rolloutPercentage: 25,
            platforms: const [ReleasePlatform.android, ReleasePlatform.ios],
            breakGlassReason: 'Emergency fix for production outage',
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patch-groups/$encodedGroupName/promote')),
          );
          expect(
            json.decode(request.body),
            equals({
              'channel': 'stable',
              'rollout_percentage': 25.0,
              'platforms': ['android', 'ios'],
              'break_glass_reason': 'Emergency fix for production outage',
            }),
          );
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.conflict);
          await expectLater(
            codePushClient.promotePatchGroup(
              appId: appId,
              groupName: groupName,
              channel: 'stable',
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        });
      });

      group('setPatchGroupRollout', () {
        test('sends PUT body and parses response', () async {
          const expected = SetPatchGroupRolloutResponse(
            patchIds: [1, 2],
            channel: 'stable',
            rolloutBasisPoints: 5000,
            releaseVersions: ['1.0.0+1', '1.0.0+2'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.setPatchGroupRollout(
            appId: appId,
            groupName: groupName,
            rolloutPercentage: 50,
            platforms: const [ReleasePlatform.ios],
            breakGlassReason: 'Emergency rollout increase',
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('PUT'));
          expect(
            request.url,
            equals(v1('apps/$appId/patch-groups/$encodedGroupName/rollout')),
          );
          expect(
            json.decode(request.body),
            equals({
              'rollout_percentage': 50.0,
              'platforms': ['ios'],
              'break_glass_reason': 'Emergency rollout increase',
            }),
          );
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.conflict);
          await expectLater(
            codePushClient.setPatchGroupRollout(
              appId: appId,
              groupName: groupName,
              rolloutPercentage: 50,
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        });
      });

      group('rollbackPatchGroup', () {
        test('sends POST with empty body when platforms omitted', () async {
          const expected = RollbackPatchGroupResponse(
            patchIds: [1, 2],
            isRolledBack: true,
            releaseVersions: ['1.0.0+1', '1.0.0+2'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.rollbackPatchGroup(
            appId: appId,
            groupName: groupName,
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(v1('apps/$appId/patch-groups/$encodedGroupName/rollback')),
          );
          expect(request.body, isEmpty);
        });

        test('sends platforms when provided', () async {
          const expected = RollbackPatchGroupResponse(
            patchIds: [1],
            isRolledBack: true,
            releaseVersions: ['1.0.0+1'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.rollbackPatchGroup(
            appId: appId,
            groupName: groupName,
            platforms: const [ReleasePlatform.android],
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(
            json.decode(request.body),
            equals({
              'platforms': ['android'],
            }),
          );
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.conflict);
          await expectLater(
            codePushClient.rollbackPatchGroup(
              appId: appId,
              groupName: groupName,
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        });
      });

      group('rollforwardPatchGroup', () {
        test('sends POST with empty body when optional args omitted', () async {
          const expected = RollforwardPatchGroupResponse(
            patchIds: [1, 2],
            isRolledBack: false,
            releaseVersions: ['1.0.0+1', '1.0.0+2'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.rollforwardPatchGroup(
            appId: appId,
            groupName: groupName,
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(request.method, equals('POST'));
          expect(
            request.url,
            equals(
              v1('apps/$appId/patch-groups/$encodedGroupName/rollforward'),
            ),
          );
          expect(request.body, isEmpty);
        });

        test('sends platforms and break_glass_reason when provided', () async {
          const expected = RollforwardPatchGroupResponse(
            patchIds: [1],
            isRolledBack: false,
            releaseVersions: ['1.0.0+1'],
          );
          respondJson(expected.toJson());

          final result = await codePushClient.rollforwardPatchGroup(
            appId: appId,
            groupName: groupName,
            platforms: const [ReleasePlatform.ios],
            breakGlassReason: 'Restore fix after verification',
          );
          expect(result, equals(expected));

          final request =
              verify(() => httpClient.send(captureAny())).captured.single
                  as http.Request;
          expect(
            json.decode(request.body),
            equals({
              'platforms': ['ios'],
              'break_glass_reason': 'Restore fix after verification',
            }),
          );
        });

        test('throws on failure', () async {
          respondJson(errorResponse.toJson(), HttpStatus.conflict);
          await expectLater(
            codePushClient.rollforwardPatchGroup(
              appId: appId,
              groupName: groupName,
            ),
            throwsA(isA<CodePushConflictException>()),
          );
        });
      });
    });

    group('close', () {
      test('closes the underlying client', () {
        codePushClient.close();
        verify(() => httpClient.close()).called(1);
      });
    });
  });
}

extension on http.BaseRequest {
  bool hasHeaders(Map<String, String> expectedHeaders) {
    return headers.entries.every((entry) => headers[entry.key] == entry.value);
  }
}

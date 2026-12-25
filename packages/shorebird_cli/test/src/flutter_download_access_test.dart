import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/credential_source.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group(FlutterDownloadAccess, () {
    const revision = 'lts-revision';
    const line = '3.44-lts';

    late Auth auth;
    late http.Client httpClient;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late FlutterDownloadAccess access;

    R runWithOverrides<R>(R Function() body) => runScoped(
      body,
      values: {
        authRef.overrideWith(() => auth),
        httpClientRef.overrideWith(() => httpClient),
        loggerRef.overrideWith(() => logger),
        shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
      },
    );

    /// A JWT whose payload is [claims].
    String jwt(Map<String, Object?> claims) => [
      for (final part in [
        {'alg': 'RS256'},
        claims,
      ])
        base64Url.encode(utf8.encode(jsonEncode(part))).replaceAll('=', ''),
      'signature',
    ].join('.');

    When<Future<http.Response>> whenMinting() =>
        when(() => httpClient.post(any(), body: any(named: 'body')));

    void mints(String token) => whenMinting().thenAnswer(
      (_) async => http.Response(
        jsonEncode({'access_token': token, 'expires_in': 3600}),
        HttpStatus.ok,
      ),
    );

    Future<void> authorize({bool isInstalled = false}) => runWithOverrides(
      () => access.authorize(revision: revision, isInstalled: isInstalled),
    );

    String? token() => runWithOverrides(() => access.token);

    Matcher exits(ExitCode code) => throwsA(
      isA<ProcessExit>().having((e) => e.exitCode, 'exitCode', code.code),
    );

    List<Object?> errors() => verify(() => logger.err(captureAny())).captured;

    void expectNoMint() =>
        verifyNever(() => httpClient.post(any(), body: any(named: 'body')));

    setUpAll(() => registerFallbackValue(Uri()));

    setUp(() {
      auth = MockAuth();
      httpClient = MockHttpClient();
      logger = MockShorebirdLogger();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();
      access = FlutterDownloadAccess();

      when(() => auth.isAuthenticated).thenReturn(true);
      when(() => auth.isUsingApiKey).thenReturn(false);
      when(() => auth.accessToken()).thenAnswer((_) async => 'login-token');
      when(() => shorebirdEnv.downloadUrl).thenReturn(defaultDownloadUrl);
      when(
        () => shorebirdEnv.hostedEnvironment,
      ).thenReturn(productionEnvironment);
      when(
        () => shorebirdEnv.authServiceUri,
      ).thenReturn(Uri.parse('https://auth.shorebird.dev'));
      when(() => shorebirdEnv.flutterRevision).thenReturn(revision);
      when(
        () => shorebirdFlutter.ltsLineForRevision(any()),
      ).thenAnswer((_) async => line);
      mints(
        jwt({
          'flutter_lines': [line],
        }),
      );
    });

    test('does nothing for a stock Flutter, signed in or not', () async {
      when(() => auth.isAuthenticated).thenReturn(false);
      when(
        () => shorebirdFlutter.ltsLineForRevision(any()),
      ).thenAnswer((_) async => null);
      await authorize();
      expect(access.isGated(revision), isFalse);
      expect(token(), isNull);
      expectNoMint();
    });

    group('with access', () {
      test('trades the login for a download token', () async {
        await authorize();
        expect(access.isGated(revision), isTrue);
        expect(
          token(),
          equals(
            jwt({
              'flutter_lines': [line],
            }),
          ),
        );
        verify(
          () => httpClient.post(
            Uri.parse('https://auth.shorebird.dev/token'),
            body: {
              'grant_type': 'urn:ietf:params:oauth:grant-type:token-exchange',
              'audience': 'https://download.shorebird.dev',
              'subject_token_type':
                  'urn:ietf:params:oauth:token-type:access_token',
              'subject_token': 'login-token',
            },
          ),
        ).called(1);
      });

      test('trades an API key as one', () async {
        when(() => auth.isUsingApiKey).thenReturn(true);
        when(() => auth.accessToken()).thenAnswer((_) async => 'sb_api_key');
        await authorize();
        final body =
            verify(
                  () => httpClient.post(any(), body: captureAny(named: 'body')),
                ).captured.single
                as Map<String, String>;
        expect(
          body['subject_token_type'],
          equals('urn:shorebird:params:oauth:token-type:api_key'),
        );
        expect(body['subject_token'], equals('sb_api_key'));
      });

      test('mints once per run', () async {
        await authorize();
        await authorize();
        verify(
          () => httpClient.post(any(), body: any(named: 'body')),
        ).called(1);
      });

      test('has no token for another active Flutter', () async {
        await authorize();
        when(() => shorebirdEnv.flutterRevision).thenReturn('stock');
        expect(token(), isNull);
      });
    });

    group('never sends a token to a mirror', () {
      setUp(() {
        when(
          () => shorebirdEnv.downloadUrl,
        ).thenReturn('https://mirror.example.com');
      });

      test('so gets none', () async {
        await authorize();
        expect(access.isGated(revision), isTrue);
        expect(token(), isNull);
        expectNoMint();
      });

      test("but gets one for dev, whose host isn't fixed", () async {
        when(() => shorebirdEnv.hostedEnvironment).thenReturn(devEnvironment);
        await authorize();
        expect(token(), isNotNull);
      });
    });

    group('when not signed in', () {
      setUp(() => when(() => auth.isAuthenticated).thenReturn(false));

      test('says to sign in, even when installed', () async {
        await expectLater(
          authorize(isInstalled: true),
          exits(ExitCode.noUser),
        );
        expect(
          errors().single,
          equals(
            "Flutter 3.44-lts is part of Shorebird's Flutter LTS, which needs "
            'you to be signed in.',
          ),
        );
        verify(
          () => logger.info(
            'Run: shorebird login\nIn CI, set SHOREBIRD_TOKEN.',
          ),
        ).called(1);
        expectNoMint();
      });

      test('says why the credentials cannot be used, when known', () async {
        when(() => auth.unavailableCredentialsReason).thenReturn(
          const CredentialSourceException('No project id.', hint: 'Set it.'),
        );
        await expectLater(authorize(), exits(ExitCode.noUser));
        verify(() => logger.info('No project id.\nSet it.')).called(1);
      });
    });

    group('without access to the line', () {
      Future<void> expectRefused() async {
        await expectLater(
          authorize(isInstalled: true),
          exits(ExitCode.noPerm),
        );
        expect(
          errors().single,
          equals(
            "Flutter 3.44-lts is part of Shorebird's Flutter LTS. Your "
            "organization doesn't have access to it.",
          ),
        );
        verify(
          () => logger.info('Contact josh@shorebird.dev to add it.'),
        ).called(1);
        expect(token(), isNull);
      }

      test('refuses when the token lists no line', () async {
        mints(jwt({'flutter_lines': <String>[]}));
        await expectRefused();
      });

      test('refuses when the token lists another line', () async {
        mints(
          jwt({
            'flutter_lines': ['3.41-lts'],
          }),
        );
        await expectRefused();
      });

      test('refuses a token it cannot read', () async {
        mints('not-a-jwt');
        await expectRefused();
      });

      test('refuses a token whose payload is not JSON', () async {
        mints('a.!!.c');
        await expectRefused();
      });

      test('refuses a token with no lines claim', () async {
        mints(jwt({}));
        await expectRefused();
      });
    });

    group('when the auth service cannot say', () {
      final failures = <String, void Function()>{
        'is unreachable': () => whenMinting().thenThrow(
          const SocketException('offline'),
        ),
        'answers 503': () => whenMinting().thenAnswer(
          (_) async => http.Response('', HttpStatus.serviceUnavailable),
        ),
        'answers 429': () => whenMinting().thenAnswer(
          (_) async => http.Response('', HttpStatus.tooManyRequests),
        ),
      };

      for (final MapEntry(key: name, value: fail) in failures.entries) {
        test('$name: runs an installed Flutter without a token', () async {
          fail();
          await authorize(isInstalled: true);
          expect(access.isGated(revision), isTrue);
          expect(token(), isNull);
          verifyNever(() => logger.err(any()));
        });

        test('$name: fails when it is not installed', () async {
          fail();
          await expectLater(authorize(), exits(ExitCode.tempFail));
          expect(
            errors().single,
            startsWith('Could not check your access to Flutter 3.44-lts: '),
          );
          verify(
            () => httpClient.post(any(), body: any(named: 'body')),
          ).called(3);
        });
      }

      test('retries, then succeeds', () async {
        var calls = 0;
        whenMinting().thenAnswer((_) async {
          if (++calls == 1) return http.Response('', 500);
          return http.Response(
            jsonEncode({
              'access_token': jwt({
                'flutter_lines': [line],
              }),
            }),
            200,
          );
        });
        await authorize();
        expect(calls, equals(2));
        expect(token(), isNotNull);
      });

      test('runs an installed Flutter when the login cannot be refreshed '
          'for now', () async {
        when(
          () => auth.accessToken(),
        ).thenThrow(ProcessExit(ExitCode.tempFail.code));
        await authorize(isInstalled: true);
        expect(token(), isNull);
      });
    });

    test("fails as sign-in does when the login can't be used", () async {
      when(
        () => auth.accessToken(),
      ).thenThrow(ProcessExit(ExitCode.noUser.code));
      await expectLater(authorize(isInstalled: true), exits(ExitCode.noUser));
      expectNoMint();
    });

    group('when the auth service refuses', () {
      void answers(int status, String body) => whenMinting().thenAnswer(
        (_) async => http.Response(body, status),
      );

      test('a dead credential, says to sign in again', () async {
        answers(
          400,
          '{"error":"invalid_grant","error_description":"Key revoked."}',
        );
        await expectLater(
          authorize(isInstalled: true),
          exits(ExitCode.noUser),
        );
        expect(
          errors().single,
          equals(
            'Could not check your access to Flutter 3.44-lts: Key revoked.',
          ),
        );
        verify(
          () => logger.info(
            'Run: shorebird login\nIn CI, set SHOREBIRD_TOKEN.',
          ),
        ).called(1);
      });

      final bodies = {
        '{"error":"invalid_target"}': 'invalid_target',
        '{}': '400',
        '[]': '400',
        '<html>':
            'the auth service sent an unexpected answer '
            '(400).',
      };
      for (final MapEntry(key: body, value: reason) in bodies.entries) {
        test('with $body, says so', () async {
          answers(400, body);
          await expectLater(
            authorize(isInstalled: true),
            exits(ExitCode.software),
          );
          expect(errors().single, endsWith(': $reason'));
        });
      }

      test('with no token in a success, says so', () async {
        answers(200, '{}');
        await expectLater(authorize(), exits(ExitCode.software));
        expect(errors().single, endsWith('the auth service sent no token.'));
      });
    });

    test('never logs the credential or the token', () async {
      await authorize();
      verifyNever(() => logger.detail(any()));
      verifyNever(() => logger.info(any()));
    });
  });
}

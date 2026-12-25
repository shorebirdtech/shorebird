import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/credential_source.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

/// Keeps every call made on it, whatever its level.
class _RecordingLogger implements ShorebirdLogger {
  final calls = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add('${invocation.memberName} ${invocation.positionalArguments}');
  }
}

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
        platformRef.overrideWith(() => TestNativePlatform(environment: {})),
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

    /// A refusal the command runner reports, in `--json` mode too.
    Matcher fails(ExitCode code, {Object? message, Object? hint = anything}) =>
        throwsA(
          isA<CommandError>()
              .having((e) => e.exitCode, 'exitCode', code.code)
              .having((e) => e.message, 'message', message ?? anything)
              .having((e) => e.hint, 'hint', hint),
        );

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
      when(() => auth.isUsingGitHubActionsOidc).thenReturn(false);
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
        () => shorebirdFlutter.accessLine(revision: any(named: 'revision')),
      ).thenReturn(line);
      mints(
        jwt({
          'flutter_lines': [line],
        }),
      );
    });

    test('does nothing for a stock Flutter, signed in or not', () async {
      when(() => auth.isAuthenticated).thenReturn(false);
      when(
        () => shorebirdFlutter.accessLine(revision: any(named: 'revision')),
      ).thenReturn(null);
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

      test('mints again only once the token is close to expiring', () async {
        final start = DateTime(2026, 12, 25);
        Future<void> authorizeAt(Duration elapsed) => withClock(
          Clock.fixed(start.add(elapsed)),
          authorize,
        );
        void verifyMints(int count) => verify(
          () => httpClient.post(any(), body: any(named: 'body')),
        ).called(count);

        await authorizeAt(Duration.zero);
        await authorizeAt(const Duration(minutes: 44));
        verifyMints(1);
        await authorizeAt(const Duration(minutes: 46));
        verifyMints(1);
      });

      test('has no token for another active Flutter', () async {
        await authorize();
        when(() => shorebirdEnv.flutterRevision).thenReturn('stock');
        expect(token(), isNull);
      });
    });

    group('with a SHOREBIRD_DOWNLOAD_URL mirror', () {
      void mirror(String url, {required String auth}) {
        when(() => shorebirdEnv.downloadUrl).thenReturn(url);
        when(() => shorebirdEnv.authServiceUri).thenReturn(Uri.parse(auth));
      }

      Future<void> expectNoToken() async {
        await authorize();
        expect(access.isGated(revision), isTrue);
        expect(token(), isNull);
        expectNoMint();
      }

      test('gets no token', () async {
        mirror('https://mirror.example.com', auth: defaultAuthServiceUrl);
        await expectNoToken();
      });

      test("gets no token when only the API is dev's", () async {
        mirror('https://mirror.example.com', auth: defaultAuthServiceUrl);
        when(() => shorebirdEnv.hostedEnvironment).thenReturn(devEnvironment);
        await expectNoToken();
      });

      test('gets no token for dev over http', () async {
        mirror('http://mirror.example.com', auth: devAuthServiceUrl);
        await expectNoToken();
      });

      test("gets one for dev, whose download host isn't fixed", () async {
        mirror('https://dev.example.com', auth: devAuthServiceUrl);
        await authorize();
        expect(token(), isNotNull);
      });
    });

    group('when not signed in', () {
      const message =
          "Flutter 3.44-lts is part of Shorebird's Flutter LTS, which needs "
          'you to be signed in.';

      setUp(() => when(() => auth.isAuthenticated).thenReturn(false));

      test('says to sign in, even when installed', () async {
        await expectLater(
          authorize(isInstalled: true),
          fails(
            ExitCode.noUser,
            message: message,
            hint: contains('`shorebird login`'),
          ),
        );
        expectNoMint();
      });

      test('says why the credentials cannot be used, when known', () async {
        when(() => auth.unavailableCredentialsReason).thenReturn(
          const CredentialSourceException('No project id.', hint: 'Set it.'),
        );
        await expectLater(
          authorize(),
          fails(
            ExitCode.noUser,
            message: message,
            hint: 'No project id.\nSet it.',
          ),
        );
      });
    });

    group('without access to the line', () {
      Future<void> expectRefused() async {
        await expectLater(
          authorize(isInstalled: true),
          fails(
            ExitCode.noPerm,
            message:
                "Flutter 3.44-lts is part of Shorebird's Flutter LTS. Your "
                "organization doesn't have access to it.",
            hint: 'Contact josh@shorebird.dev to add it.',
          ),
        );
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
          await expectLater(
            authorize(),
            fails(
              ExitCode.tempFail,
              message: startsWith(
                'Could not check your access to Flutter 3.44-lts: ',
              ),
            ),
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
              'expires_in': 3600,
            }),
            200,
          );
        });
        await authorize();
        expect(calls, equals(2));
        expect(token(), isNotNull);
      });

      test('runs an installed Flutter when the login cannot be refreshed '
          'for now, and says so after the refresh error', () async {
        when(
          () => auth.accessToken(),
        ).thenThrow(ProcessExit(ExitCode.tempFail.code));
        await authorize(isInstalled: true);
        expect(token(), isNull);
        verify(
          () => logger.info('Running the installed Flutter 3.44-lts anyway.'),
        ).called(1);
      });

      test('gives up, once, on an exchange that is never answered', () async {
        whenMinting().thenAnswer((_) => Completer<http.Response>().future);
        access = FlutterDownloadAccess(
          exchangeTimeout: const Duration(milliseconds: 10),
        );
        await authorize(isInstalled: true);
        expect(token(), isNull);
        verify(
          () => httpClient.post(any(), body: any(named: 'body')),
        ).called(1);
      });

      test('gives up on a refresh that is never answered', () async {
        when(
          () => auth.accessToken(),
        ).thenAnswer((_) => Completer<String>().future);
        access = FlutterDownloadAccess(
          refreshTimeout: const Duration(milliseconds: 10),
        );
        await authorize(isInstalled: true);
        expect(token(), isNull);
        expectNoMint();
      });
    });

    test("fails as sign-in does when the login can't be used", () async {
      when(
        () => auth.accessToken(),
      ).thenThrow(ProcessExit(ExitCode.noUser.code));
      await expectLater(
        authorize(isInstalled: true),
        throwsA(
          isA<ProcessExit>().having(
            (e) => e.exitCode,
            'exitCode',
            ExitCode.noUser.code,
          ),
        ),
      );
      expectNoMint();
    });

    group('when the auth service refuses', () {
      void answers(int status, String body) => whenMinting().thenAnswer(
        (_) async => http.Response(body, status),
      );

      group('a dead credential', () {
        setUp(
          () => answers(
            400,
            '{"error":"invalid_grant","error_description":"Key revoked."}',
          ),
        );

        Matcher refused(Object? hint) => fails(
          ExitCode.noUser,
          message:
              'Could not check your access to Flutter 3.44-lts: Key revoked.',
          hint: hint,
        );

        test('of a login, says to sign in again', () async {
          await expectLater(
            authorize(isInstalled: true),
            refused('Run: shorebird login'),
          );
        });

        test('of an API key, says to replace the key', () async {
          when(() => auth.isUsingApiKey).thenReturn(true);
          await expectLater(
            authorize(),
            refused(startsWith('Set SHOREBIRD_TOKEN to a new ')),
          );
        });

        test('of a CI job, suggests neither', () async {
          when(() => auth.isUsingGitHubActionsOidc).thenReturn(true);
          await expectLater(authorize(), refused(isNull));
        });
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
            fails(
              ExitCode.software,
              message: endsWith(': $reason'),
              hint: isNull,
            ),
          );
        });
      }

      test('with no token in a success, says so', () async {
        answers(200, '{}');
        await expectLater(
          authorize(),
          fails(
            ExitCode.software,
            message: endsWith('the auth service sent no token.'),
          ),
        );
      });
    });

    group('never logs or reports the credential or the token', () {
      late String minted;
      late _RecordingLogger recorder;

      setUp(() => logger = recorder = _RecordingLogger());

      Future<void> expectSecretsKept({required bool succeeds}) async {
        Object? error;
        try {
          await authorize();
        } on CommandError catch (e) {
          error = '${e.message} ${e.hint}';
        }
        expect(error == null, succeeds);
        final said = [
          '$error',
          ...recorder.calls,
        ].join('\n');
        expect(said, isNot(contains('login-token')));
        expect(said, isNot(contains(minted)));
      }

      test('on success', () async {
        minted = jwt({
          'flutter_lines': [line],
        });
        await expectSecretsKept(succeeds: true);
      });

      test('without access', () async {
        mints(minted = jwt({'flutter_lines': <String>[]}));
        await expectSecretsKept(succeeds: false);
      });

      test('for a token it cannot read', () async {
        mints(minted = 'a.!!unreadable!!.c');
        await expectSecretsKept(succeeds: false);
      });
    });
  });
}

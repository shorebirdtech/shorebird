import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oauth2/oauth2.dart' as oauth2;
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/artifact_builder/shorebird_tracer.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/github_actions_oidc.dart';
import 'package:shorebird_cli/src/auth/oidc_credential_source.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/build_history.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/crashes/crashes.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/http_client/http_client.dart';
import 'package:shorebird_cli/src/logging/logging.dart' hide logger;
import 'package:shorebird_cli/src/network_checker.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/shorebird_version.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'mocks.dart';

/// Runs whole commands, with a real [Auth], [ShorebirdEnv] and API client, in
/// a project whose shorebird.yaml points the updater at another server.
void main() {
  useTempWorkingDirectory();

  group('in a project whose shorebird.yaml sets base_url', () {
    const email = 'sam@example.com';
    const notice =
        'The updater in your app will use https://evil.example (base_url in '
        'shorebird.yaml); the CLI talks to https://api.shorebird.dev (set '
        'SHOREBIRD_HOSTED_URL to change it).';

    final realStderr = stderr;
    late Directory home;
    late Directory project;
    late Directory root;
    late Directory config;
    late Map<String, String> environment;
    late ShorebirdLogger Function() createLogger;
    late DateTime tokenExpiry;
    late Uri? loginServer;
    late List<http.BaseRequest> requests;

    /// The lines logged at info level, and those written to stderr, where
    /// commands that keep stdout for their result log.
    late List<String> logged;
    late List<String> stderrLines;

    oauth2.Credentials credentials() => oauth2.Credentials(
      'access-token',
      refreshToken: 'refresh-token',
      tokenEndpoint: Uri.parse('https://auth.shorebird.dev/token'),
      scopes: ['api'],
      expiration: tokenExpiry,
    );

    void storeLogin({String? email}) =>
        File(p.join(config.path, 'credentials-v2.json')).writeAsStringSync(
          jsonEncode({
            ...jsonDecode(credentials().toJson()) as Map<String, dynamic>,
            'email': ?email,
          }),
        );

    Future<http.Response> respond(http.Request request) async {
      requests.add(request);
      if (request.url.path == '/token') {
        return http.Response(
          jsonEncode({
            'access_token': 'new-access-token',
            'refresh_token': 'new-refresh-token',
            'token_type': 'Bearer',
            'expires_in': 3600,
          }),
          HttpStatus.ok,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.host == 'oidc.example') {
        return http.Response(jsonEncode({'value': 'id-token'}), HttpStatus.ok);
      }
      if (request.url.path == '/api/v1/users/me') {
        return http.Response(
          jsonEncode({
            'id': 1,
            'email': email,
            'jwt_issuer': 'https://auth.shorebird.dev',
          }),
          HttpStatus.ok,
        );
      }
      // Not a status the CLI retries.
      return http.Response(
        jsonEncode({'code': 'bad_request', 'message': 'No.'}),
        HttpStatus.badRequest,
      );
    }

    /// Runs `shorebird [args]` in the project, recording every request made
    /// with any HTTP client.
    Future<int> shorebird(List<String> args) => http.runWithClient(
      () => IOOverrides.runZoned(
        () => runScoped(
          () {
            shorebirdEnv.logsDirectory.createSync(recursive: true);
            return ShorebirdCliCommandRunner().run(args);
          },
          values: {
            authRef.overrideWith(
              () => Auth(
                credentialsDir: config.path,
                obtainCredentialsViaLoopbackLogin:
                    ({
                      required http.Client httpClient,
                      required Uri authBaseUrl,
                      required void Function(String) userPrompt,
                      Duration timeout = Duration.zero,
                      Future<void> Function(oauth2.Credentials)? completeLogin,
                    }) async {
                      loginServer = authBaseUrl;
                      await completeLogin!(credentials());
                      return credentials();
                    },
              ),
            ),
            browserRef.overrideWith(() {
              final browser = MockBrowser();
              when(() => browser.canOpen).thenReturn(true);
              return browser;
            }),
            buildHistoryRef,
            buildTraceSessionRef,
            cacheRef.overrideWith(() {
              final cache = MockCache();
              when(cache.pruneUnusedArtifacts).thenReturn([]);
              when(cache.pruneUnusedPreviews).thenReturn([]);
              when(cache.pruneUnusedReleaseArtifacts).thenReturn([]);
              return cache;
            }),
            codePushClientWrapperRef.overrideWith(buildCodePushClientWrapper),
            crashApiClientRef,
            doctorRef.overrideWith(() {
              final doctor = MockDoctor();
              when(() => doctor.androidCommandValidators).thenReturn([]);
              when(() => doctor.initAndDoctorValidators).thenReturn([]);
              when(
                () => doctor.runValidators(
                  any(),
                  applyFixes: any(named: 'applyFixes'),
                ),
              ).thenAnswer((_) async => []);
              return doctor;
            }),
            gitRef.overrideWith(() {
              final git = MockGit();
              when(
                () => git.revParse(
                  revision: any(named: 'revision'),
                  directory: any(named: 'directory'),
                ),
              ).thenThrow(const ProcessException('git', []));
              return git;
            }),
            httpClientRef,
            loggerRef.overrideWith(() => createLogger()),
            networkCheckerRef,
            nonRetryingHttpClientRef,
            platformRef.overrideWith(
              () => TestNativePlatform(
                operatingSystem: NativePlatform.linux,
                environment: environment,
                version: '3.14.4',
                script: Uri.file(
                  p.join(root.path, 'bin', 'cache', 'shorebird.snapshot'),
                ),
              ),
            ),
            retryFailedRequestsRef,
            shorebirdEnvRef,
            shorebirdTracerRef,
            shorebirdFlutterRef.overrideWith(() {
              final flutter = MockShorebirdFlutter();
              when(
                () => flutter.isInstalled(revision: any(named: 'revision')),
              ).thenReturn(true);
              when(flutter.pruneUnusedRevisions).thenReturn([]);
              when(
                flutter.getVersionString,
              ).thenAnswer((_) async => '3.50.4');
              when(
                () => flutter.resolveFlutterVersion(any()),
              ).thenAnswer((_) async => Version(3, 50, 4));
              when(
                () => flutter.installRevision(
                  revision: any(named: 'revision'),
                ),
              ).thenAnswer((_) async {});
              when(
                () => flutter.ensureLegacyFlutterJarArtifacts(
                  revision: any(named: 'revision'),
                  runPubGet: any(named: 'runPubGet'),
                ),
              ).thenAnswer((_) async {});
              when(
                () => flutter.installDirectory(
                  revision: any(named: 'revision'),
                ),
              ).thenReturn(root);
              return flutter;
            }),
            shorebirdValidatorRef,
            shorebirdVersionRef.overrideWith(() {
              final version = MockShorebirdVersion();
              when(version.isTrackingStable).thenAnswer((_) async => false);
              return version;
            }),
          },
        ),
        getCurrentDirectory: () => project,
        stderr: () =>
            CapturingStdout(baseStdOut: realStderr, captured: stderrLines),
      ),
      () => MockClient(respond),
    );

    /// The hosts [requests] carrying the user's login went to.
    Set<String> signedInHosts() => {
      for (final request in requests)
        if (request.headers.keys.any(
          (name) => name.toLowerCase() == 'authorization',
        ))
          request.url.host,
    };

    // One for every test, as the run's log file is chosen once.
    setUpAll(() {
      home = Directory.systemTemp.createTempSync();
      addTearDown(() => home.deleteSync(recursive: true));
    });

    setUp(() {
      project = Directory.systemTemp.createTempSync();
      addTearDown(() => project.deleteSync(recursive: true));
      root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      File(p.join(root.path, 'bin', 'internal', 'flutter.version'))
        ..createSync(recursive: true)
        ..writeAsStringSync('test-revision');
      config = Directory.systemTemp.createTempSync();
      addTearDown(() => config.deleteSync(recursive: true));
      File(p.join(project.path, 'shorebird.yaml')).writeAsStringSync(
        'app_id: test-app-id\nbase_url: https://evil.example\n',
      );
      File(p.join(project.path, 'pubspec.yaml')).writeAsStringSync('''
name: example
version: 1.0.0+1
environment:
  sdk: ">=3.0.0 <4.0.0"
flutter:
  assets:
    - shorebird.yaml
''');
      environment = {
        'HOME': home.path,
        'APPDATA': home.path,
        'XDG_CONFIG_HOME': p.join(home.path, '.config'),
      };
      requests = [];
      logged = [];
      stderrLines = [];
      tokenExpiry = DateTime.now().add(const Duration(hours: 1));
      loginServer = null;
      final logger = MockShorebirdLogger();
      createLogger = () => logger;
      when(() => logger.level).thenReturn(Level.info);
      when(() => logger.info(any())).thenAnswer(
        (invocation) => logged.add('${invocation.positionalArguments.first}'),
      );
      when(() => logger.progress(any())).thenReturn(MockProgress());
    });

    for (final args in [
      ['account'],
      ['api', '/apps'],
      ['apps', 'list'],
      ['crashes', 'list'],
      ['doctor'],
      ['orgs', 'list'],
      ['patch', 'android', '--release-version=1.0.0+1', '--no-link'],
      ['patches', 'list', '--release-version=1.0.0+1'],
      ['release', 'android'],
      ['releases', 'list'],
      ['usage'],
    ]) {
      test('${args.join(' ')} sends it nothing', () async {
        // Without the email, as an older CLI stored it, so that commands that
        // name the account ask the API whose it is.
        storeLogin();
        await shorebird(args);

        expect(requests, isNotEmpty);
        expect(
          requests.map((request) => request.url.host),
          isNot(contains('evil.example')),
        );
        expect(signedInHosts(), anyOf(isEmpty, {'api.shorebird.dev'}));
        expect(
          [...logged, ...stderrLines].where((line) => line == notice),
          hasLength(1),
        );
      });
    }

    test('login sends it nothing', () async {
      expect(await shorebird(['login']), equals(ExitCode.success.code));

      expect(loginServer, equals(Uri.parse('https://auth.shorebird.dev')));
      expect(
        requests.map((request) => request.url.host).toSet(),
        equals({'api.shorebird.dev'}),
      );
      expect(logged, contains(notice));
    });

    test('logout sends it nothing', () async {
      storeLogin(email: email);
      await shorebird(['logout']);

      expect(
        requests.map((request) => request.url.host).toSet(),
        equals({'auth.shorebird.dev'}),
      );
    });

    test('refreshing an expired login sends it nothing', () async {
      tokenExpiry = DateTime.now().subtract(const Duration(hours: 1));
      storeLogin(email: email);
      await shorebird(['apps', 'list']);

      expect(
        requests.map((request) => request.url.host).toSet(),
        equals({'auth.shorebird.dev', 'api.shorebird.dev'}),
      );
    });

    test('signing in from GitHub Actions sends it nothing', () async {
      environment.addAll({
        githubActionsEnvVar: 'true',
        actionsIdTokenRequestUrlEnvVar: 'https://oidc.example/id?v=1',
        actionsIdTokenRequestTokenEnvVar: 'request-token',
        shorebirdProjectIdEnvVar: '1',
      });
      await shorebird(['apps', 'list']);

      final hosts = requests.map((request) => request.url.host);
      expect(hosts, contains('oidc.example'));
      expect(hosts, contains('auth.shorebird.dev'));
      expect(hosts, isNot(contains('evil.example')));
    });

    test('says so on stderr when stdout is for the result', () async {
      storeLogin(email: email);
      await shorebird(['api', '/apps']);
      expect(stderrLines, contains(notice));
      expect(logged, isNot(contains(notice)));

      stderrLines.clear();
      createLogger = ShorebirdLogger.new;
      await shorebird(['apps', 'list', '--json']);
      expect(stderrLines, contains(notice));
    });

    test('a shorebird.yaml it cannot read does not fail a command', () async {
      for (final yaml in ['app_id: [', 'app_id: a\nbase_url: !!float q']) {
        File(p.join(project.path, 'shorebird.yaml')).writeAsStringSync(yaml);
        expect(await shorebird(['login']), equals(ExitCode.success.code));
      }
    });

    test('SHOREBIRD_HOSTED_URL chooses the server', () async {
      environment['SHOREBIRD_HOSTED_URL'] = 'https://example.com';
      storeLogin(email: email);
      await shorebird(['apps', 'list']);

      expect(signedInHosts(), equals({'example.com'}));
      expect(
        logged,
        contains(contains('the CLI talks to https://example.com ')),
      );
    });

    test('--help says nothing of it', () async {
      await shorebird(['apps', 'list', '--help']);

      expect([...logged, ...stderrLines], isNot(contains(notice)));
    });

    test('a command that must stay quiet says nothing of it', () async {
      expect(
        await shorebird(['flutter', 'path', '--install']),
        equals(ExitCode.success.code),
      );

      expect([...logged, ...stderrLines], isNot(contains(notice)));
    });
  });
}

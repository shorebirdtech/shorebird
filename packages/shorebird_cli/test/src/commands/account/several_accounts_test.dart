import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oauth2/oauth2.dart' as oauth2;
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/github_actions_oidc.dart';
import 'package:shorebird_cli/src/auth/oidc_credential_source.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_cli_command_runner.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../mocks.dart';

/// Runs the account commands against a real [Auth] and its files, each
/// command as a process of its own would.
void main() {
  useTempWorkingDirectory();

  const personal = 'sam@personal.dev';
  const work = 'sam@acme.com';
  const other = 'sam@other.dev';

  group('with several accounts', () {
    late Directory config;
    late Directory root;
    late Directory? folder;
    late Map<String, String> environment;
    late http.Client httpClient;
    late Browser browser;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late List<String> output;
    late String loginAs;
    late Exception? apiError;
    late bool apiFindsNoUser;
    late void Function() duringApiCall;
    late List<Uri?> apisAsked;

    setUpAll(() {
      registerFallbackValue(Uri());
      registerFallbackValue(FakeBaseRequest());
    });

    oauth2.Credentials credentialsFor(String email) => oauth2.Credentials(
      'at $email',
      refreshToken: 'rt $email',
      tokenEndpoint: Uri.parse('https://auth.shorebird.dev/token'),
      scopes: ['api'],
      expiration: DateTime.now().add(const Duration(minutes: 10)),
    );

    /// Runs [body] as a new process would, with [account] as `--account`.
    Future<T> inProcess<T>(
      Future<T> Function() body, {
      String? account,
      bool json = false,
    }) => IOOverrides.runZoned(
      () => runScoped(
        body,
        values: {
          accountOptionRef.overrideWith(() => account),
          authRef.overrideWith(
            () => Auth(
              credentialsDir: config.path,
              httpClient: httpClient,
              attemptHttpClient: httpClient,
              buildCodePushClient: ({Uri? hostedUri, http.Client? httpClient}) {
                final token =
                    (httpClient! as oauth2.Client).credentials.accessToken;
                final client = MockCodePushClient();
                when(client.getCurrentUser).thenAnswer((_) async {
                  apisAsked.add(hostedUri);
                  duringApiCall();
                  if (apiError case final error?) throw error;
                  if (apiFindsNoUser) return null;
                  return PrivateUser(
                    id: 1,
                    email: token.split(' ').last,
                    jwtIssuer: 'https://auth.shorebird.dev',
                  );
                });
                return client;
              },
              obtainCredentialsViaLoopbackLogin:
                  ({
                    required http.Client httpClient,
                    required Uri authBaseUrl,
                    required void Function(String) userPrompt,
                    Duration timeout = Duration.zero,
                    Future<void> Function(oauth2.Credentials)? completeLogin,
                  }) async {
                    await completeLogin!(credentialsFor(loginAs));
                    return credentialsFor(loginAs);
                  },
            ),
          ),
          browserRef.overrideWith(() => browser),
          codePushClientWrapperRef.overrideWith(() {
            final wrapper = MockCodePushClientWrapper();
            when(wrapper.getCurrentUser).thenAnswer(
              (_) async => PrivateUser(
                id: 1,
                email: auth.email ?? 'someone',
                jwtIssuer: 'https://auth.shorebird.dev',
              ),
            );
            when(wrapper.getPlanLevel).thenAnswer((_) async => 'pro');
            return wrapper;
          }),
          isJsonModeRef.overrideWith(() => json),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(
            () => TestNativePlatform(environment: environment),
          ),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdValidatorRef.overrideWith(ShorebirdValidator.new),
        },
      ),
      getCurrentDirectory: () =>
          folder ?? (throw const FileSystemException('gone')),
    );

    /// Runs `shorebird [args]` and returns its exit code.
    Future<int> shorebird(List<String> args) {
      output.clear();
      final runner = ShorebirdCliCommandRunner();
      final top = runner.parse(runner.withDefaultSubcommand(args));
      var results = top.command!;
      var command = runner.commands[results.name]!;
      while (results.command != null) {
        results = results.command!;
        command = command.subcommands[results.name]!;
      }
      (command as ShorebirdCommand).testArgResults = results;
      return inProcess(
        () async => (await command.run())!,
        account: top.option(accountOptionName),
        json: top.flag('json'),
      );
    }

    Future<void> logIn(String email) async {
      loginAs = email;
      expect(await shorebird(['login']), equals(0));
    }

    /// The account the next command would use, or null.
    Future<String?> used({String? account}) =>
        inProcess(() async => auth.email, account: account);

    String said() => output.join('\n');

    Directory makeFolder(String path) =>
        Directory(p.join(root.path, path))..createSync(recursive: true);

    setUp(() {
      // Resolved, as choices are kept by a folder's real path.
      root = Directory(
        Directory.systemTemp.createTempSync().resolveSymbolicLinksSync(),
      );
      addTearDown(() => root.deleteSync(recursive: true));
      config = makeFolder('config');
      folder = makeFolder('home');
      environment = {};
      apiError = null;
      apiFindsNoUser = false;
      duringApiCall = () {};
      apisAsked = [];
      output = [];
      httpClient = MockHttpClient();
      when(
        () => httpClient.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((_) async => http.Response('', HttpStatus.ok));
      browser = MockBrowser();
      when(() => browser.canOpen).thenReturn(true);
      when(() => browser.open(any())).thenAnswer((_) async => true);
      logger = MockShorebirdLogger();
      when(() => logger.progress(any())).thenReturn(MockProgress());
      void record(Invocation invocation) =>
          output.add('${invocation.positionalArguments.first}');
      when(() => logger.info(any())).thenAnswer(record);
      when(() => logger.warn(any())).thenAnswer(record);
      when(() => logger.err(any())).thenAnswer(record);
      shorebirdEnv = MockShorebirdEnv();
      when(
        () => shorebirdEnv.authServiceUri,
      ).thenReturn(Uri.parse('https://auth.shorebird.dev'));
      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
      when(
        () => shorebirdEnv.hostedEnvironment,
      ).thenReturn(productionEnvironment);
    });

    test('with one account, whoami says nothing of accounts', () async {
      await logIn(personal);
      expect(await shorebird(['account']), equals(0));
      expect(said(), contains('Email:          $personal'));
      expect(said(), isNot(contains('Accounts on this machine')));
      await inProcess(logAccountInUse);
      expect(said(), isNot(contains('Using account')));
    });

    test('login adds an account and makes it active', () async {
      await logIn(work);
      await logIn(personal);

      expect(await shorebird(['account', 'list']), equals(0));
      expect(output, equals([work, '$personal  (active)']));
      expect(await used(), equals(personal));
    });

    test('account, and auth status, list the accounts', () async {
      await logIn(work);
      await logIn(personal);
      for (final args in [
        ['account'],
        ['auth', 'status'],
      ]) {
        expect(await shorebird(args), equals(0));
        expect(
          said(),
          endsWith('Accounts on this machine:\n$work\n$personal  (active)'),
        );
      }
    });

    test('login says when it changes the active account', () async {
      await logIn(work);
      expect(said(), isNot(contains('active account')));
      await logIn(personal);
      expect(
        said(),
        contains('$personal is now the active account, instead of $work.'),
      );
      await logIn(personal);
      expect(said(), isNot(contains('active account')));
    });

    test('a login that no longer works is named', () async {
      await logIn(work);
      final file = File(p.join(config.path, 'credentials-v2.json'));
      final login = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      when(
        () => httpClient.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer(
        (_) async => http.Response(
          jsonEncode({'error': 'invalid_grant'}),
          400,
          headers: {'content-type': 'application/json'},
        ),
      );
      for (final (refreshToken, message) in [
        ('rt $work', 'rejected your stored credentials for $work ('),
        (null, 'Your Shorebird login for $work has expired.'),
      ]) {
        file.writeAsStringSync(
          jsonEncode({...login, 'refreshToken': refreshToken, 'expiration': 0}),
        );
        await expectLater(
          inProcess(() => auth.accessToken()),
          throwsA(isA<ProcessExit>()),
        );
        expect(said(), contains(message));
      }
    });

    test('account add is another name for login', () async {
      await logIn(work);
      loginAs = personal;
      expect(await shorebird(['account', 'add']), equals(0));
      expect(await used(), equals(personal));
    });

    test('account list says when none is logged in', () async {
      expect(await shorebird(['account', 'list']), equals(0));
      expect(said(), contains('No accounts are logged in'));
    });

    test('account list learns the email of an old login', () async {
      File(
        p.join(config.path, 'credentials-v2.json'),
      ).writeAsStringSync(credentialsFor(work).toJson());
      expect(await shorebird(['account', 'list']), equals(0));
      expect(output, equals(['$work  (active)']));
      expect(await used(account: work), equals(work));
    });

    group('an old login with no email', () {
      late File primary;

      setUp(() {
        primary = File(p.join(config.path, 'credentials-v2.json'))
          ..writeAsStringSync(credentialsFor(work).toJson());
      });

      void answerRefreshWith(int status, Object body) =>
          when(
            () => httpClient.post(
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
            ),
          ).thenAnswer(
            (_) async => http.Response(
              jsonEncode(body),
              status,
              headers: {'content-type': 'application/json'},
            ),
          );

      test('is not stored twice by a login that names it', () async {
        environment = {shorebirdAccountEnvVar: work};
        expect(await used(), isNull);

        await logIn(work);

        await shorebird(['account', 'list']);
        expect(output, hasLength(1));
        await shorebird(['logout', work]);
        environment = {};
        expect(await used(), isNull);
        expect(primary.existsSync(), isFalse);
      });

      test('is found by the command the error suggests', () async {
        environment = {shorebirdAccountEnvVar: work};
        await inProcess(() async {
          expect(
            auth.unavailableCredentialsReason?.hint,
            contains('Run `shorebird account list`'),
          );
        });
        expect(await shorebird(['account', 'list']), equals(0));
        expect(said(), contains(work));
        expect(said(), isNot(contains('not logged in')));
        expect(await used(), equals(work));
      });

      test('can be switched to by name', () async {
        expect(await shorebird(['account', 'switch', work]), equals(0));
        expect(await used(account: work), equals(work));
      });

      test('is named by auth status', () async {
        expect(await shorebird(['auth', 'status']), equals(0));
        expect(await used(account: work), equals(work));
      });

      test('can be logged out by name', () async {
        expect(await shorebird(['logout', work]), equals(0));
        expect(said(), contains('logged out of $work'));
        expect(primary.existsSync(), isFalse);
      });

      test(
        'is not said to be logged out while nobody can say whose it is',
        () async {
          apiError = const SocketException('no route');
          expect(
            await shorebird(['logout', work]),
            equals(ExitCode.usage.code),
          );
          expect(
            said(),
            allOf(
              contains('Could not find out whose login'),
              contains(unknownAccount),
              contains('shorebird logout --all'),
              isNot(contains('is not logged in')),
            ),
          );
          expect(primary.existsSync(), isTrue);
        },
      );

      test('in a legacy file is found by name', () async {
        primary.deleteSync();
        final legacy = File(p.join(config.path, 'credentials.json'))
          ..writeAsStringSync(
            jsonEncode({
              'accessToken': {
                'data': 'at $work',
                'expiry': DateTime.now()
                    .add(const Duration(minutes: 10))
                    .toUtc()
                    .toIso8601String(),
              },
              'refreshToken': 'rt $work',
            }),
          );
        environment = {shorebirdAccountEnvVar: work};
        expect(await shorebird(['account', 'list']), equals(0));
        expect(legacy.existsSync(), isFalse);
        expect(await used(), equals(work));
      });

      group('in a project with a server of its own', () {
        final projectServer = Uri.parse('https://api.example.com');

        setUp(() {
          when(() => shorebirdEnv.hostedUri).thenReturn(projectServer);
          when(() => shorebirdEnv.hostedEnvironment).thenReturn(null);
        });

        for (final args in [
          ['account'],
          ['account', 'list'],
          ['account', 'switch', work],
          ['logout', work],
          ['auth', 'status'],
        ]) {
          test('is named by Shorebird for ${args.join(' ')}', () async {
            expect(await shorebird(args), equals(0));
            expect(apisAsked, equals([Uri.parse('https://api.shorebird.dev')]));
          });
        }

        test('is named by Shorebird, and does not stop a login', () async {
          await logIn(personal);
          expect(
            apisAsked,
            // The second is the new login.
            equals([Uri.parse('https://api.shorebird.dev'), projectServer]),
          );
          await shorebird(['account', 'list']);
          expect(output, equals([work, '$personal  (active)']));
        });
      });

      test('is asked about at the dev API when the dev auth service issued '
          'it', () async {
        when(
          () => shorebirdEnv.authServiceUri,
        ).thenReturn(Uri.parse(devAuthServiceUrl));
        File(
          p.join(config.path, 'credentials-v2-auth-dev.shorebird.dev.json'),
        ).writeAsStringSync(
          oauth2.Credentials('at $work', scopes: ['api']).toJson(),
        );
        await shorebird(['account', 'list']);
        expect(apisAsked, equals([Uri.parse(devHostedUrl)]));
      });

      test('is asked about nowhere when another auth service issued '
          'it', () async {
        when(
          () => shorebirdEnv.authServiceUri,
        ).thenReturn(Uri.parse('https://auth.example.com'));
        File(
          p.join(config.path, 'credentials-v2-auth.example.com.json'),
        ).writeAsStringSync(
          oauth2.Credentials('at $work', scopes: ['api']).toJson(),
        );
        await shorebird(['account', 'list']);
        expect(said(), contains(unknownAccount));
        expect(apisAsked, isEmpty);
        loginAs = personal;
        expect(await shorebird(['login']), equals(ExitCode.tempFail.code));
        expect(apisAsked, isEmpty);
      });

      test('stops a login while nobody can say whose it is', () async {
        apiError = const SocketException('no route');
        answerRefreshWith(503, {});
        loginAs = personal;
        expect(await shorebird(['login']), equals(ExitCode.tempFail.code));
        expect(primary.existsSync(), isTrue);

        await shorebird(['account', 'list']);
        expect(said(), contains(unknownAccount));
        expect(
          await shorebird(['account', 'switch', work]),
          equals(ExitCode.usage.code),
        );
        expect(said(), contains('Could not find out whose login'));
      });

      test('is left alone when another process stored a login there '
          'meanwhile', () async {
        for (final error in [null, const SocketException('no route')]) {
          apiError = error;
          answerRefreshWith(400, {'error': 'invalid_grant'});
          primary.writeAsStringSync(credentialsFor(work).toJson());
          final newer = oauth2.Credentials(
            'at newer',
            refreshToken: 'rt newer',
            scopes: ['api'],
          ).toJson();
          duringApiCall = () => primary.writeAsStringSync(newer);
          await inProcess(() => auth.nameStoredLogins(dropRejected: true));
          expect(primary.readAsStringSync(), equals(newer));
        }
      });

      test('is kept when the API finds no user', () async {
        apiFindsNoUser = true;
        // Even if the auth service would say it no longer works.
        answerRefreshWith(400, {'error': 'invalid_grant'});
        loginAs = personal;
        expect(await shorebird(['login']), equals(ExitCode.tempFail.code));
        expect(primary.existsSync(), isTrue);
      });

      test('is not refreshed when its email cannot be saved', () async {
        // Where the file to replace it with would go.
        Directory('${primary.path}.$pid.tmp').createSync();
        await shorebird(['account', 'list']);
        verifyNever(
          () => httpClient.post(
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        );
        expect(primary.readAsStringSync(), contains('rt $work'));
      });

      test('is kept when it still refreshes', () async {
        apiError = const SocketException('no route');
        answerRefreshWith(200, {
          'access_token': 'at $work',
          'refresh_token': 'rt rotated',
          'token_type': 'Bearer',
        });
        loginAs = personal;
        expect(await shorebird(['login']), equals(ExitCode.tempFail.code));
        expect(primary.readAsStringSync(), contains('rt rotated'));
      });

      test('that no longer works is replaced by a login', () async {
        apiError = oauth2.AuthorizationException('invalid_grant', null, null);
        answerRefreshWith(400, {'error': 'invalid_grant'});
        // Listing does not delete it.
        await shorebird(['account', 'list']);
        expect(primary.existsSync(), isTrue);
        await inProcess(() => auth.nameStoredLogins(dropRejected: true));
        expect(primary.existsSync(), isFalse);

        // So is one that expired with nothing to refresh it.
        primary.writeAsStringSync(
          oauth2.Credentials(
            'at $work',
            tokenEndpoint: Uri.parse('https://auth.shorebird.dev/token'),
            scopes: ['api'],
            expiration: DateTime(2020),
          ).toJson(),
        );
        await inProcess(() => auth.nameStoredLogins(dropRejected: true));
        expect(primary.existsSync(), isFalse);
      });
    });

    test('account list --json', () async {
      await logIn(work);
      await logIn(personal);
      environment = {shorebirdAccountEnvVar: work};
      final (:exitCode, :json) = await captureJson(
        () => shorebird(['account', 'list', '--json']),
      );
      expect(exitCode, equals(0));
      expect(json['data'], {
        'accounts': [
          {'email': work, 'active': false, 'used_here': true},
          {'email': personal, 'active': true, 'used_here': false},
        ],
      });
    });

    group('account switch', () {
      setUp(() async {
        await logIn(work);
        await logIn(personal);
      });

      test('with exactly two, changes to the other', () async {
        expect(await shorebird(['account', 'switch']), equals(0));
        expect(said(), contains('Switched to $work.'));
        expect(await used(), equals(work));
      });

      test('use is another name for it, whatever the case', () async {
        expect(
          await shorebird(['account', 'use', work.toUpperCase()]),
          equals(0),
        );
        expect(await used(), equals(work));
      });

      test('takes the email as --account', () async {
        expect(
          await shorebird(['account', 'switch', '--account', personal]),
          equals(0),
        );
        expect(await used(), equals(personal));
      });

      test('with more than two, needs the email', () async {
        await logIn(other);
        expect(
          await shorebird(['account', 'switch']),
          equals(ExitCode.usage.code),
        );
        expect(said(), allOf(contains(work), contains(personal)));
        expect(await used(), equals(other));
      });

      test('with one, says there is no other', () async {
        await shorebird(['logout']);
        expect(
          await shorebird(['account', 'switch']),
          equals(ExitCode.usage.code),
        );
        expect(said(), contains('no other account'));
      });

      test('refuses an account that is not logged in', () async {
        expect(
          await shorebird(['account', 'switch', other]),
          equals(ExitCode.usage.code),
        );
        expect(said(), contains('$other is not logged in'));
        expect(await used(), equals(personal));
      });

      for (final args in [
        [work, personal],
        ['--local'],
        ['--unset'],
        ['--local', '--unset', work],
      ]) {
        test('refuses ${args.join(' ')}', () {
          expect(
            shorebird(['account', 'switch', ...args]),
            throwsA(isA<Exception>()),
          );
        });
      }

      test('says when an API key or SHOREBIRD_ACCOUNT still wins', () async {
        environment = {shorebirdTokenEnvVar: 'sb_api_key'};
        expect(await shorebird(['account', 'switch', work]), equals(0));
        expect(said(), contains('SHOREBIRD_TOKEN is set'));

        environment = {shorebirdAccountEnvVar: personal};
        expect(await shorebird(['account', 'switch', work]), equals(0));
        expect(said(), contains('SHOREBIRD_ACCOUNT is set to $personal'));
      });

      group('--local', () {
        late Directory acme;
        late Directory app;

        setUp(() async {
          acme = makeFolder('acme');
          app = makeFolder('acme/app');
          folder = acme;
          expect(
            await shorebird(['account', 'switch', work, '--local']),
            equals(0),
          );
        });

        test('applies there and below, and nowhere else', () async {
          expect(said(), contains('Commands in ${acme.path} now use $work.'));
          expect(await used(), equals(work));
          folder = app;
          expect(await used(), equals(work));
          folder = makeFolder('elsewhere');
          expect(await used(), equals(personal));
        });

        test('is shown by account list', () async {
          await shorebird(['account', 'list']);
          expect(
            output,
            equals([
              '$work  (used here, chosen for ${acme.path})',
              '$personal  (active)',
            ]),
          );
        });

        test('--json says which folder', () async {
          final (:exitCode, :json) = await captureJson(
            () => shorebird(['account', 'use', work, '--local', '--json']),
          );
          expect(exitCode, equals(0));
          expect(json['data'], {'email': work, 'folder': acme.path});
        });

        test('--unset forgets it', () async {
          expect(
            await shorebird(['account', 'switch', '--local', '--unset']),
            equals(0),
          );
          expect(said(), contains('Forgot $work'));
          expect(await used(), equals(personal));

          await shorebird(['account', 'switch', '--local', '--unset']);
          expect(said(), contains('No account was chosen for this folder.'));
        });

        test('--unset says when SHOREBIRD_ACCOUNT still wins', () async {
          environment = {shorebirdAccountEnvVar: work};
          await shorebird(['account', 'switch', '--local', '--unset']);
          expect(said(), contains('SHOREBIRD_ACCOUNT is set to $work'));
        });

        test('--unset below it says where it was made', () async {
          folder = app;
          final (:exitCode, :json) = await captureJson(
            () => shorebird([
              'account',
              'switch',
              '--local',
              '--unset',
              '--json',
            ]),
          );
          expect(exitCode, equals(0));
          expect(json['data'], {'email': work, 'folder': acme.path});
          expect(
            said(),
            allOf(
              contains('No account was chosen for this folder itself'),
              contains('chosen for ${acme.path}'),
            ),
          );
        });

        test('--unset uncovers the choice above', () async {
          folder = app;
          await shorebird(['account', 'switch', personal, '--local']);
          expect(await used(), equals(personal));
          await shorebird(['account', 'switch', '--local', '--unset']);
          expect(said(), contains('Forgot $personal for this folder'));
          expect(await used(), equals(work));
        });

        test('does not apply in a folder that was deleted', () async {
          folder = null;
          expect(await used(), equals(personal));
          expect(await shorebird(['account', 'list']), equals(0));
          expect(output, equals([work, '$personal  (active)']));
        });

        test('login and switch say that it still applies', () async {
          final still = 'still use $work, chosen for ${acme.path}';
          await logIn(other);
          expect(said(), contains(still));
          await shorebird(['account', 'switch', personal]);
          expect(said(), contains(still));
          expect(await used(), equals(work));
        });

        test('gives way to SHOREBIRD_ACCOUNT, and that to --account', () async {
          await logIn(other);
          environment = {shorebirdAccountEnvVar: personal};
          expect(await used(), equals(personal));
          expect(await used(account: other), equals(other));
          environment = {shorebirdAccountEnvVar: ' '};
          expect(await used(), equals(work));
        });

        test('release and patch say which account and why', () async {
          await inProcess(logAccountInUse);
          expect(
            said(),
            endsWith('👤 Using account $work (chosen for ${acme.path})'),
          );
          folder = root;
          await inProcess(logAccountInUse);
          expect(said(), endsWith('👤 Using account $personal'));
          output.clear();
          environment = {shorebirdTokenEnvVar: 'sb_api_key'};
          await inProcess(logAccountInUse);
          expect(output, isEmpty);
        });

        test('is forgotten when its account logs out', () async {
          expect(await shorebird(['logout', work]), equals(0));
          expect(said(), contains('logged out of $work'));
          expect(said(), contains('$personal is still logged in'));
          expect(await used(), equals(personal));
        });
      });
    });

    group('a named account', () {
      setUp(() async {
        await logIn(work);
        await logIn(personal);
      });

      test('that is not logged in is an error, never another', () async {
        for (final (env, account, by) in [
          (<String, String>{}, other, '--account'),
          ({shorebirdAccountEnvVar: other}, null, 'SHOREBIRD_ACCOUNT'),
        ]) {
          environment = env;
          output.clear();
          final result = await inProcess(
            () =>
                (ShorebirdCliCommandRunner()
                            .commands['account']!
                            .subcommands['whoami']!
                        as ShorebirdCommand)
                    .requireSignIn(),
            account: account,
          );
          expect(result, equals(ExitCode.noUser.code));
          expect(said(), contains('$other, the Shorebird account chosen with'));
          expect(said(), contains(by));
          expect(said(), contains('shorebird login'));
        }
      });

      test('does not stop a login or a list', () async {
        environment = {shorebirdAccountEnvVar: other};
        expect(await shorebird(['account', 'list']), equals(0));
        expect(said(), contains('$other, the Shorebird account chosen with'));
        await logIn(other);
        expect(await used(), equals(other));
      });

      test('with --account is refused beside an API key or OIDC', () async {
        for (final (env, hint) in [
          ({shorebirdTokenEnvVar: 'sb_api_key'}, 'Unset SHOREBIRD_TOKEN'),
          (
            {
              actionsIdTokenRequestUrlEnvVar: 'https://example.com/?v=1',
              actionsIdTokenRequestTokenEnvVar: 'token',
              shorebirdProjectIdEnvVar: '42',
            },
            'Unset SHOREBIRD_PROJECT_ID',
          ),
        ]) {
          environment = env;
          await expectLater(
            used(account: work),
            throwsA(
              isA<CommandError>().having((e) => e.hint, 'hint', contains(hint)),
            ),
          );
          environment = {...env, shorebirdAccountEnvVar: work};
          expect(await inProcess(() async => auth.isAuthenticated), isTrue);
          await shorebird(['account', 'list']);
          expect(
            said(),
            contains('not ${env.length == 1 ? '' : 'with '}the accounts'),
          );
        }
      });

      test('cannot be empty', () {
        expect(used(account: ''), throwsA(isA<CommandError>()));
      });
    });

    group('logout', () {
      setUp(() async {
        await logIn(work);
        await logIn(personal);
        await logIn(other);
      });

      List<Object?> revoked() => verify(
        () => httpClient.post(
          any(),
          headers: any(named: 'headers'),
          body: captureAny(named: 'body'),
        ),
      ).captured.map((body) => (body as Map)['token']).toList();

      test('of the one used here asks which to use next', () async {
        expect(await shorebird(['logout']), equals(0));
        expect(revoked(), equals(['rt $other']));
        expect(
          said(),
          allOf(
            contains('You are now logged out of $other.'),
            contains('account switch <email>` to choose one: $work, $personal'),
          ),
        );
        expect(await used(), isNull);

        // None is used here now, so which one is not clear.
        expect(await shorebird(['logout']), equals(ExitCode.usage.code));
        expect(said(), contains('$work, $personal'));
      });

      test('of a named one leaves the others', () async {
        expect(await shorebird(['logout', work]), equals(0));
        expect(revoked(), equals(['rt $work']));
        expect(
          said(),
          contains('$other is still logged in, and commands here use it.'),
        );
        expect(await used(), equals(other));
      });

      test('names the account SHOREBIRD_ACCOUNT keeps in use', () async {
        environment = {shorebirdAccountEnvVar: personal};
        expect(await shorebird(['logout', work]), equals(0));
        expect(
          said(),
          contains('$personal is still logged in, and commands here use it.'),
        );
      });

      test('with --account logs out that one', () async {
        expect(await shorebird(['logout', '--account', work]), equals(0));
        expect(revoked(), equals(['rt $work']));
      });

      test('with an API key set names the one logged out', () async {
        environment = {shorebirdTokenEnvVar: 'sb_api_key'};
        expect(await shorebird(['logout']), equals(0));
        expect(said(), contains('logged out of $other'));
        expect(said(), contains('SHOREBIRD_TOKEN is set'));
      });

      test('refuses one that is not logged in', () async {
        expect(
          await shorebird(['logout', 'kim@acme.com']),
          equals(ExitCode.usage.code),
        );
        expect(said(), contains('kim@acme.com is not logged in'));
      });

      test('--all logs out every one, then opens the console', () async {
        folder = makeFolder('acme');
        await shorebird(['account', 'switch', work, '--local']);
        expect(await shorebird(['logout', '--all']), equals(0));
        expect(
          revoked(),
          unorderedEquals(['rt $work', 'rt $personal', 'rt $other']),
        );
        expect(
          config.listSync(recursive: true).whereType<File>().toList(),
          isEmpty,
        );
        verify(
          () =>
              browser.open(Uri.parse('https://console.shorebird.dev/account')),
        ).called(1);
      });

      for (final args in [
        [work, personal],
        ['--all', work],
      ]) {
        test('refuses ${args.join(' ')}', () {
          expect(shorebird(['logout', ...args]), throwsA(isA<Exception>()));
        });
      }
    });

    test('login says when it was not as the account asked for', () async {
      loginAs = personal;
      expect(await shorebird(['login', '--account', work]), equals(0));
      expect(said(), contains('You asked for $work, but logged in as'));
    });

    test('a damaged or unreadable index is said, not crashed on', () async {
      await logIn(work);
      await logIn(personal);
      final index = File(
        p.join(config.path, 'accounts', 'auth.shorebird.dev.json'),
      )..writeAsStringSync('{');
      expect(await shorebird(['account', 'switch', work]), equals(0));
      expect(said(), contains('chosen for folders on this machine could not'));
      expect(await used(), equals(work));

      Process.runSync('chmod', ['000', index.path]);
      expect(await shorebird(['account', 'list']), equals(0));
      expect(said(), contains('Could not read your Shorebird accounts'));
      for (final args in [
        [work],
        [work, '--local'],
        ['--local', '--unset'],
      ]) {
        await expectLater(
          shorebird(['account', 'switch', ...args]),
          throwsA(isA<CommandError>()),
        );
      }
      expect(await shorebird(['logout', work]), equals(0));
      expect(said(), contains('Could not forget the choices made for $work'));
    }, testOn: '!windows');

    test('logout --all revokes a login stored while it runs, and a legacy '
        'one', () async {
      await logIn(work);
      await logIn(personal);
      File(p.join(config.path, 'credentials.json')).writeAsStringSync(
        jsonEncode({
          'accessToken': {'data': 'x', 'expiry': '2027-01-01T00:00:00Z'},
          'refreshToken': 'rt legacy',
        }),
      );
      final revoked = <Object?>[];
      when(
        () => httpClient.post(
          any(),
          headers: any(named: 'headers'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((invocation) async {
        revoked.add((invocation.namedArguments[#body] as Map)['token']);
        if (revoked.length == 1) {
          File(
            p.join(config.path, 'credentials-v2.json'),
          ).writeAsStringSync(credentialsFor(other).toJson());
        }
        return http.Response('', HttpStatus.ok);
      });
      expect(await shorebird(['logout', '--all']), equals(0));
      expect(
        revoked,
        unorderedEquals([
          'rt $work',
          'rt $personal',
          'rt $other',
          'rt legacy',
        ]),
      );
      expect(config.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('logout --all removes logins that cannot be read', () async {
      for (final name in ['credentials-v2.json', 'credentials.json']) {
        File(p.join(config.path, name)).writeAsBytesSync([0xff, 0xfe]);
      }
      expect(await shorebird(['logout', '--all']), equals(0));
      expect(said(), contains('You are already logged out.'));
      expect(config.listSync(), isEmpty);
    });
  });
}

import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oauth2/oauth2.dart' as oauth2;
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/app_access.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/releases/releases_list_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/server_notices.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../matchers.dart';
import '../mocks.dart';

/// Runs app commands against a real [Auth], its files, and a stand-in for the
/// server that knows which account each access token belongs to.
void main() {
  useTempWorkingDirectory();

  const personal = 'sam@personal.dev';
  const work = 'sam@acme.com';
  const appId = '8c1e';
  const notFound = 'App not found for id $appId.';

  late Directory config;
  late Map<String, String> environment;
  late Uri? hostedUri;
  late ShorebirdLogger logger;
  late List<String> output;

  /// Who can see the app, and whose login the auth service rejects.
  late Set<String> members;
  late Set<String> rejected;

  /// The role refusal the releases of the app are answered with, if any.
  late bool roleIsTooLow;
  late List<http.Request> requests;
  late void Function() duringRefresh;

  String tokenOf(http.BaseRequest request) =>
      request.headers['authorization']!.split(' ').last;

  List<String> askedAs({String? path}) => [
    for (final request in requests)
      if (request.url.path.startsWith('/api/v1/apps') &&
          (path == null || request.url.path == path))
        tokenOf(request),
  ];

  http.Response answer(int status, Object body) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  Future<http.Response> server(http.Request request) async {
    requests.add(request);
    if (request.url.host == 'auth.shorebird.dev') {
      final email = request.bodyFields['refresh_token']!.split('/').last;
      duringRefresh();
      if (rejected.contains(email)) {
        return answer(400, {'error': 'invalid_grant'});
      }
      return answer(200, {
        'access_token': 'new/$email',
        'refresh_token': 'new-refresh/$email',
        'token_type': 'bearer',
        'expires_in': 900,
      });
    }
    final email = tokenOf(request).split('/').last;
    if (!members.contains(email)) {
      return answer(404, {'code': 'app_not_found', 'message': notFound});
    }
    if (request.url.path.endsWith('/releases')) {
      return roleIsTooLow
          ? answer(403, {
              'code': 'app_permissions_insufficient_permissions',
              'message': 'Insufficient permissions.',
            })
          : answer(404, {'code': 'other', 'message': 'Something else.'});
    }
    return answer(
      200,
      AppMetadata(
        appId: appId,
        displayName: 'Acme',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ).toJson(),
    );
  }

  /// Stores a login for [email], in the file the first login is in or in one
  /// added beside it.
  File store(String email, {bool isFirst = false, bool hasExpired = false}) {
    final credentials = oauth2.Credentials(
      'old/$email',
      refreshToken: 'refresh/$email',
      tokenEndpoint: Uri.parse('https://auth.shorebird.dev/token'),
      scopes: ['api'],
      expiration: DateTime.now().add(Duration(minutes: hasExpired ? -10 : 10)),
    );
    return File(
        isFirst
            ? p.join(config.path, 'credentials-v2.json')
            : p.join(config.path, 'accounts', 'auth.shorebird.dev', 'x.json'),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          ...jsonDecode(credentials.toJson()) as Map<String, Object?>,
          'email': email,
        }),
      );
  }

  Future<T> run<T>(
    Future<T> Function() body, {
    String? account,
    bool json = false,
  }) {
    final client = MockClient(server);
    final access = AppAccess();
    final shorebirdEnv = MockShorebirdEnv();
    when(() => shorebirdEnv.hostedUri).thenReturn(hostedUri);
    // By host alone, as the real one does.
    when(() => shorebirdEnv.hostedEnvironment).thenReturn(
      hostedUri == null || hostedUri!.host == 'api.shorebird.dev'
          ? productionEnvironment
          : null,
    );
    when(
      () => shorebirdEnv.authServiceUri,
    ).thenReturn(Uri.parse('https://auth.shorebird.dev'));
    return runScoped(
      body,
      values: {
        accountOptionRef.overrideWith(() => account),
        appAccessRef.overrideWith(() => access),
        authRef.overrideWith(
          () => Auth(
            credentialsDir: config.path,
            httpClient: client,
            attemptHttpClient: client,
          ),
        ),
        codePushClientWrapperRef.overrideWith(buildCodePushClientWrapper),
        isJsonModeRef.overrideWith(() => json),
        loggerRef.overrideWith(() => logger),
        platformRef.overrideWith(
          () => TestNativePlatform(environment: environment),
        ),
        serverNoticesRef.overrideWith(ServerNotices.new),
        shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        shorebirdValidatorRef.overrideWith(ShorebirdValidator.new),
      },
    );
  }

  /// Logs in to both accounts, with [personal] the active one. Returns their
  /// files.
  Future<({File personal, File work})> logInToBoth({
    bool workHasExpired = false,
  }) async {
    final files = (
      personal: store(personal, isFirst: true),
      work: store(work, hasExpired: workHasExpired),
    );
    await run(() async => auth.switchAccount(personal));
    return files;
  }

  Future<CommandError> getAppError({String? account}) async {
    try {
      await run(
        () => codePushClientWrapper.getApp(appId: appId),
        account: account,
      );
    } on CommandError catch (error) {
      return error;
    }
    fail('The app was found.');
  }

  setUp(() {
    config = Directory.systemTemp.createTempSync();
    addTearDown(() => config.deleteSync(recursive: true));
    environment = {};
    hostedUri = null;
    members = {work};
    rejected = {};
    roleIsTooLow = false;
    requests = [];
    duringRefresh = () {};
    output = [];
    logger = MockShorebirdLogger();
    final progress = MockProgress();
    void record(Invocation invocation) =>
        output.add('${invocation.positionalArguments.first}');
    when(() => progress.fail(any())).thenAnswer(record);
    when(() => logger.progress(any())).thenReturn(progress);
    when(() => logger.info(any())).thenAnswer(record);
    when(() => logger.err(any())).thenAnswer(record);
    when(() => logger.warn(any())).thenAnswer(record);
  });

  group('an app that is not found', () {
    test('names the account, and another that can see it', () async {
      await logInToBoth();
      final error = await getAppError();
      expect(
        error.message,
        'Could not find app with id: "$appId". It may not exist, or '
        '$personal may not have access to it.',
      );
      expect(
        error.hint,
        '$work, also logged in on this machine, can see it. To use it for '
        'this folder:\n  shorebird account switch $work --local',
      );
    });

    test('keeps the usual hint when no other account can see it', () async {
      members = {};
      await logInToBoth();
      final error = await getAppError();
      expect(error.message, contains(personal));
      expect(error.hint, contains('shorebird apps list'));
      expect(askedAs(), ['old/$personal', 'old/$work']);
    });

    test('says how to use the other account where one was named', () async {
      await logInToBoth();
      expect(
        (await getAppError(account: personal)).hint,
        endsWith('can see it. To use it, pass --account $work.'),
      );
      environment = {shorebirdAccountEnvVar: personal};
      expect(
        (await getAppError()).hint,
        endsWith('can see it. To use it, set SHOREBIRD_ACCOUNT to $work.'),
      );
    });

    test('names an API key, and does not ask as the accounts', () async {
      environment = {shorebirdTokenEnvVar: 'sb_api_key'};
      store(work, isFirst: true);
      final error = await getAppError();
      expect(
        error.message,
        contains('the API key in SHOREBIRD_TOKEN may not have access'),
      );
      expect(error.hint, contains('shorebird apps list'));
      expect(askedAs(), ['sb_api_key']);
    });

    test('sends no other login to a server that is not ours', () async {
      hostedUri = Uri.parse('https://example.com');
      await logInToBoth();
      expect((await getAppError()).hint, contains('shorebird apps list'));
      expect(askedAs(), ['old/$personal']);
    });
  });

  test(
    'the accounts are not asked where GitHub Actions OIDC is used',
    () async {
      final auth = MockAuth();
      when(
        () => auth.credentialKind,
      ).thenReturn(CredentialKind.gitHubActionsOidc);
      final refusal = await runScoped(
        () => AppAccess().check(appId),
        values: {authRef.overrideWith(() => auth)},
      );
      expect(refusal.account, contains('GitHub Actions OIDC'));
      expect(refusal.otherAccount, isNull);
      verifyNever(() => auth.findOtherAccountFor(appId: any(named: 'appId')));
    },
  );

  group("another account's login", () {
    test('is sent only to the https address of our server', () async {
      hostedUri = Uri.parse('http://api.shorebird.dev:8080');
      await logInToBoth();
      await getAppError();
      final request = requests.singleWhere(
        (request) => tokenOf(request) == 'old/$work',
      );
      expect(request.url.origin, 'https://api.shorebird.dev');
    });

    test('is not one for the account in use in another file', () async {
      store(personal, isFirst: true);
      store(personal.toUpperCase());
      await run(() async => auth.switchAccount(personal));
      await getAppError();
      expect(askedAs(), ['old/$personal']);
    });

    test('that changes while it is refreshed is left as it is', () async {
      final files = await logInToBoth(workHasExpired: true);
      final before = files.work.readAsStringSync();
      for (final now in [
        before.replaceAll(work, 'someone@else.dev'),
        before.replaceAll('old/', 'newer/'),
      ]) {
        files.work.writeAsStringSync(before);
        duringRefresh = () => files.work.writeAsStringSync(now);
        await getAppError();
        expect(files.work.readAsStringSync(), now);
      }
    });

    test('that cannot be saved once refreshed is named in a warning', () async {
      final files = await logInToBoth(workHasExpired: true);
      // A directory where the new login is first written.
      Directory('${files.work.path}.$pid.tmp').createSync();
      await getAppError();
      expect(
        output,
        contains(startsWith('Could not save the refreshed login of $work')),
      );
    });

    test('is refreshed in its own file', () async {
      final files = await logInToBoth(workHasExpired: true);
      final before = files.personal.readAsStringSync();
      expect((await getAppError()).hint, startsWith(work));
      expect(files.personal.readAsStringSync(), before);
      expect(
        jsonDecode(files.work.readAsStringSync()),
        allOf(
          containsPair('accessToken', 'new/$work'),
          containsPair('refreshToken', 'new-refresh/$work'),
          containsPair('email', work),
        ),
      );
    });

    test('that no longer works leaves the original error', () async {
      rejected = {work};
      final files = await logInToBoth(workHasExpired: true);
      final before = files.work.readAsStringSync();
      final error = await getAppError();
      expect(error.hint, contains('shorebird apps list'));
      expect('${error.message} ${error.hint}', isNot(contains(work)));
      expect(files.work.readAsStringSync(), before);
    });
  });

  test('a server that is not ours cannot say whose login it is', () async {
    hostedUri = Uri.parse('https://example.com');
    final file = store(personal, isFirst: true);
    final login = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
      ..remove('email');
    file.writeAsStringSync(jsonEncode(login));
    expect((await getAppError()).message, contains('or your account may not'));
    expect(requests.map((request) => request.url.path), [
      '/api/v1/apps/$appId',
    ]);
  });

  test('a refusal at a path that is not text is passed on', () async {
    final client = AppAccess().watch(
      MockClient((_) async => http.Response('no', HttpStatus.notFound)),
    );
    addTearDown(client.close);
    for (final path in ['apps/%FF', 'apps', 'apps/$appId']) {
      final url = Uri.parse('https://api.shorebird.dev/api/v1/$path');
      expect((await client.get(url)).body, 'no');
    }
  });

  group('a command refused an app', () {
    Future<int> listReleases({bool json = false}) {
      final command = ReleasesListCommand();
      command.testArgResults = command.argParser.parse(['--app-id', appId]);
      return run(() async => command.run(), json: json);
    }

    test('says who was refused, and who can see it', () async {
      await logInToBoth();
      await expectLater(listReleases(), exitsWithCode(ExitCode.software));
      expect(output, [
        notFound,
        'Error code: app_not_found',
        '''
Tried as $personal.
$work, also logged in on this machine, can see it. To use it for this folder:
  shorebird account switch $work --local''',
      ]);
    });

    test('says so in the --json hint', () async {
      await logInToBoth();
      final envelope = await captureJson(() => listReleases(json: true));
      expect(
        envelope.json['error'],
        allOf(
          containsPair('api_code', 'app_not_found'),
          containsPair(
            'hint',
            allOf(startsWith('Tried as $personal.'), contains(work)),
          ),
        ),
      );
    });

    test('names the account when its role is too low', () async {
      members = {personal};
      roleIsTooLow = true;
      await logInToBoth();
      await expectLater(listReleases(), exitsWithCode(ExitCode.software));
      expect(output.last, 'Tried as $personal.');
    });

    test('does not say that another role is enough', () async {
      members = {personal, work};
      roleIsTooLow = true;
      await logInToBoth();
      await expectLater(listReleases(), exitsWithCode(ExitCode.software));
      expect(
        output.last,
        startsWith(
          'Tried as $personal.\n$work, also logged in on this machine, can '
          'see the app too, and may have another role. To use it ',
        ),
      );
    });

    test('asks once for requests refused together', () async {
      await logInToBoth(workHasExpired: true);
      await run(
        () => Future.wait([
          for (var i = 0; i < 2; i++)
            expectLater(
              codePushClientWrapper.getReleases(appId: appId),
              exitsWithCode(ExitCode.software),
            ),
        ]),
      );
      expect(askedAs(path: '/api/v1/apps/$appId'), ['new/$work']);
    });

    test('says nothing of accounts for any other error', () async {
      members = {personal, work};
      await logInToBoth();
      await expectLater(listReleases(), exitsWithCode(ExitCode.software));
      expect(output, ['Something else.', 'Error code: other']);
      expect(askedAs(), ['old/$personal']);
    });
  });
}

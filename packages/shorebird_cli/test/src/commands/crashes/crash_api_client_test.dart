// cspell:words symbolicated vmcode

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_api_client.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/server_notices.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import '../../fakes.dart';
import '../../helpers.dart';
import '../../mocks.dart';

void main() {
  useTempWorkingDirectory();

  group(CrashApiClient, () {
    const appId = 'test-app-id';
    const groupJson = {
      'id': 55,
      'release_id': 7,
      'release_version': '1.2.3+4',
      'platform': 'ios',
      'patch_number': 1,
      'signature': 'sig-native',
      'title': 'SIGSEGV in libapp',
      'exception_class_id': null,
      'frames': [
        {'image_kind': 'release', 'pc_offset': 8192, 'symbol': '_crashHere'},
      ],
      'event_count': 2,
      'first_seen_at': '2026-12-09T01:00:00.000Z',
      'last_seen_at': '2026-12-10T02:00:00.000Z',
    };

    late Auth auth;
    late http.Client httpClient;
    late CodePushClientWrapper wrapper;
    late CrashApiClient client;
    late http.BaseRequest captured;

    void stubJson(
      Object body, {
      int statusCode = HttpStatus.ok,
      Map<String, String> headers = const {},
    }) {
      when(() => httpClient.send(any())).thenAnswer((invocation) async {
        captured = invocation.positionalArguments.first as http.BaseRequest;
        return http.StreamedResponse(
          Stream.value(utf8.encode(json.encode(body))),
          statusCode,
          headers: headers,
        );
      });
    }

    R runWithOverrides<R>(R Function() body) => runScoped(
      body,
      values: {codePushClientWrapperRef.overrideWith(() => wrapper)},
    );

    setUpAll(() => registerFallbackValue(FakeBaseRequest()));

    setUp(() {
      auth = MockAuth();
      httpClient = MockHttpClient();
      when(() => auth.client).thenReturn(httpClient);
      wrapper = CodePushClientWrapper(
        codePushClient: CodePushClient(
          httpClient: httpClient,
          hostedUri: Uri.parse('https://api.shorebird.dev'),
        ),
      );
      client = const CrashApiClient();
    });

    group('getSummary', () {
      test('parses full summary and forwards query parameters', () async {
        const payload = {
          'total_events': 42,
          'group_count': 3,
          'symbolicated_events': 40,
          'launch_count': 10000,
          'crash_rate_basis_points': 42,
          'last_crash_at': '2026-12-10T12:00:00.000Z',
          'cap_status': {
            'daily_count': 12,
            'daily_cap': 1000,
            'monthly_count': 42,
            'monthly_cap': 10000,
            'is_daily_cap_reached': false,
            'is_monthly_cap_reached': false,
            'is_cap_reached': false,
          },
        };
        stubJson(payload);

        final summary = await runWithOverrides(
          () => client.getSummary(
            appId: appId,
            releaseId: 7,
            platform: 'ios',
            since: DateTime.utc(2026, 12),
          ),
        );

        expect(
          captured.url.path,
          equals('/api/v1/apps/$appId/crashes/summary'),
        );
        expect(captured.url.queryParameters, {
          'release_id': '7',
          'platform': 'ios',
          'since': '2026-12-01T00:00:00.000Z',
        });
        expect(summary.toJson(), equals(payload));
      });

      test('parses summary with null optional fields', () async {
        stubJson({
          'total_events': 0,
          'group_count': 0,
          'symbolicated_events': 0,
          'launch_count': 0,
        });

        final summary = await runWithOverrides(
          () => client.getSummary(appId: appId),
        );
        expect(summary.crashRateBasisPoints, isNull);
        expect(summary.lastCrashAt, isNull);
        expect(summary.capStatus, isNull);
      });
    });

    group('getGroups', () {
      test(
        'parses groups page and forwards filter and cursor params',
        () async {
          const payload = {
            'groups': [groupJson],
            'next_cursor': 'cursor-2',
          };
          stubJson(payload);

          final page = await runWithOverrides(
            () => client.getGroups(
              appId: appId,
              releaseId: 7,
              platform: 'ios',
              patchNumber: 1,
              perPage: 25,
              cursor: 'cursor-1',
            ),
          );

          expect(
            captured.url.path,
            equals('/api/v1/apps/$appId/crashes/groups'),
          );
          expect(captured.url.queryParameters, {
            'release_id': '7',
            'platform': 'ios',
            'patch_number': '1',
            'per_page': '25',
            'cursor': 'cursor-1',
          });
          expect(page.toJson(), equals(payload));
        },
      );
    });

    group('getGroup', () {
      test('parses group detail including integer and null signal', () async {
        const payload = {
          'group': groupJson,
          'recent_events': [
            {
              'id': 9001,
              'release_id': 7,
              'platform': 'ios',
              'patch_number': 1,
              'arch': 'arm64',
              'exception_class_id': null,
              'signal': 11,
              'raw_frames': [
                {'image_kind': 'release', 'pc_offset': 8192, 'symbol': null},
              ],
              'symbolicated_frames': [
                {
                  'image_kind': 'release',
                  'pc_offset': 8192,
                  'symbol': '_crashHere',
                },
              ],
              'is_symbolicated': true,
              'occurred_at': '2026-12-10T01:59:00.000Z',
              'created_at': '2026-12-10T02:00:00.000Z',
            },
            {
              'id': 9000,
              'release_id': 7,
              'platform': 'ios',
              'patch_number': 1,
              'arch': 'arm64',
              'exception_class_id': 42,
              'signal': null,
              'raw_frames': [
                {'image_kind': 'vmcode', 'pc_offset': 1024, 'symbol': null},
              ],
              'symbolicated_frames': null,
              'is_symbolicated': false,
              'occurred_at': '2026-12-09T01:00:00.000Z',
              'created_at': '2026-12-09T01:01:00.000Z',
            },
          ],
        };
        stubJson(payload);

        final detail = await runWithOverrides(
          () => client.getGroup(
            appId: appId,
            groupId: 55,
            eventsLimit: 10,
          ),
        );

        expect(
          captured.url.path,
          equals('/api/v1/apps/$appId/crashes/groups/55'),
        );
        expect(captured.url.queryParameters, {'events_limit': '10'});
        expect(detail.recentEvents[0].signal, equals(11));
        expect(detail.recentEvents[1].signal, isNull);
        expect(detail.toJson(), equals(payload));
      });
    });

    group('host resolution via codePushClientWrapper', () {
      test('respects SHOREBIRD_HOSTED_URL and forwards notices', () async {
        stubJson(
          {
            'total_events': 1,
            'group_count': 1,
            'symbolicated_events': 0,
            'launch_count': 10,
          },
          headers: {CodePushClient.noticeHeader: '"Heads up from staging"'},
        );
        final notices = _RecordingServerNotices();
        final testPlatform = TestNativePlatform(
          environment: {
            'SHOREBIRD_HOSTED_URL': 'https://api-dev.shorebird.dev/',
          },
        );

        await runScoped(
          () => client.getSummary(appId: appId),
          values: {
            authRef.overrideWith(() => auth),
            platformRef.overrideWith(() => testPlatform),
            serverNoticesRef.overrideWith(() => notices),
            shorebirdEnvRef.overrideWith(ShorebirdEnv.new),
            codePushClientWrapperRef.overrideWith(buildCodePushClientWrapper),
          },
        );

        expect(
          captured.url.toString(),
          equals(
            'https://api-dev.shorebird.dev/api/v1/apps/$appId/crashes/summary',
          ),
        );
        expect(notices.recorded, equals(['Heads up from staging']));
      });

      test('respects base_url in shorebird.yaml', () async {
        final tempDir = Directory.systemTemp.createTempSync('crash_api_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        File(p.join(tempDir.path, 'shorebird.yaml')).writeAsStringSync(
          'app_id: $appId\nbase_url: https://custom.example.com\n',
        );
        stubJson({'groups': <Object>[]});

        await IOOverrides.runZoned(
          () => runScoped(
            () => client.getGroups(appId: appId),
            values: {
              authRef.overrideWith(() => auth),
              platformRef.overrideWith(
                () => TestNativePlatform(environment: {}),
              ),
              serverNoticesRef.overrideWith(ServerNotices.new),
              shorebirdEnvRef.overrideWith(ShorebirdEnv.new),
              codePushClientWrapperRef.overrideWith(buildCodePushClientWrapper),
            },
          ),
          getCurrentDirectory: () => tempDir,
        );

        expect(
          captured.url.toString(),
          equals(
            'https://custom.example.com/api/v1/apps/$appId/crashes/groups',
          ),
        );
      });
    });

    group('error handling', () {
      test('maps typed API error responses by status code', () async {
        final cases = <(int, TypeMatcher<CodePushException>)>[
          (HttpStatus.conflict, isA<CodePushConflictException>()),
          (HttpStatus.notFound, isA<CodePushNotFoundException>()),
          (HttpStatus.forbidden, isA<CodePushForbiddenException>()),
          (HttpStatus.upgradeRequired, isA<CodePushUpgradeRequiredException>()),
          (HttpStatus.internalServerError, isA<CodePushException>()),
        ];

        for (final (statusCode, matcher) in cases) {
          stubJson(
            {'code': 'test_error', 'message': 'Failed', 'details': 'More'},
            statusCode: statusCode,
          );
          await expectLater(
            runWithOverrides(() => client.getSummary(appId: appId)),
            throwsA(
              matcher
                  .having((e) => e.statusCode, 'statusCode', statusCode)
                  .having((e) => e.code, 'code', 'test_error'),
            ),
          );
        }
      });

      test('handles non-JSON, empty, and long error bodies', () async {
        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode('x' * 250)),
            HttpStatus.badGateway,
          ),
        );
        await expectLater(
          runWithOverrides(() => client.getSummary(appId: appId)),
          throwsA(
            isA<CodePushException>()
                .having(
                  (e) => e.statusCode,
                  'statusCode',
                  HttpStatus.badGateway,
                )
                .having((e) => e.details?.length, 'details.length', 203),
          ),
        );

        when(() => httpClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.value(utf8.encode('   ')),
            HttpStatus.badGateway,
          ),
        );
        await expectLater(
          runWithOverrides(() => client.getSummary(appId: appId)),
          throwsA(
            isA<CodePushException>().having(
              (e) => e.details,
              'details',
              isNull,
            ),
          ),
        );
      });

      test('handles a non-object JSON error body', () async {
        stubJson(['Bad Gateway'], statusCode: HttpStatus.badGateway);
        await expectLater(
          runWithOverrides(() => client.getSummary(appId: appId)),
          throwsA(
            isA<CodePushException>()
                .having(
                  (e) => e.message,
                  'message',
                  'An unknown error occurred. (HTTP 502)',
                )
                .having((e) => e.details, 'details', '["Bad Gateway"]'),
          ),
        );
      });

      test('throws CodePushException on non-object 2xx JSON body', () async {
        stubJson(<Object>[]);
        await expectLater(
          runWithOverrides(() => client.getSummary(appId: appId)),
          throwsA(isA<CodePushException>()),
        );
      });
    });
  });
}

class _RecordingServerNotices extends ServerNotices {
  final recorded = <String>[];

  @override
  void add(String notice) => recorded.add(notice);
}

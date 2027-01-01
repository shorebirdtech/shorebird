import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:platform/testing.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/deployment_track.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/rollout_schedule.dart';
import 'package:shorebird_cli/src/server_notices.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';
import 'package:shorebird_cli/src/symbols/symbol_extractor.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:test/test.dart';

import 'commands/enterprises/enterprise_fixtures.dart';
import 'fakes.dart';
import 'helpers.dart';
import 'matchers.dart';
import 'mocks.dart';

void main() {
  useTempWorkingDirectory();
  group('scoped', () {
    late Auth auth;
    late http.Client httpClient;
    late ShorebirdLogger logger;
    late TestNativePlatform platform;
    late Progress progress;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;

    setUpAll(() {
      registerFallbackValue(FakeBaseRequest());
    });

    setUp(() {
      auth = MockAuth();
      httpClient = MockHttpClient();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform();
      progress = MockProgress();
      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();

      when(() => auth.client).thenReturn(httpClient);
      when(
        () => shorebirdEnv.hostedUri,
      ).thenReturn(Uri.parse('http://example.com'));
      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdFlutter.getVersionForRevision(
          flutterRevision: any(named: 'flutterRevision'),
        ),
      ).thenAnswer((_) async => '3.22.0');
    });

    test('creates correct instance from environment', () async {
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.value(
            utf8.encode(json.encode(const GetAppsResponse(apps: []).toJson())),
          ),
          HttpStatus.ok,
        ),
      );
      final instance = runScoped(
        () => codePushClientWrapper,
        values: {
          codePushClientWrapperRef,
          authRef.overrideWith(() => auth),
          serverNoticesRef,
          platformRef.overrideWith(() => platform),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
        },
      );

      expect(
        instance.codePushClient.hostedUri,
        Uri.parse('http://example.com'),
      );
      verify(() => auth.client).called(1);

      await runScoped(
        instance.getApps,
        values: {loggerRef.overrideWith(() => logger)},
      );

      final request =
          verify(() => httpClient.send(captureAny())).captured.first
              as http.BaseRequest;

      expect(request.headers['x-cli-version'], equals(packageVersion));
    });
    test('hands the notices its client receives to serverNotices', () async {
      when(() => httpClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.value(
            utf8.encode(json.encode(const GetAppsResponse(apps: []).toJson())),
          ),
          HttpStatus.ok,
          headers: {'shorebird-notice': '"Patches are paused."'},
        ),
      );
      final notices = _MockServerNotices();
      // Built fresh: the ref holds one instance for the whole run, and an
      // earlier test's would carry that test's client.
      final instance = runScoped(
        buildCodePushClientWrapper,
        values: {
          authRef.overrideWith(() => auth),
          platformRef.overrideWith(() => platform),
          serverNoticesRef.overrideWith(() => notices),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
        },
      );

      await runScoped(
        instance.getApps,
        values: {loggerRef.overrideWith(() => logger)},
      );

      verify(() => notices.add('Patches are paused.')).called(1);
    });
  });

  group(CodePushClientWrapper, () {
    const appId = 'test-app-id';
    final app = AppMetadata(
      appId: appId,
      displayName: 'Test App',
      createdAt: DateTime(2023),
      updatedAt: DateTime(2023),
    );
    const track = DeploymentTrack.stable;
    final channel = Channel(id: 0, appId: appId, name: track.channel);
    const patchId = 1;
    const patchNumber = 2;
    const patch = CreatePatchResponse(id: patchId, number: patchNumber);
    const releasePlatform = ReleasePlatform.ios;
    const releaseId = 123;
    const arch = Arch.arm64;
    const flutterRevision = '123';
    const flutterVersion = '3.22.0';
    const displayName = 'TestApp';
    const releaseVersion = '1.0.0';
    final release = Release(
      id: 1,
      appId: appId,
      version: releaseVersion,
      flutterRevision: flutterRevision,
      flutterVersion: flutterVersion,
      displayName: displayName,
      platforms: const {},
      createdAt: DateTime(2023),
      updatedAt: DateTime(2023),
    );
    final patchArtifactBundle = PatchArtifactBundle(
      arch: arch.arch,
      path: 'path',
      hash: '',
      size: 4,
    );
    final patchArtifactBundles = {arch: patchArtifactBundle};
    const archs = [Arch.arm64];
    const releaseArtifact = ReleaseArtifact(
      id: 1,
      releaseId: releaseId,
      arch: 'aarch64',
      platform: releasePlatform,
      hash: 'asdf',
      size: 4,
      url: 'url',
      podfileLockHash: 'podfile-lock-hash',
      canSideload: true,
    );

    late CodePushClient codePushClient;
    late Ditto ditto;
    late ShorebirdLogger logger;
    late ShorebirdEnv shorebirdEnv;
    late ShorebirdFlutter shorebirdFlutter;
    late Progress progress;
    late CodePushClientWrapper codePushClientWrapper;
    late TestNativePlatform platform;
    late Directory projectRoot;

    R runWithOverrides<R>(R Function() body) {
      return runScoped(
        body,
        values: {
          dittoRef.overrideWith(() => ditto),
          loggerRef.overrideWith(() => logger),
          platformRef.overrideWith(() => platform),
          shorebirdEnvRef.overrideWith(() => shorebirdEnv),
          shorebirdFlutterRef.overrideWith(() => shorebirdFlutter),
          symbolExtractorRef,
        },
      );
    }

    setUpAll(() {
      registerFallbackValue(ReleasePlatform.android);
      registerFallbackValue(ReleaseProductionSetting.automatic);
      registerFallbackValue(
        const SetPatchRolloutPercentageRequest(rolloutPercentage: 100),
      );
      registerFallbackValue(ReleaseStatus.draft);
      registerFallbackValue(SymbolsFormat.sbsymbols);
      registerFallbackValue(SymbolsCompression.gzip);
      registerFallbackValue(
        const ArtifactSigningRequest(mode: ReleaseSigningMode.unsigned),
      );
      registerFallbackValue(
        const PatchAssetBlobUpload(
          hash: 'a',
          url: 'https://example.com',
          uploadMethod: ArtifactUploadMethod.resumable,
        ),
      );
    });

    setUp(() {
      codePushClient = MockCodePushClient();
      ditto = MockDitto();
      logger = MockShorebirdLogger();
      platform = TestNativePlatform(
        script: Uri.file(
          p.join(
            Directory.systemTemp.createTempSync().path,
            'bin',
            'cache',
            'shorebird.snapshot',
          ),
        ),
      );
      progress = MockProgress();
      projectRoot = Directory.systemTemp.createTempSync();

      codePushClientWrapper = runWithOverrides(
        () => CodePushClientWrapper(codePushClient: codePushClient),
      );

      shorebirdEnv = MockShorebirdEnv();
      shorebirdFlutter = MockShorebirdFlutter();

      when(
        () => ditto.archive(
          source: any(named: 'source'),
          destination: any(named: 'destination'),
        ),
      ).thenAnswer((_) async {});
      when(() => logger.progress(any())).thenReturn(progress);

      when(
        () => shorebirdFlutter.getVersionForRevision(
          flutterRevision: flutterRevision,
        ),
      ).thenAnswer((_) async => flutterVersion);
    });

    group('app', () {
      const organizationId = 123;

      group('createApp', () {
        test('prompts for displayName when not provided', () async {
          const appName = 'test app';
          const app = App(id: appId, displayName: 'Test App');
          when(
            () => logger.prompt(any(), hint: any(named: 'hint')),
          ).thenReturn(appName);
          when(
            () => codePushClient.createApp(
              displayName: appName,
              organizationId: any(named: 'organizationId'),
            ),
          ).thenAnswer((_) async => app);

          await runWithOverrides(
            () =>
                codePushClientWrapper.createApp(organizationId: organizationId),
          );

          verify(
            () => logger.prompt(any(), hint: any(named: 'hint')),
          ).called(1);
          verify(
            () => codePushClient.createApp(
              displayName: appName,
              organizationId: organizationId,
            ),
          ).called(1);
        });

        test('does not prompt for displayName when not provided', () async {
          const appName = 'test app';
          const app = App(id: appId, displayName: 'Test App');
          when(
            () => codePushClient.createApp(
              displayName: appName,
              organizationId: any(named: 'organizationId'),
            ),
          ).thenAnswer((_) async => app);

          await runWithOverrides(
            () => codePushClientWrapper.createApp(
              appName: appName,
              organizationId: organizationId,
            ),
          );

          verifyNever(() => logger.prompt(any(), hint: any(named: 'hint')));
          verify(
            () => codePushClient.createApp(
              displayName: appName,
              organizationId: organizationId,
            ),
          ).called(1);
        });
      });

      group('getCurrentUser', () {
        test('exits with code 70 when fetching the user fails', () async {
          const error = 'something went wrong';
          when(() => codePushClient.getCurrentUser()).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(codePushClientWrapper.getCurrentUser),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('exits with code 70 when no current user is found', () async {
          when(
            () => codePushClient.getCurrentUser(),
          ).thenAnswer((_) async => null);

          await expectLater(
            () async => runWithOverrides(codePushClientWrapper.getCurrentUser),
            exitsWithError(
              message: 'No Shorebird account found for these credentials.',
              hint: allOf(
                contains('console.shorebird.dev'),
                contains('SHOREBIRD_TOKEN'),
              ),
              exitCode: ExitCode.software,
            ),
          );
        });

        test('names the dev console when talking to the dev server', () async {
          when(
            () => shorebirdEnv.hostedEnvironment,
          ).thenReturn(devEnvironment);
          when(
            () => codePushClient.getCurrentUser(),
          ).thenAnswer((_) async => null);

          await expectLater(
            () async => runWithOverrides(codePushClientWrapper.getCurrentUser),
            exitsWithError(
              message: 'No Shorebird account found for these credentials.',
              hint: contains('Create an account at $devConsoleUrl,'),
              exitCode: ExitCode.software,
            ),
          );
        });

        test('returns the current user on success', () async {
          const expectedUser = PrivateUser(
            id: 1,
            email: 'user@example.com',
            jwtIssuer: 'https://accounts.google.com',
          );
          when(
            () => codePushClient.getCurrentUser(),
          ).thenAnswer((_) async => expectedUser);

          final user = await runWithOverrides(
            codePushClientWrapper.getCurrentUser,
          );

          expect(user, equals(expectedUser));
          verify(() => progress.complete()).called(1);
        });
      });

      group('getPlan', () {
        test('exits with code 70 when getting the plan fails', () async {
          const error = 'something went wrong';
          when(() => codePushClient.getPlan()).thenThrow(error);
          await expectLater(
            () async => runWithOverrides(codePushClientWrapper.getPlan),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns the plan on success', () async {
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
          when(() => codePushClient.getPlan()).thenAnswer((_) async => plan);
          expect(
            await runWithOverrides(codePushClientWrapper.getPlan),
            equals(plan),
          );
          verify(() => progress.complete()).called(1);
        });
      });

      group('updateOverageSettings', () {
        test('passes the settings through', () async {
          when(
            () => codePushClient.updateOverageSettings(
              patchOverageEnabled: any(named: 'patchOverageEnabled'),
              appOverageEnabled: any(named: 'appOverageEnabled'),
              overageSpendCapCents: any(named: 'overageSpendCapCents'),
              removeOverageSpendCap: any(named: 'removeOverageSpendCap'),
            ),
          ).thenAnswer((_) async {});
          await runWithOverrides(
            () => codePushClientWrapper.updateOverageSettings(
              appOverageEnabled: true,
              removeOverageSpendCap: true,
            ),
          );
          verify(
            () => codePushClient.updateOverageSettings(
              appOverageEnabled: true,
              removeOverageSpendCap: true,
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });
      });

      group('createBillingPortalSession', () {
        test('returns the portal URL', () async {
          final returnUrl = Uri.parse('https://console.shorebird.dev/');
          final url = Uri.parse('https://billing.stripe.com/p/session/x');
          when(
            () => codePushClient.createBillingPortalSession(
              returnUrl: returnUrl,
              paymentMethodUpdate: true,
            ),
          ).thenAnswer((_) async => url);
          expect(
            await runWithOverrides(
              () => codePushClientWrapper.createBillingPortalSession(
                returnUrl: returnUrl,
                paymentMethodUpdate: true,
              ),
            ),
            equals(url),
          );
          verify(() => progress.complete()).called(1);
        });
      });

      group('getPlanLevel', () {
        test('exits with code 70 when getting the plan fails', () async {
          const error = 'something went wrong';
          when(() => codePushClient.getPlanLevel()).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(codePushClientWrapper.getPlanLevel),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns the plan level on success', () async {
          when(
            () => codePushClient.getPlanLevel(),
          ).thenAnswer((_) async => 'enterprise');

          final level = await runWithOverrides(
            codePushClientWrapper.getPlanLevel,
          );

          expect(level, equals('enterprise'));
          verify(() => progress.complete()).called(1);
        });
      });

      group('getOrganizationMemberships', () {
        test(
          'exits with code 70 when getting organization memberships fails',
          () async {
            const error = 'something went wrong';
            when(
              () => codePushClient.getOrganizationMemberships(),
            ).thenThrow(error);

            await expectLater(
              () async => runWithOverrides(
                codePushClientWrapper.getOrganizationMemberships,
              ),
              exitsWithCode(ExitCode.software),
            );
            verify(() => progress.fail(error)).called(1);
          },
        );

        test('returns organization memberships on success', () async {
          final expectedMemberships = [
            OrganizationMembership(
              organization: organizationForTest(),
              role: Role.admin,
            ),
            OrganizationMembership(
              organization: organizationForTest(),
              role: Role.developer,
            ),
          ];
          when(
            () => codePushClient.getOrganizationMemberships(),
          ).thenAnswer((_) async => expectedMemberships);

          final memberships = await runWithOverrides(
            codePushClientWrapper.getOrganizationMemberships,
          );

          expect(memberships, equals(expectedMemberships));
          verify(() => progress.complete()).called(1);
        });
      });

      group('findAppOrganization', () {
        final first = OrganizationMembership(
          organization: organizationForTest(id: 1),
          role: Role.owner,
        );
        final second = OrganizationMembership(
          organization: organizationForTest(id: 2),
          role: Role.admin,
        );
        AppMetadata appWithId(String id) => AppMetadata(
          appId: id,
          displayName: id,
          createdAt: DateTime(2023),
          updatedAt: DateTime(2023),
        );

        setUp(() {
          when(
            () => codePushClient.getOrganizationApps(organizationId: 1),
          ).thenAnswer((_) async => [appWithId('other')]);
          when(
            () => codePushClient.getOrganizationApps(organizationId: 2),
          ).thenAnswer((_) async => [appWithId('target')]);
        });

        test(
          'returns the membership whose organization lists the app',
          () async {
            final membership = await runWithOverrides(
              () => codePushClientWrapper.findAppOrganization(
                appId: 'target',
                memberships: [first, second],
              ),
            );
            expect(membership, equals(second));
            verify(() => progress.complete()).called(1);
          },
        );

        group('when the app names its organization', () {
          test('returns that membership without listing apps', () async {
            final membership = await runWithOverrides(
              () => codePushClientWrapper.findAppOrganization(
                appId: 'target',
                organizationId: 2,
                memberships: [first, second],
              ),
            );
            expect(membership, equals(second));
            verifyNever(
              () => codePushClient.getOrganizationApps(
                organizationId: any(named: 'organizationId'),
              ),
            );
          });

          test('returns null when the user is not a member of it', () async {
            final membership = await runWithOverrides(
              () => codePushClientWrapper.findAppOrganization(
                appId: 'target',
                organizationId: 3,
                memberships: [first, second],
              ),
            );
            expect(membership, isNull);
          });
        });

        test('stops at the first organization that lists the app', () async {
          final membership = await runWithOverrides(
            () => codePushClientWrapper.findAppOrganization(
              appId: 'other',
              memberships: [first, second],
            ),
          );
          expect(membership, equals(first));
          verifyNever(
            () => codePushClient.getOrganizationApps(organizationId: 2),
          );
        });

        test('returns null when no organization lists the app', () async {
          final membership = await runWithOverrides(
            () => codePushClientWrapper.findAppOrganization(
              appId: 'missing',
              memberships: [first, second],
            ),
          );
          expect(membership, isNull);
        });

        group('when listing one organization fails', () {
          const error = CodePushException(message: 'listing failed');

          setUp(() {
            when(
              () => codePushClient.getOrganizationApps(organizationId: 1),
            ).thenThrow(error);
          });

          test('still finds the app in another organization', () async {
            final membership = await runWithOverrides(
              () => codePushClientWrapper.findAppOrganization(
                appId: 'target',
                memberships: [first, second],
              ),
            );
            expect(membership, equals(second));
          });

          test('fails when no other organization has the app', () async {
            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.findAppOrganization(
                  appId: 'missing',
                  memberships: [first, second],
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
          });
        });

        test('exits with code 70 when listing apps fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getOrganizationApps(organizationId: 1),
          ).thenThrow(error);
          await expectLater(
            () => runWithOverrides(
              () => codePushClientWrapper.findAppOrganization(
                appId: 'target',
                memberships: [first, second],
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });
      });

      group('getApps', () {
        test('exits with code 70 when getting apps fails', () async {
          const error = 'something went wrong';
          when(() => codePushClient.getApps()).thenThrow(error);

          await expectLater(
            () => runWithOverrides(codePushClientWrapper.getApps),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('reports the server error code and exits with an '
            'ApiErrorExit when the API call fails', () async {
          const error = CodePushException(
            message: 'Plan lacks this feature.',
            response: ErrorResponse(
              code: 'shorebird_plan_insufficient_tier',
              message: 'Plan lacks this feature.',
            ),
          );
          when(() => codePushClient.getApps()).thenThrow(error);

          await expectLater(
            () => runWithOverrides(codePushClientWrapper.getApps),
            throwsA(
              isA<ApiErrorExit>()
                  .having((e) => e.error, 'error', same(error))
                  .having(
                    (e) => e.exitCode,
                    'exitCode',
                    ExitCode.software.code,
                  ),
            ),
          );
          verify(() => progress.fail('$error')).called(1);
          verify(
            () => logger.info('Error code: shorebird_plan_insufficient_tier'),
          ).called(1);
        });

        test(
          'prints the server message, details and documentation on a 426',
          () async {
            when(codePushClient.getApps).thenThrow(
              CodePushUpgradeRequiredException(
                message: 'shorebird CLI 1.6.0 or newer is required.',
                details: 'You are on 1.5.0.',
                response: ErrorResponse(
                  code: 'upgrade_required',
                  message: 'shorebird CLI 1.6.0 or newer is required.',
                  documentationUrl: Uri.parse(
                    'https://docs.shorebird.dev/deprecations',
                  ),
                ),
              ),
            );
            await expectLater(
              () async =>
                  runWithOverrides(() => codePushClientWrapper.getApps()),
              exitsWithCode(ExitCode.software),
            );
            verify(() => progress.fail()).called(1);
            verify(
              () => logger.err('shorebird CLI 1.6.0 or newer is required.'),
            ).called(1);
            verify(() => logger.info('You are on 1.5.0.')).called(1);
            verify(
              () => logger.info('See: https://docs.shorebird.dev/deprecations'),
            ).called(1);
            verify(
              () => logger.info(
                '''Run ${lightCyan.wrap('shorebird upgrade')} to get the latest version.''',
              ),
            ).called(1);
            verifyNever(
              () => logger.err('Your version of shorebird is out of date.'),
            );
          },
        );

        test(
          '''doesn't repeat the upgrade command when the server names it''',
          () async {
            when(codePushClient.getApps).thenThrow(
              const CodePushUpgradeRequiredException(
                message: 'Flutter 3.41.9 requires a newer CLI.',
                details: 'Run `shorebird upgrade` and retry.',
                response: ErrorResponse(
                  code: 'cli_flutter_incompatible',
                  message: 'Flutter 3.41.9 requires a newer CLI.',
                ),
              ),
            );
            await expectLater(
              () async =>
                  runWithOverrides(() => codePushClientWrapper.getApps()),
              exitsWithCode(ExitCode.software),
            );
            verify(
              () => logger.err('Flutter 3.41.9 requires a newer CLI.'),
            ).called(1);
            verify(
              () => logger.info('Run `shorebird upgrade` and retry.'),
            ).called(1);
            verifyNever(
              () => logger.info(
                '''Run ${lightCyan.wrap('shorebird upgrade')} to get the latest version.''',
              ),
            );
          },
        );

        test(
          '''prints the generic upgrade message on a 426 without an error body''',
          () async {
            when(codePushClient.getApps).thenThrow(
              const CodePushUpgradeRequiredException(
                message: 'upgrade required',
              ),
            );
            await expectLater(
              () async =>
                  runWithOverrides(() => codePushClientWrapper.getApps()),
              exitsWithCode(ExitCode.software),
            );
            verify(() => progress.fail()).called(1);
            verify(
              () => logger.err('Your version of shorebird is out of date.'),
            ).called(1);
            verify(
              () => logger.info(
                '''Run ${lightCyan.wrap('shorebird upgrade')} to get the latest version.''',
              ),
            ).called(1);
          },
        );

        test('returns apps on success', () async {
          when(() => codePushClient.getApps()).thenAnswer((_) async => [app]);

          final apps = await runWithOverrides(
            () => codePushClientWrapper.getApps(),
          );

          expect(apps, equals([app]));
          verify(() => progress.complete()).called(1);
        });
      });

      group('getSigningKey', () {
        const signingKey = SigningKey(id: 7, publicKeyPem: 'pem');

        test('returns the key', () async {
          when(
            () => codePushClient.getSigningKey(appId: any(named: 'appId')),
          ).thenAnswer((_) async => signingKey);

          final key = await runWithOverrides(
            () => codePushClientWrapper.getSigningKey(appId: appId),
          );

          expect(key, equals(signingKey));
          verify(() => progress.complete()).called(1);
        });

        test('exits with code 70 when the fetch fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getSigningKey(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getSigningKey(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });
      });

      group('getApp', () {
        test('exits with code 70 when getting app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getApp(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('exits with code 70 when app does not exist', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenAnswer((_) async => null);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getApp(appId: appId),
            ),
            exitsWithError(
              message: contains('Could not find app with id: "$appId"'),
              hint: contains('shorebird apps list'),
              exitCode: ExitCode.software,
            ),
          );

          verify(() => progress.complete()).called(1);
        });

        test('returns app when app exists', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenAnswer((_) async => app);

          final result = await runWithOverrides(
            () => codePushClientWrapper.getApp(appId: appId),
          );

          expect(result, app);
          verify(() => progress.complete()).called(1);
        });
      });

      group('maybeGetApp', () {
        test('requests the single app rather than the whole account', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenAnswer((_) async => app);

          await runWithOverrides(
            () => codePushClientWrapper.maybeGetApp(appId: appId),
          );

          verify(() => codePushClient.getApp(appId: appId)).called(1);
          verifyNever(() => codePushClient.getApps());
        });

        test('exits with code 70 when fetching the app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.maybeGetApp(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('succeeds if app does not exist', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenAnswer((_) async => null);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetApp(appId: appId),
          );

          expect(result, isNull);
          verify(() => progress.complete()).called(1);
          verifyNever(() => logger.err(any()));
        });

        test('returns null if the app belongs to someone else', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenThrow(CodePushForbiddenException(message: 'nope'));

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetApp(appId: appId),
          );

          expect(result, isNull);
          verify(() => progress.complete()).called(1);
          verifyNever(() => logger.err(any()));
        });

        test('returns app when app exists', () async {
          when(
            () => codePushClient.getApp(appId: any(named: 'appId')),
          ).thenAnswer((_) async => app);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetApp(appId: appId),
          );

          expect(result, app);
          verify(() => progress.complete()).called(1);
        });
      });

      group('getReceivedInvitations', () {
        test('exits with code 70 when fetching invitations fails', () async {
          const error = 'something went wrong';
          when(() => codePushClient.getReceivedInvitations()).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              codePushClientWrapper.getReceivedInvitations,
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns the invitations', () async {
          final invitation = ReceivedInvitation(
            id: 'id',
            organizationId: 1,
            targetName: 'Acme',
            inviterEmail: 'admin@shorebird.dev',
            role: Role.developer,
            createdAt: DateTime.utc(2026, 4, 20),
            expiresAt: DateTime.utc(2026, 5, 4),
          );
          when(
            () => codePushClient.getReceivedInvitations(),
          ).thenAnswer((_) async => [invitation]);

          final invitations = await runWithOverrides(
            codePushClientWrapper.getReceivedInvitations,
          );

          expect(invitations, equals([invitation]));
          verify(() => progress.complete()).called(1);
        });
      });

      group('acceptInvitation', () {
        test('exits with code 70 when accepting fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.acceptInvitation(
              invitationId: any(named: 'invitationId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.acceptInvitation(invitationId: 'id'),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when the invitation is accepted', () async {
          when(
            () => codePushClient.acceptInvitation(invitationId: 'id'),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.acceptInvitation(invitationId: 'id'),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('declineInvitation', () {
        test('exits with code 70 when declining fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.declineInvitation(
              invitationId: any(named: 'invitationId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.declineInvitation(invitationId: 'id'),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when the invitation is declined', () async {
          when(
            () => codePushClient.declineInvitation(invitationId: 'id'),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.declineInvitation(invitationId: 'id'),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('account', () {
        group('service accounts', () {
          final account = ServiceAccount(
            id: 383,
            organizationId: 42,
            name: 'release-bot',
            label: 'release-bot[bot]',
            role: ServiceAccountRole.developer,
            createdAt: DateTime(2026),
            createdByUserId: null,
            createdByEmail: null,
            lastAuthAt: null,
          );
          final key = ServiceAccountKey(
            id: 12,
            name: 'ci',
            createdAt: DateTime(2026),
            lastUsedAt: null,
            expiresAt: null,
            scopes: const [],
          );

          test('getServiceAccounts returns the accounts', () async {
            when(
              () => codePushClient.getServiceAccounts(organizationId: 42),
            ).thenAnswer((_) async => [account]);
            await expectLater(
              runWithOverrides(
                () => codePushClientWrapper.getServiceAccounts(
                  organizationId: 42,
                ),
              ),
              completion([account]),
            );
            verify(() => progress.complete()).called(1);
          });

          test('createServiceAccount returns the new account', () async {
            when(
              () => codePushClient.createServiceAccount(
                organizationId: 42,
                name: 'release-bot',
                role: ServiceAccountRole.viewer,
              ),
            ).thenAnswer((_) async => account);
            await expectLater(
              runWithOverrides(
                () => codePushClientWrapper.createServiceAccount(
                  organizationId: 42,
                  name: 'release-bot',
                  role: ServiceAccountRole.viewer,
                ),
              ),
              completion(account),
            );
          });

          test('updateServiceAccount returns the updated account', () async {
            when(
              () => codePushClient.updateServiceAccount(
                organizationId: 42,
                serviceAccountId: 383,
                role: ServiceAccountRole.viewer,
              ),
            ).thenAnswer((_) async => account);
            await expectLater(
              runWithOverrides(
                () => codePushClientWrapper.updateServiceAccount(
                  organizationId: 42,
                  serviceAccountId: 383,
                  role: ServiceAccountRole.viewer,
                ),
              ),
              completion(account),
            );
          });

          test('deleteServiceAccount deletes the account', () async {
            when(
              () => codePushClient.deleteServiceAccount(
                organizationId: 42,
                serviceAccountId: 383,
              ),
            ).thenAnswer((_) async {});
            await runWithOverrides(
              () => codePushClientWrapper.deleteServiceAccount(
                organizationId: 42,
                serviceAccountId: 383,
              ),
            );
            verify(() => progress.complete()).called(1);
          });

          test('getServiceAccountKeys returns the keys', () async {
            when(
              () => codePushClient.getServiceAccountKeys(
                organizationId: 42,
                serviceAccountId: 383,
              ),
            ).thenAnswer((_) async => [key]);
            await expectLater(
              runWithOverrides(
                () => codePushClientWrapper.getServiceAccountKeys(
                  organizationId: 42,
                  serviceAccountId: 383,
                ),
              ),
              completion([key]),
            );
          });

          test('revokeServiceAccountKey revokes the key', () async {
            when(
              () => codePushClient.revokeServiceAccountKey(
                organizationId: 42,
                serviceAccountId: 383,
                keyId: 12,
              ),
            ).thenAnswer((_) async {});
            await runWithOverrides(
              () => codePushClientWrapper.revokeServiceAccountKey(
                organizationId: 42,
                serviceAccountId: 383,
                keyId: 12,
              ),
            );
            verify(() => progress.complete()).called(1);
          });

          test('trust rule calls pass through', () async {
            final rule = ServiceAccountTrustRule(
              id: 7,
              provider: TrustRuleProvider.github,
              createdAt: DateTime(2026),
              createdByUserId: null,
              lastUsedAt: null,
              github: const GithubTrustRule(
                repositoryOwner: 'acme',
                repositoryOwnerId: 1,
                repositoryName: 'app',
                workflowPath: '.github/workflows/release.yml',
                environment: null,
                refPattern: null,
              ),
            );
            const request = CreateServiceAccountTrustRuleRequest(
              provider: TrustRuleProvider.github,
              repositoryOwner: 'acme',
              repositoryName: 'app',
              workflowPath: '.github/workflows/release.yml',
            );
            when(
              () => codePushClient.getServiceAccountTrustRules(
                organizationId: 42,
                serviceAccountId: 383,
              ),
            ).thenAnswer((_) async => [rule]);
            when(
              () => codePushClient.createServiceAccountTrustRule(
                organizationId: 42,
                serviceAccountId: 383,
                rule: request,
              ),
            ).thenAnswer((_) async => rule);
            when(
              () => codePushClient.deleteServiceAccountTrustRule(
                organizationId: 42,
                serviceAccountId: 383,
                ruleId: 7,
              ),
            ).thenAnswer((_) async {});

            await runWithOverrides(() async {
              expect(
                await codePushClientWrapper.getServiceAccountTrustRules(
                  organizationId: 42,
                  serviceAccountId: 383,
                ),
                [rule],
              );
              expect(
                await codePushClientWrapper.createServiceAccountTrustRule(
                  organizationId: 42,
                  serviceAccountId: 383,
                  rule: request,
                ),
                rule,
              );
              await codePushClientWrapper.deleteServiceAccountTrustRule(
                organizationId: 42,
                serviceAccountId: 383,
                ruleId: 7,
              );
            });
            verify(() => progress.complete()).called(3);
          });

          test('exits with code 70 when a call fails', () async {
            when(
              () => codePushClient.getServiceAccounts(organizationId: 42),
            ).thenThrow('boom');
            await expectLater(
              () async => runWithOverrides(
                () => codePushClientWrapper.getServiceAccounts(
                  organizationId: 42,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
            verify(() => progress.fail('boom')).called(1);
          });
        });

        test('createOrganization returns the new organization', () async {
          final organization = Organization(
            id: 42,
            name: 'Acme Corp',
            organizationType: OrganizationType.team,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          );
          when(
            () => codePushClient.createOrganization(name: 'Acme Corp'),
          ).thenAnswer((_) async => organization);
          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.createOrganization(
                name: 'Acme Corp',
              ),
            ),
            completion(equals(organization)),
          );
          verify(() => progress.complete()).called(1);
        });

        test('updateOrganization sends the name', () async {
          when(
            () => codePushClient.updateOrganization(
              organizationId: 42,
              name: 'Acme Corp',
            ),
          ).thenAnswer((_) async {});
          await runWithOverrides(
            () => codePushClientWrapper.updateOrganization(
              organizationId: 42,
              name: 'Acme Corp',
            ),
          );
          verify(
            () => codePushClient.updateOrganization(
              organizationId: 42,
              name: 'Acme Corp',
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });

        test('member calls pass through and complete progress', () async {
          const member = OrganizationUser(
            user: PublicUser(id: 7, email: 'bob@acme.com'),
            role: Role.developer,
          );
          final invite = InvitationSummary(
            id: 'inv-1',
            email: 'carol@acme.com',
            role: Role.viewer,
            createdAt: DateTime.utc(2026),
            expiresAt: DateTime.utc(2026, 2),
          );
          const added = CreateInvitationResponse(email: 'dan@acme.com');
          when(
            () => codePushClient.getOrganizationUsers(organizationId: 42),
          ).thenAnswer((_) async => [member]);
          when(
            () => codePushClient.getOrganizationInvitations(organizationId: 42),
          ).thenAnswer((_) async => [invite]);
          when(
            () => codePushClient.getOrganizationInvitations(organizationId: 9),
          ).thenThrow(CodePushForbiddenException(message: 'no'));
          when(
            () => codePushClient.createOrganizationInvitation(
              organizationId: 42,
              email: 'dan@acme.com',
              role: Role.admin,
            ),
          ).thenAnswer((_) async => added);
          when(
            () => codePushClient.revokeOrganizationInvitation(
              organizationId: 42,
              invitationId: 'inv-1',
            ),
          ).thenAnswer((_) async {});
          when(
            () => codePushClient.updateOrganizationUser(
              organizationId: 42,
              userId: 7,
              role: Role.admin,
            ),
          ).thenAnswer((_) async {});
          when(
            () => codePushClient.removeOrganizationUser(
              organizationId: 42,
              userId: 7,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(() async {
            expect(
              await codePushClientWrapper.getOrganizationUsers(
                organizationId: 42,
              ),
              [member],
            );
            expect(
              await codePushClientWrapper.maybeGetOrganizationInvitations(
                organizationId: 42,
              ),
              [invite],
            );
            expect(
              await codePushClientWrapper.maybeGetOrganizationInvitations(
                organizationId: 9,
              ),
              isNull,
            );
            expect(
              await codePushClientWrapper.createOrganizationInvitation(
                organizationId: 42,
                email: 'dan@acme.com',
                role: Role.admin,
              ),
              added,
            );
            await codePushClientWrapper.revokeOrganizationInvitation(
              organizationId: 42,
              invitationId: 'inv-1',
            );
            await codePushClientWrapper.updateOrganizationUser(
              organizationId: 42,
              userId: 7,
              role: Role.admin,
            );
            await codePushClientWrapper.removeOrganizationUser(
              organizationId: 42,
              userId: 7,
            );
          });
          verify(() => progress.complete()).called(7);
        });

        test('enterprise calls pass through and complete progress', () async {
          final member = EnterpriseFixtures.member();
          when(
            () => codePushClient.getEnterprises(),
          ).thenAnswer((_) async => [EnterpriseFixtures.acme]);
          when(
            () => codePushClient.getEnterprise(enterpriseId: 7),
          ).thenAnswer((_) async => EnterpriseFixtures.acmeEnterprise);
          when(
            () => codePushClient.getEnterpriseOrganizations(enterpriseId: 7),
          ).thenAnswer((_) async => [EnterpriseFixtures.mobile]);
          when(
            () => codePushClient.getEnterpriseApps(enterpriseId: 7),
          ).thenAnswer((_) async => [EnterpriseFixtures.app]);
          when(
            () => codePushClient.getEnterpriseMembers(enterpriseId: 7),
          ).thenAnswer((_) async => [member]);
          when(
            () => codePushClient.getEnterpriseGuests(enterpriseId: 7),
          ).thenAnswer((_) async => [EnterpriseFixtures.guest]);
          when(
            () => codePushClient.setEnterpriseMemberRole(
              enterpriseId: 7,
              userId: 9,
              role: EnterpriseRole.admin,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(() async {
            expect(await codePushClientWrapper.getEnterprises(), [
              EnterpriseFixtures.acme,
            ]);
            expect(
              await codePushClientWrapper.getEnterprise(enterpriseId: 7),
              EnterpriseFixtures.acmeEnterprise,
            );
            expect(
              await codePushClientWrapper.getEnterpriseOrganizations(
                enterpriseId: 7,
              ),
              [EnterpriseFixtures.mobile],
            );
            expect(
              await codePushClientWrapper.getEnterpriseApps(enterpriseId: 7),
              [EnterpriseFixtures.app],
            );
            expect(
              await codePushClientWrapper.getEnterpriseMembers(
                enterpriseId: 7,
              ),
              [member],
            );
            expect(
              await codePushClientWrapper.getEnterpriseGuests(enterpriseId: 7),
              [EnterpriseFixtures.guest],
            );
            await codePushClientWrapper.setEnterpriseMemberRole(
              enterpriseId: 7,
              userId: 9,
              role: EnterpriseRole.admin,
            );
          });
          verify(() => progress.complete()).called(7);
        });

        test('getOrganizationAuditLogs passes the filters through', () async {
          const page = GetOrganizationAuditLogsResponse(data: []);
          when(
            () => codePushClient.getOrganizationAuditLogs(
              organizationId: 42,
              perPage: 10,
              cursor: 'c',
              order: AuditLogOrder.asc,
              appId: 'app',
              actorId: 12,
              operation: 'organization.rename',
            ),
          ).thenAnswer((_) async => page);
          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.getOrganizationAuditLogs(
                organizationId: 42,
                perPage: 10,
                cursor: 'c',
                order: AuditLogOrder.asc,
                appId: 'app',
                actorId: 12,
                operation: 'organization.rename',
              ),
            ),
            completion(equals(page)),
          );
          verify(() => progress.complete()).called(1);
        });

        group('maybeGetOrganizationUsage', () {
          test('returns null when the role may not see usage', () async {
            when(
              () => codePushClient.getOrganizationUsage(organizationId: 42),
            ).thenThrow(CodePushForbiddenException(message: 'no'));
            await expectLater(
              runWithOverrides(
                () => codePushClientWrapper.maybeGetOrganizationUsage(
                  organizationId: 42,
                ),
              ),
              completion(isNull),
            );
            verify(() => progress.complete()).called(1);
          });

          test('exits on any other failure', () async {
            when(
              () => codePushClient.getOrganizationUsage(organizationId: 42),
            ).thenThrow(const CodePushException(message: 'boom'));
            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.maybeGetOrganizationUsage(
                  organizationId: 42,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
          });
        });

        test('getOrganizationUsage returns the usage', () async {
          const usage = GetUsageResponse(
            apps: [],
            position: AccountPosition(
              includedInstalls: 100,
              installs: 5,
              includedInstallsUsed: 5,
              includedExhausted: false,
              overageInstalls: 0,
              installCeiling: null,
              remainingInstalls: null,
              atCeiling: false,
              nearingLimit: false,
              consumingOverage: false,
              accruedOverageAmount: null,
            ),
            reportedOverage: null,
          );
          when(
            () => codePushClient.getOrganizationUsage(organizationId: 42),
          ).thenAnswer((_) async => usage);
          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.getOrganizationUsage(
                organizationId: 42,
              ),
            ),
            completion(equals(usage)),
          );
          verify(() => progress.complete()).called(1);
        });

        test('getEnterpriseServiceAccounts passes through', () async {
          when(
            () => codePushClient.getEnterpriseServiceAccounts(enterpriseId: 7),
          ).thenAnswer((_) async => []);
          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.getEnterpriseServiceAccounts(
                enterpriseId: 7,
              ),
            ),
            completion(isEmpty),
          );
          verify(() => progress.complete()).called(1);
        });

        test('enterprise audit log and billing pass through', () async {
          const page = GetOrganizationAuditLogsResponse(data: []);
          final billing = EnterpriseBilling.fromJson(const {
            'has_billing_account': false,
            'plan': null,
            'position': null,
          });
          when(
            () => codePushClient.getEnterpriseAuditLogs(
              enterpriseId: 7,
              perPage: 100,
              cursor: 'c2',
              order: AuditLogOrder.asc,
              startDate: DateTime.utc(2026, 10),
              endDate: DateTime.utc(2026, 11),
              appId: 'app-1',
              actorId: 9,
              operation: 'app.create',
            ),
          ).thenAnswer((_) async => page);
          when(
            () => codePushClient.getEnterpriseBilling(enterpriseId: 7),
          ).thenAnswer((_) async => billing);
          when(
            () => codePushClient.getEnterpriseBillingOrganizations(
              enterpriseId: 7,
            ),
          ).thenAnswer((_) async => []);
          await runWithOverrides(() async {
            expect(
              await codePushClientWrapper.getEnterpriseAuditLogs(
                enterpriseId: 7,
                perPage: 100,
                cursor: 'c2',
                order: AuditLogOrder.asc,
                startDate: DateTime.utc(2026, 10),
                endDate: DateTime.utc(2026, 11),
                appId: 'app-1',
                actorId: 9,
                operation: 'app.create',
              ),
              page,
            );
            expect(
              await codePushClientWrapper.getEnterpriseBilling(enterpriseId: 7),
              billing,
            );
            expect(
              await codePushClientWrapper.getEnterpriseBillingOrganizations(
                enterpriseId: 7,
              ),
              isEmpty,
            );
          });
          verify(() => progress.complete()).called(3);
        });

        test('updateCurrentUser sends the display name', () async {
          when(
            () => codePushClient.updateCurrentUser(
              displayName: any(named: 'displayName'),
            ),
          ).thenAnswer((_) async {});
          await runWithOverrides(
            () => codePushClientWrapper.updateCurrentUser(
              displayName: 'Jane Doe',
            ),
          );
          verify(
            () => codePushClient.updateCurrentUser(displayName: 'Jane Doe'),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });

        test('getEmailNotificationsEnabled returns the setting', () async {
          when(
            () => codePushClient.getEmailNotificationsEnabled(),
          ).thenAnswer((_) async => true);
          await expectLater(
            runWithOverrides(
              codePushClientWrapper.getEmailNotificationsEnabled,
            ),
            completion(isTrue),
          );
        });

        test('setEmailNotificationsEnabled sends the setting', () async {
          when(
            () => codePushClient.setEmailNotificationsEnabled(
              enabled: any(named: 'enabled'),
            ),
          ).thenAnswer((_) async {});
          await runWithOverrides(
            () => codePushClientWrapper.setEmailNotificationsEnabled(
              enabled: false,
            ),
          );
          verify(
            () => codePushClient.setEmailNotificationsEnabled(enabled: false),
          ).called(1);
        });
      });

      group('updateApp', () {
        test('exits with code 70 when renaming app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.updateApp(
              appId: any(named: 'appId'),
              displayName: any(named: 'displayName'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.updateApp(
                appId: appId,
                displayName: displayName,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when app is successfully renamed', () async {
          when(
            () => codePushClient.updateApp(
              appId: appId,
              displayName: displayName,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.updateApp(
              appId: appId,
              displayName: displayName,
            ),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('archiveApp', () {
        test('exits with code 70 when archiving the app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.archiveApp(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.archiveApp(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when the app is successfully archived', () async {
          when(
            () => codePushClient.archiveApp(appId: appId),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.archiveApp(appId: appId),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('unarchiveApp', () {
        test('exits with code 70 when unarchiving the app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.unarchiveApp(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.unarchiveApp(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when the app is successfully unarchived', () async {
          when(
            () => codePushClient.unarchiveApp(appId: appId),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.unarchiveApp(appId: appId),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('deleteRelease', () {
        const releaseId = 42;

        test('exits with code 70 when deleting the release fails', () async {
          final error = CodePushForbiddenException(message: 'Forbidden');
          when(
            () => codePushClient.deleteRelease(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.deleteRelease(
                appId: appId,
                releaseId: releaseId,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail('$error')).called(1);
        });

        test('completes when the release is successfully deleted', () async {
          when(
            () => codePushClient.deleteRelease(
              appId: appId,
              releaseId: releaseId,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.deleteRelease(
              appId: appId,
              releaseId: releaseId,
            ),
          );

          verify(() => progress.complete()).called(1);
        });
      });

      group('deleteReleaseArtifacts', () {
        const releaseId = 42;

        test('exits with code 70 when deleting artifacts fails', () async {
          final error = CodePushForbiddenException(message: 'Forbidden');
          when(
            () => codePushClient.deleteReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.deleteReleaseArtifacts(
                appId: appId,
                releaseId: releaseId,
                platform: ReleasePlatform.ios,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail('$error')).called(1);
        });

        test('completes when the artifacts are successfully deleted', () async {
          when(
            () => codePushClient.deleteReleaseArtifacts(
              appId: appId,
              releaseId: releaseId,
              platform: ReleasePlatform.ios,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.deleteReleaseArtifacts(
              appId: appId,
              releaseId: releaseId,
              platform: ReleasePlatform.ios,
            ),
          );

          verify(
            () => logger.progress('Deleting ios release artifacts'),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });
      });

      group('getReleaseProduction', () {
        const releaseId = 42;

        test('exits with code 70 when fetching fails', () async {
          final error = CodePushForbiddenException(message: 'Forbidden');
          when(
            () => codePushClient.getReleaseProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getReleaseProduction(
                appId: appId,
                releaseId: releaseId,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail('$error')).called(1);
        });

        test('returns the production answer', () async {
          const production = ReleaseProduction(
            ios: ReleasePlatformProduction(setting: 'automatic'),
          );
          when(
            () => codePushClient.getReleaseProduction(
              appId: appId,
              releaseId: releaseId,
            ),
          ).thenAnswer((_) async => production);

          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.getReleaseProduction(
                appId: appId,
                releaseId: releaseId,
              ),
            ),
            completion(equals(production)),
          );
          verify(
            () => logger.progress('Fetching release production'),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });
      });

      group('setReleasePlatformProduction', () {
        const releaseId = 42;

        test('exits with code 70 when setting fails', () async {
          final error = CodePushForbiddenException(message: 'Forbidden');
          when(
            () => codePushClient.setReleasePlatformProduction(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              setting: any(named: 'setting'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.setReleasePlatformProduction(
                appId: appId,
                releaseId: releaseId,
                platform: ReleasePlatform.ios,
                setting: ReleaseProductionSetting.production,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail('$error')).called(1);
        });

        test('returns the platform answer', () async {
          const answer = ReleasePlatformProduction(
            setting: 'production',
            source: 'user',
          );
          when(
            () => codePushClient.setReleasePlatformProduction(
              appId: appId,
              releaseId: releaseId,
              platform: ReleasePlatform.ios,
              setting: ReleaseProductionSetting.production,
            ),
          ).thenAnswer((_) async => answer);

          await expectLater(
            runWithOverrides(
              () => codePushClientWrapper.setReleasePlatformProduction(
                appId: appId,
                releaseId: releaseId,
                platform: ReleasePlatform.ios,
                setting: ReleaseProductionSetting.production,
              ),
            ),
            completion(equals(answer)),
          );
          verify(
            () => logger.progress(
              'Setting the ios production setting to production',
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });
      });

      group('transferApp', () {
        test('exits with code 70 when transferring app fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.transferApp(
              organizationId: any(named: 'organizationId'),
              appId: any(named: 'appId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.transferApp(
                organizationId: organizationId,
                appId: appId,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when app is successfully transferred', () async {
          when(
            () => codePushClient.transferApp(
              organizationId: organizationId,
              appId: appId,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.transferApp(
              organizationId: organizationId,
              appId: appId,
            ),
          );

          verify(() => progress.complete()).called(1);
        });
      });
    });

    group('channel', () {
      group('maybeGetChannel', () {
        test('exits with code 70 when fetching channels fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.maybeGetChannel(
                appId: appId,
                name: track.channel,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns null when channel does not exist', () async {
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetChannel(
              appId: appId,
              name: track.channel,
            ),
          );

          expect(result, isNull);
          verify(() => progress.complete()).called(1);
        });

        test('returns channel when channel exists', () async {
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [channel]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetChannel(
              appId: appId,
              name: track.channel,
            ),
          );

          expect(result, channel);
          verify(() => progress.complete()).called(1);
        });
      });

      group('createChannel', () {
        test('exits with code 70 when creating channel fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.createChannel(
              appId: any(named: 'appId'),
              channel: any(named: 'channel'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.createChannel(
                appId: appId,
                name: track.channel,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns channel when channel is successfully created', () async {
          when(
            () => codePushClient.createChannel(
              appId: appId,
              channel: track.channel,
            ),
          ).thenAnswer((_) async => channel);

          final result = await runWithOverrides(
            () => codePushClientWrapper.createChannel(
              appId: appId,
              name: track.channel,
            ),
          );

          expect(result, channel);
          verify(() => progress.complete()).called(1);
        });
      });

      group('getChannels', () {
        test('exits with code 70 when fetching channels fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getChannels(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns channels when channels are fetched', () async {
          when(
            () => codePushClient.getChannels(appId: appId),
          ).thenAnswer((_) async => [channel]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.getChannels(appId: appId),
          );

          expect(result, [channel]);
          verify(() => progress.complete()).called(1);
        });
      });

      group('deleteChannel', () {
        test('exits with code 70 when deleting channel fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.deleteChannel(
              appId: any(named: 'appId'),
              channelId: any(named: 'channelId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.deleteChannel(
                appId: appId,
                channelId: channel.id,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes when channel is successfully deleted', () async {
          when(
            () => codePushClient.deleteChannel(
              appId: appId,
              channelId: channel.id,
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.deleteChannel(
              appId: appId,
              channelId: channel.id,
            ),
          );

          verify(() => progress.complete()).called(1);
        });
      });
    });

    group('release', () {
      group('ensureReleaseIsIsNotActive', () {
        test(
          '''exits with code 70 if release is in an active state for the given platform''',
          () {
            expect(
              () => runWithOverrides(
                () => codePushClientWrapper.ensureReleaseIsNotActive(
                  release: Release(
                    id: releaseId,
                    appId: appId,
                    version: releaseVersion,
                    flutterRevision: flutterRevision,
                    flutterVersion: flutterVersion,
                    displayName: displayName,
                    platforms: const {
                      releasePlatform: ReleasePlatformDetails(
                        status: ReleaseStatus.active,
                      ),
                    },
                    createdAt: DateTime(2023),
                    updatedAt: DateTime(2023),
                  ),
                  platform: releasePlatform,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
            final uri = runWithOverrides(
              () => ShorebirdWebConsole.appReleaseUri(appId, releaseId),
            );

            verify(
              () => logger.err(
                '''
It looks like you have an existing ios release for version ${lightCyan.wrap(release.version)}.
Please bump your version number and try again.

You can manage this release in the ${link(uri: uri, message: 'Shorebird Console')}''',
              ),
            ).called(1);
          },
        );

        test(
          '''completes without error if release has no status for the given platform''',
          () async {
            await expectLater(
              runWithOverrides(
                () async => codePushClientWrapper.ensureReleaseIsNotActive(
                  release: Release(
                    id: releaseId,
                    appId: appId,
                    version: releaseVersion,
                    flutterRevision: flutterRevision,
                    flutterVersion: flutterVersion,
                    displayName: displayName,
                    platforms: const {},
                    createdAt: DateTime(2023),
                    updatedAt: DateTime(2023),
                  ),
                  platform: releasePlatform,
                ),
              ),
              completes,
            );
          },
        );

        test(
          '''completes without error if release has draft status for the given platform''',
          () async {
            await expectLater(
              runWithOverrides(
                () async => codePushClientWrapper.ensureReleaseIsNotActive(
                  release: Release(
                    id: releaseId,
                    appId: appId,
                    version: releaseVersion,
                    flutterRevision: flutterRevision,
                    flutterVersion: flutterVersion,
                    displayName: displayName,
                    platforms: const {
                      releasePlatform: ReleasePlatformDetails(
                        status: ReleaseStatus.draft,
                      ),
                    },
                    createdAt: DateTime(2023),
                    updatedAt: DateTime(2023),
                  ),
                  platform: releasePlatform,
                ),
              ),
              completes,
            );
          },
        );
      });

      group('getReleases', () {
        test('exits with code 70 when fetching release fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getReleases(appId: appId),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns releases on success', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [release]);

          final releases = await runWithOverrides(
            () => codePushClientWrapper.getReleases(appId: appId),
          );

          expect(releases, equals([release]));

          verify(() => progress.complete()).called(1);
        });

        test('forwards sideloadableOnly value to codePushClient', () async {
          when(
            () => codePushClient.getReleases(
              appId: any(named: 'appId'),
              sideloadableOnly: any(named: 'sideloadableOnly'),
            ),
          ).thenAnswer((_) async => []);

          await runWithOverrides(
            () => codePushClientWrapper.getReleases(
              appId: appId,
              sideloadableOnly: true,
            ),
          );

          verify(
            () => codePushClient.getReleases(
              appId: appId,
              sideloadableOnly: true,
            ),
          );
        });
      });

      group('getRelease', () {
        test('exits with code 70 when fetching release fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getRelease(
                appId: appId,
                releaseVersion: releaseVersion,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('exits with a usage error when release does not exist', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getRelease(
                appId: appId,
                releaseVersion: releaseVersion,
              ),
            ),
            exitsWithError(
              message: contains('Release not found: "$releaseVersion"'),
              hint: contains('shorebird releases list --app-id $appId'),
            ),
          );

          verify(() => progress.complete()).called(1);
        });

        test('exits with notFoundExitCode when given', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getRelease(
                appId: appId,
                releaseVersion: releaseVersion,
                notFoundExitCode: ExitCode.software,
              ),
            ),
            exitsWithError(
              message: 'Release not found: "$releaseVersion".',
              exitCode: ExitCode.software,
            ),
          );
        });

        test('returns release when release exists', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [release]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.getRelease(
              appId: appId,
              releaseVersion: releaseVersion,
            ),
          );

          expect(result, release);
          verify(() => progress.complete()).called(1);
        });
      });

      group('maybeGetRelease', () {
        test('exits with code 70 when fetching releases fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.maybeGetRelease(
                appId: appId,
                releaseVersion: releaseVersion,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('succeeds if release does not exist', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetRelease(
              appId: appId,
              releaseVersion: releaseVersion,
            ),
          );

          expect(result, isNull);
          verify(() => progress.complete()).called(1);
          verifyNever(() => logger.err(any()));
        });

        test('returns release when release exists', () async {
          when(
            () => codePushClient.getReleases(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [release]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetRelease(
              appId: appId,
              releaseVersion: releaseVersion,
            ),
          );

          expect(result, release);
          verify(() => progress.complete()).called(1);
        });
      });

      group('getReleasePatches', () {
        group('when getPatches request fails', () {
          setUp(() {
            when(
              () => codePushClient.getPatches(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
              ),
            ).thenThrow('something went wrong');
          });

          test('exits with code 70', () async {
            await expectLater(
              () async => runWithOverrides(
                () => codePushClientWrapper.getReleasePatches(
                  appId: appId,
                  releaseId: releaseId,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
            verify(() => progress.fail(any())).called(1);
          });
        });

        group('when getPatches request succeeds', () {
          final patch = ReleasePatch(
            id: 0,
            number: 1,
            channel: DeploymentTrack.stable.channel,
            isRolledBack: false,
            artifacts: const [],
          );

          setUp(() {
            when(
              () => codePushClient.getPatches(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
              ),
            ).thenAnswer((_) async => [patch]);
          });

          test('returns list of patches', () async {
            final result = await runWithOverrides(
              () => codePushClientWrapper.getReleasePatches(
                appId: appId,
                releaseId: releaseId,
              ),
            );

            expect(result, equals([patch]));
            verify(() => progress.complete()).called(1);
          });
        });
      });

      group('createRelease', () {
        test('exits with code 70 when creating release fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.createRelease(
              appId: any(named: 'appId'),
              version: any(named: 'version'),
              flutterRevision: any(named: 'flutterRevision'),
              flutterVersion: any(named: 'flutterVersion'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () async => codePushClientWrapper.createRelease(
                appId: appId,
                version: releaseVersion,
                flutterRevision: flutterRevision,
                platform: releasePlatform,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns release when release is successfully created', () async {
          when(
            () => codePushClient.createRelease(
              appId: any(named: 'appId'),
              version: any(named: 'version'),
              flutterRevision: any(named: 'flutterRevision'),
              flutterVersion: any(named: 'flutterVersion'),
            ),
          ).thenAnswer((_) async => release);
          when(
            () => codePushClient.updateReleaseStatus(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              status: any(named: 'status'),
            ),
          ).thenAnswer((_) async {});

          final result = await runWithOverrides(
            () async => codePushClientWrapper.createRelease(
              appId: appId,
              version: releaseVersion,
              flutterRevision: flutterRevision,
              platform: releasePlatform,
            ),
          );

          expect(result, release);
          verify(
            () => codePushClient.updateReleaseStatus(
              appId: appId,
              releaseId: result.id,
              platform: releasePlatform,
              status: ReleaseStatus.draft,
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });

        test('uses a given Flutter version instead of looking it up', () async {
          when(
            () => codePushClient.createRelease(
              appId: any(named: 'appId'),
              version: any(named: 'version'),
              flutterRevision: any(named: 'flutterRevision'),
              flutterVersion: any(named: 'flutterVersion'),
            ),
          ).thenAnswer((_) async => release);
          when(
            () => codePushClient.updateReleaseStatus(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              status: any(named: 'status'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () async => codePushClientWrapper.createRelease(
              appId: appId,
              version: releaseVersion,
              flutterRevision: flutterRevision,
              flutterVersion: '3.99.0',
              platform: releasePlatform,
            ),
          );

          verify(
            () => codePushClient.createRelease(
              appId: appId,
              version: releaseVersion,
              flutterRevision: flutterRevision,
              flutterVersion: '3.99.0',
            ),
          ).called(1);
          verifyNever(
            () => shorebirdFlutter.getVersionForRevision(
              flutterRevision: any(named: 'flutterRevision'),
            ),
          );
        });
      });
    });

    group('release artifact', () {
      group('getReleaseArtifacts', () {
        test('exits with code 70 if fetching release artifact fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getReleaseArtifacts(
                appId: app.appId,
                releaseId: releaseId,
                architectures: archs,
                platform: releasePlatform,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('only returns release artifacts that exist', () async {
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => []);
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'aarch64',
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => [releaseArtifact]);

          expect(
            await runWithOverrides(
              () => codePushClientWrapper.getReleaseArtifacts(
                appId: app.appId,
                releaseId: releaseId,
                architectures: Arch.values,
                platform: releasePlatform,
              ),
            ),
            equals({Arch.arm64: releaseArtifact}),
          );
        });

        test(
          'returns release artifacts when release artifacts exist',
          () async {
            when(
              () => codePushClient.getReleaseArtifacts(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                arch: any(named: 'arch'),
                platform: any(named: 'platform'),
              ),
            ).thenAnswer((_) async => [releaseArtifact]);

            final result = await runWithOverrides(
              () => codePushClientWrapper.getReleaseArtifacts(
                appId: app.appId,
                releaseId: releaseId,
                architectures: archs,
                platform: releasePlatform,
              ),
            );

            expect(result, {arch: releaseArtifact});
            verify(() => progress.complete()).called(1);
          },
        );
      });

      group('getReleaseArtifact', () {
        test('exits with code 70 if fetching release artifact fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getReleaseArtifact(
                appId: app.appId,
                releaseId: releaseId,
                arch: arch.arch,
                platform: releasePlatform,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );

          verify(() => progress.fail(error)).called(1);
        });

        test('exits with code 70 if release artifact does not exist', () async {
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => []);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.getReleaseArtifact(
                appId: app.appId,
                releaseId: releaseId,
                arch: arch.name,
                platform: releasePlatform,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );

          verify(
            () => progress.fail(
              '''No artifact found for architecture arm64 in release $releaseId''',
            ),
          ).called(1);
        });

        test('returns release artifact if release artifact exists', () async {
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => [releaseArtifact]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.getReleaseArtifact(
              appId: app.appId,
              releaseId: releaseId,
              arch: arch.arch,
              platform: releasePlatform,
            ),
          );

          expect(result, releaseArtifact);
          verify(() => progress.complete()).called(1);
        });
      });

      group('maybeGetReleaseArtifact', () {
        test('exits with code 70 if fetching release artifact fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.maybeGetReleaseArtifact(
                appId: app.appId,
                releaseId: releaseId,
                arch: arch.arch,
                platform: releasePlatform,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );

          verify(() => progress.fail(error)).called(1);
        });

        test('returns null if release artifact does not exist', () async {
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => []);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: app.appId,
              releaseId: releaseId,
              arch: arch.arch,
              platform: releasePlatform,
            ),
          );

          expect(result, isNull);
          verify(() => progress.complete()).called(1);
        });

        test('returns release artifact if release artifact exists', () async {
          when(
            () => codePushClient.getReleaseArtifacts(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
            ),
          ).thenAnswer((_) async => [releaseArtifact]);

          final result = await runWithOverrides(
            () => codePushClientWrapper.maybeGetReleaseArtifact(
              appId: app.appId,
              releaseId: releaseId,
              arch: arch.arch,
              platform: releasePlatform,
            ),
          );

          expect(result, releaseArtifact);
          verify(() => progress.complete()).called(1);
        });
      });

      group('androidReleaseArtifactSources', () {
        final aabPath = p.join('path', 'to', 'app.aab');

        String libappPath(Arch arch, {String? flavor}) => p.join(
          projectRoot.path,
          'build',
          'app',
          'intermediates',
          'stripped_native_libs',
          flavor != null ? '${flavor}Release' : 'release',
          'out',
          'lib',
          arch.androidBuildPath,
          'libapp.so',
        );

        void setUpProjectRoot({String? flavor}) {
          File(p.join(projectRoot.path, aabPath)).createSync(recursive: true);
          for (final arch in Arch.values) {
            File(libappPath(arch, flavor: flavor))
              ..createSync(recursive: true)
              ..writeAsStringSync('${flavor ?? ''}${arch.arch}');
          }
        }

        Future<List<ReleaseArtifactSource>> prepare({
          String? aab,
          String? flavor,
        }) => runWithOverrides(
          () => codePushClientWrapper.androidReleaseArtifactSources(
            platform: ReleasePlatform.android,
            projectRoot: projectRoot.path,
            aabPath: aab ?? p.join(projectRoot.path, aabPath),
            architectures: Arch.values,
            flavor: flavor,
          ),
        );

        test('exits with code 70 when artifacts cannot be found', () async {
          await expectLater(prepare, exitsWithCode(ExitCode.software));

          verify(
            () => progress.fail(
              any(that: contains('Cannot find release build artifacts')),
            ),
          ).called(1);
        });

        test('returns the libapp.so of each arch in the strip output, where '
            'it is, and the aab, when the aab cannot be read', () async {
          setUpProjectRoot();

          final artifacts = await prepare();

          expect(
            artifacts,
            equals([
              for (final arch in Arch.values)
                ReleaseArtifactSource(
                  path: libappPath(arch),
                  name: arch.arch,
                  arch: arch.arch,
                  platform: ReleasePlatform.android,
                  canSideload: false,
                ),
              ReleaseArtifactSource(
                path: p.join(projectRoot.path, aabPath),
                name: 'aab',
                arch: 'aab',
                platform: ReleasePlatform.android,
                canSideload: true,
              ),
            ]),
          );
          verify(() => logger.progress('Preparing artifacts')).called(1);
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
          verifyNever(
            () => codePushClient.createReleaseArtifact(
              appId: any(named: 'appId'),
              artifactPath: any(named: 'artifactPath'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
            ),
          );
        });

        test('looks in the flavor build directory when a flavor is '
            'provided', () async {
          const flavorName = 'myFlavor';
          setUpProjectRoot(flavor: flavorName);

          final artifacts = await prepare(flavor: flavorName);

          expect(
            artifacts
                .take(Arch.values.length)
                .map((a) => File(a.path).readAsStringSync()),
            equals([for (final arch in Arch.values) '$flavorName${arch.arch}']),
          );
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test(
          'skips arches whose libapp.so is missing (abiFilters case)',
          () async {
            setUpProjectRoot();
            // Simulate AGP filtering: remove armeabi-v7a libapp.so to mirror
            // a project with ndk.abiFilters that excludes arm32.
            const missingArch = Arch.arm32;
            File(libappPath(missingArch)).deleteSync();

            final artifacts = await prepare();

            // One artifact per surviving arch, plus one for the aab.
            expect(artifacts, hasLength(Arch.values.length - 1 + 1));
            expect(
              artifacts.map((a) => a.arch),
              isNot(contains(missingArch.arch)),
            );
            verify(() => progress.complete()).called(1);
            verifyNever(() => progress.fail(any()));
          },
        );

        test(
          'exits with code 70 when every requested arch is missing',
          () async {
            // Create the archs directory but no libapp.so files inside it.
            // This mirrors AGP producing an empty strip output (all archs
            // filtered out).
            for (final arch in Arch.values) {
              File(libappPath(arch)).parent.createSync(recursive: true);
            }
            File(p.join(projectRoot.path, aabPath)).createSync(recursive: true);

            await expectLater(prepare, exitsWithCode(ExitCode.software));

            verify(
              () => progress.fail(
                any(
                  that: contains('No architecture artifacts found to upload'),
                ),
              ),
            ).called(1);
            verifyNever(() => progress.complete());
          },
        );

        test(
          'takes each libapp.so from the aab, as it is uploaded, even when '
          'the strip output is empty',
          () async {
            // The strip output dirs exist but contain no libapp.so, as happens
            // when AGP's strip task emits nothing on Flutter 3.44+. The
            // libraries still ship inside the aab, which is read first.
            for (final arch in Arch.values) {
              File(libappPath(arch)).parent.createSync(recursive: true);
            }
            // A real aab containing base/lib/<arch>/libapp.so for three arches.
            final aab = File(
              p.join(fixturesDirectory, 'aabs', 'changed_asset.aab'),
            );

            final systemTemp = createSystemTemp();
            late final List<ReleaseArtifactSource> artifacts;
            await runWithSystemTemp(
              systemTemp,
              () async => artifacts = await prepare(aab: aab.path),
            );

            // Nothing is extracted or copied until the upload.
            expect(systemTemp.listSync(), isEmpty);
            expect(
              artifacts,
              equals([
                for (final arch in [Arch.arm32, Arch.arm64, Arch.x86_64])
                  ReleaseArtifactSource(
                    path: aab.absolute.path,
                    packaging: ReleaseArtifactPackaging.zipEntry,
                    entry: 'base/lib/${arch.androidBuildPath}/libapp.so',
                    name: arch.arch,
                    arch: arch.arch,
                    platform: ReleasePlatform.android,
                    canSideload: false,
                  ),
                ReleaseArtifactSource(
                  path: aab.absolute.path,
                  name: 'aab',
                  arch: 'aab',
                  platform: ReleasePlatform.android,
                  canSideload: true,
                ),
              ]),
            );
            verify(() => progress.complete()).called(1);
            verifyNever(() => progress.fail(any()));
          },
        );

        test(
          'falls back to the strip output, before uploading anything, when a '
          'libapp.so in the aab is damaged',
          () async {
            setUpProjectRoot();
            final aab = File(p.join(projectRoot.path, 'damaged.aab'))
              ..writeAsBytesSync(
                damagedZipBytes(entryName: 'base/lib/arm64-v8a/libapp.so'),
              );

            final artifacts = await prepare(aab: aab.path);

            expect(
              artifacts.take(Arch.values.length).map((a) => a.path),
              equals([for (final arch in Arch.values) libappPath(arch)]),
            );
            verifyNever(() => progress.fail(any()));
          },
        );

        test(
          'exits when the aab packages libapp.so only for archs not '
          'requested, rather than reading the strip output',
          () async {
            setUpProjectRoot();
            final aab = File(p.join(projectRoot.path, 'other.aab'))
              ..writeAsBytesSync(
                ZipEncoder().encode(
                  Archive()..addFile(
                    ArchiveFile.string('base/lib/mips/libapp.so', 'x'),
                  ),
                ),
              );

            await expectLater(
              () => prepare(aab: aab.path),
              exitsWithCode(ExitCode.software),
            );
            verify(
              () => progress.fail(
                any(
                  that: contains('No architecture artifacts found to upload'),
                ),
              ),
            ).called(1);
          },
        );

        test(
          'fails with an accurate message when the aab has no libapp.so',
          () async {
            // A real aab that packages a native lib but no libapp.so, as
            // happens when a custom Gradle build drops the Dart library before
            // bundling (https://github.com/shorebirdtech/shorebird/issues/3813).
            final archive = Archive()
              ..addFile(
                ArchiveFile.string('base/lib/arm64-v8a/libflutter.so', 'so'),
              );
            final aab = File(p.join(projectRoot.path, 'no_libapp.aab'))
              ..createSync(recursive: true)
              ..writeAsBytesSync(ZipEncoder().encode(archive));

            await expectLater(
              () => prepare(aab: aab.path),
              exitsWithCode(ExitCode.software),
            );

            verify(
              () => progress.fail(
                any(
                  that: contains(
                    'does not contain libapp.so for any architecture',
                  ),
                ),
              ),
            ).called(1);
          },
        );
      });

      group('androidArchiveReleaseArtifactSources', () {
        late File aar;

        void writeAar(Iterable<Arch> archs) {
          final archive = Archive();
          for (final arch in archs) {
            archive.addFile(
              ArchiveFile.string(
                'jni/${arch.androidBuildPath}/libapp.so',
                arch.arch,
              ),
            );
          }
          archive.addFile(ArchiveFile.string('AndroidManifest.xml', '<x/>'));
          aar = File(p.join(projectRoot.path, 'flutter_release-1.0.aar'))
            ..writeAsBytesSync(ZipEncoder().encode(archive));
        }

        Future<List<ReleaseArtifactSource>> prepare() => runWithOverrides(
          () => codePushClientWrapper.androidArchiveReleaseArtifactSources(
            platform: ReleasePlatform.android,
            aarPath: aar.path,
            architectures: Arch.values,
          ),
        );

        test('returns the libapp.so of each arch, to be taken from the aar '
            'as it is uploaded, and the aar', () async {
          writeAar(Arch.values);

          final artifacts = await prepare();

          expect(
            artifacts,
            equals([
              for (final arch in Arch.values)
                ReleaseArtifactSource(
                  path: aar.absolute.path,
                  packaging: ReleaseArtifactPackaging.zipEntry,
                  entry: 'jni/${arch.androidBuildPath}/libapp.so',
                  name: arch.arch,
                  arch: arch.arch,
                  platform: ReleasePlatform.android,
                  canSideload: false,
                ),
              ReleaseArtifactSource(
                path: aar.absolute.path,
                name: 'aar',
                arch: 'aar',
                platform: ReleasePlatform.android,
                canSideload: false,
              ),
            ]),
          );
          verify(() => logger.progress('Preparing artifacts')).called(1);
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test('skips archs with no libapp.so and returns the rest', () async {
          const missingArch = Arch.x86_64;
          writeAar(Arch.values.where((arch) => arch != missingArch));

          final artifacts = await prepare();

          // One artifact per surviving arch, plus one for the aar.
          expect(artifacts, hasLength(Arch.values.length));
          expect(
            artifacts.map((a) => a.arch),
            isNot(contains(missingArch.arch)),
          );
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test(
          'exits with code 70 when every requested arch is missing',
          () async {
            writeAar(const []);

            await expectLater(prepare, exitsWithCode(ExitCode.software));

            verify(
              () => progress.fail(
                any(
                  that: allOf(
                    contains('No architecture artifacts found to upload'),
                    contains('  - ${Arch.arm64.androidBuildPath}\n'),
                  ),
                ),
              ),
            ).called(1);
            verifyNever(() => progress.complete());
          },
        );

        test('exits with code 70, before uploading anything, when any entry '
            'of the aar is damaged', () async {
          aar = File(p.join(projectRoot.path, 'flutter_release-1.0.aar'))
            ..writeAsBytesSync(damagedZipBytes(entryName: 'classes.jar'));

          await expectLater(prepare, exitsWithCode(ExitCode.software));

          verify(
            () => progress.fail(any(that: startsWith('Could not read'))),
          ).called(1);
        });

        test('exits with code 70 when the aar cannot be read', () async {
          aar = File(p.join(projectRoot.path, 'flutter_release-1.0.aar'))
            ..writeAsStringSync('not a zip');

          await expectLater(prepare, exitsWithCode(ExitCode.software));

          verify(
            () => progress.fail(any(that: startsWith('Could not read'))),
          ).called(1);
        });
      });

      group('uploadReleaseArtifacts', () {
        late File firstFile;
        late File secondFile;
        late List<ReleaseArtifactSource> artifacts;

        setUp(() {
          final dir = Directory.systemTemp.createTempSync();
          firstFile = File(p.join(dir.path, 'runner.app.zip'))
            ..writeAsStringSync('runner');
          secondFile = File(p.join(dir.path, 'supplement.zip'))
            ..writeAsStringSync('supplement');
          artifacts = [
            ReleaseArtifactSource(
              path: firstFile.path,
              name: 'runner.app',
              arch: 'runner',
              platform: ReleasePlatform.ios,
              canSideload: true,
              podfileLockHash: 'podfile-lock-hash',
              packageResolvedHash: 'package-resolved-hash',
              nativePluginsHash: 'native-plugins-hash',
            ),
            ReleaseArtifactSource(
              path: secondFile.path,
              name: 'supplement',
              arch: 'ios_supplement',
              platform: ReleasePlatform.ios,
              canSideload: false,
            ),
          ];
        });

        Future<void> upload({String? message}) => runWithOverrides(
          () => message == null
              ? codePushClientWrapper.uploadReleaseArtifacts(
                  appId: app.appId,
                  releaseId: releaseId,
                  sources: artifacts,
                )
              : codePushClientWrapper.uploadReleaseArtifacts(
                  appId: app.appId,
                  releaseId: releaseId,
                  sources: artifacts,
                  message: message,
                ),
        );

        void stubCreateReleaseArtifact(Object? error, {String? arch}) {
          final stub = when(
            () => codePushClient.createReleaseArtifact(
              artifactPath: any(named: 'artifactPath'),
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: arch ?? any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
            ),
          );
          if (error == null) {
            stub.thenAnswer((_) async {});
          } else {
            stub.thenThrow(error);
          }
        }

        setUp(() => stubCreateReleaseArtifact(null));

        group('packaging', () {
          late Directory systemTemp;
          late Directory uploadsDirectory;

          /// What each upload's file held, by arch, read as it was uploaded,
          /// and what was in the system temp directory at that moment.
          late Map<String, File> uploadedFiles;
          late Map<String, List<String>> tempAtUpload;

          setUp(() {
            systemTemp = createSystemTemp();
            uploadsDirectory = createSystemTemp();
            uploadedFiles = {};
            tempAtUpload = {};
            when(
              () => ditto.archive(
                source: any(named: 'source'),
                destination: any(named: 'destination'),
              ),
            ).thenAnswer((invocation) async {
              final destination =
                  invocation.namedArguments[#destination] as String;
              File(destination).createSync(recursive: true);
            });
            when(
              () => codePushClient.createReleaseArtifact(
                artifactPath: any(named: 'artifactPath'),
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                arch: any(named: 'arch'),
                platform: any(named: 'platform'),
                hash: any(named: 'hash'),
                canSideload: any(named: 'canSideload'),
                podfileLockHash: any(named: 'podfileLockHash'),
                packageResolvedHash: any(named: 'packageResolvedHash'),
                nativePluginsHash: any(named: 'nativePluginsHash'),
              ),
            ).thenAnswer((invocation) async {
              final arch = invocation.namedArguments[#arch] as String;
              final path = invocation.namedArguments[#artifactPath] as String;
              // Copied, since a package is deleted once it is uploaded.
              final copy = File(p.join(uploadsDirectory.path, arch));
              File(path).copySync(copy.path);
              uploadedFiles[arch] = copy;
              tempAtUpload[arch] = [
                for (final entity in systemTemp.listSync(recursive: true))
                  if (entity is File)
                    p.relative(entity.path, from: systemTemp.path),
              ];
            });
          });

          Future<void> uploadSources(List<ReleaseArtifactSource> sources) =>
              runWithSystemTemp(
                systemTemp,
                () => runWithOverrides(
                  () => codePushClientWrapper.uploadReleaseArtifacts(
                    appId: app.appId,
                    releaseId: releaseId,
                    sources: sources,
                  ),
                ),
              );

          Directory directory(String path) =>
              Directory(p.join(projectRoot.path, path))
                ..createSync(recursive: true);

          List<String> zipEntries(File zip) => ZipDecoder()
              .decodeBytes(zip.readAsBytesSync())
              .files
              .map((f) => f.name)
              .toList();

          test('uploads a file in place, writing nothing', () async {
            final file = File(p.join(projectRoot.path, 'app.aab'))
              ..writeAsStringSync('aab');

            await uploadSources([
              ReleaseArtifactSource(
                path: file.path,
                name: 'aab',
                arch: 'aab',
                platform: ReleasePlatform.android,
                canSideload: true,
              ),
            ]);

            verify(
              () => codePushClient.createReleaseArtifact(
                artifactPath: file.path,
                appId: app.appId,
                releaseId: releaseId,
                arch: 'aab',
                platform: ReleasePlatform.android,
                hash: '${crypto.sha256.convert(utf8.encode('aab'))}',
                canSideload: true,
                podfileLockHash: null,
              ),
            ).called(1);
            expect(tempAtUpload['aab'], isEmpty);
          });

          test('zips a directory, under its zip name', () async {
            final release = directory(p.join('build', 'Release'));
            File(p.join(release.path, 'app.exe')).writeAsStringSync('exe');
            final supplement = directory(p.join('build', 'supplement'));
            File(
              p.join(supplement.path, 'obfuscation_map.json'),
            ).writeAsStringSync('{}');

            await uploadSources([
              ReleaseArtifactSource(
                path: release.path,
                packaging: ReleaseArtifactPackaging.zip,
                name: 'Windows release (exe)',
                arch: primaryWindowsReleaseArtifactArch,
                platform: ReleasePlatform.windows,
                canSideload: true,
              ),
              ReleaseArtifactSource(
                path: supplement.path,
                packaging: ReleaseArtifactPackaging.zip,
                zipName: 'windows_supplement',
                name: 'supplement',
                arch: 'windows_supplement',
                platform: ReleasePlatform.windows,
                canSideload: false,
              ),
            ]);

            expect(
              tempAtUpload[primaryWindowsReleaseArtifactArch]!.map(p.basename),
              equals(['Release.zip']),
            );
            expect(
              zipEntries(uploadedFiles[primaryWindowsReleaseArtifactArch]!),
              contains(endsWith('app.exe')),
            );
            expect(
              tempAtUpload['windows_supplement']!.map(p.basename),
              equals(['windows_supplement.zip']),
            );
            expect(
              zipEntries(uploadedFiles['windows_supplement']!),
              contains(endsWith('obfuscation_map.json')),
            );
          });

          test('zips an xcarchive without its .dylib files', () async {
            final xcarchive = directory(p.join('build', 'app.xcarchive'));
            File(
              p.join(xcarchive.path, 'Info.plist'),
            ).writeAsStringSync('plist');
            final dylib = File(p.join(xcarchive.path, 'Products', 'a.dylib'))
              ..createSync(recursive: true)
              ..writeAsStringSync('dylib');

            await uploadSources([
              ReleaseArtifactSource(
                path: xcarchive.path,
                packaging: ReleaseArtifactPackaging.xcarchive,
                name: 'xcarchive',
                arch: 'xcarchive',
                platform: ReleasePlatform.ios,
                canSideload: false,
                podfileLockHash: 'podfile-lock-hash',
                packageResolvedHash: 'package-resolved-hash',
                nativePluginsHash: 'native-plugins-hash',
              ),
            ]);

            verify(
              () => codePushClient.createReleaseArtifact(
                artifactPath: any(
                  named: 'artifactPath',
                  that: endsWith('app.xcarchive.zip'),
                ),
                appId: app.appId,
                releaseId: releaseId,
                arch: 'xcarchive',
                platform: ReleasePlatform.ios,
                hash: any(named: 'hash'),
                canSideload: false,
                podfileLockHash: 'podfile-lock-hash',
                packageResolvedHash: 'package-resolved-hash',
                nativePluginsHash: 'native-plugins-hash',
              ),
            ).called(1);
            final names = zipEntries(uploadedFiles['xcarchive']!);
            expect(names, contains(endsWith('Info.plist')));
            expect(names, isNot(contains(endsWith('.dylib'))));
            // The thinned copy is gone before the zip is uploaded.
            expect(
              tempAtUpload['xcarchive']!.map(p.basename),
              equals(['app.xcarchive.zip']),
            );
            // The build's own xcarchive is left alone.
            expect(dylib.existsSync(), isTrue);
          });

          test('archives a macOS app with ditto', () async {
            final app = directory(p.join('build', 'Runner.app'));

            await uploadSources([
              ReleaseArtifactSource(
                path: app.path,
                packaging: ReleaseArtifactPackaging.ditto,
                name: 'app',
                arch: 'app',
                platform: ReleasePlatform.macos,
                canSideload: true,
              ),
            ]);

            verify(
              () => ditto.archive(
                source: app.path,
                destination: any(
                  named: 'destination',
                  that: endsWith('Runner.app.zip'),
                ),
              ),
            ).called(1);
            expect(
              tempAtUpload['app']!.map(p.basename),
              equals(['Runner.app.zip']),
            );
          });

          test('extracts a zip entry, from the archive as it is now', () async {
            final archive = Archive()
              ..addFile(
                ArchiveFile.string('base/lib/arm64-v8a/libapp.so', 'dart'),
              );
            final aab = File(p.join(projectRoot.path, 'app.aab'))
              ..writeAsBytesSync(ZipEncoder().encode(archive));

            await uploadSources([
              ReleaseArtifactSource(
                path: aab.path,
                packaging: ReleaseArtifactPackaging.zipEntry,
                entry: 'base/lib/arm64-v8a/libapp.so',
                name: 'aarch64',
                arch: 'aarch64',
                platform: ReleasePlatform.android,
                canSideload: false,
              ),
            ]);

            expect(uploadedFiles['aarch64']!.readAsStringSync(), 'dart');
            expect(
              tempAtUpload['aarch64']!.map(p.basename),
              equals(['libapp.so']),
            );
            expect(systemTemp.listSync(), isEmpty);
          });

          test('exits when an entry is not in the archive', () async {
            final aab = File(p.join(projectRoot.path, 'app.aab'))
              ..writeAsBytesSync(ZipEncoder().encode(Archive()));

            await expectLater(
              () => uploadSources([
                ReleaseArtifactSource(
                  path: aab.path,
                  packaging: ReleaseArtifactPackaging.zipEntry,
                  entry: 'base/lib/arm64-v8a/libapp.so',
                  name: 'aarch64',
                  arch: 'aarch64',
                  platform: ReleasePlatform.android,
                  canSideload: false,
                ),
              ]),
              exitsWithCode(ExitCode.software),
            );

            verify(
              () => progress.fail(
                any(
                  that: startsWith(
                    'Could not prepare the aarch64 artifact from ${aab.path}',
                  ),
                ),
              ),
            ).called(1);
            expect(systemTemp.listSync(), isEmpty);
          });

          test('deletes each package once it is uploaded, before packaging '
              'the next', () async {
            final xcarchive = directory(p.join('build', 'app.xcarchive'));
            File(
              p.join(xcarchive.path, 'Info.plist'),
            ).writeAsStringSync('plist');
            final runner = directory(p.join('build', 'Runner.app'));
            File(p.join(runner.path, 'Runner')).writeAsStringSync('runner');

            await uploadSources([
              ReleaseArtifactSource(
                path: xcarchive.path,
                packaging: ReleaseArtifactPackaging.xcarchive,
                name: 'xcarchive',
                arch: 'xcarchive',
                platform: ReleasePlatform.ios,
                canSideload: false,
              ),
              ReleaseArtifactSource(
                path: runner.path,
                packaging: ReleaseArtifactPackaging.zip,
                name: 'runner.app',
                arch: 'runner',
                platform: ReleasePlatform.ios,
                canSideload: true,
              ),
            ]);

            // Only the package being uploaded is on disk at any time.
            expect(
              tempAtUpload['xcarchive']!.map(p.basename),
              equals(['app.xcarchive.zip']),
            );
            expect(
              tempAtUpload['runner']!.map(p.basename),
              equals(['Runner.app.zip']),
            );
            expect(systemTemp.listSync(), isEmpty);
          });

          test('deletes the package when its upload fails', () async {
            when(
              () => codePushClient.createReleaseArtifact(
                artifactPath: any(named: 'artifactPath'),
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                arch: any(named: 'arch'),
                platform: any(named: 'platform'),
                hash: any(named: 'hash'),
                canSideload: any(named: 'canSideload'),
                podfileLockHash: any(named: 'podfileLockHash'),
                packageResolvedHash: any(named: 'packageResolvedHash'),
                nativePluginsHash: any(named: 'nativePluginsHash'),
              ),
            ).thenThrow(Exception('oh no'));
            final release = directory(p.join('build', 'Release'));

            await expectLater(
              () => uploadSources([
                ReleaseArtifactSource(
                  path: release.path,
                  packaging: ReleaseArtifactPackaging.zip,
                  name: 'Windows release (exe)',
                  arch: primaryWindowsReleaseArtifactArch,
                  platform: ReleasePlatform.windows,
                  canSideload: true,
                ),
              ]),
              exitsWithCode(ExitCode.software),
            );

            expect(systemTemp.listSync(), isEmpty);
          });
        });

        test('uploads each artifact with what it says about itself', () async {
          await upload();

          verify(() => logger.progress('Uploading artifacts')).called(1);
          verify(
            () => codePushClient.createReleaseArtifact(
              appId: app.appId,
              artifactPath: firstFile.path,
              releaseId: releaseId,
              arch: 'runner',
              platform: ReleasePlatform.ios,
              hash: '${crypto.sha256.convert(utf8.encode('runner'))}',
              canSideload: true,
              podfileLockHash: 'podfile-lock-hash',
              packageResolvedHash: 'package-resolved-hash',
              nativePluginsHash: 'native-plugins-hash',
            ),
          ).called(1);
          verify(
            () => codePushClient.createReleaseArtifact(
              appId: app.appId,
              artifactPath: secondFile.path,
              releaseId: releaseId,
              arch: 'ios_supplement',
              platform: ReleasePlatform.ios,
              hash: '${crypto.sha256.convert(utf8.encode('supplement'))}',
              canSideload: false,
              podfileLockHash: null,
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test('records how the build is signed on each artifact', () async {
          const signing = ArtifactSigningRequest(
            mode: ReleaseSigningMode.managed,
            keyId: 7,
          );
          when(
            () => codePushClient.createReleaseArtifact(
              artifactPath: any(named: 'artifactPath'),
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
              signing: any(named: 'signing'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.uploadReleaseArtifacts(
              appId: app.appId,
              releaseId: releaseId,
              sources: artifacts,
              signing: signing,
            ),
          );

          verify(
            () => codePushClient.createReleaseArtifact(
              artifactPath: any(named: 'artifactPath'),
              appId: app.appId,
              releaseId: releaseId,
              arch: any(named: 'arch'),
              platform: ReleasePlatform.ios,
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
              signing: signing,
            ),
          ).called(2);
        });

        test('uploads the artifacts in the order given', () async {
          await upload();

          Object? uploadOf(String arch) => codePushClient.createReleaseArtifact(
            artifactPath: any(named: 'artifactPath'),
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            arch: arch,
            platform: any(named: 'platform'),
            hash: any(named: 'hash'),
            canSideload: any(named: 'canSideload'),
            podfileLockHash: any(named: 'podfileLockHash'),
            packageResolvedHash: any(named: 'packageResolvedHash'),
            nativePluginsHash: any(named: 'nativePluginsHash'),
          );
          verifyInOrder([
            () => uploadOf('runner'),
            () => uploadOf('ios_supplement'),
          ]);
        });

        test('shows the given message while uploading', () async {
          await upload(message: 'Uploading supplement artifacts');

          verify(
            () => logger.progress('Uploading supplement artifacts'),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });

        test('completes without uploading when given no artifacts', () async {
          artifacts = [];

          await upload();

          verifyNever(
            () => codePushClient.createReleaseArtifact(
              artifactPath: any(named: 'artifactPath'),
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
            ),
          );
          verify(() => progress.complete()).called(1);
        });

        test('logs and continues when an artifact already exists', () async {
          stubCreateReleaseArtifact(
            const CodePushConflictException(message: 'exists'),
            arch: 'runner',
          );

          await upload();

          verify(
            () => logger.info(
              any(
                that: contains(
                  'runner.app artifact already exists, continuing',
                ),
              ),
            ),
          ).called(1);
          verify(
            () => codePushClient.createReleaseArtifact(
              artifactPath: secondFile.path,
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'ios_supplement',
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test('logs once per artifact that already exists', () async {
          stubCreateReleaseArtifact(
            const CodePushConflictException(message: 'exists'),
          );

          await upload();

          verify(
            () => logger.info(any(that: contains('already exists'))),
          ).called(artifacts.length);
          verify(() => progress.complete()).called(1);
          verifyNever(() => progress.fail(any()));
        });

        test('exits with code 70 when uploading an artifact fails', () async {
          stubCreateReleaseArtifact(Exception('oh no'), arch: 'runner');

          await expectLater(upload, exitsWithCode(ExitCode.software));

          verify(
            () => progress.fail(
              'Error uploading runner.app artifact: Exception: oh no',
            ),
          ).called(1);
          verifyNever(() => progress.complete());
          // The remaining artifacts are not uploaded.
          verifyNever(
            () => codePushClient.createReleaseArtifact(
              artifactPath: any(named: 'artifactPath'),
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              arch: 'ios_supplement',
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              canSideload: any(named: 'canSideload'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
            ),
          );
        });

        test(
          'exits when the release is signed differently on its platform',
          () async {
            stubCreateReleaseArtifact(
              const CodePushConflictException(
                message: 'signed differently',
                response: ErrorResponse(
                  code: CodePushClientWrapper.conflictingSigningErrorCode,
                  message: 'signed differently',
                ),
              ),
            );

            await expectLater(upload, exitsWithCode(ExitCode.software));

            verify(() => progress.fail('signed differently')).called(1);
            verifyNever(
              () => logger.info(any(that: contains('already exists'))),
            );
          },
        );

        test(
          'exits with code 70 when storage rejects an upload with a 409',
          () async {
            stubCreateReleaseArtifact(
              const CodePushUploadException(
                message: 'Failed to upload artifact (Conflict 409)',
                statusCode: HttpStatus.conflict,
              ),
            );

            await expectLater(upload, exitsWithCode(ExitCode.software));

            verifyNever(
              () => logger.info(any(that: contains('already exists'))),
            );
            verify(
              () => progress.fail(
                any(that: startsWith('Error uploading runner.app artifact')),
              ),
            ).called(1);
          },
        );

        test('tells the user to upgrade when the server requires it', () async {
          stubCreateReleaseArtifact(
            const CodePushUpgradeRequiredException(message: 'upgrade'),
          );

          await expectLater(upload, exitsWithCode(ExitCode.software));

          verify(() => progress.fail()).called(1);
          verify(
            () => logger.err('Your version of shorebird is out of date.'),
          ).called(1);
          verifyNever(() => progress.complete());
        });
      });
    });

    group('symbols', () {
      const patchId = 9;
      const arch = 'aarch64';

      late File symbols;
      late String? uploadedPath;
      late List<int>? uploadedBytes;

      /// Records what reached the upload, which runs before the compressed
      /// copy is deleted.
      Future<void> record(Invocation invocation) async {
        uploadedPath = invocation.namedArguments[#symbolsPath] as String;
        uploadedBytes = File(uploadedPath!).readAsBytesSync();
      }

      setUp(() {
        uploadedPath = null;
        uploadedBytes = null;
        symbols = File(p.join(projectRoot.path, 'app.sbsymbols'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(List<int>.filled(64, 3));
      });

      group('createReleaseSymbols', () {
        void stubCreateReleaseSymbols({Object? error}) {
          final stub = when(
            () => codePushClient.createReleaseSymbols(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              arch: any(named: 'arch'),
              format: any(named: 'format'),
              compression: any(named: 'compression'),
              symbolsPath: any(named: 'symbolsPath'),
            ),
          );
          if (error == null) {
            stub.thenAnswer(record);
          } else {
            stub.thenThrow(error);
          }
        }

        Future<void> createSymbols() => runWithOverrides(
          () => codePushClientWrapper.createReleaseSymbols(
            appId: app.appId,
            releaseId: releaseId,
            platform: ReleasePlatform.android,
            arch: arch,
            format: SymbolsFormat.sbsymbols,
            symbols: symbols,
          ),
        );

        test('uploads the symbols gzipped', () async {
          stubCreateReleaseSymbols();

          await createSymbols();

          verify(
            () => codePushClient.createReleaseSymbols(
              appId: app.appId,
              releaseId: releaseId,
              platform: ReleasePlatform.android,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              compression: SymbolsCompression.gzip,
              symbolsPath: any(named: 'symbolsPath'),
            ),
          ).called(1);
          expect(
            gzip.decode(uploadedBytes!),
            equals(symbols.readAsBytesSync()),
          );
          verify(() => progress.complete()).called(1);
        });

        test('deletes the compressed copy it made', () async {
          stubCreateReleaseSymbols();

          await createSymbols();

          expect(File(uploadedPath!).existsSync(), isFalse);
        });

        group('when the upload fails', () {
          setUp(() {
            stubCreateReleaseSymbols(
              error: Exception('no crash reporting on this plan'),
            );
          });

          test('says it was skipped and carries on', () async {
            await expectLater(createSymbols(), completes);

            verify(
              () => progress.complete(
                'Skipped $arch sbsymbols for release $releaseId',
              ),
            ).called(1);
            verify(
              () => logger.detail(
                any(that: contains('no crash reporting on this plan')),
              ),
            ).called(1);
          });
        });
      });

      group('createPatchSymbols', () {
        test('uploads the symbols gzipped', () async {
          when(
            () => codePushClient.createPatchSymbols(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              platform: any(named: 'platform'),
              arch: any(named: 'arch'),
              format: any(named: 'format'),
              compression: any(named: 'compression'),
              symbolsPath: any(named: 'symbolsPath'),
            ),
          ).thenAnswer(record);

          await runWithOverrides(
            () => codePushClientWrapper.createPatchSymbols(
              appId: app.appId,
              patchId: patchId,
              platform: ReleasePlatform.ios,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              symbols: symbols,
            ),
          );

          verify(
            () => codePushClient.createPatchSymbols(
              appId: app.appId,
              patchId: patchId,
              platform: ReleasePlatform.ios,
              arch: arch,
              format: SymbolsFormat.sbsymbols,
              compression: SymbolsCompression.gzip,
              symbolsPath: any(named: 'symbolsPath'),
            ),
          ).called(1);
          expect(
            gzip.decode(uploadedBytes!),
            equals(symbols.readAsBytesSync()),
          );
        });
      });
    });

    group('updateReleaseStatus', () {
      test('exits with code 70 when updating release status fails', () async {
        when(
          () => codePushClient.updateReleaseStatus(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            status: any(named: 'status'),
          ),
        ).thenThrow(Exception('oh no'));

        await expectLater(
          () async => runWithOverrides(
            () => codePushClientWrapper.updateReleaseStatus(
              appId: app.appId,
              releaseId: releaseId,
              platform: releasePlatform,
              status: ReleaseStatus.active,
            ),
          ),
          exitsWithCode(ExitCode.software),
        );
      });

      test('completes when updating release status succeeds', () async {
        when(
          () => codePushClient.updateReleaseStatus(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            status: any(named: 'status'),
          ),
        ).thenAnswer((_) async {});

        await runWithOverrides(
          () => codePushClientWrapper.updateReleaseStatus(
            appId: app.appId,
            releaseId: releaseId,
            platform: releasePlatform,
            status: ReleaseStatus.active,
          ),
        );

        verify(
          () => codePushClient.updateReleaseStatus(
            appId: app.appId,
            releaseId: releaseId,
            platform: releasePlatform,
            status: ReleaseStatus.active,
          ),
        ).called(1);
        verify(() => progress.complete()).called(1);
      });

      group('when metadata is provided', () {
        setUp(() {
          when(
            () => codePushClient.updateReleaseStatus(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              platform: any(named: 'platform'),
              status: any(named: 'status'),
              metadata: any(named: 'metadata'),
            ),
          ).thenAnswer((_) async {});
        });

        test('updates release status with metadata as json', () async {
          await runWithOverrides(
            () => codePushClientWrapper.updateReleaseStatus(
              appId: app.appId,
              releaseId: releaseId,
              platform: releasePlatform,
              status: ReleaseStatus.active,
              metadata: {'foo': 'bar'},
            ),
          );

          verify(
            () => codePushClient.updateReleaseStatus(
              appId: app.appId,
              releaseId: releaseId,
              platform: releasePlatform,
              status: ReleaseStatus.active,
              metadata: {'foo': 'bar'},
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
        });
      });

      test('passes patch groups to the client', () async {
        when(
          () => codePushClient.updateReleaseStatus(
            appId: any(named: 'appId'),
            releaseId: any(named: 'releaseId'),
            platform: any(named: 'platform'),
            status: any(named: 'status'),
            patchGroups: any(named: 'patchGroups'),
          ),
        ).thenAnswer((_) async {});

        await runWithOverrides(
          () => codePushClientWrapper.updateReleaseStatus(
            appId: app.appId,
            releaseId: releaseId,
            platform: releasePlatform,
            status: ReleaseStatus.active,
            patchGroups: const ['stable', 'beta'],
          ),
        );

        verify(
          () => codePushClient.updateReleaseStatus(
            appId: app.appId,
            releaseId: releaseId,
            platform: releasePlatform,
            status: ReleaseStatus.active,
            patchGroups: const ['stable', 'beta'],
          ),
        ).called(1);
      });
    });

    group('patch groups', () {
      final patchGroup = PatchGroup(
        id: 1,
        appId: 'app-id',
        name: 'stable',
        createdAt: DateTime(2024),
        releases: const [],
      );

      test('forwards patch group operations', () async {
        when(
          () => codePushClient.getPatchGroups(appId: any(named: 'appId')),
        ).thenAnswer((_) async => [patchGroup]);
        when(
          () => codePushClient.getPatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
          ),
        ).thenAnswer((_) async => patchGroup);
        when(
          () => codePushClient.addReleasesToPatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            releaseIds: any(named: 'releaseIds'),
            releaseVersions: any(named: 'releaseVersions'),
          ),
        ).thenAnswer((_) async => patchGroup);
        when(
          () => codePushClient.removeReleaseFromPatchGroup(
            appId: any(named: 'appId'),
            groupName: any(named: 'groupName'),
            releaseId: any(named: 'releaseId'),
          ),
        ).thenAnswer((_) async {});

        await runWithOverrides(() async {
          expect(await codePushClientWrapper.getPatchGroups(appId: app.appId), [
            patchGroup,
          ]);
          expect(
            await codePushClientWrapper.getPatchGroup(
              appId: app.appId,
              groupName: 'stable',
            ),
            patchGroup,
          );
          expect(
            await codePushClientWrapper.addReleasesToPatchGroup(
              appId: app.appId,
              groupName: 'stable',
              releaseIds: [releaseId],
            ),
            patchGroup,
          );
          await codePushClientWrapper.removeReleaseFromPatchGroup(
            appId: app.appId,
            groupName: 'stable',
            releaseId: releaseId,
          );
        });
      });
    });

    group('patch', () {
      group('createPatch', () {
        test('exits with code 70 when creating patch fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: any(named: 'metadata'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.createPatch(
                appId: appId,
                releaseId: releaseId,
                metadata: {'foo': 'bar'},
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('returns patch when patch is successfully created', () async {
          when(
            () => codePushClient.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: any(named: 'metadata'),
            ),
          ).thenAnswer((_) async => patch);

          final result = await runWithOverrides(
            () => codePushClientWrapper.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
            ),
          );

          expect(result, patch);
          verify(() => progress.complete()).called(1);
        });
      });

      group('promotePatch', () {
        test('exits with code 70 when promoting patch fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              platforms: any(named: 'platforms'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.promotePatch(
                appId: appId,
                patchId: patchId,
                channel: channel,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes progress when patch is promoted', () async {
          when(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              platforms: any(named: 'platforms'),
            ),
          ).thenAnswer((_) async => patch);

          await runWithOverrides(
            () => codePushClientWrapper.promotePatch(
              appId: appId,
              patchId: patchId,
              channel: channel,
            ),
          );

          verify(() => progress.complete()).called(1);
        });

        test('promotes at the rollout percentage given', () async {
          when(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              platforms: any(named: 'platforms'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.promotePatch(
              appId: appId,
              patchId: patchId,
              channel: channel,
              rolloutPercentage: 12.5,
            ),
          );

          verify(
            () => logger.progress('Promoting patch to ${channel.name} (12.5%)'),
          ).called(1);
          verify(
            () => codePushClient.promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channel.id,
              rolloutPercentage: 12.5,
            ),
          ).called(1);
        });
        test('promotes on the rollout schedule given', () async {
          when(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              rolloutSteps: any(named: 'rolloutSteps'),
              rolloutPauseWeekends: any(named: 'rolloutPauseWeekends'),
              rolloutTimezone: any(named: 'rolloutTimezone'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.promotePatch(
              appId: appId,
              patchId: patchId,
              channel: channel,
              rolloutSchedule: const RolloutSchedule(
                steps: [
                  RolloutStep(percentage: 1, durationMinutes: 240),
                  RolloutStep(percentage: 100),
                ],
                pauseWeekends: true,
                timezone: 'America/New_York',
              ),
            ),
          );

          verify(
            () => logger.progress(
              'Promoting patch to ${channel.name} (1%, rising on a schedule)',
            ),
          ).called(1);
          verify(
            () => codePushClient.promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channel.id,
              rolloutSteps: const [
                RolloutStep(percentage: 1, durationMinutes: 240),
                RolloutStep(percentage: 100),
              ],
              rolloutPauseWeekends: true,
              rolloutTimezone: 'America/New_York',
            ),
          ).called(1);
        });
      });

      group('setPatchRollout', () {
        const releaseId = 7;
        const patchNumber = 1;

        Future<void> setPatchRollout() => runWithOverrides(
          () => codePushClientWrapper.setPatchRollout(
            appId: appId,
            releaseId: releaseId,
            patchId: patchId,
            patchNumber: patchNumber,
            rolloutPercentage: 50,
          ),
        );

        test('exits with code 70 when the request fails', () async {
          const error = CodePushConflictException(
            message: 'The rollout percentage can only go up.',
          );
          when(
            () => codePushClient.setPatchRollout(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
              request: any(named: 'request'),
            ),
          ).thenThrow(error);

          await expectLater(setPatchRollout, throwsA(isA<ApiErrorExit>()));
          verify(() => progress.fail('$error')).called(1);
        });

        test('completes progress when the rollout is set', () async {
          when(
            () => codePushClient.setPatchRollout(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
              request: any(named: 'request'),
            ),
          ).thenAnswer((_) async {});

          await setPatchRollout();

          verify(
            () => logger.progress('Rolling out patch $patchNumber to 50%'),
          ).called(1);
          verify(() => progress.complete()).called(1);
          verify(
            () => codePushClient.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              request: const SetPatchRolloutPercentageRequest(
                rolloutPercentage: 50,
              ),
            ),
          ).called(1);
        });

        test('sends the platforms with a percentage or a schedule', () async {
          when(
            () => codePushClient.setPatchRollout(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
              request: any(named: 'request'),
            ),
          ).thenAnswer((_) async {});
          const steps = [
            RolloutStep(percentage: 10, durationMinutes: 60),
            RolloutStep(percentage: 100),
          ];

          await runWithOverrides(
            () => codePushClientWrapper.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
              rolloutPercentage: 50,
              platforms: [ReleasePlatform.ios],
            ),
          );
          await runWithOverrides(
            () => codePushClientWrapper.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
              rolloutSchedule: const RolloutSchedule(steps: steps),
              platforms: [ReleasePlatform.ios],
            ),
          );

          verify(
            () => codePushClient.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              request: const SetPatchRolloutPercentageRequest(
                rolloutPercentage: 50,
                platforms: [ReleasePlatform.ios],
              ),
            ),
          ).called(1);
          verify(
            () => codePushClient.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              request: const SetPatchRolloutScheduleRequest(
                rolloutSteps: steps,
                rolloutPauseWeekends: false,
                platforms: [ReleasePlatform.ios],
              ),
            ),
          ).called(1);
        });

        test('throws without a percentage or a schedule', () {
          expect(
            () => runWithOverrides(
              () => codePushClientWrapper.setPatchRollout(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
                patchNumber: patchNumber,
              ),
            ),
            throwsArgumentError,
          );
        });

        test('throws given both a percentage and a schedule', () {
          expect(
            () => runWithOverrides(
              () => codePushClientWrapper.setPatchRollout(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
                patchNumber: patchNumber,
                rolloutPercentage: 50,
                rolloutSchedule: const RolloutSchedule(
                  steps: [
                    RolloutStep(percentage: 10, durationMinutes: 720),
                    RolloutStep(percentage: 100),
                  ],
                ),
              ),
            ),
            throwsArgumentError,
          );
        });

        test('sets the rollout schedule given', () async {
          when(
            () => codePushClient.setPatchRollout(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
              request: any(named: 'request'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
              rolloutSchedule: const RolloutSchedule(
                steps: [
                  RolloutStep(percentage: 10, durationMinutes: 720),
                  RolloutStep(percentage: 100),
                ],
              ),
            ),
          );

          verify(
            () => logger.progress(
              'Rolling out patch $patchNumber on a schedule from 10%',
            ),
          ).called(1);
          verify(() => progress.complete()).called(1);
          verify(
            () => codePushClient.setPatchRollout(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              request: const SetPatchRolloutScheduleRequest(
                rolloutSteps: [
                  RolloutStep(percentage: 10, durationMinutes: 720),
                  RolloutStep(percentage: 100),
                ],
                rolloutPauseWeekends: false,
              ),
            ),
          ).called(1);
        });
      });

      group('rollbackPatch', () {
        const releaseId = 7;
        const patchNumber = 1;

        test('exits with code 70 when rollback fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.rollbackPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.rollbackPatch(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
                patchNumber: patchNumber,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test(
          'leaves patch_platforms_differ for the command to report',
          () async {
            const error = CodePushConflictException(
              message: 'Upgrade the Shorebird CLI or use the console.',
              response: ErrorResponse(
                code: patchPlatformsDifferCode,
                message: 'Upgrade the Shorebird CLI or use the console.',
              ),
            );
            when(
              () => codePushClient.rollbackPatch(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                patchId: any(named: 'patchId'),
              ),
            ).thenThrow(error);

            await expectLater(
              () async => runWithOverrides(
                () => codePushClientWrapper.rollbackPatch(
                  appId: appId,
                  releaseId: releaseId,
                  patchId: patchId,
                  patchNumber: patchNumber,
                ),
              ),
              throwsA(
                isA<ApiErrorExit>().having((e) => e.error, 'error', error),
              ),
            );
            verify(() => progress.fail()).called(1);
            verifyNever(() => progress.fail(any()));
            verifyNever(() => logger.info(any(that: contains('Error code'))));
          },
        );

        test('completes progress when patch is rolled back', () async {
          when(
            () => codePushClient.rollbackPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenAnswer((_) async => true);

          final changed = await runWithOverrides(
            () => codePushClientWrapper.rollbackPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
            ),
          );

          expect(changed, isTrue);
          verify(() => progress.complete()).called(1);
        });

        test('forwards the no-op result from the client', () async {
          when(
            () => codePushClient.rollbackPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenAnswer((_) async => false);

          final changed = await runWithOverrides(
            () => codePushClientWrapper.rollbackPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
            ),
          );

          expect(changed, isFalse);
          verify(
            () => progress.complete(
              'No change: patch $patchNumber was already rolled back',
            ),
          ).called(1);
        });

        test(
          'omits patch number from progress label when not provided',
          () async {
            when(
              () => codePushClient.rollbackPatch(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                patchId: any(named: 'patchId'),
              ),
            ).thenAnswer((_) async => true);

            await runWithOverrides(
              () => codePushClientWrapper.rollbackPatch(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
              ),
            );

            verify(() => logger.progress('Rolling back patch')).called(1);
          },
        );
      });

      group('rollforwardPatch', () {
        const releaseId = 7;
        const patchNumber = 1;

        test('exits with code 70 when rollforward fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.rollforwardPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.rollforwardPatch(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
                patchNumber: patchNumber,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );
          verify(() => progress.fail(error)).called(1);
        });

        test('completes progress when patch is rolled forward', () async {
          when(
            () => codePushClient.rollforwardPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenAnswer((_) async => true);

          final changed = await runWithOverrides(
            () => codePushClientWrapper.rollforwardPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
            ),
          );

          expect(changed, isTrue);
          verify(() => progress.complete()).called(1);
        });

        test('forwards the no-op result from the client', () async {
          when(
            () => codePushClient.rollforwardPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              patchId: any(named: 'patchId'),
            ),
          ).thenAnswer((_) async => false);

          final changed = await runWithOverrides(
            () => codePushClientWrapper.rollforwardPatch(
              appId: appId,
              releaseId: releaseId,
              patchId: patchId,
              patchNumber: patchNumber,
            ),
          );

          expect(changed, isFalse);
          verify(
            () => progress.complete(
              'No change: patch $patchNumber was already active',
            ),
          ).called(1);
        });

        test(
          'omits patch number from progress label when not provided',
          () async {
            when(
              () => codePushClient.rollforwardPatch(
                appId: any(named: 'appId'),
                releaseId: any(named: 'releaseId'),
                patchId: any(named: 'patchId'),
              ),
            ).thenAnswer((_) async => true);

            await runWithOverrides(
              () => codePushClientWrapper.rollforwardPatch(
                appId: appId,
                releaseId: releaseId,
                patchId: patchId,
              ),
            );

            verify(() => logger.progress('Rolling forward patch')).called(1);
          },
        );
      });

      group('addPatchArtifacts', () {
        test('uploads the artifacts to the patch without promoting', () async {
          when(
            () => codePushClient.createPatchArtifact(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              artifactPath: any(named: 'artifactPath'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
            ),
          ).thenAnswer((_) async {});

          final result = await runWithOverrides(
            () => codePushClientWrapper.addPatchArtifacts(
              appId: appId,
              patch: patch,
              platform: releasePlatform,
              patchArtifactBundles: patchArtifactBundles,
            ),
          );

          expect(result, equals(patch));
          verify(
            () => codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: patchArtifactBundle.path,
              patchId: patchId,
              arch: arch.arch,
              platform: releasePlatform,
              hash: patchArtifactBundle.hash,
            ),
          ).called(1);
          verifyNever(
            () => codePushClient.createPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              metadata: any(named: 'metadata'),
            ),
          );
          verifyNever(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
            ),
          );
          verify(
            () => logger.success(
              '\n✅ Added ${arch.name} to Patch ${patch.number}!',
            ),
          ).called(1);
        });
      });

      group('createPatchArtifacts', () {
        test('forwards the native lockfile hashes', () async {
          when(
            () => codePushClient.createPatchArtifact(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              artifactPath: any(named: 'artifactPath'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
              podfileLockHash: any(named: 'podfileLockHash'),
              packageResolvedHash: any(named: 'packageResolvedHash'),
              nativePluginsHash: any(named: 'nativePluginsHash'),
            ),
          ).thenAnswer((_) async {});
          const bundle = PatchArtifactBundle(
            arch: 'aarch64',
            path: 'path',
            hash: 'hash',
            size: 4,
            podfileLockHash: 'podfile-lock-hash',
            packageResolvedHash: 'package-resolved-hash',
            nativePluginsHash: 'native-plugins-hash',
          );

          await runWithOverrides(
            () => codePushClientWrapper.createPatchArtifacts(
              appId: appId,
              patch: patch,
              platform: ReleasePlatform.ios,
              patchArtifactBundles: {Arch.arm64: bundle},
            ),
          );

          verify(
            () => codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: bundle.path,
              patchId: patchId,
              arch: bundle.arch,
              platform: ReleasePlatform.ios,
              hash: bundle.hash,
              podfileLockHash: 'podfile-lock-hash',
              packageResolvedHash: 'package-resolved-hash',
              nativePluginsHash: 'native-plugins-hash',
            ),
          ).called(1);
        });

        test('exits with code 70 when creating patch artifact fails', () async {
          const error = 'something went wrong';
          when(
            () => codePushClient.createPatchArtifact(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              artifactPath: any(named: 'artifactPath'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
            ),
          ).thenThrow(error);

          await expectLater(
            () async => runWithOverrides(
              () => codePushClientWrapper.createPatchArtifacts(
                appId: appId,
                patch: patch,
                platform: releasePlatform,
                patchArtifactBundles: patchArtifactBundles,
              ),
            ),
            exitsWithCode(ExitCode.software),
          );

          verify(() => progress.fail(error)).called(1);
        });

        test('creates artifacts successfully', () async {
          when(
            () => codePushClient.createPatchArtifact(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              artifactPath: any(named: 'artifactPath'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
            ),
          ).thenAnswer((_) async {});

          await runWithOverrides(
            () => codePushClientWrapper.createPatchArtifacts(
              appId: appId,
              patch: patch,
              platform: releasePlatform,
              patchArtifactBundles: patchArtifactBundles,
            ),
          );

          verify(() => progress.complete()).called(1);
          verify(
            () => codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: patchArtifactBundle.path,
              patchId: patchId,
              arch: arch.arch,
              platform: releasePlatform,
              hash: patchArtifactBundle.hash,
            ),
          ).called(1);
        });
      });

      group('publishPatch', () {
        setUp(() {
          when(
            () => codePushClient.createPatch(
              appId: any(named: 'appId'),
              releaseId: any(named: 'releaseId'),
              metadata: any(named: 'metadata'),
              platform: any(named: 'platform'),
              linkKey: any(named: 'linkKey'),
              gitSha: any(named: 'gitSha'),
              gitDirty: any(named: 'gitDirty'),
            ),
          ).thenAnswer((_) async => patch);
          when(
            () => codePushClient.createPatchArtifact(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              artifactPath: any(named: 'artifactPath'),
              arch: any(named: 'arch'),
              platform: any(named: 'platform'),
              hash: any(named: 'hash'),
            ),
          ).thenAnswer((_) async {});
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenAnswer((_) async => [channel]);
          when(
            () => codePushClient.promotePatch(
              appId: any(named: 'appId'),
              patchId: any(named: 'patchId'),
              channelId: any(named: 'channelId'),
              rolloutPercentage: any(named: 'rolloutPercentage'),
              platforms: any(named: 'platforms'),
            ),
          ).thenAnswer((_) async => patch);
        });

        test('makes expected calls to code push client', () async {
          await runWithOverrides(
            () => codePushClientWrapper.publishPatch(
              appId: appId,
              releaseId: releaseId,
              platform: releasePlatform,
              track: track,
              patchArtifactBundles: patchArtifactBundles,
              metadata: {'foo': 'bar'},
            ),
          );

          verify(
            () => codePushClient.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
              platform: releasePlatform,
            ),
          ).called(1);
          verify(
            () => codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: patchArtifactBundle.path,
              patchId: patchId,
              arch: arch.arch,
              platform: releasePlatform,
              hash: patchArtifactBundle.hash,
            ),
          ).called(1);
          verify(() => codePushClient.getChannels(appId: appId)).called(1);
          verifyNever(
            () => codePushClient.createChannel(
              appId: any(named: 'appId'),
              channel: any(named: 'channel'),
            ),
          );
          verify(
            () => codePushClient.promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channel.id,
              platforms: [releasePlatform],
            ),
          ).called(1);
        });

        test('creates channel if none exists', () async {
          when(
            () => codePushClient.getChannels(appId: any(named: 'appId')),
          ).thenAnswer((_) async => []);

          when(
            () => codePushClient.createChannel(
              appId: any(named: 'appId'),
              channel: any(named: 'channel'),
            ),
          ).thenAnswer((_) async => channel);

          await runWithOverrides(
            () => codePushClientWrapper.publishPatch(
              appId: appId,
              releaseId: releaseId,
              platform: releasePlatform,
              track: track,
              patchArtifactBundles: patchArtifactBundles,
              metadata: {'foo': 'bar'},
            ),
          );

          verify(
            () => codePushClient.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
              platform: releasePlatform,
            ),
          ).called(1);
          verify(
            () => codePushClient.createPatchArtifact(
              appId: appId,
              artifactPath: patchArtifactBundle.path,
              patchId: patchId,
              arch: arch.arch,
              platform: releasePlatform,
              hash: patchArtifactBundle.hash,
            ),
          ).called(1);
          verify(() => codePushClient.getChannels(appId: appId)).called(1);
          verify(
            () => codePushClient.createChannel(
              appId: appId,
              channel: track.channel,
            ),
          ).called(1);
          verify(
            () => codePushClient.promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channel.id,
              platforms: [releasePlatform],
            ),
          ).called(1);
        });

        test('promotes at the rollout percentage given', () async {
          await runWithOverrides(
            () => codePushClientWrapper.publishPatch(
              appId: appId,
              releaseId: releaseId,
              platform: releasePlatform,
              track: track,
              patchArtifactBundles: patchArtifactBundles,
              metadata: {'foo': 'bar'},
              rolloutPercentage: 10,
            ),
          );

          verify(
            () => codePushClient.promotePatch(
              appId: appId,
              patchId: patchId,
              channelId: channel.id,
              rolloutPercentage: 10,
              platforms: [releasePlatform],
            ),
          ).called(1);
        });

        test('sends the link fields', () async {
          await runWithOverrides(
            () => codePushClientWrapper.publishPatch(
              appId: appId,
              releaseId: releaseId,
              platform: releasePlatform,
              track: track,
              patchArtifactBundles: patchArtifactBundles,
              metadata: {'foo': 'bar'},
              linkKey: 'key',
              gitSha: 'abc',
              gitDirty: true,
            ),
          );

          verify(
            () => codePushClient.createPatch(
              appId: appId,
              releaseId: releaseId,
              metadata: {'foo': 'bar'},
              platform: releasePlatform,
              linkKey: 'key',
              gitSha: 'abc',
              gitDirty: true,
            ),
          ).called(1);
        });

        test('does not print a success message', () async {
          await runWithOverrides(
            () => codePushClientWrapper.publishPatch(
              appId: appId,
              releaseId: releaseId,
              platform: releasePlatform,
              track: track,
              patchArtifactBundles: patchArtifactBundles,
              metadata: {'foo': 'bar'},
            ),
          );

          verifyNever(() => logger.success(any()));
        });

        test(
          'uploads and commits assets before promotePatch with signing',
          () async {
            final assetBytes = Uint8List.fromList(utf8.encode('hello-asset'));
            final assetPlan = const AssetPatchPlanner().plan(
              releaseAssets: const {},
              patchAssets: {'assets/logo.txt': assetBytes},
            );
            final blob = assetPlan.blobs.single;
            final upload = PatchAssetBlobUpload(
              hash: blob.sha256,
              url: 'https://storage.googleapis.com/upload/session-1',
              uploadMethod: ArtifactUploadMethod.resumable,
            );
            const unknownUpload = PatchAssetBlobUpload(
              hash: 'unknown-hash',
              url: 'https://storage.googleapis.com/upload/session-unknown',
              uploadMethod: ArtifactUploadMethod.resumable,
            );
            when(
              () => codePushClient.createPatchAssetUploads(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                blobs: any(named: 'blobs'),
              ),
            ).thenAnswer(
              (_) async => CreatePatchAssetUploadsResponse(
                uploads: [upload, unknownUpload],
              ),
            );
            when(
              () => codePushClient.uploadPatchAssetBlob(
                upload: any(named: 'upload'),
                path: any(named: 'path'),
              ),
            ).thenAnswer((_) async {});
            when(
              () => codePushClient.commitPatchAssets(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                assets: any(named: 'assets'),
                hashSignature: any(named: 'hashSignature'),
              ),
            ).thenAnswer(
              (_) async => CommitPatchAssetManifestResponse(
                hash: 'manifest-hash',
                assetBytes: blob.size,
              ),
            );

            final expectedCanonicalHash = crypto.sha256
                .convert(
                  utf8.encode(
                    jsonEncode({
                      'version': 1,
                      'assets': {
                        'assets/logo.txt': {
                          'hash': blob.sha256,
                          'size': blob.size,
                          'encoding': 'whole',
                        },
                      },
                    }),
                  ),
                )
                .toString();

            String? signedHash;
            await runWithOverrides(
              () => codePushClientWrapper.publishPatch(
                appId: appId,
                releaseId: releaseId,
                platform: releasePlatform,
                track: track,
                patchArtifactBundles: patchArtifactBundles,
                metadata: {'foo': 'bar'},
                assetPlan: assetPlan,
                signAssetManifestHash: (hash) async {
                  signedHash = hash;
                  return 'sig-$hash';
                },
              ),
            );

            expect(signedHash, equals(expectedCanonicalHash));
            verifyInOrder([
              () => codePushClient.createPatch(
                appId: appId,
                releaseId: releaseId,
                metadata: {'foo': 'bar'},
                platform: releasePlatform,
              ),
              () => codePushClient.createPatchArtifact(
                appId: appId,
                artifactPath: patchArtifactBundle.path,
                patchId: patchId,
                arch: arch.arch,
                platform: releasePlatform,
                hash: patchArtifactBundle.hash,
              ),
              () => codePushClient.createPatchAssetUploads(
                appId: appId,
                patchId: patchId,
                blobs: [
                  PatchAssetBlobUploadRequest(
                    hash: blob.sha256,
                    size: blob.size,
                  ),
                ],
              ),
              () => codePushClient.uploadPatchAssetBlob(
                upload: upload,
                path: any(named: 'path'),
              ),
              () => codePushClient.commitPatchAssets(
                appId: appId,
                patchId: patchId,
                assets: {
                  'assets/logo.txt': PatchAssetManifestEntry(
                    hash: blob.sha256,
                    size: blob.size,
                    encoding: 'whole',
                  ),
                },
                hashSignature: 'sig-$expectedCanonicalHash',
              ),
              () => codePushClient.getChannels(appId: appId),
              () => codePushClient.promotePatch(
                appId: appId,
                patchId: patchId,
                channelId: channel.id,
                platforms: [releasePlatform],
              ),
            ]);
          },
        );

        test(
          'prints exact bytes vs cap and contact@shorebird.dev '
          'on 413 and does not promote',
          () async {
            final assetPlan = const AssetPatchPlanner().plan(
              releaseAssets: const {},
              patchAssets: {'assets/big.bin': Uint8List(64)},
              maxBytes: 32,
            );
            when(
              () => codePushClient.createPatchAssetUploads(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                blobs: any(named: 'blobs'),
              ),
            ).thenThrow(
              const CodePushException(
                message: 'Asset limit exceeded',
                statusCode: HttpStatus.requestEntityTooLarge,
                response: ErrorResponse(
                  code: patchAssetLimitExceededCode,
                  message: 'Asset limit exceeded',
                ),
              ),
            );

            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.publishPatch(
                  appId: appId,
                  releaseId: releaseId,
                  platform: releasePlatform,
                  track: track,
                  patchArtifactBundles: patchArtifactBundles,
                  metadata: {'foo': 'bar'},
                  assetPlan: assetPlan,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );

            verify(
              () => progress.fail(
                any(
                  that: allOf(
                    contains('64 bytes'),
                    contains('32 bytes'),
                  ),
                ),
              ),
            ).called(1);
            verify(
              () => logger.info(
                any(
                  that: allOf(
                    contains('contact@shorebird.dev'),
                    isNot(contains('--no-assets')),
                  ),
                ),
              ),
            ).called(1);
            verify(
              () => logger.info('Error code: $patchAssetLimitExceededCode'),
            ).called(1);
            verifyNever(
              () => codePushClient.promotePatch(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                channelId: any(named: 'channelId'),
                platforms: any(named: 'platforms'),
              ),
            );
          },
        );

        test(
          'does not treat bare HTTP 413 without patch_asset_limit_exceeded '
          'as an asset limit error',
          () async {
            final assetPlan = const AssetPatchPlanner().plan(
              releaseAssets: const {},
              patchAssets: {'assets/a.bin': Uint8List(4)},
            );
            when(
              () => codePushClient.createPatchAssetUploads(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                blobs: any(named: 'blobs'),
              ),
            ).thenThrow(
              const CodePushException(
                message: '413 Request Entity Too Large',
                statusCode: HttpStatus.requestEntityTooLarge,
              ),
            );

            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.publishPatch(
                  appId: appId,
                  releaseId: releaseId,
                  platform: releasePlatform,
                  track: track,
                  patchArtifactBundles: patchArtifactBundles,
                  metadata: {'foo': 'bar'},
                  assetPlan: assetPlan,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );

            verify(
              () => progress.fail('413 Request Entity Too Large'),
            ).called(1);
            verifyNever(() => logger.info(assetLimitExceededHint));
          },
        );

        test(
          'handles non-413 CodePushException and generic errors during asset '
          'upload',
          () async {
            final assetPlan = const AssetPatchPlanner().plan(
              releaseAssets: const {},
              patchAssets: {'assets/a.bin': Uint8List(4)},
            );
            when(
              () => codePushClient.createPatchAssetUploads(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                blobs: any(named: 'blobs'),
              ),
            ).thenThrow(
              const CodePushException(
                message: 'Server error',
                statusCode: HttpStatus.internalServerError,
              ),
            );

            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.uploadAndCommitPatchAssets(
                  appId: appId,
                  patchId: patchId,
                  assetPlan: assetPlan,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );

            when(
              () => codePushClient.createPatchAssetUploads(
                appId: any(named: 'appId'),
                patchId: any(named: 'patchId'),
                blobs: any(named: 'blobs'),
              ),
            ).thenThrow(Exception('network down'));

            await expectLater(
              () => runWithOverrides(
                () => codePushClientWrapper.uploadAndCommitPatchAssets(
                  appId: appId,
                  patchId: patchId,
                  assetPlan: assetPlan,
                ),
              ),
              exitsWithCode(ExitCode.software),
            );
          },
        );
      });
    });

    group('getGCPDownloadSpeedTestUrl', () {
      final gcpSpeedTestUrl = Uri.parse('https://download.speedtest.gcp.com');

      setUp(() {
        when(
          () => codePushClient.getGCPDownloadSpeedTestUrl(),
        ).thenAnswer((_) async => gcpSpeedTestUrl);
      });

      test('calls codePushClient method', () async {
        await expectLater(
          runWithOverrides(
            () => codePushClientWrapper.getGCPDownloadSpeedTestUrl(),
          ),
          completion(gcpSpeedTestUrl),
        );

        verify(() => codePushClient.getGCPDownloadSpeedTestUrl()).called(1);
      });
    });

    group('getGCPUploadSpeedTestUrl', () {
      final gcpSpeedTestUrl = Uri.parse('https://upload.speedtest.gcp.com');

      setUp(() {
        when(
          () => codePushClient.getGCPUploadSpeedTestUrl(),
        ).thenAnswer((_) async => gcpSpeedTestUrl);
      });

      test('calls codePushClient method', () async {
        await expectLater(
          runWithOverrides(
            () => codePushClientWrapper.getGCPUploadSpeedTestUrl(),
          ),
          completion(gcpSpeedTestUrl),
        );

        verify(() => codePushClient.getGCPUploadSpeedTestUrl()).called(1);
      });
    });
  });
}

class _MockServerNotices extends Mock implements ServerNotices {}

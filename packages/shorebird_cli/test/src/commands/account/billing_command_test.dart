import 'package:args/args.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/account/billing_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../mocks.dart';

Plan _plan({
  String currency = 'usd',
  String? billingInterval = 'month',
  String overageState = 'capped',
  String? overageBlockedBy,
  int? overageSpendCapCents = 50000,
  int? billingIntervalCount = 1,
}) => Plan(
  name: 'Pro',
  currency: currency,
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
  overageState: overageState,
  overageBlockedBy: overageBlockedBy,
  overagePeriodStart: null,
  overagePeriodEnd: null,
  features: const [],
  level: 'pro',
  minimumReleasesKept: null,
  maxTeamSize: null,
  availableRoles: const [Role.owner],
  billingInterval: billingInterval,
  billingIntervalCount: billingIntervalCount,
  subscriberSince: null,
  appOverageCentsPerApp: 2000,
  patchOverageEnabled: true,
  appOverageEnabled: false,
  overageSpendCapCents: overageSpendCapCents,
);

void main() {
  useTempWorkingDirectory();

  late ArgResults argResults;
  late Browser browser;
  late CodePushClientWrapper codePushClientWrapper;
  late ShorebirdEnv shorebirdEnv;
  late ShorebirdLogger logger;
  late ShorebirdValidator shorebirdValidator;

  R runWithOverrides<R>(R Function() body, {bool json = false}) {
    return runScoped(
      body,
      values: {
        browserRef.overrideWith(() => browser),
        codePushClientWrapperRef.overrideWith(() => codePushClientWrapper),
        isJsonModeRef.overrideWith(() => json),
        loggerRef.overrideWith(() => logger),
        shorebirdEnvRef.overrideWith(() => shorebirdEnv),
        shorebirdValidatorRef.overrideWith(() => shorebirdValidator),
      },
    );
  }

  setUp(() {
    argResults = MockArgResults();
    browser = MockBrowser();
    codePushClientWrapper = MockCodePushClientWrapper();
    shorebirdEnv = MockShorebirdEnv();
    logger = MockShorebirdLogger();
    shorebirdValidator = MockShorebirdValidator();

    when(() => shorebirdEnv.hostedEnvironment).thenReturn(null);
    when(() => shorebirdEnv.canAcceptUserInput).thenReturn(true);
    when(() => browser.canOpen).thenReturn(true);
    when(() => browser.open(any())).thenAnswer((_) async => true);
    when(
      () => shorebirdValidator.validatePreconditions(
        checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => codePushClientWrapper.getPlan(),
    ).thenAnswer((_) async => _plan());
  });

  setUpAll(() {
    registerFallbackValue(Uri());
  });

  void stubFailedSignIn(UserNotAuthorizedException exception) {
    when(
      () => shorebirdValidator.validatePreconditions(
        checkUserIsAuthenticated: any(named: 'checkUserIsAuthenticated'),
      ),
    ).thenThrow(exception);
  }

  group(AccountBillingCommand, () {
    test('shows billing by default', () {
      final command = AccountBillingCommand();
      expect(command.name, equals('billing'));
      expect(command.defaultSubcommand, equals('show'));
      expect(
        command.subcommands.keys,
        containsAll(['show', 'update', 'portal']),
      );
    });
  });

  group(AccountBillingShowCommand, () {
    late AccountBillingShowCommand command;

    setUp(() {
      command = AccountBillingShowCommand()..testArgResults = argResults;
    });

    test('has a description', () {
      expect(command.description, contains('Overage spend cap'));
    });

    test('returns the precondition exit code when not signed in', () async {
      final exception = UserNotAuthorizedException();
      stubFailedSignIn(exception);
      expect(
        await runWithOverrides(command.run),
        equals(exception.exitCode.code),
      );
      verifyNever(() => codePushClientWrapper.getPlan());
    });

    test('shows the plan and overage settings', () async {
      expect(await runWithOverrides(command.run), ExitCode.success.code);
      verifyInOrder([
        () => logger.info('Plan:               Pro, billed monthly'),
        () => logger.info('Period:             2026-12-01 to 2027-01-01'),
        () => logger.info('Patch overage:      on'),
        () => logger.info(
          r'App overage:        off ($20.00 per extra app each month)',
        ),
        () => logger.info(r'Overage spend cap:  $500.00 each month'),
      ]);
      verifyNever(() => logger.warn(any()));
    });

    test('shows no cap, another currency, and a daily plan', () async {
      when(() => codePushClientWrapper.getPlan()).thenAnswer(
        (_) async => _plan(
          currency: 'eur',
          billingInterval: 'day',
          overageSpendCapCents: null,
        ),
      );
      await runWithOverrides(command.run);
      verify(() => logger.info('Plan:               Pro, billed daily'));
      verify(
        () => logger.info(
          'App overage:        off (20.00 EUR per extra app each month)',
        ),
      );
      verify(() => logger.info('Overage spend cap:  none'));
    });

    test('omits the interval without a subscription', () async {
      when(
        () => codePushClientWrapper.getPlan(),
      ).thenAnswer((_) async => _plan(billingInterval: null));
      await runWithOverrides(command.run);
      verify(() => logger.info('Plan:               Pro'));
    });

    test('shows the settings when overage is not set up yet', () async {
      // An annual plan reports `unavailable` until overage is turned on,
      // which `update --patch-overage on` does.
      when(
        () => codePushClientWrapper.getPlan(),
      ).thenAnswer((_) async => _plan(overageState: 'unavailable'));
      await runWithOverrides(command.run);
      verify(() => logger.info('Patch overage:      on'));
    });

    test('shows a multi-unit billing interval', () async {
      when(() => codePushClientWrapper.getPlan()).thenAnswer(
        (_) async => _plan(billingIntervalCount: 3),
      );
      await runWithOverrides(command.run);
      verify(
        () => logger.info('Plan:               Pro, billed every 3 months'),
      );
    });

    test('warns when overage is held for an overdue payment', () async {
      when(() => codePushClientWrapper.getPlan()).thenAnswer(
        (_) async =>
            _plan(overageState: 'blocked', overageBlockedBy: 'base_past_due'),
      );
      await runWithOverrides(command.run);
      verify(
        () => logger.warn(
          'Overage is held until an overdue payment is paid '
          '(base_past_due). Run: shorebird account billing portal',
        ),
      );
    });

    test('emits the plan as JSON', () async {
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.success.code));
      expect(json['data'], {'plan': _plan().toJson()});
    });

    test('emits fetch_failed when the plan cannot be read', () async {
      when(
        () => codePushClientWrapper.getPlan(),
      ).thenThrow(ProcessExit(ExitCode.software.code));
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['error'], {
        'code': 'fetch_failed',
        'message': 'Failed to fetch your plan.',
      });
    });
  });

  group(AccountBillingUpdateCommand, () {
    late AccountBillingUpdateCommand command;

    setUp(() {
      command = AccountBillingUpdateCommand()..testArgResults = argResults;
      when(() => argResults['patch-overage']).thenReturn(null);
      when(() => argResults['app-overage']).thenReturn(null);
      when(() => argResults['spend-cap']).thenReturn(null);
      when(
        () => codePushClientWrapper.updateOverageSettings(
          patchOverageEnabled: any(named: 'patchOverageEnabled'),
          appOverageEnabled: any(named: 'appOverageEnabled'),
          overageSpendCapCents: any(named: 'overageSpendCapCents'),
          removeOverageSpendCap: any(named: 'removeOverageSpendCap'),
        ),
      ).thenAnswer((_) async {});
    });

    test('has options and a description', () {
      expect(command.name, equals('update'));
      expect(command.description, contains('--spend-cap none'));
      expect(command.argParser.options['patch-overage']!.allowed, [
        'on',
        'off',
      ]);
      expect(command.argParser.options['app-overage']!.allowed, ['on', 'off']);
    });

    test('fails with nothing to update, before any request', () async {
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.usage.code));
      expect(
        (json['error'] as Map)['message'],
        startsWith('Nothing to update'),
      );
      verifyNever(() => shorebirdValidator.validatePreconditions());
    });

    test('fails on a spend cap that is not a dollar amount', () async {
      when(() => argResults['spend-cap']).thenReturn('lots');
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.usage.code));
      expect(
        (json['error'] as Map)['message'],
        startsWith('"lots" is not a dollar amount'),
      );
    });

    test('returns the precondition exit code when not signed in', () async {
      when(() => argResults['spend-cap']).thenReturn('500');
      final exception = UserNotAuthorizedException();
      stubFailedSignIn(exception);
      expect(
        await runWithOverrides(command.run),
        equals(exception.exitCode.code),
      );
    });

    test('turns overage on with a cap, then shows the settings', () async {
      when(() => argResults['patch-overage']).thenReturn('on');
      when(() => argResults['app-overage']).thenReturn('off');
      when(() => argResults['spend-cap']).thenReturn(r'$499.5');
      expect(await runWithOverrides(command.run), ExitCode.success.code);
      verify(
        () => codePushClientWrapper.updateOverageSettings(
          patchOverageEnabled: true,
          appOverageEnabled: false,
          overageSpendCapCents: 49950,
        ),
      ).called(1);
      verify(() => logger.success('Updated your billing settings.'));
      verify(() => logger.info(r'Overage spend cap:  $500.00 each month'));
    });

    test('removes the cap with "none"', () async {
      when(() => argResults['spend-cap']).thenReturn('NONE');
      await runWithOverrides(command.run);
      verify(
        () => codePushClientWrapper.updateOverageSettings(
          removeOverageSpendCap: true,
        ),
      ).called(1);
    });

    test('sets a zero cap', () async {
      when(() => argResults['spend-cap']).thenReturn('0');
      await runWithOverrides(command.run);
      verify(
        () => codePushClientWrapper.updateOverageSettings(
          overageSpendCapCents: 0,
        ),
      ).called(1);
    });

    test('says the change saved when only reading it back fails', () async {
      when(() => argResults['spend-cap']).thenReturn('500');
      when(
        () => codePushClientWrapper.getPlan(),
      ).thenThrow(ProcessExit(ExitCode.software.code));
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['error'], {
        'code': 'fetch_failed',
        'message':
            'Updated your billing settings, but failed to read them back. '
            'Run: shorebird account billing',
      });
    });

    test('emits the updated plan as JSON', () async {
      when(() => argResults['spend-cap']).thenReturn('500');
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.success.code));
      expect(json['data'], {'plan': _plan().toJson()});
    });

    test('emits software_error when the update fails', () async {
      when(() => argResults['spend-cap']).thenReturn('500');
      when(
        () => codePushClientWrapper.updateOverageSettings(
          overageSpendCapCents: any(named: 'overageSpendCapCents'),
        ),
      ).thenThrow(ProcessExit(ExitCode.software.code));
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['error'], {
        'code': 'software_error',
        'message': 'Failed to update your billing settings.',
      });
    });

    group('parseDollarsToCents', () {
      test('parses dollars and cents', () {
        expect(AccountBillingUpdateCommand.parseDollarsToCents('500'), 50000);
        expect(AccountBillingUpdateCommand.parseDollarsToCents(r'$5'), 500);
        expect(AccountBillingUpdateCommand.parseDollarsToCents('0'), 0);
        expect(AccountBillingUpdateCommand.parseDollarsToCents('4.99'), 499);
        expect(AccountBillingUpdateCommand.parseDollarsToCents('4.9'), 490);
      });

      test('rejects what is not an amount, or is too large', () {
        for (final text in [
          '',
          '-1',
          '1.234',
          '1,000',
          'ten',
          '21474837',
          '184467440737095517',
          '1234567890',
          '99999999999999999999999',
        ]) {
          expect(
            AccountBillingUpdateCommand.parseDollarsToCents(text),
            isNull,
            reason: text,
          );
        }
        expect(
          AccountBillingUpdateCommand.parseDollarsToCents('21474836.47'),
          AccountBillingUpdateCommand.maxSpendCapCents,
        );
      });
    });
  });

  group(AccountBillingPortalCommand, () {
    final portalUrl = Uri.parse('https://billing.stripe.com/p/session/x');
    final returnUrl = Uri.parse('https://console.shorebird.dev/account/plan');
    late AccountBillingPortalCommand command;

    setUp(() {
      command = AccountBillingPortalCommand()..testArgResults = argResults;
      when(() => argResults['payment-method']).thenReturn(false);
      when(
        () => codePushClientWrapper.createBillingPortalSession(
          returnUrl: any(named: 'returnUrl'),
          paymentMethodUpdate: any(named: 'paymentMethodUpdate'),
        ),
      ).thenAnswer((_) async => portalUrl);
    });

    test('has a description', () {
      expect(command.name, equals('portal'));
      expect(command.description, contains('--payment-method'));
    });

    test('returns the precondition exit code when not signed in', () async {
      final exception = UserNotAuthorizedException();
      stubFailedSignIn(exception);
      expect(
        await runWithOverrides(command.run),
        equals(exception.exitCode.code),
      );
    });

    test('opens the portal in the browser', () async {
      expect(await runWithOverrides(command.run), ExitCode.success.code);
      verify(
        () => codePushClientWrapper.createBillingPortalSession(
          returnUrl: returnUrl,
        ),
      ).called(1);
      verify(
        () => logger.info(
          any(
            that: allOf(
              startsWith('Opening your billing portal'),
              contains('$portalUrl'),
            ),
          ),
        ),
      );
      verify(() => browser.open(portalUrl)).called(1);
    });

    test('opens on the payment method form', () async {
      when(() => argResults['payment-method']).thenReturn(true);
      await runWithOverrides(command.run);
      verify(
        () => codePushClientWrapper.createBillingPortalSession(
          returnUrl: returnUrl,
          paymentMethodUpdate: true,
        ),
      ).called(1);
    });

    test('prints the link without a terminal', () async {
      when(() => shorebirdEnv.canAcceptUserInput).thenReturn(false);
      expect(await runWithOverrides(command.run), ExitCode.success.code);
      verify(
        () => logger.info(
          any(
            that: allOf(
              startsWith('Open your billing portal'),
              contains('$portalUrl'),
            ),
          ),
        ),
      );
      verifyNever(() => browser.open(any()));
    });

    test('emits the link as JSON without opening it', () async {
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.success.code));
      expect(json['data'], {'url': '$portalUrl'});
      verifyNever(() => browser.open(any()));
    });

    test('emits software_error when the portal cannot open', () async {
      when(
        () => codePushClientWrapper.createBillingPortalSession(
          returnUrl: any(named: 'returnUrl'),
          paymentMethodUpdate: any(named: 'paymentMethodUpdate'),
        ),
      ).thenThrow(ProcessExit(ExitCode.software.code));
      final (:exitCode, :json) = await captureJson(
        () => runWithOverrides(command.run, json: true),
      );
      expect(exitCode, equals(ExitCode.software.code));
      expect(json['error'], {
        'code': 'software_error',
        'message': 'Failed to open the billing portal.',
      });
    });
  });
}

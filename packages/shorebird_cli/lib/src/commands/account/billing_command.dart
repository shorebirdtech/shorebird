import 'package:intl/intl.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// {@template account_billing_command}
/// `shorebird account billing`
/// Show and change the current user's billing: plan, overage settings and
/// the Stripe billing portal.
/// {@endtemplate}
class AccountBillingCommand extends ShorebirdCommand {
  /// {@macro account_billing_command}
  AccountBillingCommand() {
    addSubcommand(AccountBillingShowCommand());
    addSubcommand(AccountBillingUpdateCommand());
    addSubcommand(AccountBillingPortalCommand());
  }

  @override
  String get name => 'billing';

  @override
  String get description =>
      'Show or change your billing: your plan, its overage settings, and '
      'your payment details. Billing belongs to the account that pays: '
      'yours, covering every organization you own, or the enterprise that '
      'pays for you, whose billing managers change it. On a negotiated plan, '
      'the account team sets overage. With no subcommand, shows it (the '
      'same as `shorebird account billing show`).\n\n'
      'To change plans, use the Shorebird console.';

  @override
  String get defaultSubcommand => 'show';
}

/// Validates that a user is signed in, returning the exit code to stop with
/// when one isn't.
Future<int?> _requireSignIn(ShorebirdCommand command) async {
  try {
    await shorebirdValidator.validatePreconditions(
      checkUserIsAuthenticated: true,
    );
    return null;
  } on PreconditionFailedException catch (error) {
    return command.reportPreconditionFailure(error);
  }
}

/// {@template account_billing_show_command}
/// `shorebird account billing show`
/// Show the current user's plan and overage settings.
/// {@endtemplate}
class AccountBillingShowCommand extends ShorebirdCommand {
  /// {@macro account_billing_show_command}
  AccountBillingShowCommand();

  @override
  String get name => 'show';

  @override
  String get description =>
      'Show your plan and its overage settings.\n\n'
      'Example output:\n'
      '  Plan:               Pro, billed monthly\n'
      '  Period:             2026-12-01 to 2027-01-01\n'
      '  Patch overage:      on\n'
      r'  App overage:        off ($20.00 per extra app each month)'
      '\n'
      r'  Overage spend cap:  $500.00 each month'
      '\n\n'
      '${ShorebirdCommand.jsonHint('shorebird account billing --json')}';

  @override
  Future<int> run() async {
    final signInError = await _requireSignIn(this);
    if (signInError != null) return signInError;

    late final Plan plan;
    final fetchError = await guardApiCall(
      () async => plan = await codePushClientWrapper.getPlan(),
      code: JsonErrorCode.fetchFailed,
      message: 'Failed to fetch your plan.',
    );
    if (fetchError != null) return fetchError;

    if (isJsonMode) {
      emitJsonSuccess({'plan': plan.toJson()});
      return ExitCode.success.code;
    }
    printBillingSettings(plan);
    return ExitCode.success.code;
  }
}

/// {@template account_billing_update_command}
/// `shorebird account billing update`
/// Change the overage settings on the current user's billing account.
/// {@endtemplate}
class AccountBillingUpdateCommand extends ShorebirdCommand {
  /// {@macro account_billing_update_command}
  AccountBillingUpdateCommand() {
    argParser
      ..addOption(
        patchOverageOption,
        allowed: ['on', 'off'],
        help:
            "Serve and bill patch installs past your plan's allotment (on), "
            'or stop serving patches once it is used (off).',
      )
      ..addOption(
        appOverageOption,
        allowed: ['on', 'off'],
        help:
            'Keep and bill apps past the ones your plan includes (on), or '
            'refuse new ones (off).',
      )
      ..addOption(
        spendCapOption,
        valueHelp: 'dollars|none',
        help:
            'The most you agree to pay for overage each month, shared by '
            'patch and app overage, in dollars (e.g. 500). "none" removes '
            'the cap.',
      );
  }

  /// The option that turns patch install overage on or off.
  static const patchOverageOption = 'patch-overage';

  /// The option that turns app overage on or off.
  static const appOverageOption = 'app-overage';

  /// The option that sets or removes the monthly overage spending cap.
  static const spendCapOption = 'spend-cap';

  @override
  String get name => 'update';

  @override
  String get description =>
      'Change your overage settings. Needs a `shorebird login` session: API '
      'keys ($shorebirdTokenEnvVar) cannot change billing.\n\n'
      'Examples:\n'
      '  shorebird account billing update --patch-overage on --spend-cap 500\n'
      '  shorebird account billing update --spend-cap none\n'
      '  shorebird account billing update --app-overage off\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird account billing update --spend-cap 500 --json',
      )}';

  @override
  Future<int> run() async {
    bool? onOff(String option) => switch (results[option] as String?) {
      'on' => true,
      'off' => false,
      _ => null,
    };
    final patchOverage = onOff(patchOverageOption);
    final appOverage = onOff(appOverageOption);
    final spendCapArg = (results[spendCapOption] as String?)?.trim();

    if (patchOverage == null && appOverage == null && spendCapArg == null) {
      return reportError(
        message:
            'Nothing to update: pass --$patchOverageOption, '
            '--$appOverageOption or --$spendCapOption.',
        hint: 'Run: shorebird account billing update --$spendCapOption 500',
      );
    }

    final removeSpendCap = spendCapArg?.toLowerCase() == 'none';
    int? spendCapCents;
    if (spendCapArg != null && !removeSpendCap) {
      spendCapCents = parseDollarsToCents(spendCapArg);
      if (spendCapCents == null) {
        return reportError(
          message:
              '"$spendCapArg" is not a dollar amount: pass whole dollars or '
              'dollars and cents (e.g. 500 or 499.99), or "none".',
          hint: 'Run: shorebird account billing update --$spendCapOption 500',
        );
      }
    }

    final signInError = await _requireSignIn(this);
    if (signInError != null) return signInError;

    final updateError = await guardApiCall(
      () => codePushClientWrapper.updateOverageSettings(
        patchOverageEnabled: patchOverage,
        appOverageEnabled: appOverage,
        overageSpendCapCents: spendCapCents,
        removeOverageSpendCap: removeSpendCap,
      ),
      code: JsonErrorCode.softwareError,
      message: 'Failed to update your billing settings.',
    );
    if (updateError != null) return updateError;

    // The change is saved; a failure from here on is only reading it back.
    late final Plan plan;
    final fetchError = await guardApiCall(
      () async => plan = await codePushClientWrapper.getPlan(),
      code: JsonErrorCode.fetchFailed,
      message:
          'Updated your billing settings, but failed to read them back. '
          'Run: shorebird account billing',
    );
    if (fetchError != null) return fetchError;

    if (isJsonMode) {
      emitJsonSuccess({'plan': plan.toJson()});
      return ExitCode.success.code;
    }
    logger.success('Updated your billing settings.');
    printBillingSettings(plan);
    return ExitCode.success.code;
  }

  /// The largest spending cap the server accepts, in cents.
  static const maxSpendCapCents = 2147483647;

  /// Parses [text], an amount in dollars such as `500`, `499.99` or `$500`,
  /// into cents. Null when it is not one, or is above [maxSpendCapCents].
  static int? parseDollarsToCents(String text) {
    // At most 9 digits of dollars, so the sum below cannot overflow.
    final match = RegExp(r'^\$?(\d{1,9})(?:\.(\d{1,2}))?$').firstMatch(text);
    if (match == null) return null;
    final dollars = int.parse(match.group(1)!);
    final cents = int.parse((match.group(2) ?? '0').padRight(2, '0'));
    final total = dollars * 100 + cents;
    return total > maxSpendCapCents ? null : total;
  }
}

/// {@template account_billing_portal_command}
/// `shorebird account billing portal`
/// Open Stripe's billing portal on the current user's payment details.
/// {@endtemplate}
class AccountBillingPortalCommand extends ShorebirdCommand {
  /// {@macro account_billing_portal_command}
  AccountBillingPortalCommand() {
    argParser.addFlag(
      paymentMethodFlag,
      negatable: false,
      help: 'Open straight on the form that changes your payment method.',
    );
  }

  /// The flag that opens the portal on the payment method form.
  static const paymentMethodFlag = 'payment-method';

  @override
  String get name => 'portal';

  @override
  String get description =>
      "Open Stripe's billing portal, where you change your payment method, "
      'billing email and address, and tax IDs.\n\n'
      'In a terminal it opens the portal in your browser. Otherwise (no '
      'terminal, CI, or --json) it prints the link, which works only '
      'briefly and signs whoever opens it in to your billing details, so '
      'only pass it to the account owner.\n\n'
      'Examples:\n'
      '  shorebird account billing portal\n'
      '  shorebird account billing portal --payment-method\n\n'
      '${ShorebirdCommand.jsonHint('shorebird account billing portal --json')}';

  @override
  Future<int> run() async {
    final signInError = await _requireSignIn(this);
    if (signInError != null) return signInError;

    late final Uri url;
    final openError = await guardApiCall(
      () async => url = await codePushClientWrapper.createBillingPortalSession(
        returnUrl: ShorebirdWebConsole.uri('account/plan'),
        paymentMethodUpdate: results[paymentMethodFlag] == true,
      ),
      code: JsonErrorCode.softwareError,
      message: 'Failed to open the billing portal.',
    );
    if (openError != null) return openError;

    if (isJsonMode) {
      emitJsonSuccess({'url': '$url'});
      return ExitCode.success.code;
    }

    final openBrowser = shorebirdEnv.canAcceptUserInput && browser.canOpen;
    logger.info(
      '${openBrowser ? 'Opening' : 'Open'} your billing portal:\n\n'
      '${styleBold.wrap(styleUnderlined.wrap(lightCyan.wrap('$url')))}',
    );
    // Wait for the opener, or the CLI can exit before it starts.
    if (openBrowser) await browser.open(url);
    return ExitCode.success.code;
  }
}

/// Prints [plan]'s billing settings, one per line.
void printBillingSettings(Plan plan) {
  String money(int cents) {
    final amount = NumberFormat('#,##0.00', 'en_US').format(cents / 100);
    return plan.currency.toLowerCase() == 'usd'
        ? '\$$amount'
        : '$amount ${plan.currency.toUpperCase()}';
  }

  String onOff(bool on) => on ? 'on' : 'off';

  final count = plan.billingIntervalCount ?? 1;
  final interval = switch (plan.billingInterval) {
    null => null,
    final unit when count > 1 => 'every $count ${unit}s',
    'day' => 'daily',
    final unit => '${unit}ly',
  };
  final day = DateFormat('yyyy-MM-dd');
  final cap = plan.overageSpendCapCents;
  logger
    ..info(
      'Plan:               ${plan.name}'
      '${interval == null ? '' : ', billed $interval'}',
    )
    ..info(
      'Period:             ${day.format(plan.currentPeriodStart.toUtc())} '
      'to ${day.format(plan.currentPeriodEnd.toUtc())}',
    )
    ..info('Patch overage:      ${onOff(plan.patchOverageEnabled)}')
    ..info(
      'App overage:        ${onOff(plan.appOverageEnabled)} '
      '(${money(plan.appOverageCentsPerApp)} per extra app each month)',
    )
    ..info(
      'Overage spend cap:  '
      '${cap == null ? 'none' : '${money(cap)} each month'}',
    );
  if (plan.overageState == 'blocked') {
    logger.warn(
      'Overage is held until an overdue payment is paid '
      '(${plan.overageBlockedBy}). Run: shorebird account billing portal',
    );
  }
}

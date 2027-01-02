import 'dart:async';

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/auth/shorebird_oauth.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';

/// {@template login_command}
/// `shorebird login`
/// Log in to a Shorebird account.
/// {@endtemplate}
class LoginCommand extends ShorebirdCommand {
  /// {@macro login_command}
  LoginCommand() {
    argParser.addFlag(
      deviceFlag,
      negatable: false,
      help:
          'Log in by entering a code in a browser on any device, instead of '
          'opening a browser on this machine. Used automatically over SSH, '
          'on CI, and on Linux without a display.',
    );
  }

  /// The flag that forces the device code login.
  static const deviceFlag = 'device';

  @override
  String get description =>
      'Log in to a Shorebird account.\n\n'
      'Adds it beside any accounts already logged in on this machine, and '
      'makes it the active one. List them with `shorebird account list`, and '
      'change between them with `shorebird account switch`.';

  @override
  String get name => 'login';

  @override
  Future<int> run() async {
    // Either wins over a stored login, so logging in would not change who
    // commands act as, and a CI job would wait for a login nobody finishes.
    if (auth.isUsingApiKey) {
      logger
        ..info(
          '''You are already authenticated via the $shorebirdTokenEnvVar environment variable.''',
        )
        ..info(
          '''Unset $shorebirdTokenEnvVar to log in as a different user.''',
        );
      return ExitCode.success.code;
    }
    if (auth.isUsingGitHubActionsOidc) {
      logger.info('You are already authenticated via GitHub Actions OIDC.');
      return ExitCode.success.code;
    }

    // Accounts are told apart by email, so without the email of one an older
    // CLI stored, logging in to that account again would store it twice.
    if (!await auth.nameStoredLogins(dropRejected: true)) {
      logger
        ..err('Could not find out whose login is already on this machine.')
        ..info(
          'Check your network connection and try again, or run '
          '${lightCyan.wrap('shorebird logout --all')} to remove it.',
        );
      return ExitCode.tempFail.code;
    }

    final activeBefore = auth.activeAccount?.email;
    final useDeviceCode = results[deviceFlag] == true || !browser.canOpen;
    try {
      if (useDeviceCode) {
        await auth.loginWithDeviceCode(prompt: devicePrompt);
      } else {
        await auth.login(prompt: prompt);
      }
    } on UserNotFoundException {
      final consoleUri = ShorebirdWebConsole.baseUri;
      logger
        ..err('We could not find a Shorebird account for this login.')
        ..info(
          """If you have not yet created an account, you can do so at "${link(uri: consoleUri)}". If you believe this is an error, please reach out to us via Discord, we're happy to help!""",
        );
      return ExitCode.software.code;
    } on Exception catch (error) {
      logger.err(error.toString());
      return ExitCode.software.code;
    }

    logger.info('''

🎉 ${lightGreen.wrap('Welcome to Shorebird! You are now logged in as <${auth.email}>.')}

🔑 Credentials are stored in ${lightCyan.wrap(auth.credentialsFilePath)}.
🚪 To logout use: "${lightCyan.wrap('shorebird logout')}".''');
    if (auth.email case final email?) {
      if (activeBefore != null && !isSameEmail(activeBefore, email)) {
        logger.info(
          '$email is now the active account, instead of $activeBefore. To '
          'change back, run '
          '${lightCyan.wrap('shorebird account switch $activeBefore')}.',
        );
      }
      final asked = accountOption;
      if (asked != null && !isSameEmail(asked, email)) {
        logger.warn(
          'You asked for $asked, but logged in as $email, which is now the '
          'active account. Run ${lightCyan.wrap('shorebird login')} again and '
          'choose $asked in the browser.',
        );
      }
      warnIfNotUsedHere(email);
    }
    return ExitCode.success.code;
  }

  /// Prompt the user to log in, opening [url] in their browser when this
  /// machine has one. The URL is printed either way, so a user whose browser
  /// did not open (or an agent relaying the URL) can still follow it.
  void prompt(String url) {
    final openBrowser = browser.canOpen;
    final instruction = openBrowser
        ? 'Opening your browser to log in. If it does not open, visit this URL:'
        : 'In a browser, visit this URL to log in:';
    logger.info('''
The Shorebird CLI needs your authorization to manage apps, releases, and patches on your behalf.

$instruction

${styleBold.wrap(styleUnderlined.wrap(lightCyan.wrap(url)))}

Waiting for your authorization...''');
    if (openBrowser) unawaited(browser.open(Uri.parse(url)));
  }

  /// Prompt the user to approve [authorization] in a browser on any device.
  ///
  /// Shows the verification URL and the code to type there, never a link
  /// with the code filled in: the auth service wants the code typed for a
  /// session that acts as the user, so a person approves only a code they
  /// read off this terminal.
  void devicePrompt(DeviceAuthorization authorization) {
    final minutes = authorization.expiresIn.inMinutes;
    final url = '${authorization.verificationUri}';
    logger.info(
      '''
The Shorebird CLI needs your authorization to manage apps, releases, and patches on your behalf.

In a browser on any device, visit:

  ${styleBold.wrap(styleUnderlined.wrap(lightCyan.wrap(url)))}

and enter this code:

  ${styleBold.wrap(authorization.userCode)}

Waiting for your authorization (the code expires in $minutes ${minutes == 1 ? 'minute' : 'minutes'})...''',
    );
  }
}

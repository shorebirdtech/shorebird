import 'dart:async';

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/shorebird_oauth.dart';
import 'package:shorebird_cli/src/browser.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';

/// {@template login_command}
/// `shorebird login`
/// Login as a new Shorebird user.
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
  String get description => 'Login as a new Shorebird user.';

  @override
  String get name => 'login';

  @override
  Future<int> run() async {
    if (auth.isAuthenticated) {
      final progress = logger.progress('Checking existing credentials');
      final bool hasValidCredentials;
      try {
        hasValidCredentials = await auth.hasValidCredentials();
      } on Exception catch (error) {
        // No answer, or one that is not an OAuth error response, says
        // nothing about the stored credentials. Discarding them here would
        // log a user out for running this off wifi.
        progress.fail(
          'Could not check your credentials with the Shorebird '
          'auth service.',
        );
        logger
          ..err('$error')
          ..info('Check your network connection and try again.');
        return ExitCode.tempFail.code;
      }
      if (hasValidCredentials) {
        progress.complete();
        if (auth.isUsingApiKey) {
          // Env-var auth wins over stored credentials, so `shorebird logout`
          // would not change who this machine is authenticated as.
          logger
            ..info(
              '''You are already authenticated via the $shorebirdTokenEnvVar environment variable.''',
            )
            ..info(
              '''Unset $shorebirdTokenEnvVar to log in as a different user.''',
            );
        } else if (auth.isUsingGitHubActionsOidc) {
          logger.info('You are already authenticated via GitHub Actions OIDC.');
        } else {
          final email = await auth.fetchEmail();
          logger
            ..info(
              email != null
                  ? 'You are already logged in as <$email>.'
                  : 'You are already logged in.',
            )
            ..info(
              '''Run ${lightCyan.wrap('shorebird logout')} to log in as a different user.''',
            );
        }
        return ExitCode.success.code;
      }

      // The auth service answered the refresh with an OAuth error, so the
      // stored credentials will not work again: discard them and log in.
      progress.fail('Your stored credentials are no longer valid.');
      logger.info('Logging you in again...');
      auth.clearCredentials();
    }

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

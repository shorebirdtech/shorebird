import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/credential_source.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/commands/finish_in_console.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';

/// {@template logout_command}
///
/// `shorebird logout [email]`
/// Log out of one account, or all of them.
/// {@endtemplate}
class LogoutCommand extends ShorebirdCommand with FinishInConsole {
  /// {@macro logout_command}
  LogoutCommand() {
    argParser.addFlag(
      'all',
      negatable: false,
      help:
          'Log out every account on this machine, then open the Shorebird '
          'console to sign out your other sessions (other machines, the '
          'console), which is done there. API keys stay valid; revoke them '
          'with `shorebird tokens delete`.',
    );
  }

  @override
  String get description =>
      'Log out of the account with the email you pass, or, without one, the '
      'account used here. Other accounts logged in on this machine stay '
      'logged in.';

  @override
  String get invocation => 'shorebird logout [<email>]';

  @override
  bool get takesPositionalArguments => true;

  @override
  String get name => 'logout';

  @override
  Future<int> run() async {
    final all = results['all'] == true;
    final rest = results.rest;
    if (rest.length > 1) usageException('Pass one email.');
    if (all && rest.isNotEmpty) {
      usageException('Pass an email or --all, not both.');
    }
    if (!all) return _logOutOne(rest.firstOrNull);

    await _logOutAll();
    // This machine is logged out either way; say so in the action, since a
    // non-interactive run reports only the hand-off.
    return finishInConsole(
      action: 'sign out your other sessions (this machine is logged out)',
      url: ShorebirdWebConsole.uri('account'),
    );
  }

  /// Logs out every account on this machine. Does not say where to check when
  /// the server did not confirm that a session ended: `--all` sends the user
  /// there anyway.
  Future<void> _logOutAll() async {
    final accounts = auth.accounts;
    final progress = logger.progress('Logging out of shorebird.dev');
    // Even with no accounts, a login that cannot be read is deleted.
    await auth.logoutAll();
    progress.complete();
    if (accounts.isEmpty) {
      logger.info('You are already logged out.');
    } else {
      _logLoggedOut([for (final account in accounts) ?account.email]);
    }
  }

  /// Logs out the account with the email [typed], or the one used here.
  Future<int> _logOutOne(String? typed) async {
    // An older CLI may have stored the login [typed] means without its email.
    if (typed != null) await auth.nameStoredLogins();
    final accounts = auth.accounts;
    final emails = [for (final account in accounts) ?account.email];
    final String? email;
    if (typed != null) {
      email = emails.where((email) => isSameEmail(email, typed)).firstOrNull;
      if (email == null) {
        final names = accounts.map((a) => a.email ?? unknownAccount).join(', ');
        final loggedIn = 'Logged in on this machine: $names.';
        if (emails.length < accounts.length) {
          return reportError(
            message:
                'Could not find out whose login is stored on this machine, so '
                'cannot log out $typed.',
            hint:
                '$loggedIn\nCheck your network connection and try again, or '
                'run `shorebird logout --all` to log out every account.',
          );
        }
        return reportError(
          message: '$typed is not logged in on this machine.',
          hint: accounts.isEmpty ? null : loggedIn,
        );
      }
    } else if (auth.storedLogin case final inUse?) {
      email = inUse.email;
    } else if (accounts.isEmpty) {
      logger.info('You are already logged out.');
      noteOtherCredential();
      return ExitCode.success.code;
    } else {
      return reportError(
        message:
            auth.unavailableCredentialsReason?.message ??
            'The account used here is not logged in.',
        hint:
            'Run `shorebird logout <email>` to log out of one of these, or '
            '`shorebird logout --all`: '
            '${accounts.map((a) => a.email ?? unknownAccount).join(', ')}.',
      );
    }

    final logoutProgress = logger.progress('Logging out of shorebird.dev');
    final revoked = await auth.logout(email: email);
    logoutProgress.complete();

    _logLoggedOut([?email]);
    _logNextAccount();
    if (!revoked) {
      logger.warn(
        '''Unable to confirm with the auth server that the session was terminated. Credentials were deleted locally. If you would like to confirm, you can see and manage your sessions at ${link(uri: ShorebirdWebConsole.uri('account'))}.''',
      );
    }

    return ExitCode.success.code;
  }

  static void _logLoggedOut(List<String> emails) => logger.info(
    lightGreen.wrap(
      emails.isEmpty
          ? 'You are now logged out.'
          : 'You are now logged out of ${emails.join(', ')}.',
    ),
  );

  /// Says what the next command run here uses, if anything.
  static void _logNextAccount() {
    if (noteOtherCredential() || auth.accounts.isEmpty) return;
    try {
      final next = auth.nextAccount();
      logger.info(
        '${next.email ?? unknownAccount} is still logged in, and commands '
        'here use it.',
      );
    } on CredentialSourceException catch (reason) {
      logger.warn(reason.message);
      if (reason.hint case final hint?) logger.info(hint);
    }
  }
}

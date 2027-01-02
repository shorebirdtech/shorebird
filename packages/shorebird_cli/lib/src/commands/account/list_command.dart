import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';

/// {@template logged_in_accounts_command}
/// `shorebird account list`
/// List the accounts logged in on this machine.
/// {@endtemplate}
class LoggedInAccountsCommand extends ShorebirdCommand {
  /// {@macro logged_in_accounts_command}
  LoggedInAccountsCommand();

  @override
  String get name => 'list';

  @override
  bool get usesPinnedFlutter => false;

  @override
  String get description =>
      'List the accounts logged in on this machine.\n\n'
      'Example output:\n'
      '  sam@personal.dev  (active)\n'
      '  sam@acme.com  (used here, chosen for /Users/sam/acme)\n\n'
      'Commands use the active account unless another is chosen, by the '
      'first of these that applies: --$accountOptionName, '
      '$shorebirdAccountEnvVar, or the choice made for this folder or the '
      'nearest one above it with `shorebird account switch <email> '
      '--local`.\n\n'
      '${ShorebirdCommand.jsonHint('shorebird account list --json')}';

  @override
  Future<int> run() async {
    // Learns the email of a login an older CLI stored without one.
    await auth.nameStoredLogins();

    if (isJsonMode) {
      emitJsonSuccess({'accounts': accountsJson()});
      return ExitCode.success.code;
    }

    if (auth.accounts.isEmpty) {
      logger.info(
        'No accounts are logged in on this machine. Run '
        '${lightCyan.wrap('shorebird login')} to log in.',
      );
      noteOtherCredential();
      return ExitCode.success.code;
    }
    logAccounts();
    if (noteOtherCredential()) return ExitCode.success.code;
    if (auth.unavailableCredentialsReason case final reason?) {
      logger.warn(reason.message);
      if (reason.hint case final hint?) logger.info(hint);
    }
    return ExitCode.success.code;
  }
}

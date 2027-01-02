import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/account_messages.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';

/// {@template account_switch_command}
/// `shorebird account switch [email]`
/// Change the active account, or the one used in this folder.
/// {@endtemplate}
class AccountSwitchCommand extends ShorebirdCommand {
  /// {@macro account_switch_command}
  AccountSwitchCommand() {
    argParser
      ..addFlag(
        _localFlag,
        negatable: false,
        help:
            'Use the account in this folder and the folders below it only, '
            'and leave the active account as it is. Kept on this machine, '
            'not in shorebird.yaml.',
      )
      ..addFlag(
        _unsetFlag,
        negatable: false,
        help: 'With --$_localFlag, forget the account chosen for this folder.',
      );
  }

  static const _localFlag = 'local';
  static const _unsetFlag = 'unset';

  @override
  String get name => 'switch';

  @override
  List<String> get aliases => const ['use'];

  @override
  bool get takesPositionalArguments => true;

  @override
  bool get usesPinnedFlutter => false;

  @override
  String get invocation => 'shorebird account switch [<email>] [--local]';

  @override
  String get description =>
      'Change which logged-in account commands use. With exactly two, the '
      'email can be left out.\n\n'
      'Examples:\n'
      '  shorebird account switch sam@acme.com\n'
      '  shorebird account switch sam@acme.com --local\n'
      '  shorebird account switch --local --unset\n\n'
      'For one command, pass --$accountOptionName <email> to it instead. For '
      'a shell or script, set $shorebirdAccountEnvVar.';

  @override
  Future<int> run() async {
    final local = results.flag(_localFlag);
    final unset = results.flag(_unsetFlag);
    final rest = results.rest;
    if (rest.length > 1) usageException('Pass one email.');
    // `shorebird account switch --account <email>` can only mean this.
    final typed = rest.firstOrNull ?? accountOption;
    if (unset) {
      if (!local || typed != null) {
        usageException('--$_unsetFlag goes with --$_localFlag and no email.');
      }
      return _forgetFolderChoice();
    }
    if (local && typed == null) {
      usageException('Name the account to use in this folder by its email.');
    }

    // Accounts are chosen by email, which an older CLI may not have stored.
    await auth.nameStoredLogins();
    final accounts = auth.accounts;
    final emails = [for (final account in accounts) ?account.email];
    final String target;
    if (typed == null) {
      final active = auth.activeAccount?.email;
      if (accounts.length != 2 || emails.length != 2 || active == null) {
        return reportError(
          message: accounts.length < 2
              ? 'There is no other account to switch to on this machine.'
              : 'Name the account to switch to.',
          hint: accounts.length < 2
              ? 'Run `shorebird login` to add one.'
              : _loggedIn(emails),
        );
      }
      target = emails.firstWhere((email) => !isSameEmail(email, active));
    } else {
      final match = emails.where((email) => isSameEmail(email, typed));
      if (match.isEmpty) {
        return reportError(
          message: emails.length < accounts.length
              ? 'Could not find out whose login is stored on this machine, so '
                    'cannot switch to $typed.'
              : '$typed is not logged in on this machine.',
          hint: [
            'Run `shorebird login` to log in to it.',
            if (emails.isNotEmpty) _loggedIn(emails),
          ].join('\n'),
        );
      }
      target = match.first;
    }

    final folder = local ? Directory.current.path : null;
    auth.switchAccount(target, folder: folder);
    if (isJsonMode) {
      emitJsonSuccess({'email': target, 'folder': folder});
    }
    logger.info(
      folder == null
          ? '${lightGreen.wrap('Switched to $target.')}'
          : '${lightGreen.wrap('Commands in $folder now use $target.')} The '
                'active account is unchanged.',
    );
    warnIfNotUsedHere(target);
    return ExitCode.success.code;
  }

  int _forgetFolderChoice() {
    final before = auth.folderChoice;
    final folder = Directory.current.path;
    auth.forgetFolderChoice(folder);
    final after = auth.folderChoice;
    if (isJsonMode) {
      emitJsonSuccess({'email': after?.email, 'folder': after?.folder});
    }
    if (before == null) {
      logger.info('No account was chosen for this folder.');
    } else if (after == null) {
      logger.info(
        'Forgot ${before.email} for this folder. Commands here use the '
        'active account.',
      );
      if (auth.activeAccount?.email case final active?) {
        warnIfNotUsedHere(active);
      }
    } else {
      logger.info(
        '${before.folder == after.folder ? 'No account was chosen for this '
                  'folder itself' : 'Forgot ${before.email} for this folder'}. '
        'Commands here use ${after.email}, chosen for ${after.folder}.',
      );
    }
    return ExitCode.success.code;
  }

  static String _loggedIn(List<String> emails) =>
      'Logged in on this machine: ${emails.join(', ')}.';
}

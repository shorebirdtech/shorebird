import 'package:shorebird_cli/src/commands/login_command.dart';

/// {@template account_add_command}
/// `shorebird account add`, another name for `shorebird login`.
/// {@endtemplate}
class AccountAddCommand extends LoginCommand {
  /// {@macro account_add_command}
  AccountAddCommand();

  @override
  String get name => 'add';

  @override
  String get description =>
      'Log in to another account (the same as `shorebird login`).';
}

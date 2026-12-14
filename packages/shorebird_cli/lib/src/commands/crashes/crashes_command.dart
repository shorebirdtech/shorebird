import 'package:shorebird_cli/src/commands/crashes/crashes_list_command.dart';
import 'package:shorebird_cli/src/commands/crashes/crashes_view_command.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';

/// {@template crashes_command}
/// `shorebird crashes`
/// Commands for inspecting crash reports for an app.
/// {@endtemplate}
class CrashesCommand extends ShorebirdCommand {
  /// {@macro crashes_command}
  CrashesCommand() {
    addSubcommand(CrashesListCommand());
    addSubcommand(CrashesViewCommand());
  }

  @override
  String get name => 'crashes';

  @override
  bool get hidden => true;

  @override
  bool get usesPinnedFlutter => false;

  @override
  String get defaultSubcommand => 'list';

  @override
  String get description =>
      'Inspect crash reports for an app. With no subcommand, lists crash '
      'groups (the same as `shorebird crashes list`).\n\n'
      'Examples:\n'
      '  shorebird crashes\n'
      '  shorebird crashes list --platform ios\n'
      '  shorebird crashes view 42';
}

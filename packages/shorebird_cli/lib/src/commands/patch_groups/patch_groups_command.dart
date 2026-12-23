import 'package:shorebird_cli/src/commands/patch_groups/patch_groups.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';

/// Commands for managing patch groups.
class PatchGroupsCommand extends ShorebirdCommand {
  /// Creates the patch groups command.
  PatchGroupsCommand() {
    addSubcommand(PatchGroupsAddCommand());
    addSubcommand(PatchGroupsInfoCommand());
    addSubcommand(PatchGroupsListCommand());
    addSubcommand(PatchGroupsRemoveCommand());
  }

  @override
  String get name => 'patch-groups';

  @override
  String get description => 'Manage groups of releases patched together.';
}

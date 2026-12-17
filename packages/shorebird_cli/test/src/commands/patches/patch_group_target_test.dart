import 'package:mason_logger/mason_logger.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/commands/patches/patch_group_target.dart';
import 'package:shorebird_cli/src/commands/patches/patch_number_argument.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:test/test.dart';

import '../../helpers.dart';
import '../../mocks.dart';

class _TargetCommand extends ShorebirdCommand
    with PatchGroupTarget, PatchNumberArgument {
  _TargetCommand() {
    argParser
      ..addOption(CommonArguments.releaseVersionArg.name)
      ..addOption(CommonArguments.patchNumberArg.name);
    addPatchGroupOption(action: 'update');
  }

  @override
  String get name => 'target';

  @override
  String get description => 'Test target resolution.';

  @override
  Future<int> run() async => ExitCode.success.code;
}

void main() {
  useTempWorkingDirectory();

  group(PatchGroupTarget, () {
    late ShorebirdLogger logger;
    late _TargetCommand command;

    R runWithOverrides<R>(R Function() body, {bool jsonMode = false}) {
      return runScoped(
        body,
        values: {
          isJsonModeRef.overrideWith(() => jsonMode),
          loggerRef.overrideWith(() => logger),
        },
      );
    }

    setUp(() {
      logger = MockShorebirdLogger();
      command = _TargetCommand();
    });

    test('resolves --patch-group when single-release flags are absent', () {
      command.testArgResults = command.argParser.parse([
        '--patch-group',
        'prod',
      ]);
      final result = runWithOverrides(command.resolvePatchTarget);
      expect(result.patchGroup, equals('prod'));
      expect(result.releaseVersion, isNull);
      expect(result.errorCode, isNull);
    });

    test('resolves single-release flags when --patch-group is absent', () {
      command.testArgResults = command.argParser.parse([
        '--release-version',
        '1.0.0+1',
        '--patch-number',
        '2',
      ]);
      final result = runWithOverrides(command.resolvePatchTarget);
      expect(result.patchGroup, isNull);
      expect(result.releaseVersion, equals('1.0.0+1'));
      expect(result.errorCode, isNull);
    });

    test('rejects --patch-group combined with --release-version', () async {
      command.testArgResults = command.argParser.parse([
        '--patch-group',
        'prod',
        '--release-version',
        '1.0.0+1',
      ]);
      final (:exitCode, :json) = await captureJson(() async {
        final result = runWithOverrides(
          command.resolvePatchTarget,
          jsonMode: true,
        );
        return result.errorCode ?? ExitCode.success.code;
      });
      expect(exitCode, equals(ExitCode.usage.code));
      expect(
        (json['error'] as Map<String, dynamic>)['message'],
        contains('--patch-group cannot be used with'),
      );
    });

    test('rejects --patch-group combined with --patch-number', () {
      command.testArgResults = command.argParser.parse([
        '--patch-group',
        'prod',
        '--patch-number',
        '1',
      ]);
      final result = runWithOverrides(command.resolvePatchTarget);
      expect(result.errorCode, equals(ExitCode.usage.code));
    });

    test('rejects blank --patch-group', () {
      command.testArgResults = command.argParser.parse([
        '--patch-group',
        '   ',
      ]);
      final result = runWithOverrides(command.resolvePatchTarget);
      expect(result.errorCode, equals(ExitCode.usage.code));
    });

    test('rejects missing both --patch-group and single-release flags', () {
      command.testArgResults = command.argParser.parse([]);
      final result = runWithOverrides(command.resolvePatchTarget);
      expect(result.errorCode, equals(ExitCode.usage.code));
    });

    test(
      'rejects missing --release-version when only --patch-number is set',
      () {
        command.testArgResults = command.argParser.parse([
          '--patch-number',
          '1',
        ]);
        final result = runWithOverrides(command.resolvePatchTarget);
        expect(result.errorCode, equals(ExitCode.usage.code));
      },
    );

    test(
      'rejects missing --patch-number when only --release-version is set',
      () {
        command.testArgResults = command.argParser.parse([
          '--release-version',
          '1.0.0+1',
        ]);
        final result = runWithOverrides(command.resolvePatchTarget);
        expect(result.errorCode, equals(ExitCode.usage.code));
      },
    );
  });

  group(PatchNumberArgument, () {
    late ShorebirdLogger logger;
    late _TargetCommand command;

    setUp(() {
      logger = MockShorebirdLogger();
      command = _TargetCommand();
    });

    test(
      'reports usage error instead of throwing when --patch-number is null',
      () {
        command.testArgResults = command.argParser.parse([]);
        final result = runScoped(
          command.resolvePatchNumber,
          values: {
            isJsonModeRef.overrideWith(() => false),
            loggerRef.overrideWith(() => logger),
          },
        );
        expect(result.patchNumber, isNull);
        expect(result.errorCode, equals(ExitCode.usage.code));
      },
    );
  });
}

import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/orgs/organization_scoped_command.dart';
import 'package:shorebird_cli/src/commands/service_accounts/service_account_scoped_command.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/src/base/process.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// The most days a key that expires can last, which is also the default.
const _maxExpiryDays = 365;

/// The `--expires-in-days` value for a key that never expires.
const _neverExpires = 'never';

/// {@template service_account_keys_create_command}
/// `shorebird service-accounts keys create <name or id> --name <key name>`
/// Create a key for a service account and print it once.
/// {@endtemplate}
class ServiceAccountKeysCreateCommand extends ShorebirdCommand
    with OrganizationScopedCommand, ServiceAccountScopedCommand {
  /// {@macro service_account_keys_create_command}
  ServiceAccountKeysCreateCommand() {
    argParser
      ..addOption(
        'name',
        help:
            'What to call the key, such as where it will be stored. '
            'Required.',
      )
      ..addOption(
        'expires-in-days',
        help:
            'How many days the key works, from 1 to $_maxExpiryDays, or '
            '"$_neverExpires" for a key that works until it is revoked.',
        valueHelp: 'days',
        defaultsTo: '$_maxExpiryDays',
      );
    addOrganizationScopeOption();
  }

  @override
  String get name => 'create';

  @override
  String get invocation =>
      'shorebird service-accounts keys create '
      '<service account name or id> --name <key name>';

  @override
  String get commandLine => 'shorebird service-accounts keys create';

  @override
  String get description =>
      'Creates an API key for a service account and prints it, once: it '
      "can't be shown again. Needs an Admin's or Owner's `shorebird login`; "
      'no API key can create one.\n\n'
      'Only the key goes to stdout, so a script can store it without showing '
      "it. It is left out of the run's log file.\n"
      r'  key=$(shorebird service-accounts keys create release-bot --name '
      'github --org-id 42) &&\n'
      r'    printf %s "$key" | gh secret set SHOREBIRD_TOKEN'
      '\n\n'
      'On Business and Enterprise plans, GitHub Actions can sign in without '
      'a key: see shorebird service-accounts trust add.\n\n'
      '${ShorebirdCommand.jsonHint(
        'shorebird service-accounts keys create release-bot --name github '
        '--org-id 42 --json',
      )}';

  @override
  bool get reservesStdout => true;

  @override
  Future<int> run() => runPrintingSecret(_run);

  Future<int> _run(IOSink output) async {
    final keyName = (results['name'] as String?)?.trim() ?? '';
    if (keyName.isEmpty) {
      return reportError(
        message: 'Name the key with --name, e.g. --name github.',
        hint: 'Usage: $invocation',
      );
    }
    final expiryArg = results['expires-in-days'] as String;
    final expiresInDays = int.tryParse(expiryArg, radix: 10);
    if (expiryArg != _neverExpires &&
        (expiresInDays == null ||
            expiresInDays < 1 ||
            expiresInDays > _maxExpiryDays)) {
      return reportError(
        message:
            '--expires-in-days must be from 1 to $_maxExpiryDays, or '
            '"$_neverExpires".',
      );
    }

    final (:resolved, :errorCode) = await resolveServiceAccount();
    if (errorCode != null) return errorCode;
    final account = resolved!.account;

    late final CreateServiceAccountKeyResponse key;
    final createError = await guardApiCall(
      () async {
        try {
          key = await codePushClientWrapper.createServiceAccountKey(
            organizationId: account.organizationId,
            serviceAccountId: account.id,
            name: keyName,
            expiresInDays: expiresInDays,
          );
        } on ProcessExit catch (error) {
          _explainFailure(error, account);
          rethrow;
        }
      },
      code: JsonErrorCode.softwareError,
      message: 'Failed to create a key for "${account.name}".',
    );
    if (createError != null) return createError;

    final expiry = key.expiresAt == null
        ? 'never expires'
        : 'expires ${formatDate(key.expiresAt)}';
    // On stderr, with --json too, so the key can be revoked if whatever reads
    // stdout loses it.
    logger
      ..success(
        'Created key ${key.id} ("${key.name}") for "${account.name}" '
        '($expiry).',
      )
      ..info(
        'Store it now: it is shown only once. If it is lost, revoke it: '
        '${_keysCommand('revoke', account, '${key.id} ')}',
      );

    if (isJsonMode) {
      emitJsonSuccess({
        'service_account_id': account.id,
        'id': key.id,
        'name': key.name,
        'api_key': key.apiKey,
        'created_at': jsonTime(key.createdAt),
        'expires_at': jsonTime(key.expiresAt),
      });
      return ExitCode.success.code;
    }

    output.writeln(key.apiKey);
    return ExitCode.success.code;
  }

  /// Says what to do about [error], a failed request to create a key for
  /// [account]: which sign-in it needs, or, unless the server refused it,
  /// that a key may exist.
  void _explainFailure(ProcessExit error, ServiceAccount account) {
    final status = error is ApiErrorExit ? error.error.statusCode : null;
    if (status == HttpStatus.forbidden) {
      logger.info(
        "Creating a key needs an Admin's or Owner's `shorebird login`, with "
        '$shorebirdTokenEnvVar unset.',
      );
    } else if (status == null || status < 400 || status >= 500) {
      logger.warn(
        'A key may have been created anyway. Check before retrying: '
        '${_keysCommand('list', account)}',
      );
    }
  }

  /// The command line that runs `keys` [verb] on [account].
  String _keysCommand(String verb, ServiceAccount account, [String id = '']) =>
      'shorebird service-accounts keys $verb '
      '$serviceAccountIdPrefix${account.id} $id'
      '--org-id ${account.organizationId}';
}

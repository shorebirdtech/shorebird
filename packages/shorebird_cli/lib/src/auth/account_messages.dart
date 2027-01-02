import 'package:mason_logger/mason_logger.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/logging/logging.dart';

/// What to call a login that does not name its user.
const unknownAccount = 'an account whose email is not known';

/// Whether commands run here use a login stored on this machine, rather than
/// an API key or GitHub Actions OIDC.
///
/// Also true when there is no credential at all, as no other is used.
bool get _usesStoredLogin => switch (auth.credentialKind) {
  null || CredentialKind.login => true,
  CredentialKind.apiKey || CredentialKind.gitHubActionsOidc => false,
};

/// The accounts logged in on this machine, as `--json` output lists them.
List<Map<String, Object?>> accountsJson() {
  final active = auth.activeAccount;
  final usedHere = _usesStoredLogin ? auth.storedLogin : null;
  return [
    for (final account in auth.accounts)
      {
        'email': account.email,
        'active': account.path == active?.path,
        'used_here': account.path == usedHere?.path,
      },
  ];
}

/// Logs the accounts logged in on this machine, one a line, marking the
/// active one and the one used here.
void logAccounts() {
  final active = auth.activeAccount;
  final storedLogin = auth.storedLogin;
  final accounts = auth.accounts;
  final chosen = _howChosen;
  for (final account in accounts) {
    final isActive = account.path == active?.path;
    final isUsedHere = account.path == storedLogin?.path;
    final marks = [
      if (isActive) 'active',
      if (isUsedHere && _usesStoredLogin && (chosen != null || !isActive))
        'used here',
      if (isUsedHere) ?chosen,
    ];
    logger.info(
      [
        lightCyan.wrap(account.email ?? unknownAccount),
        if (marks.isNotEmpty) '(${marks.join(', ')})',
      ].join('  '),
    );
  }
}

/// How the account used here was chosen, or null when it is the active one.
String? get _howChosen {
  if (auth.namedAccount case final named?) return 'chosen with ${named.by}';
  final choice = auth.folderChoice;
  return choice == null ? null : 'chosen for ${choice.folder}';
}

/// Says that an API key or GitHub Actions OIDC is used instead of the
/// accounts on this machine, and returns whether one is.
bool noteOtherCredential() {
  if (_usesStoredLogin) return false;
  logger.info(
    auth.isUsingApiKey
        ? '$shorebirdTokenEnvVar is set, so commands use it, not the '
              'accounts on this machine.'
        : 'Commands in this job sign in with GitHub Actions OIDC, not '
              'with the accounts on this machine.',
  );
  return true;
}

/// Warns when the next command run here would not use the account with
/// [email], which was just logged in or switched to.
void warnIfNotUsedHere(String email) {
  if (noteOtherCredential()) return;
  if (auth.environmentAccount case final named?) {
    if (isSameEmail(named.email, email)) return;
    logger.warn(
      '${named.by} is set to ${named.email}, so commands in this shell use '
      'that account.',
    );
    return;
  }
  final choice = auth.folderChoice;
  if (choice == null || isSameEmail(choice.email, email)) return;
  logger.warn(
    'Commands in this folder still use ${choice.email}, chosen for '
    '${choice.folder}. To use $email here, run '
    '${lightCyan.wrap('shorebird account switch $email --local')}.',
  );
}

/// Says which account a release or patch is made as, when more than one is
/// logged in.
Future<void> logAccountInUse() async {
  if (auth.credentialKind != CredentialKind.login) return;
  if (auth.accounts.length < 2) return;
  final email = await auth.fetchEmail() ?? unknownAccount;
  final chosen = _howChosen;
  logger.info(
    '👤 Using account ${lightCyan.wrap(email)}'
    '${chosen == null ? '' : ' ($chosen)'}',
  );
}

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/auth/credential_source.dart';
import 'package:shorebird_cli/src/auth/same_email.dart';
import 'package:shorebird_cli/src/logging/logging.dart';

/// A login stored on this machine: the credentials file it is in, and the
/// email of the user it belongs to, when the file names one.
typedef StoredAccount = ({String path, String? email});

/// The account a command was told to use, and `by` what, such as
/// `--account`.
typedef NamedAccount = ({String email, String by});

/// The account chosen for a folder and those below it.
typedef FolderChoice = ({String folder, String email});

/// Reads which user the credentials file at a path belongs to: null when it
/// holds no usable login, and a null `email` when it does not name the user.
typedef ReadStoredAccount = StoredAccount? Function(String path);

/// The logins for one auth service on this machine, and which one to use.
///
/// The first login stays in [primaryPath], the file CLIs that kept a single
/// login use. Each one added beside it gets a file of its own in
/// [directory], so refreshing one never touches another.
///
/// An index file beside [directory], which holds no secrets, records the
/// active account and the accounts chosen for folders. The credentials files,
/// not the index, say which accounts are logged in: an older CLI can replace
/// the login in [primaryPath] without knowing about the index. With no index,
/// the login in [primaryPath] is the one to use.
///
/// When the account to use is not logged in, or its file cannot be read, no
/// account is used. Another one never takes its place.
class AccountStore {
  /// Creates an [AccountStore] for the login in [primaryPath] and those added
  /// in [directory].
  AccountStore({
    required this.primaryPath,
    required this.directory,
    required ReadStoredAccount readAccount,
    required void Function(String path, String contents) writeFile,
  }) : _readAccount = readAccount,
       _writeFile = writeFile;

  /// The credentials file of the first login.
  final String primaryPath;

  /// The directory of the added logins' credentials files.
  final String directory;

  final ReadStoredAccount _readAccount;

  /// Replaces the file at a path so that no other process reads part of it.
  final void Function(String path, String contents) _writeFile;

  // Beside the directory, not in it, so no email can name its file.
  File get _indexFile => File('$directory.json');

  /// The accounts logged in on this machine: the one in [primaryPath] first,
  /// then the added ones by file name.
  List<StoredAccount> get accounts => [
    ?_readAccount(primaryPath),
    for (final path in _addedPaths) ?_readAccount(path),
  ];

  List<String> get _addedPaths {
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(directory).listSync();
    } on PathNotFoundException {
      return const [];
    }
    return [
      for (final entry in entries)
        if (entry is File && p.extension(entry.path) == '.json') entry.path,
    ]..sort();
  }

  /// The account to use in [currentFolder]: the one [named], else the one
  /// chosen for the nearest folder at or above it, else the active one.
  ///
  /// Its file may hold no usable login: then that account is logged out.
  ///
  /// Throws a [CredentialSourceException] saying why when there is no such
  /// file, or no telling which account to use.
  StoredAccount accountFor({
    required Directory Function() currentFolder,
    NamedAccount? named,
  }) {
    try {
      if (named != null) {
        return _accountOf(
          named.email,
          orElse:
              '${named.email}, the Shorebird account chosen with ${named.by}, '
              'is not logged in.',
        );
      }

      // Most machines have one login and no index. Use its file without
      // reading it, whether or not it holds a login.
      if (_hasOneLogin) return (path: primaryPath, email: null);

      final index = _readIndex();
      if (index == null) {
        throw CredentialSourceException(
          'Could not tell which Shorebird account to use.',
          hint: _switchHint,
        );
      }
      String? folder;
      try {
        folder = currentFolder().path;
      } on FileSystemException catch (error) {
        // The current folder was deleted, so no choice was made for it.
        logger.detail('Could not read the current folder: $error');
      }
      final choice = folder == null ? null : _choiceIn(index.folders, folder);
      if (choice != null) {
        return _accountOf(
          choice.email,
          orElse:
              '${choice.email}, the Shorebird account chosen for '
              '${choice.folder}, is not logged in.',
        );
      }
      final active = index.active;
      if (active == null) {
        throw CredentialSourceException(
          'None of your Shorebird accounts is active.',
          hint: _switchHint,
        );
      }
      return _accountOf(
        active,
        orElse: '$active, your active Shorebird account, is not logged in.',
      );
    } on FileSystemException catch (error) {
      // Logging in would fail the same way, so do not suggest it.
      throw CredentialSourceException(
        'Could not read your Shorebird accounts: ${error.message} '
        '(${error.path ?? directory}).',
      );
    }
  }

  /// The login of the account with [email]. Throws a
  /// [CredentialSourceException] with the message [orElse] when it has none.
  StoredAccount _accountOf(String email, {required String orElse}) {
    final account = find(email);
    if (account != null) return account;

    // Its file may not be readable, or not name its user. One that names
    // another user is not its login.
    final added = _addedPathOf(email);
    if (File(added).existsSync() && _readAccount(added)?.email == null) {
      return (path: added, email: email);
    }
    throw CredentialSourceException(
      orElse,
      hint: accounts.any((account) => account.email == null)
          // `shorebird account list` learns the email and stores it.
          ? 'A login on this machine does not say whose it is. Run '
                '`shorebird account list` to find out, then try again.'
          : 'Run `shorebird login` to log in to it, or '
                '`shorebird account list` to see the accounts on this '
                'machine.',
    );
  }

  String get _switchHint {
    final emails = [for (final account in accounts) ?account.email];
    return [
      'Run `shorebird account switch <email>` to choose one',
      if (emails.isNotEmpty) ': ${emails.join(', ')}',
      '.',
    ].join();
  }

  /// Whether this machine has only ever needed [primaryPath].
  bool get _hasOneLogin => _addedPaths.isEmpty && !_indexFile.existsSync();

  /// The account used where no folder choice applies. Null when none is
  /// active, or the active one is not logged in.
  StoredAccount? get activeAccount {
    if (_hasOneLogin) return _readAccount(primaryPath);
    final active = _readIndex()?.active;
    return active == null ? null : find(active);
  }

  /// The logged-in account with [email], or null.
  StoredAccount? find(String email) => findAll(email).firstOrNull;

  /// Every login stored for [email]. There is more than one only after an
  /// older CLI logged in, in [primaryPath], as an account also added here.
  List<StoredAccount> findAll(String email) => [
    for (final account in accounts)
      if (account.email case final other? when isSameEmail(other, email))
        account,
  ];

  /// The credentials file to store a login for [email] in: the one that
  /// account already has, [primaryPath] when it is free, or else a new one in
  /// [directory].
  ///
  /// With only one login, [primaryPath] is free when it holds no usable
  /// login. With more, a file there that cannot be read may be one of them,
  /// so it is free only when it does not exist.
  String pathToStore(String email) {
    final existing = find(email);
    if (existing != null) return existing.path;
    final primaryIsFree = _hasOneLogin
        ? _readAccount(primaryPath) == null
        : !File(primaryPath).existsSync();
    return primaryIsFree ? primaryPath : _addedPathOf(email);
  }

  String _addedPathOf(String email) {
    // `*` is the one character encodeComponent keeps that Windows does not
    // allow in a file name.
    final name = Uri.encodeComponent(
      email.toLowerCase(),
    ).replaceAll('*', '%2A');
    return p.join(directory, '$name.json');
  }

  /// Makes the account with [email], whose login is or is about to be stored
  /// at [path], the active one.
  ///
  /// Writes nothing while the only login is the one in [primaryPath], which
  /// is used without an index.
  void setActive(String email, {required String path}) {
    if (_hasOneLogin && path == primaryPath) return;
    _warnIfDamaged();
    _writeIndex((active: email, folders: _readIndex()?.folders ?? const {}));
  }

  /// The account chosen for the nearest folder at or above [folder], or null
  /// when none is.
  FolderChoice? folderChoice(String folder) =>
      _choiceIn(_readIndex()?.folders ?? const {}, folder);

  static FolderChoice? _choiceIn(Map<String, String> folders, String folder) {
    if (folders.isEmpty) return null;
    var current = _canonical(folder);
    while (true) {
      final email = folders[current];
      if (email != null) return (folder: current, email: email);
      final parent = p.dirname(current);
      if (parent == current) return null;
      current = parent;
    }
  }

  /// Uses the account with [email] in [folder] and the folders below it, or,
  /// with a null [email], forgets the choice made for [folder] itself.
  ///
  /// The index names accounts by email, so an only login that does not name
  /// its user must be given its email first. Throws a [StateError] otherwise,
  /// rather than leave that login inactive.
  void setFolderChoice(String folder, String? email) {
    final account = activeAccount;
    if (email != null && account != null && account.email == null) {
      throw StateError('The login in ${account.path} does not name its user.');
    }
    // The first write of the index must not leave the login used without one
    // inactive.
    _warnIfDamaged();
    final active = account?.email ?? _readIndex()?.active;
    final folders = {...?_readIndex()?.folders};
    final key = _canonical(folder);
    if (email == null) {
      if (folders.remove(key) == null) return;
    } else {
      folders[key] = email;
    }
    _writeIndex((active: active, folders: folders));
  }

  /// Deletes every login and every choice made between them.
  void deleteAll() {
    for (final path in [primaryPath, ..._addedPaths, _indexFile.path]) {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
  }

  /// Forgets that the account with [email] was active or chosen for a folder,
  /// once the user has logged it out and its files are deleted. An account
  /// left on its own becomes the active one.
  ///
  /// Not for a login that expired or is about to be replaced: the choices
  /// made for that account still hold.
  void forget(String email) {
    if (!_indexFile.existsSync()) return;
    final paths = [
      if (File(primaryPath).existsSync()) primaryPath,
      ..._addedPaths,
    ];
    if (paths.isEmpty) return _indexFile.deleteSync();
    final index = _readIndex();
    if (index == null) return;

    final folders = {
      for (final MapEntry(key: folder, value: choice) in index.folders.entries)
        if (!isSameEmail(choice, email)) folder: choice,
    };
    // Back to one login, used without an index. If it cannot be read, logging
    // in replaces it.
    if (folders.isEmpty && paths.length == 1 && paths.first == primaryPath) {
      return _indexFile.deleteSync();
    }

    final left = accounts;
    // A file that cannot be read may be another account's.
    final allReadable = left.length == paths.length;
    final old = index.active;
    var active = old != null && isSameEmail(old, email) ? null : old;
    if (active == null || find(active) == null) {
      final emails = {for (final account in left) account.email?.toLowerCase()};
      if (allReadable && emails.length == 1) active = left.first.email;
    }
    _writeIndex((active: active, folders: folders));
  }

  /// [folder] with its symbolic links resolved, so that one folder reached by
  /// two paths has one choice.
  static String _canonical(String folder) {
    final absolute = p.canonicalize(folder);
    try {
      return p.canonicalize(Directory(absolute).resolveSymbolicLinksSync());
    } on FileSystemException {
      return absolute;
    }
  }

  /// The index, or null when there is none or it is damaged in any way: a
  /// part of it is never used without the rest, which could pick an account
  /// the user did not.
  ///
  /// Throws a [FileSystemException] when there is one that cannot be read, so
  /// that it is not taken for an empty one and written over.
  ({String? active, Map<String, String> folders})? _readIndex() {
    try {
      // readAsStringSync reports bytes that are not UTF-8 as a file that
      // cannot be read, not as a damaged one.
      final contents = utf8.decode(_indexFile.readAsBytesSync());
      if (jsonDecode(contents) case {
        'active': final String? active,
        'folders': final Map<String, Object?> folders,
      } when folders.values.every((email) => email is String)) {
        return (active: active, folders: folders.cast<String, String>());
      }
      logger.detail('${_indexFile.path} is not an index of accounts.');
    } on PathNotFoundException {
      return null;
    } on FormatException catch (error) {
      logger.detail('Could not read ${_indexFile.path}: $error');
    }
    return null;
  }

  /// Warns, before a damaged index is replaced, of what goes with it.
  void _warnIfDamaged() {
    if (!_indexFile.existsSync() || _readIndex() != null) return;
    logger.warn(
      'The accounts chosen for folders on this machine could not be read and '
      'are forgotten. Choose them again with '
      '`shorebird account switch <email> --local`.',
    );
  }

  void _writeIndex(({String? active, Map<String, String> folders}) index) =>
      _writeFile(
        _indexFile.path,
        jsonEncode({'active': index.active, 'folders': index.folders}),
      );
}

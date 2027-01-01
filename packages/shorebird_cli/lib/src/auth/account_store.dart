import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/logging/logging.dart';

/// A login stored on this machine: the credentials file it is in, and the
/// email of the user it belongs to, when the file names one.
typedef StoredAccount = ({String path, String? email});

/// Reads which user the credentials file at a path belongs to: null when it
/// holds no usable login, and a null `email` when it does not name the user.
typedef ReadStoredAccount = StoredAccount? Function(String path);

/// Whether [a] and [b] are the same account's email. The case of an email
/// does not tell two accounts apart.
bool isSameEmail(String a, String b) => a.toLowerCase() == b.toLowerCase();

/// The logins for one auth service on this machine, and which one to use.
///
/// The first login stays in [primaryPath], the file CLIs that kept a single
/// login use. Each one added beside it gets a file of its own in
/// [directory], so refreshing one never touches another.
///
/// An index file in [directory], which holds no secrets, records the active
/// account and the accounts chosen for folders. The credentials files, not
/// the index, say which accounts are logged in: an older CLI can replace the
/// login in [primaryPath] without knowing about the index. With no index and
/// no added login, the login in [primaryPath] is the one to use.
class AccountStore {
  /// Creates an [AccountStore] for the login in [primaryPath] and those added
  /// in [directory].
  AccountStore({
    required this.primaryPath,
    required this.directory,
    required ReadStoredAccount readAccount,
  }) : _readAccount = readAccount;

  /// The credentials file of the first login.
  final String primaryPath;

  /// The directory of the index and of the added logins' credentials files.
  final String directory;

  final ReadStoredAccount _readAccount;

  File get _indexFile => File(p.join(directory, 'index.json'));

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
        if (entry is File &&
            p.extension(entry.path) == '.json' &&
            !p.equals(entry.path, _indexFile.path))
          entry.path,
    ]..sort();
  }

  /// The credentials file to use in [currentFolder]: the account chosen for
  /// the nearest folder at or above it, else the active account.
  ///
  /// Null when that account is not logged in, or when several are and none is
  /// active. Another account is never used in its place.
  String? pathFor({required Directory Function() currentFolder}) {
    // Most machines have one login and no index. Use its file without
    // reading it, whether or not it holds a login.
    if (!_indexFile.existsSync() && _addedPaths.isEmpty) return primaryPath;

    String? chosen;
    try {
      chosen = folderChoice(currentFolder().path);
    } on FileSystemException catch (error) {
      // The current folder was deleted, so no choice was made for it.
      logger.detail('Could not read the current folder: $error');
    }
    if (chosen != null) return find(chosen)?.path;
    return activeAccount?.path;
  }

  /// The account used where nothing else chooses one: the one last made
  /// active or, when that one is gone, the only one logged in. Null when
  /// there is none, or several with none active.
  StoredAccount? get activeAccount {
    final accounts = this.accounts;
    if (accounts.length <= 1) return accounts.firstOrNull;

    final indexExists = _indexFile.existsSync();
    if (!indexExists) {
      return accounts
          .where((account) => p.equals(account.path, primaryPath))
          .firstOrNull;
    }
    final active = _readIndex().active;
    return active == null ? null : _findIn(accounts, active);
  }

  /// The logged-in account with [email], or null.
  StoredAccount? find(String email) => _findIn(accounts, email);

  static StoredAccount? _findIn(List<StoredAccount> accounts, String email) =>
      accounts.where((account) {
        final other = account.email;
        return other != null && isSameEmail(other, email);
      }).firstOrNull;

  /// The credentials file to store a login for [email] in: the one that
  /// account already has, [primaryPath] when it holds no login, or else a new
  /// one in [directory].
  String pathToStore(String email) {
    final existing = find(email);
    if (existing != null) return existing.path;
    if (_readAccount(primaryPath) == null) return primaryPath;
    // `*` is the one character encodeComponent keeps that Windows does not
    // allow in a file name.
    final name = Uri.encodeComponent(
      email.toLowerCase(),
    ).replaceAll('*', '%2A');
    return p.join(directory, '$name.json');
  }

  /// Makes the account with [email] the active one.
  ///
  /// Writes nothing while the only login is the one in [primaryPath], which
  /// is used without an index.
  void setActive(String email) {
    if (!_indexFile.existsSync() && _addedPaths.isEmpty) return;
    final index = _readIndex();
    _writeIndex((active: email, folders: index.folders));
  }

  /// The email of the account chosen for the nearest folder at or above
  /// [folder], or null when none is.
  String? folderChoice(String folder) {
    final folders = _readIndex().folders;
    if (folders.isEmpty) return null;
    var current = _canonical(folder);
    while (true) {
      final choice = folders[current];
      if (choice != null) return choice;
      final parent = p.dirname(current);
      if (parent == current) return null;
      current = parent;
    }
  }

  /// Uses the account with [email] in [folder] and the folders below it, or,
  /// with a null [email], forgets the choice made for [folder] itself.
  void setFolderChoice(String folder, String? email) {
    final index = _readIndex();
    final folders = {...index.folders};
    final key = _canonical(folder);
    if (email == null) {
      if (folders.remove(key) == null) return;
    } else {
      folders[key] = email;
    }
    // The first write of the index must not leave the login used without one
    // inactive.
    final active = _indexFile.existsSync()
        ? index.active
        : activeAccount?.email;
    _writeIndex((active: active, folders: folders));
  }

  /// Forgets that the account with [email] was active or chosen for a folder,
  /// once it is logged out. Does nothing when there is no index.
  void forget(String email) {
    if (!_indexFile.existsSync()) return;
    final index = _readIndex();
    final active = index.active;
    _writeIndex((
      active: active != null && isSameEmail(active, email) ? null : active,
      folders: {
        for (final MapEntry(key: folder, value: choice)
            in index.folders.entries)
          if (!isSameEmail(choice, email)) folder: choice,
      },
    ));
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

  /// The index, empty when there is none or it cannot be read. Without it no
  /// account is active unless only one is logged in, so an unreadable index
  /// never makes the CLI act as an account the user did not pick.
  ({String? active, Map<String, String> folders}) _readIndex() {
    const empty = (active: null, folders: <String, String>{});
    try {
      final json = jsonDecode(_indexFile.readAsStringSync());
      if (json is! Map) return empty;
      final active = json['active'];
      final folders = json['folders'];
      return (
        active: active is String ? active : null,
        folders: {
          if (folders is Map)
            for (final MapEntry(:key, :value) in folders.entries)
              if (key is String && value is String) key: value,
        },
      );
    } on PathNotFoundException {
      return empty;
    } on Exception catch (error) {
      logger.detail('Could not read ${_indexFile.path}: $error');
      return empty;
    }
  }

  /// Writes the index to a temporary file, then renames it into place, so
  /// another shorebird process never reads part of it.
  void _writeIndex(({String? active, Map<String, String> folders}) index) {
    final contents = jsonEncode({
      'active': ?index.active,
      'folders': index.folders,
    });
    final temp = File('${_indexFile.path}.$pid.tmp')
      ..createSync(recursive: true);
    try {
      temp
        ..writeAsStringSync(contents, flush: true)
        ..renameSync(_indexFile.path);
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }
}

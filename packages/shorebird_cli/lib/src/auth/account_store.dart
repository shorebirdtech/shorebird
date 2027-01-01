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

  /// The credentials file to use in [currentFolder]: the account chosen for
  /// the nearest folder at or above it, else the active account.
  ///
  /// The file may hold no usable login: then the account to use is logged
  /// out. Null when no file is that account's.
  String? pathFor({required Directory Function() currentFolder}) {
    try {
      // Most machines have one login and no index. Use its file without
      // reading it, whether or not it holds a login.
      final hasAddedLogins = _addedPaths.isNotEmpty;
      if (!hasAddedLogins && !_indexFile.existsSync()) return primaryPath;
      // No login to mistake for another account's, so report on, carry over
      // or remove whatever the file is, as with one login.
      if (!hasAddedLogins && _readAccount(primaryPath) == null) {
        return primaryPath;
      }

      String? chosen;
      try {
        chosen = folderChoice(currentFolder().path);
      } on FileSystemException catch (error) {
        // The current folder was deleted, so no choice was made for it.
        logger.detail('Could not read the current folder: $error');
      }
      if (chosen == null) {
        if (!_indexFile.existsSync()) return primaryPath;
        chosen = _readIndex().active;
      }
      if (chosen == null) return null;
      return find(chosen)?.path ?? _unusablePathOf(chosen);
    } on FileSystemException catch (error) {
      // Which account to use is unknown, so use none.
      logger
        ..warn('Could not read your Shorebird accounts in $directory.')
        ..detail('$error');
      return null;
    }
  }

  /// The file [email]'s login would be in, when there is one that cannot be
  /// used and no login for [email] can. Null when there is none.
  String? _unusablePathOf(String email) =>
      [
            _addedPathOf(email),
            primaryPath,
          ]
          .where(
            (path) => File(path).existsSync() && _readAccount(path) == null,
          )
          .firstOrNull;

  /// The account used where no folder choice applies. Null when none is
  /// active, or the active one is not logged in.
  StoredAccount? get activeAccount {
    if (!_indexFile.existsSync()) return _readAccount(primaryPath);
    final active = _readIndex().active;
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
    final primaryIsFree = _addedPaths.isEmpty && !_indexFile.existsSync()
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

  /// Makes the account with [email] the active one.
  ///
  /// Writes nothing while the only login is the one in [primaryPath], which
  /// is used without an index.
  void setActive(String email) {
    if (!_indexFile.existsSync() && _addedPaths.isEmpty) return;
    _writeIndex((active: email, folders: _readIndex().folders));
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
  /// once the user has logged it out. When that leaves one account, it
  /// becomes the active one, and when it leaves none, the index is deleted.
  ///
  /// Not for a login that expired or is about to be replaced: the choices
  /// made for that account still hold.
  void forget(String email) {
    if (!_indexFile.existsSync()) return;
    final left = accounts;
    if (left.isEmpty) {
      _indexFile.deleteSync();
      return;
    }
    final index = _readIndex();
    final active = index.active;
    final wasActive = active != null && isSameEmail(active, email);
    _writeIndex((
      active: left.length == 1 && (wasActive || active == null)
          ? left.single.email
          : wasActive
          ? null
          : active,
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

  /// The index, empty when there is none or it cannot be read. An unreadable
  /// one leaves no account active, rather than one the user may not have
  /// picked.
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

  void _writeIndex(({String? active, Map<String, String> folders}) index) =>
      _writeFile(
        _indexFile.path,
        jsonEncode({'active': ?index.active, 'folders': index.folders}),
      );
}

import 'dart:convert';
import 'dart:io';

import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/account_store.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:test/test.dart';

import '../helpers.dart';
import '../mocks.dart';

void main() {
  useTempWorkingDirectory();

  const personal = 'sam@personal.dev';
  const work = 'sam@acme.com';
  const other = 'sam@other.dev';

  group(AccountStore, () {
    late Directory root;
    late String primaryPath;
    late String directory;
    late ShorebirdLogger logger;
    late AccountStore store;

    R run<R>(R Function() body) =>
        runScoped(body, values: {loggerRef.overrideWith(() => logger)});

    /// Stores a login as `Auth` does, and returns its path.
    String logIn(String email) {
      final path = store.pathToStore(email);
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(email);
      store.setActive(email);
      return path;
    }

    File indexFile() => File('$directory.json');

    String folder(String path) =>
        (Directory(p.join(root.path, path))..createSync(recursive: true)).path;

    String? pathIn(String path) =>
        store.pathFor(currentFolder: () => Directory(path));

    setUp(() {
      root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      primaryPath = p.join(root.path, 'credentials-v2.json');
      directory = p.join(root.path, 'accounts', 'auth.shorebird.dev');
      logger = MockShorebirdLogger();
      store = AccountStore(
        primaryPath: primaryPath,
        directory: directory,
        readAccount: (path) {
          final file = File(path);
          if (!file.existsSync()) return null;
          final email = file.readAsStringSync();
          if (email == 'unreadable') return null;
          return (path: path, email: email.isEmpty ? null : email);
        },
        writeFile: (path, contents) => File(path)
          ..createSync(recursive: true)
          ..writeAsStringSync(contents),
      );
    });

    group('with one login', () {
      test('uses the primary file and writes no index', () {
        run(() {
          expect(pathIn(root.path), equals(primaryPath));
          expect(logIn(personal), equals(primaryPath));
          expect(pathIn(root.path), equals(primaryPath));
          expect(store.activeAccount?.email, equals(personal));
          File(primaryPath).deleteSync();
          store.forget(personal);
        });
        expect(indexFile().existsSync(), isFalse);
        expect(Directory(directory).existsSync(), isFalse);
      });

      test('does not look at the current folder', () {
        run(
          () => expect(
            store.pathFor(currentFolder: () => throw StateError('looked')),
            equals(primaryPath),
          ),
        );
      });

      test('keeps it active when a folder choice creates the index', () {
        run(() {
          logIn(personal);
          store.setFolderChoice(folder('acme'), personal);
          final path = store.pathToStore(work);
          File(path)
            ..createSync(recursive: true)
            ..writeAsStringSync(work);
          expect(store.activeAccount?.email, equals(personal));
        });
      });
    });

    group('with several logins', () {
      late String workPath;

      setUp(() {
        run(() {
          logIn(personal);
          workPath = logIn(work);
        });
      });

      test('gives an added login a file of its own and makes it active', () {
        run(() {
          expect(workPath, equals(p.join(directory, 'sam%40acme.com.json')));
          expect(
            store.accounts.map((account) => account.email),
            equals([personal, work]),
          );
          expect(pathIn(root.path), equals(workPath));
        });
      });

      test('stores a login again in the file it has', () {
        run(() {
          expect(store.pathToStore('SAM@acme.com'), equals(workPath));
          expect(store.pathToStore(personal), equals(primaryPath));
        });
      });

      test('names a file with characters every platform allows', () {
        run(
          () => expect(
            p.basename(store.pathToStore('a*/b@acme.com')),
            equals('a%2A%2Fb%40acme.com.json'),
          ),
        );
      });

      test('switches the active account', () {
        run(() {
          store.setActive(personal);
          expect(pathIn(root.path), equals(primaryPath));
        });
      });

      test('uses the primary login when the index is gone', () {
        indexFile().deleteSync();
        run(() => expect(pathIn(root.path), equals(primaryPath)));
      });

      for (final contents in ['not json', '[]']) {
        test('uses no account when the index is $contents', () {
          indexFile().writeAsStringSync(contents);
          run(() => expect(pathIn(root.path), isNull));
        });
      }

      test('uses the one left after the active one logs out', () {
        run(() {
          File(workPath).deleteSync();
          store.forget(work);
          expect(pathIn(root.path), equals(primaryPath));
        });
      });

      test('uses none when several are left and the active one is gone', () {
        run(() {
          final otherPath = logIn(other);
          File(otherPath).deleteSync();
          store.forget(other);
          expect(store.activeAccount, isNull);
          expect(pathIn(root.path), isNull);
        });
      });

      test('makes the last one left active, whichever logs out', () {
        run(() {
          final otherPath = logIn(other);
          File(otherPath).deleteSync();
          store.forget(other);
          File(primaryPath).deleteSync();
          store.forget(personal);
          expect(store.activeAccount?.email, equals(work));
        });
      });

      test('deletes the index once none is left', () {
        run(() {
          File(workPath).deleteSync();
          File(primaryPath).deleteSync();
          store.forget(work);
          expect(indexFile().existsSync(), isFalse);
          expect(pathIn(root.path), equals(primaryPath));
        });
      });

      test('uses no other account when the active one is gone', () {
        File(workPath).deleteSync();
        run(() {
          expect(pathIn(root.path), isNull);
          expect(store.activeAccount, isNull);
        });
      });

      test("uses the active account's file when it cannot be read", () {
        File(workPath).writeAsStringSync('unreadable');
        run(() => expect(pathIn(root.path), equals(workPath)));
      });

      test('uses the primary file when the active account was in it and it '
          'cannot be read', () {
        File(primaryPath).writeAsStringSync('unreadable');
        run(() {
          store.setActive(personal);
          expect(pathIn(root.path), equals(primaryPath));
          // It may be someone's login, so it is not written over.
          expect(store.pathToStore(other), isNot(equals(primaryPath)));
        });
      });

      test('uses the primary file for a login that cannot be read when it '
          'is the only one', () {
        File(workPath).deleteSync();
        File(primaryPath).writeAsStringSync('unreadable');
        run(() => expect(pathIn(root.path), equals(primaryPath)));
      });

      test('finds both logins of an account an older CLI logged in to', () {
        File(primaryPath).writeAsStringSync(work);
        run(
          () => expect(
            store.findAll(work).map((account) => account.path),
            equals([primaryPath, workPath]),
          ),
        );
      });

      test('warns and uses none when the accounts cannot be read', () {
        Directory(directory).deleteSync(recursive: true);
        File(directory).writeAsStringSync('');
        run(() => expect(pathIn(root.path), isNull));
        verify(
          () => logger.warn(any(that: contains(directory))),
        ).called(1);
      });

      test('keeps the active account when another one logs out', () {
        run(() {
          logIn(other);
          File(workPath).deleteSync();
          store.forget(work);
          expect(store.activeAccount?.email, equals(other));
        });
      });

      test('lists an account an older CLI logged in to', () {
        File(primaryPath).writeAsStringSync(other);
        run(() {
          expect(store.find(personal), isNull);
          expect(store.find(other)?.path, equals(primaryPath));
          expect(pathIn(root.path), equals(workPath));
        });
      });

      test('ignores a temporary file left behind', () {
        File('$workPath.1.tmp').writeAsStringSync(other);
        run(() => expect(store.accounts, hasLength(2)));
      });

      test('writes no secrets to the index', () {
        expect(
          jsonDecode(indexFile().readAsStringSync()),
          equals({'active': work, 'folders': <String, Object?>{}}),
        );
        expect(
          Directory(directory).listSync().map((e) => p.basename(e.path)),
          equals(['sam%40acme.com.json']),
        );
      });

      group('folder choice', () {
        test('applies to the folder and those below it, nearest first', () {
          final clients = folder('clients');
          final app = folder('clients/acme/app');
          run(() {
            store
              ..setFolderChoice(clients, personal)
              ..setFolderChoice(p.dirname(app), work)
              ..setActive(personal);
            expect(pathIn(app), equals(workPath));
            expect(pathIn(clients), equals(primaryPath));
            expect(store.activeAccount?.email, equals(personal));
            expect(store.folderChoice(root.path), isNull);
          });
        });

        test('is forgotten on request', () {
          final clients = folder('clients');
          run(() {
            store
              ..setFolderChoice(clients, personal)
              ..setFolderChoice(clients, null)
              ..setFolderChoice(clients, null);
            expect(store.folderChoice(clients), isNull);
          });
        });

        test('is forgotten when its account logs out', () {
          final clients = folder('clients');
          final mine = folder('mine');
          run(() {
            store
              ..setFolderChoice(clients, work)
              ..setFolderChoice(mine, personal)
              ..forget(work);
            expect(store.folderChoice(clients), isNull);
            expect(store.folderChoice(mine), equals(personal));
          });
        });

        test('never falls back when its account is not logged in', () {
          final clients = folder('clients');
          run(() {
            store.setFolderChoice(clients, other);
            expect(pathIn(clients), isNull);
          });
        });

        test('holds for a folder reached through a link', () {
          final clients = folder('clients');
          final link = p.join(root.path, 'link');
          Link(link).createSync(clients);
          run(() {
            store
              ..setFolderChoice(clients, personal)
              ..setActive(work);
            expect(pathIn(link), equals(primaryPath));
          });
        }, testOn: '!windows');

        test('can be made for a folder that does not exist', () {
          final missing = p.join(root.path, 'missing');
          run(() {
            store.setFolderChoice(missing, personal);
            expect(store.folderChoice(missing), equals(personal));
          });
        });

        test('is skipped when the current folder was deleted', () {
          run(() {
            expect(
              store.pathFor(
                currentFolder: () => throw const FileSystemException('gone'),
              ),
              equals(workPath),
            );
          });
          verify(
            () => logger.detail(any(that: contains('current folder'))),
          ).called(1);
        });
      });
    });
  });
}

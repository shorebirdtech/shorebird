import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shorebird_redis_client/src/redis_client.dart';
import 'package:test/test.dart';

/// The waits between connection attempts, fired by the test instead of a
/// timer, so nothing here depends on how long anything takes.
class _ManualDelays {
  /// Every delay the connection asked for, in order.
  final requested = <Duration>[];

  final _pending = <Completer<void>>[];
  var _scheduled = Completer<void>();

  Future<void> call(Duration delay) {
    requested.add(delay);
    final completer = Completer<void>();
    _pending.add(completer);
    if (!_scheduled.isCompleted) _scheduled.complete();
    return completer.future;
  }

  /// Waits for the connection to schedule its next attempt.
  Future<void> untilScheduled() async {
    while (_pending.isEmpty) {
      if (_scheduled.isCompleted) _scheduled = Completer<void>();
      await _scheduled.future;
    }
  }

  /// Waits for the connection to schedule its next attempt, then lets it
  /// run.
  Future<void> fireNext() async {
    await untilScheduled();
    _pending.removeAt(0).complete();
  }
}

class _RecordingLogger implements RedisLogger {
  final errors = <String>[];

  var _connected = Completer<void>();

  /// Completes when the connection next logs that it connected.
  Future<void> get nextConnect => _connected.future;

  @override
  void debug(String message) {}

  @override
  void info(String message) {
    if (message == 'Connected.') {
      _connected.complete();
      _connected = Completer<void>();
    }
  }

  @override
  void error(String message, {Object? error, StackTrace? stackTrace}) {
    errors.add(message);
  }
}

/// A loopback server that answers every command with `+PONG`.
class _PongServer {
  _PongServer._(this._server) {
    _server.listen((socket) {
      _sockets.add(socket);
      final closed = _clientClosed;
      socket.listen(
        (data) {
          if (latin1.decode(data).contains('PING')) socket.write('+PONG\r\n');
        },
        onError: (_) {},
        onDone: () {
          if (!closed.isCompleted) closed.complete();
        },
      );
    });
  }

  var _clientClosed = Completer<void>();

  /// Completes when the client of the next connection this server accepts
  /// hangs up.
  Future<void> nextClientClosed() {
    _clientClosed = Completer<void>();
    return _clientClosed.future;
  }

  static Future<_PongServer> start() async =>
      _PongServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final _sockets = <Socket>[];

  Future<Socket> connect(RedisSocketOptions _) =>
      Socket.connect(InternetAddress.loopbackIPv4, _server.port);

  /// Drops every open client connection, as a server restart would.
  Future<void> dropClients() async {
    final sockets = List.of(_sockets);
    _sockets.clear();
    for (final socket in sockets) {
      await socket.close();
      socket.destroy();
    }
  }

  Future<void> close() async {
    await dropClients();
    await _server.close();
  }
}

final _retryLimitExceeded = isA<SocketException>().having(
  (e) => e.message,
  'message',
  'Connection retry limit exceeded',
);

Future<Socket> _timesOut(RedisSocketOptions _) async =>
    throw const SocketException('Connection timed out');

void main() {
  // Any error that escapes the connection unhandled fails the test it
  // happens in: package:test runs each test in a zone that reports one.
  group(RedisConnection, () {
    late _ManualDelays delays;
    late _RecordingLogger logger;
    late _PongServer server;
    late RedisSocketConnector connector;
    late RedisConnection connection;

    setUp(() async {
      delays = _ManualDelays();
      logger = _RecordingLogger();
      server = await _PongServer.start();
      connector = _timesOut;
      connection = RedisConnection(
        options: const RedisSocketOptions(
          retryAttempts: 3,
          maxRetryInterval: Duration(seconds: 4),
        ),
        logger: logger,
        connector: (options) => connector(options),
        delay: delays.call,
      );
    });

    tearDown(() async {
      await connection.close();
      await server.close();
    });

    group('when the server is unreachable at connect', () {
      test('fails connect once the retry budget is spent', () async {
        final connecting = expectLater(
          connection.connect(),
          throwsA(_retryLimitExceeded),
        );
        await delays.fireNext();
        await delays.fireNext();
        await connecting;

        expect(delays.requested, hasLength(3));
        expect(logger.errors, contains(startsWith('Connection retry limit')));
      });

      test('fails commands at once while it stays down', () async {
        final connecting = expectLater(
          connection.connect(),
          throwsA(_retryLimitExceeded),
        );
        await delays.fireNext();
        await delays.fireNext();
        await connecting;

        await expectLater(
          connection.execute(['PING']),
          throwsA(_retryLimitExceeded),
        );
      });

      test('keeps reconnecting, backing off up to the cap', () async {
        unawaited(connection.connect().then((_) {}, onError: (_) {}));
        for (var i = 0; i < 5; i++) {
          await delays.fireNext();
        }
        await delays.untilScheduled();

        expect(delays.requested, [
          const Duration(seconds: 1),
          const Duration(seconds: 1),
          const Duration(seconds: 1),
          const Duration(seconds: 2),
          const Duration(seconds: 4),
          const Duration(seconds: 4),
        ]);
      });

      test('recovers once the server is reachable', () async {
        unawaited(connection.connect().then((_) {}, onError: (_) {}));
        for (var i = 0; i < 4; i++) {
          await delays.fireNext();
        }
        // The last attempt fired has failed before the server comes back.
        await delays.untilScheduled();

        connector = server.connect;
        final connected = logger.nextConnect;
        await delays.fireNext();
        await connected;

        await expectLater(connection.connect(), completes);
        expect(await connection.execute(['PING']), equals('PONG'));
      });

      test('dials once however often connect is called', () async {
        var dials = 0;
        connector = (options) {
          dials++;
          return _timesOut(options);
        };
        final first = connection.connect();
        final second = connection.connect();
        await delays.fireNext();
        await delays.fireNext();

        await expectLater(first, throwsA(_retryLimitExceeded));
        await expectLater(second, throwsA(_retryLimitExceeded));
        expect(dials, equals(3));
      });
    });

    group('close', () {
      test('fails a connect that is still waiting', () async {
        final connecting = expectLater(
          connection.connect(),
          throwsA(isA<StateError>()),
        );
        await delays.untilScheduled();
        await connection.close();
        await connecting;
      });

      test('drops a socket whose dial finishes after it', () async {
        final dialed = Completer<Socket>();
        connector = (_) => dialed.future;
        unawaited(connection.connect().then((_) {}, onError: (_) {}));
        await connection.close();

        final clientClosed = server.nextClientClosed();
        dialed.complete(await server.connect(connection.options));

        await clientClosed;
        expect(connection.isClosed, isTrue);
      });
    });

    group('backoff', () {
      Future<List<Duration>> delaysFor(RedisSocketOptions options) async {
        final delays = _ManualDelays();
        final connection = RedisConnection(
          options: options,
          logger: _RecordingLogger(),
          connector: _timesOut,
          delay: delays.call,
        );
        addTearDown(connection.close);
        unawaited(connection.connect().then((_) {}, onError: (_) {}));
        for (var i = 0; i < 4; i++) {
          await delays.fireNext();
        }
        await delays.untilScheduled();
        return delays.requested;
      }

      test('grows from a floor when the retry interval is zero', () async {
        expect(
          await delaysFor(
            const RedisSocketOptions(
              retryAttempts: 1,
              retryInterval: Duration.zero,
            ),
          ),
          [
            Duration.zero,
            const Duration(milliseconds: 200),
            const Duration(milliseconds: 400),
            const Duration(milliseconds: 800),
            const Duration(milliseconds: 1600),
          ],
        );
      });

      test('keeps the floor when the cap is zero too', () async {
        final requested = await delaysFor(
          const RedisSocketOptions(
            retryAttempts: 1,
            retryInterval: Duration.zero,
            maxRetryInterval: Duration.zero,
          ),
        );
        expect(
          requested.skip(1),
          everyElement(const Duration(milliseconds: 100)),
        );
      });

      test('never drops below the retry interval', () async {
        expect(
          await delaysFor(
            const RedisSocketOptions(
              retryAttempts: 1,
              retryInterval: Duration(seconds: 10),
              maxRetryInterval: Duration(seconds: 5),
            ),
          ),
          everyElement(const Duration(seconds: 10)),
        );
      });
    });

    test('counts a dial that never finishes as a failed attempt', () async {
      // A TLS handshake that never completes: only the dial as a whole is
      // bounded, by the socket timeout.
      final hung = Completer<Socket>();
      connector = (_) => hung.future;
      final hungConnection = RedisConnection(
        options: const RedisSocketOptions(
          retryAttempts: 1,
          timeout: Duration(milliseconds: 20),
        ),
        logger: logger,
        connector: (options) => connector(options),
        delay: delays.call,
      );
      addTearDown(hungConnection.close);
      await expectLater(hungConnection.connect(), throwsA(_retryLimitExceeded));
    });

    group('when a connected server becomes unreachable', () {
      setUp(() async {
        connector = server.connect;
        await connection.connect();
        expect(await connection.execute(['PING']), equals('PONG'));
        connector = _timesOut;
        // Drops the socket as RedisClient does after a command keeps failing.
        await connection.recycle();
      });

      test(
        'spends the retry budget with nobody waiting, then recovers',
        () async {
          // The drop, then three failed attempts spend the budget, and two
          // more back off. Nothing is waiting on the connection throughout.
          for (var i = 0; i < 5; i++) {
            await delays.fireNext();
          }
          await delays.untilScheduled();
          expect(logger.errors, contains(startsWith('Connection retry limit')));
          await expectLater(
            connection.execute(['PING']),
            throwsA(_retryLimitExceeded),
          );

          connector = server.connect;
          final connected = logger.nextConnect;
          await delays.fireNext();
          await connected;

          await expectLater(connection.connect(), completes);
          expect(await connection.execute(['PING']), equals('PONG'));
        },
      );
    });
  });
}

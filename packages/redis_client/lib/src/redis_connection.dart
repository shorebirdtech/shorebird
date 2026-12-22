part of 'redis_client.dart';

/// Opens a socket to the server [options] name.
typedef RedisSocketConnector =
    Future<Socket> Function(RedisSocketOptions options);

/// Waits out the delay before the next connection attempt.
typedef RedisRetryDelay = Future<void> Function(Duration delay);

/// {@template redis_connection}
/// A single transport-level connection to a Redis server.
///
/// Owns the socket lifecycle: opening, authenticating, reconnect-on-drop,
/// and graceful close. Commands sent through [execute] wait for the socket
/// to be ready before being written to the wire.
///
/// Once [connect] is called it keeps reconnecting until [close], however
/// long the server is unreachable. After [RedisSocketOptions.retryAttempts]
/// failed attempts in a row, waiting callers fail with a [SocketException]
/// and new ones fail at once, until a connection opens again.
///
/// This type is internal to the package today and is not exported. A future
/// release will expose it so callers can pin a connection for transactions
/// and pipelining.
/// {@endtemplate}
class RedisConnection {
  /// {@macro redis_connection}
  ///
  /// [connector] and [delay] replace the socket dial and the wait between
  /// attempts, for tests.
  RedisConnection({
    required this.options,
    required this.logger,
    RedisSocketConnector connector = _connectSocket,
    RedisRetryDelay delay = _delay,
  }) : _connector = connector,
       _retryDelay = delay;

  /// The socket-level options used to dial and re-dial the server.
  final RedisSocketOptions options;

  /// The logger used for connection-lifecycle events.
  final RedisLogger logger;

  final RedisSocketConnector _connector;

  final RedisRetryDelay _retryDelay;

  /// The underlying connection to the Redis server.
  RespServerConnection? _connection;

  /// The underlying RESP client for the active connection.
  RespClient? _client;

  /// Whether the connection has been permanently closed.
  var _closed = false;

  /// Whether [connect] has started the reconnect loop. The loop runs until
  /// [close], so it is started once.
  var _started = false;

  /// A completer which completes when the socket is established. Never
  /// completed with an error: a failure nobody is waiting for would be an
  /// unhandled error that ends the process.
  var _connected = Completer<void>();

  /// Whether the socket is currently established.
  var _isConnected = false;

  /// Set once [RedisSocketOptions.retryAttempts] attempts in a row have
  /// failed, and cleared when a connection opens. While set, callers fail
  /// with it at once instead of waiting.
  SocketException? _unavailable;

  /// Completes, without an error, when the retry budget runs out, waking
  /// callers waiting for the socket so they can fail with [_unavailable].
  var _budgetSpent = Completer<void>();

  /// A completer which completes when the socket is torn down.
  /// Begins in a completed state since the connection is initially down.
  var _disconnected = Completer<void>()..complete();

  /// A future which completes when the socket is torn down.
  Future<void> get _untilDisconnected => _disconnected.future;

  /// Whether [close] has been called. After this returns true the connection
  /// is no longer usable.
  bool get isClosed => _closed;

  /// Open the socket. Returns once the connection is established.
  ///
  /// Throws a [SocketException] once [RedisSocketOptions.retryAttempts]
  /// attempts have failed. Reconnecting carries on in the background.
  Future<void> connect() async {
    if (_closed) throw StateError('RedisClient has been closed.');

    if (!_started) {
      _started = true;
      unawaited(_reconnect(failedAttempts: 0));
    }

    await _untilConnected();
  }

  /// Tear down the current socket without closing the connection logically.
  /// The reconnect loop will recreate the socket on subsequent use unless
  /// [close] has been called.
  Future<void> disconnect() async {
    logger.info('Disconnecting.');
    await _connection?.close();
    _reset();
    await _untilDisconnected;
    logger.info('Disconnected.');
  }

  /// Permanently close the connection. After this method is called, the
  /// instance is not usable.
  Future<void> close() {
    logger.info('Closing connection.');
    _closed = true;
    // Wakes callers still waiting to connect, which then fail as closed.
    final budgetSpent = _budgetSpent;
    _budgetSpent = Completer<void>();
    budgetSpent.complete();
    return disconnect();
  }

  /// Send a single command to the server. Waits for the socket to be ready
  /// before writing. Throws [RedisException] on a server-side error reply.
  /// Throws [StateError] if the connection has been closed, and
  /// [SocketException] if the retry budget runs out before it connects.
  ///
  /// If [cancel] completes before the socket is ready, the attempt is
  /// abandoned without writing [command] to the wire.
  Future<dynamic> execute(
    List<Object?> command, {
    Future<void>? cancel,
  }) async {
    if (_closed) throw StateError('RedisClient has been closed.');
    if (!await _untilConnected(cancel: cancel)) return null;
    final result = await RespCommandsTier0(_client!).execute(command);
    if (result.isError) throw RedisException(result.toString());
    return result.payload;
  }

  /// Close the underlying socket without closing the connection logically.
  /// The reconnect loop will recreate the socket on next [execute].
  ///
  /// Used by [RedisClient]'s retry policy to recover from a wedged socket
  /// after the retry budget is exhausted.
  Future<void> recycle() async {
    await _connection?.close();
  }

  /// Waits for the socket. Returns true once it is established, or false if
  /// [cancel] completes first. Throws [_unavailable] if the retry budget is
  /// spent, or runs out while waiting.
  Future<bool> _untilConnected({Future<void>? cancel}) async {
    if (_connected.isCompleted) return true;
    if (_unavailable case final error?) throw error;
    var connected = false;
    var canceled = false;
    await Future.any([
      _connected.future.then((_) => connected = true),
      _budgetSpent.future,
      ?cancel?.then((_) => canceled = true),
    ]);
    if (connected) return true;
    if (canceled) return false;
    if (_closed) throw StateError('RedisClient has been closed.');
    throw _unavailable ?? _retryLimitExceeded;
  }

  static const _retryLimitExceeded = SocketException(
    'Connection retry limit exceeded',
  );

  /// Fails the callers waiting for the socket, and those that come later
  /// until a connection opens. The reconnect loop carries on.
  void _spendBudget() {
    if (_unavailable != null) return;
    const error = _retryLimitExceeded;
    logger.error(
      'Connection retry limit exceeded. Still reconnecting, at most '
      '${options.maxRetryInterval.inMilliseconds}ms apart.',
      error: error,
    );
    _unavailable = error;
    final budgetSpent = _budgetSpent;
    _budgetSpent = Completer<void>();
    budgetSpent.complete();
  }

  /// The delay before the next attempt after [failedAttempts] in a row:
  /// [RedisSocketOptions.retryInterval] within the retry budget, then
  /// doubling after each further failure, from at least [_minBackoff], up to
  /// [RedisSocketOptions.maxRetryInterval]. Never less than the retry
  /// interval.
  Duration _delayAfter(int failedAttempts) {
    final interval = options.retryInterval;
    final beyondBudget = failedAttempts - options.retryAttempts;
    if (beyondBudget <= 0) return interval;
    final cap = options.maxRetryInterval > _minBackoff
        ? options.maxRetryInterval
        : _minBackoff;
    // Doubled step by step, stopping at the cap, so it cannot overflow.
    var delay = interval > _minBackoff ? interval : _minBackoff;
    for (var i = 0; i < beyondBudget && delay < cap; i++) {
      delay *= 2;
    }
    final capped = delay < cap ? delay : cap;
    return capped > interval ? capped : interval;
  }

  /// The least delay between attempts once the retry budget is spent, so a
  /// zero [RedisSocketOptions.retryInterval] cannot redial in a hot loop.
  static const _minBackoff = Duration(milliseconds: 100);

  Future<void> _reconnect({required int failedAttempts}) async {
    if (_closed) return;
    // Only reached with a spent budget when retryAttempts is 0 or less:
    // otherwise onConnectionClosed spends it first.
    if (failedAttempts >= options.retryAttempts) _spendBudget();

    Future<void> onConnectionOpened(RespServerConnection connection) async {
      logger.info('Connection opened.');
      _disconnected = Completer<void>();
      _connection = connection;
      _client = RespClient(connection);
      try {
        await _authenticate(_client!);
      } on Object catch (error, stackTrace) {
        // Closing the socket runs onConnectionClosed, which counts this as a
        // failed attempt and schedules the next one.
        logger.error(
          'Authentication failed.',
          error: error,
          stackTrace: stackTrace,
        );
        _connection = null;
        _client = null;
        if (!_disconnected.isCompleted) _disconnected.complete();
        await connection.close();
        return;
      }
      _isConnected = true;
      _unavailable = null;
      if (!_connected.isCompleted) _connected.complete();
      logger.info('Connected.');
    }

    void onConnectionClosed([Object? error, StackTrace? stackTrace]) {
      if (error == null) {
        logger.info('Connection closed.');
      } else {
        logger.error(
          'Connection closed with error.',
          error: error,
          stackTrace: stackTrace,
        );
      }

      if (_closed) return;

      final wasConnected = _isConnected;
      _isConnected = false;

      // A connection that was up starts a fresh budget.
      final failed = wasConnected ? 0 : failedAttempts + 1;
      final totalAttempts = options.retryAttempts;
      final attemptInfo = failed > 0
          ? ' ($failed/$totalAttempts attempts)'
          : '';

      if (wasConnected) _reset();
      // Fail waiting callers now rather than after the next delay.
      if (failed >= totalAttempts) _spendBudget();

      final delay = _delayAfter(failed);
      logger.info('Reconnecting in ${delay.inMilliseconds}ms$attemptInfo.');
      unawaited(
        _retryDelay(delay).then((_) => _reconnect(failedAttempts: failed)),
      );
    }

    try {
      logger.info('Connecting to ${options._connectionUri}.');
      final socket = await _dial();
      if (_closed) {
        // Closed while dialing: drop the socket rather than open a connection
        // nobody can close.
        socket.destroy();
        return;
      }
      final connection = _SocketConnection(
        socket,
        // At info: once anything has been written, the same error also
        // completes `outputSink.done` and is logged there as an error.
        onReadError: (error) => logger.info('Connection read failed: $error'),
      );
      unawaited(onConnectionOpened(connection));
      unawaited(
        connection.outputSink.done
            .then((_) => onConnectionClosed())
            .catchError(onConnectionClosed),
      );
    } on Object catch (error, stackTrace) {
      // Any failure, not just an Exception, so the loop never stops.
      onConnectionClosed(error, stackTrace);
    }
  }

  /// Dials with [_connector], bounded by [RedisSocketOptions.timeout] as a
  /// whole: the connector's own timeout does not cover a TLS handshake that
  /// never finishes. A socket that arrives after the bound is destroyed.
  Future<Socket> _dial() {
    final dial = _connector(options);
    return dial.timeout(
      options.timeout,
      onTimeout: () {
        unawaited(dial.then((socket) => socket.destroy(), onError: (_) {}));
        throw TimeoutException('Connecting timed out', options.timeout);
      },
    );
  }

  /// Dials the server, over TLS if [RedisSocketOptions.tls] is set.
  static Future<Socket> _connectSocket(RedisSocketOptions options) {
    final uri = options._connectionUri;
    return options.tls
        ? SecureSocket.connect(
            uri.host,
            uri.port,
            context: options.securityContext,
            timeout: options.timeout,
          )
        : Socket.connect(uri.host, uri.port, timeout: options.timeout);
  }

  static Future<void> _delay(Duration delay) => Future<void>.delayed(delay);

  /// Sends `AUTH` with the credentials for this connection, if any.
  /// Throws if the provider throws or the server refuses them.
  Future<void> _authenticate(RespClient client) async {
    final RedisCredentials credentials;
    final provider = options.credentialsProvider;
    if (provider != null) {
      // Bounded like the socket connect, so a provider that never answers
      // (a hung token endpoint) fails this attempt rather than the client.
      credentials = await provider().timeout(options.timeout);
    } else if (options.password != null) {
      credentials = RedisCredentials(
        username: options.username,
        password: options.password!,
      );
    } else {
      return;
    }
    logger.info('Authenticating.');
    // Bounded too: a server that accepts the connection and never answers
    // fails this attempt rather than stopping the loop.
    final result = await RespCommandsTier0(client)
        .execute(['AUTH', credentials.username, credentials.password])
        .timeout(options.timeout);
    if (result.isError) throw RedisException(result.toString());
  }

  void _reset() {
    _connected = Completer<void>();
    _connection = null;
    _client = null;
    if (!_disconnected.isCompleted) _disconnected.complete();
  }
}

/// A [RespServerConnection] over an already-open [Socket] or [SecureSocket].
///
/// Used for plaintext too, in place of `resp_client`'s own socket
/// connection, because `resp_client` reads [inputStream] without an error
/// handler: a read error passed through to it is an unhandled error that
/// ends the process.
class _SocketConnection implements RespServerConnection {
  _SocketConnection(this._socket, {required this.onReadError});

  final Socket _socket;

  /// Called with a read error that arrives before [close].
  final void Function(Object error) onReadError;

  var _closing = false;

  @override
  StreamSink<List<int>> get outputSink => _socket;

  /// The socket's input, minus its errors.
  ///
  /// A read error before [close], such as a reset from the server
  /// (`Connection reset by peer`), goes to [onReadError], and the socket is
  /// destroyed and closed. The close is what completes [outputSink]'s `done`,
  /// which the reconnect loop watches, when nothing has been written yet:
  /// [Socket.destroy] alone doesn't, and the socket completes it with the
  /// error itself only once something has. Commands waiting on a reply then
  /// fail by their timeout.
  ///
  /// One after [close] has begun is expected and dropped: on a
  /// [SecureSocket], [Socket.close] closes only the write side, with a FIN
  /// and no TLS close_notify, and the read side keeps listening. OpenSSL
  /// servers, Memorystore for Valkey among them, answer that with a fatal
  /// alert.
  @override
  late final Stream<List<int>> inputStream = _socket.handleError((
    Object error,
  ) {
    if (_closing) return;
    onReadError(error);
    _socket
      ..destroy()
      ..close().ignore();
  });

  /// Flushes and closes the socket.
  ///
  /// The close runs even if the flush fails: closing the sink is what
  /// completes `outputSink.done`, and that is how the reconnect loop learns
  /// this connection is gone.
  @override
  Future<void> close() async {
    _closing = true;
    try {
      await _socket.flush();
    } finally {
      await _socket.close();
    }
  }
}

extension on RedisSocketOptions {
  /// The connection URI for the Redis server derived from the socket options.
  Uri get _connectionUri => Uri.parse('redis://$host:$port');
}

# 0.0.17

- fix: the client no longer stops reconnecting after `RedisSocketOptions.retryAttempts` failed attempts, and running out of attempts no longer raises an unhandled `SocketException` that ends the process. `connect` and commands waiting on the connection fail with that `SocketException`, and later ones fail at once, while the client keeps dialing with a delay that doubles up to the new `RedisSocketOptions.maxRetryInterval` (30 s by default). Once a connection opens, commands succeed again. A client you stop using after `connect` fails keeps dialing until you call `close`
- fix: calling `connect` more than once no longer starts a second reconnect loop

# 0.0.16

- fix: a read error on an open connection, such as a reset from the server (`Connection reset by peer`), no longer raises an unhandled `SocketException`. The client logs it, drops the connection and reconnects. Plaintext connections now use the same socket handling as TLS ones
- fix: a command that times out while waiting to connect is no longer written once the connection opens
- fix: a reconnect scheduled before `close` no longer dials after it

# 0.0.15

- fix: closing a TLS connection no longer raises an unhandled `TlsException` when the server answers the hang-up with an alert, as Memorystore for Valkey does. Errors that arrive on a connection being closed are dropped, and a failed flush no longer stops the close

# 0.0.14

- feat: connect over TLS with `RedisSocketOptions.tls` and an optional `securityContext`
- feat: `RedisSocketOptions.credentialsProvider` supplies fresh credentials on every connect and reconnect, for short-lived tokens; it is bounded by `timeout`
- fix: a refused `AUTH` now fails the connection attempt instead of leaving the client connected but unauthenticated

# 0.0.13

- refactor: extract `RedisConnection` from `RedisClient` to prepare for opt-in connection pooling

# 0.0.12

- fix: more redis query result type handling fixes

# 0.0.11

- fix: handle type errors in redis query results

# 0.0.10

- feat: add support for KEYS

# 0.0.9

- fix: expose RedisTDigest type

# 0.0.8

- feat: add limited support for tdigest data structure

# 0.0.7

- feat: add new commands:
  - [TS.CREATE](https://redis.io/commands/ts.create)
  - [TS.ADD](https://redis.io/commands/ts.add)
  - [TS.GET](https://redis.io/commands/ts.get)
  - [TS.RANGE](https://redis.io/commands/ts.range)

# 0.0.6

- feat: add new commands:
  - [MSET](https://redis.io/commands/mset)

# 0.0.5

- feat: add new commands:
  - [MGET](https://redis.io/commands/mget)
  - [INCR](https://redis.io/commands/incr)
  - [INCRBYFLOAT](https://redis.io/commands/incrbyfloat)

# 0.0.4

- feat: add `ttl` (time to live) on `set` API
  ```dart
  redis.set(key: 'hello', value: 'world', ttl: Duration(seconds: 10));
  ```

# 0.0.3

- feat: add [`JSONPath`](https://redis.io/docs/data-types/json/path) support

# 0.0.2

- feat: add new commands:
  - [UNLINK](https://redis.io/commands/unlink)
  - [JSON.MERGE](https://redis.io/commands/json.merge)
- docs: minor improvements to README

# 0.0.1

- feat: initial release 🎉

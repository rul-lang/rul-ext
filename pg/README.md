# `pg`: PostgreSQL 3.0 client for Rul

100% pure Rul (`.rul`), no `libpq`. The wire protocol and state live in a capability-free core (`pg.rul`); the socket transport (`pg_net.rul`) and optional TLS transport (`pg_tls.rul`) are separate modules so programs that do not use TLS never link `stdlib/tls.rul` or FFI.

| File | Capability | Needs |
| :--- | :--- | :--- |
| [`pg.rul`](./pg.rul) | `0x0` (`CAP_NONE`) | Rul 1.3.3 |
| [`pg_net.rul`](./pg_net.rul) | `0xc8` (`NET \| CLOCK \| DIVERGE`) | Rul 1.3.3, Linux (no FFI, no stdlib) |
| [`pg_tls.rul`](./pg_tls.rul) *(optional)* | `0x4c8` (`NET \| CLOCK \| DIVERGE \| FFI`) | Rul 1.3.3, Linux, `stdlib/tls.rul` (OpenSSL 3) |

Link **either** `pg_net.rul` (plain TCP) **or** `stdlib/tls.rul` + `pg_tls.rul` (TLS) with `pg.rul`. One `pg::init` holds one connection, up to 256 prepared statements, one outgoing buffer and one incoming buffer.

## Memory

| Region | Slot | Type | Content |
| :--- | :--- | :--- | :--- |
| `pg.tx` | exported as 0 | `u8` | login, SCRAM seed, prepared SQL table (256 KiB), outgoing messages |
| `pg.rx` | exported as 1 | `u8` | server messages; result columns, `sqlstate()` and `message()` point here |
| `pg.st` | exported as 2 | `i64` | 16384 words: connection, statement table, result cursor, epoll event |

When linking the optional `pg_tls.rul`, `stdlib/tls.rul` adds its four regions (`tls.slots`, `tls.cipher`, `tls.plain`, `tls.str`). `pg_tls.rul` allocates no regions of its own.

Because Rul modules cannot read caller-owned memory, SQL, credentials, seed bytes and text parameters are written **into** `pg.tx` at offsets returned by the API, and result bytes are read **out of** `pg.rx`.

**Credentials and plaintext buffers in memory:** the password written via `pg::set_login` remains in `pg.tx` in clear text (immediately after the user name) after `pg::connect()` and also after `pg::close()` so the connection can be reconnected without re-supplying credentials. Any module that imports `pg.tx` can read it. When linking `pg_tls.rul`, decrypted response bytes read from the server remain in `tls.plain` until overwritten by later TLS I/O.

## API

Public functions return a negative `ERR_*` code on failure instead of trapping on bad input or malformed server responses. Call `pg::init` before any other function.

### Setup & Connection

| Function | Module | Returns | Purpose |
| :--- | :--- | :--- | :--- |
| `pg::init(tx_cap, rx_cap)` | `pg.rul` | 0 | Allocates the 3 regions. `0` picks defaults: 64 KiB `tx_cap`, 1 MiB `rx_cap` (min 8 KiB; max 64 MiB tx / 256 MiB rx) |
| `pg::config(connect_ms, query_ms)` | `pg.rul` | 0 | Sets deadlines (`1..=3600000` ms; defaults 3000 and 10000 ms). Also sets PostgreSQL `statement_timeout` on connect; the client-side deadline for a silent server on queries is `query_ms + 500` ms so `statement_timeout` can reply first |
| `pg::set_addr(ipv4, port)` | `pg.rul` | 0 | Numeric IPv4 (`127.0.0.1` = `0x7F000001`) and TCP port (`1..=65535`) |
| `pg::set_login(user_len, pass_len, db_len)` | `pg.rul` | offset | Returns `pg.tx` offset to write user, password and database bytes back to back (`user_len` `1..=255`; `pass_len`, `db_len` `0..=255`) |
| `pg::set_seed(n)` | `pg.rul` | offset | Returns `pg.tx` offset to write `n` (`32..=128`) cryptographically random bytes for the SCRAM-SHA-256 client nonce |
| `pg::connect()` | `pg_net` / `pg_tls` | 0 | Connects, upgrades to TLS (when using `pg_tls`), authenticates (`SCRAM-SHA-256` or `trust`), waits for `ReadyForQuery` |
| `pg::close()` | `pg_net` / `pg_tls` | 0 | Sends `Terminate` (and TLS `close_notify` for `pg_tls`), frees handles and closes the socket |
| `pg::state()` | `pg.rul` | 0 / 1 | `1` when connected, `0` when closed |
| `pg::cause()` | `pg.rul` | `CAUSE_*` | Detail code for the last failure |
| `pg::tx_state()` | `pg.rul` | 0 / 1 / 2 | Server transaction indicator: `0` idle (`I`), `1` in transaction (`T`), `2` failed transaction (`E`) |

### Optional TLS Configuration (`pg_tls.rul` only)

| Function | Returns | Purpose |
| :--- | :--- | :--- |
| `pg_tls::set_verify(verify_peer)` | 0 | `1` (default, fail-closed) enables `SSL_VERIFY_PEER` and requires a non-empty hostname from `pg_tls::set_host`; `0` disables certificate and hostname verification |
| `pg_tls::set_host(len)` | offset | `0..=255` (`0` clears). Returns offset `0` in `tls.str` to write the DNS hostname for SNI and `SSL_set1_host` verification. Required when `verify_peer == 1` (connecting without a hostname fails closed with `ERR_CONNECT`, `cause 15`) |
| `pg_tls::set_ca_file(len)` | offset | `0..=3584` (`0` uses system default CAs). Returns offset `256` in `tls.str` to write the CA PEM file path |

### Extended Query (Prepared Statements)

| Function | Module | Returns | Purpose |
| :--- | :--- | :--- | :--- |
| `pg::stmt(id, sql_len)` | `pg.rul` | offset | Registers statement `id` (`0..=255`, SQL `1..=262144` bytes) and returns `pg.tx` offset to write the SQL text |
| `pg::begin(id)` | `pg.rul` | 0 | Starts parameter binding for statement `id` |
| `pg::p_null()` | `pg.rul` | 0 | Appends a `NULL` parameter |
| `pg::p_text(n)` | `pg.rul` | offset | Reserves a text parameter of `n` bytes; write `n` bytes into `pg.tx` at the returned offset |
| `pg::p_bool(v)` | `pg.rul` | 0 | Appends a boolean parameter (`0` -> `false`, non-zero -> `true`) |
| `pg::p_i64(v)` | `pg.rul` | 0 | Appends a signed 64-bit integer parameter |
| `pg::p_f64(v)` | `pg.rul` | 0 | Appends an IEEE-754 `f64` parameter |
| `pg::exec()` | `pg_net` / `pg_tls` | rows | Prepares `id` on first use (and after reconnect or invalidation), executes with bound parameters, returns row count (`>= 0`) |

### Simple Query & Transactions

| Function | Module | Returns | Purpose |
| :--- | :--- | :--- | :--- |
| `pg::simple(n)` | `pg.rul` | offset | Reserves a simple query of `n` bytes; write SQL into `pg.tx` at the returned offset |
| `pg::run_simple()` | `pg_net` / `pg_tls` | rows | Executes the simple query and returns row count (`>= 0`) |
| `pg::tx_begin()` | `pg_net` / `pg_tls` | 0 | Runs `BEGIN` (fails with `ERR_STATE` if already in a transaction) |
| `pg::tx_commit()` | `pg_net` / `pg_tls` | 0 | Runs `COMMIT`. Returns `ERR_ROLLBACK` (`-9`) if the server rolled back an aborted transaction |
| `pg::tx_rollback()` | `pg_net` / `pg_tls` | 0 | Runs `ROLLBACK` |

### Results & Errors

| Function | Returns | Purpose |
| :--- | :--- | :--- |
| `pg::affected()` | count | Rows affected parsed from `CommandComplete` (`INSERT`/`UPDATE`/`DELETE`/`SELECT`...) |
| `pg::sqlstate()` | offset | `pg.rx` offset of the 5-byte SQLSTATE of the last `ErrorResponse`, or `-1` |
| `pg::message()` | span | Packed `(offset << 32) \| length` in `pg.rx` of the last server error message, or `-1` |
| `pg::next_row()` | 1 / 0 | Advances to the next `DataRow` (`1`) or signals end of result (`0`) |
| `pg::col_len(c)` | length | Byte length of column `c`, or `-1` for `NULL` (or out-of-range column) |
| `pg::col_off(c)` | offset | `pg.rx` offset of column `c`, or `-1` for `NULL` |
| `pg::col_i64(c)` | value | Parses `int2`/`int4`/`int8` (or decimal text) as `i64`; resets `cause` to `0` on success, sets `cause` `13` on invalid/NULL |
| `pg::col_bool(c)` | 1 / 0 | Parses `bool` (`'t'`/`'f'`); resets `cause` to `0` on success, sets `cause` `13` on invalid/NULL |
| `pg::col_f64(c)` | value | Reads binary `float4`/`float8` (extended query) and integer text as `f64`; resets `cause` to `0` on success, sets `cause` `13` on invalid/NULL (does not parse decimal/`numeric` or `NaN`/`Infinity` text from simple queries — use `col_off`/`col_len` or cast in an extended query) |

Offsets in `pg.rx` stay valid until the next `exec`, `run_simple`, `tx_*`, or `connect`.

## Errors

| Code | Name | Meaning |
| :--- | :--- | :--- |
| -1 | `ERR_ARG` | invalid argument, length, or missing address/login |
| -2 | `ERR_STATE` | not connected, already connected, or call out of order |
| -3 | `ERR_TOO_BIG` | statement, parameters, or server response exceeds buffer capacity; when returned while receiving a response (`cause 6`), the statement may already have executed and committed (e.g. `INSERT ... RETURNING` exceeding `rx_cap`), so retrying can duplicate writes |
| -4 | `ERR_CONNECT` | TCP connect, TLS negotiation/handshake, or startup failed |
| -5 | `ERR_NOT_SENT` | **the statement was not executed** (either no byte of the request left the client, or the connection failed during prepare where partial `Parse` bytes may have been sent before `Execute`); safe to reconnect and retry |
| -6 | `ERR_UNKNOWN` | **the server may have executed the query**; connection closed |
| -7 | `ERR_AUTH` | authentication failed, unsupported auth method, or missing SCRAM seed |
| -8 | `ERR_SQL` | server returned `ErrorResponse` (see `sqlstate()` and `message()`); connection stays open |
| -9 | `ERR_ROLLBACK` | `tx_commit()` on a failed transaction received `ROLLBACK` instead of `COMMIT` |

`pg::cause()` values:

| Code | Meaning |
| :--- | :--- |
| 0 | none |
| 1 | not connected |
| 2 | call out of order or aborted transaction rolled back on commit |
| 3 | deadline expired |
| 4 | connection closed by server (EOF) |
| 5 | malformed protocol message |
| 6 | message or result too large for `rx_cap` |
| 7 | socket / OS I/O error |
| 8 | SQL `ErrorResponse` (inspect `sqlstate()` and `message()`) |
| 9 | unsupported server message (e.g. `COPY`) |
| 10 | unsupported authentication method (only `SCRAM-SHA-256` and `trust` are accepted; `md5` and cleartext `password` are refused) |
| 11 | authentication failed (bad SCRAM server verifier or unexpected `AuthenticationOk`) |
| 12 | missing SCRAM random seed (`pg::set_seed(n)` with `n >= 32` not called) |
| 13 | invalid column conversion (`col_i64`, `col_bool`, `col_f64`) |
| 14 | server refused TLS (`'N'` response to `SSLRequest`) — `pg_tls.rul` |
| 15 | TLS error (OpenSSL init, CA load, certificate/hostname verification, or encrypted I/O) — `pg_tls.rul` |

## Behaviour & Security

* **Credentials in memory (`pg.tx`):** After `pg::set_login`, the password stays in `pg.tx` in clear text (immediately after the user name) after `pg::connect()` and also after `pg::close()`, because it is kept for reconnecting. Any module that imports `pg.tx` can read it.
* **SCRAM-SHA-256 random seed (required):** Call `pg::set_seed(n)` (`32 <= n <= 128`) and fill `pg.tx[off..off+n]` with cryptographically secure random bytes (for example from `/dev/urandom`) before connecting to a SCRAM-SHA-256 server. Never derive the seed from a clock or constant in production. If no seed was provided, SCRAM authentication fails with `ERR_AUTH` (`cause 12`). PBKDF2 runs in slices of 4,096 iterations so `pg::connect()` enforces `connect_ms` even if a server requests up to 1,000,000 iterations.
* **Authentication methods:** Only `SCRAM-SHA-256` and `trust` are accepted. Legacy `md5` and cleartext `password` challenges are rejected with `ERR_AUTH` (`cause 10`). Accepting `trust` means a server can send `AuthenticationOk` and bypass SCRAM, so over plain TCP (`pg_net.rul`) the server is not authenticated; use `pg_tls.rul` with peer verification enabled when server authentication is required.
* **No silent resend:** A failed network round always closes the connection so a late reply can never be read as the answer to a later query. Reconnect explicitly with `pg::connect()`. Note that `ERR_TOO_BIG` (`-3`, `cause 6`) while reading a response can happen after a write has already committed (for example `INSERT ... RETURNING` returning more than `rx_cap`), so automatically retrying can duplicate writes. On queries, the client deadline for a silent server is `query_ms + 500` ms so PostgreSQL's `statement_timeout` has a 500 ms margin to answer first.
* **Aborted transaction commit:** In PostgreSQL, sending `COMMIT` inside a failed transaction (`tx_state() == 2`) succeeds on the wire with `CommandComplete` tag `ROLLBACK`. `pg::tx_commit()` detects that tag and returns `ERR_ROLLBACK` (`-9`) instead of reporting success.
* **Prepared statement invalidation:** If `exec()` receives SQLSTATE `26000` (`invalid_sql_statement_name`) or `0A000` (`feature_not_supported`, e.g. cached plan changed result type), the statement is marked unprepared so the next `exec()` re-prepares it automatically, without silently resending the failed execution.
* **TLS (`pg_tls.rul`):**
  * Kept strictly separate from `pg.rul` and `pg_net.rul`: plain TCP programs never link `stdlib/tls.rul` or FFI.
  * Uses the standard 8-byte PostgreSQL `SSLRequest` upgrade (works on PostgreSQL 14–18+) over OpenSSL 3 Memory BIOs (`stdlib/tls.rul`) and native Linux sockets (zero libc FFI).
  * **Fail-closed:** if the server replies `'N'` to `SSLRequest`, `pg::connect()` closes the socket and returns `ERR_CONNECT` with `cause 14` (never silently downgrades to plaintext).
  * `SSL_VERIFY_PEER` is enabled by default and fails closed (`ERR_CONNECT`, `cause 15`) if no hostname was set via `pg_tls::set_host`. Pass a DNS hostname matching the server certificate SAN/CN via `pg_tls::set_host` (and an optional CA PEM path via `pg_tls::set_ca_file`), or call `pg_tls::set_verify(0)` explicitly to disable verification.
  * Plaintext bytes copied into `tls.plain` during `tls_send` are zeroized immediately after `tls::write_plain`. Decrypted response bytes read via `tls::read_plain` remain in `tls.plain` until overwritten by later TLS I/O.
  * PostgreSQL 17/18 `sslnegotiation=direct` is **not** supported because PostgreSQL requires the TLS ALPN extension `"postgresql"` for direct TLS and Rul 1.3.3 `stdlib/tls.rul` does not expose `SSL_CTX_set_alpn_protos`. Standard `SSLRequest` works on all PostgreSQL 14–18+ servers with `ssl = on`.

## Limits & Not Included

* Numeric IPv4 only (no DNS resolution, no IPv6, no Unix domain sockets).
* No `COPY`, no pipeline batching, no connection pool, no channel binding (`SCRAM-SHA-256-PLUS`).
* Up to 256 prepared statements (`0..=255`) sharing a 256 KiB SQL table; `tx_cap` `8 KiB..=64 MiB`, `rx_cap` `8 KiB..=256 MiB`.
* All rows of a single query must fit in `rx_cap`.

## Example

Reads 32 random bytes from `/dev/urandom` for SCRAM-SHA-256, connects to PostgreSQL on `127.0.0.1:16432` (`postgres` / `pgpass` / `pgtest`), runs a prepared `SELECT $1::int8 + 2`, and returns `42` (or a negative error code).

```rul
cap NET|CLOCK|DIVERGE|FS_READ
default fg=1 pol=simd

import region pg.tx 0
import region pg.rx 1
import region pg.st 2

import func pg::init 0
import func pg::set_addr 1
import func pg::set_login 2
import func pg::set_seed 3
import func pg::stmt 4
import func pg::connect 5
import func pg::begin 6
import func pg::p_i64 7
import func pg::exec 8
import func pg::next_row 9
import func pg::col_i64 10
import func pg::close 11
export func app::main 13

proof 1 rule=loop_bound target=0 lo=0 hi=1000000 witness=0

proof auto rule=region_decl target=0 lo=0 hi=70000000 witness=u8:plain
proof auto rule=region_decl target=1 lo=0 hi=268435456 witness=u8:plain
proof auto rule=region_decl target=2 lo=0 hi=16384 witness=i64:plain
proof auto rule=func_sig target=0 lo=2 hi=i64,i64 witness=i64
proof auto rule=func_sig target=1 lo=2 hi=i64,i64 witness=i64
proof auto rule=func_sig target=2 lo=3 hi=i64,i64,i64 witness=i64
proof auto rule=func_sig target=3 lo=1 hi=i64 witness=i64
proof auto rule=func_sig target=4 lo=2 hi=i64,i64 witness=i64
proof auto rule=func_sig target=5 lo=0 hi=0 witness=i64
proof auto rule=func_sig target=6 lo=1 hi=i64 witness=i64
proof auto rule=func_sig target=7 lo=1 hi=i64 witness=i64
proof auto rule=func_sig target=8 lo=0 hi=0 witness=i64
proof auto rule=func_sig target=9 lo=0 hi=0 witness=i64
proof auto rule=func_sig target=10 lo=1 hi=i64 witness=i64
proof auto rule=func_sig target=11 lo=0 hi=0 witness=i64
proof auto rule=func_sig target=12 lo=3 hi=i64,i64,i64 witness=i64
proof auto rule=func_sig target=13 lo=0 hi=0 witness=i64

func_region_effect func=0 slots=0,1,2 pre=owned post=owned
func_region_effect func=1 slots=0,1,2 pre=owned post=owned
func_region_effect func=2 slots=0,1,2 pre=owned post=owned
func_region_effect func=3 slots=0,1,2 pre=owned post=owned
func_region_effect func=4 slots=0,1,2 pre=owned post=owned
func_region_effect func=5 slots=0,1,2 pre=owned post=owned
func_region_effect func=6 slots=0,1,2 pre=owned post=owned
func_region_effect func=7 slots=0,1,2 pre=owned post=owned
func_region_effect func=8 slots=0,1,2 pre=owned post=owned
func_region_effect func=9 slots=0,1,2 pre=owned post=owned
func_region_effect func=10 slots=0,1,2 pre=owned post=owned
func_region_effect func=11 slots=0,1,2 pre=owned post=owned
func_region_effect func=12 slots=0 pre=owned post=owned
func_region_effect func=13 slots=0,1,2 pre=owned post=owned

data seg 0 {
  URANDOM = "/dev/urandom"
  USER = "postgres"
  PASS = "pgpass"
  DB = "pgtest"
  SQL = "SELECT $1::int8 + 2"
}

Func 12
local %dst = 0
local %at = 1
local %n = 2
local %i = 3
%i = 0
Block
  Loop proof=1
    $c = CmpLt %i %n
    $nc = MaskNot $c
    BrIf $nc 1
    $s = Add %at %i
    $b = ConstDataLoad u8x1 0 $s
    $d = Add %dst %i
    RegionStore u8x1 0 $d $b
    %i = Add %i 1
    Br 0
  End
End
Return 0
End 0

Func app::main
local %off = 0
local %fd = 1
local %got = 2
local %rc = 3
local %val = 4

_ = Call pg::init(0, 0)
_ = Call pg::set_addr(2130706433, 16432)

# Fill 32-byte SCRAM seed from /dev/urandom
%off = Call pg::set_seed(32)
_ = Call 12(%off, URANDOM.off, URANDOM.len)
$z = ConstI64 0
$at = ConstI64 -100
$plen = ConstI64 URANDOM.len
CallArg %off $plen $z $z
%fd = SysOpenAt $at 0
$obad = CmpLt %fd 0
If $obad
  Return -100
End
%got = SysRead %fd 0 %off 32
_ = SysClose %fd
$rbad = CmpLt %got 32
If $rbad
  Return -101
End

%off = Call pg::set_login(USER.len, PASS.len, DB.len)
_ = Call 12(%off, USER.off, USER.len)
$p1 = Add %off USER.len
_ = Call 12($p1, PASS.off, PASS.len)
$p2 = Add $p1 PASS.len
_ = Call 12($p2, DB.off, DB.len)

%rc = Call pg::connect()
$cbad = CmpLt %rc 0
If $cbad
  Return %rc
End

%off = Call pg::stmt(1, SQL.len)
_ = Call 12(%off, SQL.off, SQL.len)
_ = Call pg::begin(1)
_ = Call pg::p_i64(40)
%rc = Call pg::exec()
$ebad = CmpLt %rc 0
If $ebad
  _ = Call pg::close()
  Return %rc
End
_ = Call pg::next_row()
%val = Call pg::col_i64(0)
_ = Call pg::close()
Return %val
End 0
```

```bash
rul link pg/pg.rul pg/pg_net.rul app.rul -o app.rl && rul build -o app app.rl
./app | od -An -td8      # prints 42
```

## Tests

```bash
docker run -d --rm --name pg-test \
  -e POSTGRES_PASSWORD=pgpass -e POSTGRES_DB=pgtest \
  -p 127.0.0.1:16432:5432 postgres:18-alpine
bash pg/tests/setup_server.sh pg-test
RUL_STDLIB=/path/to/rul/stdlib bash pg/tests/run_tests.sh
docker rm -f pg-test
```

* `tests/server_test.rul`: SCRAM-SHA-256, `trust`, rejection of `md5`/`password`, simple & extended queries, named prepared statements, data types, SQLSTATE & `message()`, transactions (including `ERR_ROLLBACK` on aborted tx commit), statement invalidation (`26000`/`0A000`), reconnect.
* `tests/big_test.rul`: large multi-megabyte results.
* `tests/fault_test.rul` + `tests/fake_server.py`: malformed protocol messages, byte-at-a-time drips, fuzz mutations, connect/query deadlines, idle close, connection resets.
* `tests/tls_test.rul`: real TLS (`SSLRequest`) against PostgreSQL with `ssl = on`, CA and hostname verification, prepared statements, 80 KiB multi-record payload, transactions, reconnect, wrong-hostname rejection (`cause 15`), untrusted-cert rejection (`cause 15`), and `'N'` refusal without downgrade (`cause 14`).

## Timings

Measured with [`tests/bench_test.rul`](./tests/bench_test.rul) (`--optimize`) vs `pgbench` (PostgreSQL 18.7 / `libpq`, `-M prepared -c 1 -j 1`), both executed inside the same `postgres:18-alpine` container over `127.0.0.1:5432` (3 runs each, 2000-query warmup, 20000 measured 1-row prepared SELECTs, and 20-iteration mean for the 10000-row scan):

| Measurement | `pg` (`--optimize`, 3 runs) | `pgbench` (`libpq`, 3 runs) |
| :--- | :--- | :--- |
| 1-row prepared `SELECT`, p50 | 28 to 33 µs | 22 to 23 µs *(param)* / 26 to 34 µs *(literal)* |
| 1-row prepared `SELECT`, p99 | 50 to 66 µs | 39 to 41 µs *(param)* / 45 to 71 µs *(literal)* |
| 10,000-row `SELECT` scan (mean) | 2.23 to 3.16 ms *(parses `id` + `v` length)* | 2.22 to 2.49 ms *(discards rows)* |

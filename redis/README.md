# `redis`: RESP2 client for Rul

100% pure Rul (`.rul`): no FFI, no shared objects, no stdlib modules. Works with any server that speaks RESP2.

| File | Capability | Needs |
| :--- | :--- | :--- |
| [`redis.rul`](./redis.rul) | `0xc8` (`NET \| CLOCK \| DIVERGE`) | Rul 1.3.3, Linux |

One `redis::init` holds one connection, one request buffer and one reply buffer. A task that wants its own connection needs its own regions.

## Memory

| Region | Slot | Type | Content |
| :--- | :--- | :--- | :--- |
| `redis.buf` | exported as 0 | `u8` | state, credentials, request, replies |
| `redis.ev` | exported as 1 | `i64` | 2 words for the epoll event (the verifier only accepts an `i64` region there) |

Rul modules cannot read memory they do not know about, so argument bytes are copied **into** `redis.buf` and reply bytes are read **out of** it. `redis::arg` returns the place to write to, so one copy is enough.

## API

All functions return a negative `ERR_*` code on failure; none of them traps on bad input or on a bad server.

| Function | Returns | Purpose |
| :--- | :--- | :--- |
| `init(tx_cap, rx_cap, max_values)` | 0 | Allocates the regions. Call once. `0` picks the default: 1 MiB, 1 MiB, 16384 |
| `config(connect_ms, reply_ms, db)` | 0 | `0` keeps a deadline (defaults 1000 and 2000 ms). `db` > 0 sends `SELECT` on connect |
| `set_addr(ipv4, port)` | 0 | IPv4 as a number: `127.0.0.1` = `0x7F000001` |
| `set_auth(user_len, pass_len)` | offset | Write the user name, then the password, at that offset. `user_len` 0 sends `AUTH <password>`; `(0, 0)` turns `AUTH` off |
| `connect()` | 0 | Drops the old connection and queued commands, connects, sends `AUTH` and `SELECT` |
| `close()` | 0 | Safe at any time |
| `state()` | 1 / 0 | Connected or not. A server that hung up is noticed at the next `exec` |
| `cause()` | `CAUSE_*` | Why the last `connect` or `exec` failed |
| `begin(nargs)` | 0 | Starts a command of `nargs` arguments, command name included |
| `arg(len)` | offset | Reserves one argument; write exactly `len` bytes (any bytes) at that offset |
| `arg_int(value)` | 0 | Appends a signed 64-bit integer as an argument |
| `reset()` | 0 | Drops queued commands |
| `exec()` | replies | Sends every queued command, then reads one reply for each |
| `received()` | count | Complete replies of the last `exec`, also after a failure |
| `reply(i)` | handle | The i-th reply, from 0 |
| `kind(h)` | type byte | `+` 43, `-` 45, `:` 58, `$` 36, `*` 42 |
| `int(h)` | value | Value of a `:` reply, 0 for other types |
| `str_off(h)` | offset | Bytes of a `+`, `-` or non-null `$` value in `redis.buf` |
| `len(h)` | length | String length or element count; `-1` for a null bulk or null array (and for a bad handle, so check `kind`) |
| `item(h, k)` | handle | Element `k` of an array; arrays may be nested |

Offsets and handles stay valid until the next `exec` or `connect`.

## Errors

| Code | Name | Meaning |
| :--- | :--- | :--- |
| -1 | `ERR_ARG` | bad argument or handle |
| -2 | `ERR_STATE` | not initialised, no address, or call out of order |
| -3 | `ERR_TOO_BIG` | the batch does not fit in `tx_cap` or `max_values` commands |
| -4 | `ERR_CONNECT` | could not connect |
| -5 | `ERR_NOT_SENT` | **no byte of the batch reached the socket**; safe to send again |
| -6 | `ERR_UNKNOWN` | **the server may have run some or all of the batch** |
| -7 | `ERR_AUTH` | `AUTH` failed |
| -8 | `ERR_SELECT` | `SELECT` failed |

`cause()`: 0 none, 1 not connected, 2 batch built wrongly, 3 deadline, 4 connection closed, 5 reply is not valid RESP2, 6 reply too big for `rx_cap` or `max_values`, 7 socket error, 8 the server refused `AUTH` or `SELECT`.

A `-ERR ...` reply to your own command is not a failure of `exec`: it is a value of kind `-`, and the connection stays open.

## Behaviour

* **Nothing is sent twice.** After `ERR_NOT_SENT` or `ERR_UNKNOWN` the package waits for you to call `connect` again. A batch that was built wrongly is dropped as `ERR_NOT_SENT` and the connection stays open.
* **Any failed `exec` closes the connection**, so a late reply can never be read as the answer to a later command.
* `reply_ms` covers the whole batch, sending and receiving. A server that trickles bytes does not extend it.
* All replies of one batch must fit in `rx_cap` together, and their values (array elements included) in `max_values`.
* If `AUTH` or `SELECT` fails, the connection is closed and no further command is written to it.
* Credentials stay in `redis.buf`; the request buffer is wiped after the handshake.

## Not included

RESP3, TLS, DNS names, IPv6, Unix sockets, Sentinel and Cluster redirects, a connection pool.

## Example

`GET greeting`; the result of the program is the length of the value (a negative number is an error code). Declare only the functions you call; each `func_region_effect` line must equal the one in `redis.rul` (`connect`, `init` and `exec` use slots `0,1`, the others slot `0`).

```rul
cap NET|CLOCK|DIVERGE
default fg=1 pol=simd

import region redis.buf 0
import region redis.ev 1

import func redis::init 0
import func redis::set_addr 1
import func redis::connect 2
import func redis::begin 3
import func redis::arg 4
import func redis::exec 5
import func redis::reply 6
import func redis::len 7

export func app::main 8

proof 1 rule=region_decl target=0 lo=0 hi=268435456 witness=u8:plain
proof 2 rule=region_decl target=1 lo=0 hi=2 witness=i64:plain
proof 3 rule=func_sig target=0 lo=3 hi=i64,i64,i64 witness=i64
proof 4 rule=func_sig target=1 lo=2 hi=i64,i64 witness=i64
proof 5 rule=func_sig target=2 lo=0 hi=0 witness=i64
proof 6 rule=func_sig target=3 lo=1 hi=i64 witness=i64
proof 7 rule=func_sig target=4 lo=1 hi=i64 witness=i64
proof 8 rule=func_sig target=5 lo=0 hi=0 witness=i64
proof 9 rule=func_sig target=6 lo=1 hi=i64 witness=i64
proof 10 rule=func_sig target=7 lo=1 hi=i64 witness=i64
proof 11 rule=func_sig target=8 lo=0 hi=0 witness=i64

func_region_effect func=0 slots=0,1 pre=owned post=owned
func_region_effect func=1 slots=0 pre=owned post=owned
func_region_effect func=2 slots=0,1 pre=owned post=owned
func_region_effect func=3 slots=0 pre=owned post=owned
func_region_effect func=4 slots=0 pre=owned post=owned
func_region_effect func=5 slots=0,1 pre=owned post=owned
func_region_effect func=6 slots=0 pre=owned post=owned
func_region_effect func=7 slots=0 pre=owned post=owned
func_region_effect func=8 slots=0,1 pre=owned post=owned

data seg 0 {
  GET = "GET"
  KEY = "greeting"
}

$fn_main = Func app::main
local %at = 0
local %i = 1
_ = Call redis::init(0, 0, 0)
_ = Call redis::set_addr(2130706433, 6379)
$c = Call redis::connect()
$down = CmpLt $c 0
If $down
  Return $c
End
_ = Call redis::begin(2)
%at = Call redis::arg(GET.len)
%i = 0
Block
Loop
$d = CmpGt %i 2
BrIf $d 1
$s = Add GET.off %i
$b = ConstDataLoad u8x1 0 $s
$t = Add %at %i
_ = RegionStore u8x1 0 $t $b
%i = Add %i 1
Br 0
End
End
%at = Call redis::arg(KEY.len)
%i = 0
Block
Loop
$d2 = CmpGt %i 7
BrIf $d2 1
$s2 = Add KEY.off %i
$b2 = ConstDataLoad u8x1 0 $s2
$t2 = Add %at %i
_ = RegionStore u8x1 0 $t2 $b2
%i = Add %i 1
Br 0
End
End
$n = Call redis::exec()
$failed = CmpLt $n 0
If $failed
  Return $n
End
$h = Call redis::reply(0)
$len = Call redis::len($h)
End $len

output $fn_main
```

```bash
rul link redis/redis.rul app.rul -o app.rl && rul build -o app app.rl
./app | od -An -td8      # the i64 result: 5 when `greeting` holds "hello"
```

## Tests

```bash
docker run -d --rm -p 127.0.0.1:16399:6379 redis:7-alpine   # a disposable server
bash redis/tests/run_tests.sh
```

`tests/server_test.rul` runs against that server. `tests/fault_test.rul` runs against `tests/fake_server.py`, which fragments, breaks, delays and cuts off replies. Both run with a plain link and with `--optimize`.

## Timings

Measured with [`tests/bench.rul`](./tests/bench.rul), `--optimize`, 100-byte value, x86_64 8-thread desktop under other load, Redis 7 in a rootless container published on loopback (port forwarding included). Three runs:

| Measurement | Result |
| :--- | :--- |
| one `GET`, p50 | 28 to 35 µs |
| one `GET`, p99 | 47 to 76 µs |
| 1000 `GET`s in one batch, `exec` only (median) | 0.99 to 1.16 ms, about 860k to 1.0M commands/s |
| the same including queueing the 1000 commands (median) | 1.24 to 1.62 ms, about 620k to 810k commands/s |

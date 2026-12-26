# `rul-ext` — Official Rul (`.rul` / `.rl`) Extension Packages

[![License: MIT OR Apache-2.0](https://img.shields.io/badge/License-MIT%20OR%20Apache--2.0-blue.svg)](./LICENSE-APACHE)
[![Rul: v1.3.1+](https://img.shields.io/badge/Rul-v1.3.1%2B%20(105%20Frozen%20Opcodes)-success.svg)](https://github.com/rul-lang/rul)

**`rul-lang/rul-ext`** hosts official, independently versioned **Tier-2 extension packages** written in **100% pure Rul (`.rul`)** with zero new opcodes and explicit hardware capability bounds (`CapabilityMask`).

## Rul 3-Tier Package Architecture

To keep the core [`rul-lang/rul`](https://github.com/rul-lang/rul) compiler, `O(N)` verifier, and embedded `rul-mcp` onboarding catalog lean and permanently stable while scaling the ecosystem without limit:

1. **Tier 1 — Core `stdlib/` (`rul-lang/rul/stdlib`):** Minimal, universally needed systems & columnar primitives (`vec`, `hashmap`, `slab`, `string`, `str_buf`, `group_by`, `io`, `http`, `http_client`, `ws_frame`, `tls`, `json_tape`, `hex`, `base64`, `sha256`, `sqlite`, `sqlite_stmt`) embedded directly in `rul` and `rul-mcp`.
2. **Tier 2 — Official Extensions (`rul-lang/rul-ext`, *this repository*):** Domain formats, application protocols, and connectors maintained alongside Rul (`csv`, `zip`, `smtp`, `time_iso`, `openapi`, `redis`, `pg`, and future packages) — each isolated in its own subdirectory with an explicit `rul.pkg.toml` capability ceiling so consumers link only the packages they actually use.
3. **Tier 3 — Community & Domain Packages (`github.com/<org>/<pkg>`):** Decentralized Git-hosted Rul libraries verified by `SHA-256` lockfiles and `CapabilityMask` link-time sandboxing.

---

## Available Packages

| Package | Entry Module | Capability Mask | Core `stdlib` Deps | Summary |
| :--- | :--- | :--- | :--- | :--- |
| **[`csv`](./csv/csv.rul)** | `csv/csv.rul` | `0x0` (`CAP_NONE`) | *(none)* | Zero-syscall, zero-FFI RFC 4180 CSV parser & writer over `Plain` regions (`LoopBound`-verified, `TaskSpawn` & `RLFX` `.so`/`.dylib`/`.dll` safe). |
| **[`zip`](./zip/zip.rul)** | `zip/zip.rul` | `0x408` (`CAP_FFI \| CAP_DIVERGE`) | *(none; cross-OS `libz`)* | PKWARE APPNOTE ZIP reader & streaming raw DEFLATE extractor (`libz.so.1` / `libz.1.dylib` / `zlib1.dll`, `worker_safe=true`) with strict ZIP-Slip, multi-layer zip-bomb ratio/size caps, and mandatory CRC-32 checks. |
| **[`smtp`](./smtp/smtp.rul)** | `smtp/smtp.rul` | `0x408` (`CAP_FFI \| CAP_DIVERGE`) | `tls`, `base64` | RFC 5321 / 4954 / 3207 / 5322 / 2047 SMTP client (`STARTTLS`, implicit TLS 1.2/1.3 via `stdlib/tls.rul`, `AUTH PLAIN`/`LOGIN`, UTF-8 RFC 2047 headers, credential buffer zeroization). |
| **[`time_iso`](./time_iso/time_iso.rul)** | `time_iso/time_iso.rul` | `0x0` (`CAP_NONE`) | *(none)* | Zero-syscall, zero-FFI bidirectional ISO-8601 UTC <-> Unix seconds/milliseconds formatter & strict parser over `Plain` regions (`0000..=9999` Gregorian, Euclidean floor division, `LoopBound`-verified, `TaskSpawn` & `RLFX` safe). |
| **[`openapi`](./openapi/openapi.rul)** | `openapi/openapi.rul` (+ CLI `openapi/rul_openapi_cli.rul`) | `0x0` (`CAP_NONE`) core, `0x138` CLI | *(none)* | Zero-syscall, zero-FFI OpenAPI 3.1.0 generator: scans `# @openapi...` annotations across many `.rul` files, validates routes/schemas cross-file, emits RFC 8259 JSON and Scalar / Swagger UI HTML5 pages (`TaskSpawn` & `RLFX` safe). Ships a static pure-Rul `rul-openapi` CLI (0 `.so`). See [`openapi/README.md`](./openapi/README.md). |
| **[`redis`](./redis/redis.rul)** | `redis/redis.rul` | `0xc8` (`CAP_NET \| CAP_CLOCK \| CAP_DIVERGE`) | *(none)* | Zero-FFI RESP2 client: binary-safe arguments, pipelining, `AUTH`/`SELECT`, connect and reply deadlines, "not sent" vs "unknown" errors, never resends. See [`redis/README.md`](./redis/README.md). |
| **[`pg`](./pg/pg.rul)** | `pg/pg.rul` (+ `pg/pg_net.rul` or optional `pg/pg_tls.rul`) | `0x0` core, `0xc8` TCP, `0x4c8` optional TLS | *(none; optional `tls`)* | Pure-Rul PostgreSQL 3.0 client (3 regions, no `libpq`): SCRAM-SHA-256, simple & extended queries, named prepared statements, transactions, SQLSTATE, deadlines, never resends, optional OpenSSL 3 TLS transport. See [`pg/README.md`](./pg/README.md). |

---

## Verification & Linking Today (`Rul v1.3.1+`)

Every package in `rul-ext` is a separately verifiable `.rul` module (Section 5b `RLMK` `link_meta` self-describing exports, signatures, and region effects):

```bash
# Verify individual extension modules in microseconds
rul check --module csv/csv.rul
rul check --module zip/zip.rul
rul check --module smtp/smtp.rul
rul check --module time_iso/time_iso.rul
rul check --module openapi/openapi.rul
rul check --shared openapi/openapi.rul
rul check --module openapi/rul_openapi_cli.rul
rul check --module redis/redis.rul
rul check --module pg/pg.rul
rul check --module pg/pg_net.rul
rul check --module pg/pg_tls.rul

# Link an extension module into your application with zero silent capability escalation
rul link csv/csv.rul src/main.rul -o build/app.rl
rul link time_iso/time_iso.rul src/main.rul -o build/timestamps.rl
rul link openapi/openapi.rul src/main.rul -o build/api.rl
rul link /path/to/rul/stdlib/tls.rul /path/to/rul/stdlib/base64.rul smtp/smtp.rul src/main.rul -o build/mailer.rl

# Run pure-Rul Tier 0 == Native AOT differential test suites
rul link time_iso/time_iso.rul time_iso/tests/time_iso_test.rul -o /tmp/time_iso_test.rl
rul run /tmp/time_iso_test.rl
rul link openapi/openapi.rul openapi/tests/openapi_test.rul -o /tmp/openapi_test.rl
rul run /tmp/openapi_test.rl
bash redis/tests/run_tests.sh   # needs a disposable Redis on 127.0.0.1:16399
bash pg/tests/run_tests.sh      # needs a disposable PostgreSQL on 127.0.0.1:16432 (prepared with pg/tests/setup_server.sh)

# Build the static pure-Rul OpenAPI generator CLI (no shared objects) and run its end-to-end tests
rul link --optimize openapi/openapi.rul openapi/rul_openapi_cli.rul -o build/rul-openapi.rl
rul build --optimize -o build/rul-openapi build/rul-openapi.rl
bash openapi/tests/run_cli_tests.sh

# Generate an OpenAPI 3.1.0 document and a Scalar docs page from annotated sources
build/rul-openapi --title "My API" --version 1.0.0 --server https://api.example.com \
  --out openapi.json --docs-out docs.html src/*.rul
```

*(Decentralized `rul add github.com/rul-lang/rul-ext/<pkg>@<tag>` manifest & `rul-mcp` auto-discovery support is tracked via the `v1.4` Package Management RFC on [`rul-lang/rul` Discussions](https://github.com/rul-lang/rul/discussions/103)).*

## License

Dual-licensed under either the **[MIT License](./LICENSE-MIT)** or the **[Apache License, Version 2.0](./LICENSE-APACHE)** at your option.

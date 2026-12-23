# `openapi` — OpenAPI 3.1.0 generator and API docs for Rul

100% pure Rul (`.rul`), no Rust, no shared objects. The package has two parts:

| Part | File | Capability | Purpose |
| :--- | :--- | :--- | :--- |
| Core library | [`openapi.rul`](./openapi.rul) | `0x0` (`CAP_NONE`) | Scans `# @openapi...` annotations in Rul sources, validates routes and schemas across files, emits an RFC 8259 OpenAPI 3.1.0 JSON document, and renders a Scalar or Swagger UI HTML5 page. Zero syscalls, zero FFI, `TaskSpawn` and `RLFX` shared-library safe. |
| CLI | [`rul_openapi_cli.rul`](./rul_openapi_cli.rul) | `0x138` (`DIVERGE \| FS_READ \| FS_WRITE \| STDIO`) | Static `rul-openapi` binary: reads `.rul` files, calls the core, writes the JSON and optional docs page. No FFI, so the ELF has 0 shared objects. |

Because the generator only reads comments, annotating a Rul HTTP service never changes how it compiles or runs.

## Annotation grammar

Annotations live in `#` comment lines. Plain `#` comments are ignored and keep the current operation open. Directive names are matched case-sensitively; HTTP methods are case-insensitive.

### Document level

```text
# @openapi.info title="Billing API" version="1.2.0" description="Customer billing"
# @openapi.server url="https://api.example.com"
# @openapi.securityScheme name="ApiKeyAuth" type="apiKey" in="header" header="X-API-Key"
# @openapi.securityScheme name="BearerAuth" type="http" scheme="bearer" bearerFormat="JWT"
```

* Attribute values are always `key="value"`; use `\"` and `\\` inside a value. UTF-8 passes through unchanged.
* `@openapi.info` defaults to title `API` and version `0.1.0` when absent. `@openapi.server` may repeat.
* `type` is `apiKey` (needs `in` = `header`, `query` or `cookie`, plus `header` as the key name) or `http` (needs `scheme`, optional `bearerFormat`).

### Schemas

Single line or multi-line. Fields are separated by commas or line ends:

```text
# @openapi.schema Money { amount: decimal, currency: string }
# @openapi.schema Customer {
#   id: uuid
#   name: string "Display name"
#   age: integer?
#   address: Address?
#   lines: array<LineItem>
# }
```

| Type | JSON Schema |
| :--- | :--- |
| `string`, `integer`, `number`, `boolean`, `object` | the same `type` |
| `uuid`, `date`, `date-time`, `decimal` | `{"type":"string","format":"..."}` |
| `array<T>` | `{"type":"array","items":<T>}` |
| `Name` | `{"$ref":"#/components/schemas/Name"}` (resolved across all files at the end) |

A trailing `?` makes the field optional; every other field is listed under `required`. A quoted string after the type is the field description.

`array<array<T>>` (nested arrays) is **not supported**: it is rejected with `INVALID_TYPE` (`-5`). Declare a named schema for the inner array and use `array<Name>` instead.

### Operations

```text
# @openapi GET /api/v1/customers/:id
# @summary Fetch one customer
# @description Returns a single customer.
# @operationId getCustomer
# @tag customers
# @param path id uuid
# @param query verbose boolean? "Include details"
# @request Customer
# @response 200 Customer "The customer"
# @response 404 none "Not found"
# @security ApiKeyAuth
# @deprecated
```

* Methods: `get post put patch delete head options`.
* Both `:id` and `{id}` path styles are accepted and normalised to `{id}`; `/x/:id` and `/x/{id}` are the same route, so declaring both is a `DUP_ROUTE` error. The same path may be declared by several files, one method each.
* `@param <path|query|header> <name> <type>[?] ["description"]`. Path parameters found in the route are created automatically; `@param path` enriches them.
* `@request <Schema | array<Schema>>`, `@response <status> <Schema | array<Schema> | none> ["description"]`.
* `@security <SchemeName>` (repeatable) or `@security none` (emits `security: []`).
* Every sub-tag applies to the closest preceding `@openapi` line.

## CLI

```bash
# Build the static binary
rul link --optimize openapi/openapi.rul openapi/rul_openapi_cli.rul -o build/rul-openapi.rl
rul build --optimize -o build/rul-openapi build/rul-openapi.rl
ldd build/rul-openapi          # not a dynamic executable

# Generate
build/rul-openapi --title "My API" --version 1.0.0 --server https://api.example.com \
  --out openapi.json --docs-out docs.html src/*.rul
```

| Flag | Meaning |
| :--- | :--- |
| `--title <text>` | Overrides `info.title`; also the docs page title (default `API Documentation`). |
| `--version <text>` | Overrides `info.version`. |
| `--server <url>` | Adds a server; repeatable (up to 32). |
| `--out <file>` | JSON destination (default: stdout). |
| `--docs-out <file>` | Also writes a self-contained HTML docs page. |
| `--docs-mode scalar\|swagger` | Page flavour (default `scalar`). |
| `--spec-url <url>` | URL the page loads the spec from (default `/openapi.json`). See [Spec URL rules](#spec-url-rules). |
| `-h`, `--help` | Usage on stdout, exit 0. |
| `--` | Ends option parsing: every later argument is an input file, even if it starts with `-`. |

Arguments after the flags are one or more `.rul` files (each up to 1 MiB). Exit codes: `0` success, `1` input, scan or I/O failure (stderr: `rul-openapi: <file>:<line>: <NAME> (<code>)`), `2` usage error (unknown flag, missing value, invalid mode, no input files, line breaks in `--title`/`--version`/`--server`, an output path equal to an input file or to the other output).

### Spec URL rules

The spec URL is embedded in the docs page, so the core validates it (`set_docs_mode` / `render_docs_html`):

| Accepted | Rejected (`UNSAFE_URL`, `-11`) |
| :--- | :--- |
| `/…` (root-relative), `./…`, `../…`, `https://…` (and `http://…`) | `\…`, `javascript:…`, `data:…`, `vbscript:…` (any letter case), `//host…` (protocol-relative), empty or space-led values |

### Files, `--` and output paths

* Inputs must be regular files up to 1 MiB. Directories, FIFOs, devices and sockets are skipped with an error (`input is not a regular file`, exit `1`); the CLI opens inputs non-blocking, so a FIFO can never hang it.
* `--out` and `--docs-out` must not name an input file, and must not name each other: the CLI exits `2` before writing anything. The check compares path text (one leading `./` is ignored); it does not resolve symlinks or hard links.
* Use `--` before file names that start with `-`: `rul-openapi --out api.json -- -odd-name.rul`.


## Linking the core into a pure-Rul HTTP server

The core is a library over four `Plain` regions: `openapi.src` (slot 0, input), `openapi.out` (slot 1, JSON or HTML), `openapi.pool` (slot 2, string arena) and `openapi.meta` (slot 3, state). Build the document once at start-up, then serve `openapi.out`:

```text
openapi::init()
openapi::begin_spec()
# copy each annotated source into openapi.src, then:
openapi::scan_source(src_off, src_len)      # 0 or <0, see last_error_line()
openapi::finish_json()                      # JSON length in openapi.out, or <0
# serve GET /openapi.json from openapi.out[0..len)

# write the spec URL and title into openapi.src, then:
openapi::set_docs_mode(0)                   # 0 = Scalar, 1 = Swagger UI; -10 otherwise
openapi::render_docs_html(spec_url_off, spec_url_len, title_off, title_len)
# serve GET /docs from openapi.out[0..html_len)
```

| Function | Result |
| :--- | :--- |
| `init`, `begin_spec` | `0` |
| `scan_source(src_off, src_len)` | `0` or an error code |
| `finish_json()` | JSON length or an error code |
| `set_docs_mode(mode)` | `0` or `-10` |
| `render_docs_html(spec_url_off, spec_url_len, title_off, title_len)` | HTML length or an error code (`-11` for an unsafe URL) |
| `out_len`, `last_error`, `last_error_line`, `op_count`, `schema_count` | state accessors |

Link with `rul link openapi/openapi.rul src/main.rul -o build/app.rl` (library first, entry last). `render_docs_html` overwrites `openapi.out`, so copy or send the JSON before rendering HTML.

## Error codes

| Code | Name | Meaning |
| ---: | :--- | :--- |
| 0 | `OK` | |
| -1 | `INVALID_RANGE` | Source range outside `openapi.src` |
| -2 | `SYNTAX` | Malformed annotation |
| -3 | `INVALID_METHOD` | Unknown HTTP method |
| -4 | `INVALID_PATH` | Route must start with `/` and use valid parameters |
| -5 | `INVALID_TYPE` | Unknown field or parameter type |
| -6 | `DUP_ROUTE` | Same method and normalised path declared twice |
| -7 | `DUP_SCHEMA` | Schema or field declared twice |
| -8 | `UNKNOWN_REF` | `$ref` to a schema that does not exist |
| -9 | `LIMIT_EXCEEDED` | A table or buffer limit was hit |
| -10 | `INVALID_MODE` | Docs mode is not 0 or 1 |
| -11 | `UNSAFE_URL` | Spec URL is not `http(s)://` or a root-relative path |
| -12 | `INVALID_STATUS` | Response status is not a valid HTTP status |
| -13 | `INVALID_SEC_SCHEME` | Bad or duplicate `@openapi.securityScheme` |

## Verification

```bash
rul check --module openapi/openapi.rul
rul check --shared openapi/openapi.rul
rul check --module openapi/rul_openapi_cli.rul
rul check --module openapi/tests/openapi_test.rul

# Tier 0 == AOT differential test suite
rul link openapi/openapi.rul openapi/tests/openapi_test.rul -o /tmp/openapi_test.rl
rul run /tmp/openapi_test.rl

# Static CLI build + end-to-end tests (needs python3)
bash openapi/tests/run_cli_tests.sh
```

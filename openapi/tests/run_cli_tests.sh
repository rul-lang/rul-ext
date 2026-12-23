#!/usr/bin/env bash
# End-to-end test for the static pure-Rul `rul-openapi` CLI (openapi/rul_openapi_cli.rul
# linked against the openapi core package, openapi/openapi.rul).
#
# Builds the CLI, generates OpenAPI 3.1.0 documents from realistic multi-file Rul sources,
# validates the JSON with python3, checks the Scalar / Swagger UI pages and exercises the
# error paths (exit codes + stderr).
#
# Usage:  bash openapi/tests/run_cli_tests.sh
# Needs:  rul (1.3.1+), python3, ldd.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

PASS=0
step() { printf '\n== %s\n' "$*"; }
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$*"; }
die() { printf '  FAIL: %s\n' "$*" >&2; exit 1; }

cd "$REPO_ROOT"

# --------------------------------------------------------------------------------------
step "1. rul check"
rul check --module openapi/openapi.rul >/dev/null || die "rul check --module openapi/openapi.rul"
ok "openapi/openapi.rul (module)"
rul check --shared openapi/openapi.rul >/dev/null || die "rul check --shared openapi/openapi.rul"
ok "openapi/openapi.rul (shared-library safe)"
rul check --module openapi/rul_openapi_cli.rul >/dev/null || die "rul check --module openapi/rul_openapi_cli.rul"
ok "openapi/rul_openapi_cli.rul (module)"

# --------------------------------------------------------------------------------------
step "2. link + static build"
rul link --optimize openapi/openapi.rul openapi/rul_openapi_cli.rul -o "$WORK/rul-openapi.rl" >/dev/null \
  || die "rul link"
rul build --optimize -o "$WORK/rul-openapi" "$WORK/rul-openapi.rl" >/dev/null || die "rul build"
BIN="$WORK/rul-openapi"
[ -x "$BIN" ] || die "binary not produced"
LDD_OUT="$(ldd "$BIN" 2>&1 || true)"
case "$LDD_OUT" in
  *"not a dynamic executable"* | *"statically linked"*) ok "binary is static (0 shared objects)" ;;
  *) die "binary is not static: $LDD_OUT" ;;
esac

# --------------------------------------------------------------------------------------
step "3. fixtures"
SRC="$WORK/src"
mkdir -p "$SRC"

cat >"$SRC/customers.rul" <<'EOF'
# Customer service endpoints.
#
# @openapi.info title="Fixture API" version="0.0.1" description="Fixture service used by the CLI test"
# @openapi.server url="https://api.example.com"
# @openapi.securityScheme name="ApiKeyAuth" type="apiKey" in="header" header="X-API-Key"
# @openapi.securityScheme name="BearerAuth" type="http" scheme="bearer" bearerFormat="JWT"
#
# @openapi.schema Address { street: string, city: string, zip: string? }
# @openapi.schema Customer {
#   id: uuid
#   name: string "Display name, UTF-8: Nguyễn Văn Á"
#   email: string "Quote \"escaped\" here"
#   age: integer?
#   balance: decimal
#   active: boolean
#   birthday: date?
#   created_at: date-time
#   address: Address?
#   tags: array<string>?
#   meta: object?
# }
# @openapi.schema CustomerList { items: array<Customer>, total: integer }

# @openapi GET /api/v1/customers
# @summary List customers
# @tag customers
# @param query limit integer? "Page size"
# @param query q string?
# @response 200 CustomerList "A page of customers"
Func 0
End 0

# @openapi POST /api/v1/customers
# @summary Create a customer
# @operationId createCustomer
# @tag customers
# @request Customer
# @response 201 Customer "Created"
# @security ApiKeyAuth
Func 1
End 0

# @openapi GET /api/v1/customers/:id
# @summary Fetch one customer
# @tag customers
# @param path id uuid
# @response 200 Customer
# @security BearerAuth
Func 2
End 0

# @openapi DELETE /api/v1/customers/{id}
# @summary Delete a customer
# @tag customers
# @param path id uuid
# @response 204 none "Deleted"
# @security ApiKeyAuth
Func 3
End 0
EOF

cat >"$SRC/invoices.rul" <<'EOF'
# Invoice endpoints plus a PATCH that extends a customer route declared in another file.
# @openapi.schema LineItem { sku: string, qty: integer, price: decimal }
# @openapi.schema Invoice {
#   id: uuid
#   customer_id: uuid
#   lines: array<LineItem>
#   total: decimal
#   due: date
#   paid: boolean?
# }

# @openapi GET /api/v1/invoices
# @summary List invoices
# @tag invoices
# @response 200 array<Invoice>
Func 0
End 0

# @openapi POST /api/v1/invoices
# @summary Create an invoice
# @tag invoices
# @request Invoice
# @response 201 Invoice
# @deprecated
Func 1
End 0

# @openapi PATCH /api/v1/customers/{id}
# @summary Update a customer
# @tag customers
# @param path id uuid
# @request Customer
# @response 200 Customer
# @security ApiKeyAuth
Func 2
End 0
EOF

cat >"$SRC/health.rul" <<'EOF'
# Unauthenticated probe endpoints.
# @openapi GET /healthz
# @summary Liveness probe
# @tag ops
# @security none
# @response 204 none
Func 0
End 0
EOF
ok "3 fixture files written"

# --------------------------------------------------------------------------------------
step "4. generate"
FILES=("$SRC/customers.rul" "$SRC/invoices.rul" "$SRC/health.rul")

"$BIN" "${FILES[@]}" >"$WORK/stdout.json" || die "stdout mode failed"
[ -s "$WORK/stdout.json" ] || die "stdout mode produced no output"
ok "stdout mode"

"$BIN" --title "CLI Title" --version "9.9.9" --server "https://one.example.com" --server "https://two.example.com" \
  --out "$WORK/openapi.json" --docs-out "$WORK/docs-scalar.html" "${FILES[@]}" >"$WORK/out-mode.log" \
  || die "--out/--docs-out failed"
ok "--title --version --server --out --docs-out (scalar default)"

"$BIN" --out "$WORK/openapi-plain.json" "${FILES[@]}" || die "--out failed"
ok "--out (no overrides)"

"$BIN" --out "$WORK/openapi-swagger.json" --docs-out "$WORK/docs-swagger.html" --docs-mode swagger \
  --spec-url "/specs/v1&x=\"1\".json" --title "Fix <b>ture</b> & Co" "${FILES[@]}" \
  || die "--docs-mode swagger failed"
ok "--docs-mode swagger with hostile title and spec URL"

"$BIN" --docs-out "$WORK/docs-scalar-explicit.html" --docs-mode scalar --out /dev/null "${FILES[@]}" \
  || die "--docs-mode scalar failed"
ok "--docs-mode scalar"

# --------------------------------------------------------------------------------------
step "5. validate JSON (python3)"
cat >"$WORK/validate.py" <<'PYEOF'
import json
import sys


def no_dupes(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError("duplicate JSON key: %r" % key)
        seen[key] = value
    return seen


def load(path):
    with open(path, "rb") as handle:
        raw = handle.read()
    return json.loads(raw.decode("utf-8"), object_pairs_hook=no_dupes)


def check(cond, message):
    if not cond:
        print("FAIL: " + message, file=sys.stderr)
        sys.exit(1)


mode, path = sys.argv[1], sys.argv[2]
doc = load(path)
check(doc.get("openapi") == "3.1.0", "openapi version is 3.1.0")
paths = doc.get("paths", {})
schemas = doc.get("components", {}).get("schemas", {})

if mode == "stdout":
    check(doc["info"]["title"] == "Fixture API", "info.title from annotations")
    check(doc["info"]["version"] == "0.0.1", "info.version from annotations")
    check(doc["servers"] == [{"url": "https://api.example.com"}], "annotation server")

if mode == "override":
    check(doc["info"]["title"] == "CLI Title", "--title overrides annotation")
    check(doc["info"]["version"] == "9.9.9", "--version overrides annotation")
    urls = [s["url"] for s in doc["servers"]]
    check("https://one.example.com" in urls and "https://two.example.com" in urls, "--server entries present")

if mode in ("stdout", "override", "routes"):
    check("/api/v1/customers" in paths, "collection route present")
    check("/api/v1/customers/{id}" in paths, "{id} route present")
    check(not any(":id" in key for key in paths), "no ':id' key survives normalisation")
    item = paths["/api/v1/customers/{id}"]
    for method in ("get", "delete", "patch"):
        check(method in item, "customers/{id} has " + method)
    check("post" in paths["/api/v1/customers"] and "get" in paths["/api/v1/customers"], "customers GET+POST")
    check(paths["/api/v1/invoices"]["post"].get("deprecated") is True, "@deprecated flag")
    check("204" in item["delete"]["responses"], "@response 204 none")
    check(paths["/healthz"]["get"].get("security") == [], "@security none -> security: []")
    check(item["delete"].get("security") == [{"ApiKeyAuth": []}], "@security ApiKeyAuth")
    check(item["get"].get("security") == [{"BearerAuth": []}], "@security BearerAuth")

    customer = schemas["Customer"]
    props = customer["properties"]
    required = set(customer.get("required", []))
    check({"id", "name", "email", "balance", "active", "created_at"} <= required, "required fields")
    check(not ({"age", "birthday", "address", "tags", "meta"} & required), "optional '?' fields not required")
    check(props["id"] == {"type": "string", "format": "uuid"}, "uuid format")
    check(props["name"]["type"] == "string", "string type")
    check(props["age"]["type"] == "integer", "integer type")
    check(props["balance"] == {"type": "string", "format": "decimal"}, "decimal format")
    check(props["birthday"] == {"type": "string", "format": "date"}, "date format")
    check(props["created_at"] == {"type": "string", "format": "date-time"}, "date-time format")
    check(props["active"]["type"] == "boolean", "boolean type")
    check(props["meta"]["type"] == "object", "object type")
    check(props["address"] == {"$ref": "#/components/schemas/Address"}, "named $ref")
    check(props["tags"]["type"] == "array" and props["tags"]["items"]["type"] == "string", "array<string>")
    lines = schemas["Invoice"]["properties"]["lines"]
    check(lines["type"] == "array" and lines["items"] == {"$ref": "#/components/schemas/LineItem"}, "array<LineItem>")
    check("zip" in schemas["Address"]["properties"] and "zip" not in schemas["Address"].get("required", []),
          "single-line schema with optional field")

    sec = doc["components"]["securitySchemes"]
    check(sec["ApiKeyAuth"]["type"] == "apiKey" and sec["ApiKeyAuth"]["in"] == "header"
          and sec["ApiKeyAuth"]["name"] == "X-API-Key", "apiKey security scheme")
    check(sec["BearerAuth"]["type"] == "http" and sec["BearerAuth"]["scheme"] == "bearer"
          and sec["BearerAuth"]["bearerFormat"] == "JWT", "http bearer security scheme")

    blob = json.dumps(doc, ensure_ascii=False)
    check("Nguyễn Văn Á" in blob, "UTF-8 description preserved")
    check(props["email"].get("description") == 'Quote "escaped" here', "escaped quotes decoded")

print("ok")
PYEOF
python3 "$WORK/validate.py" stdout "$WORK/stdout.json" >/dev/null || die "stdout JSON validation"
ok "stdout JSON: valid, no duplicate keys, annotation info/server/schemas/security"
python3 "$WORK/validate.py" override "$WORK/openapi.json" >/dev/null || die "override JSON validation"
ok "--out JSON: CLI overrides + routes + schemas"
python3 "$WORK/validate.py" stdout "$WORK/openapi-plain.json" >/dev/null || die "plain --out JSON validation"
ok "--out JSON without overrides keeps annotation info/server"
python3 "$WORK/validate.py" routes "$WORK/openapi-swagger.json" >/dev/null || die "swagger-run JSON validation"
ok "JSON written alongside the swagger page is valid"
cmp -s "$WORK/stdout.json" "$WORK/openapi-plain.json" || die "stdout and --out JSON differ"
ok "stdout and --out output are byte-identical"

# --------------------------------------------------------------------------------------
step "6. docs HTML"
grep -q 'id="api-reference"' "$WORK/docs-scalar.html" || die "scalar marker missing"
grep -q 'data-url="/openapi.json"' "$WORK/docs-scalar.html" || die "scalar default spec url missing"
grep -q '@scalar/api-reference' "$WORK/docs-scalar.html" || die "scalar bundle missing"
ok "scalar page (default mode, default spec url)"
grep -q 'id="api-reference"' "$WORK/docs-scalar-explicit.html" || die "explicit scalar marker missing"
ok "scalar page (--docs-mode scalar)"
grep -q 'SwaggerUIBundle' "$WORK/docs-swagger.html" || die "swagger marker missing"
grep -q 'id="swagger-ui"' "$WORK/docs-swagger.html" || die "swagger container missing"
ok "swagger page"
if grep -q '<b>ture</b>' "$WORK/docs-swagger.html"; then die "title was not HTML-escaped"; fi
grep -q '&lt;b&gt;' "$WORK/docs-swagger.html" || die "escaped title missing"
ok "title is HTML-escaped"
if grep -qF 'x="1"' "$WORK/docs-swagger.html"; then die "spec url quotes not escaped"; fi
ok "spec URL is escaped inside the script string"

# --------------------------------------------------------------------------------------
step "7. unsafe spec URL"
if "$BIN" --docs-out "$WORK/unsafe.html" --spec-url "javascript:alert(1)" "${FILES[@]}" >/dev/null 2>"$WORK/err.txt"; then
  die "javascript: spec URL accepted"
fi
[ -s "$WORK/err.txt" ] || die "no stderr for unsafe spec URL"
ok "javascript: spec URL rejected with a message"
for u in "/spec.json" "./spec.json" "../spec.json" "https://api.example.com/openapi.json"; do
  "$BIN" --docs-out "$WORK/url-ok.html" --spec-url "$u" "${FILES[@]}" >/dev/null 2>"$WORK/err.txt" \
    || die "spec URL '$u' should be accepted"
  grep -qF "$u" "$WORK/url-ok.html" || die "spec URL '$u' missing from the page"
  ok "spec URL accepted: $u"
done
for u in '\evil' "javascript:alert(1)" "JavaScript:alert(1)" "data:text/html,x" "vbscript:x" "//evil.example/x.json"; do
  rc=0
  "$BIN" --docs-out "$WORK/url-bad.html" --spec-url "$u" "${FILES[@]}" >/dev/null 2>"$WORK/err.txt" || rc=$?
  [ "$rc" -eq 1 ] || die "spec URL '$u' should exit 1, got $rc"
  grep -q 'UNSAFE_URL' "$WORK/err.txt" || die "spec URL '$u': expected UNSAFE_URL on stderr"
  ok "spec URL rejected: $u"
done

# --------------------------------------------------------------------------------------
step "8. error paths"
expect_fail() {
  local label="$1" want="$2"
  shift 2
  local rc=0
  "$@" >/dev/null 2>"$WORK/err.txt" || rc=$?
  [ "$rc" -ne 0 ] || die "$label: expected non-zero exit"
  [ "$rc" -eq "$want" ] || die "$label: expected exit $want, got $rc"
  [ -s "$WORK/err.txt" ] || die "$label: expected stderr output"
  ok "$label (exit $rc)"
}

printf '# @openapi GET /api/v1/x {{\n' >"$WORK/syntax.rul"
printf '# @openapi.schema Broken { id uuid }\n' >"$WORK/syntax2.rul"
printf '# @openapi GET /x/:id\n# @response 200 none\n# @openapi GET /x/{id}\n# @response 200 none\n' >"$WORK/dup.rul"
printf '# @openapi GET /ref\n# @response 200 Missing\n' >"$WORK/unknown.rul"

expect_fail "syntax error" 1 "$BIN" "$WORK/syntax2.rul"
grep -q 'syntax2.rul' "$WORK/err.txt" || die "syntax error should name the file"
expect_fail "duplicate route (:id vs {id})" 1 "$BIN" "$WORK/dup.rul"
expect_fail "unknown \$ref" 1 "$BIN" "$WORK/unknown.rul"
expect_fail "missing input file" 1 "$BIN" "$WORK/does-not-exist.rul"
expect_fail "directory as input" 1 "$BIN" "$WORK"
expect_fail "unknown flag" 2 "$BIN" --nope "${FILES[0]}"
expect_fail "no arguments" 2 "$BIN"
expect_fail "flag without a value" 2 "$BIN" "${FILES[0]}" --title
expect_fail "invalid --docs-mode" 2 "$BIN" --docs-mode html --docs-out "$WORK/x.html" "${FILES[0]}"

# N5: nested arrays are unsupported (INVALID_TYPE, -5) and reported with file:line.
printf '# @openapi.schema Grid { cells: array<array<string>> }\n' >"$WORK/nested.rul"
expect_fail "array<array<T>> is unsupported" 1 "$BIN" "$WORK/nested.rul"
grep -q 'nested.rul:1: INVALID_TYPE (-5)' "$WORK/err.txt" || die "nested array: expected 'nested.rul:1: INVALID_TYPE (-5)'"
ok "array<array<T>> reports INVALID_TYPE (-5) with file:line"

# --------------------------------------------------------------------------------------
step "9. options and special files (--, output clashes, FIFO)"
# `--` ends option parsing: later arguments are files even if they look like flags.
printf '# @openapi GET /dd\n# @response 200 none\n' >"$WORK/-dash.rul"
( cd "$WORK" && "$BIN" --out "$WORK/dd.json" -- -dash.rul >/dev/null 2>"$WORK/err.txt" ) || die "-- : file named -dash.rul should be read"
grep -q '"/dd"' "$WORK/dd.json" || die "-- : output missing the route from -dash.rul"
ok "-- ends option parsing (input named -dash.rul)"
( cd "$WORK" && "$BIN" -- --nope.rul >/dev/null 2>"$WORK/err.txt" ) && die "-- : missing file --nope.rul should fail"
grep -q 'cannot open' "$WORK/err.txt" || die "-- : '--nope.rul' should be treated as a file name"
ok "-- : a flag-looking argument after -- is a file, not an unknown flag"
rc=0; ( cd "$WORK" && "$BIN" --out dd2.json -- ) >/dev/null 2>"$WORK/err.txt" || rc=$?
[ "$rc" -eq 2 ] || die "-- with no files should exit 2, got $rc"
ok "-- with no input files exits 2"

# Output paths must not clobber an input file (text comparison, one leading ./ ignored).
cp "${FILES[0]}" "$WORK/victim.rul"
cp "$WORK/victim.rul" "$WORK/victim.orig"
expect_fail "--out equal to an input file" 2 "$BIN" --out "$WORK/victim.rul" "$WORK/victim.rul"
grep -q 'also an input file' "$WORK/err.txt" || die "--out clash: wrong message"
cmp -s "$WORK/victim.rul" "$WORK/victim.orig" || die "--out clash: input file was modified"
cd "$WORK"
expect_fail "--out ./x equal to input x" 2 "$BIN" --out ./victim.rul victim.rul
cd "$REPO_ROOT"
cmp -s "$WORK/victim.rul" "$WORK/victim.orig" || die "--out ./ clash: input file was modified"
expect_fail "--docs-out equal to an input file" 2 "$BIN" --docs-out "$WORK/victim.rul" "$WORK/victim.rul"
cmp -s "$WORK/victim.rul" "$WORK/victim.orig" || die "--docs-out clash: input file was modified"
expect_fail "--out equal to --docs-out" 2 "$BIN" --out "$WORK/same.out" --docs-out "$WORK/same.out" "${FILES[0]}"
grep -q 'different files' "$WORK/err.txt" || die "--out/--docs-out clash: wrong message"
[ ! -e "$WORK/same.out" ] || die "--out/--docs-out clash: file was created"

# Non-regular inputs (FIFO, device) are skipped with an error and must never hang.
mkfifo "$WORK/pipe.rul"
rc=0; timeout 10 "$BIN" "$WORK/pipe.rul" >/dev/null 2>"$WORK/err.txt" || rc=$?
[ "$rc" -ne 124 ] || die "FIFO input hung the CLI"
[ "$rc" -eq 1 ] || die "FIFO input: expected exit 1, got $rc"
grep -q 'not a regular file' "$WORK/err.txt" || die "FIFO input: expected 'not a regular file' on stderr"
ok "FIFO input rejected with exit 1 (no hang)"
rc=0; timeout 10 "$BIN" /dev/null >/dev/null 2>"$WORK/err.txt" || rc=$?
[ "$rc" -eq 1 ] || die "/dev/null input: expected exit 1, got $rc"
ok "device input rejected with exit 1"

# --------------------------------------------------------------------------------------
step "10. token length boundary (4096 / 4097 bytes, over-long line)"
# Long route paths and schema names are valid input: they must be accepted (exit 0)
# and appear in the generated spec - never a crash (70) or a hang (124).
for n in 4096 4097; do
  tok="$(python3 -c "print('a' * $n)")"
  printf '# @openapi GET /%s\n# @response 200 none\n' "$tok" >"$WORK/longpath$n.rul"
  printf '# @openapi.schema %s { id: string }\n' "$tok" >"$WORK/longschema$n.rul"
  for kind in longpath longschema; do
    rc=0; timeout 20 "$BIN" --out "$WORK/$kind$n.json" "$WORK/$kind$n.rul" >/dev/null 2>"$WORK/err.txt" || rc=$?
    [ "$rc" -ne 70 ] || die "$kind$n: CLI crashed with exit 70"
    [ "$rc" -ne 124 ] || die "$kind$n: CLI hung"
    [ "$rc" -eq 0 ] || die "$kind$n: expected exit 0, got $rc"
    grep -q "$tok" "$WORK/$kind$n.json" || die "$kind$n: token missing from generated spec"
    ok "$kind $n bytes: accepted (exit 0)"
  done
done
# A single annotation line beyond the core line cap must be a normal input error
# (exit 1, <file>:<line> on stderr), not a crash.
tok="$(python3 -c "print('a' * 950000)")"
printf '# @openapi GET /ok\n# @response 200 none\n# @openapi GET /%s\n' "$tok" >"$WORK/longline.rul"
rc=0; timeout 30 "$BIN" "$WORK/longline.rul" >/dev/null 2>"$WORK/err.txt" || rc=$?
[ "$rc" -ne 70 ] || die "longline: CLI crashed with exit 70"
[ "$rc" -ne 124 ] || die "longline: CLI hung"
[ "$rc" -eq 1 ] || die "longline: expected exit 1, got $rc"
grep -Eq 'longline\.rul:[0-9]+: ' "$WORK/err.txt" || die "longline: expected '<file>:<line>' on stderr"
ok "over-long line (950000 bytes): exit 1 with <file>:<line>"

# --help prints usage on stdout and exits 0.
"$BIN" --help >"$WORK/help.txt" || die "--help should exit 0"
grep -q -- '--docs-out' "$WORK/help.txt" || die "--help should list --docs-out"
"$BIN" -h >/dev/null || die "-h should exit 0"
ok "--help / -h"

printf '\nAll %d checks passed.\n' "$PASS"

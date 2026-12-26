#!/usr/bin/env bash
# Runs pg test suites twice each (plain link and `--optimize`).
#
# Needs: rul, python3, and a disposable PostgreSQL server (14+) on
# 127.0.0.1:16432 prepared with pg/tests/setup_server.sh.
# Ports 16435, 16436 and 16437 (fake server) must be free.
#
# Optional TLS tests (pg/tests/tls_test.rul) run automatically when
# "$RUL_STDLIB/tls.rul" and /tmp/pg_test_ca.pem exist. Set PG_REQUIRE_TLS=1
# to fail if TLS prerequisites are missing.
#
# Usage:  bash pg/tests/run_tests.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
FAKE_PID=""
cleanup() {
  [ -z "$FAKE_PID" ] || kill "$FAKE_PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT
cd "$REPO_ROOT"

(exec 3<>/dev/tcp/127.0.0.1/16432) 2>/dev/null \
  || { echo "no PostgreSQL server on 127.0.0.1:16432" >&2; exit 1; }

python3 -I pg/tests/fake_server.py >"$WORK/fake.log" 2>&1 &
FAKE_PID=$!
for _ in $(seq 50); do
  grep -q ready "$WORK/fake.log" && break
  sleep 0.1
done
grep -q ready "$WORK/fake.log" || { cat "$WORK/fake.log" >&2; exit 1; }

TESTS=(
  "pg/tests/server_test.rul"
  "pg/tests/big_test.rul"
  "pg/tests/fault_test.rul"
)

TLS_MOD="${RUL_STDLIB:-}/tls.rul"
if [ -n "${RUL_STDLIB:-}" ] && [ -f "$TLS_MOD" ] && [ -f /tmp/pg_test_ca.pem ]; then
  TESTS+=("pg/tests/tls_test.rul")
elif [ "${PG_REQUIRE_TLS:-0}" = "1" ]; then
  echo "PG_REQUIRE_TLS=1 set, but missing $TLS_MOD or /tmp/pg_test_ca.pem" >&2
  exit 1
else
  echo "skip pg/tests/tls_test.rul (set RUL_STDLIB with tls.rul and run setup_server.sh with openssl)"
fi

failed=0
for test in "${TESTS[@]}"; do
  line="$(sed -n '1s/^# link: //p' "$test")"
  line="${line//\$RUL_STDLIB/${RUL_STDLIB:-}}"
  read -r -a libs <<<"$line"
  for mode in "" "--optimize"; do
    rul link $mode "${libs[@]}" "$test" -o "$WORK/t.rl" >"$WORK/build.log" 2>&1 \
      && rul build $mode -o "$WORK/t.bin" "$WORK/t.rl" >>"$WORK/build.log" 2>&1 \
      || { cat "$WORK/build.log" >&2; exit 1; }
    rc=0
    out_raw="$(timeout 180 "$WORK/t.bin" | od -An -td8 | tr -d ' \n')" || rc=$?
    if [ "$rc" -eq 0 ] && [ "$out_raw" = "0" ]; then
      echo "ok   $test ${mode:-plain}"
    else
      echo "FAIL $test ${mode:-plain} (exit=$rc return=${out_raw:-<empty>})"
      failed=1
    fi
  done
done
exit "$failed"

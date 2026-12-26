#!/usr/bin/env bash
# Runs redis/tests/*_test.rul twice each (plain link and `--optimize`).
#
# Needs: rul, python3, and a disposable Redis server on 127.0.0.1:16399 with no
# password on the default user. The tests write keys and create an ACL user.
# Ports 16396 (must stay closed), 16397 and 16398 (fake server) must be free.
#
# Usage:  bash redis/tests/run_tests.sh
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

(exec 3<>/dev/tcp/127.0.0.1/16399) 2>/dev/null \
  || { echo "no Redis server on 127.0.0.1:16399" >&2; exit 1; }

python3 -I redis/tests/fake_server.py >"$WORK/fake.log" 2>&1 &
FAKE_PID=$!
for _ in $(seq 50); do
  grep -q ready "$WORK/fake.log" && break
  sleep 0.1
done
grep -q ready "$WORK/fake.log" || { cat "$WORK/fake.log" >&2; exit 1; }

failed=0
for test in redis/tests/*_test.rul; do
  read -r -a libs <<<"$(sed -n '1s/^# link: //p' "$test")"
  for mode in "" "--optimize"; do
    rul link $mode "${libs[@]}" "$test" -o "$WORK/t.rl" >"$WORK/build.log" 2>&1 \
      && rul build $mode -o "$WORK/t.bin" "$WORK/t.rl" >>"$WORK/build.log" 2>&1 \
      || { cat "$WORK/build.log" >&2; exit 1; }
    rc=0
    timeout 120 "$WORK/t.bin" || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "ok   $test $mode"
    else
      echo "FAIL $test $mode (exit $rc)"
      failed=1
    fi
  done
done
exit "$failed"

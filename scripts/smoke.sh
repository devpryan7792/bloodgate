#!/usr/bin/env bash
# Black-box CLI smoke test: verifies every verb and exit codes 0-6.
# Usage: scripts/smoke.sh [path-to-bloodgate-binary]
set -u

BIN="${1:-./build/bloodgate}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAIL=0

check() {
  local expect="$1"; shift
  local desc="$1"; shift
  "$@" >/dev/null 2>&1
  local got=$?
  if [ "$got" -ne "$expect" ]; then
    echo "FAIL ($desc): expected exit $expect, got $got" >&2
    FAIL=1
  else
    echo "ok ($desc): exit $got"
  fi
}

check 0 "version" "$BIN" version
check 0 "validate etl" "$BIN" validate examples/etl_minimal.json
check 0 "validate etl + strict policy json" "$BIN" validate examples/etl_minimal.json --policy examples/policy_strict.json --json
check 3 "validate bad cycle" "$BIN" validate examples/bad_cycle.json
check 4 "validate bad escalation" "$BIN" validate examples/bad_escalation.json
check 0 "plan etl" "$BIN" plan examples/etl_minimal.json --policy examples/policy_strict.json
check 0 "plan etl json" "$BIN" plan examples/etl_minimal.json --json
check 6 "validate missing file" "$BIN" validate examples/does-not-exist.json
check 2 "validate bad json" "$BIN" validate scripts/smoke.sh
check 2 "run without --wal" "$BIN" run examples/etl_minimal.json
check 2 "unknown verb" "$BIN" frobnicate

check 0 "run etl" "$BIN" run examples/etl_minimal.json --wal "$TMP/run.wal" --run-id run-smoke
check 0 "resume completed run is a no-op" "$BIN" run examples/etl_minimal.json --wal "$TMP/run.wal" --run-id run-smoke
check 0 "replay etl" "$BIN" replay examples/etl_minimal.json --wal "$TMP/run.wal"
check 0 "replay etl json" "$BIN" replay examples/etl_minimal.json --wal "$TMP/run.wal" --json
check 0 "inspect wal" "$BIN" inspect "$TMP/run.wal"
check 0 "inspect wal json" "$BIN" inspect "$TMP/run.wal" --json
check 6 "inspect missing wal" "$BIN" inspect "$TMP/nope.wal"

# Live snapshot must agree with offline replay (state + seq).
LIVE="$("$BIN" run examples/etl_minimal.json --wal "$TMP/run2.wal" --run-id run-agree --json)"
REPLAY="$("$BIN" replay examples/etl_minimal.json --wal "$TMP/run2.wal" --run-id run-agree --json 2>/dev/null || "$BIN" replay examples/etl_minimal.json --wal "$TMP/run2.wal" --json)"
if [ "$LIVE" != "$REPLAY" ]; then
  echo "FAIL (live == replay): outputs differ" >&2
  echo "  live:   $LIVE" >&2
  echo "  replay: $REPLAY" >&2
  FAIL=1
else
  echo "ok (live == replay)"
fi

# Failing workflow: exit 1, dependents skipped, replay agrees.
cat > "$TMP/fail_wf.json" <<'JSON'
{"schema_version":1,"name":"fail_wf","declared_caps":[],"tasks":[{"id":"a","kind":"always_fail","deps":[],"caps":[],"retry":{"max_attempts":2,"base_delay_ms":10,"max_delay_ms":100},"timeout_ms":0,"payload":"x"},{"id":"b","kind":"noop","deps":["a"],"caps":[],"retry":{"max_attempts":1,"base_delay_ms":0,"max_delay_ms":0},"timeout_ms":0,"payload":"y"}]}
JSON
check 1 "run always_fail exits 1" "$BIN" run "$TMP/fail_wf.json" --wal "$TMP/fail.wal" --run-id run-fail
check 0 "replay failed run is clean" "$BIN" replay "$TMP/fail_wf.json" --wal "$TMP/fail.wal"

# Corrupt WAL: interior corruption exits 5.
printf 'BG1|1|00000000|{}\nBG1|2|00000000|{}\nBG1|3|00000000|{}\n' > "$TMP/corrupt.wal"
check 5 "replay corrupt wal" "$BIN" replay examples/etl_minimal.json --wal "$TMP/corrupt.wal"

if [ "$FAIL" -ne 0 ]; then
  echo "SMOKE FAILED" >&2
  exit 1
fi
echo "SMOKE OK"

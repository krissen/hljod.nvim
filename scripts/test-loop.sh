#!/usr/bin/env sh
# Run one test file (or the full suite) N times in a row and report the
# failure rate. Each run is bounded by a timeout. Before and after every
# run it records the mpv processes playing this checkout's test fixtures
# and the hljod sockets (/tmp/hljod-*.sock, machine-wide) so a leftover
# process or socket can be tied to the run that left it.
# HLJOD_LOOP_LOAD=<n> adds n busy-loop processes for the duration of the
# loop (CPU contention makes timing races show up); they are killed on exit.
# Usage: [HLJOD_LOOP_LOAD=16] scripts/test-loop.sh <tests/test_x.lua|all> [runs=20] [timeout_s=300]
#        scripts/test-loop.sh --snapshot   (print one snapshot and exit)
# Logs go to .tmp/test-loop/<stamp>/ (run-<n>.log, run-<n>.procs).
set -u

# Test fixtures live under this checkout's .tmp/tests (helpers.fixture_dir),
# so an mpv playing one of them belongs to this checkout's runs. Only
# processes named mpv count (pgrep -x), and only those whose arguments
# contain the fixture path: mpv started from other worktrees or by hand is
# not counted, nor is any other process whose command line merely mentions
# mpv and the path. Socket names are hashes of the audio path and cannot be
# told apart that way, so they are listed machine-wide and labelled as such.
fixtures="$(pwd)/.tmp/tests"
fixture_mpv() {
  found=0
  for pid in $(pgrep -x mpv); do
    args="$(ps -o args= -p "$pid" 2>/dev/null)" || continue
    case "$args" in
      *"$fixtures"*)
        echo "$pid $args"
        found=1
        ;;
    esac
  done
  [ "$found" -eq 1 ]
}
snapshot() {
  echo "-- $1"
  fixture_mpv || echo "(no mpv for this checkout)"
  find /tmp/ -maxdepth 1 -name "hljod-*.sock" 2>/dev/null | sed "s/^/machine-wide: /"
}

if [ "${1:-}" = "--snapshot" ]; then
  snapshot now
  exit 0
fi

target="${1:-}"
runs="${2:-20}"
limit="${3:-300}"

if [ -z "$target" ]; then
  echo "usage: $0 <tests/test_x.lua|all> [runs] [timeout_s]" >&2
  exit 2
fi
if [ "$target" != "all" ] && [ ! -f "$target" ]; then
  echo "no such test file: $target" >&2
  exit 2
fi

mini="${HLJOD_MINI_NVIM:-$HOME/.local/share/nvim/lazy/mini.nvim}"
stamp="$(date +%Y%m%d-%H%M%S)"
logdir=".tmp/test-loop/$stamp"
# The fixtures too, for loops started at once (see .tmp/tests in the Makefile).
mkdir -p "$logdir" "$fixtures"

if [ "$target" = "all" ]; then
  run_cmd="lua MiniTest.run()"
else
  run_cmd="lua MiniTest.run_file('$target')"
fi

load_pids=""
stop_load() {
  if [ -n "$load_pids" ]; then
    # shellcheck disable=SC2086
    kill $load_pids 2>/dev/null
    load_pids=""
  fi
}
trap stop_load EXIT
trap 'stop_load; exit 130' INT TERM
n=0
while [ "$n" -lt "${HLJOD_LOOP_LOAD:-0}" ]; do
  yes >/dev/null &
  load_pids="$load_pids $!"
  n=$((n + 1))
done

fails=0
i=1
while [ "$i" -le "$runs" ]; do
  log="$logdir/run-$i.log"
  procs="$logdir/run-$i.procs"
  snapshot before >"$procs"
  HLJOD_MINI_NVIM="$mini" timeout "$limit" nvim --headless --noplugin -u tests/minimal_init.lua \
    -c "lua require('mini.test').setup()" \
    -c "$run_cmd" >"$log" 2>&1
  code=$?
  snapshot after >>"$procs"
  if [ "$code" -eq 124 ]; then
    status="TIMEOUT"
  elif [ "$code" -ne 0 ]; then
    status="FAIL"
  else
    status="PASS"
  fi
  if [ "$status" != "PASS" ]; then
    fails=$((fails + 1))
    reason="$(grep -m1 -E 'FAIL|timed out|Failed expectation|error' "$log" | cut -c1-160)"
    echo "run $i: $status (exit $code) $reason"
    sed -n '/-- after/,$p' "$procs" | sed 's/^/    /'
  else
    echo "run $i: PASS"
  fi
  i=$((i + 1))
done

echo "failures: $fails/$runs (logs in $logdir)"
[ "$fails" -eq 0 ]

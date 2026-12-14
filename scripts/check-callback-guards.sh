#!/usr/bin/env bash
# Lint control for the async-callback guard rule.
#
# Every anonymous command callback (a line matching `function(err...)`
# or `function(res...)`) in lua/hljod/player.lua and lua/hljod/subs.lua
# must either
#   - begin with a liveness guard: the next line contains a call to
#     callback_live(, chain_abort(, chain_abort_any(, alive( or live(, or
#   - carry a `-- no-state:` reason comment on the preceding line.
#
# Callbacks inside the multi-step action chains (toggle_loop,
# shift_loop, set_loop_bounds; play_from_line, play_from_start) must
# additionally check the property generation of the property their
# next step writes: the guard line must contain a writes_live( or
# chain_abort( call for that property (pause, position, abloop,
# speed), and a step
# inside the callback that dispatches a seek or a set_property of
# pause/ab-loop-*/speed must write exactly the guarded property.
# Supersession follows the mpv property: the latest user action per
# property wins.
#
# Usage: check-callback-guards.sh [file ...]
# Exits 1 if any listed callback is not guarded.
set -u

files="${*:-lua/hljod/player.lua lua/hljod/subs.lua}"
rc=0
for f in $files; do
  if [ ! -r "$f" ]; then
    echo "check-callback-guards: missing file: $f"
    rc=1
    continue
  fi
  awk '
    function prop_of(line,   p) {
      if (line ~ /"pause"/) p = "pause"
      else if (line ~ /"ab-loop-a"/ || line ~ /"ab-loop-b"/ || line ~ /set_loop_bounds\(/) p = "abloop"
      else if (line ~ /"speed"/) p = "speed"
      else if (line ~ /"seek"/) p = "position"
      else p = ""
      return p
    }
    /^function M\.toggle_loop\(/ { chain = "toggle_loop"; cur = ""; prev = $0; next }
    /^function M\.shift_loop\(/ { chain = "shift_loop"; cur = ""; prev = $0; next }
    /^local function set_loop_bounds\(/ { chain = "set_loop_bounds"; cur = ""; prev = $0; next }
    /^function M\.play_from_line\(/ { chain = "play_from_line"; cur = ""; prev = $0; next }
    /^function M\.play_from_start\(/ { chain = "play_from_start"; cur = ""; prev = $0; next }
    /^(local )?function / { chain = ""; cur = "" }
    /function\(err|function\(res/ {
      n = NR
      line = $0
      # A dispatch on this very line (opening the next step) writes a
      # property: it must be the property the enclosing callback
      # guarded (cur). Entry dispatches opening the first callback
      # have cur == "" and are exempt (token just captured).
      if (chain != "" && cur != "") {
        p = prop_of(line)
        if (p != "" && p != cur) {
          printf "RED  %s:%d %s (writes %s but enclosing callback guards %s)\n", FILENAME, n, line, p, cur
          bad = 1
        }
      }
      if ((getline nxt) > 0) {
        if (nxt ~ /callback_live\(/ || nxt ~ /chain_abort\(/ || nxt ~ /chain_abort_any\(/ || nxt ~ /alive\(/ || nxt ~ /live\(/) {
          prop = ""
          if (match(nxt, /writes_live\(session, [^,]+, "[a-z]+"\)/) || match(nxt, /chain_abort\(session, [^,]+, [^,]+, [^,]+, [^,]+, "[a-z]+"\)/)) {
            s = substr(nxt, RSTART, RLENGTH)
            sub(/^[^"]*"/, "", s)
            sub(/".*/, "", s)
            prop = s
          }
          if (chain != "" && prop == "") {
            printf "RED  %s:%d %s (chain %s callback without writes_live)\n", FILENAME, n, line, chain
            bad = 1
            cur = ""
            next
          }
          cur = prop
          printf "OK   %s:%d %s\n", FILENAME, n, line
          next
        }
        if (prev ~ /^[[:space:]]*-- no-state:/) {
          printf "OK   %s:%d %s (no-state)\n", FILENAME, n, line
          cur = ""
          next
        }
        printf "RED  %s:%d %s\n", FILENAME, n, line
        bad = 1
        cur = ""
        next
      }
      printf "RED  %s:%d %s (no next line)\n", FILENAME, n, line
      bad = 1
      cur = ""
      next
    }
    {
      # Plain (non-callback-opening) property dispatch inside a
      # chain callback: must write the guarded property.
      if (chain != "" && cur != "") {
        p = prop_of($0)
        if (p != "" && p != cur) {
          printf "RED  %s:%d %s (writes %s but callback guards %s)\n", FILENAME, NR, $0, p, cur
          bad = 1
        }
      }
      prev = $0
    }
    END { if (bad) exit 1 }
  ' "$f" || rc=1
done
exit $rc

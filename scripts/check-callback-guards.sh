#!/usr/bin/env bash
# Lint control for the async-callback guard rule.
#
# Every anonymous command callback (a line matching `function(err...)`
# or `function(res...)`) in lua/hljod/player.lua and lua/hljod/subs.lua
# must either
#   - begin with a liveness guard: the next line contains a call to
#     callback_live(, alive( or live(, or
#   - carry a `-- no-state:` reason comment on the preceding line.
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
    /function\(err|function\(res/ {
      n = NR
      line = $0
      if ((getline nxt) > 0) {
        if (nxt ~ /callback_live\(/ || nxt ~ /alive\(/ || nxt ~ /live\(/) {
          printf "OK   %s:%d %s\n", FILENAME, n, line
          next
        }
        if (prev ~ /^[[:space:]]*-- no-state:/) {
          printf "OK   %s:%d %s (no-state)\n", FILENAME, n, line
          next
        }
        printf "RED  %s:%d %s\n", FILENAME, n, line
        bad = 1
        next
      }
      printf "RED  %s:%d %s (no next line)\n", FILENAME, n, line
      bad = 1
      next
    }
    { prev = $0 }
    END { if (bad) exit 1 }
  ' "$f" || rc=1
done
exit $rc

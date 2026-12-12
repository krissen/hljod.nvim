#!/usr/bin/env sh
set -eu

PATTERNS_FILE="${1:-scripts/public-patterns.txt}"
status=0

while IFS= read -r line || [ -n "$line" ]; do
  # skip comments/blank
  case "$line" in
    ''|\#*) continue ;;
  esac
  mode=${line%%:*}
  pat=${line#*:}
  case "$mode" in
    i)
      if matches=$(git grep -nIiP "$pat" -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' 2>/dev/null); then
        echo "check-public: forbidden pattern (case-insensitive): $pat" >&2
        echo "$matches" >&2
        status=1
      fi
      ;;
    s)
      if matches=$(git grep -nIP "$pat" -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' 2>/dev/null); then
        echo "check-public: forbidden pattern: $pat" >&2
        echo "$matches" >&2
        status=1
      fi
      ;;
    *)
      echo "check-public: bad pattern line: $line" >&2
      status=2
      ;;
  esac
done < "$PATTERNS_FILE"

if [ "$status" -ne 0 ]; then
  echo "check-public: FAIL" >&2
  exit 1
fi
echo "check-public: OK"

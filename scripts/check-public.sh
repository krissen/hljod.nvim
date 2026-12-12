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
  # Narrow, documented exception: the MIT license file must carry the
  # copyright holder name. No other file is exempt.
  license_exclude=""
  if [ "$pat" = "Kristian" ]; then
    license_exclude=":!LICENSE"
  fi
  case "$mode" in
    i)
      if matches=$(git grep -nIiP "$pat" -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' $license_exclude 2>/dev/null); then
        echo "check-public: forbidden pattern (case-insensitive): $pat" >&2
        echo "$matches" >&2
        status=1
      fi
      if name_matches=$(git ls-files -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' | grep -iE "$pat" 2>/dev/null); then
        echo "check-public: forbidden pattern in path (case-insensitive): $pat" >&2
        echo "$name_matches" >&2
        status=1
      fi
      ;;
    s)
      if matches=$(git grep -nIP "$pat" -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' $license_exclude 2>/dev/null); then
        echo "check-public: forbidden pattern: $pat" >&2
        echo "$matches" >&2
        status=1
      fi
      if name_matches=$(git ls-files -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' | grep -E "$pat" 2>/dev/null); then
        echo "check-public: forbidden pattern in path: $pat" >&2
        echo "$name_matches" >&2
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

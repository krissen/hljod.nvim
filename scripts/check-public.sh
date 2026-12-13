#!/usr/bin/env sh
set -eu

PATTERNS_FILE="${1:-scripts/public-patterns.txt}"

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/scripts"
  cp "$0" "$tmp/scripts/check-public.sh"
  cp scripts/public-patterns.txt "$tmp/scripts/public-patterns.txt"
  cd "$tmp"
  git init -q
  git config user.email test@example.com
  git config user.name test
  printf "ok\n" > ok.lua
  git add ok.lua scripts/check-public.sh scripts/public-patterns.txt
  git commit -qm init
  printf "x\n" > test_order52.lua
  git add test_order52.lua
  if sh scripts/check-public.sh scripts/public-patterns.txt >/dev/null 2>&1; then
    echo "check-public self-test: FAIL (forbidden filename was accepted)" >&2
    exit 1
  fi
  echo "check-public self-test: OK"
  exit 0
fi

status=0

check_paths() {
  mode="$1"
  pat="$2"
  paths="$3"
  if [ -z "$paths" ]; then
    return 0
  fi
  if [ "$mode" = "i" ]; then
    name_matches=$(printf '%s\n' "$paths" | grep -iE "$pat" 2>/dev/null || true)
  else
    name_matches=$(printf '%s\n' "$paths" | grep -E "$pat" 2>/dev/null || true)
  fi
  if [ -n "$name_matches" ]; then
    echo "check-public: forbidden pattern in path: $pat" >&2
    echo "$name_matches" >&2
    status=1
  fi
}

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
      paths=$( (git ls-files -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh'; git ls-files --others --exclude-standard -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh') | sort -u )
      check_paths i "$pat" "$paths"
      ;;
    s)
      if matches=$(git grep -nIP "$pat" -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh' $license_exclude 2>/dev/null); then
        echo "check-public: forbidden pattern: $pat" >&2
        echo "$matches" >&2
        status=1
      fi
      paths=$( (git ls-files -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh'; git ls-files --others --exclude-standard -- . ':!scripts/public-patterns.txt' ':!scripts/check-public.sh') | sort -u )
      check_paths s "$pat" "$paths"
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

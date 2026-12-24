#!/usr/bin/env sh
# Em dashes (U+2014) must not appear in docs (*.md, doc/*.txt) or lua sources:
# they keep coming back in prose. Rewrite the sentence instead
# (colon, comma, parentheses, or a new sentence).
# Usage: check-em-dash.sh [file ...]   (default: tracked *.md, doc/*.txt and lua/**/*.lua)
#        check-em-dash.sh --self-test
set -eu

EMDASH=$(printf '\xe2\x80\x94')

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  printf 'clean line\n' > "$tmp/clean.md"
  printf 'bad %s dash\n' "$EMDASH" > "$tmp/bad.lua"
  if ! sh "$0" "$tmp/clean.md" >/dev/null 2>&1; then
    echo "check-em-dash self-test: FAIL (clean file rejected)" >&2
    exit 1
  fi
  if sh "$0" "$tmp/bad.lua" >/dev/null 2>&1; then
    echo "check-em-dash self-test: FAIL (em dash file accepted)" >&2
    exit 1
  fi
  echo "check-em-dash self-test: OK"
  exit 0
fi

status=0

report() {
  echo "check-em-dash: U+2014 found:" >&2
  grep -n "$EMDASH" "$@" >&2 || true
  status=1
}

if [ "$#" -gt 0 ]; then
  if grep -n "$EMDASH" "$@" >/dev/null 2>&1; then
    report "$@"
  fi
else
  files=$(git ls-files '*.md' 'doc/*.txt' 'lua/*.lua' 'lua/**/*.lua' 2>/dev/null | sort -u)
  if [ -n "$files" ]; then
    # shellcheck disable=SC2086
    if printf '%s\n' "$files" | xargs grep -ln "$EMDASH" >/dev/null 2>&1; then
      echo "check-em-dash: U+2014 found:" >&2
      printf '%s\n' "$files" | xargs grep -n "$EMDASH" >&2 || true
      status=1
    fi
  fi
fi

if [ "$status" -ne 0 ]; then
  echo "check-em-dash: FAIL" >&2
  exit 1
fi
echo "check-em-dash: OK"

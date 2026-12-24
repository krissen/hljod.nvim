#!/usr/bin/env sh
# lua-language-server over the whole repo, two workspaces at once: lua/ and scripts/ with .luarc.json,
# tests/ with tests/.luarc.json (no need-check-nil there: a nil index fails the case anyway).
set -eu
cd "$(dirname "$0")/.."

fail() {
  echo "check-types: $1" >&2
  exit 1
}

command -v lua-language-server >/dev/null 2>&1 ||
  fail "lua-language-server not found (CI pins its version in .github/workflows/ci.yml)"

VIMRUNTIME=$(nvim --headless --clean -c 'lua io.write(vim.env.VIMRUNTIME)' -c 'qa!' 2>&1) || true
export VIMRUNTIME
[ -d "$VIMRUNTIME/lua" ] || fail "no Neovim runtime (got '$VIMRUNTIME')"

# The checker calls an empty or half-configured workspace clean, so look first.
for need in .luarc.json tests/.luarc.json; do
  [ -f "$need" ] || fail "missing $need"
done
for dir in lua scripts tests; do
  [ -n "$(find "$dir" -name '*.lua' | head -n 1)" ] || fail "no Lua files in $dir/"
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

check() {
  lua-language-server --check="$1" --configpath="$1/.luarc.json" --checklevel=Warning \
    --logpath="$tmp/$2" --metapath="$tmp/$2/meta" >"$tmp/$2.out" 2>&1
}

check "$PWD" main &
main=$!
check "$PWD/tests" tests &
tests=$!

status=0
for run in main tests; do
  eval "pid=\$$run"
  if ! wait "$pid"; then
    tr '\r' '\n' <"$tmp/$run.out" | grep -v '^[[:space:]>=]*\([0-9][0-9]*\/.*\)\{0,1\}$' >&2 || true
    status=1
  fi
done
[ "$status" -eq 0 ] || fail "FAIL"
echo "check-types: OK"

-- Loads the hljod.nvim modules that a script here is to run: those of this checkout, or of the one
-- that HLJOD_CHECKOUT names (scripts/crosscheck-proof.py --checkout and --baseline). The scripts are
-- always this checkout's own, since an older checkout's know neither today's arguments nor output.
-- An older checkout may lack a function. It is then named on stderr, which crosscheck-proof.py reads,
-- so that what cannot be compared is left out and said to be, and is never counted as a difference.
local M = {}

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local named = vim.env.HLJOD_CHECKOUT
local root = named and named ~= "" and vim.fn.fnamemodify(named, ":p"):gsub("/$", "") or here

--- The module `hljod.<name>` of the checkout, and of no other copy on the runtime path.
function M.load(name)
  local path = root .. "/lua/hljod/" .. name .. ".lua"
  if not vim.uv.fs_stat(path) then
    vim.api.nvim_err_writeln("no such file: " .. path)
    os.exit(2)
  end
  return require("hljod." .. name)
end

--- The function `name` of the module `from` ("parser", ...), or nil, which is then reported.
function M.optional(from, name)
  local fn = M.load(from)[name]
  if not fn then
    vim.api.nvim_err_writeln("lacks: " .. from .. "." .. name)
  end
  return fn
end

--- As M.optional, for a function without which the script has nothing to compare.
function M.required(from, name)
  return M.optional(from, name) or os.exit(3)
end

package.path = root .. "/lua/?.lua;" .. package.path

return M

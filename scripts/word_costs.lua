-- Prints the cost of a word having become another, as the alignment of the save warnings counts
-- it, for each line "old<TAB>new" of a file: the cost with the bounds and the cost without them.
-- Used by scripts/crosscheck-proof.py --costs; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/word_costs.lua <file>
local here = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(here, ":p:h:h")
package.path = root .. "/lua/?.lua;" .. package.path
local proof_rules = require("hljod.proof_rules")

local path = arg[1]
if not path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/word_costs.lua <file>")
  os.exit(2)
end
local out = {}
for line in io.lines(path) do
  local old, new = line:match("^(.-)\t(.*)$")
  out[#out + 1] = proof_rules.word_change_cost(old, new) .. " " .. proof_rules.word_change_cost_unbounded(old, new)
end
io.write(table.concat(out, "\n") .. "\n")

-- Prints proof_rules.bare_words for each line of a file as one JSON list per line.
-- Used by scripts/crosscheck-proof.py --chars; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/bare_words.lua <file>
local here = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(here, ":p:h:h")
package.path = root .. "/lua/?.lua;" .. package.path
local proof_rules = require("hljod.proof_rules")

local path = arg[1]
if not path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/bare_words.lua <file>")
  os.exit(2)
end
local out = {}
for line in io.lines(path) do
  out[#out + 1] = vim.json.encode(proof_rules.bare_words(line))
end
io.write(table.concat(out, "\n") .. "\n")

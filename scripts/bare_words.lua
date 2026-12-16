-- Prints proof_rules.bare_words for each line of a file as one JSON list per line.
-- Used by scripts/crosscheck-proof.py --chars; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/bare_words.lua <file>
local harness = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/harness.lua")
local bare_words = harness.required("proof_rules", "bare_words")

local path = arg[1]
if not path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/bare_words.lua <file>")
  os.exit(2)
end
local out = {}
for line in io.lines(path) do
  out[#out + 1] = vim.json.encode(bare_words(line))
end
io.write(table.concat(out, "\n") .. "\n")

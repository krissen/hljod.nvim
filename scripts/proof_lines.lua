-- Prints the proofreading lines hljod.nvim writes from WhisperX JSON, as JSON.
-- Used by scripts/crosscheck-proof.py, so the cross-check starts from the file the
-- plugin itself generates; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/proof_lines.lua <manifest.json>
-- The manifest is a JSON list of { name, json } with file paths; the output is a JSON
-- object name -> list of lines (parser.json_to_proof_lines).
local here = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(here, ":p:h:h")
package.path = root .. "/lua/?.lua;" .. package.path
local parser = require("hljod.parser")

local manifest_path = arg[1]
if not manifest_path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/proof_lines.lua <manifest.json>")
  os.exit(2)
end
local function read_json(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("*a")
  file:close()
  return vim.json.decode(text)
end
local out = {}
for _, case in ipairs(read_json(manifest_path)) do
  out[case.name] = parser.json_to_proof_lines(read_json(case.json))
end
io.write(vim.json.encode(out) .. "\n")

-- Prints how the save warnings read the transcription marks, for each case of a JSON list of
-- { text, machine or null }: one line of JSON with the words without marks, the numbers of those
-- that run on, each word of the text as it is looked for when a note is placed, the text without
-- the colons of its comments, and whether it would be a damaged timestamp as a line. For a case
-- { row = { machine texts, run texts, new text } }: the machine words each run stands for and the
-- segments that keep no word.
-- Used by scripts/crosscheck-proof.py --marks; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/read_marks.lua <cases.json>
local here = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(here, ":p:h:h")
package.path = root .. "/lua/?.lua;" .. package.path
local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")

local path = arg[1]
if not path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/read_marks.lua <cases.json>")
  os.exit(2)
end
local file = assert(io.open(path, "rb"))
local cases = vim.json.decode(file:read("*a"))
file:close()
local out = {}
local function read_text(text, machine)
  local words, runs_on = proof_rules.read_marks(text, machine ~= vim.NIL and machine or nil)
  local on, unmarked = {}, {}
  for index = 1, #words do
    on[index] = runs_on[index] == true
  end
  for _, span in ipairs(parser.word_spans(text)) do
    unmarked[#unmarked + 1] = proof_rules.unmarked_word(text:sub(span[1], span[2]))
  end
  return {
    words = words,
    on = on,
    unmarked = unmarked,
    masked = parser.without_comment_colons(text),
    damaged = parser.damaged_timestamp(text),
  }
end
for _, case in ipairs(cases) do
  local got
  if case.row then
    local ranges, missing = proof_rules.row_reading(unpack(case.row))
    got = { ranges = ranges, missing = missing }
  else
    got = read_text(case[1], case[2])
  end
  out[#out + 1] = vim.json.encode(got)
end
io.write(table.concat(out, "\n") .. "\n")

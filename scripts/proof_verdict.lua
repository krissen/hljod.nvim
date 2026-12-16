-- Prints the save warnings of hljod.nvim for a list of cases as JSON.
-- Used by scripts/crosscheck-proof.py; runnable by hand:
--   nvim --headless --noplugin -u NONE -l scripts/proof_verdict.lua <manifest.json>
-- The manifest is a JSON list of { name, proof, json?, corrections? } with file
-- paths; the output is a JSON object name -> list of { lnum?, rule } as
-- proof_rules.save_problems returns them, with the lines unparsed_lines reports at save
-- kept in so they can be compared (corrections: nil or unreadable means the
-- rules that need it are skipped, as at save).
-- With "reading" after the path the output is how the reader takes the lines instead
-- (parser.parse_lines with the clip's labels, what the winbar, the revised subtitle, the follow
-- code and the speaker keys go by): name -> list of { line number, speaker, text }.
local harness = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/harness.lua")
local parser = harness.load("parser")
local proof_rules = harness.load("proof_rules")

local function read_json(path)
  if not path then
    return nil
  end
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  local ok, data = pcall(vim.json.decode, text)
  return ok and data or nil
end

local manifest_path = arg[1]
if not manifest_path then
  vim.api.nvim_err_writeln("usage: nvim --headless --noplugin -u NONE -l scripts/proof_verdict.lua <manifest.json>")
  os.exit(2)
end
local manifest = read_json(manifest_path)
if type(manifest) ~= "table" then
  vim.api.nvim_err_writeln("cannot read manifest " .. manifest_path)
  os.exit(2)
end
local reading = arg[2] == "reading"
if reading then
  -- A checkout without it has a reader that does not know the clip's labels.
  harness.required("proof_rules", "known_labels")
else
  harness.required("proof_rules", "save_problems")
end
local out = {}
for _, case in ipairs(manifest) do
  local lines = {}
  local file = assert(io.open(case.proof, "rb"))
  for line in (parser.normalize_text(file:read("*a")) .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line
  end
  file:close()
  -- A trailing newline leaves one empty last line; a buffer would not have it.
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  local data = read_json(case.json)
  local ctx = {
    segments = data and proof_rules.machine_segments(data) or nil,
    corrections = read_json(case.corrections),
    include_reported = true,
  }
  if reading then
    local parts = {}
    for _, segment in ipairs(parser.parse_lines(lines, proof_rules.known_labels(ctx.segments, ctx.corrections))) do
      for _, part in ipairs(segment.parts) do
        parts[#parts + 1] = { part.lnum, part.speaker, parser.strip(part.text) }
      end
    end
    out[case.name] = parts
  else
    out[case.name] = proof_rules.save_problems(lines, ctx)
  end
end
io.write(vim.json.encode(out) .. "\n")

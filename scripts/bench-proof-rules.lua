-- Times the save warnings (proof_rules.save_problems) on long synthetic files, so
-- a slow rule shows up before it makes saving feel slow.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-proof-rules.lua [segments=3000] [max_seconds]
-- Prints one line per scenario: name, lines, seconds, problems. With max_seconds
-- the exit status is 1 when any scenario is slower. Scenarios: a clean file, every
-- other line relabelled (every segment needs a key), every timestamp but the first
-- removed (every segment merged), and times that match no segment.
local here = debug.getinfo(1, "S").source:sub(2)
package.path = vim.fn.fnamemodify(here, ":p:h:h") .. "/lua/?.lua;" .. package.path
local rules = require("hljod.proof_rules")

local count = tonumber(arg[1]) or 3000
local limit = tonumber(arg[2])
math.randomseed(3)
local vocab = {}
for i = 1, 400 do
  vocab[i] = "w" .. i
end
local common = { "och", "det", "att", "jag", "som", "är", "så", "ja" }
local segs = {}
local at = 0
for i = 1, count do
  -- Spacing from 0.3 s up, so many segments share a time column.
  at = at + 0.3 + math.random() * 4
  local words = {}
  for k = 1, 10 do
    words[k] = math.random() < 0.4 and common[math.random(#common)] or vocab[math.random(#vocab)]
  end
  words[10] = words[10] .. "."
  segs[i] = { start = at, ["end"] = at + 0.2, text = table.concat(words, " "), speaker = "SPEAKER_0" .. (i % 2) }
end
local machine = rules.machine_segments({ segments = segs })

local function line(i, stamped, label, shift)
  local seg = segs[i]
  local start = seg.start + (shift or 0)
  local stamp = stamped and string.format("[%02d:%05.2f] ", math.floor(start / 60), start % 60) or ""
  return stamp .. (label or seg.speaker) .. ": " .. seg.text
end

local scenarios = { clean = {}, ["relabel every other line"] = {}, ["merge all but the first"] = {}, ["no match"] = {} }
for i = 1, count do
  scenarios.clean[i] = line(i, true)
  scenarios["relabel every other line"][i] = line(i, true, i % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
  scenarios["merge all but the first"][i] = i == 1 and line(i, true) or segs[i].text
  scenarios["no match"][i] = line(i, true, nil, 0.5 * i)
end

local slow = false
for _, name in ipairs({ "clean", "relabel every other line", "merge all but the first", "no match" }) do
  local lines = scenarios[name]
  local started = os.clock()
  local problems = rules.save_problems(lines, { segments = machine })
  local seconds = os.clock() - started
  print(string.format("%-26s %5d lines %7.3f s %5d problems", name, #lines, seconds, #problems))
  if limit and seconds > limit then
    slow = true
  end
end
os.exit(slow and 1 or 0)

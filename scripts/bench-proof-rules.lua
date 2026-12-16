-- Times the save warnings (proof_rules.save_problems) on long synthetic files, so
-- a slow rule shows up before it makes saving feel slow.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-proof-rules.lua [segments=3000] [max_seconds]
-- Prints one line per scenario: name, lines, seconds, problems. With max_seconds
-- the exit status is 1 when any scenario is slower. Scenarios: a clean file, every
-- other line relabelled (every segment needs a key), every timestamp but the first
-- removed (every segment merged), times that match no segment, a new reply under every
-- row (3000 rows with one reply each), and every timestamp but the first removed with the
-- alternating speaker labels kept (one row of 3000 segments with 3000 speaker runs: the
-- alignment of the speaker runs with the machine's words is over its limit and the row is
-- not judged). The limit (ROW_CELLS) bounds one row and not the save, so the last two
-- scenarios keep a timestamp on every 200th and every 50th segment, with the labels kept:
-- rows just under the limit, one after the other, and many short ones.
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

local names = {
  "clean",
  "relabel every other line",
  "merge all but the first",
  "no match",
  "one new reply per row",
  "merged, labels kept",
  "rows of 200, labels kept",
  "rows of 50, labels kept",
}
local scenarios = {}
for _, name in ipairs(names) do
  scenarios[name] = {}
end
for i = 1, count do
  scenarios.clean[i] = line(i, true)
  scenarios["relabel every other line"][i] = line(i, true, i % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
  scenarios["merge all but the first"][i] = i == 1 and line(i, true) or segs[i].text
  scenarios["no match"][i] = line(i, true, nil, 0.5 * i)
  scenarios["merged, labels kept"][i] = i == 1 and line(i, true) or (segs[i].speaker .. ": " .. segs[i].text)
  scenarios["rows of 200, labels kept"][i] = (i - 1) % 200 == 0 and line(i, true)
    or (segs[i].speaker .. ": " .. segs[i].text)
  scenarios["rows of 50, labels kept"][i] = (i - 1) % 50 == 0 and line(i, true)
    or (segs[i].speaker .. ": " .. segs[i].text)
  local lines = scenarios["one new reply per row"]
  lines[#lines + 1] = line(i, true)
  lines[#lines + 1] = (i % 2 == 0 and "SPEAKER_00" or "SPEAKER_01") .. ": Mm."
end

local slow = false
for _, name in ipairs(names) do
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

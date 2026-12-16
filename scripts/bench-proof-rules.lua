-- Times the save warnings (proof_rules.save_problems) on long synthetic files, so
-- a slow rule shows up before it makes saving feel slow.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-proof-rules.lua [segments=3000] [max_seconds] [vocabulary] [work_limit]
-- Prints one line per vocabulary and scenario: lines, CPU seconds, problems, the rows of the file
-- (those with more than one line or merged segment are judged, or left out when the save's
-- limit of counted work is spent) and the counted work in millions of units. With max_seconds
-- the exit status is 1 when any scenario is slower. `vocabulary` is one of bench, prose,
-- distinct (default: all three).
--
-- Vocabularies (the cost of a save follows the number of DISTINCT word pairs, so the words
-- matter as much as the number of them):
--   bench     400 words w1..w400 and eight short common ones: nearly every pair is a cache hit.
--   prose     about 6000 word types made of Swedish syllables (å, ä, ö included), drawn with a
--             Zipf distribution from the most common ones (word lengths 2 to 12, most common
--             words short), so a long file repeats the common words and meets the rest once
--             or twice, as speech does. Written for this bench, no real transcript.
--   distinct  8000 words of seven random letters, drawn evenly: the worst case, a stress bound
--             and not speech.
--   yesno     the two words ja and nej, and ten  the ten words w1..w10: the word diff of a long
--             row is the more work the more often a word occurs (hljod.nvim#40).
--
-- Scenarios: a clean file, every other line relabelled (every segment needs a key), every
-- timestamp but the first removed (every segment merged), times that match no segment, a new
-- reply under every row (3000 rows with one reply each), and every timestamp but the first
-- removed with the alternating speaker labels kept (one row of 3000 segments with 3000 speaker
-- runs: the alignment of the speaker runs with the machine's words is over its limit and the
-- row is not judged). The last four keep a timestamp on every 2nd, 50th, 190th and 400th
-- segment, with the labels kept: rows of two segments (the usual shape of a few removed
-- timestamps), many short rows, rows just under the limit and rows over it. Then one row of 500
-- segments with the labels kept among rows of two, first, in the middle and last (the long row
-- must not silence the short ones: only the long row may be left out), and one row of 560
-- segments with a tenth of the words changed (the word diff, which costs the more the fewer
-- different words there are).
local here = debug.getinfo(1, "S").source:sub(2)
package.path = vim.fn.fnamemodify(here, ":p:h:h") .. "/lua/?.lua;" .. package.path
local rules = require("hljod.proof_rules")

local count = tonumber(arg[1]) or 3000
local limit = tonumber(arg[2])
local only = arg[3] ~= "" and arg[3] or nil
rules.work_limit = tonumber(arg[4]) or rules.work_limit

local function bench_words()
  local vocab = {}
  for i = 1, 400 do
    vocab[i] = "w" .. i
  end
  local common = { "och", "det", "att", "jag", "som", "är", "så", "ja" }
  return function()
    return math.random() < 0.4 and common[math.random(#common)] or vocab[math.random(#vocab)]
  end
end

local function distinct_words()
  local letters = "abcdefghijklmnopqrstuvwxyzåäö"
  local list = {}
  local seen = {}
  while #list < 8000 do
    local chars = {}
    for k = 1, 7 do
      local at = math.random(#letters - 3) -- ASCII letters, then the three two-byte ones
      chars[k] = at <= 26 and letters:sub(at, at) or ({ "å", "ä", "ö" })[at - 26]
    end
    local word = table.concat(chars)
    if not seen[word] then
      seen[word] = true
      list[#list + 1] = word
    end
  end
  return function()
    return list[math.random(#list)]
  end
end

local function prose_words()
  local top = {
    "och",
    "det",
    "att",
    "jag",
    "som",
    "är",
    "så",
    "ja",
    "nej",
    "men",
    "inte",
    "på",
    "en",
    "av",
    "för",
    "med",
    "har",
    "de",
    "vi",
    "om",
    "var",
    "till",
    "kan",
    "man",
    "då",
    "ska",
    "jo",
    "ju",
    "va",
    "eller",
  }
  local onsets = {
    "",
    "b",
    "d",
    "f",
    "g",
    "h",
    "j",
    "k",
    "l",
    "m",
    "n",
    "p",
    "r",
    "s",
    "t",
    "v",
    "st",
    "sk",
    "tr",
    "kr",
    "br",
    "fl",
    "sl",
    "sv",
    "gr",
  }
  local nuclei = { "a", "e", "i", "o", "u", "å", "ä", "ö", "y", "ä", "a", "e" }
  local codas = { "", "", "", "n", "r", "t", "s", "l", "d", "g", "k", "m", "nd", "rt", "ng", "st" }
  local lengths = { 1, 1, 1, 2, 2, 2, 2, 3, 3, 4 }
  local seen = {}
  for _, word in ipairs(top) do
    seen[word] = true
  end
  local list = {}
  while #list < 6000 do
    local parts = {}
    for _ = 1, lengths[math.random(#lengths)] do
      parts[#parts + 1] = onsets[math.random(#onsets)] .. nuclei[math.random(#nuclei)] .. codas[math.random(#codas)]
    end
    local word = table.concat(parts)
    if #word >= 2 and not seen[word] then
      seen[word] = true
      list[#list + 1] = word
    end
  end
  -- The common words come first, then the rest with the shorter ones a little earlier.
  local order = {}
  for _, word in ipairs(list) do
    order[word] = #word + math.random() * 3
  end
  table.sort(list, function(a, b)
    return order[a] < order[b]
  end)
  local types = {}
  for _, word in ipairs(top) do
    types[#types + 1] = word
  end
  for _, word in ipairs(list) do
    types[#types + 1] = word
  end
  local cumulative, total = {}, 0
  for rank = 1, #types do
    total = total + 1 / rank
    cumulative[rank] = total
  end
  return function()
    local draw = math.random() * total
    local low, high = 1, #types
    while low < high do
      local middle = math.floor((low + high) / 2)
      if cumulative[middle] < draw then
        low = middle + 1
      else
        high = middle
      end
    end
    return types[low]
  end
end

local function few_words(list)
  return function()
    return list[math.random(#list)]
  end
end

local VOCABULARIES = {
  { name = "bench", make = bench_words },
  { name = "prose", make = prose_words },
  { name = "distinct", make = distinct_words },
  {
    name = "yesno",
    make = function()
      return few_words({ "ja", "nej" })
    end,
  },
  {
    name = "ten",
    make = function()
      return few_words({ "w1", "w2", "w3", "w4", "w5", "w6", "w7", "w8", "w9", "w10" })
    end,
  },
}

local names = {
  "clean",
  "relabel every other line",
  "merge all but the first",
  "no match",
  "one new reply per row",
  "merged, labels kept",
  "rows of 2, labels kept",
  "rows of 50, labels kept",
  "rows of 190, labels kept",
  "rows of 400, labels kept",
  "long row first, then rows of 2",
  "long row in the middle",
  "long row last",
  "one row of 560, 10% changed",
}

-- The segments of the long row that the scenarios above put among rows of two.
local LONG_ROW = 500
local CHANGED_ROW = 560

local function build(draw)
  local segs = {}
  local at = 0
  for i = 1, count do
    -- Spacing from 0.3 s up, so many segments share a time column.
    at = at + 0.3 + math.random() * 4
    local words = {}
    for k = 1, 10 do
      words[k] = draw()
    end
    words[10] = words[10] .. "."
    segs[i] = { start = at, ["end"] = at + 0.2, text = table.concat(words, " "), speaker = "SPEAKER_0" .. (i % 2) }
  end

  local function line(i, stamped, label, shift)
    local seg = segs[i]
    local start = seg.start + (shift or 0)
    local stamp = stamped and string.format("[%02d:%05.2f] ", math.floor(start / 60), start % 60) or ""
    return stamp .. (label or seg.speaker) .. ": " .. seg.text
  end

  local scenarios = {}
  for _, name in ipairs(names) do
    scenarios[name] = {}
  end
  local function every(name, step)
    for i = 1, count do
      scenarios[name][i] = (i - 1) % step == 0 and line(i, true) or (segs[i].speaker .. ": " .. segs[i].text)
    end
  end
  every("rows of 2, labels kept", 2)
  every("rows of 50, labels kept", 50)
  every("rows of 190, labels kept", 190)
  every("rows of 400, labels kept", 400)
  -- Rows of two segments (a timestamp on every other one) except one long row of LONG_ROW
  -- segments, at the start, in the middle or at the end.
  local function with_long_row(name, first)
    local lines = scenarios[name]
    for i = 1, count do
      local inside = i >= first and i < first + LONG_ROW
      local stamped = inside and i == first or (not inside and (i - 1) % 2 == 0)
      lines[i] = stamped and line(i, true) or (segs[i].speaker .. ": " .. segs[i].text)
    end
  end
  with_long_row("long row first, then rows of 2", 1)
  with_long_row("long row in the middle", math.floor((count - LONG_ROW) / 4) * 2 + 1)
  with_long_row("long row last", count - LONG_ROW + 1)
  -- One row of CHANGED_ROW segments (the first stamped, the labels kept) in which a tenth of
  -- the words of the file differ from the machine's, the rest of the file clean.
  do
    local lines = scenarios["one row of 560, 10% changed"]
    for i = 1, count do
      if i > 1 and i <= CHANGED_ROW then
        local words = {}
        for word in segs[i].text:gmatch("%S+") do
          words[#words + 1] = word
        end
        for k, word in ipairs(words) do
          if math.random() < 0.1 then
            local other
            repeat
              other = draw()
            until other ~= word
            words[k] = other
          end
        end
        lines[i] = segs[i].speaker .. ": " .. table.concat(words, " ")
      else
        lines[i] = line(i, true)
      end
    end
  end
  for i = 1, count do
    scenarios.clean[i] = line(i, true)
    scenarios["relabel every other line"][i] = line(i, true, i % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
    scenarios["merge all but the first"][i] = i == 1 and line(i, true) or segs[i].text
    scenarios["no match"][i] = line(i, true, nil, 0.5 * i)
    scenarios["merged, labels kept"][i] = i == 1 and line(i, true) or (segs[i].speaker .. ": " .. segs[i].text)
    local lines = scenarios["one new reply per row"]
    lines[#lines + 1] = line(i, true)
    lines[#lines + 1] = (i % 2 == 0 and "SPEAKER_00" or "SPEAKER_01") .. ": Mm."
  end
  return rules.machine_segments({ segments = segs }), scenarios
end

local slow = false
for _, vocabulary in ipairs(VOCABULARIES) do
  if not only or only == vocabulary.name then
    math.randomseed(3)
    local machine, scenarios = build(vocabulary.make())
    for _, name in ipairs(names) do
      local lines = scenarios[name]
      local started = os.clock()
      local problems = rules.save_problems(lines, { segments = machine })
      local seconds = os.clock() - started
      local run = rules.last_run or { rows = 0, skipped = 0, work = 0 }
      print(
        string.format(
          "%-8s %-26s %5d lines %7.3f s %5d problems  rows %4d, not judged %4d, work %5.1f M",
          vocabulary.name,
          name,
          #lines,
          seconds,
          #problems,
          run.rows,
          run.skipped,
          run.work / 1e6
        )
      )
      if limit and seconds > limit then
        slow = true
      end
    end
  end
end
os.exit(slow and 1 or 0)

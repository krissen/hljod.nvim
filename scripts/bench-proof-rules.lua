-- Times the save warnings (proof_rules.save_problems) on long synthetic files, so
-- a slow rule shows up before it makes saving feel slow.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-proof-rules.lua [segments=3000] [max_seconds] [vocabulary] [work_limit] [repeats=1] [replies=1000] [scenario]
-- Prints one line per vocabulary and scenario: lines, CPU seconds, problems, the rows of the file
-- (those with more than one line or merged segment are judged, or left out when the save's
-- limit of counted work is spent), the counted work in millions of units, and the seconds it takes
-- to show the problems as diagnostics and to move them when a line is put in above them all. With max_seconds
-- the exit status is 1 when any scenario is slower; it is 1 with or without a limit when a scenario
-- crashes, hangs or gives no result. `vocabulary` is one or more of bench, prose, distinct, yesno,
-- ten with commas between (default: all five). With `repeats` every scenario runs that many times
-- and the lowest time is printed (the counted work does not change), so that other work on the
-- machine does not show as a slow scenario. The work is the units the save counted; a scenario
-- that is meant to run the word diff or the placing of a note must show work above 0 and
-- nothing left out, or it measures nothing.
--
-- After the CPU seconds come the seconds by the wall clock and the load average of the last minute.
-- `scenario` runs only the one with that name.
--
-- Every scenario runs in an nvim of its own, one at a time. In a long process LuaJIT can give up
-- compiling a function for good, and the scenarios after that which compare many words can take two
-- to three times as long (hljod.nvim#57). In a process of its own a scenario is not slowed by those that ran before it.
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
-- must not silence the short ones: only the long row may be left out); one row of 200 segments
-- with the labels kept and a tenth of the words changed (an alignment table and the word diff,
-- which costs the more the fewer different words there are; under the limit with every
-- vocabulary); one row of 300 segments of one speaker with the same changes (no table, only
-- the diff; 3000 segments of one speaker is a row too); and a row of 40 segments of one speaker
-- with a fiftieth of the words changed and a note on a part in corrections.json (the diffs that
-- place the note). Last, transcription marks (hljod#43): a mark on every third word of the file
-- and on every ninth of the machine's, in rows of two and of 50 with the labels kept, in one row of
-- 300 segments of one speaker (up to three word diffs) and in all segments as one row of one
-- speaker; and a row of 100 segments with a run of nothing but a sound after every segment.
local here = debug.getinfo(1, "S").source:sub(2)
package.path = vim.fn.fnamemodify(here, ":p:h:h") .. "/lua/?.lua;" .. package.path
local rules = require("hljod.proof_rules")
-- (An older checkout has no display to time.)
local has_display, diagnostics = pcall(require, "hljod.diagnostics")

local count = tonumber(arg[1]) or 3000
local limit = tonumber(arg[2])
assert((arg[2] or "") == "" or limit, "max_seconds is not a number")
local only = (arg[3] or "") ~= "" and vim.split(arg[3], ",") or nil
rules.work_limit = tonumber(arg[4]) or rules.work_limit
local repeats = tonumber(arg[5]) or 1
local REPLIES = tonumber(arg[6]) or 1000
local only_scenario = arg[7] ~= "" and arg[7] or nil
-- Set for the process that runs one scenario. It exits with SLOW when that took longer than the
-- limit; an error in it gives 1.
local CHILD = "HLJOD_BENCH_CHILD"
local SLOW = 3
-- How long a scenario may take, its files built and all, before it counts as hanging.
local HANGS_MS = 60000 * repeats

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
  "one row of 200, 10% changed",
  "one speaker, row of 300",
  "one speaker, noted part, 40",
  "equal replies at one place",
  "marks, rows of 2",
  "marks, rows of 50",
  "marks, one speaker, 300",
  "marks, one speaker, all",
  "marks, a sound per segment",
  "pauses, rows of 2",
  "pauses, rows of 50",
  "pauses, one speaker, 300",
  "pauses, one speaker, all",
}

-- The segments of the long row that the scenarios above put among rows of two.
local LONG_ROW = 500
local CHANGED_ROW = 200
local ONE_SPEAKER_ROW = 300
local NOTED_ROW = 40
local SOUND_ROW = 100

-- The marks of the last scenarios, put on words in turn.
local MARKS = {
  "*%s*",
  "%s..",
  "%s (2 s)",
  "(%s)",
  "%s=",
  "<skrattar> %s",
  "\226\134\145%s\226\134\145",
  "%s ( )",
  "%s [a b c]",
}

--- `text` as hljod's --write-proof gives it with a pause at every third word: dots in the place of
--- its comma or full stop, from one to four of them after the first in turn.
local function with_pauses(text, from)
  local number = 0
  return (
    text:gsub("%S+", function(word)
      number = number + 1
      return number % 3 == 0 and word:gsub("[.,]+$", "") .. ("."):rep(2 + (number + from) % 4) or word
    end)
  )
end

--- `text` with a mark on every `step`th word, the marks in turn from number `from`.
local function with_marks(text, step, from)
  local words, number = {}, from
  for word in text:gmatch("%S+") do
    if (#words + 1) % step == 0 then
      number = number % #MARKS + 1
      word = MARKS[number]:format(word)
    end
    words[#words + 1] = word
  end
  return table.concat(words, " ")
end

local function build(draw, machine_marks)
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
    if machine_marks then
      segs[i].text = with_marks(segs[i].text, 9, i)
    end
  end

  local function line(i, stamped, label, shift)
    local seg = segs[i]
    local start = seg.start + (shift or 0)
    local stamp = stamped and string.format("[%02d:%05.2f] ", math.floor(start / 60), start % 60) or ""
    return stamp .. (label or seg.speaker) .. ": " .. seg.text
  end

  local scenarios, corrections_of = {}, {}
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
  -- A row of `rows` segments (the first stamped, the others without a timestamp) in which
  -- `change` of the words of the file differ from the machine's, the rest of the file clean.
  -- With `one_speaker` every line has the label of the first, one run; otherwise the labels
  -- are kept. Returns nothing: the lines go to scenarios[name]. A segment that is not the
  -- first keeps its last word, so that the sentence ends where the machine's does.
  local function changed_row(name, rows, change, one_speaker)
    local lines = scenarios[name]
    for i = 1, count do
      if i > 1 and i <= rows then
        local words = {}
        for word in segs[i].text:gmatch("%S+") do
          words[#words + 1] = word
        end
        for k = 1, #words - 1 do
          if math.random() < change then
            local other
            repeat
              other = draw()
            until other ~= words[k]
            words[k] = other
          end
        end
        lines[i] = (one_speaker and segs[1].speaker or segs[i].speaker) .. ": " .. table.concat(words, " ")
      else
        lines[i] = line(i, true, one_speaker and i == 1 and segs[1].speaker or nil)
      end
    end
  end
  changed_row("one row of 200, 10% changed", CHANGED_ROW, 0.1, false)
  changed_row("one speaker, row of 300", ONE_SPEAKER_ROW, 0.1, true)
  changed_row("one speaker, noted part, 40", NOTED_ROW, 0.02, true)
  -- The note: the first three words of the first segment as a part of their own, of the ten
  -- words of that segment, so that the stage that places the notes looks for those words.
  local first_words = {}
  for word in segs[1].text:gmatch("%S+") do
    first_words[#first_words + 1] = word
  end
  corrections_of["one speaker, noted part, 40"] = {
    segments = {
      [string.format("%02d:%02d", math.floor(segs[1].start / 60), math.floor(segs[1].start % 60))] = {
        parts = {
          {
            speaker = segs[1].speaker,
            words = { 0, 10 },
            old = segs[1].text,
            text = table.concat(first_words, " ", 1, 3),
            note = "bench",
          },
        },
      },
    },
  }
  -- REPLIES equal untimed replies after the first segment, all in corrections.json and one of
  -- them with a note, of two speakers in turn: every one of them meets every other at the stage
  -- that places the notes.
  do
    local lines = scenarios["equal replies at one place"]
    local inserts = {}
    local after = string.format("%02d:%02d", math.floor(segs[1].start / 60), math.floor(segs[1].start % 60))
    for i = 1, count do
      -- The first line gets a word more, so that the file is no longer the old text and the
      -- notes have to be placed.
      lines[#lines + 1] = line(i, true) .. (i == 1 and " ändrad" or "")
      if i == 1 then
        for reply = 1, REPLIES do
          lines[#lines + 1] = "SPEAKER_0" .. (reply % 2 + 1) .. ": Mm jo."
          inserts[reply] = { after = after, untimed = true, text = "Mm jo.", note = reply == 1 and "bench" or nil }
        end
      end
    end
    corrections_of["equal replies at one place"] = { insert = inserts }
  end
  for i = 1, count do
    local marked = with_marks(segs[i].text, 3, i)
    local stamp = line(i, true):match("^%[[^%]]*%] ")
    local function marked_line(stamped, label)
      return (stamped and stamp or "") .. (label or segs[i].speaker) .. ": " .. marked
    end
    scenarios["marks, rows of 2"][i] = marked_line(i % 2 == 1)
    scenarios["marks, rows of 50"][i] = marked_line(i % 50 == 1)
    scenarios["marks, one speaker, 300"][i] =
      marked_line(i == 1 or i > ONE_SPEAKER_ROW, i <= ONE_SPEAKER_ROW and segs[1].speaker)
    scenarios["marks, one speaker, all"][i] = marked_line(i == 1, segs[1].speaker)
    local function paused_line(stamped, label)
      return (stamped and stamp or "") .. (label or segs[i].speaker) .. ": " .. with_pauses(segs[i].text, i)
    end
    scenarios["pauses, rows of 2"][i] = paused_line(i % 2 == 1)
    scenarios["pauses, rows of 50"][i] = paused_line(i % 50 == 1)
    scenarios["pauses, one speaker, 300"][i] =
      paused_line(i == 1 or i > ONE_SPEAKER_ROW, i <= ONE_SPEAKER_ROW and segs[1].speaker)
    scenarios["pauses, one speaker, all"][i] = paused_line(i == 1, segs[1].speaker)
    local sounds = scenarios["marks, a sound per segment"]
    sounds[#sounds + 1] = line(i, i == 1 or i > SOUND_ROW)
    if i <= SOUND_ROW then
      sounds[#sounds + 1] = "SPEAKER_02: [skrattar]"
    end
    scenarios.clean[i] = line(i, true)
    scenarios["relabel every other line"][i] = line(i, true, i % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
    scenarios["merge all but the first"][i] = i == 1 and line(i, true) or segs[i].text
    scenarios["no match"][i] = line(i, true, nil, 0.5 * i)
    scenarios["merged, labels kept"][i] = i == 1 and line(i, true) or (segs[i].speaker .. ": " .. segs[i].text)
    local lines = scenarios["one new reply per row"]
    lines[#lines + 1] = line(i, true)
    lines[#lines + 1] = (i % 2 == 0 and "SPEAKER_00" or "SPEAKER_01") .. ": Mm."
  end
  return rules.machine_segments({ segments = segs }), scenarios, corrections_of
end

--- Runs one scenario in this process and prints its line. Returns whether it was over the limit.
local function run_scenario(vocabulary, name)
  math.randomseed(3)
  -- The scenarios with marks have their own transcript, so that the others stay comparable.
  local marked = name:find("^marks") or name:find("^pauses")
  local machine, scenarios, corrections_of = build(vocabulary.make(), marked ~= nil)
  local lines = scenarios[name]
  local corrections = not marked and corrections_of[name] or nil
  local problems, seconds, wall = {}, math.huge, math.huge
  for _ = 1, repeats do
    local started, wall_started = os.clock(), vim.uv.hrtime()
    problems = rules.save_problems(lines, { segments = machine, corrections = corrections })
    seconds = math.min(seconds, os.clock() - started)
    wall = math.min(wall, (vim.uv.hrtime() - wall_started) / 1e9)
  end
  local shown, moved = 0, 0
  if has_display then
    local all = vim.list_extend(vim.deepcopy(problems), rules.unchecked())
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    local started = os.clock()
    diagnostics.show(bufnr, all)
    shown = os.clock() - started
    vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "" })
    started = os.clock()
    diagnostics.follow_text(bufnr)
    moved = os.clock() - started
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end
  local run = rules.last_run or { rows = 0, skipped = 0, work = 0 }
  io.write(
    string.format(
      "%-8s %-26s %5d lines %7.3f s (wall %.3f s, load %.1f) %5d problems  rows %4d, not judged %4d, work %7.3f M, shown %.3f s, moved %.3f s\n",
      vocabulary.name,
      name,
      #lines,
      seconds,
      wall,
      (vim.uv.loadavg()),
      #problems,
      run.rows,
      run.skipped,
      run.work / 1e6,
      shown,
      moved
    )
  )
  return limit ~= nil and seconds > limit
end

--- Runs one scenario in an nvim of its own and passes its line on. Returns whether it gave a
--- result within the limit; what went wrong otherwise is told on stderr.
local function start_scenario(vocabulary, name)
  local command = { vim.v.progpath, "--headless", "--noplugin", "-u", "NONE", "-l", here }
  for _, value in ipairs({ count, limit or "", vocabulary.name, rules.work_limit, repeats, REPLIES, name }) do
    command[#command + 1] = tostring(value)
  end
  -- wait() ends a process that is still running then, with SIGKILL when it ignores SIGTERM, and
  -- gives the exit status 124. The time a machine sleeps counts too.
  local result = vim.system(command, { env = { [CHILD] = "1" }, text = true }):wait(HANGS_MS)
  local line = result.stdout or ""
  io.write(line)
  io.flush()
  local finished = result.signal == 0 and (result.code == 0 or result.code == SLOW)
  if finished and vim.startswith(line, vocabulary.name) then
    if result.code == SLOW then
      io.stderr:write(("%s, %s: over the limit of %s s\n"):format(vocabulary.name, name, limit))
    end
    return result.code == 0
  end
  local why = ("%s, %s: no result%s (exit status %d, signal %d)\n%s\n"):format(
    vocabulary.name,
    name,
    result.code == 124 and (" in %d s"):format(HANGS_MS / 1000) or "",
    result.code,
    result.signal,
    result.stderr or ""
  )
  io.stderr:write(why)
  return false
end

local chosen = {}
for _, vocabulary in ipairs(VOCABULARIES) do
  if not only or vim.tbl_contains(only, vocabulary.name) then
    chosen[#chosen + 1] = vocabulary
  end
end
assert(#chosen == #(only or VOCABULARIES), "unknown vocabulary: " .. tostring(arg[3]))
assert(not only_scenario or vim.tbl_contains(names, only_scenario), "unknown scenario: " .. tostring(only_scenario))

if vim.env[CHILD] then
  os.exit(run_scenario(chosen[1], only_scenario) and SLOW or 0)
end
local passed = true
for _, vocabulary in ipairs(chosen) do
  for _, name in ipairs(only_scenario and { only_scenario } or names) do
    passed = start_scenario(vocabulary, name) and passed
  end
end
os.exit(passed and 0 or 1)

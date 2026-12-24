-- Speaker lines (`o`, `i`, `I` and `p`): the pure half of lua/hljod/speaker.lua, the parser helpers it
-- builds on, the option, and the refusals that happen before any editing. The keys typed into
-- the snippet are in test_speaker_flow.lua (a child Neovim).

local config = require("hljod.config")
local hljod = require("hljod")
local player = require("hljod.player")
local speaker = require("hljod.speaker")

local eq = MiniTest.expect.equality
local helpers = dofile("tests/helpers.lua")

local T = MiniTest.new_set()

-- the option

T["snippet_engine defaults to builtin and is validated like the other options"] = function()
  eq(config.setup({}).snippet_engine, "builtin")
  eq(config.setup({ snippet_engine = "luasnip" }).snippet_engine, "luasnip")
  for _, bad in ipairs({ "vsnip", "", false, 1 }) do
    local ok, err = pcall(config.setup, { snippet_engine = bad })
    eq(ok, false)
    eq(tostring(err):find('snippet_engine must be "builtin" or "luasnip"', 1, true) ~= nil, true)
  end
  config.setup({})
end

-- the suggested speaker

local A, B, C = "SPEAKER_00", "SPEAKER_01", "SPEAKER_02"

local SUGGEST = {
  { "the other of two speakers", { A, B, A }, {}, {}, B },
  { "the other of two speakers, the first one speaking", { A, B, A, A }, {}, {}, B },
  { "the most recent other, not the first one", { B, C, A, A, A }, {}, {}, C },
  { "the most recent other with three speakers", { A, B, C, C }, {}, {}, B },
  { "nobody before: the nearest other after", {}, { A, B }, {}, A },
  { "only the current before: the nearest other after", { A }, { A, A, C, B }, {}, C },
  { "a speaker known only from the clip's files", { A, A }, { A }, { A, B }, B },
  { "the files' speakers come in their own order", { A }, {}, { C, B }, C },
  { "after comes before the files", { A }, { C }, { B }, C },
  { "one speaker: the next free number", { A }, {}, {}, B },
  { "one speaker, lowest free number", { "SPEAKER_01" }, {}, {}, A },
  { "one speaker with three digits", { "SPEAKER_003" }, {}, {}, "SPEAKER_000" },
  { "one speaker with one digit", { "SPEAKER_0" }, {}, {}, "SPEAKER_1" },
  { "one named speaker", { "Anna" }, {}, {}, A },
  { "one named speaker repeated", { "Anna", "Anna" }, { "Anna" }, { "Anna" }, A },
  { "nobody at all", {}, {}, {}, A },
  { "nobody in the file, one in the files", {}, {}, { "Eva" }, "Eva" },
  { "named speakers swap", { "Anna", "Eva", "Anna" }, {}, {}, "Eva" },
}
for _, case in ipairs(SUGGEST) do
  T["suggest: " .. case[1]] = function()
    eq(speaker.suggest(case[2], case[3], case[4]), case[5])
  end
end

T["suggest does not change what it is given"] = function()
  local before, after, others = { A, B }, { C }, { "Eva" }
  speaker.suggest(before, after, others)
  eq({ before, after, others }, { { A, B }, { C }, { "Eva" } })
end

-- the lines that speak

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "SPEAKER_01: Hej.",
  "fortsättning utan etikett",
  "[00:05.00] Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

T["sequence: every line of a segment has the speaker in force there"] = function()
  local entries = speaker.sequence(LINES)
  local flat = {}
  for _, entry in ipairs(entries) do
    flat[#flat + 1] = entry.lnum .. ":" .. entry.speaker
  end
  -- Line 4 has no label and nothing to look up: the speaker before it.
  eq(flat, { "1:SPEAKER_00", "2:SPEAKER_01", "3:SPEAKER_01", "4:SPEAKER_01", "5:SPEAKER_00" })
end

T["sequence: a timestamped line without a label has the transcript's speaker for its start"] = function()
  local machine = {
    { start = 0.0, speaker = "SPEAKER_00" },
    { start = 5.004, speaker = "SPEAKER_02" },
    { start = 10.0, speaker = "UNKNOWN" },
  }
  local flat = {}
  for _, entry in ipairs(speaker.sequence(LINES, machine)) do
    flat[#flat + 1] = entry.lnum .. ":" .. entry.speaker
  end
  eq(flat, { "1:SPEAKER_00", "2:SPEAKER_01", "3:SPEAKER_01", "4:SPEAKER_02", "5:SPEAKER_00" })
  -- The start must match within hljod's tolerance.
  machine[2].start = 5.02
  flat = {}
  for _, entry in ipairs(speaker.sequence(LINES, machine)) do
    flat[#flat + 1] = entry.speaker
  end
  eq(flat[4], "SPEAKER_01")
end

T["sequence: a line without a label before any speaker has none"] = function()
  local entries = speaker.sequence({ "[00:00.00] Hej.", "[00:05.00] SPEAKER_00: Tack." })
  eq({ entries[1].speaker, entries[2].speaker }, { "", "SPEAKER_00" })
  -- Such a line does not count as anybody having spoken.
  local before, after = speaker.around(entries, 1)
  eq({ before, after }, { {}, { "SPEAKER_00" } })
end

T["sequence: orphan, blank and empty-label lines are not lines of a segment"] = function()
  local entries = speaker.sequence({ "orphan", "", "[00:00.00] SPEAKER_00: Hej.", "", "SPEAKER_01:" })
  eq(#entries, 1)
  eq(entries[1].lnum, 3)
end

T["known_elsewhere: the transcript's speakers in order, then the corrections' names sorted"] = function()
  local ctx = {
    segments = {
      { speaker = "SPEAKER_01" },
      { speaker = "SPEAKER_00" },
      { speaker = "UNKNOWN" },
      { speaker = "SPEAKER_01" },
    },
    corrections = { speakers = { SPEAKER_03 = "Eva", SPEAKER_00 = "Anna", SPEAKER_02 = "Olof" } },
  }
  eq(speaker.known_elsewhere(ctx), { "SPEAKER_01", "SPEAKER_00", "SPEAKER_02", "SPEAKER_03" })
  eq(speaker.known_elsewhere(nil), {})
  eq(speaker.known_elsewhere({ corrections = { speakers = "not a table" } }), {})
end

-- the snippet

T["snippet_body: the number is the first field, the stop is after the colon and space"] = function()
  eq(speaker.snippet_body("SPEAKER_07"), "SPEAKER_${1:07}: $0")
  eq(speaker.snippet_body("SPEAKER_003"), "SPEAKER_${1:003}: $0")
end

T["snippet_body: an interjection has a stop for the reply and a line for the moved text"] = function()
  eq(speaker.snippet_body("SPEAKER_00", "SPEAKER_01"), "SPEAKER_${1:00}: $2\nSPEAKER_01: $0")
  -- The label of the moved text is plain text, not a field of the first one.
  eq(speaker.snippet_body("Anna", "Bo$}\\"), "${1:Anna}: $2\nBo\\$\\}\\\\: $0")
  -- With no label to write the last stop is the start of the line.
  eq(speaker.snippet_body("SPEAKER_00", false), "SPEAKER_${1:00}: $2\n$0")
end

T["snippet_body: any other speaker is the whole field, with $, } and \\ escaped"] = function()
  eq(speaker.snippet_body("Anna"), "${1:Anna}: $0")
  eq(speaker.snippet_body("A$B}C\\D"), "${1:A\\$B\\}C\\\\D}: $0")
  eq(speaker.snippet_body("Åsa (intervjuare)"), "${1:Åsa (intervjuare)}: $0")
end

-- the plan for a new reply

T["suggest: UNKNOWN is never suggested, wherever it is"] = function()
  eq(speaker.suggest({ "UNKNOWN", "SPEAKER_00" }, {}, {}), "SPEAKER_01")
  eq(speaker.suggest({ "SPEAKER_00", "UNKNOWN" }, { "UNKNOWN" }, { "UNKNOWN" }), "SPEAKER_00")
  eq(speaker.suggest({ "SPEAKER_00" }, { "UNKNOWN", "SPEAKER_01" }, {}), "SPEAKER_01")
  eq(speaker.suggest({ "SPEAKER_00" }, {}, { "UNKNOWN" }), "SPEAKER_01")
end

T["plan_reply: a reply below the cursor line, whatever the column"] = function()
  local plan = speaker.plan_reply(LINES, 1)
  eq({ plan.kind, plan.lnum, plan.label }, { "reply", 1, "SPEAKER_01" })
  -- The speaker in force on a line without a label is the one above it.
  eq(speaker.plan_reply(LINES, 3).label, "SPEAKER_00")
  eq(speaker.plan_reply(LINES, 5).label, "SPEAKER_01")
end

T["plan_reply: a lone speaker gets the next free number, and the clip's files are used"] = function()
  local lone = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Hej igen." }
  eq(speaker.plan_reply(lone, 2).label, "SPEAKER_01")
  eq(
    speaker.plan_reply(lone, 2, { segments = { { speaker = "SPEAKER_00" }, { speaker = "SPEAKER_04" } } }).label,
    "SPEAKER_04"
  )
  eq(speaker.plan_reply({}, 1).label, "SPEAKER_00")
  eq(speaker.plan_reply({ "[00:00.00] Anna: Hej." }, 1).label, "SPEAKER_00")
end

-- the plan for a split

local LINE = LINES[1]

--- The two halves a plan gives for a line.
local function halves(line, plan)
  return { line:sub(1, plan.cut), line:sub(plan.first + 1) }
end

local function split_at(lines, lnum, needle, plus)
  local col = lines[lnum]:find(needle, 1, true) - 1 + (plus or 0)
  return speaker.plan_split(lines, lnum, col)
end

T["plan_split: the word under the cursor and what follows move"] = function()
  local expected = { "[00:00.00] SPEAKER_00: Hej och välkommen.", "Jag heter Anna." }
  eq(halves(LINE, split_at({ LINE }, 1, "Jag")), expected)
  eq(halves(LINE, split_at({ LINE }, 1, "Jag", 1)), expected)
  eq(halves(LINE, split_at({ LINE }, 1, "Jag", 2)), expected)
  eq(halves(LINE, split_at({ LINE }, 1, "heter")), { "[00:00.00] SPEAKER_00: Hej och välkommen. Jag", "heter Anna." })
  eq(
    halves(LINE, split_at({ LINE }, 1, "Anna.", 4)),
    { "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter", "Anna." }
  )
end

T["plan_split: on a space it is the next word that moves"] = function()
  local expected = { "[00:00.00] SPEAKER_00: Hej och välkommen.", "Jag heter Anna." }
  eq(halves(LINE, split_at({ LINE }, 1, " Jag")), expected)
  eq(halves(LINE, split_at({ LINE }, 1, "välkommen. Jag", #"välkommen.")), expected)
end

T["plan_split: the spaces at the cut go, however many, and nothing else changes"] = function()
  local line = "[00:00.00] SPEAKER_00: Hej  \t och   Jag   heter Anna. "
  local plan = split_at({ line }, 1, "Jag")
  eq(halves(line, plan), { "[00:00.00] SPEAKER_00: Hej  \t och", "Jag   heter Anna. " })
  -- On any of the spaces before the word.
  for plus = -3, -1 do
    eq(halves(line, split_at({ line }, 1, "Jag", plus)), { "[00:00.00] SPEAKER_00: Hej  \t och", "Jag   heter Anna. " })
  end
end

T["plan_split: Unicode spaces count as spaces and every other byte is kept"] = function()
  local nbsp, ideo = "\194\160", "\227\128\128"
  local line = "[00:00.00]" .. nbsp .. "SPEAKER_00:" .. ideo .. "“Hej” och" .. nbsp .. "«du» där" .. ideo
  local plan = split_at({ line }, 1, "«du»")
  eq(halves(line, plan), { "[00:00.00]" .. nbsp .. "SPEAKER_00:" .. ideo .. "“Hej” och", "«du» där" .. ideo })
  -- On the no-break space itself (its first byte): the word after it moves.
  eq(halves(line, split_at({ line }, 1, nbsp .. "«du»")), halves(line, plan))
  -- In the middle of the multibyte quotation mark, as the cursor sits on its first byte.
  eq(halves(line, split_at({ line }, 1, "«du»", 0)), halves(line, plan))
end

T["plan_split: the first word, the label and the timestamp refuse, and say why"] = function()
  local function reason(col)
    return speaker.plan_split({ LINE }, 1, col).reason
  end
  local first = LINE:find("Hej", 1, true) - 1
  eq(reason(first):find("first word", 1, true) ~= nil, true)
  eq(reason(first + 2):find("first word", 1, true) ~= nil, true)
  for _, col in ipairs({ 0, 5, 10, 11, 14, 21, 22 }) do
    eq(reason(col):find("timestamp or the label", 1, true) ~= nil, true, { fail_reason = "column " .. col })
  end
  -- The spaces after a label are the label's; on the spaces before the first word of a line
  -- without one, the first word is the next word.
  eq(
    speaker.plan_split({ "[00:00.00] SPEAKER_00: x", "SPEAKER_01:   Hej du" }, 2, 12).reason:find("label", 1, true)
      ~= nil,
    true
  )
  local indented = { "[00:00.00] SPEAKER_00: x", "   Hej du" }
  eq(speaker.plan_split(indented, 2, 1).reason:find("first word", 1, true) ~= nil, true)
  eq(halves(indented[2], speaker.plan_split(indented, 2, 7)), { "   Hej", "du" })
end

T["plan_split: nothing follows at the end of the line or on trailing spaces"] = function()
  local line = "[00:00.00] SPEAKER_00: Hej och  "
  eq(speaker.plan_split({ line }, 1, #line - 1).reason, "nothing follows the cursor on this line")
  eq(speaker.plan_split({ line }, 1, #line - 4).reason == nil, true)
  local empty = "[00:00.00] SPEAKER_00: "
  eq(speaker.plan_split({ empty }, 1, #empty - 1).reason ~= nil, true)
end

T["plan_split: a line without a label, and continuation lines with and without one"] = function()
  local lines = {
    "[00:00.00] Hej och välkommen.",
    "SPEAKER_01: Ja visst, det går bra.",
    "och så vidare till slut",
    "[00:05.00] SPEAKER_00: Nästa.",
  }
  eq(halves(lines[1], split_at(lines, 1, "välkommen")), { "[00:00.00] Hej och", "välkommen." })
  eq(halves(lines[2], split_at(lines, 2, "det")), { "SPEAKER_01: Ja visst,", "det går bra." })
  eq(speaker.plan_split(lines, 2, 3).reason:find("timestamp or the label", 1, true) ~= nil, true)
  eq(halves(lines[3], split_at(lines, 3, "vidare")), { "och så", "vidare till slut" })
  eq(speaker.plan_split(lines, 3, 0).reason:find("first word", 1, true) ~= nil, true)
end

T["plan_split: a line that is not a transcript line has nothing to split"] = function()
  local lines = { "orphan text here", "", "[00:00.00] SPEAKER_00: Hej och du.", "", "SPEAKER_01:" }
  for _, lnum in ipairs({ 1, 2, 4, 5 }) do
    eq(speaker.plan_split(lines, lnum, 0).reason, "this line has no transcript text to split")
  end
end

T["plan_split: the suggestion is the other speaker, also on a line without a label"] = function()
  local lines =
    { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack så mycket.", "fortsättning på raden här" }
  eq(split_at(lines, 2, "så").label, "SPEAKER_00")
  eq(split_at(lines, 3, "på").label, "SPEAKER_00")
  eq(split_at({ "[00:00.00] SPEAKER_00: Hej och du." }, 1, "du").label, "SPEAKER_01")
end

-- the plan for an interjection

local TURN = {
  "[00:00.00] SPEAKER_00: Hej.",
  "[00:05.00] SPEAKER_01: bla bla bla",
  "[00:10.00] SPEAKER_00: Tack.",
}

T["plan_interject: cut as a split, the reply for the other speaker, the moved text with the line's own label"] = function()
  local plan = speaker.plan_interject(TURN, 2, #"[00:05.00] SPEAKER_01: bla ")
  eq(plan.kind, "interject")
  eq(halves(TURN[2], plan), { "[00:05.00] SPEAKER_01: bla", "bla bla" })
  eq({ plan.label, plan.own }, { "SPEAKER_00", "SPEAKER_01" })
  -- The moved text carries on the speaker of the line, so the line below keeps its own by itself.
  eq(plan.below, nil)
  local split = speaker.plan_split(TURN, 2, #"[00:05.00] SPEAKER_01: bla ")
  eq({ plan.cut, plan.first, plan.lnum }, { split.cut, split.first, split.lnum })
end

T["plan_interject: refuses where a split does, with the same reason"] = function()
  for col = 0, #TURN[2] do
    local split = speaker.plan_split(TURN, 2, col)
    eq(speaker.plan_interject(TURN, 2, col).reason, split.reason, { fail_reason = "column " .. col })
  end
  eq(speaker.plan_interject({ "", "x" }, 1, 0).reason, "this line has no transcript text to split")
end

T["plan_interject: the label of the moved text is the line's speaker on an untimed line and a continuation"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: bla bla bla", "och sen mer text" }
  eq(speaker.plan_interject(lines, 2, #"SPEAKER_01: bla ").own, "SPEAKER_01")
  eq(speaker.plan_interject(lines, 3, #"och sen ").own, "SPEAKER_01")
end

T["plan_interject: a speaker that is only a guess is not written, and the lines below are as for a split"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] bla bla bla", "Och sen fortsatte jag." }
  local plan = speaker.plan_interject(lines, 2, #"[00:05.00] bla ")
  eq(plan.own, false)
  eq(plan.label, "SPEAKER_01")
  eq(plan.below, { lnum = 3 })
  -- With the transcript's speaker for the segment it is a fact.
  local ctx = { segments = { { start = 5, speaker = "SPEAKER_01" } } }
  eq(speaker.plan_interject(lines, 2, #"[00:05.00] bla ", ctx).own, "SPEAKER_01")
  -- UNKNOWN is none.
  ctx = { segments = { { start = 5, speaker = "UNKNOWN" } } }
  eq(speaker.plan_interject(lines, 2, #"[00:05.00] bla ", ctx).own, false)
end

T["plan_interject: the transcript's speaker, when it is no SPEAKER_nn, is written as the reader knows it from the clip"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] bla bla bla" }
  local ctx = { segments = { { start = 5, speaker = "Zed" } } }
  eq(speaker.plan_interject(lines, 2, #"[00:05.00] bla ", ctx).own, "Zed")
end

-- the plan for a switch

T["plan_switch: the label is replaced where it is and written where there is none"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] Tack.", "SPEAKER_01: Ja.", "och mer." }
  local function edit(lnum)
    local plan = speaker.plan_switch(lines, lnum)
    return { lines[lnum]:sub(1, plan.from), plan.label, lines[lnum]:sub(plan.to + 1) }
  end
  eq(edit(1), { "[00:00.00] ", "SPEAKER_01", ": Hej." })
  -- Without a label the label is put in front of the text, which keeps its own bytes; the speaker
  -- it has is the one before it (a guess), so the other one is next.
  eq(edit(2), { "[00:05.00] ", "SPEAKER_01", "Tack." })
  eq(edit(3), { "", "SPEAKER_00", ": Ja." })
  eq(edit(4), { "", "SPEAKER_00", "och mer." })
  -- A plain line that is text of the speaker above has that speaker now, so the other one is next.
  eq(speaker.plan_switch(lines, 4).current, "SPEAKER_01")
end

T["plan_switch: an empty label is a label: its separator is kept, none is written twice"] = function()
  local function finished(line, lnum)
    local plan = speaker.plan_switch({ "[00:00.00] SPEAKER_00: Hej.", line }, lnum or 2)
    return plan.finished[lnum or 2], plan.separator
  end
  eq({ finished("[00:12.34] : She said: yes, really") }, { "[00:12.34] SPEAKER_01: She said: yes, really", false })
  eq({ finished("[00:12.34] : Hej") }, { "[00:12.34] SPEAKER_01: Hej", false })
  -- The separator the line has, whatever its spaces.
  eq({ finished("[00:12.34]   :   Hej") }, { "[00:12.34]   SPEAKER_01:   Hej", false })
  eq({ finished("[00:12.34]\194\160:\194\160Hej") }, { "[00:12.34]\194\160SPEAKER_01:\194\160Hej", false })
  -- No label at all: the label and its separator are written, in front of the text.
  eq({ finished("[00:12.34] Hej") }, { "[00:12.34] SPEAKER_01: Hej", true })
  eq({ finished("[00:12.34]   Hej") }, { "[00:12.34]   SPEAKER_01: Hej", true })
  -- With a BOM on the first line.
  local plan = speaker.plan_switch({ "\239\187\191[00:00.00] : Hej.", "[00:05.00] SPEAKER_01: Tack." }, 1)
  eq(plan.finished[1], "\239\187\191[00:00.00] " .. plan.label .. ": Hej.")
end

T["plan_switch: a label in front of a line with Unicode spaces and a BOM keeps every other byte"] = function()
  local line = "\239\187\191[00:00.00]\194\160SPEAKER_00: Hej\194\160du."
  local plan = speaker.plan_switch({ line, "[00:05.00] SPEAKER_01: Tack." }, 1)
  eq(line:sub(plan.from + 1, plan.to), "SPEAKER_00")
end

T["plan_switch: the lines below that followed the cursor line keep their speaker, as a label"] = function()
  local lines = {
    "[00:00.00] SPEAKER_00: Hej.",
    "[00:05.00] SPEAKER_01: Tack.",
    "Och mer.",
    "Och mer.",
    "[00:10.00] SPEAKER_00: Ja.",
  }
  local plan = speaker.plan_switch(lines, 2)
  -- One label is enough: the line after it follows it.
  eq(plan.writes, { [3] = "SPEAKER_01" })
  eq(plan.guessed, {})
  -- Switching the first plain line gives the one after it its own speaker.
  eq(speaker.plan_switch(lines, 3).writes, { [4] = "SPEAKER_01" })
end

T["plan_switch: a speaker that is only a guess is not written, however many presses"] = function()
  local lines = {
    "[00:00.00] SPEAKER_02: Hej.",
    "[00:05.00] SPEAKER_00: Tack.",
    "[00:10.00] Ja.",
    "och mer.",
    "[00:20.00] SPEAKER_01: Nej.",
  }
  local first = speaker.plan_switch(lines, 3)
  eq({ first.label, first.writes, first.guessed }, { "SPEAKER_01", {}, { 4 } })
  -- The second press starts from the lines of the first, judged against the lines before it.
  local second = speaker.plan_switch(first.finished, 3, nil, { lines = lines, known = first.known })
  eq({ second.label, second.writes, second.guessed }, { "SPEAKER_02", {}, { 4 } })
end

T["plan_switch: a name that only the cursor line has is refused, with the lines named"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] Eva: Ja.", "[00:20.00] SPEAKER_00: Tack.", "Eva: Precis." }
  local plan = speaker.plan_switch(lines, 2)
  eq(plan.kind, nil)
  eq(
    plan.reason:find("line 4 would become text of the speaker above", 1, true) ~= nil,
    true,
    { fail_reason = plan.reason }
  )
  eq(plan.reason:find("Eva is known to the reader only from this line", 1, true) ~= nil, true)
  -- With the name on another timestamped line, in the transcript or in corrections.json it is known.
  local more = vim.list_extend(vim.list_slice(lines), { "[00:30.00] Eva: Nej." })
  eq(speaker.plan_switch(more, 2).kind, "switch")
  local ctx = { segments = { { start = 10, speaker = "Eva" } } }
  eq(speaker.plan_switch(lines, 2, ctx).kind, "switch")
  ctx = { segments = {}, corrections = { speakers = { Eva = "Eva" } } }
  eq(speaker.plan_switch(lines, 2, ctx).kind, "switch")
end

T["plan_switch: no speaker to change, and the reason"] = function()
  local function reason(lines, lnum)
    return speaker.plan_switch(lines, lnum).reason
  end
  eq(
    reason({ "[00:00.00] SPEAKER_00: Hej.", "", "[00:05.00] SPEAKER_01: Tack." }, 2):find("no transcript text") ~= nil,
    true
  )
  eq(reason({ "Rubrik", "[00:00.00] SPEAKER_00: Hej." }, 1):find("no transcript text") ~= nil, true)
  eq(reason({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01:" }, 2):find("empty label") ~= nil, true)
  eq(reason({ "[00:00.00] SPEAKER_00: Hej.", "[00:0x.00] SPEAKER_01: Tack." }, 2):find("does not parse") ~= nil, true)
  eq(reason({ "[00:00.00] SPEAKER_00: Hej.", "[00:05.00]Tack." }, 2):find("does not parse") ~= nil, true)
end

T["next_speaker: sorted by number then name, round again, UNKNOWN never, the remembered ones count"] = function()
  local lines = { "[00:00.00] SPEAKER_02: a", "[00:05.00] SPEAKER_10: b", "[00:10.00] SPEAKER_01: c" }
  local function next_of(current, remembered)
    return (speaker.next_speaker(lines, current, {}, {}, nil, remembered))
  end
  eq(next_of("SPEAKER_01"), "SPEAKER_02")
  eq(next_of("SPEAKER_02"), "SPEAKER_10")
  eq(next_of("SPEAKER_10"), "SPEAKER_01")
  eq(next_of("SPEAKER_01", { "SPEAKER_00" }), "SPEAKER_02")
  eq(next_of("SPEAKER_10", { "SPEAKER_00" }), "SPEAKER_00")
  local ctx = { segments = { { speaker = "UNKNOWN" }, { speaker = "Bo" } } }
  eq((speaker.next_speaker(lines, "SPEAKER_10", {}, {}, ctx)), "Bo")
  eq((speaker.next_speaker(lines, "Bo", {}, {}, ctx)), "SPEAKER_01")
  -- Nobody to pick from: the next free SPEAKER_nn.
  eq((speaker.next_speaker({ "[00:00.00] SPEAKER_00: a" }, "SPEAKER_00", { "SPEAKER_00" }, {}, nil)), "SPEAKER_01")
end

-- refusals before any editing

---@type string?
local fixture_dir = nil
local counter = 0
local messages = nil
local real_notify = vim.notify

local function open_buffer(lines)
  counter = counter + 1
  fixture_dir = fixture_dir or helpers.fixture_dir("speaker")
  local stem = string.format("%s/clip%d", fixture_dir, counter)
  vim.fn.writefile({ "not audio" }, stem .. ".mp3")
  vim.fn.writefile(lines, stem .. "_proof.txt")
  vim.cmd.edit(vim.fn.fnameescape(stem .. "_proof.txt"))
  local bufnr = vim.api.nvim_get_current_buf()
  return bufnr, player.get_session_for_buffer(bufnr) or player.attach_buffer(bufnr)
end

local W = MiniTest.new_set({
  hooks = {
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false })
      messages = {}
      vim.notify = function(message, level)
        messages[#messages + 1] = { message = message, level = level }
      end
    end,
    post_case = function()
      vim.notify = real_notify
      vim.cmd("silent! %bwipeout!")
    end,
  },
})
T["refusals"] = W

W["a buffer that is not modifiable: a notice, no error, no change, no insert mode"] = function()
  local bufnr = open_buffer(LINES)
  vim.bo[bufnr].modifiable = false
  vim.api.nvim_win_set_cursor(0, { 1, 30 })
  eq(speaker.new_reply(bufnr), nil)
  eq(speaker.split(bufnr), nil)
  eq(speaker.interject(bufnr), nil)
  eq(speaker.switch(bufnr), nil)
  eq(#messages, 4)
  eq(messages[1].message:find("not modifiable", 1, true) ~= nil, true)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), LINES)
  eq(vim.fn.mode(), "n")
  eq(speaker.active(bufnr), false)
end

W["a split that cannot be made gives its notice and changes nothing"] = function()
  local bufnr = open_buffer(LINES)
  vim.api.nvim_win_set_cursor(0, { 1, 3 })
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  eq(speaker.split(bufnr), nil)
  eq(#messages, 1)
  eq(messages[1].message:find("timestamp or the label", 1, true) ~= nil, true)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), LINES)
  eq(vim.api.nvim_buf_get_changedtick(bufnr), tick)
  eq(vim.fn.mode(), "n")
end

W["the keys and the commands exist"] = function()
  local bufnr = open_buffer(LINES)
  local effective = require("hljod.keys").effective()
  eq(effective.speaker_reply, "<localleader>o")
  eq(effective.speaker_interject, "<localleader>i")
  eq(effective.speaker_split, "<localleader>I")
  eq(effective.speaker_switch, "<localleader>p")
  for _, name in ipairs({ "HljodSpeakerReply", "HljodSpeakerInterject", "HljodSpeakerSplit", "HljodSpeakerSwitch" }) do
    eq(vim.fn.exists(":" .. name), 2)
  end
  local mapped = {}
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    mapped[map.desc or ""] = true
  end
  eq(mapped["hljod: new reply below this line (other speaker)"], true)
  eq(mapped["hljod: put a reply of the other speaker in at the cursor word (the rest keeps its speaker)"], true)
  eq(mapped["hljod: split the line here; the rest is the other speaker's"], true)
  eq(mapped["hljod: change the speaker of this line"], true)
  -- Both are listed in the help.
  local help = table.concat(require("hljod.help").lines(), "\n")
  eq(help:find("<localleader>o", 1, true) ~= nil and help:find("<localleader>I", 1, true) ~= nil, true)
  -- A command refuses like the key does.
  vim.bo[bufnr].modifiable = false
  vim.cmd("HljodSpeakerReply")
  vim.cmd("HljodSpeakerInterject")
  vim.cmd("HljodSpeakerSplit")
  vim.cmd("HljodSpeakerSwitch")
  eq(#messages, 4)
end

-- the judgement of a line the key wrote (the notice at the end of insert mode)

T["judge: a label the reader knows, a timestamp, or a blank line is left alone"] = function()
  local base = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] Eva: Tack." }
  local function judge(line, labels)
    return speaker.judge({ base[1], line, base[2] }, 2, labels)
  end
  eq(judge("SPEAKER_01: ", nil), nil)
  eq(judge("SPEAKER_01:", nil), nil)
  eq(judge("SPEAKER_7: Mm.", nil), nil)
  -- A name on a timestamped line of the buffer, or one of the clip's, counts.
  eq(judge("Eva: Mm.", nil), nil)
  eq(judge("Zed: Mm.", { Zed = true }), nil)
  eq(judge("[00:03.00] SPEAKER_01: Mm.", nil), nil)
  eq(judge("", nil), nil)
  eq(judge("   ", nil), nil)
  eq(speaker.judge({ "x" }, 5, nil), nil)
end

T["judge: any other label is text of the speaker above"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "", "[00:05.00] SPEAKER_00: Tack." }
  local function judge(line, labels)
    lines[2] = line
    return speaker.judge(lines, 2, labels)
  end
  eq(judge("SPEAKER_Zed: Mm."), { lnum = 2, kind = "unknown", name = "SPEAKER_Zed" })
  eq(judge("Zed: Mm."), { lnum = 2, kind = "unknown", name = "Zed" })
  eq(judge("Zed: "), { lnum = 2, kind = "unknown", name = "Zed" })
  -- Colon or space removed: no "label: " at the start.
  eq(judge("SPEAKER_01:Mm."), { lnum = 2, kind = "missing" })
  eq(judge("SPEAKER_01 Mm."), { lnum = 2, kind = "missing" })
  eq(judge("SPEAKER_01Mm."), { lnum = 2, kind = "missing" })
  eq(judge(": Mm."), { lnum = 2, kind = "missing" })
  -- A name only the clip's files know is unknown without them.
  eq(judge("Zed: Mm.", { Zed = true }), nil)
end

T["notice: says the line, what happens and what to do, with or without a clip"] = function()
  local unknown = { lnum = 7, kind = "unknown", name = "Zed" }
  local missing = { lnum = 7, kind = "missing" }
  local with_clip = speaker.notice(unknown, true)
  eq(with_clip:find("line 7", 1, true) ~= nil, true)
  eq(with_clip:find('"Zed"', 1, true) ~= nil, true)
  eq(with_clip:find("read as text of the speaker above", 1, true) ~= nil, true)
  eq(with_clip:find("SPEAKER_nn", 1, true) ~= nil, true)
  eq(with_clip:find('"speakers" in corrections.json', 1, true) ~= nil, true)
  -- No clip, no corrections.json to point to.
  local without = speaker.notice(unknown, false)
  eq(without:find("corrections.json", 1, true), nil)
  eq(without:find("SPEAKER_nn", 1, true) ~= nil, true)
  local gone = speaker.notice(missing, true)
  eq(gone:find("line 7 does not start with a speaker label", 1, true) ~= nil, true)
  eq(gone:find("Start the line with SPEAKER_nn", 1, true) ~= nil, true)
end

-- the speaker of the line below, and the width of a typed number

T["below_of: an unlabelled continuation gets the speaker it has now"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "Och sen.", "[00:05.00] SPEAKER_01: Tack." }
  eq(speaker.below_of(lines, 1, nil), { lnum = 2, label = "SPEAKER_00" })
  -- Blank lines are skipped, as the reader skips them.
  eq(speaker.below_of({ lines[1], "", "  ", lines[2], lines[3] }, 1, nil), { lnum = 4, label = "SPEAKER_00" })
  -- A timestamped line, a labelled line and the end of the file need nothing.
  eq(speaker.below_of(lines, 2, nil), nil)
  eq(speaker.below_of({ lines[1], "SPEAKER_01: Svar.", lines[2] }, 1, nil), nil)
  eq(speaker.below_of({ lines[1] }, 1, nil), nil)
  -- A line the reader reports as unreadable is never changed, and nothing further down is looked
  -- at: all three shapes of a timestamp that does not parse.
  for _, broken in ipairs({ "[00:0x.00] Hej", "[00:05,00] SPEAKER_01: Hej", "[00:05.00]Hej" }) do
    eq(speaker.below_of({ lines[1], broken, "Och sen." }, 1, nil), nil)
  end
  -- An empty label is skipped by the reader, so the line after it is the one.
  eq(speaker.below_of({ lines[1], "SPEAKER_01: ", "Och sen." }, 1, nil), { lnum = 3, label = "SPEAKER_00" })
end

T["sequence: says where each speaker comes from"] = function()
  local lines =
    { "[00:00.00] SPEAKER_00: Hej.", "Och sen.", "[00:05.00] Tack.", "Mer.", "[00:10.00] Nej.", "SPEAKER_01: Ja." }
  local machine = { { start = 5, speaker = "SPEAKER_02" } }
  local sources = {}
  for _, entry in ipairs(speaker.sequence(lines, machine)) do
    sources[#sources + 1] = entry.speaker .. "/" .. entry.source
  end
  eq(sources, {
    "SPEAKER_00/label",
    "SPEAKER_00/label",
    "SPEAKER_02/transcript",
    "SPEAKER_02/transcript",
    "SPEAKER_02/carried",
    "SPEAKER_01/label",
  })
  eq(speaker.sequence({ "[00:00.00] Hej." })[1], { lnum = 1, speaker = "", source = "carried" })
end

T["below_of: the speaker in force may come from the transcript, or be unknown"] = function()
  local lines = { "[00:00.00] Hej.", "Och sen." }
  local machine = { { start = 0, speaker = "Eva", text = "Hej." } }
  -- Eva is a speaker of the clip: the reader knows her as a label.
  eq(speaker.below_of(lines, 1, { segments = machine }), { lnum = 2, label = "Eva" })
  -- Nobody is known: nothing to write.
  eq(speaker.below_of(lines, 1, nil), { lnum = 2 })
  -- The speaker of the segment before is a guess, never written.
  eq(speaker.below_of({ "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] Tack.", "Och sen." }, 2, nil), { lnum = 3 })
  eq(
    speaker.below_of(
      { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] Tack.", "Och sen." },
      2,
      { segments = { { start = 0, speaker = "UNKNOWN" }, { start = 5, speaker = "UNKNOWN" } } }
    ),
    { lnum = 3 }
  )
  -- A name on a timestamped line of the buffer is a label of the reader.
  eq(speaker.below_of({ "[00:00.00] x: Hej.", "Och sen." }, 1, nil), { lnum = 2, label = "x" })
end

T["normalise_label: known, same value, or padded, never shortened"] = function()
  local known = { SPEAKER_00 = true, SPEAKER_01 = true, Eva = true }
  eq(speaker.normalise_label("SPEAKER_1", known, 2), "SPEAKER_01")
  eq(speaker.normalise_label("SPEAKER_01", known, 2), nil)
  eq(speaker.normalise_label("SPEAKER_3", known, 2), "SPEAKER_03")
  eq(speaker.normalise_label("SPEAKER_03", known, 2), nil)
  eq(speaker.normalise_label("SPEAKER_007", known, 2), nil)
  eq(speaker.normalise_label("SPEAKER_7", known, 3), "SPEAKER_007")
  eq(speaker.normalise_label("SPEAKER_0", known, 2), "SPEAKER_00")
  eq(speaker.normalise_label("Eva", known, 2), nil)
  eq(speaker.normalise_label("SPEAKER_Zed", known, 2), nil)
  -- A known label of another width but the same value wins over padding.
  eq(speaker.normalise_label("SPEAKER_12", { SPEAKER_012 = true }, 2), "SPEAKER_012")
end

-- which speakers exist

T["speakers_in: untimed lines, empty labels and the clip count, the excluded line does not"] = function()
  local parser = require("hljod.parser")
  local lines = {
    "[00:00.00] SPEAKER_00: Hej.",
    "SPEAKER_1: Okej.",
    "[00:05.00] Eva: Tja.",
    "SPEAKER_2: ",
    "Och mer.",
  }
  local got = parser.speakers_in(lines, { Zed = true })
  eq(got, { SPEAKER_00 = true, SPEAKER_1 = true, Eva = true, SPEAKER_2 = true, Zed = true })
  -- Line 2 does not vouch for its own label.
  eq(parser.speakers_in(lines, nil, 2).SPEAKER_1, nil)
  eq(parser.speakers_in(lines, nil, 4).SPEAKER_2, nil)
end

T["suggest: the next free number is never one that an untimed line has"] = function()
  -- Another speaker on an untimed line is a speaker like any other, so it is suggested as it is,
  -- and the free number is only reached when everybody known is the current speaker.
  local lines = { "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Okej.", "[00:05.00] SPEAKER_00: Tack." }
  eq(speaker.plan_reply(lines, 3, nil).label, "SPEAKER_01")
  eq(speaker.plan_reply(lines, 1, nil).label, "SPEAKER_01")
  -- Only the current speaker: the lowest number that is not theirs.
  eq(speaker.plan_reply({ "[00:00.00] SPEAKER_00: Hej." }, 1, nil).label, "SPEAKER_01")
  -- An empty label names no speaker for the reader; the number it has is the free one.
  eq(speaker.plan_reply({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: " }, 1, nil).label, "SPEAKER_01")
end

return T

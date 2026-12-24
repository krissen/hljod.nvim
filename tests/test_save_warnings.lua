-- Save warnings: edits that transcript2pandoc.py --proof refuses (proof_rules.save_problems
-- and subs.warn_proof_problems), as hljod's word-parts conversion (krissen/hljod#25, #26) has
-- them. The cases mirror scripts/crosscheck-proof.py, which runs the same inputs through
-- hljod's own conversion; the expectations here are what that script records for hljod.
-- No mpv: the checks are pure.

local bit = require("bit")
local jit = require("jit")
local proof_rules = require("hljod.proof_rules")
local subs = require("hljod.subs")
local config = require("hljod.config")
local helpers = dofile("tests/helpers.lua")

local function read_lines(path)
  local lines = {}
  for line in io.lines(path) do
    lines[#lines + 1] = line
  end
  return lines
end

local function read_json(path)
  local file = assert(io.open(path, "rb"))
  local data = vim.json.decode(file:read("*a"))
  file:close()
  return data
end

local FIXTURE = "tests/fixtures/samtal"
local raw = nil
local base = nil
local machine = nil

--- A copy of `lines` with line `number` replaced by the given lines.
local function edit(lines, number, replacement)
  local out = vim.deepcopy(lines)
  table.remove(out, number)
  for offset, line in ipairs(type(replacement) == "table" and replacement or { replacement }) do
    table.insert(out, number + offset - 1, line)
  end
  return out
end

local SYNTH = {
  segments = {
    { start = 0.0, ["end"] = 4.0, text = "Hej alla.", speaker = "SPEAKER_00" },
    { start = 5.0, ["end"] = 5.03, text = "Ja visst.", speaker = "SPEAKER_01" },
    { start = 5.04, ["end"] = 9.0, text = "Det stämmer.", speaker = "SPEAKER_01" },
  },
}
local SYNTH_LINES = {
  "[00:00.00] SPEAKER_00: Hej alla.",
  "[00:05.00] SPEAKER_01: Ja visst.",
  "[00:05.04] SPEAKER_01: Det stämmer.",
}
-- The last two at the very same time: no key names one of them.
local SAME, SAME_LINES = vim.deepcopy(SYNTH), vim.deepcopy(SYNTH_LINES)
SAME.segments[3].start = 5.0
SAME_LINES[3] = "[00:05.00] SPEAKER_01: Det stämmer."

local function machine_seg(start, text, speaker)
  local words = {}
  for word in text:gmatch("%S+") do
    words[#words + 1] = { word = word }
  end
  return { start = start, ["end"] = start + 1, text = text, speaker = speaker or "SPEAKER_00", words = words }
end

--- Rules (with line numbers) of the problems, as { "rule@lnum", ... }.
local function found(lines, ctx)
  local out = {}
  for _, problem in ipairs(proof_rules.save_problems(lines, ctx)) do
    out[#out + 1] = problem.rule .. (problem.lnum and ("@" .. problem.lnum) or "")
  end
  return out
end

local function with_machine(lines, data, corrections)
  return found(lines, { segments = proof_rules.machine_segments(data or raw), corrections = corrections })
end

local expect = MiniTest.expect

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      raw = read_json(FIXTURE .. "/samtal_raw.json")
      base = read_lines(FIXTURE .. "/samtal_proof.txt")
      machine = proof_rules.machine_segments(raw)
      -- No attach autocommands left by a file that ran before this one: a
      -- samtal_proof.txt opened here has no audio next to it.
      require("hljod").setup({ window = false, waveform_editor = false, files = {} })
      -- A message for each problem; the diagnostics are in test_diagnostics.lua.
      config.setup({ save_warnings = "messages" })
    end,
  },
})

local function all_problems(lines, data, corrections)
  local out = {}
  local ctx =
    { segments = proof_rules.machine_segments(data or raw), corrections = corrections, include_reported = true }
  for _, problem in ipairs(proof_rules.save_problems(lines, ctx)) do
    out[#out + 1] = problem.rule .. (problem.lnum and ("@" .. problem.lnum) or "")
  end
  return out
end

T["a clean file gives no warning (time offset between file and JSON)"] = function()
  expect.equality(found(base, { segments = machine }), {})
  expect.equality(found(base, {}), {})
end

T["a clean synthetic file gives no warning"] = function()
  expect.equality(with_machine(SYNTH_LINES, SYNTH), {})
end

T["an edited timestamp matches no segment"] = function()
  local lines = edit(base, 5, "[00:10.50] SPEAKER_00: Innan dess var jag vikarie i Kristinehamn.")
  expect.equality(found(lines, { segments = machine }), { "unmatched_timestamp@5" })
end

T["a removed timestamp that keeps its words is accepted (hljod@abd5ee7)"] = function()
  expect.equality(found(edit(base, 2, "Vi börjar med det praktiska."), { segments = machine }), {})
end

T["a removed timestamp with the text rewritten is refused"] = function()
  local problems = proof_rules.save_problems(edit(base, 2, "Helt annat."), { segments = machine })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "merged_segment_without_words")
  expect.equality(problems[1].lnum, 1)
  expect.equality(problems[1].at, "00:01")
end

T["a deleted line is refused like a removed timestamp with new text"] = function()
  local lines = { base[1], unpack(base, 3) }
  expect.equality(found(lines, { segments = machine }), { "merged_segment_without_words@1" })
end

T["one kept word is enough for a merged segment (difflib's blocks)"] = function()
  local data = {
    segments = {
      { start = 0, text = "Jag ser och", speaker = "SPEAKER_00" },
      { start = 5, text = "du hör och", speaker = "SPEAKER_00" },
    },
  }
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00: Alltså du" }, data), {})
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00: Alltså dig" }, data), { "merged_segment_without_words@1" })
end

T["a merged segment's word that difflib aligns elsewhere still counts as gone"] = function()
  local data = {
    segments = {
      { start = 0, text = "x y z", speaker = "SPEAKER_00" },
      { start = 5, text = "p", speaker = "SPEAKER_00" },
    },
  }
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00: p x y z" }, data), { "merged_segment_without_words@1" })
end

T["a long line keeps its popular word as a match (difflib autojunk=False)"] = function()
  -- The merged segment's only word, "ja", occurs more than 1% of a 200+ word line, so
  -- SequenceMatcher(autojunk=True) would ignore it and refuse. hljod uses autojunk=False
  -- (transcript2pandoc.py _diff_pieces); scripts/crosscheck-proof.py has the same case.
  local filler = {}
  for index = 1, 250 do
    filler[#filler + 1] = "f" .. index
    if index % 40 == 0 then
      filler[#filler + 1] = "ja"
    end
  end
  local data = {
    segments = {
      { start = 0, text = "u v w", speaker = "SPEAKER_00" },
      { start = 5, text = "ja", speaker = "SPEAKER_00" },
    },
  }
  local line = "[00:00.00] SPEAKER_00: ja " .. table.concat(filler, " ")
  expect.equality(with_machine({ line }, data), {})
end

T["text added to a segment without text is refused"] = function()
  local data = { segments = { { start = 0, text = "", speaker = "SPEAKER_00" } } }
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00: Hmm." }, data), { "text_added_to_empty@1" })
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00:" }, data), {})
end

T["lines below a segment without text are replies the machine missed (hljod#40)"] = function()
  local data = {
    segments = {
      { start = 0, text = "", speaker = "SPEAKER_00" },
      { start = 5, text = "Tack.", speaker = "SPEAKER_01" },
    },
  }
  local function below(first, ...)
    local lines = { "[00:00.00] SPEAKER_00:" .. first, ... }
    lines[#lines + 1] = "[00:05.00] SPEAKER_01: Tack."
    return with_machine(lines, data)
  end
  expect.equality(below("", "SPEAKER_01: Ja."), {})
  expect.equality(below("", "SPEAKER_00: Ja."), {})
  expect.equality(below("", "Ja."), {})
  expect.equality(below("", "SPEAKER_01: Ja.", "SPEAKER_00: Nej."), {})
  expect.equality(below(" Mm.", "SPEAKER_01: Ja."), { "text_added_to_empty@1" })
end

T["words are split like Python does (no-break space counts as a space)"] = function()
  local data = {
    segments = {
      { start = 0, text = "Jag ser", speaker = "SPEAKER_00" },
      { start = 5, text = "du hör", speaker = "SPEAKER_00" },
    },
  }
  expect.equality(with_machine({ "[00:00.00] SPEAKER_00: Jag ser du\194\160hör" }, data), {})
end

T["a file missing its first line, with the JSON's own times, loses a segment"] = function()
  local lines = { SYNTH_LINES[2], SYNTH_LINES[3] }
  expect.equality(with_machine(lines, SYNTH), { "leading_segment_missing@1" })
end

T["a shifted file whose first time meets another segment is refused (hljod#18)"] = function()
  -- hljod#18 was closed unchanged: when the first line names a segment at its own time, the
  -- file is read at that time and the shifted match is not tried, so a file that only fits
  -- with a shift is refused (a segment is missing before the first line, and a time matches
  -- nothing).
  local data = {
    segments = {
      { start = 100, text = "Hej.", speaker = "SPEAKER_00" },
      { start = 105, text = "Ja.", speaker = "SPEAKER_00" },
      { start = 0, text = "Hmm.", speaker = "SPEAKER_00" },
    },
  }
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Ja. Hmm." }
  expect.equality(
    with_machine(lines, data),
    { "leading_segment_missing@1", "leading_segment_missing@1", "unmatched_timestamp@2" }
  )
end

T["a deleted first line is refused when the rest lines up with a shift (hljod#18)"] = function()
  -- These two fit a negative offset, which hljod tries when the first line names no segment
  -- at its own time; it refuses both with leading_segment_missing.
  local two = {
    segments = {
      { start = 0.0, text = "Hej alla.", speaker = "SPEAKER_00" },
      { start = 5.0, text = "Ja visst.", speaker = "SPEAKER_01" },
    },
  }
  expect.equality(with_machine({ "[00:05.00] SPEAKER_01: Ja visst." }, two), { "leading_segment_missing@1" })
end

T["a first segment without text needs no line (hljod#13)"] = function()
  local three = {
    segments = {
      { start = 1.0, text = "", speaker = "SPEAKER_00" },
      { start = 3.0, text = "Ja visst.", speaker = "SPEAKER_01" },
      { start = 5.0, text = "Bra.", speaker = "SPEAKER_00" },
    },
  }
  local lines = { "[00:03.00] SPEAKER_01: Ja visst.", "[00:05.00] SPEAKER_00: Bra." }
  expect.equality(with_machine(lines, three), {})
end

T["without the JSON a word before a colon on a timestamped line is not a speaker"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Vi pratade om saker och", "Obs: det var bra.", "[00:05.00] Obs: hej." }
  expect.equality(found(lines, {}), {})
  -- With the transcript the line is refused for the label, not for line 2.
  expect.equality(
    with_machine(lines, {
      segments = {
        { start = 0, text = "Vi pratade om saker och det var bra.", speaker = "SPEAKER_00" },
        { start = 5, text = "hej.", speaker = "SPEAKER_00" },
      },
    }),
    { "unknown_label@3" }
  )
  -- A speaker change is not judged without it: the line may be a new reply.
  expect.equality(found({ "[00:00.00] SPEAKER_00: Vi pratade om saker och", "SPEAKER_01: det var bra." }, {}), {})
end

T["an empty file for a nonempty transcript is refused"] = function()
  expect.equality(with_machine({ "" }, raw), { "empty_file" })
  expect.equality(with_machine({}, { segments = {} }), {})
end

T["a speaker change may come anywhere between two words (hljod#25)"] = function()
  local lines = edit(base, 7, {
    "[00:16.79] SPEAKER_00: Religionskunskap och historia,",
    "SPEAKER_01: och sen lite filosofi i tre ander.",
  })
  expect.equality(found(lines, { segments = machine }), {})
  -- Several changes, down to word by word, and a change that moves a sentence boundary.
  expect.equality(
    found(
      edit(base, 7, {
        "[00:16.79] SPEAKER_00: Religionskunskap",
        "SPEAKER_01: och",
        "SPEAKER_00: historia,",
        "SPEAKER_01: och sen lite filosofi i tre ander.",
      }),
      { segments = machine }
    ),
    {}
  )
  expect.equality(
    found(
      edit(base, 8, { "[00:20.65] SPEAKER_00: Det finns elever.", "SPEAKER_01: Som väljer det." }),
      { segments = machine }
    ),
    {}
  )
  expect.equality(found(lines, {}), {})
end

T["a speaker change at a sentence start is accepted"] = function()
  local lines = edit(base, 16, {
    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela skolan.",
    "SPEAKER_01: Ja,",
  })
  expect.equality(found(lines, { segments = machine }), {})
end

T["a speaker change needs no word timestamps of the segment (hljod#25)"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }
  local plain = { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00" } } }
  expect.equality(with_machine(lines, plain), {})
  -- Neither does the text of a merged segment have to have them.
  local merged = {
    segments = {
      { start = 0, text = "Hej.", speaker = "SPEAKER_00", words = { { word = "Hej." } } },
      { start = 5, text = "Ja.", speaker = "SPEAKER_00" },
    },
  }
  expect.equality(with_machine(lines, merged), {})
end

T["a speaker change that repeats a sentence is accepted (hljod#25)"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja." }
  local words = { { word = "Ja." }, { word = "Nej." }, { word = "Ja." } }
  local data = { segments = { { start = 0, text = "Ja. Nej. Ja.", speaker = "SPEAKER_00", words = words } } }
  expect.equality(with_machine(lines, data), {})
end

T["an unknown speaker label on a timestamped line needs the machine speakers"] = function()
  local lines = edit(base, 3, "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?")
  expect.equality(found(lines, { segments = machine }), { "unknown_label@3" })
  -- Without the JSON the label may be a speaker of it: not decided.
  expect.equality(found(lines, {}), {})
end

T["an explicit empty label and labels from corrections.json are accepted"] = function()
  expect.equality(
    found(edit(base, 3, "[00:02.84] : Hur länge har du arbetat på skolan i Ängsbacka?"), { segments = machine }),
    {}
  )
  expect.equality(
    found(
      edit(base, 3, "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?"),
      { segments = machine, corrections = { speakers = { Anna = "Anna" } } }
    ),
    {}
  )
end

T["a timestamp inside a line (two lines joined) is refused, with or without the JSON"] = function()
  local lines = { unpack(base) }
  lines[2] = lines[2] .. " " .. lines[3]
  table.remove(lines, 3)
  expect.equality(found(lines, { segments = machine }), { "inline_timestamp@2" })
  expect.equality(found(lines, {}), { "inline_timestamp@2" })
end

T["a speaker label inside a line is refused"] = function()
  local lines = edit(base, 4, "[00:06.74] SPEAKER_00: Sedan hösten 2018, så snart åtta år. SPEAKER_01: Hej.")
  expect.equality(found(lines, { segments = machine }), { "inline_label@4" })
  expect.equality(found(lines, {}), { "inline_label@4" })
  -- A name is a label only when it is a speaker of the transcript.
  lines = edit(base, 4, "[00:06.74] SPEAKER_00: Sedan hösten 2018. Anna: Hej.")
  expect.equality(found(lines, { segments = machine }), {})
end

T["lines unparsed_lines reports are not reported twice"] = function()
  local lines = { "orphan", unpack(base) }
  expect.equality(found(lines, { segments = machine }), {})
  local problems = proof_rules.save_problems(lines, { segments = machine, include_reported = true })
  expect.equality(problems[1].rule, "orphan_line")
  -- And while such a line stays, the later rules wait, as in hljod.
  lines = edit(lines, 5, "[00:10.50] SPEAKER_00: Innan dess var jag vikarie i Kristinehamn.")
  expect.equality(found(lines, { segments = machine }), {})
end

T["changed segments have no unique key only when they start at the same time"] = function()
  local lines = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", "[00:05.00] SPEAKER_01: Det stämmer!" }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(SAME) })
  expect.equality(#problems, 2)
  expect.equality(problems[1].rule, "ambiguous_key")
  expect.equality(problems[1].lnum, 2)
  expect.equality(problems[2].lnum, 3)
  -- One changed segment is enough: it cannot be named either.
  lines = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SAME_LINES[3] }
  expect.equality(with_machine(lines, SAME), { "ambiguous_key@2" })
  -- Unchanged segments need no key.
  expect.equality(with_machine(SAME_LINES, SAME), {})
  -- Close together is enough to tell them apart (hljod#51), down to 0.001 s.
  for _, gap in ipairs({ 0.04, 0.02, 0.004, 0.001 }) do
    local close = vim.deepcopy(SYNTH)
    close.segments[3].start = 5 + gap
    local stamp = string.format("[00:%05.2f]", 5 + gap)
    for _, texts in ipairs({ { "Ja visst!", "Det stämmer." }, { "Ja visst.", "Det stämde." }, { "Jo.", "Nej." } }) do
      lines = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: " .. texts[1], stamp .. " SPEAKER_01: " .. texts[2] }
      expect.equality(with_machine(lines, close), {}, { fail_reason = gap .. " " .. texts[1] })
    end
  end
end

-- Segments on top of each other (hljod#51): which line is whose, and what one line too few means.
T["a line without text beside a segment that starts together with it goes to the right one"] = function()
  for _, texts in ipairs({ { "", "Mm, ja." }, { "Mm, ja.", "" } }) do
    local data = { segments = { machine_seg(5.045, texts[1]), machine_seg(5.052, texts[2]) } }
    local written = texts[1] == "" and "[00:05.05] SPEAKER_00:" or "[00:05.04] SPEAKER_00:"
    expect.equality(all_problems({ written .. " Mm, ja." }, data), {})
    expect.equality(all_problems({ written }, data), {})
    -- An older file has a line for each of them, in order.
    local older = { vim.trim("[00:05.04] SPEAKER_00: " .. texts[1]), vim.trim("[00:05.05] SPEAKER_00: " .. texts[2]) }
    expect.equality(all_problems(older, data), {})
  end
end

T["a transcript that is not in order of time keeps its lines"] = function()
  local data = { segments = { machine_seg(5, "Ja."), machine_seg(9, ""), machine_seg(5, "Nej.") } }
  local lines = { "[00:05.00] SPEAKER_00: Ja.", "[00:05.00] SPEAKER_00: Nej." }
  expect.equality(all_problems(lines, data), {})
end

T["one line for two segments that start together does not say which one is gone"] = function()
  for _, gap in ipairs({ 0, 0.001, 0.01, 0.02 }) do
    local data =
      { segments = { machine_seg(5, "Det stämmer."), machine_seg(5 + gap, "Det är så."), machine_seg(9, "Slut.") } }
    local first, last = "[00:05.00] SPEAKER_00: Det stämmer.", "[00:09.00] SPEAKER_00: Slut."
    expect.equality(all_problems({ first, last }, data), { "segments_start_together@1" })
    -- Also when the lines were joined by hand, with every word there.
    expect.equality(all_problems({ first .. " Det är så.", last }, data), { "segments_start_together@1" })
    -- The advice: the line back, with only its timestamp if the text should go.
    local second = string.format("[00:%05.2f] SPEAKER_00:", 5 + gap)
    expect.equality(all_problems({ first, second .. " Det är så.", last }, data), {})
    expect.equality(all_problems({ first, second, last }, data), gap == 0 and { "ambiguous_key@2" } or {})
  end
  -- Further apart the words tell: gone, or merged.
  local data = { segments = { machine_seg(5, "Det stämmer."), machine_seg(5.03, "Ja just.") } }
  expect.equality(all_problems({ "[00:05.00] SPEAKER_00: Det stämmer." }, data), { "merged_segment_without_words@1" })
  expect.equality(all_problems({ "[00:05.00] SPEAKER_00: Det stämmer. Ja just." }, data), {})
end

T["the file of a recording without speech is empty"] = function()
  local data = { segments = { machine_seg(1, ""), machine_seg(3, " ") } }
  expect.equality(all_problems({ "" }, data), {})
  table.insert(data.segments, machine_seg(5, "Ja."))
  expect.equality(all_problems({ "" }, data), { "empty_file" })
  local problem = proof_rules.save_problems({ "" }, { segments = proof_rules.machine_segments(data) })[1]
  expect.equality(problem.count, 1)
end

T["corrections.json with global or insert rules is refused"] = function()
  expect.equality(with_machine(base, nil, { global = { a = "b" } }), { "corrections_global_insert" })
  expect.equality(with_machine(base, nil, { insert = { { text = "Hm." } } }), { "corrections_global_insert" })
  expect.equality(with_machine(base, nil, { global = {}, insert = {} }), {})
  -- An insert with times is refused; one with "untimed": true is replaced by the file.
  local timed = { after = "00:00", start = 1, ["end"] = 2, speaker = "SPEAKER_00", text = "Hm." }
  local untimed = { after = "00:00", untimed = true, speaker = "SPEAKER_00", text = "Hm." }
  expect.equality(with_machine(base, nil, { insert = { timed } }), { "corrections_global_insert" })
  expect.equality(with_machine(base, nil, { insert = { untimed, timed } }), { "corrections_global_insert" })
  expect.equality(with_machine(base, nil, { insert = { untimed } }), {})
end

T["a corrections key that names two segments is refused, one that names one is not"] = function()
  local corrections = { segments = { ["00:05"] = { note = "x" } } }
  expect.equality(with_machine(SYNTH_LINES, SYNTH, corrections), { "corrections_ambiguous_key" })
  expect.equality(with_machine(SYNTH_LINES, SYNTH, { segments = { ["00:00"] = { note = "x" } } }), {})
end

T["a note under a corrections key that names no segment is refused"] = function()
  local problems = proof_rules.save_problems(
    base,
    { segments = machine, corrections = { segments = { ["09:59"] = { note = "oklart" } } } }
  )
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_orphan_note")
  expect.equality(problems[1].key, "09:59")
  -- A rule without a note loses nothing; a note on a segment that exists is kept.
  expect.equality(with_machine(base, nil, { segments = { ["09:59"] = { speaker = "SPEAKER_00" } } }), {})
  expect.equality(with_machine(base, nil, { segments = { ["00:01"] = { note = "oklart" } } }), {})
  -- Notes in the shorthand and replace/split forms count too.
  local rules = { segments = { ["09:59"] = { replace = { { old = "a", new = "b", note = "n" } } } } }
  expect.equality(with_machine(base, nil, rules), { "corrections_orphan_note" })
end

T["a note on one of two close segments keeps a rule there"] = function()
  local corrections = { segments = { ["00:05.0"] = { note = "x" } } }
  -- 00:05.0 names both (round to 0.1 s), which hljod refuses before keying anything.
  expect.equality(with_machine(SYNTH_LINES, SYNTH, corrections), { "corrections_ambiguous_key" })
end

T["an unchanged segment with a speaker change in a clean file passes"] = function()
  -- samtal segment 16 has word timestamps; the change at a sentence start is accepted.
  local lines = edit(base, 16, {
    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela skolan.",
    "SPEAKER_01: Ja,",
  })
  expect.equality(found(lines, { segments = machine }), {})
end

-- Advice: every warning names an action that removes hljod's refusal. Each case
-- shows the refused input, applies the advised action and shows the warning gone;
-- scripts/crosscheck-proof.py has the advised variants for hljod itself.

T["advice: a joined timestamp is split before it"] = function()
  local joined = { base[1], base[2] .. " " .. base[3], unpack(base, 4) }
  expect.equality(all_problems(joined), { "inline_timestamp@2" })
  expect.equality(all_problems(base), {})
end

T["advice: a joined speaker label is split before it or removed"] = function()
  local data = {
    segments = {
      { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00", words = { { word = "Hej." }, { word = "Ja." } } },
    },
  }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej. SPEAKER_01: Ja." }, data), { "inline_label@1" })
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }, data), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej. Ja." }, data), {})
end

T["advice: an unknown label is replaced by a speaker, ': ', or named in corrections.json"] = function()
  local refused = edit(base, 3, "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?")
  expect.equality(all_problems(refused), { "unknown_label@3" })
  expect.equality(
    all_problems(edit(base, 3, "[00:02.84] SPEAKER_01: Hur länge har du arbetat på skolan i Ängsbacka?")),
    {}
  )
  expect.equality(all_problems(edit(base, 3, "[00:02.84] : Hur länge har du arbetat på skolan i Ängsbacka?")), {})
  expect.equality(all_problems(refused, nil, { speakers = { Anna = "Anna" } }), {})
end

T["advice: unparsed lines are fixed or removed"] = function()
  local malformed = edit(base, 3, "[00:02,84] SPEAKER_01: Hur länge har du arbetat på skolan i Ängsbacka?")
  expect.equality(all_problems(malformed), { "malformed_timestamp@3" })
  expect.equality(all_problems(base), {})
  expect.equality(all_problems({ "orphan", unpack(base) }), { "orphan_line@1" })
  expect.equality(all_problems({ base[1], "SPEAKER_01:", unpack(base, 2) }), { "empty_label@2" })
end

T["advice: an edited timestamp, missing lines and an empty file are restored"] = function()
  local edited = edit(base, 5, "[00:10.50] SPEAKER_00: Innan dess var jag vikarie i Kristinehamn.")
  expect.equality(all_problems(edited), { "unmatched_timestamp@5" })
  expect.equality(all_problems(base), {})
  expect.equality(all_problems({ SYNTH_LINES[2], SYNTH_LINES[3] }, SYNTH), { "leading_segment_missing@1" })
  expect.equality(all_problems(SYNTH_LINES, SYNTH), {})
  expect.equality(all_problems({ "" }), { "empty_file" })
end

T["advice: a rewritten merged segment is restored or keeps its timestamp"] = function()
  expect.equality(all_problems(edit(base, 2, "Helt annat.")), { "merged_segment_without_words@1" })
  expect.equality(all_problems(base), {})
  expect.equality(all_problems(edit(base, 2, "[00:01.24] SPEAKER_01: Helt annat.")), {})
end

T["advice: a segment that cannot be named gets its edits restored"] = function()
  local both = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", "[00:05.00] SPEAKER_01: Det stämmer!" }
  expect.equality(all_problems(both, SAME), { "ambiguous_key@2", "ambiguous_key@3" })
  -- Restoring only the other segment does not help (the key still names both).
  expect.equality(
    all_problems({ SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SAME_LINES[3] }, SAME),
    { "ambiguous_key@2" }
  )
  expect.equality(
    all_problems({ SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SAME_LINES[3] }, SAME)[1],
    "ambiguous_key@2"
  )
  -- Restoring the changed segment's edits does.
  expect.equality(all_problems(SAME_LINES, SAME), {})
  -- A merged member: restore its timestamp line and text.
  local apart = { segments = { machine_seg(5, "Ja visst."), machine_seg(9, "Nej."), machine_seg(5, "Det stämmer.") } }
  local merged = { "[00:05.00] SPEAKER_00: Ja visst.", "[00:09.00] SPEAKER_00: Nej. Det stämmer." }
  local member = proof_rules.save_problems(merged, { segments = proof_rules.machine_segments(apart) })[1]
  expect.equality(member.kind, "merged")
  expect.equality(proof_rules.save_problem_text(member):find("restore its timestamp line", 1, true) ~= nil, true)
  merged[2], merged[3] = "[00:09.00] SPEAKER_00: Nej.", "[00:05.00] SPEAKER_00: Det stämmer."
  expect.equality(all_problems(merged, apart), {})
  local edited = proof_rules.save_problems(both, { segments = proof_rules.machine_segments(SAME) })[1]
  local text = proof_rules.save_problem_text(edited)
  expect.equality(text:find("restore your edits", 1, true) ~= nil, true)
  expect.equality(text:find("leave one of the two", 1, true), nil)
end

T["advice: global and insert rules are moved into the file"] = function()
  expect.equality(all_problems(base, nil, { global = { a = "b" } }), { "corrections_global_insert" })
  expect.equality(all_problems(base, nil, {}), {})
end

T["advice: an ambiguous corrections key is split by decimal keys or its rule removed"] = function()
  -- 5.04 and 5.4 share MM:SS but have different decimals: one key each works.
  local data = {
    segments = {
      { start = 0, text = "Hej.", speaker = "SPEAKER_00" },
      { start = 5.04, text = "Ja.", speaker = "SPEAKER_01" },
      { start = 5.4, text = "Nej.", speaker = "SPEAKER_01" },
    },
  }
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.04] SPEAKER_01: Ja.", "[00:05.40] SPEAKER_01: Nej." }
  local problems = proof_rules.save_problems(
    lines,
    { segments = proof_rules.machine_segments(data), corrections = { segments = { ["00:05"] = { note = "x" } } } }
  )
  expect.equality(#problems, 1)
  expect.equality(problems[1].distinct, true)
  expect.equality(proof_rules.save_problem_text(problems[1]):find("00:05.0, 00:05.4", 1, true) ~= nil, true)
  expect.equality(
    all_problems(lines, data, { segments = { ["00:05.0"] = { note = "x" }, ["00:05.4"] = { note = "y" } } }),
    {}
  )
  -- Within the same 0.1 s the keys take two decimals.
  local rule = { segments = { ["00:05"] = { note = "x" } } }
  problems =
    proof_rules.save_problems(SYNTH_LINES, { segments = proof_rules.machine_segments(SYNTH), corrections = rule })
  expect.equality(problems[1].decimal_keys, { "00:05.00", "00:05.04" })
  local split = { segments = { ["00:05.00"] = { note = "x" }, ["00:05.04"] = { note = "y" } } }
  expect.equality(all_problems(SYNTH_LINES, SYNTH, split), {})
  -- At the same time no key can: the advice is to remove the rule.
  problems =
    proof_rules.save_problems(SAME_LINES, { segments = proof_rules.machine_segments(SAME), corrections = rule })
  expect.equality(problems[1].distinct, false)
  expect.equality(proof_rules.save_problem_text(problems[1]):find("remove the rule", 1, true) ~= nil, true)
  expect.equality(all_problems(SAME_LINES, SAME, { segments = {} }), {})
end

T["advice: text added to an empty segment is removed"] = function()
  local empty = { segments = { { start = 0, text = "", speaker = "SPEAKER_00" } } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hmm." }, empty), { "text_added_to_empty@1" })
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00:" }, empty), {})
end

T["advice: a note under a key that names no segment gets the key corrected or is removed"] = function()
  local lost = { segments = { ["09:59"] = { note = "oklart" } } }
  expect.equality(all_problems(base, nil, lost), { "corrections_orphan_note" })
  expect.equality(all_problems(base, nil, { segments = { ["00:01"] = { note = "oklart" } } }), {})
  expect.equality(all_problems(base, nil, { segments = {} }), {})
end

-- New replies (hljod#21, krissen/hljod@99b2589): a line without a timestamp and with a
-- speaker label is a reply the machine missed when the text above it already has all of
-- the machine's words, and otherwise a speaker change. The cases mirror
-- scripts/crosscheck-proof.py (reply_cases), which records them for hljod itself.

local HEJ = "[00:00.00] SPEAKER_00: Hej alla."
local VAD = "[00:05.00] SPEAKER_00: Vad sa du?"
local TWO = { segments = { machine_seg(0, "Hej alla."), machine_seg(5, "Vad sa du?") } }
local CLOSE = {
  segments = {
    machine_seg(0, "Hej alla."),
    machine_seg(5, "Ja visst.", "SPEAKER_01"),
    machine_seg(5.04, "Det stämmer.", "SPEAKER_01"),
  },
}

local function one_row(text, lines)
  return all_problems(lines, { segments = { machine_seg(0, text) } })
end

T["a new reply under a row is accepted"] = function()
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Mm.", VAD }, TWO), {})
  -- The text above may end in the middle of a sentence when it has all the machine's words.
  expect.equality(
    one_row(
      "Det är nog så, men jag vet inte",
      { "[00:00.00] SPEAKER_00: Det är nog så, men jag vet inte", "SPEAKER_01: Okej." }
    ),
    {}
  )
  -- Words are compared without case and punctuation.
  expect.equality(one_row("Hej, alla!", { "[00:00.00] SPEAKER_00: hej alla", "SPEAKER_01: Mm." }), {})
end

T["a reply after a repeated last word that was cut down is accepted"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm." }
  expect.equality(one_row("Jag tror det det", lines), {})
  -- Cut-off words are no refusal now: the words after the split go to the second speaker.
  expect.equality(one_row("Jag tror det men", lines), {})
end

T["cut words, a reply in the middle and a reply with the words above it are accepted (hljod#25)"] = function()
  local data = { segments = { machine_seg(0, "Vi sågs sen igår på torget.") } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja." }, data), {})
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Vi sågs sen igår på torget.", "SPEAKER_01: Ja." }, data),
    {}
  )
  local two = { segments = { machine_seg(0, "Hej alla. Vad sa du?") } }
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?" }, two), {})
  local taken = { segments = { machine_seg(0, "Ja nej. Det är bra") } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Det är bra", "SPEAKER_01: Ja nej." }, taken), {})
end

T["several replies in a row, after a merged segment and after a rewrite are accepted"] = function()
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Mm.", "SPEAKER_00: Ja.", "SPEAKER_01: Okej.", VAD }, TWO), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm." }, TWO), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hejsan alla.", "SPEAKER_01: Mm.", VAD }, TWO), {})
end

T["a reply needs a key for the last segment of its row"] = function()
  local same = vim.deepcopy(CLOSE)
  same.segments[3].start = 5
  local lines = { HEJ, "[00:05.00] SPEAKER_01: Ja visst.", "SPEAKER_00: Mm.", "[00:05.00] SPEAKER_01: Det stämmer." }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(same) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "ambiguous_key")
  expect.equality(problems[1].kind, "insert")
  expect.equality(problems[1].lnum, 2)
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(text:find("remove the new reply", 1, true) ~= nil, true)
  -- The advice: the reply removed.
  expect.equality(
    all_problems({ HEJ, "[00:05.00] SPEAKER_01: Ja visst.", "[00:05.00] SPEAKER_01: Det stämmer." }, same),
    {}
  )
  -- A merged row of the two: the timestamp fits both. Further apart the reply has a key.
  local merged = { HEJ, "[00:05.00] SPEAKER_01: Ja visst. Det stämmer.", "SPEAKER_00: Mm." }
  expect.equality(all_problems(merged, same), { "segments_start_together@2" })
  expect.equality(all_problems(merged, CLOSE), {})
  expect.equality(all_problems(lines, same), { "ambiguous_key@2" })
  -- A reply after a segment with a key of its own is fine.
  expect.equality(
    all_problems(
      { HEJ, "SPEAKER_00: Mm.", "[00:05.00] SPEAKER_01: Ja visst.", "[00:05.04] SPEAKER_01: Det stämmer." },
      CLOSE
    ),
    {}
  )
end

T["words are compared as Python's \\w and casefold() do"] = function()
  local bare = proof_rules.bare_words
  -- Expected values are what hljod's _bare_words gives (scripts/crosscheck-proof.py --chars
  -- compares every code point).
  expect.equality(bare("Åsa ÅSA åsa"), { "åsa", "åsa", "åsa" })
  expect.equality(bare("Straße STRASSE"), { "strasse", "strasse" })
  expect.equality(bare("a\204\138sa Åsa"), { "asa", "åsa" })
  expect.equality(bare("x_y x-y"), { "x_y", "xy" })
  expect.equality(bare("”ja” – …"), { "ja", "–", "…" })
  expect.equality(bare("1,04 ²"), { "104", "²" })
  expect.equality(bare("İstanbul ΑΣ ς Ж"), { "i\204\135stanbul", "ασ", "σ", "ж" })
  expect.equality(bare("ﬁsk ǅ"), { "fisk", "ǆ" })
  expect.equality(bare("\194\173 ***"), { "\194\173", "***" })
  -- The words of a text are split like Python's str.split().
  expect.equality(bare("a\194\160b  c"), { "a", "b", "c" })
end

T["Swedish capitals and ß fold as casefold does when the words are compared"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Vi vet STRASSE", "SPEAKER_01: Mm." }
  expect.equality(one_row("Vi vet Straße Straße", lines), {})
  -- A decomposed å is another word, but a change inside a row is a speaker change and is accepted.
  expect.equality(one_row("Vi vet Åsa Åsa", { "[00:00.00] SPEAKER_00: Vi vet A\204\138sa", "SPEAKER_01: Mm." }), {})
end

T["every problem of the file is listed in one run"] = function()
  local data = {
    segments = {
      machine_seg(0, "Hej alla."),
      machine_seg(5, "Ja visst. Och så vidare", "SPEAKER_01"),
      machine_seg(9, "Vad sa du? Nej. Vad"),
      machine_seg(12, "Okej."),
    },
  }
  local lines = {
    "[00:00.00] Anna: Hej alla.",
    "[00:05.00] SPEAKER_01: Ja visst. Och så vidare",
    "SPEAKER_00: Mm.",
    "[00:09.00] SPEAKER_00: Vad sa du",
    "SPEAKER_01: Nej.",
    "[00:12.00] SPEAKER_00: Okej.",
    "[00:30.00] SPEAKER_00: Tid utan segment.",
  }
  expect.equality(all_problems(lines, data), { "unknown_label@1", "unmatched_timestamp@7" })
end

T["rows hljod does not judge are not judged here"] = function()
  local data = { segments = { machine_seg(0, "Hej alla."), machine_seg(5, "Vad sa du?"), machine_seg(9, "Okej.") } }
  -- The file starts with a line that cannot be read: it has no first segment and no time
  -- offset, so nothing else is judged.
  expect.equality(
    all_problems({ "[00:00,00] SPEAKER_00: Hej alla.", "[00:05.00] SPEAKER_00: Vad sa", "SPEAKER_01: du?" }, data),
    { "malformed_timestamp@1" }
  )
  -- A timestamped first line with an unknown label is a segment: the other rows are judged.
  local second =
    { "[00:00.00] Anna: Hej alla.", "[00:05.00] SPEAKER_00: Vad sa", "SPEAKER_01: du?", "[00:09.00] SPEAKER_00: Okej." }
  expect.equality(all_problems(second, data), { "unknown_label@1" })
  -- A row with a line that cannot be read is not judged, the others are.
  expect.equality(
    all_problems({
      "[00:00.00] SPEAKER_00: Hej alla. [00:01.00] igen",
      "[00:05.00] SPEAKER_00: Vad sa",
      "SPEAKER_01: du?",
      "[00:09.00] SPEAKER_00: Okej.",
    }, data),
    { "inline_timestamp@1" }
  )
  -- The row right above a line that matched nothing seems to have taken in its segment.
  local lines = {
    "[00:00.00] SPEAKER_00: Hej",
    "SPEAKER_01: Mm",
    "[00:05.00] SPEAKER_00: Vad sa",
    "SPEAKER_01: du?",
    "[00:09.50] SPEAKER_00: Okej.",
  }
  expect.equality(
    all_problems(
      lines,
      { segments = { machine_seg(0, "Hej alla."), machine_seg(5, "Vad sa du?"), machine_seg(9, "Okej.") } }
    ),
    { "unmatched_timestamp@5" }
  )
end

T["a speaker change is not judged without the JSON, since the line may be a new reply"] = function()
  expect.equality(found({ "[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja." }, {}), {})
end

T["a note on an untimed insert whose reply is gone is refused"] = function()
  local note = { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "Mm.", note = "avlyssnat" }
  local bare_note = { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "Mm." }
  local with_reply = { HEJ, "SPEAKER_01: Mm.", VAD }
  local without = { HEJ, VAD }
  local problems = proof_rules.save_problems(
    without,
    { segments = proof_rules.machine_segments(TWO), corrections = { insert = { note } } }
  )
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_orphan_insert_note")
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(text:find("avlyssnat", 1, true) ~= nil and text:find("'00:00'", 1, true) ~= nil, true)
  -- The advice: restore the reply under the segment, or remove the note.
  expect.equality(all_problems(with_reply, TWO, { insert = { note } }), {})
  expect.equality(all_problems(without, TWO, { insert = { bare_note } }), {})
  expect.equality(all_problems(without, TWO, {}), {})
  -- The same text after another segment does not take the note, and another reply there does not either.
  expect.equality(
    all_problems({ HEJ, "SPEAKER_01: Okej.", VAD }, TWO, { insert = { note } }),
    { "corrections_orphan_insert_note" }
  )
  expect.equality(
    all_problems({ HEJ, VAD, "SPEAKER_01: Mm." }, TWO, { insert = { note } }),
    { "corrections_orphan_insert_note" }
  )
  -- Two replies with the same text are taken in order, each by one note.
  local twice = { insert = { note, note } }
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Mm.", "SPEAKER_00: Mm.", VAD }, TWO, twice), {})
  expect.equality(
    all_problems(with_reply, TWO, twice),
    { "corrections_orphan_insert_note", "corrections_orphan_insert_note" }
  )
  -- Notes are carried only when nothing else is wrong with the file.
  expect.equality(
    all_problems({ HEJ, "[00:05.50] SPEAKER_00: Vad sa du?" }, TWO, { insert = { note } }),
    { "unmatched_timestamp@2" }
  )
end

T["advice: an insert with times is removed, an untimed one may stay"] = function()
  local timed = { after = "00:00", start = 1, ["end"] = 2, speaker = "SPEAKER_00", text = "Hm." }
  local untimed = { after = "00:00", untimed = true, speaker = "SPEAKER_00", text = "Hm." }
  local problems = proof_rules.save_problems(base, { segments = machine, corrections = { insert = { timed } } })
  expect.equality(problems[1].rule, "corrections_global_insert")
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(text:find("untimed", 1, true) ~= nil, true)
  expect.equality(all_problems(base, nil, { insert = {} }), {})
  expect.equality(all_problems(base, nil, { insert = { untimed } }), {})
end

T["a row too long to judge is not judged, and the checks that wait for it wait"] = function()
  -- 700 machine segments of ten words joined into one row by removed timestamps, the speaker
  -- labels kept (so the row has an alignment table of 49 million cells); the second member
  -- loses all its words, which would be refused for a short row.
  local function file(count)
    local segments, lines = {}, {}
    for index = 1, count do
      local words = {}
      for word = 1, 10 do
        words[word] = "w" .. index .. "x" .. word
      end
      local text = table.concat(words, " ") .. "."
      local speaker = index % 2 == 0 and "SPEAKER_01" or "SPEAKER_00"
      segments[index] = machine_seg(index * 5, text, speaker)
      local shown = index == 2 and "helt annat" or text
      lines[index] = (index == 1 and "[00:05.00] " or "") .. speaker .. ": " .. shown
    end
    return lines, { segments = segments }
  end
  local lines, data = file(30)
  expect.equality(all_problems(lines, data), { "merged_segment_without_words@1" })
  lines, data = file(700)
  expect.equality(all_problems(lines, data), {})
  -- An orphan note would be reported for a short file, and waits when a row was not judged.
  local corrections = { segments = { ["09:59"] = { note = "oklart" } } }
  expect.equality(all_problems(base, nil, corrections), { "corrections_orphan_note" })
  local long_lines, long_data = file(700)
  long_lines[2] = "SPEAKER_01: w2x1 w2x2 w2x3 w2x4 w2x5 w2x6 w2x7 w2x8 w2x9 w2x10."
  expect.equality(all_problems(long_lines, long_data, corrections), {})
end

T["a long row with a speaker change copies its word list without unpack"] = function()
  local words, tokens = {}, {}
  for index = 1, 9000 do
    words[index] = "w" .. index
    tokens[index] = { word = "w" .. index }
  end
  words[9000] = "w9000."
  tokens[9000] = { word = "w9000." }
  local data = {
    segments = {
      { start = 0, text = table.concat(words, " "), speaker = "SPEAKER_00", words = tokens },
      machine_seg(5, "Ja."),
    },
  }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: w9000.", "SPEAKER_01: Ja." }, data), {})
end

-- Python's \s is Unicode: hljod reads a label or a timestamp followed by a no-break space
-- (or any other Unicode space) as it reads one followed by a space.

T["a Unicode space after a label or a timestamp reads as a space"] = function()
  local nbsp = "\194\160"
  -- A: a reply written with a no-break space is a reply, not a third sentence.
  local data = { segments = { machine_seg(0, "Hej alla. Vad sa du?") } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", "SPEAKER_00:" .. nbsp .. "Mm." }, data),
    {}
  )
  -- B: the note of an untimed insert is carried to the reply with a no-break space.
  local note = { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "Mm.", note = "avlyssnat" }
  expect.equality(
    all_problems(
      { HEJ, "SPEAKER_01:" .. nbsp .. "Mm." },
      { segments = { machine_seg(0, "Hej alla.") } },
      { insert = { note } }
    ),
    {}
  )
  -- C: cut words and a speaker change are accepted with the no-break space too.
  expect.equality(
    all_problems(
      { "[00:00.00] SPEAKER_00: Vi ses", "SPEAKER_01:" .. nbsp .. "Mm." },
      { segments = { machine_seg(0, "Vi ses sen igen") } }
    ),
    {}
  )
  -- Other Unicode spaces, also after the timestamp, and inside the text.
  expect.equality(
    all_problems(
      { "[00:00.00]\227\128\128SPEAKER_00:\227\128\128Hej\226\128\131alla.", "SPEAKER_01:\226\128\137Mm." },
      { segments = { machine_seg(0, "Hej alla.") } }
    ),
    {}
  )
  -- An empty label followed by a Unicode space is an empty label line.
  expect.equality(
    all_problems({ HEJ, "SPEAKER_01:" .. nbsp }, { segments = { machine_seg(0, "Hej alla.") } }),
    { "empty_label@2" }
  )
end

T["the label and the text keep their own characters when a Unicode space follows the label"] = function()
  -- An unknown label with a no-break space is reported with the label as written.
  local problems = proof_rules.save_problems(
    { "[00:00.00] Bo\194\160Ek:\194\160Hej alla." },
    { segments = proof_rules.machine_segments({ segments = { machine_seg(0, "Hej alla.") } }) }
  )
  expect.equality(problems[1].rule, "unknown_label")
  expect.equality(problems[1].label, "Bo\194\160Ek")
end

T["a name in speakers for a label no segment has is refused, and the advice removes it"] = function()
  local data = { segments = { machine_seg(0, "Hej alla.") } }
  local names = { speakers = { SPEAKER_00 = "Anna", SPEAKER_02 = "Eva" } }
  local problems = proof_rules.save_problems(
    { HEJ },
    { segments = proof_rules.machine_segments(data), corrections = names }
  )
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_unknown_speaker")
  expect.equality(problems[1].labels, { "SPEAKER_02" })
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(
    text:find("SPEAKER_02", 1, true) ~= nil and text:find("remove the name from `speakers`", 1, true) ~= nil,
    true
  )
  -- Advice 1: the name removed.
  expect.equality(all_problems({ HEJ }, data, { speakers = { SPEAKER_00 = "Anna" } }), {})
  -- Advice 2: a line with that label restored, as a new reply, a speaker change or a label.
  expect.equality(all_problems({ HEJ, "SPEAKER_02: Mm." }, data, names), {})
  local two = { segments = { machine_seg(0, "Hej. Alla.") } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_02: Alla." }, two, names), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_02: Hej alla." }, data, names), {})
  -- A label of the transcript counts even when the file left its only segment out by a merge.
  local merged = { segments = { machine_seg(0, "Hej alla."), machine_seg(5, "Ja visst.", "SPEAKER_01") } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Hej alla. Ja visst." }, merged, { speakers = { SPEAKER_01 = "Bo" } }),
    {}
  )
  -- The last step: any other problem of the file comes first and hides it.
  expect.equality(all_problems({ HEJ, "[00:09.00] SPEAKER_00: Okej." }, data, names), { "unmatched_timestamp@2" })
  -- Several labels are listed together, in order.
  local both = proof_rules.save_problems({ HEJ }, {
    segments = proof_rules.machine_segments(data),
    corrections = { speakers = { SPEAKER_03 = "A", SPEAKER_02 = "B" } },
  })
  expect.equality(both[1].labels, { "SPEAKER_02", "SPEAKER_03" })
end

-- Word parts (krissen/hljod#25, #26): speaker changes anywhere between words, a first line with
-- a label and no text, merges across a segment without start time, existing `parts` rules and
-- their notes. scripts/crosscheck-proof.py (word_part_cases) records the same cases for hljod.

local PARTS_DATA = { segments = { machine_seg(0, "Hej alla. Vad sa du?"), machine_seg(5, "Okej då.") } }
local OKEJ = "[00:05.00] SPEAKER_00: Okej då."
local FIRST = { speaker = "SPEAKER_00", words = { 0, 2 }, text = "Hej alla." }
local REPLY = { speaker = "SPEAKER_01", words = { 2, 2 }, text = "Mm." }
local LAST = { speaker = "SPEAKER_00", words = { 2, 5 }, text = "Vad sa du?" }

T["a missed reply inside a segment, and speaker changes word by word, are accepted"] = function()
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Hej alla. Vad", "SPEAKER_01: Mm.", "SPEAKER_00: sa du?", OKEJ }, PARTS_DATA),
    {}
  )
  expect.equality(
    all_problems({
      "[00:00.00] SPEAKER_00: Hej",
      "SPEAKER_01: alla.",
      "SPEAKER_00: Vad",
      "SPEAKER_01: sa",
      "SPEAKER_00: du?",
      OKEJ,
    }, PARTS_DATA),
    {}
  )
  -- Between two speaker changes, and in a sentence that was rewritten.
  expect.equality(
    all_problems({ HEJ, "SPEAKER_01: Vad", "SPEAKER_02: Mm.", "SPEAKER_01: sa du?", OKEJ }, PARTS_DATA),
    {}
  )
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Vad sa ni?", OKEJ }, PARTS_DATA), {})
end

T["a first line with a label and no text is read, with or without a space after the label"] = function()
  for _, first in ipairs({ "[00:00.00] SPEAKER_00:", "[00:00.00] SPEAKER_00: " }) do
    expect.equality(all_problems({ first, "SPEAKER_01: Hej alla. Vad sa du?", OKEJ }, PARTS_DATA), {})
  end
  -- An empty label on a line of its own in the middle of a row still loses nothing it could keep.
  expect.equality(all_problems({ HEJ, "SPEAKER_01:", "SPEAKER_00: Vad sa du?", OKEJ }, PARTS_DATA), { "empty_label@2" })
  -- A name nobody knows is text of the line above, not a speaker.
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00:", "Anna: Hej alla. Vad sa du?", OKEJ }, PARTS_DATA), {})
end

T["a label only an empty first line has is no speaker of the file"] = function()
  local names = { speakers = { SPEAKER_02 = "Eva" } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_02:", "SPEAKER_01: Hej alla. Vad sa du?", OKEJ }, PARTS_DATA, names),
    { "corrections_unknown_speaker" }
  )
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_02: Hej alla.", "SPEAKER_01: Vad sa du?", OKEJ }, PARTS_DATA, names),
    {}
  )
end

T["a segment without start time is merged without a rule, and a rule by hand for it is refused"] = function()
  local data = {
    segments = {
      { start = 0, ["end"] = 1, text = "Hej.", speaker = "SPEAKER_00" },
      { ["end"] = 9, text = "Ja.", speaker = "SPEAKER_00" },
      { start = 5, ["end"] = 6, text = "Nej.", speaker = "SPEAKER_00" },
    },
  }
  local lines = { "[00:00.00] SPEAKER_00: Hej. Ja.", "[00:05.00] SPEAKER_00: Nej." }
  expect.equality(all_problems(lines, data), {})
  local problems = proof_rules.save_problems(lines, {
    segments = proof_rules.machine_segments(data),
    corrections = { segments = { ["00:09"] = { merge = "previous" } } },
  })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_merge_without_start")
  expect.equality(proof_rules.save_problem_text(problems[1]):find("00:09", 1, true) ~= nil, true)
  -- A merge by hand of a segment with a start time is accepted.
  local joined = { "[00:00.00] SPEAKER_00: Hej alla. Vad sa du? Okej då." }
  expect.equality(all_problems(joined, PARTS_DATA, { segments = { ["00:05"] = { merge = "previous" } } }), {})
end

T["existing parts rules are read: valid ones carry, stale and invalid ones are refused"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", OKEJ }
  local rule = { segments = { ["00:00"] = { parts = { FIRST, REPLY, LAST } } } }
  expect.equality(all_problems(lines, PARTS_DATA, rule), {})
  -- The machine words are not the ones the rule was made for.
  local other = { segments = { machine_seg(0, "Hej alla. Vad sa ni då?"), machine_seg(5, "Okej då.") } }
  expect.equality(all_problems(lines, other, rule), { "corrections_stale_parts" })
  -- A rule hljod's reader does not accept (a part without text).
  local invalid = { segments = { ["00:00"] = { parts = { { speaker = "SPEAKER_00", words = { 0, 2 } } } } } }
  local problems =
    proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(PARTS_DATA), corrections = invalid })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_invalid_parts")
end

T["notes on parts are carried, and a lost one is refused"] = function()
  local noted = {
    segments = { ["00:00"] = { parts = { FIRST, vim.tbl_extend("force", REPLY, { note = "hörs knappt" }), LAST } } },
  }
  local with_reply = { "[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", OKEJ }
  expect.equality(all_problems(with_reply, PARTS_DATA, noted), {})
  -- The reply is gone, or its words are not the same.
  expect.equality(all_problems({ HEJ .. " Vad sa du?", OKEJ }, PARTS_DATA, noted), { "corrections_orphan_insert_note" })
  expect.equality(
    all_problems({ HEJ, "SPEAKER_01: Jaså.", "SPEAKER_00: Vad sa du?", OKEJ }, PARTS_DATA, noted),
    { "corrections_orphan_insert_note" }
  )
  -- The note of a part that has words is carried when its words stay.
  local part_note = {
    segments = {
      ["00:00"] = { parts = { FIRST, { speaker = "SPEAKER_01", words = { 2, 5 }, text = "Vad sa du?", note = "n" } } },
    },
  }
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Vad sa du?", OKEJ }, PARTS_DATA, part_note), {})
end

T["the cost of a changed word is hljod's, and the bounds that spare the comparison change nothing"] = function()
  -- Values from hljod's _word_change_cost (scripts/crosscheck-proof.py --costs compares 60000 pairs).
  local pairs_of_words = {
    { "hej", "hejsan", 60 },
    { "tack", "tak", 49 },
    { "åsa", "asa", 60 },
    { "straße", "strasse", 54 },
    { "ja", "nej", 100 },
    { "alla", "olla", 55 },
    { "sa", "så", 70 },
    { "aaaa", "aaab", 55 },
    { "abcd", "dcba", 100 },
    { "läromedel", "läromedlet", 49 },
    { "x_y", "xy", 52 },
    { "ab", "ba", 70 },
    { "och", "att", 100 },
    { "miljoner", "miljon", 49 },
  }
  for _, case in ipairs(pairs_of_words) do
    expect.equality(proof_rules.word_change_cost(case[1], case[2]), case[3])
    expect.equality(proof_rules.word_change_cost_unbounded(case[1], case[2]), case[3])
  end
  expect.equality(proof_rules.word_change_cost("hej", "hej"), 0)
  -- With and without the bounds on many pairs: small alphabets (alike by chance), a changed,
  -- added, dropped or swapped letter, repeated letters, and letters outside the mask (a to z, å, ä, ö).
  math.randomseed(11)
  local alphabets = { "ab", "abc", "aeinrst", "abcdefghijklmnopqrstuvwxyz", "aeiouåäöstrnl", "aåbß1-é" }
  local function chars_of(word)
    return vim.fn.split(word, "\\zs")
  end
  local differ = 0
  for _ = 1, 20000 do
    local letters = chars_of(alphabets[math.random(#alphabets)])
    local function word(low, high)
      local out = {}
      for k = 1, math.random(low, high) do
        out[k] = letters[math.random(#letters)]
      end
      return out
    end
    local old = word(1, 12)
    local new = vim.deepcopy(old)
    local kind = math.random(6)
    if kind == 1 then
      new = word(1, 12)
    elseif kind == 2 then
      new[math.random(#new)] = letters[math.random(#letters)]
    elseif kind == 3 then
      table.insert(new, math.random(#new + 1), letters[math.random(#letters)])
    elseif kind == 4 and #new > 1 then
      table.remove(new, math.random(#new))
    elseif kind == 5 and #new > 1 then
      local at = math.random(#new - 1)
      new[at], new[at + 1] = new[at + 1], new[at]
    else
      vim.list_extend(new, new)
    end
    local a, b = table.concat(old), table.concat(new)
    if proof_rules.word_change_cost(a, b) ~= proof_rules.word_change_cost_unbounded(a, b) then
      differ = differ + 1
    end
  end
  expect.equality(differ, 0)
end

T["a save that needs more than its limit of counted work leaves the rows out, the same every time"] = function()
  -- One row of many words joined by removed timestamps, with the labels kept: the alignment
  -- of it is beyond the limit, so the row is not judged (and a problem in it is not warned about).
  local segments, lines = {}, {}
  for index = 1, 700 do
    local words = {}
    for word = 1, 10 do
      words[word] = "w" .. index .. "x" .. word
    end
    local text = table.concat(words, " ") .. "."
    segments[index] = machine_seg(index * 5, text)
    local shown = index == 2 and "helt annat" or text
    local label = index % 2 == 0 and "SPEAKER_01: " or "SPEAKER_00: "
    lines[index] = index == 1 and ("[00:05.00] SPEAKER_00: " .. shown) or (label .. shown)
  end
  local machine_data = proof_rules.machine_segments({ segments = segments })
  local first = proof_rules.save_problems(lines, { segments = machine_data })
  expect.equality(#first, 0)
  expect.equality(proof_rules.last_run.skipped, 1)
  local again = proof_rules.save_problems(lines, { segments = machine_data })
  expect.equality(again, first)
  expect.equality(proof_rules.last_run.work, 0)
  -- A limit of work that is spent in the middle of a row gives the same: nothing is said of it.
  local saved = proof_rules.work_limit
  proof_rules.work_limit = 100000
  local few = {}
  for index = 1, 12 do
    few[index] = lines[index]
  end
  local small = proof_rules.save_problems(few, { segments = machine_data })
  proof_rules.work_limit = saved
  expect.equality(#small, 0)
  expect.equality(proof_rules.last_run.skipped, 1)
end

T["every rule has wording"] = function()
  local rules = {
    "inline_timestamp",
    "inline_label",
    "strong_emphasis",
    "unknown_label",
    "malformed_timestamp",
    "orphan_line",
    "empty_label",
    "unmatched_timestamp",
    "leading_segment_missing",
    "empty_file",
    "merged_segment_without_words",
    "segments_start_together",
    "ambiguous_key",
    "text_added_to_empty",
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_unknown_speaker",
    "corrections_orphan_part_note",
    "corrections_invalid_parts",
    "corrections_stale_parts",
    "corrections_merge_without_start",
  }
  for _, rule in ipairs(rules) do
    local text =
      proof_rules.save_problem_text({ rule = rule, lnum = 3, at = "00:01", label = "Anna", key = "00:05", count = 2 })
    expect.equality(text ~= rule and #text > 20, true)
  end
end

T["machine_segments reads a list or an object, and fills in missing speakers"] = function()
  local segments =
    proof_rules.machine_segments({ { start = 61.4, ["end"] = 62, text = " hej ", speaker = vim.NIL }, { text = "x" } })
  expect.equality(segments[1].time, "01:01")
  expect.equality(segments[1].speaker, "UNKNOWN")
  expect.equality(segments[1].text, "hej")
  expect.equality(segments[2].start, nil)
  expect.equality(segments[2].time, "")
  expect.equality(#proof_rules.machine_segments({ segments = { { start = 1 } } }), 1)
  -- Python's round(): halves go to the even second.
  expect.equality(proof_rules.machine_segments({ { start = 0.5 }, { start = 1.5 }, { start = 2.5 } })[3].time, "00:02")
  expect.equality(proof_rules.machine_segments({ { start = 3600 } })[1].time, "01:00:00")
end

-- subs.warn_proof_problems / on_buf_write: reading the files next to the clip.

local function capture_notify(run)
  local messages = {}
  local original = vim.notify
  vim.notify = function(message)
    messages[#messages + 1] = message
  end
  local ok, err = pcall(run)
  vim.notify = original
  if not ok then
    error(err, 0)
  end
  return messages
end

--- A clip directory with the samtal JSON and a proofreading buffer holding `lines`.
local function open_clip(lines)
  local dir = helpers.fixture_dir("save-warnings")
  vim.fn.system({ "cp", FIXTURE .. "/samtal_raw.json", dir .. "/samtal_raw.json" })
  local path = dir .. "/samtal_proof.txt"
  vim.fn.writefile(lines, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  return dir, vim.api.nvim_get_current_buf()
end

T["the save check warns once per problem with the line number"] = function()
  local lines = edit(base, 3, "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?")
  lines = edit(lines, 5, "[00:10.50] SPEAKER_00: Innan dess var jag vikarie i Kristinehamn.")
  local _, bufnr = open_clip(lines)
  local messages = capture_notify(function()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end)
  -- hljod lists the unknown label and the timestamp that matches nothing together.
  expect.equality(#messages, 2)
  expect.equality(messages[1]:find("line 3", 1, true) ~= nil, true)
  expect.equality(messages[1]:find("Anna", 1, true) ~= nil, true)
  expect.equality(messages[2]:find("line 5", 1, true) ~= nil, true)
  vim.cmd("bwipeout! " .. bufnr)
end

T["a clean file gives no message, and a missing JSON skips the machine rules"] = function()
  local dir, bufnr = open_clip(base)
  expect.equality(#capture_notify(function()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end), 0)
  os.remove(dir .. "/samtal_raw.json")
  vim.api.nvim_buf_set_lines(
    bufnr,
    2,
    3,
    false,
    { "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?" }
  )
  expect.equality(#capture_notify(function()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end), 0)
  vim.cmd("bwipeout! " .. bufnr)
end

T["corrections.json next to the clip is read; an unreadable one warns once"] = function()
  local dir, bufnr = open_clip(base)
  vim.fn.writefile({ vim.json.encode({ global = { a = "b" } }) }, dir .. "/corrections.json")
  local session = {}
  local messages = capture_notify(function()
    subs.warn_proof_problems(session, bufnr)
  end)
  expect.equality(#messages, 1)
  expect.equality(messages[1]:find("corrections.json", 1, true) ~= nil, true)
  vim.fn.writefile({ "{ not json" }, dir .. "/corrections.json")
  messages = capture_notify(function()
    subs.warn_proof_problems(session, bufnr)
    subs.warn_proof_problems(session, bufnr)
  end)
  expect.equality(#messages, 1)
  expect.equality(messages[1]:find("unreadable", 1, true) ~= nil, true)
  -- Two corrections files next to the clip: which one hljod reads is open, so neither is.
  vim.fn.writefile({ vim.json.encode({ global = { a = "b" } }) }, dir .. "/corrections.json")
  vim.fn.writefile({ vim.json.encode({}) }, dir .. "/samtal_corrections.json")
  expect.equality(#capture_notify(function()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end), 0)
  vim.cmd("bwipeout! " .. bufnr)
end

T["many problems are capped with a count"] = function()
  local lines = {}
  for index, line in ipairs(base) do
    lines[index] = line:gsub("SPEAKER_0%d: ", "Anna: ", 1)
  end
  local _, bufnr = open_clip(lines)
  local messages = capture_notify(function()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end)
  expect.equality(#messages, 9)
  expect.equality(messages[9]:find("more problems", 1, true) ~= nil, true)
  vim.cmd("bwipeout! " .. bufnr)
end

T["saving warns without blocking, and an orphan line is warned about once"] = function()
  local lines = { "orphan", unpack(base) }
  lines = edit(lines, 4, "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?")
  local dir, bufnr = open_clip(lines)
  local session = {
    bufnr = bufnr,
    revised_srt = dir .. "/samtal_proof.srt",
    original_srt = dir .. "/samtal.srt",
  }
  local messages = capture_notify(function()
    subs.on_buf_write(session, bufnr)
  end)
  local orphan, label = 0, 0
  for _, message in ipairs(messages) do
    if message:find("orphan", 1, true) then
      orphan = orphan + 1
    end
    if message:find("Anna", 1, true) then
      label = label + 1
    end
  end
  -- hljod reports every line the parse stops at together: the orphan line from the
  -- save warning that already exists, the unknown label from the new one.
  expect.equality(orphan, 1)
  expect.equality(label, 1)
  expect.equality(vim.fn.filereadable(session.revised_srt), 1)
  vim.cmd("bwipeout! " .. bufnr)
end

-- The order of judgement and the cost of the word diff (krissen/hljod.nvim#40). A row of many
-- words must not use up the counted work that the short rows after it need, and the word diff
-- is counted by its steps (it looks at every place a common word stands, again at each level
-- of its recursion), not by the one pass of cells that the table of the row is charged.

--- "[MM:SS.00] " for a time in whole seconds.
local function stamp(seconds)
  return string.format("[%02d:%02d.00] ", math.floor(seconds / 60), seconds % 60)
end

--- A file of rows after the issue's case 1: a row of `long` segments of ten words each with the
--- labels kept (the first line stamped), a row of two segments, and a row of two whose second
--- segment keeps none of its words. `at` is where the long row stands among the three: "first",
--- "middle" or "last". Returns the machine data, the lines, the line of the third row and the
--- time column of its second segment.
local function long_row_file(long, at)
  local segments = {}
  local order =
    { first = { "long", "pair", "gone" }, middle = { "pair", "long", "gone" }, last = { "pair", "gone", "long" } }
  local lines, index, target = {}, 0, nil
  local target_time
  for _, kind in ipairs(order[at]) do
    local count = kind == "long" and long or 2
    local first_line = #lines + 1
    for member = 1, count do
      index = index + 1
      local words = {}
      for word = 1, 10 do
        words[word] = "w" .. index .. "x" .. word
      end
      local text = table.concat(words, " ") .. "."
      segments[index] = machine_seg(index * 5, text, index % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
      local shown = text
      if kind == "gone" and member == 2 then
        shown = "helt annat ord"
        target, target_time = first_line, string.format("%02d:%02d", math.floor(index * 5 / 60), index * 5 % 60)
      end
      lines[#lines + 1] = (member == 1 and stamp(index * 5) or "") .. segments[index].speaker .. ": " .. shown
    end
  end
  return proof_rules.machine_segments({ segments = segments }), lines, target, target_time
end

for _, at in ipairs({ "first", "middle", "last" }) do
  T["a long row " .. at .. " does not silence the short rows (hljod.nvim#40)"] = function()
    local data, lines, target, target_time = long_row_file(500, at)
    local problems = proof_rules.save_problems(lines, { segments = data })
    expect.equality(#problems, 1)
    expect.equality(problems[1].rule, "merged_segment_without_words")
    expect.equality(problems[1].lnum, target)
    expect.equality(problems[1].at, target_time)
    -- Only the long row is left out.
    expect.equality(proof_rules.last_run.rows, 3)
    expect.equality(proof_rules.last_run.skipped, 1)
  end
end

T["the rows left out and the problems are the same on every run"] = function()
  local data, lines = long_row_file(500, "middle")
  local first = proof_rules.save_problems(lines, { segments = data })
  local run = vim.deepcopy(proof_rules.last_run)
  local again = proof_rules.save_problems(lines, { segments = data })
  expect.equality(again, first)
  expect.equality(proof_rules.last_run, run)
  expect.equality(run.skipped, 1)
end

--- A deterministic pseudo-random number from 1 to `limit` (xorshift32, so that the same files
--- are made on every run and every machine).
local function lcg(seed)
  local state = seed
  return function(limit)
    state = bit.bxor(state, bit.lshift(state, 13))
    state = bit.bxor(state, bit.rshift(state, 17))
    state = bit.bxor(state, bit.lshift(state, 5))
    return bit.band(state, 0x7fffffff) % limit + 1
  end
end

T["the word diff is counted by its steps (hljod.nvim#40)"] = function()
  -- One row of 300 segments of `ja` and `nej`, a tenth of the words changed, one segment (the
  -- 150th, at 12:30) of other words that the file does not keep. The table of the row is 9 million cells;
  -- the diff of a vocabulary of two words looks at far more places than that.
  local draw = lcg(40)
  local segments, lines = {}, {}
  for index = 1, 300 do
    local words, shown = {}, {}
    for word = 1, 10 do
      words[word] = draw(2) == 1 and "ja" or "nej"
      shown[word] = draw(10) == 1 and (words[word] == "ja" and "nej" or "ja") or words[word]
    end
    local text = table.concat(words, " ")
    local file_text = table.concat(shown, " ")
    if index == 150 then
      text = "kanske vilket kanske vilket kanske vilket kanske vilket kanske vilket"
      file_text = "ja ja ja ja ja ja ja ja ja ja"
    end
    segments[index] = machine_seg(index * 5, text, index % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
    lines[index] = (index == 1 and stamp(5) or "") .. segments[index].speaker .. ": " .. file_text
  end
  local data = proof_rules.machine_segments({ segments = segments })
  local cells = 3000 * 3000
  local saved = proof_rules.work_limit
  -- With room for everything the row is judged, its merged segment found, and the work is
  -- counted well beyond the cells of the table.
  proof_rules.work_limit = 1e12
  local problems = proof_rules.save_problems(lines, { segments = data })
  local needed = proof_rules.last_run.work
  expect.equality(proof_rules.last_run.skipped, 0)
  local says = {}
  for _, problem in ipairs(problems) do
    says[problem.at] = problem.rule
  end
  expect.equality(says["12:30"], "merged_segment_without_words")
  expect.equality(needed > 1.5 * cells, true)
  -- With room for the table and some of the diff, the row is left out whole: no partial
  -- result, and the work stays at the limit (up to the steps of one word of the diff).
  proof_rules.work_limit = cells + 1000000
  problems = proof_rules.save_problems(lines, { segments = data })
  proof_rules.work_limit = saved
  expect.equality(#problems, 0)
  expect.equality(proof_rules.last_run.skipped, 1)
  expect.equality(proof_rules.last_run.work >= cells + 1000000, true)
  expect.equality(proof_rules.last_run.work <= cells + 1000000 + 4000, true)
end

T["when no row is left out the result is the one a limit with room for everything gives"] = function()
  local saved = proof_rules.work_limit
  local function pair(lines, data)
    proof_rules.work_limit = saved
    local limited = proof_rules.save_problems(lines, { segments = data })
    local skipped = proof_rules.last_run.skipped
    local work = proof_rules.last_run.work
    proof_rules.work_limit = 1e12
    local reference = proof_rules.save_problems(lines, { segments = data })
    proof_rules.work_limit = saved
    return limited, reference, skipped, work
  end
  local compared, with_problems, with_work = 0, 0, 0
  local function check(lines, data)
    local limited, reference, skipped, work = pair(lines, data)
    expect.equality(skipped, 0)
    expect.equality(limited, reference)
    compared = compared + 1
    if #limited > 0 then
      with_problems = with_problems + 1
    end
    if work > 0 then
      with_work = with_work + 1
    end
  end
  -- The fixture with a timestamp removed, a line deleted or text rewritten, line by line.
  for number = 1, #base do
    local text = base[number]:gsub("^%[[^%]]*%] ", "")
    check(edit(base, number, text), machine)
    check(edit(base, number, { text, "SPEAKER_01: Mm." }), machine)
    check(edit(base, number, "Helt annat."), machine)
  end
  -- Small random files: merged segments, second speakers, missed replies, rewritten words.
  local draw = lcg(7)
  local pool = { "ja", "nej", "och", "men", "jo", "alltså", "kanske", "visst", "okej" }
  for _ = 1, 40 do
    local segments, lines = {}, {}
    for index = 1, 12 do
      local words = {}
      for word = 1, 1 + draw(5) do
        words[word] = pool[draw(#pool)]
      end
      segments[index] = machine_seg(index * 5, table.concat(words, " "), "SPEAKER_0" .. draw(2) - 1)
      local shown = draw(6) == 1 and "helt annat" or table.concat(words, " ")
      local label = draw(3) == 1 and "SPEAKER_0" .. draw(2) - 1 or segments[index].speaker
      local stamped = draw(3) ~= 1
      lines[#lines + 1] = (stamped and stamp(index * 5) or "") .. label .. ": " .. shown
      if draw(8) == 1 then
        lines[#lines + 1] = "SPEAKER_0" .. draw(2) - 1 .. ": Mm."
      end
    end
    if not lines[1]:find("^%[") then
      lines[1] = stamp(5) .. lines[1]
    end
    check(lines, proof_rules.machine_segments({ segments = segments }))
  end
  -- The comparison must have seen what it is about: problems, and rows that needed a table.
  expect.equality(with_problems > 10, true)
  expect.equality(with_work > 20, true)
  expect.equality(compared, 3 * #base + 40)
end

--- Rows of merged segments, as in the review of hljod.nvim#47: each spec is { count, speakers,
--- vocabulary, change }, one row of `count` segments (the first line stamped, the labels of one
--- speaker or alternating between two), the machine's words `ord1`..`ord<vocabulary>` drawn
--- evenly, `change` tenths of the words of the file changed. The last segment of each row has
--- words of its own that the file does not keep. A second to a segment, so that no time column
--- needs an hour. Returns the machine data, the lines and the time column of the last segment
--- of each row.
local function merged_rows(specs, seed)
  local draw = lcg(seed)
  local segments, lines, last_times = {}, {}, {}
  local index = 0
  for _, spec in ipairs(specs) do
    local count, speakers, vocabulary, change = unpack(spec)
    for member = 1, count do
      index = index + 1
      local words, shown = {}, {}
      for word = 1, 10 do
        words[word] = member == count and "bort" .. index .. "x" .. word or "ord" .. draw(vocabulary)
        shown[word] = draw(10) <= change and "ord" .. draw(vocabulary) or words[word]
      end
      local speaker = speakers == 1 and "SPEAKER_00" or (index % 2 == 0 and "SPEAKER_01" or "SPEAKER_00")
      segments[index] = machine_seg(index, table.concat(words, " "), speaker)
      local text = table.concat(shown, " ")
      if member == count then
        text = "helt annat ord"
        last_times[#last_times + 1] = string.format("%02d:%02d", math.floor(index / 60), index % 60)
      end
      lines[#lines + 1] = (member == 1 and stamp(index) or "") .. speaker .. ": " .. text
    end
  end
  return proof_rules.machine_segments({ segments = segments }), lines, last_times
end

--- The `at` of the merged_segment_without_words problems, as a set.
local function words_gone_at(problems)
  local at = {}
  for _, problem in ipairs(problems) do
    if problem.rule == "merged_segment_without_words" then
      at[problem.at] = true
    end
  end
  return at
end

T["a row of one speaker is not charged for a table it does not build (hljod.nvim#47)"] = function()
  -- Timestamps removed inside one person's long turn: one run, so no alignment table, only the
  -- word diff. The row of 540 segments is 29 million cells, but the diff is a few thousand units.
  local data, lines, last_times = merged_rows({ { 540, 1, 2000, 1 } }, 3)
  local found_at = words_gone_at(proof_rules.save_problems(lines, { segments = data }))
  expect.equality(proof_rules.last_run.skipped, 0)
  expect.equality(found_at[last_times[1]], true)
  expect.equality(proof_rules.last_run.work < 2000000, true)
end

T["rows of one speaker do not silence a row of two (hljod.nvim#47)"] = function()
  -- Seven rows of 200 segments of one speaker, then one of 210 with two: the first seven cost
  -- little, and the last needs a table of 4.4 million cells that fits.
  local specs = {}
  for row = 1, 7 do
    specs[row] = { 200, 1, 400, 1 }
  end
  specs[8] = { 210, 2, 20, 1 }
  local data, lines, last_times = merged_rows(specs, 4)
  local found_at = words_gone_at(proof_rules.save_problems(lines, { segments = data }))
  expect.equality(proof_rules.last_run.rows, 8)
  expect.equality(proof_rules.last_run.skipped, 0)
  for _, time in ipairs(last_times) do
    expect.equality(found_at[time], true)
  end
end

T["many rows of one speaker are all judged (hljod.nvim#47)"] = function()
  local specs = {}
  for row = 1, 15 do
    specs[row] = { 200, 1, 2000, 1 }
  end
  local data, lines, last_times = merged_rows(specs, 6)
  local found_at = words_gone_at(proof_rules.save_problems(lines, { segments = data }))
  expect.equality(proof_rules.last_run.rows, 15)
  expect.equality(proof_rules.last_run.skipped, 0)
  for _, time in ipairs(last_times) do
    expect.equality(found_at[time], true)
  end
  expect.equality(proof_rules.last_run.work < 2000000, true)
end

--- One row of 40 segments of `ja` and `nej` of one speaker with a tenth of the words changed
--- and a note on the part "ja nej ja" of the first segment, the case of the review: the diffs
--- that place the note look at every place `ja` and `nej` stand.
local function noted_row()
  local draw = lcg(10)
  local segments, lines = {}, {}
  for index = 1, 40 do
    local words, shown = {}, {}
    for word = 1, 10 do
      words[word] = draw(2) == 1 and "ja" or "nej"
      shown[word] = draw(10) == 1 and (words[word] == "ja" and "nej" or "ja") or words[word]
    end
    segments[index] = machine_seg(index * 5, table.concat(words, " "))
    lines[index] = (index == 1 and stamp(5) or "") .. "SPEAKER_00: " .. table.concat(shown, " ")
  end
  lines[40] = "SPEAKER_00: " .. segments[40].text
  local corrections = {
    segments = {
      ["00:05"] = {
        parts = {
          { speaker = "SPEAKER_00", words = { 0, 10 }, old = segments[1].text, text = "ja nej ja", note = "n" },
        },
      },
    },
  }
  return proof_rules.machine_segments({ segments = segments }), lines, corrections
end

T["the diffs that place a note are counted, and a spent limit there says nothing (hljod.nvim#47)"] = function()
  local data, lines, corrections = noted_row()
  local saved = proof_rules.work_limit
  proof_rules.work_limit = 1e12
  local reference = proof_rules.save_problems(lines, { segments = data, corrections = corrections })
  local needed = proof_rules.last_run.work
  expect.equality(proof_rules.last_run.notes_left_out, false)
  expect.equality(#reference, 1)
  expect.equality(reference[1].rule, "corrections_orphan_part_note")
  -- The diffs of the note are the most of it: the rows alone are a few hundred thousand units.
  expect.equality(needed > 4000000, true)
  proof_rules.work_limit = 1500000
  local problems = proof_rules.save_problems(lines, { segments = data, corrections = corrections })
  proof_rules.work_limit = saved
  expect.equality(problems, {})
  expect.equality(proof_rules.last_run.notes_left_out, true)
  expect.equality(proof_rules.last_run.skipped, 0)
  expect.equality(proof_rules.last_run.work >= 1500000, true)
  expect.equality(proof_rules.last_run.work <= 1500000 + 5000, true)
end

T["the counted work follows the steps taken, for one run, several and a note (hljod.nvim#47)"] = function()
  -- The Lua VM's instructions, counted by a hook with the compiler off, per unit of work. A
  -- loop that is not counted shows as a ratio many times too high: a note whose diffs were not
  -- counted took 120 to 250 instructions a unit, the kinds of row here 8 to 34. They are within
  -- a factor of 6 of each other, not a smaller one: the diff's loop is cheap per instruction when
  -- compiled and the table's is not, which is why a step is a third of a unit.
  local function per_unit(data, lines, corrections)
    local saved = proof_rules.work_limit
    proof_rules.work_limit = 1e12
    local steps = 0
    jit.off()
    jit.flush()
    debug.sethook(function()
      steps = steps + 1000
    end, "", 1000)
    proof_rules.save_problems(lines, { segments = data, corrections = corrections })
    debug.sethook(nil, "")
    jit.on()
    proof_rules.work_limit = saved
    return steps / proof_rules.last_run.work, proof_rules.last_run.work
  end
  local ratios = {}
  local function add(name, data, lines, corrections)
    local ratio, work = per_unit(data, lines, corrections)
    -- Enough work that the rest of the save (reading the lines) does not count.
    expect.equality(work > 300000, true)
    ratios[name] = ratio
  end
  local data, lines = merged_rows({ { 100, 1, 2, 1 } }, 21)
  add("one run", data, lines)
  data, lines = merged_rows({ { 60, 2, 2, 1 } }, 22)
  add("several runs", data, lines)
  data, lines = merged_rows({ { 60, 2, 400, 1 } }, 23)
  add("several runs, many words", data, lines)
  local noted_data, noted_lines, corrections = noted_row()
  add("a note", noted_data, noted_lines, corrections)
  local low, high = math.huge, 0
  for _, ratio in pairs(ratios) do
    low, high = math.min(low, ratio), math.max(high, ratio)
  end
  expect.equality(high / low < 6, true)
end

T["a noted text longer than the runs gives no units back (hljod.nvim#47)"] = function()
  -- An old corrections.json that merged 100 segments of ten words and has a note on the whole
  -- text, and a file with the segments as rows of their own: the note's text is longer than any
  -- run, and the scan for it once charged a negative amount for each run.
  local segments, lines, words = {}, {}, {}
  local corrections = { segments = {} }
  for index = 1, 100 do
    local row = {}
    for word = 1, 10 do
      row[word] = "ord" .. index .. "x" .. word
      words[#words + 1] = row[word]
    end
    segments[index] = machine_seg(index * 2, table.concat(row, " "))
    lines[index] = stamp(index * 2) .. "SPEAKER_00: " .. segments[index].text
    if index > 1 then
      corrections.segments[string.format("%02d:%02d", math.floor(index * 2 / 60), index * 2 % 60)] =
        { merge = "previous" }
    end
  end
  corrections.segments["00:02"] =
    { parts = { { speaker = "SPEAKER_00", words = { 0, 1000 }, text = table.concat(words, " "), note = "n" } } }
  local data = proof_rules.machine_segments({ segments = segments })
  local problems = proof_rules.save_problems(lines, { segments = data, corrections = corrections })
  expect.equality(proof_rules.last_run.skipped, 0)
  expect.equality(proof_rules.last_run.notes_left_out, false)
  -- The note has no place (its text is in no run), which is said; and the work is counted up.
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "corrections_orphan_part_note")
  -- Work is only ever added: every word of the file is looked at at least once, and spend
  -- refuses a negative amount with an error, which would show here as a failed save.
  expect.equality(proof_rules.last_run.work >= #words, true)
end

T["equal replies at one place are charged for what is done (hljod.nvim#47)"] = function()
  -- 400 equal untimed replies after one segment, of two speakers in turn, one with a note: each
  -- used to meet every other one, a table and a sort for each, for a few units.
  local reply_count = 400
  local segments = { machine_seg(5, "ett tu tre.") }
  local lines = { stamp(5) .. "SPEAKER_00: ett tu fyra." }
  local inserts = {}
  for index = 1, reply_count do
    inserts[index] = {
      after = "00:05",
      untimed = true,
      speaker = "SPEAKER_0" .. index % 2 + 1,
      text = "Mm jo.",
      note = index == 1 and "n" or nil,
    }
    lines[#lines + 1] = "SPEAKER_0" .. index % 2 + 1 .. ": Mm jo."
  end
  local data = proof_rules.machine_segments({ segments = segments })
  local problems = proof_rules.save_problems(lines, { segments = data, corrections = { insert = inserts } })
  expect.equality(problems, {})
  expect.equality(proof_rules.last_run.notes_left_out, false)
  expect.equality(proof_rules.last_run.work < 300000, true)
  -- With a limit that is spent in the middle of it, the stage says nothing.
  local saved = proof_rules.work_limit
  proof_rules.work_limit = 20000
  problems = proof_rules.save_problems(lines, { segments = data, corrections = { insert = inserts } })
  proof_rules.work_limit = saved
  expect.equality(problems, {})
  expect.equality(proof_rules.last_run.notes_left_out, true)
end

-- The transcription marks (hljod#43 and #46, krissen/hljod@50379e9). The cases are those of hljod's
-- tests/test_transcription_marks.py that go through --proof; scripts/crosscheck-proof.py
-- (mark_cases, --marks) runs the same and random ones through hljod itself.

--- The words of a text without marks, and those that run on with a "+".
local function spoken(text, heard)
  local words, runs_on = proof_rules.read_marks(text, heard)
  for index in pairs(runs_on) do
    words[index] = words[index] .. "+"
  end
  return table.concat(words, " ")
end

T["marks are not words"] = function()
  for text, want in pairs({
    ["*så* bra"] = "så bra",
    ["(*helt otroligt*, ja)"] = "helt otroligt, ja",
    ["*o*trolig"] = "otrolig",
    ["<skrattar> ja"] = "ja",
    ["ja [skrattar högt]"] = "ja",
    ["templet.. men .. ja"] = "templet+ men+ ja",
    ["ja (2,5 s) nej (2s)"] = "ja+ nej+",
    ["ja... nej..... jo"] = "ja+ nej+ jo",
    ["(*hej* [skrattar])"] = "hej",
    ["huset= Alltså"] = "huset+ Alltså",
    ["↑så↑ ↓nej↓"] = "så nej",
    ["*↑så↑*"] = "så",
    ["ja (..) ([skrattar]) *..* ↑[skrattar]↑ = .. nej"] = "ja+ nej",
    ["ja ( ohörbart ) <Ohörbart> (OHÖRBART) ( ) nej"] = "ja (ohörbart) <Ohörbart> (OHÖRBART) () nej",
  }) do
    expect.equality(spoken(text), want)
  end
end

T["what is not a mark is text"] = function()
  local texts =
    { "*så", "så*", "* så *", "a * b * c", "5*3*2", "**så**", "***så***", "a < b och c > d", "2 s)", "(", ":)" }
  vim.list_extend(
    texts,
    { "<3>", "</b>", "<a href=x>", "<så!>", "<så: ja>", "[12]", "[så", "(2 S)", "5 = 3", "a=b" }
  )
  for _, text in ipairs(texts) do
    expect.equality(spoken(text), text == "5 = 3" and "5+ 3" or text)
  end
end

T["the classes of the marks are Python's: digits, letters and spaces of every script"] = function()
  expect.equality(spoken("٢*så* [Ölet] [٢a] [a٢] (٢ s) så"), "٢*så*+ så")
  expect.equality(spoken("<٢a> <a٢> [٢] [²] så"), "<٢a> [٢] så")
  -- A no-break space just inside is a space; in a sound only the ASCII space counts.
  expect.equality(spoken("*\194\160så* <a\194\160b>"), "* så* <a b>")
  -- Characters hljod reads with are text when the file has them.
  expect.equality(spoken("ja \238\128\128 ( ) \238\128\129 nej"), "ja \239\191\189 () \239\191\189 nej")
end

T["a comment in square brackets is free text with a letter in it"] = function()
  for _, comment in ipairs({
    "[trevande:]",
    "[syftar på: rektorn?]",
    "[syftar på “rektorn”]",
    "[rektorn…]",
    "[2 personer]",
    '["rektorn" är hunden]',
    "[50 % säkert]",
    "[jfr s. 12; se ovan!]",
  }) do
    expect.equality(spoken("jag " .. comment .. " vet"), "jag vet")
    -- What the machine wrote itself is words.
    expect.equality(spoken("jag " .. comment, "så " .. comment), "jag " .. comment)
  end
  expect.equality(spoken("jag [a\194\160b] vet"), "jag vet")
  -- The signs of the other marks end it, and the stand-ins hljod reads with.
  for _, text in ipairs({ "[a(b]", "[a)b]", "[a<b]", "[a>b]", "[a[b", "[a*b]" }) do
    expect.equality(spoken(text), text)
  end
end

T["the signs the machine wrote itself stay words when a text is compared with it"] = function()
  expect.equality(spoken("Nja... [Musik] (2 s) *ja* x..", "Nja... [Musik] (2 s) ja"), "Nja... [Musik] (2 s) ja x+")
end

T["a long line is read in one pass whatever signs it has"] = function()
  -- Each text would cost the square of its length to a reader that looks for the end of every mark.
  for _, piece in ipairs({ "[", "(", "*", "<a ", "(a ", "*a ", "( ", "(1", "(ohörbart ", ".", "=", "[å" }) do
    local text = piece:rep(60000)
    local started = os.clock()
    proof_rules.read_marks(text, text)
    expect.equality(os.clock() - started < 3, true)
  end
end

T["two asterisks in a row are refused, last of the line's problems and once a line"] = function()
  local data = { segments = { machine_seg(0, "Det var så bra."), machine_seg(5, "Ja.") } }
  for _, text in ipairs({ "**så** bra", "***så*** bra", "så ** bra", "så** bra" }) do
    local lines = { "[00:00.00] SPEAKER_00: Det var " .. text, "", "[00:05.00] SPEAKER_00: Ja.", "Jo, " .. text }
    expect.equality(all_problems(lines, data), { "strong_emphasis@1", "strong_emphasis@4" })
    -- The file decides it on its own.
    expect.equality(found(lines, {}), { "strong_emphasis@1", "strong_emphasis@4" })
  end
  local head = "[00:00.00] SPEAKER_00: Det **var** så bra. "
  expect.equality(all_problems({ head .. "[00:05.00] SPEAKER_00: Ja." }, data), { "inline_timestamp@1" })
  expect.equality(all_problems({ head .. "SPEAKER_00: Ja." }, data), { "inline_label@1" })
  expect.equality(
    all_problems({ "[00:00.00] Bo: Det **var** så bra.", "[00:05.00] SPEAKER_00: Ja." }, data),
    { "unknown_label@1" }
  )
end

T["advice: two asterisks become one"] = function()
  local text = proof_rules.save_problem_text({ rule = "strong_emphasis", lnum = 1 })
  expect.equality(text, "** is not used; write emphasis with one asterisk, *so*")
  expect.equality(
    one_row("Det var så bra.", { "[00:00.00] SPEAKER_00: Det var **så** bra." }),
    { "strong_emphasis@1" }
  )
  expect.equality(one_row("Det var så bra.", { "[00:00.00] SPEAKER_00: Det var *så* bra." }), {})
end

local KYRKA = "[00:00.00] SPEAKER_00: Det var en gammal kyrka."
local HEM = "[00:10.00] SPEAKER_00: Och sedan for vi hem."

--- The problems when a segment `heard` stands between two others and the file has `lines` for it.
local function between(heard, lines)
  local data = {
    segments = {
      machine_seg(0, "Det var en gammal kyrka."),
      machine_seg(5, heard),
      machine_seg(10, "Och sedan for vi hem."),
    },
  }
  return all_problems(lines, data)
end

T["the machine's text keeps its own spaces, which its marks and replacements need"] = function()
  local segments = proof_rules.machine_segments({ { start = 0, text = "\194\160Ja\226\128\131visst. \28" } })
  expect.equality(segments[1].text, "Ja\226\128\131visst.")
  -- "(2,5 s)" with an em space is no pause the machine wrote, so the reply has no machine words:
  -- it is a new reply, and its note is carried.
  local data = { segments = { machine_seg(0, "Hej x (2,5\226\128\131s)") } }
  local corrections = {
    insert = { { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "(2,5 s)", note = "i" } },
  }
  local lines = { "[00:00.00] SPEAKER_00: Hej x", "SPEAKER_01: (2,5 s)" }
  expect.equality(all_problems(lines, data, corrections), {})
end

T["a space around a number of a decimal key in corrections.json does not count"] = function()
  -- hljod: float(), which takes every space but the control characters 0x1c-0x1f.
  local data = { segments = { machine_seg(0, "Hej."), machine_seg(5, "Ja.") } }
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Ja." }
  for _, space in ipairs({ " ", "\226\128\131", "\194\160", "\227\128\128" }) do
    for _, form in ipairs({ "00:_05.0", "00_:05.0", "_00_:_05.0_" }) do
      expect.equality(all_problems(lines, data, { segments = { [form:gsub("_", space)] = { note = "n" } } }), {})
    end
    -- A key without decimals is compared with the time column as it is written.
    expect.equality(
      all_problems(lines, data, { segments = { ["00:" .. space .. "05"] = { note = "n" } } }),
      { "corrections_orphan_note" }
    )
  end
  expect.equality(all_problems(lines, data, { segments = { ["\31" .. "00:05.0\31"] = { note = "n" } } }), {})
  expect.equality(
    all_problems(lines, data, { segments = { ["00:\31" .. "05.0"] = { note = "n" } } }),
    { "corrections_orphan_note" }
  )
end

T["a Unicode space inside a text counts as it does in hljod, in the file and in the machine's text"] = function()
  -- The verdicts are hljod's (the space matrix of scripts/crosscheck-proof.py has more of them).
  -- In the file every space ends up as an ASCII one, so the pause is a pause.
  for _, space in ipairs({ " ", "\226\128\131", "\194\160", "\227\128\128", "\31" }) do
    local pause = "(2" .. space .. "s)"
    expect.equality(between("Ja.", { KYRKA .. " Ja " .. pause, HEM }), {})
    expect.equality(between("Ja.", { KYRKA, "Ja " .. pause, HEM }), {})
    expect.equality(between("Ja.", { KYRKA, "SPEAKER_01: Ja " .. pause, HEM }), {})
    expect.equality(between("Ja.", { KYRKA .. " *" .. space .. "Ja.*", HEM }), { "merged_segment_without_words@1" })
    expect.equality(between("Ja.", { KYRKA .. space .. "Ja." .. space, HEM }), {})
    -- A replacement finds its text in the machine's only with the same space.
    local data = { segments = { machine_seg(0, "Hej. Ja " .. pause .. " Vi ses.") } }
    local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Jo.", "SPEAKER_00: Vi ses." }
    local function replaced(old)
      local rule = { replace = { { old, "Jo." } }, split = { { text = "Jo.", note = "n" } } }
      return all_problems(lines, data, { segments = { ["00:00"] = rule } })
    end
    expect.equality(replaced("Ja " .. pause), {})
    expect.equality(replaced("Ja (2 s)"), space == " " and {} or { "corrections_orphan_part_note" })
  end
end

T["a removed timestamp is known by a word with marks"] = function()
  for _, word in ipairs({ "Ja.", "*Ja.*", "*Ja*.", "↑Ja.↑", "(Ja.)", "Ja..", "Ja= och", "[skrattar] *Ja*... (2s)" }) do
    expect.equality(between("Ja.", { KYRKA .. " " .. word, HEM }), {})
  end
  -- Case and punctuation still count.
  for _, word in ipairs({ "[skrattar] *nej*", "ja", "ja,", "Ja!", "(2s)", "*Jaså.*" }) do
    expect.equality(between("Ja.", { KYRKA .. " " .. word, HEM }), { "merged_segment_without_words@1" })
  end
end

T["a line with the machine's own signs can be joined unchanged, and is missed when deleted"] = function()
  for _, text in ipairs({ "Nja...", "(Ja)", "*Ja*", "Nej... Ja...", "x=", "[Musik]", "så...att", "..." }) do
    expect.equality(between(text, { KYRKA .. " " .. text, HEM }), {})
    expect.equality(between(text, { KYRKA, "SPEAKER_01: " .. text, HEM }), {})
    expect.equality(between(text, { KYRKA, HEM }), { "merged_segment_without_words@1" })
  end
end

T["a pair of signs across two segments can be joined unchanged"] = function()
  for above, below in pairs({ ["Han sa (det"] = "var)", ["Han sa *det"] = "var*", ["Det var [hans"] = "bror]" }) do
    local data =
      { segments = { machine_seg(0, above), machine_seg(5, below), machine_seg(10, "Och sedan for vi hem.") } }
    expect.equality(all_problems({ "[00:00.00] SPEAKER_00: " .. above .. " " .. below, HEM }, data), {})
  end
end

T["a mark on the line above does not stand for a deleted line"] = function()
  for _, deleted in ipairs({ "hem.", "ja hem", "hem" }) do
    for _, last in ipairs({ "hem..", "hem=", "hem (2s)", "*hem*=" }) do
      local data = { segments = { machine_seg(0, "Vi for hem,"), machine_seg(5, deleted), machine_seg(10, "Sov vi.") } }
      local lines = { "[00:00.00] SPEAKER_00: Vi for " .. last, "[00:10.00] SPEAKER_00: Sov vi." }
      expect.equality(all_problems(lines, data), { "merged_segment_without_words@1" })
    end
  end
end

--- The machine words that each run stands for, as "0-5 5-5".
local function ranges(heard, runs)
  local out = {}
  for _, range in ipairs((proof_rules.row_reading({ heard }, runs, table.concat(runs, " ")))) do
    out[#out + 1] = range[1] .. "-" .. range[2]
  end
  return table.concat(out, " ")
end

T["a mark takes no words of the machine's, and a mark after a full stop moves no speaker change"] = function()
  for _, sound in ipairs({ "[skrattar]", "<skrattar högt>", "(2 s)", "(2s)" }) do
    local runs = { "Det var en bra dag", sound, "tycker jag." }
    expect.equality(ranges("Det var en bra dag tycker jag.", runs), "0-5 5-5 5-7")
  end
  for _, reply in ipairs({ "( )", "(mm)", "[ohörbart]" }) do
    local runs = { "Det var en bra dag.", reply, "Tycker jag." }
    expect.equality(ranges("Det var en bra dag. Mm. Tycker jag.", runs), "0-5 5-6 6-8")
  end
  for _, first in ipairs({
    "mm.",
    "*mm*.",
    "(mm.)",
    "mm..",
    "↑mm.↑",
    "mm.=",
    "mm=",
    "mm (2s)",
    "mm ..=",
    "<skrattar> mm.",
  }) do
    expect.equality(ranges("mm. for sen. en så huset", { first, "Mm for sen.", "en så huset" }), "0-1 1-3 3-6")
  end
  expect.equality(ranges("Vi for dit ... ja och sen hem", { "Vi for dit", "... ja", "och sen hem" }), "0-3 3-5 5-8")
end

T["a mark on a noted word keeps the note, another word does not"] = function()
  local data = { segments = { machine_seg(0, "Det var en bra dag tycker jag.") } }
  local first = "[00:00.00] SPEAKER_00: Det var en bra"
  local whole = first .. " dag tycker jag."
  local part = {
    segments = {
      ["00:00"] = {
        parts = {
          { speaker = "SPEAKER_00", words = { 0, 4 }, text = "Det var en bra" },
          { speaker = "SPEAKER_01", words = { 4, 7 }, text = "dag tycker jag.", note = "n" },
        },
      },
    },
  }
  local insert = { insert = { { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "Mm", note = "n" } } }
  for _, mark in ipairs({ "*%s*", "↑%s↑", "(%s)", "%s=" }) do
    expect.equality(all_problems({ first, "SPEAKER_01: " .. mark:format("dag") .. " tycker jag." }, data, part), {})
    expect.equality(all_problems({ whole, "SPEAKER_01: " .. mark:format("Mm") }, data, insert), {})
  end
  expect.equality(
    all_problems({ first, "SPEAKER_01: *kväll* tycker jag." }, data, part),
    { "corrections_orphan_part_note" }
  )
  expect.equality(
    all_problems({ whole, "SPEAKER_01: [skrattar] Mm" }, data, insert),
    { "corrections_orphan_insert_note" }
  )
end

T["a row with many runs of nothing but marks is counted, and marks cost work only where they are"] = function()
  local segments, lines, plain = {}, {}, {}
  for index = 1, 60 do
    segments[index] = machine_seg(index * 5, "ett två tre fyra fem.")
    local line = (index == 1 and "[00:05.00] " or "") .. "SPEAKER_00: ett två tre fyra fem."
    plain[#plain + 1] = line
    lines[#lines + 1] = line
    lines[#lines + 1] = "SPEAKER_01: [skrattar]"
  end
  local data = proof_rules.machine_segments({ segments = segments })
  expect.equality(proof_rules.save_problems(lines, { segments = data }), {})
  -- 300 words of the machine's against 300 of the file's and one for each of 60 sounds.
  expect.equality(proof_rules.last_run.work > 300 * 360, true)
  proof_rules.save_problems(plain, { segments = data })
  expect.equality(proof_rules.last_run.work < 300 * 300, true)
  -- With a limit that is spent by the marks nothing is judged and nothing is said.
  local saved = proof_rules.work_limit
  proof_rules.work_limit = 5000
  local problems = proof_rules.save_problems(lines, { segments = data })
  proof_rules.work_limit = saved
  expect.equality(problems, {})
  expect.equality(proof_rules.last_run.skipped, 1)
end

-- The pauses that hljod writes from the word times (hljod#13, krissen/hljod@6d338d3). The cases are
-- those of its tests/test_pauses.py that go through --proof; scripts/crosscheck-proof.py has more.

T["a file with written pauses is accepted as it is, and the machine's dots may become anything"] = function()
  local data = {
    segments = {
      machine_seg(0, "Det var... en dag, men huset. Alltså"),
      machine_seg(20, "Ja...", "SPEAKER_01"),
      machine_seg(30, "Hur då? Nej, [Musik] så"),
      { start = 70, ["end"] = 71, text = "Han sa: ja" },
    },
  }
  local lines = {
    "[00:00.00] SPEAKER_00: Det var en dag, men huset... Alltså",
    "[00:20.00] SPEAKER_01: Ja.",
    "[00:30.00] SPEAKER_00: Hur då?.... Nej.... [Musik] [ingen transkription, 18 s] så",
    "[01:10.00] : Han sa: ja",
  }
  expect.equality(all_problems(lines, data), {})
  for _, said in ipairs({ "Ja", "Ja.", "Ja,", "Ja..", "Ja.....", "Ja (2s)", "Ja=" }) do
    expect.equality(all_problems({ lines[1] .. " " .. said, lines[3], lines[4] }, data), {})
  end
  expect.equality(all_problems({ lines[1], lines[3], lines[4] }, data), { "merged_segment_without_words@1" })
  expect.equality(
    all_problems({ lines[1] .. " Jaha.", lines[3], lines[4] }, data),
    { "merged_segment_without_words@1" }
  )
end

T["a deleted line is told from a joined one by the place of the word"] = function()
  -- { the line above in the file, the machine's text of it, the machine's text of the next line }
  for _, case in ipairs({
    { "Det var bra.", "Det var bra...", "Nej, bra." },
    { "Bra ja.", "Bra ja...", "Bra ja. Mm." },
    { "Ja.", "Ja...", "Ja." },
    { "Ja.", "Ja...", "Ja" },
    { "Ja.", "Ja...", "Ja..." },
    { "Ja", "Ja", "Ja." },
  }) do
    local above, heard, deleted = unpack(case)
    local data =
      { segments = { machine_seg(0, heard), machine_seg(10, deleted, "SPEAKER_01"), machine_seg(20, "Sen.") } }
    local first, last = "[00:00.00] SPEAKER_00: " .. above, "[00:20.00] SPEAKER_00: Sen."
    expect.equality(all_problems({ first, last }, data), { "merged_segment_without_words@1" })
    expect.equality(all_problems({ first .. " " .. deleted, last }, data), {})
    expect.equality(all_problems({ first .. " " .. deleted:gsub("[.]+$", "") .. "..", last }, data), {})
  end
end

T["a segment without text needs no line, wherever it stands"] = function()
  for empty = 1, 4 do
    local texts = { "Ja då.", "Nej då.", "Jo då." }
    table.insert(texts, empty, " ")
    local segments, lines = {}, {}
    for index, text in ipairs(texts) do
      segments[index] = machine_seg(5 * index, text)
      if index ~= empty then
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: %s", 5 * index, text)
      end
    end
    local data = { segments = segments }
    expect.equality(all_problems(lines, data), {})
    -- Joined across it, it goes with them; a deleted line is still missed.
    expect.equality(all_problems({ lines[1] .. " Nej då. Jo då." }, data), {})
    expect.equality(all_problems({ lines[1], lines[3] }, data), { "merged_segment_without_words@1" })
    expect.equality(all_problems({ lines[2], lines[3] }, data), { "leading_segment_missing@1" })
    -- It has no row, so a note under its key has no place, until the file has a line for it.
    local key = string.format("00:%02d", 5 * empty)
    local corrections = { segments = { [key] = { note = "n" } } }
    expect.equality(all_problems(lines, data, corrections), { "corrections_orphan_note" })
    local with_line = vim.list_slice(lines)
    table.insert(with_line, empty, "[" .. key .. ".00] SPEAKER_00:")
    expect.equality(all_problems(with_line, data, corrections), {})
  end
end

T["the text for a note under a segment without text says why it has no place"] = function()
  local data = proof_rules.machine_segments({ segments = { machine_seg(0, "Ja."), machine_seg(5, "") } })
  local problems = proof_rules.save_problems(
    { "[00:00.00] SPEAKER_00: Ja." },
    { segments = data, corrections = { segments = { ["00:05"] = { note = "n" } } } }
  )
  expect.equality(#problems, 1)
  expect.equality(proof_rules.save_problem_text(problems[1]):find("a segment without text", 1, true) ~= nil, true)
end

T["a pause or = at the end of a word is counted as work"] = function()
  local segments, plain, dots, joins = {}, {}, {}, {}
  for index = 1, 40 do
    segments[index] = machine_seg(index * 5, "ett två tre fyra fem.")
    local head = (index == 1 and "[00:05.00] " or "") .. "SPEAKER_0" .. index % 2 .. ": "
    dots[index] = head .. "ett två.. tre fyra fem."
    joins[index] = head .. "ett två= tre fyra fem."
    plain[index] = head .. "ett två tre fyra fem."
  end
  local data = proof_rules.machine_segments({ segments = segments })
  local function work(lines)
    expect.equality(proof_rules.save_problems(lines, { segments = data }), {})
    return proof_rules.last_run.work
  end
  -- One sign a line, read for its run and again for the whole row; a sign costs 250 units.
  expect.equality(math.floor(work(dots) - work(plain) + 0.5), 2 * 40 * 250)
  expect.equality(math.floor(work(joins) - work(plain) + 0.5), 2 * 40 * 250)
end

T["a clip is placed by its first segment with text, or by the first one"] = function()
  local data = { segments = { machine_seg(1, ""), machine_seg(5, "Ja"), machine_seg(9, "Nja") } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Ja", "[00:04.00] SPEAKER_00: Nja" }, data), {})
  local older = { "[00:00.00] SPEAKER_00:", "[00:04.00] SPEAKER_00: Ja", "[00:08.00] SPEAKER_00: Nja" }
  expect.equality(all_problems(older, data), {})
  -- The attempt that comes closest is the one that is told: here the first one's.
  older[3] = "[00:08.50] SPEAKER_00: Nja"
  expect.equality(all_problems(older, data), { "unmatched_timestamp@3" })
end

-- "<...>" told from "[...]" (hljod#46, krissen/hljod@50379e9). The whole matrix of what stands in
-- the brackets, where, and on what kind of line is in scripts/crosscheck-proof.py (comment_cases).

local INTE = { segments = { machine_seg(0, "Jag vet inte.") } }

T["a colon in a comment is no speaker label, on any kind of line"] = function()
  for _, label in ipairs({ "SPEAKER_00: ", ": ", "" }) do
    for _, text in ipairs({
      "[trevande:] Jag vet inte.",
      "[syftar på: rektorn?] Jag vet inte.",
      "Jag [syftar på: rektorn] vet inte.",
      "Jag vet inte. [fråga: vem?]",
      "Jag [enligt SPEAKER_01: rektorn] vet inte.",
    }) do
      expect.equality(all_problems({ "[00:00.00] " .. label .. text }, INTE), {})
    end
  end
  -- In angle brackets it is one, and so is a colon outside the comment.
  expect.equality(all_problems({ "[00:00.00] <syftar på: rektorn> Jag vet inte." }, INTE), { "unknown_label@1" })
  expect.equality(all_problems({ "[00:00.00] [trevande:] Jag vet: inte." }, INTE), { "unknown_label@1" })
  expect.equality(all_problems({ "[00:00.00] : Jag [så: ja] SPEAKER_01: vet inte." }, INTE), { "inline_label@1" })
end

T["a line may begin with a comment that begins with a digit, and not with a damaged timestamp"] = function()
  local data = { segments = { machine_seg(0, "Jag vet"), machine_seg(1, "inte.") } }
  for _, comment in ipairs({ "[2 personer skrattar]", "[50% säkert]", "[2:a försöket]", "[90-tal]", "[2 på: ja]" }) do
    expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Jag", comment .. " vet inte." }, INTE), {})
    expect.equality(all_problems({ comment, "[00:00.00] SPEAKER_00: Jag vet inte." }, INTE), { "orphan_line@1" })
  end
  for _, damaged in ipairs({
    "[00:o1.00]",
    "[00:oo.00]",
    "[00:01,00]",
    "[00 01.00]",
    "[1a:00.00]",
    "[00.01.00]",
    "[00:01.00",
    "[00:01.00 SPEAKER_00: Jag]",
    "[12]",
    "[12:30 sa rektorn]",
    "[1oO lI]",
    "[1 a b]",
  }) do
    local lines = { "[00:00.00] SPEAKER_00: Jag vet", damaged .. " inte." }
    expect.equality(all_problems(lines, data), { "malformed_timestamp@2" })
  end
end

-- A speaker label that has been damaged (#63) stops the conversion (hljod#50). The reader takes the
-- line as text, as it does a line with `**`: hljod reads no such file, so there is no other reading to
-- follow. Every form at every place is in scripts/crosscheck-proof.py (damaged_label_cases).

local BRA = { segments = { machine_seg(0, "Det var bra."), machine_seg(5, "Ja.") } }
local BRA_FIRST, BRA_LAST = "[00:00.00] SPEAKER_00: Det var bra.", "[00:05.00] SPEAKER_00: Ja."

T["a line that begins with a damaged speaker label is refused, and text to the reader"] = function()
  for _, label in ipairs({
    "SPEAKER_:",
    "SPEAKER:",
    "SPEAKER_1 :",
    "SPEAKER 01:",
    "SPEAKER-01:",
    "SPEAKER_O1:",
    "SPEAKR_01:",
    "speaker_01:",
    "SPEAKER_01",
    "SPEAKER_01;",
    "SPEAKER\194\16001:",
  }) do
    local lines = { BRA_FIRST, label .. " Ja, precis.", BRA_LAST }
    expect.equality(all_problems(lines, BRA), { "damaged_label@2" })
    expect.equality(found(lines, {}), { "damaged_label@2" })
    local part = require("hljod.parser").parse_lines(lines)[1].parts[2]
    expect.equality({ part.speaker, part.text }, { "SPEAKER_00", label .. " Ja, precis." })
    expect.equality(all_problems({ BRA_FIRST, label, BRA_LAST }, BRA), { "damaged_label@2" })
  end
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00:Det var bra.", BRA_LAST }, BRA), { "damaged_label@1" })
end

T["what may be speech, a comment or a name is no damaged label"] = function()
  for _, text in ipairs({
    "Speaker: Anna",
    "Speaker 1: Ja",
    "speaker 01: ja",
    "SPEAKER Ja",
    "SPEAKERS: ja",
    "Obs: ja",
    "Eva_B: ja",
    "90_tal: ja",
    "[SPEAKER_01: ja] Mm",
    "Sen sa SPEAKER_01 ja",
  }) do
    expect.equality(all_problems({ BRA_FIRST, text, BRA_LAST }, BRA), {})
  end
  -- An explicit empty label says that what follows is text.
  expect.equality(all_problems({ "[00:00.00] : SPEAKER_: Det var bra.", BRA_LAST }, BRA), {})
  -- A name of the corrections file or the transcript, or of a timestamped line when there is no
  -- transcript to say whose names there are.
  local lines = { BRA_FIRST, "Person_1: Ja, precis.", BRA_LAST }
  expect.equality(all_problems(lines, BRA), { "damaged_label@2" })
  expect.equality(all_problems(lines, BRA, { speakers = { Person_1 = "Eva" } }), {})
  local named = { segments = { machine_seg(0, "Det var bra."), machine_seg(5, "Ja.", "Person_1") } }
  expect.equality(all_problems({ BRA_FIRST, lines[2], BRA_LAST }, named), {})
  expect.equality(found({ BRA_FIRST, lines[2], "[00:05.00] Person_1: Ja." }, {}), {})
  expect.equality(
    all_problems({ BRA_FIRST, lines[2], "[00:05.00] Person_1: Ja." }, BRA),
    { "damaged_label@2", "unknown_label@3" }
  )
end

T["a damaged label that the machine wrote is not warned about where it stands untouched"] = function()
  local said = { segments = { machine_seg(0, "SPEAKER_01: ja"), machine_seg(5, "Ja.") } }
  local line = "[00:00.00] SPEAKER_00: SPEAKER_01: ja"
  expect.equality(all_problems({ line, BRA_LAST }, said), {})
  expect.equality(all_problems({ line, "SPEAKER_01:Nej", BRA_LAST }, said), { "damaged_label@2" })
end

-- The exemption is for the line of the segment that wrote the label, not for the label wherever it
-- stands. A line finds its segment as the conversion does (the matching of the file to the
-- transcript, with the offset of a clip file), also right above a line that matched nothing; in a row
-- that merges several segments the first one counts. The cases are {same segment, another segment, a
-- clip file with an offset, an older file that merges two segments} x {the label as the machine wrote
-- it, another damaged label}.
local function damaged_only(lines, data)
  local out = {}
  for _, entry in ipairs(all_problems(lines, data)) do
    if entry:match("^damaged_label@") then
      out[#out + 1] = entry
    end
  end
  return out
end

T["a damaged label of the machine is no damage on the line of its own segment only"] = function()
  local said = { segments = { machine_seg(0, "SPEAKER_01 ja"), machine_seg(5, "Ja.") } }
  local clip = { segments = { machine_seg(10, "SPEAKER_01 ja"), machine_seg(15, "Ja.") } }
  local merged = {
    segments = { machine_seg(0, "SPEAKER_01 ja"), machine_seg(5, "SPEAKER_01 nej"), machine_seg(10, "Ja.") },
  }
  local cases = {
    { "same segment, as the machine wrote it", said, { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", BRA_LAST }, {} },
    {
      "same segment, another damaged label",
      said,
      { "[00:00.00] SPEAKER_00: SPEAKER_O1 ja", BRA_LAST },
      { "damaged_label@1" },
    },
    {
      "another segment, as the machine wrote it",
      said,
      { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:05.00] SPEAKER_01 Nej" },
      { "damaged_label@2" },
    },
    {
      "another segment, another damaged label",
      said,
      { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:05.00] SPEAKER_O1 Nej" },
      { "damaged_label@2" },
    },
    { "clip file, as the machine wrote it", clip, { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", BRA_LAST }, {} },
    {
      "clip file, as the machine wrote it, on another line",
      clip,
      { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:05.00] SPEAKER_01 Nej" },
      { "damaged_label@2" },
    },
    {
      "clip file, another damaged label",
      clip,
      { "[00:00.00] SPEAKER_00: SPEAKER_O1 ja", BRA_LAST },
      { "damaged_label@1" },
    },
    {
      "merged row, as the machine wrote it",
      merged,
      { "[00:00.00] SPEAKER_00: SPEAKER_01 ja SPEAKER_01 nej", "[00:10.00] SPEAKER_00: Ja." },
      {},
    },
    {
      "merged row, as the machine wrote it, on another line",
      merged,
      { "[00:00.00] SPEAKER_00: SPEAKER_01 ja SPEAKER_01 nej", "[00:10.00] SPEAKER_01 Ja." },
      { "damaged_label@2" },
    },
    {
      "merged row, another damaged label",
      merged,
      { "[00:00.00] SPEAKER_00: SPEAKER_O1 ja SPEAKER_01 nej", "[00:10.00] SPEAKER_00: Ja." },
      { "damaged_label@1" },
    },
  }
  for _, case in ipairs(cases) do
    expect.equality(damaged_only(case[3], case[2]), case[4], { fail_reason = case[1] })
  end
end

T["a wrong timestamp on another line does not make the machine's own text a damaged label"] = function()
  local said = { segments = { machine_seg(0, "SPEAKER_01 ja"), machine_seg(5, "Ja.") } }
  -- The row right above a line that matched nothing is not judged, but it has its segment.
  local lines = { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:07.00] SPEAKER_00: Ja." }
  expect.equality(all_problems(lines, said), { "unmatched_timestamp@2" })
  local three = { segments = { machine_seg(0, "SPEAKER_01 ja"), machine_seg(5, "Ja."), machine_seg(10, "Nej.") } }
  local above = { "[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:05.00] SPEAKER_00: Ja.", "[00:11.00] SPEAKER_00: Nej." }
  expect.equality(all_problems(above, three), { "unmatched_timestamp@3" })
  -- The line whose own timestamp is wrong has none.
  local wrong = { "[00:00.00] SPEAKER_00: Ja.", "[00:07.00] SPEAKER_00: SPEAKER_01 ja" }
  local last = { segments = { machine_seg(0, "Ja."), machine_seg(5, "SPEAKER_01 ja") } }
  expect.equality(all_problems(wrong, last), { "damaged_label@2", "unmatched_timestamp@2" })
end

T["a pause written after the machine's own label is no damage"] = function()
  for text, written in pairs({
    ["SPEAKER_01, ja"] = "SPEAKER_01... ja",
    ["SPEAKER_01. ja"] = "SPEAKER_01... ja",
    ["SPEAKER_01 : ja"] = "SPEAKER_01... :... ja",
    ["SPEAKER_01"] = "SPEAKER_01..",
    ["SPEAKER_01\226\128\166 ja"] = "SPEAKER_01... ja",
  }) do
    local said = { segments = { machine_seg(0, text), machine_seg(5, "Ja.") } }
    expect.equality(damaged_only({ "[00:00.00] SPEAKER_00: " .. written, BRA_LAST }, said), {})
  end
end

T["a damaged label is found beside the other problems, and stops what needs its row"] = function()
  -- The row of the line is not judged: nobody knows whose words they are.
  expect.equality(all_problems({ BRA_FIRST, "SPEAKER_: Mm." }, BRA), { "damaged_label@2" })
  local three = { segments = { machine_seg(0, "Nej."), machine_seg(2, "Det var bra."), machine_seg(5, "Ja.") } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Nej.", BRA_LAST, "SPEAKER_: Mm." }, three),
    { "merged_segment_without_words@1", "damaged_label@3" }
  )
  expect.equality(all_problems({ BRA_FIRST, "SPEAKER_: **Mm**", BRA_LAST }, BRA), { "strong_emphasis@2" })
  local note = { segments = { ["00:09"] = { note = "n" } } }
  expect.equality(all_problems({ BRA_FIRST, "SPEAKER_: Mm.", BRA_LAST }, BRA, note), { "damaged_label@2" })
  expect.equality(all_problems({ BRA_FIRST, "[00:05.00] SPEAKER_01 Ja." }, BRA, note), { "damaged_label@2" })
end

T["the empty label is advised only where it helps"] = function()
  local segments = proof_rules.machine_segments(BRA)
  local function text_of(lines)
    return proof_rules.save_problem_text(proof_rules.save_problems(lines, { segments = segments })[1])
  end
  local advice = "write ': ' after the timestamp"
  expect.no_equality(text_of({ "[00:00.00] SPEAKER_01 Det var bra.", BRA_LAST }):find(advice, 1, true), nil)
  expect.equality(all_problems({ "[00:00.00] : SPEAKER_01 Det var bra.", BRA_LAST }, BRA), {})
  -- In front of a label it would make that label text too, and without a timestamp it means nothing.
  expect.equality(text_of({ "[00:00.00] SPEAKER_00: SPEAKER_01 Det var bra.", BRA_LAST }):find(advice, 1, true), nil)
  expect.equality(text_of({ BRA_FIRST, "SPEAKER_: Mm.", BRA_LAST }):find(advice, 1, true), nil)
end

return T

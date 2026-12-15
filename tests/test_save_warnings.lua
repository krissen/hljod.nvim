-- Save warnings: edits that transcript2pandoc.py --proof refuses (proof_rules.save_problems
-- and subs.warn_proof_problems). The cases mirror scripts/crosscheck-proof.py, which
-- runs the same inputs through hljod's own conversion; the expectations here are what
-- that script records for hljod. No mpv: the checks are pure.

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
      config.setup({})
    end,
  },
})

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

T["a shifted file whose first time meets another segment is not refused (hljod#18)"] = function()
  -- hljod today stops at the plain match when the first line names a segment at its
  -- own time; the shifted match holds here, so nothing is warned about.
  local data = {
    segments = {
      { start = 100, text = "Hej.", speaker = "SPEAKER_00" },
      { start = 105, text = "Ja.", speaker = "SPEAKER_00" },
      { start = 0, text = "Hmm.", speaker = "SPEAKER_00" },
    },
  }
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Ja. Hmm." }
  expect.equality(with_machine(lines, data), {})
end

T["a deleted first line is still refused when the rest lines up with a shift (hljod#18)"] = function()
  -- The shifted match is only for clip files: their offset is positive. These two
  -- fit a negative offset and hljod refuses both with leading_segment_missing.
  local two = {
    segments = {
      { start = 0.0, text = "Hej alla.", speaker = "SPEAKER_00" },
      { start = 5.0, text = "Ja visst.", speaker = "SPEAKER_01" },
    },
  }
  expect.equality(with_machine({ "[00:05.00] SPEAKER_01: Ja visst." }, two), { "leading_segment_missing@1" })
end

T["a deleted first line before an empty segment gets no text-added advice"] = function()
  local three = {
    segments = {
      { start = 1.0, text = "", speaker = "SPEAKER_00" },
      { start = 3.0, text = "Ja visst.", speaker = "SPEAKER_01" },
      { start = 5.0, text = "Bra.", speaker = "SPEAKER_00" },
    },
  }
  local lines = { "[00:03.00] SPEAKER_01: Ja visst.", "[00:05.00] SPEAKER_00: Bra." }
  expect.equality(with_machine(lines, three), { "leading_segment_missing@1" })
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

T["a speaker change must start a sentence"] = function()
  local lines = edit(base, 7, {
    "[00:16.79] SPEAKER_00: Religionskunskap och historia,",
    "SPEAKER_01: och sen lite filosofi i tre ander.",
  })
  expect.equality(found(lines, { segments = machine }), { "speaker_change_mid_sentence@8" })
  -- Without the JSON the line may be a new reply (hljod#21), so nothing is said.
  expect.equality(found(lines, {}), {})
end

T["a speaker change at a sentence start is accepted"] = function()
  local lines = edit(base, 16, {
    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela skolan.",
    "SPEAKER_01: Ja,",
  })
  expect.equality(found(lines, { segments = machine }), {})
end

T["closing quotes and brackets after the full stop still end a sentence"] = function()
  local words =
    { { word = "Hon" }, { word = "sa" }, { word = '"nej."' }, { word = "Sedan" }, { word = "gick" }, { word = "vi." } }
  local data =
    { segments = { { start = 0, text = 'Hon sa "nej." Sedan gick vi.', speaker = "SPEAKER_00", words = words } } }
  local lines = { '[00:00.00] SPEAKER_00: Hon sa "nej."', "SPEAKER_01: Sedan gick vi." }
  expect.equality(with_machine(lines, data), {})
  lines = { "[00:00.00] SPEAKER_00: Hon sa (nej)", "SPEAKER_01: Sedan gick vi." }
  expect.equality(#with_machine(lines, data) > 0, true)
end

T["a speaker change that moves a sentence boundary is refused"] = function()
  local lines = edit(base, 8, { "[00:20.65] SPEAKER_00: Det finns elever.", "SPEAKER_01: Som väljer det." })
  expect.equality(found(lines, { segments = machine }), { "sentence_count@8" })
end

T["a speaker change needs the word timestamps of the segment"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }
  local plain = { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00" } } }
  expect.equality(with_machine(lines, plain), { "split_without_words@1" })
  local words = { { word = "Hej." }, { word = "Ja." } }
  expect.equality(
    with_machine(lines, { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00", words = words } } }),
    {}
  )
  -- Words in only one of two merged segments cover nothing, so a split there is refused.
  local merged = {
    segments = {
      { start = 0, text = "Hej.", speaker = "SPEAKER_00", words = { { word = "Hej." } } },
      { start = 5, text = "Ja.", speaker = "SPEAKER_00" },
    },
  }
  expect.equality(with_machine(lines, merged), { "split_without_words@1" })
end

T["a speaker change needs as many sentences as the words end"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }
  local data = {
    segments = {
      { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00", words = { { word = "Hej" }, { word = "Ja." } } },
    },
  }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(data) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "split_word_sentences")
  expect.equality(problems[1].text, 2)
  expect.equality(problems[1].words, 1)
end

T["a speaker change cannot point at a sentence that occurs twice"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja." }
  local words = { { word = "Ja." }, { word = "Nej." }, { word = "Ja." } }
  local data = { segments = { { start = 0, text = "Ja. Nej. Ja.", speaker = "SPEAKER_00", words = words } } }
  expect.equality(with_machine(lines, data), { "split_repeated_sentence@1" })
end

T["the word checks wait for the earlier stages, as in hljod"] = function()
  -- The sentence count against the machine text is refused first.
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja. Nej." }
  local words = { { word = "Hej" }, { word = "Ja." } }
  local data = { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00", words = words } } }
  expect.equality(with_machine(lines, data), { "sentence_count@1" })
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

T["two changed segments that start within 0.1 s have no unique key"] = function()
  local lines = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", "[00:05.04] SPEAKER_01: Det stämmer!" }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(SYNTH) })
  expect.equality(#problems, 2)
  expect.equality(problems[1].rule, "ambiguous_key")
  expect.equality(problems[1].lnum, 2)
  expect.equality(problems[2].lnum, 3)
  -- One changed segment is enough: it cannot be named either.
  lines = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SYNTH_LINES[3] }
  expect.equality(with_machine(lines, SYNTH), { "ambiguous_key@2" })
  -- Unchanged close segments need no key.
  expect.equality(with_machine(SYNTH_LINES, SYNTH), {})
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

local function all_problems(lines, data, corrections)
  local out = {}
  local ctx =
    { segments = proof_rules.machine_segments(data or raw), corrections = corrections, include_reported = true }
  for _, problem in ipairs(proof_rules.save_problems(lines, ctx)) do
    out[#out + 1] = problem.rule .. (problem.lnum and ("@" .. problem.lnum) or "")
  end
  return out
end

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

T["advice: a mid-sentence speaker change is moved to a sentence start or removed"] = function()
  local mid = edit(base, 16, {
    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela",
    "SPEAKER_01: skolan. Ja,",
  })
  expect.equality(all_problems(mid), { "speaker_change_mid_sentence@17" })
  expect.equality(
    all_problems(edit(base, 16, {
      "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela skolan.",
      "SPEAKER_01: Ja,",
    })),
    {}
  )
  local one_sentence = edit(base, 7, {
    "[00:16.79] SPEAKER_00: Religionskunskap och historia,",
    "SPEAKER_01: och sen lite filosofi i tre ander.",
  })
  expect.equality(all_problems(one_sentence), { "speaker_change_mid_sentence@8" })
  expect.equality(all_problems(base), {})
  -- Ending the sentence instead moves the sentence count: that is not the advice.
  local ended = edit(base, 7, {
    "[00:16.79] SPEAKER_00: Religionskunskap och historia.",
    "SPEAKER_01: och sen lite filosofi i tre ander.",
  })
  expect.equality(all_problems(ended), { "sentence_count@7" })
end

T["advice: a changed sentence count is restored by removing the speaker change"] = function()
  local refused = edit(base, 8, { "[00:20.65] SPEAKER_00: Det finns elever.", "SPEAKER_01: Som väljer det." })
  expect.equality(all_problems(refused), { "sentence_count@8" })
  expect.equality(all_problems(base), {})
end

T["advice: a segment that cannot be named gets its edits restored"] = function()
  local both = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", "[00:05.04] SPEAKER_01: Det stämmer!" }
  expect.equality(all_problems(both, SYNTH), { "ambiguous_key@2", "ambiguous_key@3" })
  -- Restoring only the other segment does not help (the key still names both).
  expect.equality(
    all_problems({ SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SYNTH_LINES[3] }, SYNTH),
    { "ambiguous_key@2" }
  )
  expect.equality(
    all_problems({ SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst!", SYNTH_LINES[3] }, SYNTH)[1],
    "ambiguous_key@2"
  )
  -- Restoring the changed segment's edits does.
  expect.equality(all_problems(SYNTH_LINES, SYNTH), {})
  -- A merged member: restore its timestamp line and text.
  local merged = { SYNTH_LINES[1], "[00:05.00] SPEAKER_01: Ja visst. Det stämmer." }
  local member = proof_rules.save_problems(merged, { segments = proof_rules.machine_segments(SYNTH) })[1]
  expect.equality(member.kind, "merged")
  expect.equality(proof_rules.save_problem_text(member):find("restore its timestamp line", 1, true) ~= nil, true)
  local edited = proof_rules.save_problems(both, { segments = proof_rules.machine_segments(SYNTH) })[1]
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
  -- Within the same 0.1 s no key can: the advice is to remove the rule.
  problems = proof_rules.save_problems(
    SYNTH_LINES,
    { segments = proof_rules.machine_segments(SYNTH), corrections = { segments = { ["00:05"] = { note = "x" } } } }
  )
  expect.equality(problems[1].distinct, false)
  expect.equality(proof_rules.save_problem_text(problems[1]):find("remove the rule", 1, true) ~= nil, true)
  expect.equality(all_problems(SYNTH_LINES, SYNTH, { segments = {} }), {})
end

T["advice: added text, a speaker change without words or a repeated sentence are removed"] = function()
  local empty = { segments = { { start = 0, text = "", speaker = "SPEAKER_00" } } }
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hmm." }, empty), { "text_added_to_empty@1" })
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00:" }, empty), {})
  local plain = { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00" } } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }, plain),
    { "split_without_words@1" }
  )
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej. Ja." }, plain), {})
  local words = { { word = "Hej" }, { word = "Ja." } }
  local counted = { segments = { { start = 0, text = "Hej. Ja.", speaker = "SPEAKER_00", words = words } } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja." }, counted),
    { "split_word_sentences@1" }
  )
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej. Ja." }, counted), {})
  local twice = {
    segments = {
      {
        start = 0,
        text = "Ja. Nej. Ja.",
        speaker = "SPEAKER_00",
        words = { { word = "Ja." }, { word = "Nej." }, { word = "Ja." } },
      },
    },
  }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja." }, twice),
    { "split_repeated_sentence@1" }
  )
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Ja. Nej. Ja." }, twice), {})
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

local function machine_seg(start, text, speaker)
  local words = {}
  for word in text:gmatch("%S+") do
    words[#words + 1] = { word = word }
  end
  return { start = start, ["end"] = start + 1, text = text, speaker = speaker or "SPEAKER_00", words = words }
end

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

T["a repeated last word that was cut down does not make the reply a speaker change"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm." }
  expect.equality(one_row("Jag tror det det", lines), {})
  expect.equality(one_row("Jag tror det men", lines), { "speaker_change_mid_sentence@2" })
end

T["cut words are named, and leaving them in lets the line through as a new reply"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja." }
  local data = { segments = { machine_seg(0, "Vi sågs sen igår på torget.") } }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(data) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "speaker_change_mid_sentence")
  expect.equality(problems[1].hint, { lnum = 2, words = { "igår", "på", "torget" } })
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(text:find("igår på torget", 1, true) ~= nil, true)
  expect.equality(
    text:find("leave those words in the text above it and it passes as a new reply", 1, true) ~= nil,
    true
  )
  -- The advice: the words stay above the line.
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Vi sågs sen igår på torget.", "SPEAKER_01: Ja." }, data),
    {}
  )
  -- The old advice still holds: the label at a sentence start, or the speaker change removed.
  local sentences = { segments = { machine_seg(0, "Vi sågs. Sen igår på torget.") } }
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja." }, sentences)[1],
    "speaker_change_mid_sentence@2"
  )
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Vi sågs. Sen igår på torget." }, sentences), {})
  expect.equality(
    all_problems({ "[00:00.00] SPEAKER_00: Vi sågs.", "SPEAKER_01: Sen igår på torget." }, sentences),
    {}
  )
end

T["a reply whose words were taken away above is not new"] = function()
  local data = { segments = { machine_seg(0, "Ja nej. Det är bra") } }
  local lines = { "[00:00.00] SPEAKER_00: Det är bra", "SPEAKER_01: Ja nej." }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(data) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "speaker_change_mid_sentence")
  expect.equality(problems[1].hint, { lnum = 2, words = { "ja", "nej" } })
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Ja nej. Det är bra", "SPEAKER_01: Ja nej." }, data), {})
end

T["the hint is added to every refusal of the row"] = function()
  -- Cut words and a changed sentence count: the row is refused for the count, with the hint.
  local data = { segments = { machine_seg(0, "Vi sågs. Sen igår på torget.") } }
  local lines = { "[00:00.00] SPEAKER_00: Vi sågs.", "SPEAKER_01: Ja. Nej." }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(data) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "sentence_count")
  expect.equality(problems[1].hint.words, { "sen", "igår", "på", "torget" })
  expect.equality(proof_rules.save_problem_text(problems[1]):find("sen igår på torget", 1, true) ~= nil, true)
end

T["a reply in the middle of a row changes its sentence count"] = function()
  local data = { segments = { machine_seg(0, "Hej alla. Vad sa du?") } }
  local lines = { HEJ, "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?" }
  expect.equality(all_problems(lines, data), { "sentence_count@1" })
end

T["several replies in a row, after a merged segment and after a rewrite are accepted"] = function()
  expect.equality(all_problems({ HEJ, "SPEAKER_01: Mm.", "SPEAKER_00: Ja.", "SPEAKER_01: Okej.", VAD }, TWO), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm." }, TWO), {})
  expect.equality(all_problems({ "[00:00.00] SPEAKER_00: Hejsan alla.", "SPEAKER_01: Mm.", VAD }, TWO), {})
end

T["a reply needs a key for the last segment of its row"] = function()
  local lines = { HEJ, "[00:05.00] SPEAKER_01: Ja visst.", "SPEAKER_00: Mm.", "[00:05.04] SPEAKER_01: Det stämmer." }
  local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(CLOSE) })
  expect.equality(#problems, 1)
  expect.equality(problems[1].rule, "ambiguous_key")
  expect.equality(problems[1].kind, "insert")
  expect.equality(problems[1].lnum, 2)
  local text = proof_rules.save_problem_text(problems[1])
  expect.equality(text:find("remove the new reply", 1, true) ~= nil, true)
  -- The advice: the reply removed.
  expect.equality(
    all_problems({ HEJ, "[00:05.00] SPEAKER_01: Ja visst.", "[00:05.04] SPEAKER_01: Det stämmer." }, CLOSE),
    {}
  )
  -- The last segment of a merged row counts, even when it gets no other rule.
  local merged = { HEJ, "[00:05.00] SPEAKER_01: Ja visst. Det stämmer.", "SPEAKER_00: Mm." }
  expect.equality(all_problems(merged, CLOSE), { "ambiguous_key@2" })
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

T["Swedish capitals and ß fold as casefold does when the repeated word is compared"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Vi vet STRASSE", "SPEAKER_01: Mm." }
  expect.equality(one_row("Vi vet Straße Straße", lines), {})
  -- A decomposed å is another word: its ring is a combining mark, which \w does not keep.
  expect.equality(
    one_row("Vi vet Åsa Åsa", { "[00:00.00] SPEAKER_00: Vi vet A\204\138sa", "SPEAKER_01: Mm." }),
    { "speaker_change_mid_sentence@2" }
  )
  expect.equality(
    one_row(
      "x_y \226\128\147 x_y x_y",
      { "[00:00.00] SPEAKER_00: \226\128\156x_y\226\128\157 \226\128\147 x_y", "SPEAKER_01: Mm." }
    ),
    {}
  )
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
  expect.equality(
    all_problems(lines, data),
    { "unknown_label@1", "speaker_change_mid_sentence@5", "unmatched_timestamp@7" }
  )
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
  expect.equality(all_problems(second, data), { "unknown_label@1", "speaker_change_mid_sentence@3" })
  -- A row with a line that cannot be read is not judged, the others are.
  expect.equality(
    all_problems({
      "[00:00.00] SPEAKER_00: Hej alla. [00:01.00] igen",
      "[00:05.00] SPEAKER_00: Vad sa",
      "SPEAKER_01: du?",
      "[00:09.00] SPEAKER_00: Okej.",
    }, data),
    { "inline_timestamp@1", "speaker_change_mid_sentence@3" }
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
    { "speaker_change_mid_sentence@2", "unmatched_timestamp@5" }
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
  expect.equality(all_problems(with_reply, TWO, twice), { "corrections_orphan_insert_note" })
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
  -- 700 machine segments of ten words joined into one row by removed timestamps; the
  -- second member loses all its words, which would be refused for a short row.
  local function file(count)
    local segments, lines = {}, {}
    for index = 1, count do
      local words = {}
      for word = 1, 10 do
        words[word] = "w" .. index .. "x" .. word
      end
      local text = table.concat(words, " ") .. "."
      segments[index] = machine_seg(index * 5, text)
      local shown = index == 2 and "helt annat" or text
      lines[index] = index == 1 and (string.format("[00:05.00] SPEAKER_00: %s", shown)) or shown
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
  long_lines[2] = "w2x1 w2x2 w2x3 w2x4 w2x5 w2x6 w2x7 w2x8 w2x9 w2x10."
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
  -- C: a cut sentence is still a speaker change that is refused.
  expect.equality(
    all_problems(
      { "[00:00.00] SPEAKER_00: Vi ses", "SPEAKER_01:" .. nbsp .. "Mm." },
      { segments = { machine_seg(0, "Vi ses sen igen") } }
    ),
    { "speaker_change_mid_sentence@2" }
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

T["every rule has wording"] = function()
  local rules = {
    "inline_timestamp",
    "inline_label",
    "unknown_label",
    "malformed_timestamp",
    "orphan_line",
    "empty_label",
    "unmatched_timestamp",
    "leading_segment_missing",
    "empty_file",
    "merged_segment_without_words",
    "speaker_change_mid_sentence",
    "sentence_count",
    "ambiguous_key",
    "text_added_to_empty",
    "split_without_words",
    "split_word_sentences",
    "split_repeated_sentence",
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_unknown_speaker",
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
    subs.warn_proof_problems({}, bufnr)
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
    subs.warn_proof_problems({}, bufnr)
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
    subs.warn_proof_problems({}, bufnr)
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
    subs.warn_proof_problems({}, bufnr)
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
    subs.warn_proof_problems({}, bufnr)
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

return T

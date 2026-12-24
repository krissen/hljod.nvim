local parser = require("hljod.parser")

local T = MiniTest.new_set()

T["parse_line parses timestamp, speaker and text"] = function()
  local segment = parser.parse_line("[01:23.45] SPEAKER_00: hello: world")
  MiniTest.expect.equality(segment.start, 83.45)
  MiniTest.expect.equality(segment.speaker, "SPEAKER_00")
  MiniTest.expect.equality(segment.text, "hello: world")
  MiniTest.expect.equality(segment.text_col0, #"[01:23.45] SPEAKER_00: ")
end

T["text_col0 stays at the start of the text when the line has trailing whitespace"] = function()
  local labelled = parser.parse_line("[01:23.45] SPEAKER_00: hello  \t ")
  MiniTest.expect.equality({ labelled.text, labelled.text_col0 }, { "hello", #"[01:23.45] SPEAKER_00: " })
  local plain = parser.parse_line("[01:23.45] hello  ")
  MiniTest.expect.equality({ plain.text, plain.text_col0 }, { "hello", #"[01:23.45] " })
end

T["parse_line accepts minutes over 59 and three fraction digits"] = function()
  local segment = parser.parse_line("[75:10.500] SPEAKER_01: late")
  MiniTest.expect.equality(segment.start, 4510.5)
  MiniTest.expect.equality(segment.speaker, "SPEAKER_01")
end

T["parse_line without speaker keeps the whole rest as text"] = function()
  local segment = parser.parse_line("[00:05.00] just text here")
  MiniTest.expect.equality(segment.speaker, "")
  MiniTest.expect.equality(segment.text, "just text here")
end

T["a Unicode space after the timestamp or the label is a space, as in Python's \\s"] = function()
  local nbsp = "\194\160"
  local segment = parser.parse_line("[01:23.45]" .. nbsp .. "SPEAKER_00:" .. nbsp .. "hello" .. nbsp .. "world")
  MiniTest.expect.equality(segment.start, 83.45)
  MiniTest.expect.equality(segment.speaker, "SPEAKER_00")
  -- The text keeps its own characters and its column is a byte column of the line.
  MiniTest.expect.equality(segment.text, "hello" .. nbsp .. "world")
  MiniTest.expect.equality(segment.text_col0, #("[01:23.45]" .. nbsp .. "SPEAKER_00:" .. nbsp))
  MiniTest.expect.equality(parser.parse_line("[00:01.00]\227\128\128: x").speaker, "")
  -- A line of Unicode spaces only is blank.
  MiniTest.expect.equality(#parser.unparsed_lines({ "[00:01.00] SPEAKER_00: a", nbsp .. nbsp }), 0)
end

T["a speaker change line and an empty label with a no-break space keep their meaning"] = function()
  local nbsp = "\194\160"
  local lines = { "[00:01.00] SPEAKER_00: Hej.", "SPEAKER_01:" .. nbsp .. "Mm.", "SPEAKER_00:" .. nbsp }
  local segments = parser.parse_lines(lines)
  MiniTest.expect.equality(#segments[1].parts, 2)
  MiniTest.expect.equality(segments[1].parts[2].speaker, "SPEAKER_01")
  MiniTest.expect.equality(segments[1].parts[2].text, "Mm.")
  MiniTest.expect.equality(segments[1].parts[2].text_col0, #("SPEAKER_01:" .. nbsp))
  MiniTest.expect.equality(parser.unparsed_lines(lines), { { lnum = 3, category = "empty" } })
  -- A timestamp followed by a no-break space is a timestamp, not a malformed line.
  MiniTest.expect.equality(parser.unparsed_lines({ "[00:01.00]" .. nbsp .. "SPEAKER_00: Hej." }), {})
end

-- Writer and reader go through the same helpers (parser.split_label and friends): the proofreading
-- lines made from JSON read back as the same speaker and text, whatever Unicode space the text
-- has, and the untouched file is accepted by the save warnings.
local proof_rules = require("hljod.proof_rules")

local function unicode_spaces()
  local set = {
    "\194\133",
    "\194\160",
    "\225\154\128",
    "\226\128\168",
    "\226\128\169",
    "\226\128\175",
    "\226\129\159",
    "\227\128\128",
    "\28",
    "\29",
    "\30",
    "\31",
  }
  for last = 128, 138 do
    set[#set + 1] = "\226\128" .. string.char(last)
  end
  return set
end

-- Python's str.strip(), written out here so that the expectation does not use the helper
-- under test.
local function py_strip(text)
  local spaces = unicode_spaces()
  spaces[#spaces + 1] = " "
  local changed = true
  while changed do
    changed = false
    for _, space in ipairs(spaces) do
      if text:sub(1, #space) == space then
        text, changed = text:sub(#space + 1), true
      end
      if #text >= #space and text:sub(-#space) == space then
        text, changed = text:sub(1, -#space - 1), true
      end
    end
  end
  return text
end

local function generated(texts, speaker)
  local segments = { { start = 0, text = "Hej alla.", speaker = "SPEAKER_00" } }
  for index, text in ipairs(texts) do
    segments[#segments + 1] = { start = index * 5, text = text, speaker = speaker }
  end
  return { segments = segments }
end

T["JSON text with a Unicode space reads back as written by the proofreading lines"] = function()
  local failures = {}
  for _, space in ipairs(unicode_spaces()) do
    local texts = {
      "Note:" .. space .. "hello", -- after a colon in text that has no label
      "Note:" .. space .. "hello" .. space, -- and at the end
      space .. "hello", -- at the start
      "hello" .. space, -- at the end
      "hello" .. space .. "world", -- inside
      "SPEAKER_01:", -- a bare label and colon
      "Anna:" .. space, -- a name and a colon, then only a space
      space, -- alone
    }
    for _, speaker in ipairs({ "SPEAKER_00", "SPEAKER_01", "", false }) do
      local data = generated(texts, speaker or nil)
      local lines = parser.json_to_proof_lines(data)
      local parsed = parser.parse_lines(lines)
      local expected = { { speaker = "SPEAKER_00", text = "Hej alla." } }
      for _, text in ipairs(texts) do
        local clean = py_strip((text:gsub("%s+", " ")))
        if clean ~= "" then
          expected[#expected + 1] = { speaker = speaker or "", text = clean }
        end
      end
      local got = {}
      for _, segment in ipairs(parsed) do
        got[#got + 1] = { speaker = segment.speaker, text = segment.text }
      end
      if not vim.deep_equal(got, expected) then
        failures[#failures + 1] =
          string.format("U+%04X speaker %s reads back differently", vim.fn.char2nr(space), tostring(speaker))
      end
      -- The untouched file is accepted.
      local problems = proof_rules.save_problems(lines, { segments = proof_rules.machine_segments(data) })
      if #problems > 0 then
        failures[#failures + 1] =
          string.format("U+%04X speaker %s warns: %s", vim.fn.char2nr(space), tostring(speaker), problems[1].rule)
      end
    end
  end
  MiniTest.expect.equality(failures, {})
end

T["parse_line rejects non-segment lines"] = function()
  MiniTest.expect.equality(parser.parse_line(""), nil)
  MiniTest.expect.equality(parser.parse_line("plain text"), nil)
  MiniTest.expect.equality(parser.parse_line("[00:05] no fraction"), nil)
end

T["parse_lines keeps line numbers and skips blanks"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] A: one",
    "",
    "not a segment",
    "[00:10.00] B: two",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(segments[1].lnum, 1)
  MiniTest.expect.equality(segments[2].lnum, 4)
end

T["line_for_time covers first, last, between and before-first"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] A: one",
    "[00:10.00] B: two",
    "[00:20.00] A: three",
  })
  local table_ = parser.build_time_table(segments)
  MiniTest.expect.equality(parser.line_for_time(table_, 0).lnum, 1)
  MiniTest.expect.equality(parser.line_for_time(table_, 9.99).lnum, 1)
  MiniTest.expect.equality(parser.line_for_time(table_, 10).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 19.5).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 999).lnum, 3)
  MiniTest.expect.equality(parser.line_for_time(table_, -1), nil)
end

T["build_time_table sorts by start but keeps buffer line numbers"] = function()
  local segments = parser.parse_lines({
    "[00:20.00] A: three",
    "[00:00.00] A: one",
    "[00:10.00] B: two",
  })
  local table_ = parser.build_time_table(segments)
  MiniTest.expect.equality(parser.line_for_time(table_, 5).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 15).lnum, 3)
  MiniTest.expect.equality(parser.line_for_time(table_, 25).lnum, 1)
end

T["srt_to_proof_lines rounds centiseconds without minute overflow"] = function()
  local lines = parser.srt_to_proof_lines(table.concat({
    "1",
    "00:00:59,996 --> 00:01:01,500",
    "[SPEAKER_00]: hello",
    "",
  }, "\n"))
  MiniTest.expect.equality(lines, { "[01:00.00] SPEAKER_00: hello" })
end

T["committed speech fixture parses and aligns with its srt"] = function()
  local proof = vim.fn.readfile("tests/fixtures/samtal/samtal_proof.txt")
  local segments = parser.parse_lines(proof)
  MiniTest.expect.equality(#segments, 19)
  local speakers = {}
  for _, segment in ipairs(segments) do
    speakers[segment.speaker] = true
  end
  MiniTest.expect.equality(speakers["SPEAKER_00"], true)
  MiniTest.expect.equality(speakers["SPEAKER_01"], true)

  local srt_file = io.open("tests/fixtures/samtal/samtal.srt", "r")
  MiniTest.expect.equality(srt_file ~= nil, true)
  local srt_text = srt_file:read("*a")
  srt_file:close()
  local ref_lines = parser.srt_to_proof_lines(srt_text)
  MiniTest.expect.equality(#ref_lines, 19)
  local same = 0
  for i = 1, #proof do
    if ref_lines[i] == proof[i] then
      same = same + 1
    end
  end
  -- 18 of 19 lines align exactly; the remaining one differs by a
  -- single centisecond of rounding in the source timestamps.
  MiniTest.expect.equality(same, 18)
end

T["diff reference lines carry proof timestamps (no false changes)"] = function()
  local diff = require("hljod.diff")
  local proof = vim.fn.readfile("tests/fixtures/samtal/samtal_proof.txt")
  local bufnr = 1
  local session = {
    original_srt = "tests/fixtures/samtal/samtal.srt",
    bufnr = bufnr,
    lines = proof,
  }
  local ref_lines = diff.ref_lines(session, bufnr)
  MiniTest.expect.equality(ref_lines, proof)
end

T["diff reference pairs close cues in time order"] = function()
  local diff = require("hljod.diff")
  local proof = { "[00:10.00] SPEAKER_00: ja", "[00:10.01] SPEAKER_01: nej" }
  local pristine = vim.deepcopy(proof)
  local srt_lines = {
    "1",
    "00:00:10,005 --> 00:00:10,500",
    "SPEAKER_00: ja",
    "",
    "2",
    "00:00:10,015 --> 00:00:10,900",
    "SPEAKER_01: nej",
    "",
  }
  local srt_path = vim.fn.getcwd() .. "/.tmp/n1_pair_close.srt"
  vim.fn.mkdir(vim.fn.fnamemodify(srt_path, ":h"), "p")
  vim.fn.writefile(srt_lines, srt_path)
  local bufnr = 1
  local session = { original_srt = srt_path, bufnr = bufnr, lines = proof }
  local ref = diff.ref_lines(session, bufnr)
  local hunks =
    ---@diagnostic disable-next-line: deprecated -- vim.text.diff is newer than what runs the tests
    vim.diff(table.concat(ref, "\n") .. "\n", table.concat(pristine, "\n") .. "\n", { result_type = "indices" }) --[[@as integer[][] ]]
  local changed = 0
  for _, h in ipairs(hunks) do
    changed = changed + math.max(h[2], h[4])
  end
  MiniTest.expect.equality(changed, 0)
  os.remove(srt_path)
end

T["speaker change line continues the segment with a new speaker"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] SPEAKER_00: first part",
    "SPEAKER_01: Ja.",
    "[00:05.00] SPEAKER_01: next segment",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(#segments[1].parts, 2)
  MiniTest.expect.equality(segments[1].parts[2].speaker, "SPEAKER_01")
  MiniTest.expect.equality(segments[1].parts[2].text, "Ja.")
  MiniTest.expect.equality(segments[1].parts[2].lnum, 2)
end

T["plain continuation lines keep the segment speaker"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] SPEAKER_00: first part",
    "continues here",
    "and here too",
    "[00:05.00] SPEAKER_01: next",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(#segments[1].parts, 3)
  MiniTest.expect.equality(segments[1].parts[3].speaker, "SPEAKER_00")
  MiniTest.expect.equality(segments[1].parts[2].text, "continues here")
end

T["continuation before the first segment is unparsed, blanks are fine"] = function()
  local lines = {
    "SPEAKER_01: Ja.",
    "",
    "orphan continuation",
    "[00:00.00] SPEAKER_00: first real segment",
  }
  local unparsed = parser.unparsed_lines(lines)
  MiniTest.expect.equality(#unparsed, 2)
  MiniTest.expect.equality(unparsed[1].lnum, 1)
  MiniTest.expect.equality(unparsed[1].category, "orphan")
  MiniTest.expect.equality(unparsed[2].lnum, 3)
  MiniTest.expect.equality(unparsed[2].category, "orphan")
  local segments = parser.parse_lines(lines)
  MiniTest.expect.equality(#segments, 1)
  MiniTest.expect.equality(#segments[1].parts, 1)
end

T["unparsed_lines reports each category with its line number"] = function()
  local lines = {
    "orphan line",
    "[00:00.00] SPEAKER_00: first",
    "[00:01.00] SPEAKER_01: intro",
    "SPEAKER_01: ",
    "[00:05,10] SPEAKER_01: typo",
  }
  local unparsed = parser.unparsed_lines(lines)
  MiniTest.expect.equality(#unparsed, 3)
  MiniTest.expect.equality(unparsed[1].lnum, 1)
  MiniTest.expect.equality(unparsed[1].category, "orphan")
  MiniTest.expect.equality(unparsed[2].lnum, 4)
  MiniTest.expect.equality(unparsed[2].category, "empty")
  MiniTest.expect.equality(unparsed[3].lnum, 5)
  MiniTest.expect.equality(unparsed[3].category, "malformed")
  local warning = parser.unparsed_warning(unparsed)
  MiniTest.expect.equality(warning:find("line 5 looks like a timestamp but does not parse", 1, true) ~= nil, true)
  MiniTest.expect.equality(warning:find("kept as text of the previous segment", 1, true) ~= nil, true)
end

T["overlay reference pairs cues to proofreading lines by time (A1 matrix)"] = function()
  local diff = require("hljod.diff")
  local proof = vim.fn.readfile("tests/fixtures/samtal/samtal_proof.txt")
  local function count_changed(lines)
    local bufnr = 1
    local session = { original_srt = "tests/fixtures/samtal/samtal.srt", bufnr = bufnr, lines = lines }
    local ref = diff.ref_lines(session, bufnr)
    local hunks =
      ---@diagnostic disable-next-line: deprecated -- vim.text.diff is newer than what runs the tests
      vim.diff(table.concat(ref, "\n") .. "\n", table.concat(lines, "\n") .. "\n", { result_type = "indices" }) --[[@as integer[][] ]]
    local changed = 0
    for _, h in ipairs(hunks) do
      changed = changed + math.max(h[2], h[4])
    end
    return #hunks, changed
  end

  local nh, nc = count_changed(proof)
  MiniTest.expect.equality(nh, 0)
  MiniTest.expect.equality(nc, 0)

  local merged = vim.deepcopy(proof)
  merged[4] = merged[4] .. " " .. merged[5]:gsub("^%[[^%]]+%]%s+SPEAKER_%d+:%s+", "")
  table.remove(merged, 5)
  nh, nc = count_changed(merged)
  MiniTest.expect.equality(nh, 1)
  MiniTest.expect.equality(nc, 2)

  local split = vim.deepcopy(proof)
  table.insert(split, 3, "[00:02.00] SPEAKER_01: inskjuten rad")
  nh, nc = count_changed(split)
  MiniTest.expect.equality(nh, 1)
  MiniTest.expect.equality(nc, 1)

  local deleted = vim.deepcopy(proof)
  table.remove(deleted, 5)
  nh, nc = count_changed(deleted)
  MiniTest.expect.equality(nh, 1)
  MiniTest.expect.equality(nc, 1)

  local changed_text = vim.deepcopy(proof)
  changed_text[5] = changed_text[5]:gsub("vikarie", "ersättare")
  nh, nc = count_changed(changed_text)
  MiniTest.expect.equality(nh, 1)
  MiniTest.expect.equality(nc, 1)
end

T["known speaker labels switch speakers, other colon text does not"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] Klara: hej",
    "Oskar: Ja.",
    "Hon sa: ja",
    "[00:05.00] Oskar: next segment",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(segments[1].parts[2].speaker, "Oskar")
  MiniTest.expect.equality(segments[1].parts[3].speaker, "Oskar")
  MiniTest.expect.equality(segments[1].parts[3].text, "Hon sa: ja")
end

T["speaker label needs a space after the colon and text after it"] = function()
  local lines = {
    "[00:00.00] SPEAKER_00: first",
    "SPEAKER_01:Ja.",
    "SPEAKER_01: ",
    "[00:05.00] SPEAKER_01: second",
  }
  local segments = parser.parse_lines(lines)
  MiniTest.expect.equality(#segments[1].parts, 2)
  MiniTest.expect.equality(segments[1].parts[2].text, "SPEAKER_01:Ja.")
  local unparsed = parser.unparsed_lines(lines)
  MiniTest.expect.equality(#unparsed, 1)
  MiniTest.expect.equality(unparsed[1].lnum, 3)
  MiniTest.expect.equality(unparsed[1].category, "empty")
end

T["speaker labels with å/ä/ö and spaces are recognised when known"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] Åsa: hej",
    "Örjan: Ja.",
    "[00:05.00] Örjan: sen",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(segments[1].parts[2].speaker, "Örjan")
  MiniTest.expect.equality(segments[1].parts[2].text, "Ja.")

  local segments2 = parser.parse_lines({
    "[00:00.00] Klara Berg: hej",
    "Oskar Lind: Ja.",
    "[00:05.00] Oskar Lind: sen",
  })
  MiniTest.expect.equality(#segments2, 2)
  MiniTest.expect.equality(segments2[1].parts[2].speaker, "Oskar Lind")
  MiniTest.expect.equality(segments2[1].parts[2].text, "Ja.")
end

T["SPEAKER_nn label is recognised even if not seen on a timestamped line"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] Klara: hej",
    "SPEAKER_99: nytt",
    "[00:05.00] Klara: sen",
  })
  MiniTest.expect.equality(segments[1].parts[2].speaker, "SPEAKER_99")
  MiniTest.expect.equality(segments[1].parts[2].text, "nytt")
end

T["cue_text skips an empty first run instead of breaking the cue"] = function()
  local text, ok = parser.to_srt({
    "[00:00.00] SPEAKER_00: ",
    "SPEAKER_01: Ja.",
    "[00:05.00] SPEAKER_01: next",
  }, 10)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(text:find("[SPEAKER_00]:", 1, true), nil)
  MiniTest.expect.equality(text:find("[SPEAKER_01]: Ja.", 1, true) ~= nil, true)
end

T["a timestamped line with a label and nothing after the colon is an empty first run (krissen/hljod#26)"] = function()
  -- hljod reads "[ts] SPEAKER_00:" as it reads "[ts] SPEAKER_00: ": the words of that segment go to
  -- the speaker of the next line. Only a label the reader knows is a label: another word before a
  -- colon at the end of the line is text.
  local lines = { "[00:00.00] SPEAKER_00:", "SPEAKER_01: Hej där.", "[00:05.00] Obs:", "[00:07.00] Anna:" }
  local segments = parser.parse_lines(lines)
  MiniTest.expect.equality(segments[1].speaker, "SPEAKER_00")
  MiniTest.expect.equality(segments[1].text, "")
  MiniTest.expect.equality(segments[1].parts[2].speaker, "SPEAKER_01")
  MiniTest.expect.equality(segments[2].speaker, "")
  MiniTest.expect.equality(segments[2].text, "Obs:")
  MiniTest.expect.equality(parser.parse_line(lines[1]).text_col0, #lines[1])
  MiniTest.expect.equality(parser.unparsed_lines(lines), {})
  -- A label found on a line with text, or given by the clip, is known too.
  local known = parser.parse_lines({ "[00:00.00] Anna: hej", "[00:05.00] Anna:" })
  MiniTest.expect.equality(known[2].speaker, "Anna")
  MiniTest.expect.equality(known[2].text, "")
  MiniTest.expect.equality(parser.parse_lines({ "[00:00.00] Anna:" }, { Anna = true })[1].speaker, "Anna")
  -- The cue holds the next speaker's line only.
  local srt = parser.to_srt({ lines[1], lines[2], "[00:05.00] SPEAKER_01: Nästa." }, 10)
  MiniTest.expect.equality(srt:find("SPEAKER_00", 1, true), nil)
  MiniTest.expect.equality(srt:find("[SPEAKER_01]: Hej där.", 1, true) ~= nil, true)
end

T["srt_to_proof_lines normalizes line endings and BOM"] = function()
  local lf = table.concat({
    "1",
    "00:00:01,000 --> 00:00:02,000",
    "[SPEAKER_00]: Hej",
    "",
    "2",
    "00:00:03,500 --> 00:00:04,000",
    "[SPEAKER_01]: Två",
    "",
  }, "\n")
  local expected = parser.srt_to_proof_lines(lf)

  local variants = {
    CRLF = lf:gsub("\n", "\r\n"),
    CR = lf:gsub("\n", "\r"),
    ["BOM+LF"] = "\239\187\191" .. lf,
    ["BOM+CRLF"] = "\239\187\191" .. lf:gsub("\n", "\r\n"),
    trailing_blank_lines = lf .. "\n\n\n",
    trailing_space_after_cue_number = table.concat({
      "1 ",
      "00:00:01,000 --> 00:00:02,000 ",
      "[SPEAKER_00]: Hej",
      "",
      "2\t",
      "00:00:03,500 --> 00:00:04,000",
      "[SPEAKER_01]: Två",
      "",
    }, "\n"),
  }

  for name, text in pairs(variants) do
    local got = parser.srt_to_proof_lines(text)
    MiniTest.expect.equality(got, expected, { fail_reason = "srt variant " .. name })
  end
end

T["parse_line/parse_lines normalizes line endings and BOM for proofreading lines"] = function()
  local lines_lf = {
    "[00:00.00] SPEAKER_00: first",
    "[00:05.00] SPEAKER_01: second",
  }
  local expected = parser.parse_lines(lines_lf)
  MiniTest.expect.equality(#expected, 2)

  local variants = {
    CRLF = { "[00:00.00] SPEAKER_00: first\r", "[00:05.00] SPEAKER_01: second\r" },
    CR = { "[00:00.00] SPEAKER_00: first\r", "[00:05.00] SPEAKER_01: second\r" },
    ["BOM+LF"] = { "\239\187\191[00:00.00] SPEAKER_00: first", "[00:05.00] SPEAKER_01: second" },
    ["BOM+CRLF"] = { "\239\187\191[00:00.00] SPEAKER_00: first\r", "[00:05.00] SPEAKER_01: second\r" },
    trailing_blank_lines = { "[00:00.00] SPEAKER_00: first", "[00:05.00] SPEAKER_01: second", "", "" },
    trailing_space_after_timestamp = { "[00:00.00] SPEAKER_00: first ", "[00:05.00] SPEAKER_01: second\t" },
  }

  for name, lines in pairs(variants) do
    local got = parser.parse_lines(lines)
    MiniTest.expect.equality(#got, #expected, { fail_reason = "proof variant count " .. name })
    for i, seg in ipairs(expected) do
      MiniTest.expect.equality(got[i].start, seg.start, { fail_reason = "proof variant start " .. name })
      MiniTest.expect.equality(got[i].speaker, seg.speaker, { fail_reason = "proof variant speaker " .. name })
      MiniTest.expect.equality(got[i].text, seg.text, { fail_reason = "proof variant text " .. name })
    end
  end
end

T["srt_to_proof_lines parses blocks without guessing from text content"] = function()
  local srt = table.concat({
    "1",
    "00:00:01,000 --> 00:00:02,000",
    "2026",
    "",
    "00:00:03,000 --> 00:00:04,000",
    "00:00:05,000",
    "",
    "3",
    "00:00:05,000 --> 00:00:06,000",
    "line one",
    "line two",
    "",
    "4",
    "00:00:07,000 --> 00:00:08,000",
    "",
    "",
  }, "\n")
  local got = parser.srt_to_proof_lines(srt)
  MiniTest.expect.equality(got, {
    "[00:01.00] 2026",
    "[00:03.00] 00:00:05,000",
    "[00:05.00] line one line two",
  })
end

T["parse_line preserves empty speaker utterance (syntax space after colon)"] = function()
  local cases = {
    { name = "empty with trailing space", line = "[00:00.00] SPEAKER_00: ", speaker = "SPEAKER_00", text = "" },
    { name = "empty with CRLF", line = "[00:00.00] SPEAKER_00: \r", speaker = "SPEAKER_00", text = "" },
    { name = "speaker with text", line = "[00:00.00] SPEAKER_00: hello", speaker = "SPEAKER_00", text = "hello" },
    { name = "text without speaker", line = "[00:00.00] hello", speaker = "", text = "hello" },
  }
  for _, case in ipairs(cases) do
    local seg = parser.parse_line(case.line)
    MiniTest.expect.equality(seg ~= nil, true, { fail_reason = case.name })
    MiniTest.expect.equality(seg.speaker, case.speaker, { fail_reason = case.name })
    MiniTest.expect.equality(seg.text, case.text, { fail_reason = case.name })
  end

  -- continuation line after an empty speaker utterance keeps speaker context
  local lines = {
    "[00:00.00] SPEAKER_00: ",
    "fortsatt rad",
  }
  local segments = parser.parse_lines(lines)
  MiniTest.expect.equality(#segments, 1)
  MiniTest.expect.equality(segments[1].speaker, "SPEAKER_00")
  MiniTest.expect.equality(segments[1].text, "")
  MiniTest.expect.equality(segments[1].parts[2].speaker, "SPEAKER_00")
  MiniTest.expect.equality(segments[1].parts[2].text, "fortsatt rad")
end

T["labels given by the caller make a line a speaker change, in every reader of the lines"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "Eva: Mm.", "SPEAKER_01: Ja.", "Eva:" }
  local plain = parser.parse_lines(lines)
  MiniTest.expect.equality(#plain[1].parts, 4)
  MiniTest.expect.equality(plain[1].parts[2], { lnum = 2, speaker = "SPEAKER_00", text = "Eva: Mm.", text_col0 = 0 })
  local named = parser.parse_lines(lines, { Eva = true })
  MiniTest.expect.equality(named[1].parts[2].speaker, "Eva")
  MiniTest.expect.equality(named[1].parts[2].text, "Mm.")
  MiniTest.expect.equality(named[1].parts[2].text_col0, #"Eva: ")
  MiniTest.expect.equality(parser.unparsed_lines(lines), {})
  MiniTest.expect.equality(parser.unparsed_lines(lines, { Eva = true }), { { lnum = 4, category = "empty" } })
  local srt = parser.to_srt({ "[00:00.00] SPEAKER_00: Hej.", "Eva: Mm." }, 5, { Eva = true })
  MiniTest.expect.equality(srt:find("[Eva]: Mm.", 1, true) ~= nil, true)
end

T["word_spans cuts words at the spaces the syntax counts, bytes untouched"] = function()
  local nbsp = "\194\160"
  local line = "[00:01.00] SPEAKER_00: Hej " .. nbsp .. "du\227\128\128där\28x"
  local words = {}
  for _, span in ipairs(parser.word_spans(line, #"[00:01.00] SPEAKER_00: " + 1)) do
    words[#words + 1] = line:sub(span[1], span[2])
  end
  MiniTest.expect.equality(words, { "Hej", "du", "där", "x" })
  MiniTest.expect.equality(parser.word_spans("   "), {})
  MiniTest.expect.equality(parser.word_spans("ab cd"), { { 1, 2 }, { 4, 5 } })
  MiniTest.expect.equality(parser.word_spans("ab cd", 2), { { 2, 2 }, { 4, 5 } })
end

T["speaker_digits names the SPEAKER_nn labels only"] = function()
  MiniTest.expect.equality(parser.speaker_digits("SPEAKER_00"), "00")
  MiniTest.expect.equality(parser.speaker_digits("SPEAKER_007"), "007")
  MiniTest.expect.equality(parser.speaker_digits("SPEAKER_"), nil)
  MiniTest.expect.equality(parser.speaker_digits("SPEAKER_1a"), nil)
  MiniTest.expect.equality(parser.speaker_digits("Anna"), nil)
  MiniTest.expect.equality(parser.speaker_digits(""), nil)
end

-- Where the text of a line is (text_reader) and where its sentences begin (sentences): what the
-- word and sentence keys (motions.lua) read.

T["text_reader: the text starts after the timestamp and the label, and ends before trailing spaces"] = function()
  local lines = {
    "[00:00.00] SPEAKER_00: First  ",
    "[00:05.00] Unlabelled text",
    "[00:06.00] : empty name",
    "[00:07.00] SPEAKER_01:",
    "SPEAKER_00: untimed label",
    "SPEAKER_01:",
    "  plain continuation",
    "",
    "Zed: not a label of anyone",
    "\239\187\191[00:09.00] SPEAKER_00: with a byte order mark",
  }
  local reader = parser.text_reader(lines, nil)
  local function span(lnum)
    local first, stop = reader.span(lnum)
    return lines[lnum]:sub(first + 1, stop), first
  end
  MiniTest.expect.equality({ span(1) }, { "First", #"[00:00.00] SPEAKER_00: " })
  MiniTest.expect.equality({ span(2) }, { "Unlabelled text", #"[00:05.00] " })
  MiniTest.expect.equality({ span(3) }, { "empty name", #"[00:06.00] : " })
  MiniTest.expect.equality({ span(4) }, { "", #lines[4] })
  MiniTest.expect.equality({ span(5) }, { "untimed label", #"SPEAKER_00: " })
  MiniTest.expect.equality({ span(6) }, { "", #lines[6] })
  MiniTest.expect.equality({ span(7) }, { "  plain continuation", 0 })
  MiniTest.expect.equality({ span(8) }, { "", 0 })
  MiniTest.expect.equality({ span(9) }, { "Zed: not a label of anyone", 0 })
  MiniTest.expect.equality({ span(10) }, { "with a byte order mark", #"\239\187\191[00:09.00] SPEAKER_00: " })
  MiniTest.expect.equality(reader.span(11), nil)
  MiniTest.expect.equality(reader.stamped, true)
end

T["text_reader: a name is a label when the clip knows it, or a timestamped line has it"] = function()
  local lines = { "[00:00.00] Anna: Hej.", "Anna: svar", "Berit: svar", "[00:05.00] SPEAKER_01:" }
  local reader = parser.text_reader(lines, { Berit = true })
  MiniTest.expect.equality({ reader.span(2) }, { #"Anna: ", #lines[2] })
  MiniTest.expect.equality({ reader.span(3) }, { #"Berit: ", #lines[3] })
  -- A label on its own, with nothing after the colon, is a label of the clip's, not text.
  MiniTest.expect.equality({ reader.span(4) }, { #lines[4], #lines[4] })
end

T["text_reader: a line before the first timestamp is all text, and a file without any is not stamped"] = function()
  local lines = { "SPEAKER_00: orphan", "[00:00.00] SPEAKER_00: Hej." }
  MiniTest.expect.equality({ parser.text_reader(lines, nil).span(1) }, { 0, #lines[1] })
  local plain = parser.text_reader({ "SPEAKER_00: no timestamp anywhere", "text" }, nil)
  MiniTest.expect.equality(plain.stamped, false)
  MiniTest.expect.equality({ plain.span(1) }, { 0, #"SPEAKER_00: no timestamp anywhere" })
end

--- The sentences of a text as "start-stop" pairs of the text, to read in a table.
local function sentences_of(text)
  local line = "[00:01.00] SPEAKER_00: " .. text
  local first, stop = parser.text_reader({ line }, nil).span(1)
  local out = {}
  for _, sentence in ipairs(parser.sentences(line, first, stop)) do
    out[#out + 1] = line:sub(sentence.start + 1, sentence.stop)
  end
  return out
end

local SENTENCES = {
  { "Ja. Nej? Kanske!", { "Ja.", "Nej?", "Kanske!" } },
  { "Ja, den första var jag med på. Det var kul.", { "Ja, den första var jag med på.", "Det var kul." } },
  -- a pause is no end: two dots or more, a timed pause, and = (the speaker goes straight on)
  { "på.. eh två besök", { "på.. eh två besök" } },
  { "Nej... jag vet inte. Kanske.", { "Nej... jag vet inte.", "Kanske." } },
  { "Ja (2 s) nej (0,5 s) kanske. Sedan.", { "Ja (2 s) nej (0,5 s) kanske.", "Sedan." } },
  { "huset= Sedan. Då.", { "huset= Sedan.", "Då." } },
  -- a mark before the first word belongs to the sentence it begins
  { "*Ja.* Nej. ↑Så.↑ Okej.", { "*Ja.*", "Nej.", "↑Så.↑", "Okej." } },
  { "[hesitantly: Så.] Okej. Nej.", { "[hesitantly: Så.] Okej.", "Nej." } },
  { "[laughs.] Ja. <laughs.> Nej.", { "[laughs.] Ja.", "<laughs.> Nej." } },
  -- a full stop before a closing mark ends the sentence; the closing mark stays in it
  { 'Han sa "Nej." Hon sa (ja.) Sedan.', { 'Han sa "Nej."', "Hon sa (ja.)", "Sedan." } },
  { "Ja.Nej. Det.", { "Ja.Nej.", "Det." } },
  { "", {} },
  { "   ", {} },
  { "Bara ett ord", { "Bara ett ord" } },
}

for index, case in ipairs(SENTENCES) do
  T["sentences " .. index .. ": " .. case[1]] = function()
    MiniTest.expect.equality(sentences_of(case[1]), case[2])
  end
end

T["sentences: where each begins, and where the next one begins"] = function()
  local line = "[00:01.00] SPEAKER_00: Ja.   Nej. Då"
  local first, stop = parser.text_reader({ line }, nil).span(1)
  local got = parser.sentences(line, first, stop)
  MiniTest.expect.equality(#got, 3)
  MiniTest.expect.equality(got[1].start, first)
  MiniTest.expect.equality(got[1].stop, first + #"Ja.")
  MiniTest.expect.equality(got[1].next, got[2].start)
  MiniTest.expect.equality(got[2].start, first + #"Ja.   ")
  MiniTest.expect.equality(got[3].next, stop)
end

-- "[...]" is the transcriber's comment (hljod#46): a colon in it ends no label, and a line may
-- begin with one that begins with a digit.

T["a colon in a comment ends no label, for the reader or the writer"] = function()
  local eq = MiniTest.expect.equality
  for _, case in ipairs({
    { "[trevande:] Jag vet.", "", "[trevande:] Jag vet." },
    { "[syftar på: rektorn] Jag", "", "[syftar på: rektorn] Jag" },
    { "Jag [syftar på: rektorn]", "", "Jag [syftar på: rektorn]" },
    { "[trevande:]", "", "[trevande:]" },
    { "SPEAKER_01: [trevande:] Jag", "SPEAKER_01", "[trevande:] Jag" },
    { "Anna [viskar: tyst]: Jag", "Anna [viskar: tyst]", "Jag" },
    { "[så] Anna: Jag", "[så] Anna", "Jag" },
    { "[00: 5] Jag", "[00", "5] Jag" }, -- no letter, so no comment
    { "<syftar på: rektorn> Jag", "<syftar på", "rektorn> Jag" },
    { "[syftar på: (rektorn)] Jag", "[syftar på", "(rektorn)] Jag" },
  }) do
    local line, speaker, text = "[00:01.00] " .. case[1], case[2], case[3]
    local segment = parser.parse_line(line)
    eq({ segment.speaker, segment.text }, { speaker, text })
    eq(line:sub(segment.text_col0 + 1), text)
  end
  local data = { segments = { { start = 1, text = "[trevande:] Jag vet." }, { start = 2, text = "Hon sa: ja" } } }
  eq(parser.json_to_proof_lines(data), { "[00:01.00] [trevande:] Jag vet.", "[00:02.00] : Hon sa: ja" })
end

T["a line that begins with a comment is text of the line above, in every reader"] = function()
  local eq = MiniTest.expect.equality
  local comments = { "[2 personer skrattar] ja", "[2 på: ja] ja", "[syftar på: rektorn] ja", "[90-tal]" }
  for _, comment in ipairs(comments) do
    local lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Mm.", comment, "[00:05.00] SPEAKER_00: Tack." }
    eq(parser.unparsed_lines(lines), {})
    local part = parser.parse_lines(lines)[1].parts[3]
    eq({ part.lnum, part.speaker, part.text, part.text_col0 }, { 3, "SPEAKER_01", comment, 0 })
    eq(parser.starts_a_speaker_line(lines, 3), false)
    eq(parser.speakers_in(lines), { SPEAKER_00 = true, SPEAKER_01 = true })
    eq(parser.to_srt(lines, 6):find("[SPEAKER_01]: Mm. " .. comment, 1, true) ~= nil, true)
    table.remove(lines, 1)
    table.remove(lines, 1)
    eq(parser.unparsed_lines(lines), { { lnum = 1, category = "orphan" } })
  end
  for _, stamp in ipairs({
    "[00:o1.00]",
    "[00:05,00]",
    "[00:05.00]ja",
    "[12]",
    "[12:30 ja]",
    "[1oO lI]",
    "[1 a]",
    "[2 ja",
  }) do
    local lines = { "[00:00.00] SPEAKER_00: Hej.", stamp .. " ja" }
    eq(parser.unparsed_lines(lines), { { lnum = 2, category = "malformed" } })
  end
end

T["a long line is searched for comments in one pass"] = function()
  for _, piece in ipairs({ "[", "[å", "[a:", "[1:1] ", "[a: b] " }) do
    local text = "[1" .. piece:rep(60000)
    local started = os.clock()
    parser.split_label(text)
    parser.damaged_timestamp(text)
    MiniTest.expect.equality(os.clock() - started < 3, true)
  end
end

-- parse_line keeps what a line gave, by its text: after any run of edits the table must be the one a
-- parser with nothing kept builds.
T["the table after any edit is the one built with nothing kept"] = function()
  local function fresh()
    package.loaded["hljod.parser"] = nil
    local module = require("hljod.parser")
    package.loaded["hljod.parser"] = parser
    return module
  end
  local function table_of(module, lines, labels)
    local segments = module.parse_lines(lines, labels)
    return { segments, module.build_time_table(segments) }
  end
  math.randomseed(75)
  local function pick(list)
    return list[math.random(#list)]
  end
  local speakers = { "SPEAKER_00", "SPEAKER_01", "Eva", "Anna" }
  local function new_line()
    local stamp = string.format("[00:%02d.00]", math.random(0, 59))
    return pick({
      stamp .. " " .. pick(speakers) .. ": ja",
      stamp .. " " .. pick(speakers) .. ":",
      stamp .. " bara text",
      pick(speakers) .. ": mm",
      pick(speakers) .. ":",
      "och så",
      "",
    })
  end
  local edits = {
    function(lines, at)
      table.insert(lines, at, new_line())
    end,
    function(lines, at)
      table.remove(lines, at)
    end,
    function(lines, at)
      local cut = math.random(0, #lines[at])
      table.insert(lines, at + 1, lines[at]:sub(cut + 1))
      lines[at] = lines[at]:sub(1, cut)
    end,
    function(lines, at)
      lines[at] = lines[at] .. (table.remove(lines, at + 1) or "")
    end,
    function(lines, at) -- a label emptied
      lines[at] = lines[at]:gsub(": .*$", ":")
    end,
    function(lines, at) -- a label removed
      lines[at] = lines[at]:gsub("%a[%w_]*: ?", "", 1)
    end,
    function(lines, at) -- a timestamp broken, or mended
      if lines[at]:find("^%[00:") then
        lines[at] = lines[at]:gsub("^%[00:", "[00;")
      else
        lines[at] = lines[at]:gsub("^%[00;", "[00:")
      end
    end,
    function(lines, at)
      lines[at] = lines[at] .. "a"
    end,
  }
  local lines, history = { "[00:00.00] SPEAKER_00: hej" }, {}
  for step = 1, 1500 do
    if #history > 0 and math.random(8) == 1 then
      lines = table.remove(history)
    else
      history[#history + 1] = vim.list_slice(lines)
      if #lines == 0 then
        lines[1] = new_line()
      else
        pick(edits)(lines, math.random(#lines))
      end
    end
    local labels = pick({ {}, { Eva = true }, { Anna = true } })
    local got = table_of(parser, lines, labels)
    MiniTest.expect.equality({ step, got }, { step, table_of(fresh(), lines, labels) })
    -- What a caller writes on the table it got does not reach the next reading.
    for _, segment in ipairs(got[1]) do
      segment.speaker, segment.text, segment.start, segment.text_col0 = "x", "x", -1, -1
    end
  end
end

return T

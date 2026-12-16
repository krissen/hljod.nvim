-- What the finished line says, and to whom the lines around it belong. `o`, `i` and `I` write a
-- label; typing a digit over its number must name a speaker that exists (not SPEAKER_1 next to
-- SPEAKER_01), and the lines the key did not write or move must keep the speaker they had,
-- also when they have no label and follow the cursor line (and so would follow the new line).
-- Typed into a child Neovim. The matrix at the end is the invariant over all of it: every
-- reader (the segment table, the revised srt) agrees, and one `u` restores the buffer.

local eq = MiniTest.expect.equality

local child_helpers = dofile("tests/child.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local lines_of, wait_mode = child_helpers.lines_of, child_helpers.wait_mode
local cursor_of, put_cursor, finish = child_helpers.cursor_of, child_helpers.put_cursor, child_helpers.finish

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

local function contains(text, part)
  return text:find(part, 1, true) ~= nil
end

local function notes(child)
  return child.lua_get("_G.notes")
end

--- The speaker of each line that belongs to a segment, as the reader (and so the segment table
--- and the revised srt) has it: { [lnum] = speaker }.
local function speakers(child)
  return child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local ctx = require("hljod.subs").clip_context(session, 0)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local out = {}
    for _, entry in ipairs(require("hljod.speaker").sequence(lines, ctx.segments, session.clip_labels)) do
      out[tostring(entry.lnum)] = entry.speaker
    end
    return out
  end)()]])
end

local function revised_srt(child)
  child.lua('require("hljod.subs").write_revised(require("hljod.player").get_session_for_buffer(0), 0)')
  return vim.fn.readfile(child.lua_get('require("hljod.player").get_session_for_buffer(0).revised_srt'))
end

-- F1: a digit typed over the number

local TWO = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local function type_digit_reply(child, digit)
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys(digit, "<Tab>", "Mm.")
  finish(child)
end

T["F1: a digit of a known speaker gets that speaker's width (1 is SPEAKER_01)"] = function()
  local child = open_child(make_clip(TWO))
  type_digit_reply(child, "1")
  eq(lines_of(child)[2], "SPEAKER_01: Mm.")
  eq(speakers(child)["2"], "SPEAKER_01")
  eq(notes(child), {})
end

T["F1: a new number is padded to the width of the suggested label"] = function()
  local child = open_child(make_clip(TWO))
  type_digit_reply(child, "3")
  eq(lines_of(child)[2], "SPEAKER_03: Mm.")
  eq(speakers(child)["2"], "SPEAKER_03")
  eq(notes(child), {})
end

T["F1: what was typed is never shortened, and the suggestion is left alone"] = function()
  local child = open_child(make_clip(TWO))
  type_digit_reply(child, "007")
  eq(lines_of(child)[2], "SPEAKER_007: Mm.")
  child.type_keys("u")
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_01: Mm.")
end

T["F1: a number whose label has a wider width in the clip's files is that label"] = function()
  local child = open_child(make_clip(TWO, { machine = { { 0, "Hej." }, { 5, "Tack.", "SPEAKER_012" } } }))
  type_digit_reply(child, "12")
  eq(lines_of(child)[2], "SPEAKER_012: Mm.")
end

T["F1: a named speaker typed over the field stays as it is"] = function()
  local child = open_child(
    make_clip(
      { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Tack." },
      { machine = { { 0, "Hej." }, { 5, "Tack.", "Eva" } } }
    )
  )
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child)[2], "Eva: Mm.")
  eq(notes(child), {})
end

T["F1: one u restores the buffer, the cursor stays where the text is"] = function()
  local child = open_child(make_clip(TWO))
  type_digit_reply(child, "1")
  eq(lines_of(child)[2], "SPEAKER_01: Mm.")
  eq(cursor_of(child), { 2, #"SPEAKER_01: Mm." - 1 })
  child.type_keys("u")
  eq(lines_of(child), TWO)
end

T["F1: only the line the key wrote is normalised"] = function()
  local child = open_child(make_clip(TWO))
  child.type_keys("2G", "A", " x", "<Esc>")
  child.type_keys("o", "SPEAKER_1: Mm.", "<Esc>")
  eq(lines_of(child)[3], "SPEAKER_1: Mm.")
end

-- F3: a macro and typeahead

T["F3: in a macro nothing changes and the rest of the macro is aborted"] = function()
  local child = open_child(make_clip(TWO))
  child.lua([[vim.fn.setreg("q", vim.keycode(",o<Tab>Mm.<Esc>"))]])
  child.lua([[vim.fn.setreg("w", vim.keycode(",oAZ<Esc>"))]])
  child.type_keys("1G$")
  pcall(child.type_keys, "@q")
  eq(lines_of(child), TWO)
  eq(child.fn.mode(), "n")
  pcall(child.type_keys, "@w")
  eq(lines_of(child), TWO)
  local messages = child.lua_get('vim.fn.execute("messages")')
  eq(contains(messages, "do not work in a macro"), true, { fail_reason = messages })
end

T["F3: keys typed ahead are said to have gone into the current line"] = function()
  local child = open_child(make_clip(TWO))
  child.type_keys("1G$")
  -- The key runs and the callback after the keys that were queued with it, as typeahead does.
  child.lua([[vim.api.nvim_feedkeys(vim.keycode(",oMm.<Esc>"), "m", false)]])
  child.lua("vim.wait(300, function() return false end)")
  local got = notes(child)
  eq(#got >= 1, true, { fail_reason = vim.inspect(got) })
  eq(contains(got[#got], "went into the current line"), true, { fail_reason = got[#got] })
  eq(contains(got[#got], "`u`"), true, { fail_reason = got[#got] })
end

-- F4: leaving the buffer from insert mode, and a line that was moved by <CR>

T["F4: leaving the buffer in insert mode gives the notice"] = function()
  local child = open_child(make_clip(TWO))
  child.cmd("new")
  child.cmd("wincmd p")
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.", "<C-o><C-w>w")
  child.type_keys("<Esc>")
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 2"), true, { fail_reason = got[1] })
end

T["F4: leaving the buffer in insert mode normalises the number"] = function()
  local child = open_child(make_clip(TWO))
  child.cmd("new")
  child.cmd("wincmd p")
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("1", "<Tab>", "Mm.", "<C-o><C-w>w")
  child.type_keys("<Esc>")
  child.cmd("wincmd p")
  eq(lines_of(child)[2], "SPEAKER_01: Mm.")
  eq(notes(child), {})
end

T["F4: a <CR> before the text leaves the first non-blank line to judge"] = function()
  local child = open_child(make_clip(TWO))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.", "<Home>", "<CR>")
  finish(child)
  eq(lines_of(child)[2], "")
  eq(lines_of(child)[3], "SPEAKER_Zed: Mm.")
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 3"), true, { fail_reason = got[1] })
end

-- F2: lines without a label below the cursor line

local UNLABELLED = {
  "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?",
  "Och sen fortsatte jag.",
  "[00:05.00] SPEAKER_01: Tack.",
}

T["F2: o writes the speaker the line below had on it, in the same undo step"] = function()
  local child = open_child(make_clip(UNLABELLED))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child), {
    UNLABELLED[1],
    "SPEAKER_01: Mm.",
    "SPEAKER_00: Och sen fortsatte jag.",
    UNLABELLED[3],
  })
  child.type_keys("u")
  eq(lines_of(child), UNLABELLED)
end

T["F2: I leaves the moved text with the new speaker and the line below with the old one"] = function()
  local child = open_child(make_clip(UNLABELLED))
  put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej alla. ")
  child.type_keys(",I")
  wait_mode(child, "s")
  child.type_keys("<Tab>")
  finish(child)
  eq(lines_of(child), {
    "[00:00.00] SPEAKER_00: Hej alla.",
    "SPEAKER_01: Vad sa du?",
    "SPEAKER_00: Och sen fortsatte jag.",
    UNLABELLED[3],
  })
  child.type_keys("u")
  eq(lines_of(child), UNLABELLED)
end

T["F2: i keeps the moved text and the line below with the old speaker, and writes nothing on the line below"] = function()
  local child = open_child(make_clip(UNLABELLED))
  put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej alla. ")
  child.type_keys(",i")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child), {
    "[00:00.00] SPEAKER_00: Hej alla.",
    "SPEAKER_01: Mm.",
    "SPEAKER_00: Vad sa du?",
    "Och sen fortsatte jag.",
    UNLABELLED[3],
  })
  eq(speakers(child)["4"], "SPEAKER_00")
  eq(notes(child), {})
  child.type_keys("u")
  eq(lines_of(child), UNLABELLED)
end

T["F2: no speaker known for the line below: it is left, and a notice says it follows the new speaker"] = function()
  local lines = { "[00:00.00] Hej alla.", "Och sen fortsatte jag." }
  local child = open_child(make_clip(lines))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child), { lines[1], "SPEAKER_00: Mm.", lines[2] })
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 3"), true, { fail_reason = got[1] })
  eq(contains(got[1], "now follows the new speaker"), true, { fail_reason = got[1] })
end

-- The invariant: {o, I, i} x {segment with labels, without labels, the speaker only in the
-- transcript} x {nothing below, an unlabelled line, a labelled line, a blank line and an
-- unlabelled one} x {the suggestion kept, one digit, a new digit}.

local KINDS = {
  {
    name = "with labels",
    line = function(text)
      return "[00:10.00] SPEAKER_00: " .. text
    end,
    speaker = "SPEAKER_00",
    suggested = "SPEAKER_01",
  },
  {
    name = "without labels",
    line = function(text)
      return "[00:10.00] " .. text
    end,
    -- No label and no transcript: the segment is the speaker of the line before it, which is
    -- a guess; a plain line below is not given a label of it (the notice says so).
    guess = true,
    speaker = "SPEAKER_01",
    suggested = "SPEAKER_00",
  },
  {
    name = "the speaker only in the transcript",
    line = function(text)
      return "[00:10.00] " .. text
    end,
    machine = "SPEAKER_00",
    speaker = "SPEAKER_00",
    suggested = "SPEAKER_01",
  },
}

local BELOW = {
  { name = "nothing below", lines = {} },
  { name = "an unlabelled line below", lines = { "Och sen fortsatte jag." }, relabel = 1 },
  { name = "a labelled line below", lines = { "SPEAKER_01: Och sen svarade du." }, labelled = "SPEAKER_01" },
  { name = "a blank line and an unlabelled one", lines = { "", "Och sen fortsatte jag." }, relabel = 2 },
}

local TYPED = {
  { name = "suggestion kept", keys = nil },
  { name = "one digit", keys = "1", label = "SPEAKER_01" },
  { name = "a new digit", keys = "3", label = "SPEAKER_03" },
}

local FIRST = "Hej alla."
local MOVED = "Vad sa du?"

local function build(kind, below)
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack.", kind.line(FIRST .. " " .. MOVED) }
  for _, line in ipairs(below.lines) do
    lines[#lines + 1] = line
  end
  lines[#lines + 1] = "[00:15.00] SPEAKER_01: Nej."
  local machine = nil
  if kind.machine then
    machine = {
      { 0, "Hej." },
      { 5, "Tack.", "SPEAKER_01" },
      { 10, FIRST .. " " .. MOVED, kind.machine },
      { 15, "Nej.", "SPEAKER_01" },
    }
  end
  return lines, machine
end

local function srt_line_with(srt, text)
  for _, line in ipairs(srt) do
    if contains(line, text) then
      return line
    end
  end
  return ""
end

--- The finished buffer and the speaker of each of its lines, for one cell. `action` is "o" (a
--- reply), "I" (a split) or "i" (an interjection: the reply "Mm." between the two halves, the
--- moved text with the cursor line's label when that is a fact, else with the reply's speaker).
local function expected(kind, below, action, typed)
  local new_speaker = typed.label or kind.suggested
  local tested = kind.line(FIRST .. " " .. MOVED)
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack." }
  local who = { ["1"] = "SPEAKER_00", ["2"] = "SPEAKER_01", ["3"] = kind.speaker }
  local interject = action == "i"
  -- Whether the lines below keep their speaker by themselves: the moved text of an interjection
  -- has the cursor line's speaker, so the line below follows it as it followed the cursor line.
  local carries = interject and not kind.guess
  local first_below = 5
  if action == "o" then
    lines[3] = tested
    lines[4] = new_speaker .. ": Mm."
  elseif interject then
    lines[3] = kind.line(FIRST)
    lines[4] = new_speaker .. ": Mm."
    lines[5] = kind.guess and MOVED or (kind.speaker .. ": " .. MOVED)
    who["5"] = kind.guess and new_speaker or kind.speaker
    first_below = 6
  else
    lines[3] = kind.line(FIRST)
    lines[4] = new_speaker .. ": " .. MOVED
  end
  who["4"] = new_speaker
  for index, line in ipairs(below.lines) do
    local lnum = first_below - 1 + index
    if line ~= "" then
      if carries and below.relabel == index then
        who[tostring(lnum)] = kind.speaker
      elseif below.relabel == index and kind.guess then
        who[tostring(lnum)] = new_speaker
      elseif below.relabel == index then
        line = kind.speaker .. ": " .. line
        who[tostring(lnum)] = kind.speaker
      else
        who[tostring(lnum)] = below.labelled
      end
    end
    lines[lnum] = line
  end
  lines[#lines + 1] = "[00:15.00] SPEAKER_01: Nej."
  who[tostring(#lines)] = "SPEAKER_01"
  return lines, who
end

for _, kind in ipairs(KINDS) do
  for _, below in ipairs(BELOW) do
    T[string.format("matrix: %s, %s", kind.name, below.name)] = function()
      local lines, machine = build(kind, below)
      local child = open_child(make_clip(lines, { machine = machine }))
      for _, action in ipairs({ "o", "I", "i" }) do
        for _, typed in ipairs(TYPED) do
          local where = string.format("%s, %s, %s, %s", kind.name, below.name, action, typed.name)
          local function say(what)
            return { fail_reason = where .. ": " .. what }
          end
          local want_lines, want_speakers = expected(kind, below, action, typed)
          if action == "o" then
            put_cursor(child, 3, 0)
            child.type_keys(",o")
          else
            put_cursor(child, 3, #kind.line(FIRST .. " "))
            child.type_keys("," .. action)
          end
          wait_mode(child, "s")
          if typed.keys then
            child.type_keys(typed.keys)
          end
          child.type_keys("<Tab>")
          if action ~= "I" then
            child.type_keys("Mm.")
          end
          finish(child)
          eq(lines_of(child), want_lines, say("the finished buffer"))
          eq(speakers(child), want_speakers, say("the speaker of each line"))
          local srt = revised_srt(child)
          local new_text = action == "I" and MOVED or "Mm."
          eq(
            srt_line_with(srt, new_text):find("^%[" .. want_speakers["4"] .. "%]: ") ~= nil,
            true,
            say("the new line in the srt: " .. srt_line_with(srt, new_text))
          )
          if action == "i" then
            eq(
              srt_line_with(srt, MOVED):find("^%[" .. want_speakers["5"] .. "%]: ") ~= nil,
              true,
              say("the moved text in the srt: " .. srt_line_with(srt, MOVED))
            )
          end
          local first_below = action == "i" and 6 or 5
          for index, line in ipairs(below.lines) do
            if line ~= "" then
              local lnum = tostring(first_below - 1 + index)
              local text = line:gsub("^SPEAKER_%d+: ", "")
              local row = srt_line_with(srt, text)
              eq(
                row:find("^%[" .. want_speakers[lnum] .. "%]: ") ~= nil,
                true,
                say("the line below in the srt: " .. row)
              )
            end
          end
          local named = table.concat(notes(child), "\n")
          if kind.guess and below.relabel then
            local lnum = first_below - 1 + below.relabel
            eq(contains(named, "line " .. lnum .. " has no speaker label"), true, say(named))
          end
          if action == "i" and kind.guess then
            eq(contains(named, "line 5, the text after the reply, has no speaker label"), true, say(named))
          end
          if not (kind.guess and (below.relabel or action == "i")) then
            eq(named, "", say(named))
          end
          child.type_keys("u")
          eq(lines_of(child), lines, say("one u"))
          child.lua("_G.notes = {}")
        end
      end
    end
  end
end

-- The invariant for the speakers that are only a guess. A timestamped line without a label that
-- the transcript has no speaker for (UNKNOWN, none, or no JSON at all) has no speaker the reader
-- knows; `speaker.sequence` guesses the one before it, which is fine for a suggestion and wrong to
-- write into the file. Every line the key did not write or move keeps the speaker the reader gave
-- it, or a notice names the line; and a label that is written is the line's own speaker, never one
-- of another segment.

--- { [lnum] = speaker } for every part the reader reads, "" for no speaker.
local function reader_speakers(child)
  return child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local out = {}
    for _, segment in ipairs(require("hljod.parser").parse_lines(lines, session.clip_labels)) do
      for _, part in ipairs(segment.parts) do
        out[tostring(part.lnum)] = part.speaker
      end
    end
    return out
  end)()]])
end

local GUESSED = {
  { name = "UNKNOWN in the JSON", machine = "UNKNOWN" },
  { name = "no speaker in the JSON", machine = false },
  { name = "no JSON", machine = nil },
}

local BELOW_GUESSED = {
  { name = "an unlabelled line", lines = { "Och sen fortsatte jag." } },
  { name = "an empty label, then an unlabelled line", lines = { "SPEAKER_01: ", "Och sen fortsatte jag." } },
  { name = "a labelled line", lines = { "SPEAKER_01: Och sen svarade du." } },
}

for _, source in ipairs(GUESSED) do
  for _, below in ipairs(BELOW_GUESSED) do
    T[string.format("guess matrix: %s, %s", source.name, below.name)] = function()
      local text = FIRST .. " " .. MOVED
      local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack.", "[00:10.00] " .. text }
      vim.list_extend(lines, below.lines)
      lines[#lines + 1] = "[00:15.00] SPEAKER_01: Nej."
      local machine = nil
      if source.name ~= "no JSON" then
        machine =
          { { 0, "Hej." }, { 5, "Tack.", "SPEAKER_01" }, { 10, text, source.machine }, { 15, "Nej.", "SPEAKER_01" } }
      end
      local child = open_child(make_clip(lines, { machine = machine }))
      for _, action in ipairs({ "o", "I", "i" }) do
        local function say(what)
          return { fail_reason = string.format("%s, %s, %s: %s", source.name, below.name, action, what) }
        end
        local before = reader_speakers(child)
        if action == "o" then
          put_cursor(child, 3, 0)
          child.type_keys(",o")
        else
          put_cursor(child, 3, #"[00:10.00] Hej alla. ")
          child.type_keys("," .. action)
        end
        wait_mode(child, "s")
        child.type_keys("<Tab>")
        if action ~= "I" then
          child.type_keys("Mm.")
        end
        finish(child)
        local after_lines = lines_of(child)
        local after = reader_speakers(child)
        local named = table.concat(notes(child), "\n")
        -- An interjection puts the reply and the moved text in; the moved text has no label (the
        -- speaker is a guess), follows the reply's speaker, and the notice names it.
        local added = action == "i" and 2 or 1
        for final = 1, #after_lines do
          if final ~= 4 and not (action == "i" and final == 5) then
            local original = final <= 3 and final or final - added
            local line = lines[original]
            local written = after_lines[final]
            if final == 3 and action ~= "o" then
              line = written
            end
            if written ~= line then
              -- Only a label may have been written, and it is the line's own speaker.
              local label = written:match("^(.-): ")
              eq(
                label ~= nil and written == label .. ": " .. line,
                true,
                say("line " .. final .. " changed: " .. written)
              )
              eq(
                label ~= "" and label == before[tostring(original)],
                true,
                say("the label written on line " .. final .. ": " .. label)
              )
            end
            if before[tostring(original)] ~= nil and after[tostring(final)] ~= before[tostring(original)] then
              eq(
                contains(named, "line " .. final .. " "),
                true,
                say("line " .. final .. " changed speaker without a notice: " .. named)
              )
            end
          end
        end
        if action == "i" then
          eq(
            contains(named, "line 5, the text after the reply, has no speaker label"),
            true,
            say("the moved text has no notice: " .. named)
          )
        end
        child.type_keys("u")
        eq(lines_of(child), lines, say("one u"))
        child.lua("_G.notes = {}")
      end
    end
  end
end

-- The class: what the save reports about the file is still reported after a key, on the same line
-- shifted by one. A line the reader cannot read (a timestamp that does not parse) must not be
-- changed, and no problem may be hidden behind a label or a new line. Each problem the save
-- reports today, on the line right below the cursor line and on the one after it.

--- Every problem the save reports, as "rule@line" (what unparsed_lines reports counts too).
local function problems_of(child)
  return child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local out = {}
    for _, entry in ipairs(require("hljod.parser").unparsed_lines(lines, session.clip_labels)) do
      out[#out + 1] = "unparsed:" .. entry.category .. "@" .. entry.lnum
    end
    local ctx = require("hljod.subs").clip_context(session, 0)
    for _, problem in ipairs(require("hljod.proof_rules").save_problems(lines, ctx)) do
      out[#out + 1] = problem.rule .. "@" .. tostring(problem.lnum)
    end
    table.sort(out)
    return out
  end)()]])
end

local PROBLEMS = {
  { name = "malformed timestamp, a letter", line = "[00:0x.00] Vad sa du?" },
  { name = "malformed timestamp, a comma", line = "[00:05,00] SPEAKER_01: Vad sa du?" },
  { name = "malformed timestamp, no space", line = "[00:05.00]Vad sa du?" },
  { name = "unknown label on a timestamped line", line = "[00:05.00] Zed: Vad sa du?" },
  { name = "inline timestamp", line = "[00:05.00] SPEAKER_01: Vad [00:06.00] sa du?" },
  { name = "inline label", line = "[00:05.00] SPEAKER_01: Vad SPEAKER_00: sa du?" },
  { name = "empty label", line = "SPEAKER_01:" },
  { name = "unmatched timestamp", line = "[00:07.50] SPEAKER_01: Vad sa du?" },
}

local CLASS_MACHINE = { { 0, "Hej alla. Ja." }, { 5, "Vad sa du?", "SPEAKER_01" }, { 10, "Tack.", "SPEAKER_00" } }

for _, problem in ipairs(PROBLEMS) do
  for _, place in ipairs({ "right below", "one further down" }) do
    T[string.format("class: %s, %s the cursor line", problem.name, place)] = function()
      local lines = { "[00:00.00] SPEAKER_00: Hej alla. Ja." }
      if place == "one further down" then
        lines[#lines + 1] = "Och sen mer."
      end
      lines[#lines + 1] = problem.line
      lines[#lines + 1] = "[00:10.00] SPEAKER_00: Tack."
      local child = open_child(make_clip(lines, { machine = CLASS_MACHINE }))
      local before = problems_of(child)
      eq(#before >= 1, true, { fail_reason = problem.name .. ": the save reports nothing to begin with" })
      for _, action in ipairs({ "o", "I", "i" }) do
        local where = string.format("%s, %s, %s", problem.name, place, action)
        if action == "o" then
          put_cursor(child, 1, 0)
          child.type_keys(",o")
        else
          put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej alla. ")
          child.type_keys("," .. action)
        end
        wait_mode(child, "s")
        child.type_keys("<Tab>")
        if action ~= "I" then
          child.type_keys("Mm.")
        end
        finish(child)
        local after = problems_of(child)
        local present = {}
        for _, entry in ipairs(after) do
          present[entry] = true
        end
        for _, entry in ipairs(before) do
          local rule, lnum = entry:match("^(.-)@(%d+)$")
          local added = action == "i" and 2 or 1
          local shifted = rule .. "@" .. (tonumber(lnum) > 1 and tonumber(lnum) + added or tonumber(lnum))
          eq(present[shifted], true, { fail_reason = where .. ": " .. entry .. " is gone; now " .. vim.inspect(after) })
        end
        child.type_keys("u")
        eq(lines_of(child), lines, { fail_reason = where .. ": one u" })
      end
    end
  end
end

-- The same problems, over the switch: it writes nothing on a line the reader cannot read, nor on
-- what follows it up to the next timestamp, and every problem the save reported is still reported
-- on the same line.

for _, problem in ipairs(PROBLEMS) do
  for _, place in ipairs({ "right below", "one further down" }) do
    T[string.format("class: %s, %s the cursor line, switched", problem.name, place)] = function()
      local lines = { "[00:00.00] SPEAKER_00: Hej alla. Ja." }
      if place == "one further down" then
        lines[#lines + 1] = "Och sen mer."
      end
      lines[#lines + 1] = problem.line
      lines[#lines + 1] = "Och efter."
      lines[#lines + 1] = "[00:10.00] SPEAKER_00: Tack."
      local child = open_child(make_clip(lines, { machine = CLASS_MACHINE }))
      local before = problems_of(child)
      eq(#before >= 1, true, { fail_reason = problem.name .. ": the save reports nothing to begin with" })
      for press = 1, 3 do
        put_cursor(child, 1, 0)
        child.type_keys(",p")
        local after = problems_of(child)
        local present = {}
        for _, entry in ipairs(after) do
          present[entry] = true
        end
        for _, entry in ipairs(before) do
          local at = tonumber(entry:match("@(%d+)$"))
          if at and at ~= 1 then
            eq(
              present[entry],
              true,
              { fail_reason = "press " .. press .. ": " .. entry .. " is gone; now " .. vim.inspect(after) }
            )
          end
        end
        if problem.name:find("malformed", 1, true) then
          local now = lines_of(child)
          for lnum = 2, #lines do
            if lnum >= (place == "one further down" and 3 or 2) and lnum < #lines then
              eq(
                now[lnum],
                lines[lnum],
                { fail_reason = "press " .. press .. ": line " .. lnum .. " was changed: " .. now[lnum] }
              )
            end
          end
        end
      end
    end
  end
end

-- Which speakers exist, for a number typed over the field: a speaker that is only on an untimed
-- line counts as much as one on a timestamped line, in the JSON or in corrections.json, and the
-- line the key wrote does not vouch for its own label.

local EXISTING = {
  { name = "only on a timestamped line", place = "timestamped" },
  { name = "only on an untimed line above", place = "above" },
  { name = "only on an untimed line below", place = "below" },
  { name = "only in the JSON", place = "json" },
  { name = "only in corrections.json", place = "corrections" },
}

for _, existing in ipairs(EXISTING) do
  for _, width in ipairs({
    { name = "same width", label = "SPEAKER_01" },
    { name = "other width", label = "SPEAKER_1" },
  }) do
    for _, action in ipairs({ "o", "I", "i" }) do
      T[string.format("existing: %s, %s, %s", existing.name, width.name, action)] = function()
        local x = width.label
        local lines = { "[00:00.00] SPEAKER_00: Hej." }
        if existing.place == "above" then
          lines[#lines + 1] = x .. ": Okej."
        end
        lines[#lines + 1] = "[00:05.00] SPEAKER_07: Tja."
        local cursor = #lines + 1
        lines[cursor] = "[00:10.00] SPEAKER_00: Hej alla. Vad sa du?"
        if existing.place == "below" then
          lines[#lines + 1] = x .. ": Okej."
        end
        lines[#lines + 1] = existing.place == "timestamped" and ("[00:15.00] " .. x .. ": Nej.")
          or "[00:15.00] SPEAKER_07: Nej."
        local opts = {}
        if existing.place == "json" then
          opts.machine = { { 0, "Hej." }, { 5, "Tja.", "SPEAKER_07" }, { 20, "Extra.", x } }
        elseif existing.place == "corrections" then
          opts.corrections = { speakers = { [x] = x } }
        end
        local child = open_child(make_clip(lines, opts))
        if action == "o" then
          put_cursor(child, cursor, 0)
          child.type_keys(",o")
        else
          put_cursor(child, cursor, #"[00:10.00] SPEAKER_00: Hej alla. ")
          child.type_keys("," .. action)
        end
        wait_mode(child, "s")
        -- The suggestion is SPEAKER_07 (the other speaker before the line); the digits typed over its
        -- number name the speaker that exists, in whatever width it has.
        eq(lines_of(child)[cursor + 1]:match("^[^:]+"), "SPEAKER_07")
        child.type_keys(x:match("%d+$") == "01" and "1" or "1", "<Tab>")
        finish(child)
        eq(lines_of(child)[cursor + 1]:match("^[^:]+"), x, { fail_reason = existing.name .. ", " .. width.name })
        eq(notes(child), {})
        child.type_keys("u")
        eq(lines_of(child), lines)
      end
    end
  end
end

T["existing: SPEAKER_1 and SPEAKER_01 both exist, what was typed is kept"] = function()
  local lines = {
    "[00:00.00] SPEAKER_01: Hej.",
    "[00:05.00] SPEAKER_00: Hej alla. Vad sa du?",
    "SPEAKER_1: Okej.",
    "[00:10.00] SPEAKER_00: Tack.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.type_keys(",o")
  wait_mode(child, "s")
  eq(lines_of(child)[3], "SPEAKER_01: ")
  child.type_keys("1", "<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child)[3], "SPEAKER_1: Mm.")
  child.type_keys("u")
  put_cursor(child, 2, 0)
  child.type_keys(",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child)[3], "SPEAKER_01: Mm.")
end

T["existing: an empty label of an earlier reply counts as a speaker, the written line itself does not"] = function()
  local lines = {
    "[00:00.00] SPEAKER_07: Hej.",
    "[00:05.00] SPEAKER_00: Hej alla. Vad sa du?",
    "SPEAKER_1: ",
    "[00:10.00] SPEAKER_00: Tack.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.type_keys(",o")
  wait_mode(child, "s")
  child.type_keys("1", "<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child)[3], "SPEAKER_1: Mm.")
  -- Nothing but the line itself has SPEAKER_1 here: it is padded.
  local alone = { "[00:00.00] SPEAKER_07: Hej.", "[00:05.00] SPEAKER_00: Hej alla." }
  local other = open_child(make_clip(alone))
  put_cursor(other, 2, 0)
  other.type_keys(",o")
  wait_mode(other, "s")
  other.type_keys("1", "<Tab>", "Mm.")
  finish(other)
  eq(lines_of(other)[3], "SPEAKER_01: Mm.")
end

-- A name that only the cursor line has, and UNKNOWN. The keys that put in lines (`o`, `i`, `I`)
-- leave the cursor line where it is with its label (the cut keeps the front of the line), so no
-- name is taken from the reader. What they can change is the speaker of a line below, and the
-- invariant has the reader as the oracle: every other line has the
-- same speaker and the same text as before, or no label of its own and a notice names it.

local NAMED_BELOW = {
  { name = "nothing below", lines = {} },
  { name = "a plain line below", lines = { "Och mer." } },
  { name = "a line below labelled with the name", lines = { "$: Svar." } },
}

for _, name in ipairs({ "Eva", "UNKNOWN" }) do
  for _, below in ipairs(NAMED_BELOW) do
    for _, far in ipairs({ false, true }) do
      T["a name that only the cursor line has stays known: " .. name .. ", " .. below.name .. (far and ", a labelled line further down" or "")] = function()
        local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] " .. name .. ": Berätta för mig." }
        for _, line in ipairs(below.lines) do
          lines[#lines + 1] = (line:gsub("^%$", name))
        end
        lines[#lines + 1] = "[00:20.00] SPEAKER_00: Tack."
        if far then
          lines[#lines + 1] = name .. ": Precis."
        end
        local child = open_child(make_clip(lines))
        local base = child_helpers.reader_state(child)
        for _, action in ipairs({ "o", "I", "i" }) do
          local shift = action == "i" and 2 or 1
          if action == "o" then
            put_cursor(child, 2, 0)
          else
            put_cursor(child, 2, #("[00:10.00] " .. name .. ": Berätta "))
          end
          child.lua("_G.notes = {}")
          child.type_keys("," .. action)
          wait_mode(child, "s")
          child.type_keys("<Tab>")
          if action ~= "I" then
            child.type_keys("Mm.")
          end
          finish(child)
          local named = table.concat(notes(child), "\n")
          local wrong = child_helpers.others_differ(base, child_helpers.reader_state(child), function(lnum)
            return lnum > 2 and lnum + shift or lnum
          end, { [2] = true }, named)
          eq(wrong, nil, { fail_reason = action .. ": " .. tostring(wrong) })
          eq(child_helpers.reader_state(child)["2"].speaker, name, { fail_reason = action })
          child.type_keys("u")
          eq(lines_of(child), lines, { fail_reason = action .. ": one u" })
        end
      end
    end
  end
end

-- A timestamped line with an explicit empty label and text (`[00:12.34] : She said: yes, really`,
-- which parser.json_to_proof_lines writes): the label is empty and the separator after it is
-- kept as it is. No separator is doubled or lost, the lines the keys leave are read with the
-- speaker and text they should have (the one invariant over every other line), and the save
-- reports nothing new.

local EMPTY_LABEL = "[00:12.34] : She said: yes, really"

for _, with_json in ipairs({ false, true }) do
  for _, action in ipairs({ "o", "I", "i" }) do
    T[string.format(
      "an explicit empty label: %s, %s",
      action,
      with_json and "the transcript has a speaker" or "no JSON"
    )] = function()
      local lines = { "[00:00.00] SPEAKER_00: Hej.", EMPTY_LABEL, "Och mer.", "[00:20.00] SPEAKER_01: Tack." }
      local machine = nil
      if with_json then
        machine = {
          { 0, "Hej.", "SPEAKER_00" },
          { 12.34, "She said: yes, really Och mer.", "SPEAKER_02" },
          { 20, "Tack.", "SPEAKER_01" },
        }
      end
      local child = open_child(make_clip(lines, { machine = machine }))
      local base = child_helpers.reader_state(child)
      local problems = problems_of(child)
      put_cursor(child, 2, action == "o" and 0 or #"[00:12.34] : She said: ye")
      child.lua("_G.notes = {}")
      child.type_keys("," .. action)
      wait_mode(child, "s")
      child.type_keys("<Tab>")
      if action ~= "I" then
        child.type_keys("Mm.")
      end
      finish(child)
      local now = lines_of(child)
      -- The head of the line is what it was, up to the cut: one separator after the empty label.
      eq(now[2]:sub(1, #"[00:12.34] : She"), "[00:12.34] : She")
      eq(now[2]:find("^%[00:12%.34%] : [^:%s]") ~= nil, true, { fail_reason = now[2] })
      if action == "o" then
        eq(now[2], EMPTY_LABEL)
      else
        eq(now[2], "[00:12.34] : She said:")
      end
      -- Nothing is lost: the text of the lines, in order, is the text of the line and what was put in.
      local text = {}
      for lnum = 2, #now - 1 do
        text[#text + 1] = (now[lnum]:gsub("^%[[^%]]*%] ", ""):gsub("^[%w_]*: ", ""))
      end
      local joined = table.concat(text, " ")
      for _, word in ipairs({ "She", "said:", "yes,", "really", "Och", "mer." }) do
        eq(joined:find(word, 1, true) ~= nil, true, { fail_reason = action .. ": " .. word .. " is lost: " .. joined })
      end
      local shift = action == "i" and 2 or 1
      local named = table.concat(notes(child), "\n")
      local wrong = child_helpers.others_differ(base, child_helpers.reader_state(child), function(lnum)
        return lnum > 2 and lnum + shift or lnum
      end, { [2] = true }, named)
      eq(wrong, nil, { fail_reason = action .. ": " .. tostring(wrong) })
      -- The cursor line keeps the speaker the reader gave it, and its first words.
      local after = child_helpers.reader_state(child)
      eq(after["2"].speaker, base["2"].speaker)
      eq(after["2"].text:sub(1, #"She said:"), "She said:")
      -- The save has nothing new to say.
      eq(#problems_of(child) <= #problems, true, { fail_reason = action .. ": " .. vim.inspect(problems_of(child)) })
      child.type_keys("u")
      eq(lines_of(child), lines, { fail_reason = action .. ": one u" })
    end
  end
end

-- A line that begins with a comment (hljod#46) is text like any other: it keeps its speaker when a
-- line is put in above it, and a comment in the text that moves is no label.

for _, comment in ipairs({ "[2 personer skrattar] Och sen.", "[syftar på: rektorn] Och sen." }) do
  for _, action in ipairs({ "o", "I", "i" }) do
    T[string.format("a comment first on the line below keeps its speaker: %s, %s", action, comment)] = function()
      local lines = { "[00:00.00] SPEAKER_00: Hej alla. [tyst: ja] Ja.", comment, "[00:05.00] SPEAKER_01: Tack." }
      local child = open_child(make_clip(lines))
      eq(speakers(child)["2"], "SPEAKER_00")
      put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej alla. ")
      child.type_keys("," .. action)
      wait_mode(child, "s")
      child.type_keys("<Tab>")
      if action ~= "I" then
        child.type_keys("Mm.")
      end
      finish(child)
      local want = {
        o = { lines[1], "SPEAKER_01: Mm.", "SPEAKER_00: " .. comment, lines[3] },
        I = { "[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: [tyst: ja] Ja.", "SPEAKER_00: " .. comment, lines[3] },
        i = {
          "[00:00.00] SPEAKER_00: Hej alla.",
          "SPEAKER_01: Mm.",
          "SPEAKER_00: [tyst: ja] Ja.",
          comment,
          lines[3],
        },
      }
      eq(lines_of(child), want[action])
      eq(speakers(child)[action == "i" and "4" or "3"], "SPEAKER_00")
      eq(contains(table.concat(revised_srt(child), "\n"), comment), true)
      eq(notes(child), {})
      child.type_keys("u")
      eq(lines_of(child), lines)
    end
  end
end

-- The class: the cursor line is in an unreadable stretch, a line whose timestamp does not parse and
-- what follows it up to the next timestamp. The reader gives all of it the speaker of the line
-- above, which is not the speaker it has once the timestamp is mended (here SPEAKER_01), so a label
-- chosen from that reading or written on it is a guess from the wrong reading. All four keys refuse
-- on every line of the stretch, with a notice that names the broken line, and write nothing.

local STRETCH = {
  { name = "the broken line", at = 2, col = #"[00:05,00] SPEAKER_01: Sec ", broken = 2 },
  { name = "a plain continuation", at = 3, col = #"Cont ", broken = 2 },
  { name = "a labelled continuation", at = 4, col = #"SPEAKER_00: Cont ", broken = 2 },
  { name = "an empty label", at = 5, col = #"SPEAKER_00:", broken = 2 },
  { name = "the last line before the next timestamp", at = 6, col = #"last ", broken = 2 },
}

for _, place in ipairs(STRETCH) do
  for _, key in ipairs({ "o", "i", "I", "p" }) do
    T[string.format("class: %s of an unreadable stretch, `%s` refuses", place.name, key)] = function()
      local lines = {
        "[00:00.00] SPEAKER_00: First",
        "[00:05,00] SPEAKER_01: Sec ond",
        "Cont inuation",
        "SPEAKER_00: Cont inuation",
        "SPEAKER_00:",
        "last bit here",
        "[00:09.00] SPEAKER_00: Third",
      }
      local child = open_child(make_clip(lines))
      put_cursor(child, place.at, place.col)
      child.type_keys("," .. key)
      eq(lines_of(child), lines, { fail_reason = "the buffer changed" })
      local got = notes(child)
      eq(#got, 1, { fail_reason = vim.inspect(got) })
      eq(contains(got[1], "does not parse"), true, { fail_reason = got[1] })
      if place.at ~= place.broken then
        eq(contains(got[1], "line " .. place.broken), true, { fail_reason = got[1] })
      end
      eq(child.fn.mode(), "n")
    end
  end
end

return T

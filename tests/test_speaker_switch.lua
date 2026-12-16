-- The speaker switch (`p`): the speaker of the cursor line becomes the next one the reader knows,
-- the label only. It is a plain edit in normal mode, so it is typed into a child Neovim with the
-- real mapping, and the invariant is checked as for the other speaker keys: the cursor line has the
-- new speaker in every reader (the segment table, the revised srt), every other line keeps the
-- speaker it had (a line below that followed the cursor line gets its own label) or a notice names
-- it, and one `u` restores the buffer.

local eq = MiniTest.expect.equality

local child_helpers = dofile("tests/child.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local lines_of, wait_mode = child_helpers.lines_of, child_helpers.wait_mode
local cursor_of, put_cursor = child_helpers.cursor_of, child_helpers.put_cursor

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

--- The speaker of each line that belongs to a segment, as the reader has it: { [lnum] = speaker }.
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

local function srt_line_with(srt, text)
  for _, line in ipairs(srt) do
    if contains(line, text) then
      return line
    end
  end
  return ""
end

-- The matrix: {cursor line kinds} x {what is below}.

local HEAD = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack." }

local KINDS = {
  {
    name = "a timestamped line with a label",
    lines = { "[00:10.00] SPEAKER_00: Berätta mer." },
    cursor = 3,
    text = "Berätta mer.",
    to = "SPEAKER_01",
    written = "[00:10.00] SPEAKER_01: Berätta mer.",
  },
  {
    name = "a timestamped line without a label, the speaker in the transcript",
    lines = { "[00:10.00] Berätta mer." },
    machine = "SPEAKER_00",
    cursor = 3,
    text = "Berätta mer.",
    to = "SPEAKER_01",
    written = "[00:10.00] SPEAKER_01: Berätta mer.",
  },
  {
    name = "a timestamped line without a label, the speaker a guess",
    lines = { "[00:10.00] Berätta mer." },
    guess = true,
    cursor = 3,
    text = "Berätta mer.",
    -- The guess is the speaker before it (SPEAKER_01), so the other one is SPEAKER_00.
    to = "SPEAKER_00",
    written = "[00:10.00] SPEAKER_00: Berätta mer.",
  },
  {
    name = "an untimed line with a label",
    lines = { "[00:10.00] SPEAKER_00: Först.", "SPEAKER_01: Svar." },
    cursor = 4,
    text = "Svar.",
    to = "SPEAKER_00",
    written = "SPEAKER_00: Svar.",
  },
  {
    name = "an untimed line without a label",
    lines = { "[00:10.00] SPEAKER_00: Först.", "Och mer." },
    cursor = 4,
    text = "Och mer.",
    to = "SPEAKER_01",
    written = "SPEAKER_01: Och mer.",
  },
}

local BELOW = {
  { name = "nothing below", lines = {} },
  { name = "an unlabelled line below", lines = { "Och sen fortsatte jag." }, plain = 1 },
  { name = "a labelled line below", lines = { "SPEAKER_01: Och sen svarade du." } },
  { name = "a blank line and an unlabelled one", lines = { "", "Och sen fortsatte jag." }, plain = 2 },
}

for _, kind in ipairs(KINDS) do
  for _, below in ipairs(BELOW) do
    T[string.format("matrix: %s, %s", kind.name, below.name)] = function()
      local lines = vim.list_slice(HEAD)
      vim.list_extend(lines, kind.lines)
      vim.list_extend(lines, below.lines)
      lines[#lines + 1] = "[00:15.00] SPEAKER_01: Nej."
      local machine = nil
      if kind.machine then
        machine = { { 0, "Hej." }, { 5, "Tack.", "SPEAKER_01" }, { 10, "Berätta mer.", kind.machine } }
        machine[#machine + 1] = { 15, "Nej.", "SPEAKER_01" }
      end
      local child = open_child(make_clip(lines, { machine = machine }))
      local before = speakers(child)
      -- The cursor stays where it is in the line, whatever the column.
      for _, col in ipairs({ 0, 3 }) do
        local function say(what)
          return { fail_reason = string.format("%s, %s, column %d: %s", kind.name, below.name, col, what) }
        end
        put_cursor(child, kind.cursor, col)
        child.type_keys(",p")
        local after_lines = lines_of(child)
        local after = speakers(child)
        eq(child.fn.mode(), "n", say("mode"))
        eq(#after_lines, #lines, say("the number of lines"))
        eq(after_lines[kind.cursor]:sub(-#kind.text), kind.text, say("the text is kept"))
        eq(after[tostring(kind.cursor)], kind.to, say("the speaker of the cursor line"))
        local named = table.concat(notes(child), "\n")
        for lnum = 1, #lines do
          if lnum ~= kind.cursor and before[tostring(lnum)] ~= nil then
            local follows = kind.guess and below.plain and lnum == kind.cursor + below.plain
            if follows then
              -- The speaker of the line below is only a guess: nothing is written, and the notice
              -- names the line.
              eq(after[tostring(lnum)], kind.to, say("line " .. lnum .. " follows the cursor line"))
              eq(contains(named, "line " .. lnum .. " has no speaker label"), true, say(named))
            else
              eq(after[tostring(lnum)], before[tostring(lnum)], say("the speaker of line " .. lnum))
            end
          end
        end
        if not (kind.guess and below.plain) then
          eq(named, "", say(named))
        end
        -- What is written is the label and nothing else on the cursor line, and the line below
        -- that followed the cursor line has its own label in front.
        eq(after_lines[kind.cursor], kind.written, say("the cursor line"))
        local srt = revised_srt(child)
        eq(
          srt_line_with(srt, kind.text):find("^%[" .. kind.to .. "%]: ") ~= nil,
          true,
          say("the srt: " .. srt_line_with(srt, kind.text))
        )
        -- One u restores the buffer, the label of the line below included.
        child.type_keys("u")
        eq(lines_of(child), lines, say("one u"))
        child.lua("_G.notes = {}")
      end
    end
  end
end

-- Which speaker comes next.

T["with two speakers it is the other one, and it goes back and forth"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 1, 0)
  child.type_keys(",p")
  eq(lines_of(child)[1], "[00:00.00] SPEAKER_01: Hej.")
  child.type_keys(",p")
  eq(lines_of(child)[1], "[00:00.00] SPEAKER_00: Hej.")
  eq(notes(child), {})
end

T["with more speakers each press takes the next one, in the same order wherever they first speak"] = function()
  local lines = {
    "[00:00.00] SPEAKER_02: Hej.",
    "[00:05.00] SPEAKER_00: Tack.",
    "[00:10.00] SPEAKER_01: Bra.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 3, 0)
  local seen = {}
  for _ = 1, 4 do
    child.type_keys(",p")
    seen[#seen + 1] = lines_of(child)[3]:match("SPEAKER_%d+")
  end
  -- 00, 01, 02 by number, round again, whichever line speaks first. SPEAKER_01 only spoke on this
  -- line, so it is gone from the buffer while the line has another speaker, and still comes back.
  eq(seen, { "SPEAKER_02", "SPEAKER_00", "SPEAKER_01", "SPEAKER_02" })
  -- One u undoes one press.
  child.type_keys("u")
  eq(lines_of(child)[3], "[00:10.00] SPEAKER_01: Bra.")
end

T["with one speaker known the next free SPEAKER_nn is taken"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Tack." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: Tack.")
end

T["a speaker of the clip's files is known: a name from corrections.json, and one only in the transcript"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "Och så vidare." }
  local child = open_child(make_clip(lines, { corrections = { speakers = { Eva = "Eva" } } }))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "Eva: Och så vidare.")
  eq(speakers(child)["2"], "Eva")
  eq(notes(child), {})
  child.type_keys("u")
  child = open_child(make_clip(lines, { machine = { { 0, "Hej." }, { 5, "Ja.", "Bo" } } }))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "Bo: Och så vidare.")
  eq(speakers(child)["2"], "Bo")
end

T["UNKNOWN in the transcript is never taken"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Tack." }
  local child = open_child(make_clip(lines, { machine = { { 0, "Hej." }, { 5, "Tack.", "UNKNOWN" } } }))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: Tack.")
end

-- Where there is no speaker to change, nothing is changed and a notice says why.

local REFUSED = {
  {
    name = "a blank line",
    lines = { "[00:00.00] SPEAKER_00: Hej.", "", "[00:05.00] SPEAKER_01: Tack." },
    at = 2,
    said = "no transcript text",
  },
  {
    name = "a line before the first timestamp",
    lines = { "Rubrik", "[00:00.00] SPEAKER_00: Hej." },
    at = 1,
    said = "no transcript text",
  },
  {
    name = "an empty label",
    lines = { "[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: ", "[00:05.00] SPEAKER_01: Tack." },
    at = 2,
    said = "empty label",
  },
  {
    name = "a timestamp that does not parse",
    lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:0x.00] SPEAKER_01: Tack." },
    at = 2,
    said = "does not parse",
  },
}

for _, case in ipairs(REFUSED) do
  T["refused: " .. case.name] = function()
    local child = open_child(make_clip(case.lines))
    put_cursor(child, case.at, 0)
    child.type_keys(",p")
    eq(lines_of(child), case.lines)
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], case.said), true, { fail_reason = got[1] })
    eq(child.fn.mode(), "n")
  end
end

-- How it is used.

T["a count is ignored, and the key works in a macro"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack.", "[00:10.00] SPEAKER_00: Bra." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 1, 0)
  child.type_keys("3,p")
  eq(lines_of(child)[1], "[00:00.00] SPEAKER_01: Hej.")
  eq(lines_of(child)[2], lines[2])
  -- A macro: switch this line and move to the next, run twice.
  child.type_keys("u")
  child.lua([[vim.fn.setreg("q", vim.keycode(",pj"))]])
  put_cursor(child, 1, 0)
  child.type_keys("2@q")
  eq(lines_of(child), {
    "[00:00.00] SPEAKER_01: Hej.",
    "[00:05.00] SPEAKER_00: Tack.",
    lines[3],
  })
  eq(child.fn.mode(), "n")
  eq(notes(child), {})
  -- One u undoes one switch.
  child.type_keys("u")
  eq(lines_of(child)[2], lines[2])
end

T["the command does the same as the key, and a buffer that is not modifiable gets a notice"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_01: Tack." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 1, 0)
  child.type_keys(":HljodSpeakerSwitch<CR>")
  eq(lines_of(child)[1], "[00:00.00] SPEAKER_01: Hej.")
  child.type_keys("u")
  child.lua("vim.bo.modifiable = false")
  child.type_keys(",p")
  eq(lines_of(child), lines)
  eq(contains(notes(child)[1], "not modifiable"), true)
end

T["the cursor stays where it was, and the label can be replaced when the cursor is inside it"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej och tack.", "[00:05.00] SPEAKER_01: Tack." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej ")
  child.type_keys(",p")
  eq(cursor_of(child), { 1, #"[00:00.00] SPEAKER_01: Hej " })
  put_cursor(child, 1, #"[00:00.00] SPEAKER_")
  child.type_keys(",p")
  eq(lines_of(child)[1], "[00:00.00] SPEAKER_00: Hej och tack.")
  wait_mode(child, "n")
end

return T

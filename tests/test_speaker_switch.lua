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
local reader_state, others_differ = child_helpers.reader_state, child_helpers.others_differ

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

-- The invariant over what a switch may take away from other lines. A line keeps the speaker it had
-- before the first press, or a notice names it, or (a name that only the switched line has) the
-- press is refused with a notice that names the lines and changes nothing. A speaker that was only
-- a guess is never written on a line, however many presses there have been; a label that is
-- written is the line's own speaker from before the run, and one `u` restores each press.
--
-- {SPEAKER_nn only, a name on one timestamped line, a name on several, the name also in the JSON,
-- the name in `speakers` of corrections.json} x {JSON, no JSON} x {nothing below, a plain line, a
-- line labelled with the same speaker, a blank line and a plain one, the next segment without a
-- label} x {four presses in a row: one, two, three and a full cycle, checked after each}.

--- Every problem the save reports, as "rule@line", and what the older warning reports too.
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

local SETS = {
  { name = "SPEAKER_nn only", cursor = "SPEAKER_02" },
  { name = "a name on one timestamped line", cursor = "Eva" },
  { name = "a name on several timestamped lines", cursor = "Eva", more = true },
  { name = "the name also in the JSON", cursor = "Eva", json_name = true },
  { name = "the name in corrections.json", cursor = "Eva", corrections = true },
  -- UNKNOWN is the transcript's name for a voice it could not place, and is never taken by a switch.
  { name = "UNKNOWN only on the cursor line", cursor = "UNKNOWN" },
  { name = "UNKNOWN also on another timestamped line", cursor = "UNKNOWN", more = true },
  { name = "UNKNOWN also in the JSON", cursor = "UNKNOWN", json_name = true },
}

local BELOW_SETS = {
  { name = "nothing below", lines = {} },
  { name = "a plain line below", lines = { "Och mer." } },
  { name = "a line labelled with the same speaker below", lines = { "$: Svar." } },
  { name = "a blank line and a plain one", lines = { "", "Och mer." } },
  { name = "the next segment without a label", lines = { "[00:15.00] Och sen." } },
  -- The explicit empty label (`[00:15.00] : text`, which json_to_proof_lines writes) on the other lines.
  { name = "a timestamped line with an empty label below", lines = { "[00:15.00] : Och sen." } },
  { name = "an empty label and a plain line below", lines = { "[00:15.00] : Och sen.", "Och mer." } },
  { name = "an empty untimed label and a plain line below", lines = { "SPEAKER_01:", "Och mer." } },
  { name = "an empty untimed label of the same speaker and a plain line", lines = { "$:", "Och mer." } },
  { name = "a broken timestamp below", lines = { "[00:05,00] Ja." }, broken = true },
  { name = "a broken timestamp with a label below", lines = { "[00:0x.00] SPEAKER_01: Ja." }, broken = true },
  { name = "a broken timestamp and a plain line", lines = { "[00:05,00] Ja.", "Och mer." }, broken = true },
}

for _, set in ipairs(SETS) do
  for _, with_json in ipairs({ true, false }) do
    for _, below in ipairs(BELOW_SETS) do
      for _, labelled in ipairs({ true, false }) do
        for _, far in ipairs({ false, true }) do
          -- The name is in the JSON by definition, so there is no such case without one.
          if with_json or not set.json_name then
            T[string.format(
              "invariant: %s, %s, %s, %s%s",
              set.name,
              with_json and "JSON" or "no JSON",
              below.name,
              labelled and "the cursor line labelled" or "the cursor line without a label",
              far and ", a labelled line in another segment further down" or ""
            )] = function()
              local lines = vim.list_slice(HEAD)
              lines[#lines + 1] = labelled and ("[00:10.00] " .. set.cursor .. ": Berätta.") or "[00:10.00] Berätta."
              for _, line in ipairs(below.lines) do
                lines[#lines + 1] = (line:gsub("^%$", set.cursor))
              end
              if set.more then
                lines[#lines + 1] = "[00:25.00] " .. set.cursor .. ": Mm."
              end
              lines[#lines + 1] = "[00:30.00] SPEAKER_01: Nej."
              if far then
                -- A line with the name as its label in another segment, further down.
                lines[#lines + 1] = set.cursor .. ": Precis."
              end
              local opts = {}
              if with_json then
                opts.machine = {
                  { 0, "Hej.", "SPEAKER_00" },
                  { 5, "Tack.", "SPEAKER_01" },
                  { 10, "Berätta.", set.json_name and set.cursor or "SPEAKER_02" },
                  { 30, "Nej.", "SPEAKER_01" },
                }
              end
              if set.corrections then
                opts.corrections = { speakers = { Eva = "Eva" } }
              end
              local child = open_child(make_clip(lines, opts))
              local base_state = reader_state(child)
              local problems = problems_of(child)
              local cursor = 3
              local function say(press, what)
                return {
                  fail_reason = string.format("%s, %s, %s, press %d: %s", set.name, with_json, below.name, press, what),
                }
              end
              local steps = { lines }
              for press = 1, 4 do
                put_cursor(child, cursor, 0)
                child.lua("_G.notes = {}")
                child.type_keys(",p")
                local now = lines_of(child)
                local named = table.concat(notes(child), "\n")
                local previous = steps[#steps]
                eq(child.fn.mode(), "n", say(press, "mode"))
                eq(#now, #lines, say(press, "the number of lines"))
                -- Every problem the save reported before is still reported, on the same line,
                -- except those of the cursor line (and a problem of the file as a whole, as for a
                -- name in `speakers` that no line has, which the cursor line may now have).
                local present = {}
                for _, entry in ipairs(problems_of(child)) do
                  present[entry] = true
                end
                for _, entry in ipairs(problems) do
                  local at = tonumber(entry:match("@(%d+)$"))
                  if at and at ~= cursor then
                    eq(present[entry], true, say(press, entry .. " is gone"))
                  end
                end
                if now == previous or vim.deep_equal(now, previous) then
                  -- Refused: nothing changed, and the notice says why and names the lines.
                  eq(
                    contains(named, "nothing is changed: line "),
                    true,
                    say(press, "refused without a notice: " .. named)
                  )
                else
                  steps[#steps + 1] = now
                  -- The reader is the oracle, for every line but the cursor line and the lines the
                  -- switch must not write on (a broken timestamp and what belongs to it, which
                  -- the unchanged text and the problems above check): the same speaker and the same
                  -- text as before the run, or no label of its own and a notice names it.
                  local skip = { [cursor] = true }
                  if below.broken then
                    for lnum = cursor + 1, cursor + #below.lines do
                      skip[lnum] = true
                      eq(now[lnum], lines[lnum], say(press, "line " .. lnum .. " was changed: " .. now[lnum]))
                    end
                  end
                  local wrong = others_differ(base_state, reader_state(child), function(lnum)
                    return lnum
                  end, skip, named)
                  eq(wrong, nil, say(press, tostring(wrong)))
                  eq(now[cursor]:sub(-#"Berätta."), "Berätta.", say(press, "the text of the cursor line"))
                end
              end
              -- One u per press that changed something.
              for index = #steps - 1, 1, -1 do
                child.type_keys("u")
                eq(lines_of(child), steps[index], { fail_reason = "undo to step " .. index })
              end
            end
          end
        end
      end
    end
  end
end

-- The cases the review found, typed as they were.

T["a name that only the switched line has: refused, nothing changes, the lines are named"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] Eva: Ja.", "[00:20.00] SPEAKER_00: Tack.", "Eva: Precis." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child), lines)
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 4"), true, { fail_reason = got[1] })
  eq(contains(got[1], "Eva"), true, { fail_reason = got[1] })
  child.type_keys(":silent write<CR>")
  eq(#notes(child) <= 1, true, { fail_reason = vim.inspect(notes(child)) })
  -- A JSON that has the name makes it known: the switch is made and line 4 is still Eva's.
  child = open_child(make_clip(lines, { machine = { { 0, "Hej." }, { 10, "Ja.", "Eva" }, { 20, "Tack. Precis." } } }))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:10.00] SPEAKER_00: Ja.")
  eq(speakers(child)["4"], "Eva")
  eq(notes(child), {})
end

T["a speaker that was a guess before the run is never written, however many presses"] = function()
  local lines = {
    "[00:00.00] SPEAKER_02: Hej.",
    "[00:05.00] SPEAKER_00: Tack.",
    "[00:10.00] Ja.",
    "och mer.",
    "[00:20.00] SPEAKER_01: Nej.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 3, 0)
  local seen = {}
  for press = 1, 4 do
    child.lua("_G.notes = {}")
    child.type_keys(",p")
    seen[#seen + 1] = lines_of(child)[3]:match("SPEAKER_%d+")
    eq(lines_of(child)[4], "och mer.", { fail_reason = "press " .. press })
    local got = table.concat(notes(child), "\n")
    -- The line follows the new speaker, which is a change from the guess (SPEAKER_00, the one
    -- before the cursor line): the notice says so every time, except when the guess comes true.
    eq(
      contains(got, "line 4 has no speaker label"),
      seen[press] ~= "SPEAKER_00",
      { fail_reason = "press " .. press .. ": " .. got }
    )
  end
  eq(seen, { "SPEAKER_01", "SPEAKER_02", "SPEAKER_00", "SPEAKER_01" })
end

T["a speaker only the cursor line has comes back after a write and after an autosave between presses"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_02: Ja.", "[00:10.00] SPEAKER_01: Tack." }
  for _, how in ipairs({ "a write", "an autosave on TextChanged" }) do
    local child = open_child(make_clip(lines))
    if how ~= "a write" then
      child.lua('vim.api.nvim_create_autocmd("TextChanged", { callback = function() vim.cmd("silent write") end })')
    end
    put_cursor(child, 3, 0)
    local seen = {}
    for _ = 1, 4 do
      child.type_keys(",p")
      if how == "a write" then
        child.type_keys(":silent write<CR>")
      end
      seen[#seen + 1] = lines_of(child)[3]:match("SPEAKER_%d+")
    end
    eq(seen, { "SPEAKER_02", "SPEAKER_00", "SPEAKER_01", "SPEAKER_02" }, { fail_reason = how })
  end
end

T["an edit between presses ends the run, and so does an undo"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_02: Ja.", "[00:10.00] SPEAKER_01: Tack." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 3, 0)
  child.type_keys(",p")
  eq(lines_of(child)[3]:match("SPEAKER_%d+"), "SPEAKER_02")
  -- An edit elsewhere: SPEAKER_01 is gone from the buffer, and not remembered.
  child.type_keys("1GA x<Esc>3G")
  child.type_keys(",p")
  eq(lines_of(child)[3]:match("SPEAKER_%d+"), "SPEAKER_00")
  child.type_keys(",p")
  eq(lines_of(child)[3]:match("SPEAKER_%d+"), "SPEAKER_02")
end

T["UNKNOWN is never taken"] = function()
  local lines = { "[00:00.00] UNKNOWN: Hej.", "[00:10.00] SPEAKER_00: Ja." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:10.00] SPEAKER_01: Ja.")
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:10.00] SPEAKER_00: Ja.")
end

-- An undo or a redo inside a run does not end it: a guess stays a guess, wherever in a run of three
-- presses the undo and the redo land.

T["undo and redo at each place in a run of three: a guess is never written"] = function()
  local lines = {
    "[00:00.00] SPEAKER_02: Hej.",
    "[00:05.00] SPEAKER_00: Tack.",
    "[00:10.00] Ja.",
    "och mer.",
    "[00:20.00] SPEAKER_01: Nej.",
  }
  -- The speaker of line 3 after press 1, 2, 3 and 4 from the lines before the first one.
  local chain = { "SPEAKER_01", "SPEAKER_02", "SPEAKER_00", "SPEAKER_01" }
  for undone = 0, 3 do
    for redone = 0, undone do
      local child = open_child(make_clip(lines))
      put_cursor(child, 3, 0)
      for _ = 1, 3 do
        child.type_keys(",p")
      end
      for _ = 1, undone do
        child.type_keys("u")
      end
      for _ = 1, redone do
        child.type_keys("<C-r>")
      end
      local state = 3 - undone + redone
      local where = string.format("%d undone, %d redone", undone, redone)
      eq(lines_of(child)[4], "och mer.", { fail_reason = where .. " before the press" })
      put_cursor(child, 3, 0)
      child.lua("_G.notes = {}")
      child.type_keys(",p")
      local now = lines_of(child)
      eq(now[4], "och mer.", { fail_reason = where .. ": line 4 was written: " .. now[4] })
      eq(now[3]:match("SPEAKER_%d+"), chain[state + 1], { fail_reason = where })
      local got = table.concat(notes(child), "\n")
      eq(
        contains(got, "line 4 has no speaker label"),
        chain[state + 1] ~= "SPEAKER_00",
        { fail_reason = where .. ": " .. got }
      )
    end
  end
end

-- UNKNOWN is the transcript's name for a voice it could not place: the plain line below it is the
-- same unplaced voice, so it follows the new speaker, with a notice naming it, and the switch is
-- not refused. When UNKNOWN has another timestamped line the plain line gets its own label.

T["the last UNKNOWN turn followed by a plain line: the line follows, with a notice"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] UNKNOWN: Ja.", "och mer." }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.lua("_G.notes = {}")
  child.type_keys(",p")
  eq(lines_of(child), { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] SPEAKER_00: Ja.", "och mer." })
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 3 has no speaker label"), true, { fail_reason = got[1] })
  child.type_keys("u")
  eq(lines_of(child), lines)
end

T["an UNKNOWN turn followed by a plain line, with UNKNOWN on another line: the label is written"] = function()
  local lines = {
    "[00:00.00] SPEAKER_00: Hej.",
    "[00:10.00] UNKNOWN: Ja.",
    "och mer.",
    "[00:20.00] UNKNOWN: Nej.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.lua("_G.notes = {}")
  child.type_keys(",p")
  eq(lines_of(child)[2], "[00:10.00] SPEAKER_00: Ja.")
  eq(lines_of(child)[3], "UNKNOWN: och mer.")
  eq(notes(child), {})
end

-- The form of the cursor line. A line's prefix has forms that the sets above do not have: the
-- label and the separators are asked of the parser and kept as the line has them, whatever its
-- spaces, and an empty label (`[00:12.34] : She said: yes`, which json_to_proof_lines writes) is a
-- label. {timestamp and label, timestamp without a label, timestamp and empty label, untimed label,
-- plain continuation} x {one space, several, a no-break space} x {text with and without a colon}
-- x {a BOM on the first line, the cursor line first, or not} x {JSON, no JSON}, four presses
-- each (a full cycle). The oracle is the one above for every other line, and the text the reader
-- gives the cursor line is the same before and after each press, with the bytes of its head kept,
-- and one `u` per press restores the bytes.

local BOM = "\239\187\191"
local SEPARATORS = { one = " ", several = "   ", ["a no-break space"] = "\194\160" }
local TEXTS = { ["without a colon"] = "Berätta mig.", ["with a colon"] = "Berätta: hur gick det" }

local FORMS = {
  {
    name = "timestamp and label",
    timestamped = true,
    build = function(sep, text)
      return "[00:10.00]" .. sep .. "SPEAKER_02:" .. sep .. text, "[00:10.00]" .. sep
    end,
  },
  {
    name = "timestamp without a label",
    timestamped = true,
    build = function(sep, text)
      return "[00:10.00]" .. sep .. text, "[00:10.00]" .. sep
    end,
  },
  {
    name = "timestamp and empty label",
    timestamped = true,
    build = function(sep, text)
      return "[00:10.00]" .. sep .. ":" .. sep .. text, "[00:10.00]" .. sep
    end,
  },
  {
    name = "untimed label",
    build = function(sep, text)
      return "SPEAKER_02:" .. sep .. text, ""
    end,
  },
  {
    name = "plain continuation",
    only_one_space = true,
    build = function(_, text)
      return text, ""
    end,
  },
}

for _, form in ipairs(FORMS) do
  for sep_name, sep in pairs(SEPARATORS) do
    for text_name, text in pairs(TEXTS) do
      for _, bom in ipairs(form.timestamped and { false, true } or { false }) do
        for _, with_json in ipairs({ false, true }) do
          if not (form.only_one_space and sep_name ~= "one") then
            T[string.format(
              "form: %s, %s space, text %s%s, %s",
              form.name,
              sep_name,
              text_name,
              bom and ", a BOM on the first line" or "",
              with_json and "JSON" or "no JSON"
            )] = function()
              local cursor_line, head = form.build(sep, text)
              local lines
              local cursor
              if bom then
                lines = { cursor_line, "Och mer.", "[00:30.00] SPEAKER_01: Nej." }
                cursor = 1
              else
                lines = vim.list_slice(HEAD)
                if not form.timestamped then
                  -- An untimed line belongs to the segment above it.
                  lines[#lines + 1] = "[00:10.00] SPEAKER_02: Först."
                end
                lines[#lines + 1] = cursor_line
                cursor = #lines
                vim.list_extend(lines, { "Och mer.", "[00:30.00] SPEAKER_01: Nej." })
              end
              local opts = {}
              if with_json then
                opts.machine = {
                  { 0, "Hej.", "SPEAKER_00" },
                  { 5, "Tack.", "SPEAKER_01" },
                  { 10, "Berätta mig. Och mer.", "SPEAKER_02" },
                  { 30, "Nej.", "SPEAKER_01" },
                }
              end
              local child = open_child(make_clip(lines, opts))
              if bom then
                child.api.nvim_buf_set_lines(0, 0, 1, false, { BOM .. cursor_line })
                lines[1] = BOM .. cursor_line
                head = BOM .. head
              end
              local base_state = reader_state(child)
              local function say(press, what)
                return { fail_reason = string.format("%s, press %d: %s", vim.inspect(cursor_line), press, what) }
              end
              local steps = { lines }
              for press = 1, 4 do
                put_cursor(child, cursor, 0)
                child.lua("_G.notes = {}")
                child.type_keys(",p")
                local now = lines_of(child)
                local named = table.concat(notes(child), "\n")
                local refused = vim.deep_equal(now, steps[#steps])
                if refused then
                  -- A refusal changes nothing and says why: a text with a colon on a line without a
                  -- label reads as a label of that line (a name that only the line has), and the
                  -- plain line below depends on it.
                  eq(contains(named, "nothing is changed"), true, say(press, "no change and no notice: " .. named))
                else
                  steps[#steps + 1] = now
                end
                if not refused then
                  eq(#now, #lines, say(press, "the number of lines"))
                  local after_state = reader_state(child)
                  -- The text the reader gives the cursor line is what it was, and its head and its
                  -- text are the same bytes: only the label changed.
                  eq(
                    after_state[tostring(cursor)].text,
                    base_state[tostring(cursor)].text,
                    say(press, "the text of the cursor line: " .. now[cursor])
                  )
                  eq(now[cursor]:sub(-#text), text, say(press, "the end of the line: " .. now[cursor]))
                  if form.timestamped then
                    eq(now[cursor]:sub(1, #head), head, say(press, "the head of the line: " .. now[cursor]))
                  end
                  -- No separator is written twice: the label is followed by the separator the line
                  -- had, or by one ": " when it had no label.
                  local label_and_rest = now[cursor]:sub(#head + 1)
                  eq(label_and_rest:find("^SPEAKER_%d+:") ~= nil, true, say(press, "the label: " .. now[cursor]))
                  local expected_separator = (
                    form.name == "timestamp without a label" or form.name == "plain continuation"
                  )
                      and " "
                    or sep
                  eq(
                    (label_and_rest:gsub("^SPEAKER_%d+:", "")),
                    expected_separator .. text,
                    say(press, "the separator: " .. now[cursor])
                  )
                  local wrong = others_differ(base_state, after_state, function(lnum)
                    return lnum
                  end, { [cursor] = true }, named)
                  eq(wrong, nil, say(press, tostring(wrong)))
                end
              end
              for index = #steps - 1, 1, -1 do
                child.type_keys("u")
                eq(lines_of(child), steps[index], { fail_reason = "undo to step " .. index })
              end
            end
          end
        end
      end
    end
  end
end

-- A line with a label of its own is never taken for a plain line: a labelled UNKNOWN line, in
-- another segment or directly below, makes the switch refuse, as for any other name, with advice
-- that fits UNKNOWN. And a broken timestamp does not hide a name that would be lost.

for _, shape in ipairs({
  {
    name = "in another segment",
    lines = {
      "[00:00.00] SPEAKER_00: Hej.",
      "[00:10.00] UNKNOWN: Ja.",
      "[00:20.00] SPEAKER_01: Tack.",
      "UNKNOWN: Precis.",
    },
    lnum = 4,
  },
  {
    name = "directly below",
    lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] UNKNOWN: Ja.", "UNKNOWN: och mer." },
    lnum = 3,
  },
}) do
  T["a labelled UNKNOWN line " .. shape.name .. ": refused, with advice that fits UNKNOWN"] = function()
    local child = open_child(make_clip(shape.lines))
    put_cursor(child, 2, 0)
    child.lua("_G.notes = {}")
    child.type_keys(",p")
    eq(lines_of(child), shape.lines)
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], "nothing is changed: line " .. shape.lnum), true, { fail_reason = got[1] })
    eq(contains(got[1], "no speaker label"), false, { fail_reason = got[1] })
    eq(contains(got[1], "speakers"), false, { fail_reason = got[1] })
    eq(contains(got[1], "give the line a speaker first"), true, { fail_reason = got[1] })
  end
end

T["a broken timestamp does not hide a name that would be lost"] = function()
  local lines = {
    "[00:00.00] SPEAKER_00: Hej.",
    "[00:10.00] Eva: Ja.",
    "[00:20.00] SPEAKER_01: Tack.",
    "[00:2x.00] SPEAKER_00: Nja.",
    "Eva: Precis.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 2, 0)
  child.lua("_G.notes = {}")
  child.type_keys(",p")
  eq(lines_of(child), lines)
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 5"), true, { fail_reason = got[1] })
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

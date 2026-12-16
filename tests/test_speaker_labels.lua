-- A reply written with `o`, `i` or `I` goes to the speaker of its label, in every reader: the segment
-- table (and so the winbar and the coverage), the revised srt and the save check, which is what
-- hljod's conversion reads. The label can come from four places, and the reader has to know it
-- from the same place hljod does: a timestamped line of the buffer, the machine transcript, the
-- names of corrections.json, or be a SPEAKER_nn that nobody has. A label the reader does not
-- know is text of the speaker above (the notice for it is in test_speaker_notice.lua).

local eq = MiniTest.expect.equality
local child_helpers = dofile("tests/child.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local lines_of, wait_mode = child_helpers.lines_of, child_helpers.wait_mode
local put_cursor, finish = child_helpers.put_cursor, child_helpers.finish

local FIRST = "Hej och välkommen. Jag heter Anna."
local JAG = ("[00:00.00] SPEAKER_00: Hej och välkommen. "):len()

-- Each source: the file's lines, the machine transcript, the corrections, the problems --proof has
-- with the finished file besides the reply, the label that is suggested (the other speaker) and the one typed over it.
local SOURCES = {
  {
    name = "a timestamped line of the buffer",
    lines = { "[00:00.00] SPEAKER_00: " .. FIRST, "[00:05.00] Eva: Tack så mycket." },
    machine = { { 0, FIRST }, { 5, "Tack så mycket." } },
    -- Eva on the timestamped line is no label of the transcript: --proof refuses that line, with
    -- or without the reply.
    problems = { "unknown_label@3" },
    suggested = "Eva",
    typed = "Eva",
  },
  {
    name = "the machine transcript only",
    lines = { "[00:00.00] SPEAKER_00: " .. FIRST, "[00:05.00] Tack så mycket." },
    machine = { { 0, FIRST }, { 5, "Tack så mycket.", "Eva" } },
    suggested = "Eva",
    typed = "Eva",
  },
  {
    name = "corrections.json only",
    lines = { "[00:00.00] SPEAKER_00: " .. FIRST, "[00:05.00] SPEAKER_00: Tack så mycket." },
    machine = { { 0, FIRST }, { 5, "Tack så mycket." } },
    corrections = { speakers = { Eva = "Eva" } },
    suggested = "Eva",
    typed = "Eva",
  },
  {
    name = "a SPEAKER_nn nobody has",
    lines = { "[00:00.00] SPEAKER_00: " .. FIRST, "[00:05.00] SPEAKER_00: Tack så mycket." },
    machine = { { 0, FIRST }, { 5, "Tack så mycket." } },
    suggested = "SPEAKER_01",
    typed = "SPEAKER_07",
  },
}

local function save_problems(child)
  return child.lua_get([[(function()
    local player = require("hljod.player")
    local subs = require("hljod.subs")
    local rules = require("hljod.proof_rules")
    local out = {}
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    for _, problem in ipairs(rules.save_problems(lines, subs.clip_context(player.get_session_for_buffer(0), 0))) do
      out[#out + 1] = problem.rule .. "@" .. tostring(problem.lnum)
    end
    return out
  end)()]])
end

--- What the reader makes of the first segment: the speakers and texts of its parts.
local function first_parts(child)
  return child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local out = {}
    for _, part in ipairs(session.segments[1].parts) do
      out[#out + 1] = { part.speaker, part.text }
    end
    return out
  end)()]])
end

local function revised_srt(child)
  child.lua('require("hljod.subs").write_revised(require("hljod.player").get_session_for_buffer(0), 0)')
  return table.concat(
    vim.fn.readfile(child.lua_get('require("hljod.player").get_session_for_buffer(0).revised_srt')),
    "\n"
  )
end

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

for _, source in ipairs(SOURCES) do
  for _, action in ipairs({ "o", "I", "i" }) do
    for _, how in ipairs({ "suggested", "typed over" }) do
      T[string.format("%s: %s, label %s", source.name, action, how)] = function()
        local stem = make_clip(source.lines, { machine = source.machine, corrections = source.corrections })
        local child = open_child(stem)
        if action == "o" then
          child.type_keys(",o")
        else
          put_cursor(child, 1, JAG)
          child.type_keys(action == "i" and ",i" or ",I")
        end
        wait_mode(child, "s")
        local label = source.suggested
        eq(lines_of(child)[2]:match("^([^:]+):"), label)
        if how == "typed over" then
          -- The number of a SPEAKER_nn label is the field; a name is the whole field.
          child.type_keys(label:match("^SPEAKER_") and "7" or source.typed)
          label = source.typed
        end
        child.type_keys("<Tab>")
        local reply = "Mm."
        if action ~= "I" then
          child.type_keys(reply)
        else
          reply = "Jag heter Anna."
        end
        finish(child)
        eq(lines_of(child)[2], label .. ": " .. reply)
        -- The segment table: the reply is the label's, the first line stays the first speaker's.
        local parts = first_parts(child)
        if action == "i" then
          -- An interjection leaves the moved text with the speaker it had.
          eq(parts[#parts], { "SPEAKER_00", "Jag heter Anna." })
          eq(parts[2], { label, reply })
          eq(lines_of(child)[3], "SPEAKER_00: Jag heter Anna.")
        else
          eq(parts[#parts], { label, reply })
        end
        eq(parts[1][1], "SPEAKER_00")
        -- The revised srt: the same speaker.
        eq(revised_srt(child):find("[" .. label .. "]: " .. reply, 1, true) ~= nil, true)
        -- The save check reads it as hljod does: nothing to refuse (for the corrections file this
        -- also settles the name it listed that no line had).
        -- An interjection puts one line more before the line the problem is on.
        local problems = vim.tbl_map(function(problem)
          return action == "i" and problem:gsub("@3$", "@4") or problem
        end, source.problems or {})
        eq(save_problems(child), problems)
      end
    end
  end
end

-- When the set the reader uses is read: at attach, at save, and when the buffer is entered again or
-- Neovim gets focus; a change in the files shows in the segment table then and not before.
T["the clip's labels are read at attach, at save and on focus, not at an edit"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "Eva: Mm.", "[00:05.00] SPEAKER_00: Tack." }
  local stem = make_clip(lines, { machine = { { 0, "Hej." }, { 5, "Tack." } } })
  local child = open_child(stem)
  local function second_part()
    return child.lua_get('require("hljod.player").get_session_for_buffer(0).segments[1].parts[2].speaker')
  end
  eq(second_part(), "SPEAKER_00")
  -- The file appears while the buffer is open: an edit does not look, so nothing changes.
  vim.fn.writefile({ vim.json.encode({ speakers = { Eva = "Eva" } }) }, stem .. "_corrections.json")
  child.type_keys("1G", "A", "x", "<Esc>", "u")
  eq(second_part(), "SPEAKER_00")
  -- Focus does.
  child.cmd("doautocmd FocusGained")
  eq(second_part(), "Eva")
  -- A save does too.
  vim.fn.writefile({ vim.json.encode({ speakers = { Zed = "Zed" } }) }, stem .. "_corrections.json")
  child.cmd("write")
  eq(second_part(), "SPEAKER_00")
end

-- A name typed over the field that nobody knows is text of the speaker above, for hljod and for
-- every reader here alike. The notice at the end of insert mode says so (test_speaker_notice.lua);
-- the save has nothing to add, except that SPEAKER_Zed is refused as a damaged label. The advice in that
-- notice is true: with the name in `speakers` of
-- corrections.json the same line is a speaker change (scripts/crosscheck-proof.py has the case for
-- hljod itself). Over the number of a SPEAKER_nn label a name makes SPEAKER_Zed, which is no label
-- either.
for index, written in ipairs({ "SPEAKER_Zed: Mm.", "Zed: Mm." }) do
  T["a name nobody knows, typed over the field, is text of the speaker above (" .. index .. ")"] = function()
    local source = SOURCES[index == 1 and 4 or 2]
    local stem = make_clip(source.lines, { machine = source.machine, corrections = source.corrections })
    local child = open_child(stem)
    child.type_keys(",o")
    wait_mode(child, "s")
    child.type_keys("Zed", "<Tab>", "Mm.")
    finish(child)
    eq(lines_of(child)[2], written)
    local parts = first_parts(child)
    eq(parts[#parts], { "SPEAKER_00", written })
    eq(#child.lua_get("_G.notes"), 1)
    child.lua("_G.notes = {}")
    child.lua('require("hljod.subs").warn_proof_problems(require("hljod.player").get_session_for_buffer(0), 0)')
    eq(child.lua_get("#_G.notes"), index == 1 and 1 or 0)
    -- The advice: the name in corrections.json, read again on return to the window.
    local label = written:match("^([^:]+):")
    vim.fn.writefile({ vim.json.encode({ speakers = { [label] = label } }) }, stem .. "_corrections.json")
    child.cmd("doautocmd FocusGained")
    parts = first_parts(child)
    eq(parts[#parts], { label, "Mm." })
    child.lua("_G.notes = {}")
    child.lua('require("hljod.subs").warn_proof_problems(require("hljod.player").get_session_for_buffer(0), 0)')
    eq(child.lua_get("#_G.notes"), 0)
  end
end

return T

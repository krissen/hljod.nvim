-- Speaker lines (`o` and `i`) as they are used: the keys are typed into a child Neovim, so
-- insert mode, select mode, the snippet's own jumps and undo are the real ones. Nothing here
-- starts mpv; a session is enough to hold the segment table and the sidecars.

local coverage = require("hljod.coverage")
local parser = require("hljod.parser")

local eq = MiniTest.expect.equality
local helpers = dofile("tests/helpers.lua")

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local fixture_dir = nil
local counter = 0
local children = {}

--- Words of a text as the machine transcript has them.
local function words(text)
  local out = {}
  for word in text:gmatch("%S+") do
    out[#out + 1] = { word = word }
  end
  return out
end

--- A clip on disk: proof file, placeholder audio, the machine srt (the proof file's own lines),
--- and, from opts.machine = { { start, text, speaker }, ... }, the machine JSON.
local function make_clip(lines, opts)
  opts = opts or {}
  counter = counter + 1
  fixture_dir = fixture_dir or helpers.fixture_dir("speaker-flow")
  local stem = string.format("%s/clip%d", fixture_dir, counter)
  vim.fn.writefile({ "not audio" }, stem .. ".mp3")
  vim.fn.writefile(lines, stem .. "_proof.txt")
  vim.fn.writefile(vim.split(parser.to_srt(lines, 20), "\n"), stem .. ".srt")
  if opts.machine then
    local segments = {}
    for _, segment in ipairs(opts.machine) do
      segments[#segments + 1] = {
        start = segment[1],
        ["end"] = segment[1] + 4,
        text = segment[2],
        speaker = segment[3] or "SPEAKER_00",
        words = words(segment[2]),
      }
    end
    vim.fn.writefile({ vim.json.encode({ segments = segments }) }, stem .. ".json")
  end
  return stem
end

--- A child Neovim with the clip's proof file open and attached. opts.config is the setup table,
--- opts.mini_diff turns mini.diff on, opts.runtimepath adds a directory.
local function open_child(stem, opts)
  opts = opts or {}
  local child = MiniTest.new_child_neovim()
  children[#children + 1] = child
  child.start({ "--headless", "--noplugin", "-u", "tests/minimal_init.lua" })
  child.lua("vim.g.maplocalleader = ','")
  if opts.runtimepath then
    child.lua("vim.opt.runtimepath:append(...)", { opts.runtimepath })
  end
  if opts.mini_diff then
    child.lua([[local mini_diff = require("mini.diff"); mini_diff.setup({ source = mini_diff.gen_source.none() })]])
  end
  local cfg = vim.tbl_extend("force", { window = false, waveform_editor = false }, opts.config or {})
  child.lua('require("hljod").setup(...)', { cfg })
  child.lua([[
    _G.notes = {}
    vim.notify = function(message) table.insert(_G.notes, message) end
  ]])
  child.cmd("edit " .. vim.fn.fnameescape(stem .. "_proof.txt"))
  return child
end

local function lines_of(child)
  return child.api.nvim_buf_get_lines(0, 0, -1, false)
end

local function wait_mode(child, mode)
  helpers.wait_until(function()
    return child.fn.mode() == mode
  end, "mode " .. mode)
end

--- The cursor as { line, column }.
local function cursor_of(child)
  return child.api.nvim_win_get_cursor(0)
end

--- Put the cursor on a line and a byte column (0-based), as the key sees it.
local function put_cursor(child, line, col)
  child.api.nvim_win_set_cursor(0, { line, col })
end

--- Leave insert mode and wait until the speaker line is no longer being written.
local function finish(child)
  child.type_keys("<Esc>")
  wait_mode(child, "n")
  helpers.wait_until(function()
    return not child.lua_get('require("hljod.speaker").active(vim.api.nvim_get_current_buf())')
  end, "the speaker line to be finished")
end

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      for _, child in ipairs(children) do
        pcall(child.stop)
      end
      children = {}
    end,
  },
})

-- the new reply

T["o: an empty reply below the cursor line, the number selected as the first field"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("1G$", ",o")
  wait_mode(child, "s")
  eq(lines_of(child), { LINES[1], "SPEAKER_01: ", LINES[2], LINES[3] })
  eq(child.lua_get("vim.fn.getregion(vim.fn.getpos('v'), vim.fn.getpos('.'), { type = 'v' })"), { "01" })
  -- Typing over the field changes the speaker; the next jump goes to after `: `.
  child.type_keys("3")
  eq(lines_of(child)[2], "SPEAKER_3: ")
  child.type_keys("<Tab>")
  eq({ child.fn.mode(), cursor_of(child) }, { "i", { 2, #"SPEAKER_3: " } })
  child.type_keys("Ja visst.")
  finish(child)
  eq(lines_of(child), { LINES[1], "SPEAKER_3: Ja visst.", LINES[2], LINES[3] })
end

T["o: the column does not matter, nor does a count"] = function()
  for _, keys in ipairs({ { "2G0", ",o" }, { "2G$", ",o" }, { "2G", "3,o" } }) do
    local child = open_child(make_clip(LINES))
    child.type_keys(unpack(keys))
    wait_mode(child, "s")
    eq(lines_of(child), { LINES[1], LINES[2], "SPEAKER_00: ", LINES[3] })
    finish(child)
    eq(#lines_of(child), 4)
  end
end

T["o: after the last line, with the speaker who is not the current one"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("G", ",o")
  wait_mode(child, "s")
  eq(lines_of(child), { LINES[1], LINES[2], LINES[3], "SPEAKER_01: " })
  finish(child)
end

T["o: one u restores the buffer, whatever was typed into the snippet"] = function()
  local sequences = {
    { "<Esc>" },
    { "7", "<Esc>" },
    { "<Tab>", "Ja visst.", "<Esc>" },
    { "7", "<Tab>", "Ja visst. Och mer.", "<Esc>" },
    { "7", "<Tab>", "Ja", "<Left>", "<Left>", "x", "<Esc>" },
  }
  for index, sequence in ipairs(sequences) do
    local child = open_child(make_clip(LINES))
    child.type_keys("2G", ",o")
    wait_mode(child, "s")
    for _, key in ipairs(sequence) do
      child.type_keys(key)
    end
    wait_mode(child, "n")
    eq(#lines_of(child), 4)
    child.type_keys("u")
    eq(lines_of(child), LINES, { fail_reason = "sequence " .. index })
    -- And redo brings it back in one step.
    child.type_keys("<C-r>")
    eq(#lines_of(child), 4, { fail_reason = "redo of sequence " .. index })
  end
end

T["o: the new line is on its own undo step, apart from earlier edits"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("3G", "A hej", "<Esc>")
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Ja.", "<Esc>")
  wait_mode(child, "n")
  child.type_keys("u")
  eq(lines_of(child), { LINES[1], LINES[2], LINES[3] .. " hej" })
end

-- the split

local JAG = LINES[1]:find("Jag", 1, true) - 1

T["i: the word under the cursor and what follows go to the other speaker"] = function()
  local child = open_child(make_clip(LINES))
  put_cursor(child, 1, JAG + 1)
  child.type_keys(",i")
  wait_mode(child, "s")
  eq(lines_of(child), {
    "[00:00.00] SPEAKER_00: Hej och välkommen.",
    "SPEAKER_01: Jag heter Anna.",
    LINES[2],
    LINES[3],
  })
  child.type_keys("<Tab>")
  eq({ child.fn.mode(), cursor_of(child) }, { "i", { 2, #"SPEAKER_01: " } })
  child.type_keys("Mm. ")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_01: Mm. Jag heter Anna.")
end

T["i: inside a word and on a space give the same split"] = function()
  for _, col in ipairs({ JAG, JAG + 1, JAG + 2, JAG - 1 }) do
    local child = open_child(make_clip(LINES))
    put_cursor(child, 1, col)
    child.type_keys(",i")
    wait_mode(child, "s")
    eq(lines_of(child)[2], "SPEAKER_01: Jag heter Anna.", { fail_reason = "column " .. col })
    eq(lines_of(child)[1], "[00:00.00] SPEAKER_00: Hej och välkommen.")
    finish(child)
  end
end

T["i: one u restores the line and the buffer"] = function()
  local sequences = {
    { "<Esc>" },
    { "5", "<Tab>", "Mm. ", "<Esc>" },
    { "<Tab>", "Mm. ", "<Esc>" },
  }
  for index, sequence in ipairs(sequences) do
    local child = open_child(make_clip(LINES))
    put_cursor(child, 1, JAG + 1)
    child.type_keys(",i")
    wait_mode(child, "s")
    for _, key in ipairs(sequence) do
      child.type_keys(key)
    end
    wait_mode(child, "n")
    eq(#lines_of(child), 4)
    child.type_keys("u")
    eq(lines_of(child), LINES, { fail_reason = "sequence " .. index })
  end
end

T["i: refused where there is nothing to split, with a notice and no change"] = function()
  local cases = {
    { "1G0", "timestamp or the label" },
    { "1G", "first word" },
    { "1G$", nil },
    { "4|", "timestamp or the label" },
  }
  -- The line is split before "Anna." with the cursor on its last word; that one is allowed.
  local child = open_child(make_clip(LINES))
  child.type_keys("1G$", ",i")
  wait_mode(child, "s")
  eq(lines_of(child)[2], "SPEAKER_01: Anna.")
  finish(child)
  for _, case in ipairs(cases) do
    if case[2] then
      child = open_child(make_clip(LINES))
      if case[1] == "1G" then
        put_cursor(child, 1, #"[00:00.00] SPEAKER_00: " + 1)
      else
        child.type_keys(case[1])
      end
      child.type_keys(",i")
      eq(child.fn.mode(), "n")
      eq(lines_of(child), LINES)
      local notes = child.lua_get("_G.notes")
      eq(#notes, 1)
      eq(notes[1]:find(case[2], 1, true) ~= nil, true, { fail_reason = notes[1] })
    end
  end
end

T["i: a split of a line without a label, and of a continuation line"] = function()
  local lines = {
    "[00:00.00] Hej och välkommen.",
    "SPEAKER_01: Ja visst, det går bra.",
    "[00:05.00] SPEAKER_00: Nästa.",
  }
  local child = open_child(make_clip(lines))
  put_cursor(child, 1, #lines[1] - 1)
  child.type_keys(",i")
  wait_mode(child, "s")
  eq(lines_of(child)[1], "[00:00.00] Hej och")
  eq(lines_of(child)[2]:find("välkommen.", 1, true) ~= nil, true)
  finish(child)
  child = open_child(make_clip(lines))
  put_cursor(child, 2, #"SPEAKER_01: Ja visst, ")
  child.type_keys(",i")
  wait_mode(child, "s")
  eq(lines_of(child)[2], "SPEAKER_01: Ja visst,")
  eq(lines_of(child)[3]:match("^SPEAKER_%d+: (.*)$"), "det går bra.")
  finish(child)
end

T["a speaker that has a label with $, } and \\ is written as it is"] = function()
  local odd = "A$B}C\\D"
  local lines = { "[00:00.00] " .. odd .. ": Hej.", "[00:05.00] SPEAKER_00: Tack.", "[00:10.00] SPEAKER_00: Bra." }
  local child = open_child(make_clip(lines))
  child.type_keys("3G", ",o")
  wait_mode(child, "s")
  eq(lines_of(child)[4], odd .. ": ")
  -- The whole label is the field: typing replaces all of it.
  child.type_keys("Eva")
  eq(lines_of(child)[4], "Eva: ")
  finish(child)
end

-- what the edit leaves behind

T["the segment table, timestamps and coverage follow the edit"] = function()
  local stem = make_clip(LINES)
  coverage.append(stem .. "_coverage.jsonl", {
    start = 0,
    ["end"] = 5,
    speed = 1.0,
    mode = "play",
    created = coverage.timestamp(),
  })
  local child = open_child(stem)
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Ja.")
  finish(child)
  -- The table is as fresh as the buffer, and the reply belongs to the first segment.
  eq(
    child.lua_get('require("hljod.player").get_session_for_buffer(0).table_tick == vim.api.nvim_buf_get_changedtick(0)'),
    true
  )
  eq(
    child.lua_get([[(function()
      local session = require("hljod.player").get_session_for_buffer(0)
      local out = {}
      for _, segment in ipairs(session.segments) do
        out[#out + 1] = { segment.lnum, #segment.parts, segment.start }
      end
      return out
    end)()]]),
    { { 1, 2, 0 }, { 3, 1, 5 }, { 4, 1, 10 } }
  )
  -- A time maps to the line of its segment, not to the reply above it.
  eq(
    child.lua_get(
      [[require("hljod.parser").line_for_time(require("hljod.player").get_session_for_buffer(0).time_table, 5.5).lnum]]
    ),
    3
  )
  -- The first unreviewed segment is the second one, on its own line.
  child.type_keys("1G")
  eq(child.lua_get('require("hljod.player").goto_unreviewed(vim.api.nvim_get_current_buf(), 1, 1)'), 3)
  eq(cursor_of(child)[1], 3)
end

T["annotations stay on the line of their segment"] = function()
  local child = open_child(make_clip(LINES))
  child.lua([[
    local annotate = require("hljod.annotate")
    annotate.add(0, "commenting", { first = 2, last = 2, value = "second" })
    annotate.add(0, "commenting", { first = 1, last = 1, value = "first" })
    annotate.toggle_display(0)
    _G.sign_lines = function()
      local ns = vim.api.nvim_get_namespaces().hljod_annotations
      local out = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do
        out[#out + 1] = mark[2] + 1
      end
      table.sort(out)
      return out
    end
  ]])
  eq(child.lua_get("_G.sign_lines()"), { 1, 2 })
  -- A reply under the first line, and a split of the first line: the second segment's
  -- annotation follows its line, the first one's stays.
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Ja.")
  finish(child)
  eq(child.lua_get("_G.sign_lines()"), { 1, 3 })
  put_cursor(child, 1, JAG + 1)
  child.type_keys(",i")
  wait_mode(child, "s")
  finish(child)
  eq(child.lua_get("_G.sign_lines()"), { 1, 4 })
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 3, 4, false)[1]"), LINES[2])
end

T["the compare overlay sees an added line as added, and the reference is untouched"] = function()
  local stem = make_clip(LINES)
  local child = open_child(stem, { mini_diff = true })
  eq(child.lua_get('require("hljod.player").toggle_compare(0)'), true)
  local reference =
    child.lua_get('require("hljod.diff").ref_lines(require("hljod.player").get_session_for_buffer(0), 0)')
  eq(reference, LINES)
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Ja.")
  finish(child)
  eq(child.lua_get('require("hljod.diff").ref_lines(require("hljod.player").get_session_for_buffer(0), 0)'), LINES)
  local hunks = child.lua_get([[(function()
    local out = {}
    for _, hunk in ipairs(require("mini.diff").get_buf_data(0).hunks) do
      out[#out + 1] = { hunk.type, hunk.buf_start, hunk.buf_count }
    end
    return out
  end)()]])
  eq(hunks, { { "add", 2, 1 } })
end

-- following the audio

T["cursor follow does not move the cursor or leave insert mode while the line is written"] = function()
  for _, loop in ipairs({ false, true }) do
    local child = open_child(make_clip(LINES))
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.lua(string.format(
      [[
        local session = require("hljod.player").get_session_for_buffer(0)
        session.follow_cursor = true
        session.loop_on = %s
        session.last_time_pos = 10.5
        session.marks_dirty = true
        session.current_lnum = nil
        _G.session = session
      ]],
      tostring(loop)
    ))
    -- Heard line 4 (the third segment); the cursor is in the new line, in the field.
    local before = { child.fn.mode(), cursor_of(child) }
    child.lua('require("hljod.follow").on_time_pos(_G.session)')
    eq({ child.fn.mode(), cursor_of(child) }, before)
    child.type_keys("<Tab>")
    local in_text = { child.fn.mode(), cursor_of(child) }
    child.lua("_G.session.marks_dirty = true; _G.session.current_lnum = nil")
    child.lua('require("hljod.follow").on_time_pos(_G.session)')
    eq({ child.fn.mode(), cursor_of(child) }, in_text)
    child.type_keys("Ja.")
    eq(lines_of(child)[2], "SPEAKER_01: Ja.")
    finish(child)
    -- Once the line is written, following works again (and loop mode still suspends it).
    child.lua("_G.session.marks_dirty = true; _G.session.current_lnum = nil")
    child.lua('require("hljod.follow").on_time_pos(_G.session)')
    eq(cursor_of(child)[1], loop and 2 or 4)
  end
end

-- the save warnings

--- The problems --proof would refuse in the child's buffer, as "rule@line".
local function problems_of(child)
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

local SENTENCES = { "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "[00:05.00] SPEAKER_00: Nästa sak." }
local SENTENCES_MACHINE = { { 0, "Hej alla. Vad sa du?" }, { 5, "Nästa sak." } }

T["save warnings: o with a short reply at the end of a segment gives none"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej alla.", "[00:05.00] SPEAKER_00: Vad sa du?" }
  local child = open_child(make_clip(lines, { machine = { { 0, "Hej alla." }, { 5, "Vad sa du?" } } }))
  eq(problems_of(child), {})
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  eq(lines_of(child), { lines[1], "SPEAKER_01: Mm.", lines[2] })
  eq(problems_of(child), {})
  -- Through the save itself: no notice.
  child.lua('require("hljod.subs").warn_proof_problems(require("hljod.player").get_session_for_buffer(0), 0)')
  eq(child.lua_get("_G.notes"), {})
end

T["save warnings: i at a sentence boundary gives none"] = function()
  local child = open_child(make_clip(SENTENCES, { machine = SENTENCES_MACHINE }))
  eq(problems_of(child), {})
  child.type_keys("1G", "/Vad<CR>", ",i")
  wait_mode(child, "s")
  finish(child)
  eq(lines_of(child), { "[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", SENTENCES[2] })
  eq(problems_of(child), {})
end

-- krissen/hljod#25: until --proof accepts a speaker change anywhere between two words, a split in
-- the middle of a sentence is a refusal and the plugin warns about it at save. When #25 is built
-- this case changes (the cross-check says so): the expectation becomes an empty list.
T["save warnings: i in the middle of a sentence warns, as --proof refuses it (krissen/hljod#25)"] = function()
  local child = open_child(make_clip(SENTENCES, { machine = SENTENCES_MACHINE }))
  child.type_keys("1G", "/sa<CR>", ",i")
  wait_mode(child, "s")
  finish(child)
  eq(lines_of(child), { "[00:00.00] SPEAKER_00: Hej alla. Vad", "SPEAKER_01: sa du?", SENTENCES[2] })
  eq(problems_of(child), { "speaker_change_mid_sentence@2" })
  child.lua('require("hljod.subs").warn_proof_problems(require("hljod.player").get_session_for_buffer(0), 0)')
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1]:find("--proof refuses line 2", 1, true) ~= nil, true, { fail_reason = notes[1] })
end

-- the engines

T["a speaker known only from the clip's JSON is suggested"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Tack." }
  local machine = { { 0, "Hej.", "SPEAKER_00" }, { 5, "Tack.", "SPEAKER_04" } }
  local child = open_child(make_clip(lines, { machine = machine }))
  child.type_keys("2G", ",o")
  wait_mode(child, "s")
  eq(lines_of(child)[3], "SPEAKER_04: ")
  finish(child)
end

T["the built-in engine never loads LuaSnip"] = function()
  local child = open_child(make_clip(LINES))
  child.lua('package.preload.luasnip = function() error("LuaSnip was loaded") end')
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Ja.")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_01: Ja.")
  eq(child.lua_get("package.loaded.luasnip == nil"), true)
  eq(child.lua_get("_G.notes"), {})
end

T["luasnip chosen but missing: one notice, and the built-in snippets are used"] = function()
  local child = open_child(make_clip(LINES), { config = { snippet_engine = "luasnip" } })
  for _ = 1, 2 do
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.type_keys("<Tab>", "Ja.")
    finish(child)
  end
  eq(#lines_of(child), 5)
  eq(lines_of(child)[2], "SPEAKER_01: Ja.")
  local notes = child.lua_get("_G.notes")
  eq(#notes, 1)
  eq(notes[1]:find("LuaSnip is not installed", 1, true) ~= nil, true, { fail_reason = notes[1] })
end

local function luasnip_dir()
  local candidates = { vim.fn.stdpath("data") .. "/lazy/LuaSnip" }
  if vim.env.HLJOD_LUASNIP and vim.env.HLJOD_LUASNIP ~= "" then
    table.insert(candidates, 1, vim.env.HLJOD_LUASNIP)
  end
  for _, candidate in ipairs(candidates) do
    if vim.fn.isdirectory(candidate .. "/lua/luasnip") == 1 then
      return candidate
    end
  end
  return nil
end

T["luasnip chosen and installed: the same field, the same jump, the same undo"] = function()
  local dir = luasnip_dir()
  if not dir then
    MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
  end
  -- LuaSnip's own steps leave E490 (No fold found, from a silent fold command) in v:errmsg, which
  -- type_keys reports as an error after it has sent the keys; the keys are what counts here.
  local function type_keys(child, ...)
    pcall(child.type_keys, ...)
  end
  local child = open_child(make_clip(LINES), { config = { snippet_engine = "luasnip" }, runtimepath = dir })
  type_keys(child, "1G", ",o")
  wait_mode(child, "s")
  eq(lines_of(child)[2], "SPEAKER_01: ")
  type_keys(child, "4")
  eq(lines_of(child)[2], "SPEAKER_4: ")
  child.lua('require("luasnip").jump(1)')
  eq(cursor_of(child), { 2, #"SPEAKER_4: " })
  type_keys(child, "Ja.")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_4: Ja.")
  type_keys(child, "u")
  eq(lines_of(child), LINES)
  eq(child.lua_get("_G.notes"), {})
  -- And a split.
  put_cursor(child, 1, JAG + 1)
  type_keys(child, ",i")
  wait_mode(child, "s")
  eq(lines_of(child)[2], "SPEAKER_01: Jag heter Anna.")
  child.lua('require("luasnip").jump(1)')
  eq(cursor_of(child), { 2, #"SPEAKER_01: " })
  finish(child)
  type_keys(child, "u")
  eq(lines_of(child), LINES)
end

return T

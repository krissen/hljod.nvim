-- Typing with cursor follow on: entering insert or replace mode in the proofreading buffer turns
-- follow off, as the follow key does, so that what is typed lands on the line it was typed on.
-- The keys are typed into a child Neovim while position events arrive from a timer (the heard line
-- alternates between the first and the third line), so the modes and the events are the real ones.
-- Nothing here starts mpv.

local eq = MiniTest.expect.equality

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local child_helpers = dofile("tests/child.lua")
local helpers = dofile("tests/helpers.lua")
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

--- A child with the clip open, follow turned on with the key's own function and position events
--- arriving every few milliseconds.
local function open_following(lines, opts)
  local child = open_child(make_clip(lines or LINES), opts)
  child.lua([[
    local player = require("hljod.player")
    _G.session = player.get_session_for_buffer(0)
    _G.session.last_time_pos = 0.5
    player.toggle_follow(0)
    _G.notes = {}
    _G.events = 0
    _G.pulse = vim.uv.new_timer()
    _G.pulse:start(
      0,
      2,
      vim.schedule_wrap(function()
        if _G.hold then
          return
        end
        _G.events = _G.events + 1
        _G.session.last_time_pos = (_G.events % 2 == 0) and 0.5 or 10.5
        require("hljod.follow").on_time_pos(_G.session)
      end)
    )
  ]])
  return child
end

local function follow_state(child)
  return child.lua_get([[{ _G.session.follow_cursor, vim.b[_G.session.bufnr].hljod_follow }]])
end

local function follow_off_notes(child)
  return child.lua_get([[(function()
    local count = 0
    for _, note in ipairs(_G.notes) do
      if note == "Follow off" then
        count = count + 1
      end
    end
    return count
  end)()]])
end

--- Events that have arrived since the call before (so that the test can tell a quiet pulse from
--- a pulse that is not running).
local function events_since(child, before)
  helpers.wait_until(function()
    return child.lua_get("_G.events") >= before + 5
  end, "position events")
  return child.lua_get("_G.events")
end

local function type_slowly(child, ...)
  child.type_keys(10, ...)
end

--- Put the cursor on { line, column } with the position events held back, then release them in
--- the same call that queues the first keys. Neovim reads those before it runs another event, so an
--- event that arrives after them finds the mode already changed, which is what the plugin has to
--- see. The rest of the keys follow slowly, with events in between: the first keys have to leave
--- plain normal mode, or follow moves the cursor to the heard line before the next ones, as it
--- should (`qq` and then `i` is two steps, `qqi` is one).
local function type_from_with(child, send, cursor, first, ...)
  child.lua("_G.hold = true")
  put_cursor(child, cursor[1], cursor[2])
  if type(first) == "table" then
    -- Keys that are typed while the events are held back (a visual block is made first).
    send(first[1])
    first = first[2]
  end
  child.lua("_G.hold = false; vim.api.nvim_input(...)", { first })
  if select("#", ...) > 0 then
    send(10, ...)
  end
end

local function type_from(child, cursor, first, ...)
  return type_from_with(child, child.type_keys, cursor, first, ...)
end

-- every way into insert and replace mode

-- { name, cursor line and byte column, keys, expected buffer }
local ENTRIES = {
  { "i", { 2, 23 }, { "i", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XYTack så mycket." } },
  { "a", { 2, 23 }, { "a", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: TXYack så mycket." } },
  { "A", { 2, 23 }, { "A", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: Tack så mycket.XY" } },
  { "I", { 2, 23 }, { "I", "XY", "<Esc>" }, { 2, "XY[00:05.00] SPEAKER_01: Tack så mycket." } },
  { "s", { 2, 23 }, { "s", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XYack så mycket." } },
  { "R", { 2, 23 }, { "R", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XYck så mycket." } },
  { "gR", { 2, 23 }, { "gR", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XYck så mycket." } },
  { "c", { 2, 23 }, { "cw", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XY så mycket." } },
  { "C", { 2, 23 }, { "C", "XY", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XY" } },
  { "S", { 2, 23 }, { "S", "XY", "<Esc>" }, { 2, "XY" } },
  { "count", { 2, 23 }, { "3i", "X", "<Esc>" }, { 2, "[00:05.00] SPEAKER_01: XXXTack så mycket." } },
}

for _, entry in ipairs(ENTRIES) do
  local name, cursor, keys, expected = entry[1], entry[2], entry[3], entry[4]
  T["entering insert mode with " .. name .. " turns follow off, and the text lands on its line"] = function()
    local child = open_following()
    eq(follow_state(child), { true, true })
    type_from(child, cursor, unpack(keys))
    wait_mode(child, "n")
    local lines = lines_of(child)
    eq(lines[expected[1]], expected[2])
    for lnum = 1, 3 do
      if lnum ~= expected[1] then
        eq(lines[lnum], LINES[lnum])
      end
    end
    eq(follow_state(child), { false, false })
    eq(follow_off_notes(child), 1)
    eq(cursor_of(child)[1], expected[1])
  end
end

local function o_keys(name, key, expected_lines)
  T["entering insert mode with " .. name .. " turns follow off, and the text lands on its line"] = function()
    local child = open_following()
    type_from(child, { 2, 23 }, key, "XY", "<Esc>")
    wait_mode(child, "n")
    eq(lines_of(child), expected_lines)
    eq(follow_state(child), { false, false })
    eq(follow_off_notes(child), 1)
  end
end
o_keys("o", "o", { LINES[1], LINES[2], "XY", LINES[3] })
o_keys("O", "O", { LINES[1], "XY", LINES[2], LINES[3] })

T["entering insert mode with gi turns follow off"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "ix", "<Esc>")
  wait_mode(child, "n")
  child.lua("require('hljod.player').toggle_follow(0)")
  eq(follow_state(child), { true, true })
  -- Follow moved the cursor away from the insert mark; gi goes back to it.
  type_slowly(child, "gi", "Y", "<Esc>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: xYTack så mycket.")
  eq(lines_of(child)[1], LINES[1])
  eq(lines_of(child)[3], LINES[3])
  eq(follow_state(child), { false, false })
end

T["entering insert mode with a visual block I and A turns follow off"] = function()
  for _, case in ipairs({
    { "I", { LINES[1], "X" .. LINES[2], "X" .. LINES[3] } },
    { "A", { LINES[1], LINES[2] .. "X", LINES[3] .. "X" } },
  }) do
    local child = open_following()
    -- The block is made with the events arriving: follow holds the cursor in visual mode.
    type_from(child, { 2, 0 }, "<C-v>", "j$", case[1], "X", "<Esc>")
    wait_mode(child, "n")
    eq(lines_of(child), case[2])
    eq(follow_state(child), { false, false })
  end
end

T[":startinsert turns follow off"] = function()
  local child = open_following()
  -- Typed, not run by a call to the child: an event that is queued behind the call would run before
  -- insert mode starts, and move the cursor.
  type_from(child, { 2, 23 }, ":startinsert<CR>")
  wait_mode(child, "i")
  eq(follow_state(child), { false, false })
  type_slowly(child, "XY", "<Esc>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: XYTack så mycket.")
  eq(lines_of(child)[1], LINES[1])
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

for _, engine in ipairs({ "builtin", "luasnip" }) do
  for _, key in ipairs({ ",o", ",I", ",i" }) do
    T["the speaker key " .. key .. " turns follow off (" .. engine .. " snippet)"] = function()
      local open = { config = { snippet_engine = engine } }
      if engine == "luasnip" then
        local dir = luasnip_dir()
        if not dir then
          MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
        end
        open.runtimepath = dir
      end
      local child = open_following(nil, open)
      -- LuaSnip leaves E490 in v:errmsg, which type_keys reports after the keys are sent.
      local keys = function(...)
        pcall(child.type_keys, ...)
      end
      type_from_with(child, keys, { 2, 28 }, key)
      wait_mode(child, "s")
      eq(follow_state(child), { false, false })
      if engine == "luasnip" then
        child.lua('require("luasnip").jump(1)')
        wait_mode(child, "i")
      else
        keys(10, "<Tab>")
      end
      keys(10, "Ja.", "<Esc>")
      wait_mode(child, "n")
      local lines = lines_of(child)
      eq(lines[1], LINES[1])
      eq(lines[#lines] == LINES[3] or lines[#lines - 1] == LINES[3], true)
      local found = false
      for _, line in ipairs(lines) do
        found = found or line:match("^SPEAKER_%d+: Ja%.") ~= nil
      end
      eq(found, true, { fail_reason = vim.inspect(lines) })
      eq(follow_off_notes(child), 1)
    end
  end
end

-- the one message

T["follow already off: entering insert mode says nothing"] = function()
  local child = open_following()
  child.lua("require('hljod.player').toggle_follow(0)")
  eq(follow_state(child), { false, false })
  child.lua("_G.notes = {}")
  type_slowly(child, "iX", "<Esc>")
  wait_mode(child, "n")
  eq(follow_off_notes(child), 0)
  eq(child.lua_get("#_G.notes"), 0)
end

T["a second insert after the first says nothing more"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "iX", "<Esc>", "aY", "<Esc>")
  wait_mode(child, "n")
  eq(follow_off_notes(child), 1)
end

T["typing sets the buffer choice to off, as the follow key does"] = function()
  local child = open_following()
  type_slowly(child, "iX", "<Esc>")
  wait_mode(child, "n")
  eq(child.lua_get("vim.b[_G.session.bufnr].hljod_follow"), false)
end

-- follow on again

T["the follow key turns follow on again, and the cursor goes to the heard line"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "iX", "<Esc>")
  wait_mode(child, "n")
  eq(cursor_of(child)[1], 2)
  local before = events_since(child, 0)
  eq(cursor_of(child)[1], 2)
  child.type_keys(",f")
  eq(follow_state(child), { true, true })
  events_since(child, before)
  eq(child.lua_get("_G.session.follow_cursor"), true)
  local line = cursor_of(child)[1]
  eq(line == 1 or line == 3, true, { fail_reason = "cursor on line " .. line })
end

T["follow turned on in insert mode moves nothing until insert mode is left"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "i")
  eq(follow_state(child), { false, false })
  child.lua("require('hljod.player').toggle_follow(0)")
  eq(follow_state(child), { true, true })
  local before = events_since(child, 0)
  type_slowly(child, "XY")
  events_since(child, before)
  eq(cursor_of(child), { 2, 25 })
  type_slowly(child, "<Esc>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: XYTack så mycket.")
  local line = cursor_of(child)[1]
  eq(line == 1 or line == 3, true, { fail_reason = "cursor on line " .. line })
  eq(follow_state(child), { true, true })
end

T["<C-o> in insert mode: follow stays off, and on when turned on there, without moving"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "i", "X", "<C-o>")
  eq(child.fn.mode(1), "niI")
  eq(follow_state(child), { false, false })
  child.lua("require('hljod.player').toggle_follow(0)")
  local before = events_since(child, 0)
  events_since(child, before)
  eq(cursor_of(child)[1], 2)
  -- Back in insert mode: still on, and not turned off a second time.
  child.lua("_G.notes = {}")
  type_slowly(child, "i", "Y")
  eq(follow_state(child), { true, true })
  eq(follow_off_notes(child), 0)
  type_slowly(child, "<Esc>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: XYTack så mycket.")
end

-- select mode reached from normal mode, and fast sequences

T["select mode from normal mode (gh, gH), then typing, turns follow off"] = function()
  for _, key in ipairs({ "gh", "gH" }) do
    local child = open_following()
    type_from(child, { 2, 23 }, key)
    wait_mode(child, key == "gh" and "s" or "S")
    -- Select mode alone does not turn follow off, and holds the cursor.
    eq(follow_state(child), { true, true })
    local before = events_since(child, 0)
    events_since(child, before)
    eq(cursor_of(child)[1], 2)
    type_slowly(child, "Q")
    eq(follow_state(child), { false, false }, { fail_reason = key })
    type_slowly(child, "Z", "<Esc>")
    wait_mode(child, "n")
    local lines = lines_of(child)
    -- (Typing over a selected line replaces the line and its line break.)
    eq(lines[1], LINES[1])
    eq(lines[2]:find("QZ", 1, true) ~= nil, true, { fail_reason = key .. " " .. lines[2] })
    if key == "gh" then
      eq(lines[#lines], LINES[3])
    end
    eq(follow_off_notes(child), 1)
  end
end

T["escape, the follow key and i in one chunk of typeahead: the second i is entering insert mode"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "i")
  wait_mode(child, "i")
  eq(follow_state(child), { false, false })
  child.lua("_G.notes = {}")
  -- One call: nothing is read between the keys, so no scheduled callback runs between them.
  child.lua([[vim.api.nvim_input("<Esc>" .. vim.g.maplocalleader .. "fiXY<Esc>")]])
  wait_mode(child, "n")
  -- The key moved the cursor to the heard line (first or third), and the insert is there.
  local lines = lines_of(child)
  local typed = {}
  for lnum, line in ipairs(lines) do
    if line ~= LINES[lnum] then
      typed[#typed + 1] = lnum
    end
  end
  eq(#typed, 1)
  eq(typed[1] == 1 or typed[1] == 3, true)
  eq(lines[typed[1]]:find("XY", 1, true) ~= nil, true)
  eq(follow_state(child), { false, false })
  -- on by the key, off by the insert: two messages, in that order.
  eq(child.lua_get("_G.notes"), { "Follow on", "Follow off" })
end

T["a macro of escape, the follow key and i keeps turning follow off"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "qqiX")
  child.type_keys("<Esc>q")
  wait_mode(child, "n")
  eq(follow_state(child), { false, false })
  child.lua("_G.notes = {}")
  type_slowly(child, ",f")
  eq(follow_state(child), { true, true })
  child.lua([[vim.api.nvim_input("@q")]])
  wait_mode(child, "n")
  eq(follow_state(child), { false, false })
  eq(follow_off_notes(child), 1)
end

T["select mode in insert mode (a snippet field) does not turn off a follow turned on while typing"] = function()
  local child = open_following()
  type_from(child, { 2, 28 }, ",o")
  wait_mode(child, "s")
  eq(follow_state(child), { false, false })
  child.lua("require('hljod.player').toggle_follow(0)")
  eq(follow_state(child), { true, true })
  pcall(child.type_keys, 10, "<Tab>", "Ja.")
  eq(follow_state(child), { true, true })
  type_slowly(child, "<Esc>")
  wait_mode(child, "n")
end

-- modes in which follow holds the cursor

T["follow holds the cursor in visual and operator-pending mode, and it goes on when the mode is left"] = function()
  for _, case in ipairs({
    { "v", "v", "l" },
    { "V", "V", "j" },
    { "<C-v>", "\22", "l" },
    { "d", "no", nil },
  }) do
    local child = open_following()
    type_from(child, { 2, 23 }, case[1])
    helpers.wait_until(function()
      return child.fn.mode(1) == case[2]
    end, "mode " .. case[2])
    if case[3] then
      type_slowly(child, case[3])
    end
    local held = cursor_of(child)
    local before = events_since(child, 0)
    events_since(child, before)
    eq(cursor_of(child), held, { fail_reason = case[1] })
    eq(follow_state(child), { true, true })
    type_slowly(child, "<Esc>")
    wait_mode(child, "n")
    before = events_since(child, before)
    events_since(child, before)
    local line = cursor_of(child)[1]
    eq(line == 1 or line == 3, true, { fail_reason = case[1] .. " line " .. line })
  end
end

T["follow holds the cursor in the command line: a range typed there means the cursor line"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, ":")
  wait_mode(child, "c")
  local before = events_since(child, 0)
  events_since(child, before)
  type_slowly(child, ".s/^/X/", "<CR>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "X" .. LINES[2])
  eq(lines_of(child)[1], LINES[1])
  eq(lines_of(child)[3], LINES[3])
  eq(follow_state(child), { true, true })
end

T["the keys that use a visual range act on the selected range while follow is on"] = function()
  for _, case in ipairs({ { "V", "j", { 2, 3 } }, { "v", "j", { 2, 3 } }, { "<C-v>", "j", { 2, 3 } } }) do
    local child = open_following()
    child.lua([[
      _G.got = {}
      require("hljod.annotate").add = function(_, motivation, opts)
        table.insert(_G.got, { motivation, opts.first, opts.last })
      end
    ]])
    type_from(child, { 2, 23 }, case[1])
    type_slowly(child, case[2])
    -- Events arrive for a while before the key is pressed.
    local before = events_since(child, 0)
    events_since(child, before)
    type_slowly(child, ",m")
    wait_mode(child, "n")
    eq(child.lua_get("_G.got"), { { "bookmarking", case[3][1], case[3][2] } }, { fail_reason = case[1] })
    -- Same for the other two annotation keys.
    for key, motivation in pairs({ [",t"] = "tagging", [",c"] = "commenting" }) do
      child.lua("_G.got = {}")
      type_from(child, { 2, 23 }, case[1])
      type_slowly(child, case[2])
      type_slowly(child, key)
      wait_mode(child, "n")
      eq(child.lua_get("_G.got"), { { motivation, case[3][1], case[3][2] } }, { fail_reason = case[1] .. key })
    end
  end
end

-- text changes in normal mode, repeats and macros

T["changing text in normal mode does not turn follow off"] = function()
  local child = open_following()
  type_from(child, { 2, 0 }, "yy", "p", "x", "u", "dd", "u")
  eq(follow_state(child), { true, true })
  eq(follow_off_notes(child), 0)
end

T["a dot repeat and a macro that enter insert mode: follow is turned off and text lands in place"] = function()
  for _, case in ipairs({ "dot", "macro" }) do
    local child = open_following()
    -- Typed once, which turns follow off, then follow on again, and the insert is repeated.
    type_from(child, { 2, 23 }, "qqiX", "<Esc>", "q")
    wait_mode(child, "n")
    child.lua("require('hljod.player').toggle_follow(0)")
    eq(follow_state(child), { true, true })
    child.lua("_G.notes = {}")
    type_from(child, { 2, 23 }, case == "dot" and "." or "@q")
    wait_mode(child, "n")
    local lines = lines_of(child)
    eq(lines[1], LINES[1])
    eq(lines[3], LINES[3])
    eq(lines[2], "[00:05.00] SPEAKER_01: XXTack så mycket.", { fail_reason = case })
    eq(follow_state(child), { false, false }, { fail_reason = case })
    eq(follow_off_notes(child), 1, { fail_reason = case })
  end
end

-- other buffers and windows

T["insert mode in another buffer or a floating window changes nothing"] = function()
  local child = open_following()
  child.lua([[
    _G.proof = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_create_buf(false, true)
    _G.float = vim.api.nvim_open_win(buf, true, { relative = "editor", row = 1, col = 1, width = 20, height = 2 })
  ]])
  child.cmd("startinsert")
  wait_mode(child, "i")
  type_slowly(child, "typing in a prompt", "<Esc>")
  wait_mode(child, "n")
  eq(follow_state(child), { true, true })
  child.lua("vim.api.nvim_win_close(_G.float, true)")
  child.cmd("split")
  child.cmd("enew")
  child.cmd("startinsert")
  wait_mode(child, "i")
  type_slowly(child, "elsewhere", "<Esc>")
  wait_mode(child, "n")
  eq(follow_state(child), { true, true })
  eq(follow_off_notes(child), 0)
end

T["two windows on the proofreading buffer: typing in one turns follow off for the buffer"] = function()
  local child = open_following()
  child.cmd("split")
  type_from(child, { 2, 23 }, "iXY", "<Esc>")
  wait_mode(child, "n")
  eq(lines_of(child)[2], "[00:05.00] SPEAKER_01: XYTack så mycket.")
  eq(follow_state(child), { false, false })
  eq(follow_off_notes(child), 1)
end

-- the guard in follow.on_time_pos

T["on_time_pos does not move the cursor in insert mode even if follow is on"] = function()
  local child = open_following()
  child.lua("_G.pulse:stop()")
  type_from(child, { 2, 23 }, "i")
  child.lua("require('hljod.player').toggle_follow(0)")
  child.lua("_G.session.last_time_pos = 10.5; _G.session.marks_dirty = true")
  child.lua("require('hljod.follow').on_time_pos(_G.session)")
  eq(cursor_of(child), { 2, 23 })
  type_slowly(child, "<Esc>")
end

-- loop and the keys that move the cursor on purpose

T["while the loop is on, follow does not move the cursor, also when turned on again after typing"] = function()
  local child = open_following()
  type_from(child, { 2, 23 }, "iX", "<Esc>")
  wait_mode(child, "n")
  child.lua([[
    _G.session.loop_on = true
    _G.session.loop_a = 0
    _G.session.loop_b = 12
    require("hljod.player").toggle_follow(0)
  ]])
  eq(follow_state(child), { true, true })
  local before = events_since(child, 0)
  events_since(child, before)
  eq(cursor_of(child)[1], 2)
end

-- insert mode that was carried into the buffer

T["insert mode carried in from another window: the first text turns follow off"] = function()
  for _, case in ipairs({
    { "a typed character", "XY" },
    { "<CR>", "<CR>" },
    { "<BS>", "<BS>" },
    { "a paste", false },
    { "a completion", "T<C-n><C-y>" },
  }) do
    local child = open_following()
    child.lua([[
      _G.proof = vim.api.nvim_get_current_win()
      vim.cmd("split | enew")
    ]])
    child.cmd("startinsert")
    wait_mode(child, "i")
    child.lua("_G.notes = {}")
    child.lua("vim.api.nvim_set_current_win(_G.proof)")
    wait_mode(child, "i")
    -- Carried in: no mode change, so nothing has happened yet, and nothing has moved the cursor.
    eq(follow_state(child), { true, true })
    put_cursor(child, 2, 23)
    local before = events_since(child, 0)
    events_since(child, before)
    eq(cursor_of(child), { 2, 23 })
    if case[2] then
      type_slowly(child, case[2])
    else
      child.api.nvim_paste("XY", false, -1)
    end
    helpers.wait_until(function()
      return child.lua_get("vim.b[_G.session.bufnr].hljod_follow") == false
    end, "follow off after " .. case[1])
    eq(follow_state(child), { false, false }, { fail_reason = case[1] })
    eq(child.lua_get("_G.notes"), { "Follow off" }, { fail_reason = case[1] })
    type_slowly(child, "<Esc>")
    wait_mode(child, "n")
    local line = cursor_of(child)[1]
    local after = events_since(child, 0)
    events_since(child, after)
    eq(cursor_of(child)[1], line, { fail_reason = case[1] })
  end
end

T["a prompt that closes in insert mode with no typing does not turn follow off"] = function()
  local child = open_following()
  child.lua([[
    _G.proof = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_create_buf(false, true)
    _G.float = vim.api.nvim_open_win(buf, true, { relative = "editor", row = 1, col = 1, width = 20, height = 2 })
    _G.notes = {}
  ]])
  child.cmd("startinsert")
  wait_mode(child, "i")
  child.lua("vim.api.nvim_win_close(_G.float, true)")
  wait_mode(child, "i")
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.proof"), true)
  local before = events_since(child, 0)
  events_since(child, before)
  type_slowly(child, "<Esc>")
  wait_mode(child, "n")
  eq(follow_state(child), { true, true })
  eq(child.lua_get("_G.notes"), {})
end

return T

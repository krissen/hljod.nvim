-- Insert mode carried into the proofreading buffer (a float closed in insert mode, a window
-- switch, a second window on the buffer, a mouse click): follow is turned off by the first text
-- typed there, and not by anything else, in particular not by a change made earlier in normal
-- mode or through the API (Neovim reports such a change as `TextChangedI` when insert mode is
-- carried in). Typed keys in a child Neovim. Nothing here starts mpv.

local eq = MiniTest.expect.equality

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local child_helpers = dofile("tests/child.lua")
local helpers = dofile("tests/helpers.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local put_cursor = child_helpers.put_cursor

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

local function open_following(follow_on)
  local child = open_child(make_clip(LINES))
  child.lua(string.format(
    [[
      local player = require("hljod.player")
      vim.o.mouse = "a"
      _G.session = player.get_session_for_buffer(0)
      _G.session.last_time_pos = 0.5
      _G.proof = vim.api.nvim_get_current_win()
      _G.proof_buf = vim.api.nvim_get_current_buf()
      if %s then
        player.toggle_follow(0)
      end
    ]],
    tostring(follow_on)
  ))
  return child
end

local function follow_state(child)
  return child.lua_get([[{ _G.session.follow_cursor, vim.b[_G.session.bufnr].hljod_follow }]])
end

local function wait_mode1(child, mode)
  helpers.wait_until(function()
    return child.fn.mode(1) == mode
  end, "mode " .. mode)
end

--- Wait until a few more position events have arrived (a timer sends one every few ms).
local function settle(child)
  local before = child.lua_get("_G.events or 0")
  helpers.wait_until(function()
    return (child.lua_get("_G.events or 0")) >= before + 5
  end, "position events")
end

local function start_events(child)
  child.lua([[
    _G.events = 0
    _G.pulse = vim.uv.new_timer()
    _G.pulse:start(
      0,
      3,
      vim.schedule_wrap(function()
        _G.events = _G.events + 1
        _G.session.last_time_pos = (_G.events % 2 == 0) and 0.5 or 10.5
        require("hljod.follow").on_time_pos(_G.session)
      end)
    )
  ]])
end

-- earlier changes: { name, function(child) run in normal mode with the buffer current }
-- or, when `elsewhere` is set, run with another buffer current.
local CHANGES = {
  { name = "no change", run = function(_) end },
  {
    name = "dd",
    run = function(child)
      child.type_keys(10, "dd")
    end,
  },
  {
    name = "x",
    run = function(child)
      child.type_keys(10, "x")
    end,
  },
  {
    name = "p",
    run = function(child)
      child.type_keys(10, "yy", "p")
    end,
  },
  {
    name = "x then u",
    run = function(child)
      child.type_keys(10, "x", "u")
    end,
  },
  {
    name = "iQ<Esc> then the follow key",
    run = function(child)
      child.type_keys(10, "iQ", "<Esc>")
      wait_mode1(child, "n")
      child.type_keys(10, ",f")
    end,
  },
  {
    name = "an API edit while the buffer is current",
    run = function(child)
      child.lua("vim.api.nvim_buf_set_lines(_G.proof_buf, 2, 3, false, { 'api edit' })")
    end,
  },
  {
    name = "an API edit from another buffer",
    run = function(_) end,
    elsewhere = function(child)
      child.lua("vim.api.nvim_buf_set_lines(_G.proof_buf, 2, 3, false, { 'api edit' })")
    end,
  },
}

-- ways in: set up the carried insert mode; each ends with insert mode on in the proofreading
-- buffer, in the window `_G.proof` or a second window on it. `other` runs while another buffer
-- is current (the edit from another buffer).
local function other_buffer_in_insert(child, other)
  child.lua('vim.cmd("split | enew")')
  if other then
    other(child)
  end
  child.cmd("startinsert")
  wait_mode1(child, "i")
end

local WAYS = {
  {
    name = "a float closed in insert mode",
    run = function(child, other)
      child.lua([[
        local buf = vim.api.nvim_create_buf(false, true)
        _G.float = vim.api.nvim_open_win(buf, true, { relative = "editor", row = 1, col = 1, width = 20, height = 2 })
      ]])
      if other then
        other(child)
      end
      child.cmd("startinsert")
      wait_mode1(child, "i")
      child.lua("vim.api.nvim_win_close(_G.float, true)")
      wait_mode1(child, "i")
    end,
  },
  {
    name = "nvim_set_current_win from another buffer",
    run = function(child, other)
      other_buffer_in_insert(child, other)
      child.lua("vim.api.nvim_set_current_win(_G.proof)")
      wait_mode1(child, "i")
    end,
  },
  {
    name = "a second window on the same buffer",
    -- Insert mode is entered in the buffer by the first window, and that turns follow off: the
    -- window switch carries nothing new in.
    same_buffer = true,
    run = function(child, other)
      child.lua('vim.cmd("split")')
      if other then
        other(child)
      end
      child.cmd("startinsert")
      wait_mode1(child, "i")
      child.lua("vim.api.nvim_set_current_win(_G.proof)")
      wait_mode1(child, "i")
    end,
  },
  {
    name = "a mouse click",
    run = function(child, other)
      other_buffer_in_insert(child, other)
      -- The other window is on top: click on a text row of the proofreading window below it.
      local pos = child.lua_get("vim.api.nvim_win_get_position(_G.proof)")
      child.api.nvim_input_mouse("left", "press", "", 0, pos[1] + 1, pos[2] + 5)
      child.api.nvim_input_mouse("left", "release", "", 0, pos[1] + 1, pos[2] + 5)
      helpers.wait_until(function()
        return child.lua_get("vim.api.nvim_get_current_win() == _G.proof")
      end, "the click to reach the proofreading window")
      wait_mode1(child, "i")
    end,
  },
}

for _, change in ipairs(CHANGES) do
  for _, way in ipairs(WAYS) do
    for _, typed in ipairs({ false, true }) do
      T[string.format(
        "after %s, in by %s, %s",
        change.name,
        way.name,
        way.same_buffer
            and ((typed and "one character typed" or "nothing typed") .. ": follow was turned off by the first insert, nothing more is said")
          or (typed and "one character typed: follow off, one message" or "nothing typed: follow stays on, no message")
      )] = function()
        local child = open_following(true)
        put_cursor(child, 2, 23)
        change.run(child)
        wait_mode1(child, "n")
        start_events(child)
        way.run(child, change.elsewhere)
        child.lua("_G.notes = {}")
        local before = child.lua_get("_G.events")
        helpers.wait_until(function()
          return child.lua_get("_G.events") >= before + 5
        end, "position events")
        if way.same_buffer then
          if typed then
            child.type_keys(10, "X")
            settle(child)
          end
          eq(follow_state(child), { false, false })
          eq(child.lua_get("_G.notes"), {})
          child.type_keys(10, "<Esc>")
        elseif not typed then
          eq(follow_state(child), { true, true })
          eq(child.lua_get("_G.notes"), {})
          child.type_keys(10, "<Esc>")
        else
          child.type_keys(10, "X")
          helpers.wait_until(function()
            return child.lua_get("vim.b[_G.session.bufnr].hljod_follow") == false
          end, "follow off after the character")
          eq(follow_state(child), { false, false })
          eq(child.lua_get("_G.notes"), { "Follow off" })
          child.type_keys(10, "<Esc>")
        end
        wait_mode1(child, "n")
      end
    end
  end
end

-- follow turned on, or a leave, after the insert mode was carried in and before anything is typed

local TURN_ON = {
  { "the key", { "<C-o>", ",f" } },
  { "the command", { "<C-o>", ":HljodFollowToggle<CR>" } },
}

for _, way in ipairs(WAYS) do
  for _, on in ipairs(TURN_ON) do
    T[string.format(
      "in by %s, follow turned on with %s before anything is typed: it stays on while typing",
      way.name,
      on[1]
    )] = function()
      local child = open_following(false)
      put_cursor(child, 2, 23)
      start_events(child)
      way.run(child, nil)
      child.lua("_G.notes = {}")
      child.type_keys(10, unpack(on[2]))
      wait_mode1(child, "i")
      eq(follow_state(child), { true, true })
      child.type_keys(10, "X")
      settle(child)
      eq(follow_state(child), { true, true })
      eq(child.lua_get("_G.notes"), { "Follow on" })
      child.type_keys(10, "<Esc>")
      wait_mode1(child, "n")
    end
  end
  if not way.same_buffer then
    T[string.format(
      "in by %s, a temporary leave before anything is typed: follow stays on, and the first character turns it off",
      way.name
    )] = function()
      local child = open_following(true)
      put_cursor(child, 2, 23)
      start_events(child)
      way.run(child, nil)
      child.lua("_G.notes = {}")
      child.type_keys(10, "<C-o>", ":echo 1<CR>")
      wait_mode1(child, "i")
      settle(child)
      eq(follow_state(child), { true, true })
      eq(child.lua_get("_G.notes"), {})
      child.type_keys(10, "X")
      helpers.wait_until(function()
        return child.lua_get("vim.b[_G.session.bufnr].hljod_follow") == false
      end, "follow off after the character")
      eq(child.lua_get("_G.notes"), { "Follow off" })
      child.type_keys(10, "<Esc>")
      wait_mode1(child, "n")
    end
  end
end

-- text and <Esc> already in the typeahead: Neovim fires no TextChangedI then

local CHUNKS = {
  { "XY<Esc>", "XY<Esc>" },
  { "<CR><Esc>", "<CR><Esc>" },
  { "<Insert>Q<Esc>", "<Insert>Q<Esc>" },
  { "<C-o>x<Esc>", "<C-o>x<Esc>" },
  { "X<C-o>l<Esc>", "X<C-o>l<Esc>" },
}

for _, way in ipairs(WAYS) do
  if not way.same_buffer then
    for _, chunk in ipairs(CHUNKS) do
      T[string.format("in by %s, %s in one chunk: follow off, one message", way.name, chunk[1])] = function()
        local child = open_following(true)
        put_cursor(child, 2, 23)
        start_events(child)
        way.run(child, nil)
        child.lua("_G.notes = {}")
        settle(child)
        eq(follow_state(child), { true, true })
        child.lua("vim.api.nvim_input(...)", { chunk[2] })
        wait_mode1(child, "n")
        eq(follow_state(child), { false, false })
        eq(child.lua_get("_G.notes"), { "Follow off" })
      end
    end
    T[string.format("in by %s, after dd, <Esc> alone: follow stays on, no message", way.name)] = function()
      local child = open_following(true)
      put_cursor(child, 2, 23)
      child.type_keys(10, "dd")
      start_events(child)
      way.run(child, nil)
      child.lua("_G.notes = {}")
      settle(child)
      child.lua('vim.api.nvim_input("<Esc>")')
      wait_mode1(child, "n")
      settle(child)
      eq(follow_state(child), { true, true })
      eq(child.lua_get("_G.notes"), {})
    end
  end
end

-- :startreplace and :startgreplace go n>niR, niR>R (and n>niV, niV>Rv): an entry, not a return

for _, command in ipairs({ "startreplace", "startgreplace" }) do
  for _, via in ipairs({ "typed", "a <Cmd> mapping" }) do
    for _, variant in ipairs({ "nothing typed", "text typed", "text and <Esc> in one chunk" }) do
      T[string.format("%s %s, %s: follow off, one message", command, via, variant)] = function()
        local child = open_following(true)
        put_cursor(child, 2, 23)
        child.lua(string.format('vim.keymap.set("n", "<F5>", "<Cmd>%s<CR>")', command))
        start_events(child)
        local start = via == "typed" and (":" .. command .. "<CR>") or "<F5>"
        child.lua("_G.notes = {}")
        if variant == "text and <Esc> in one chunk" then
          child.lua("vim.api.nvim_input(...)", { start .. "Q<Esc>" })
          wait_mode1(child, "n")
        else
          child.lua("vim.api.nvim_input(...)", { start })
          helpers.wait_until(function()
            return vim.tbl_contains({ "R", "Rv" }, child.fn.mode(1))
          end, "replace mode")
          if variant == "text typed" then
            child.type_keys(10, "Q")
          end
          settle(child)
        end
        eq(follow_state(child), { false, false })
        eq(child.lua_get("_G.notes"), { "Follow off" })
        if child.fn.mode(1) ~= "n" then
          child.type_keys(10, "<Esc>")
          wait_mode1(child, "n")
        end
      end
    end
  end
end

-- state kept per buffer is dropped when the buffer is wiped

T["the per-buffer typing state is dropped when the buffer is wiped"] = function()
  local child = open_following(true)
  child.type_keys(10, "iX", "<Esc>")
  wait_mode1(child, "n")
  child.lua([[
    local player = require("hljod.player")
    vim.cmd("enew")
    vim.api.nvim_buf_delete(_G.proof_buf, { force = true })
  ]])
  -- (both nil: an empty table)
  eq(child.lua_get('require("hljod.player").typing_state(_G.proof_buf)'), {})
end

return T

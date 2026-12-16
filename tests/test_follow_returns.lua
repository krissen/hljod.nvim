-- A temporary leave from typing that returns to it is not a new entry, and a real end of typing
-- is. Typed as real keys into a child Neovim, from insert and from replace mode:
--  * rows: the ways to leave for a moment (`<C-o>` with a command, a search, an operator or a
--    visual selection, `<C-r>=`, the completion modes);
--  * follow turned on before the leave, with the key (`<C-o>,f`) and with the command
--    (`<C-o>:HljodFollowToggle<CR>`): it must still be on when typing goes on;
--  * real ends (`<Esc>`, `<C-c>`, `<C-o>:stopinsert<CR>`), also in one chunk of typeahead with the
--    next `i`: follow, on again, must be turned off by that `i`.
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
local put_cursor = child_helpers.put_cursor

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

local function open_following()
  local child = open_child(make_clip(LINES))
  child.lua([[
    local player = require("hljod.player")
    _G.session = player.get_session_for_buffer(0)
    _G.session.last_time_pos = 0.5
    player.toggle_follow(0)
  ]])
  return child
end

local function follow_state(child)
  return child.lua_get([[{ _G.session.follow_cursor, vim.b[_G.session.bufnr].hljod_follow }]])
end

local function wait_mode1(child, modes)
  helpers.wait_until(function()
    return vim.tbl_contains(modes, child.fn.mode(1))
  end, "mode " .. table.concat(modes, " or "))
end

--- Start typing in `mode` ("i" or "R") on line 2, with follow off by the entry.
local function start_typing(child, mode)
  put_cursor(child, 2, 23)
  child.type_keys(10, mode)
  wait_mode1(child, { mode })
  eq(follow_state(child), { false, false })
end

-- the ways to leave for a moment: { name, keys (typed one after the other) }
local ROWS = {
  { "command", { "<C-o>", ":echo 1<CR>" } },
  { "command line, then Esc", { "<C-o>", ":", "<Esc>" } },
  { "search", { "<C-o>", "/Tack<CR>" } },
  { "expression register", { "<C-r>=", "1+1<CR>" } },
  { "expression register, then Esc", { "<C-r>=", "<Esc>" } },
  { "operator and motion", { "<C-o>", "dw" } },
  { "operator, then Esc", { "<C-o>", "d", "<Esc>" } },
  { "visual with a motion, then Esc", { "<C-o>", "v", "l", "<Esc>" } },
  { "visual with an operator", { "<C-o>", "v", "l", "d" } },
  { "linewise visual, then Esc", { "<C-o>", "V", "<Esc>" } },
  { "blockwise visual, then Esc", { "<C-o>", "<C-v>", "<Esc>" } },
  { "keyword completion", { "T", "<C-n>", "<C-y>" } },
  { "CTRL-X mode", { "<C-x>", "<C-e>" } },
}

-- how follow is turned on while typing: { name, keys }
local TURN_ON = {
  { "the key", { "<C-o>", ",f" } },
  { "the command", { "<C-o>", ":HljodFollowToggle<CR>" } },
}

for _, mode in ipairs({ "i", "R" }) do
  for _, on in ipairs(TURN_ON) do
    for _, row in ipairs(ROWS) do
      T[string.format("%s mode, follow turned on with %s, then %s: typing goes on with follow on", mode, on[1], row[1])] = function()
        local child = open_following()
        start_typing(child, mode)
        child.lua("_G.notes = {}")
        child.type_keys(10, unpack(on[2]))
        wait_mode1(child, { mode })
        eq(follow_state(child), { true, true })
        child.type_keys(10, unpack(row[2]))
        wait_mode1(child, { mode })
        child.type_keys(10, "Z")
        eq(follow_state(child), { true, true })
        eq(child.lua_get("_G.notes"), { "Follow on" })
        child.type_keys(10, "<Esc>")
        wait_mode1(child, { "n" })
      end
    end
  end
end

-- a snippet's field (both engines), jump included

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
  for _, on in ipairs({ "the key", "the command" }) do
    T["the speaker key, follow turned on in the field with " .. on .. " (" .. engine .. "): the jump keeps it on"] = function()
      local open = { config = { snippet_engine = engine } }
      if engine == "luasnip" then
        local dir = luasnip_dir()
        if not dir then
          MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
        end
        open.runtimepath = dir
      end
      local child = open_child(make_clip(LINES), open)
      child.lua([[
        local player = require("hljod.player")
        _G.session = player.get_session_for_buffer(0)
        _G.session.last_time_pos = 0.5
        player.toggle_follow(0)
      ]])
      local send = function(...)
        pcall(child.type_keys, ...)
      end
      put_cursor(child, 2, 28)
      send(10, ",o")
      wait_mode1(child, { "s" })
      eq(follow_state(child), { false, false })
      child.lua("_G.notes = {}")
      if on == "the key" then
        -- Select mode takes keys as text: the key is the function it calls.
        child.lua("require('hljod.player').toggle_follow(0)")
      else
        child.cmd("HljodFollowToggle")
      end
      eq(follow_state(child), { true, true })
      if engine == "luasnip" then
        child.lua('require("luasnip").jump(1)')
        wait_mode1(child, { "i" })
      else
        send(10, "<Tab>")
      end
      send(10, "Ja.")
      eq(follow_state(child), { true, true })
      eq(child.lua_get("_G.notes"), { "Follow on" })
      send(10, "<Esc>")
      wait_mode1(child, { "n" })
    end
  end
end

-- a speaker line, ended and followed by the key and an i in one chunk of typeahead

for _, engine in ipairs({ "builtin", "luasnip" }) do
  T["a speaker line, Esc, the follow key and i in one chunk (" .. engine .. "): the i turns follow off"] = function()
    local open = { config = { snippet_engine = engine } }
    if engine == "luasnip" then
      local dir = luasnip_dir()
      if not dir then
        MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
      end
      open.runtimepath = dir
    end
    local child = open_child(make_clip(LINES), open)
    child.lua([[
      local player = require("hljod.player")
      _G.session = player.get_session_for_buffer(0)
      _G.session.last_time_pos = 0.5
      player.toggle_follow(0)
    ]])
    local send = function(...)
      pcall(child.type_keys, ...)
    end
    put_cursor(child, 2, 28)
    send(10, ",o")
    wait_mode1(child, { "s" })
    if engine == "luasnip" then
      child.lua('require("luasnip").jump(1)')
      wait_mode1(child, { "i" })
    else
      send(10, "<Tab>")
    end
    send(10, "Ja.")
    child.lua("_G.notes = {}")
    child.lua([[vim.api.nvim_input("<Esc>" .. vim.g.maplocalleader .. "fiQ<Esc>")]])
    wait_mode1(child, { "n" })
    eq(follow_state(child), { false, false })
    eq(child.lua_get("_G.notes"), { "Follow on", "Follow off" })
  end
end

-- real ends of typing

local ENDS = {
  { "Esc", { "<Esc>" }, "<Esc>" },
  { "CTRL-C", { "<C-c>" }, "<C-c>" },
  { ":stopinsert", { "<C-o>", ":stopinsert<CR>" }, "<C-o>:stopinsert<CR>" },
}

for _, mode in ipairs({ "i", "R" }) do
  for _, finish in ipairs(ENDS) do
    for _, leave in ipairs({ false, true }) do
      for _, chunked in ipairs({ false, true }) do
        -- (CTRL-C in typeahead is an interrupt that throws away the keys after it: no chunk.)
        if not (chunked and finish[1] == "CTRL-C") then
          T[string.format(
            "%s mode%s, ended with %s%s: the next i turns the follow that was turned on off",
            mode,
            leave and ", after a temporary leave" or "",
            finish[1],
            chunked and " in one chunk with the next i" or ""
          )] = function()
            local child = open_following()
            start_typing(child, mode)
            child.type_keys(10, "<C-o>", ":HljodFollowToggle<CR>")
            wait_mode1(child, { mode })
            eq(follow_state(child), { true, true })
            if leave then
              child.type_keys(10, "<C-o>", ":echo 1<CR>")
              wait_mode1(child, { mode })
            end
            child.type_keys(10, "Z")
            child.lua("_G.notes = {}")
            if chunked then
              child.lua("vim.api.nvim_input(...)", { finish[3] .. "iY<Esc>" })
            else
              child.type_keys(10, unpack(finish[2]))
              wait_mode1(child, { "n" })
              eq(follow_state(child), { true, true })
              child.type_keys(10, "i")
            end
            wait_mode1(child, { "i", "n" })
            child.type_keys(10, "<Esc>")
            wait_mode1(child, { "n" })
            eq(follow_state(child), { false, false })
            eq(child.lua_get("_G.notes"), { "Follow off" })
          end
        end
      end
    end
  end
end

return T

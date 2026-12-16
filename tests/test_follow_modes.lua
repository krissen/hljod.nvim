-- The modes in which follow holds the cursor, as a matrix: every mode(1) value that can be
-- reached with a proofreading buffer current, x follow on and off, x one position event that
-- changes the heard line. The expected cursor is written out. A mode that holds the cursor
-- leaves it where it is, and the first event after the mode is left (even with the heard line
-- unchanged) moves it, when follow is on. Why each mode holds is in `follow.moves_in`.

local eq = MiniTest.expect.equality
local follow = require("hljod.follow")

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local child_helpers = dofile("tests/child.lua")
local helpers = dofile("tests/helpers.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local put_cursor, cursor_of = child_helpers.put_cursor, child_helpers.cursor_of

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

-- Every mode(1) value there is (`:help mode()`), and whether follow moves the cursor in it.
local MODES = {
  n = true, -- the only one
  no = false,
  nov = false,
  noV = false,
  ["no\22"] = false,
  niI = false,
  niR = false,
  niV = false,
  nt = false,
  v = false,
  vs = false,
  V = false,
  Vs = false,
  ["\22"] = false,
  ["\22s"] = false,
  s = false,
  S = false,
  ["\19"] = false,
  i = false,
  ic = false,
  ix = false,
  R = false,
  Rc = false,
  Rx = false,
  Rv = false,
  Rvc = false,
  Rvx = false,
  c = false,
  cr = false,
  cv = false,
  cvr = false,
  r = false,
  rm = false,
  ["r?"] = false,
  ["!"] = false,
  t = false,
  ["something new"] = false,
}

T["moves_in: only plain normal mode"] = function()
  for mode, expected in pairs(MODES) do
    eq(follow.moves_in(mode), expected, { fail_reason = vim.inspect(mode) })
  end
end

-- Modes that can be reached in a child with the proofreading buffer current: keys from normal
-- mode with the cursor on line 2, and the mode(1) that is expected there.
local REACHED = {
  { "n", "", "n" },
  { "i", "i", "i" },
  { "ic", "iT<C-n>", "ic" },
  { "ix", "i<C-x>", "ix" },
  { "R", "R", "R" },
  { "Rv", "gR", "Rv" },
  { "niI", "i<C-o>", "niI" },
  { "niR", "R<C-o>", "niR" },
  { "niV", "gR<C-o>", "niV" },
  { "v", "v", "v" },
  { "V", "V", "V" },
  { "CTRL-V", "<C-v>", "\22" },
  { "vs", "gh<C-o>", "vs" },
  { "Vs", "gH<C-o>", "Vs" },
  { "CTRL-V s", "g<C-h><C-o>", "\22s" },
  { "s", "gh", "s" },
  { "S", "gH", "S" },
  { "CTRL-S", "g<C-h>", "\19" },
  { "no", "d", "no" },
  { "nov", "dv", "nov" },
  { "noV", "dV", "noV" },
  { "no CTRL-V", "d<C-v>", "no\22" },
  { "c (:)", ":", "c" },
  { "c (/)", "/", "c" },
  { "c (?)", "?", "c" },
}

for _, row in ipairs(REACHED) do
  local name, keys, mode = row[1], row[2], row[3]
  for _, on in ipairs({ true, false }) do
    T[string.format(
      "%s (%s), follow %s: the event %s",
      name,
      vim.inspect(mode),
      on and "on" or "off",
      (on and mode == "n") and "moves the cursor" or "leaves the cursor"
    )] = function()
      local child = open_child(make_clip(LINES))
      child.lua(string.format(
        [[
          _G.session = require("hljod.player").get_session_for_buffer(0)
          _G.session.follow_cursor = %s
          -- the heard line is the third
          _G.session.last_time_pos = 10.5
          _G.session.current_lnum = nil
          _G.session.marks_dirty = true
        ]],
        tostring(on)
      ))
      put_cursor(child, 2, 23)
      if keys ~= "" then
        child.api.nvim_input(keys)
      end
      helpers.wait_until(function()
        return child.fn.mode(1) == mode
      end, "mode " .. vim.inspect(mode))
      child.lua('require("hljod.follow").on_time_pos(_G.session)')
      local held = cursor_of(child)
      local moves = on and mode == "n"
      -- Where the cursor is after the event: the heard line (3) or where it was (2).
      eq(held[1], moves and 3 or 2)
      -- Leave the mode. A second event with the heard line unchanged moves the cursor when follow
      -- is on (the first one found a mode that held it), and never when it is off.
      if mode ~= "n" then
        child.api.nvim_input("<Esc><Esc>")
        helpers.wait_until(function()
          return child.fn.mode(1) == "n"
        end, "normal mode")
        -- (An Esc from insert mode leaves the cursor one column back, on the same line.)
        eq(cursor_of(child)[1], 2)
      end
      child.lua('require("hljod.follow").on_time_pos(_G.session)')
      -- Entering insert or replace mode turned follow off (see test_follow_typing.lua), so
      -- nothing is pending for the modes that were entered that way.
      local turned_off = follow.typing(mode) or mode:match("^ni") ~= nil
      eq(cursor_of(child)[1], (on and not turned_off) and 3 or 2)
    end
  end
end

T["an event for another buffer's mode: the proofreading buffer is not current, so the cursor moves"] = function()
  local child = open_child(make_clip(LINES))
  child.lua([[
    _G.session = require("hljod.player").get_session_for_buffer(0)
    _G.session.follow_cursor = true
    _G.session.last_time_pos = 10.5
    _G.session.current_lnum = nil
    _G.session.marks_dirty = true
    vim.cmd("split | enew")
  ]])
  child.api.nvim_input("v")
  helpers.wait_until(function()
    return child.fn.mode(1) == "v"
  end, "visual mode in the other buffer")
  put_cursor(child, 1, 0)
  child.lua('require("hljod.follow").on_time_pos(_G.session)')
  local proof = child.lua_get("vim.fn.win_findbuf(_G.session.bufnr)[1]")
  eq(child.lua_get("vim.api.nvim_win_get_cursor(" .. proof .. ")[1]"), 3)
  child.api.nvim_input("<Esc>")
end

return T

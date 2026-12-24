-- The notice at the end of insert mode for a line that `o`, `i` or `I` wrote: when the label that is
-- left is one the reader does not know, the line is text of the speaker above, and the notice says
-- so with the line number and what to do. Typed into a child Neovim, so the snippet, the field and
-- undo are the real ones. The reading itself (what the reader knows) is in test_speaker_labels.lua.

local eq = MiniTest.expect.equality

local LINES = {
  "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
  "[00:05.00] SPEAKER_01: Tack så mycket.",
  "[00:10.00] SPEAKER_00: Berätta om dig själv.",
}

local child_helpers = dofile("tests/child.lua")
local make_clip, open_child = child_helpers.make_clip, child_helpers.open_child
local lines_of, wait_mode = child_helpers.lines_of, child_helpers.wait_mode
local put_cursor, finish = child_helpers.put_cursor, child_helpers.finish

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

local ENGINES = { "builtin", "luasnip" }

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

--- A child with the engine set up. LuaSnip leaves E490 in v:errmsg, which type_keys reports after
--- the keys are sent; for it the keys are typed with pcall.
local function child_for(engine, lines, opts)
  local open = { config = { snippet_engine = engine } }
  if engine == "luasnip" then
    local dir = luasnip_dir()
    if not dir then
      MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
    end
    open.runtimepath = dir
  end
  local child = open_child(make_clip(lines or LINES, opts), open)
  local keys = child.type_keys
  if engine == "luasnip" then
    child.type_keys = function(...)
      pcall(keys, ...)
    end
  end
  -- The jump to the next field: <Tab> is the built-in snippets' own key; LuaSnip has none here.
  child.jump = function()
    if engine == "luasnip" then
      child.lua('require("luasnip").jump(1)')
      wait_mode(child, "i")
    else
      keys("<Tab>")
    end
  end
  -- <C-u> until nothing is left before the cursor (where the first one stops depends on where
  -- the engine started the insert).
  child.clear_before_cursor = function()
    for _ = 1, 3 do
      if child.fn.col(".") == 1 then
        return
      end
      keys("<C-u>")
    end
  end
  return child
end

local function notes(child)
  return child.lua_get("_G.notes")
end

for _, engine in ipairs(ENGINES) do
  -- a name nobody knows

  T["o, " .. engine .. ": a name typed over the number is text of the speaker above, with a notice"] = function()
    local child = child_for(engine)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.type_keys("Zed")
    child.jump()
    child.type_keys("Mm.")
    eq(notes(child), {})
    finish(child)
    eq(lines_of(child)[2], "SPEAKER_Zed: Mm.")
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], "line 2"), true, { fail_reason = got[1] })
    eq(contains(got[1], '"SPEAKER_Zed"'), true, { fail_reason = got[1] })
    eq(contains(got[1], "text of the speaker above"), true, { fail_reason = got[1] })
    eq(contains(got[1], "SPEAKER_nn"), true, { fail_reason = got[1] })
    eq(contains(got[1], '"speakers" in corrections.json'), true, { fail_reason = got[1] })
  end

  T["o, " .. engine .. ": a bare name that nobody knows"] = function()
    local child = child_for(engine)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    -- <C-u> clears the line before the cursor, the label included.
    child.jump()
    child.clear_before_cursor()
    child.type_keys("Zed: Mm.")
    finish(child)
    eq(lines_of(child)[2], "Zed: Mm.")
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], 'line 2: "Zed" is not a speaker the reader knows'), true, { fail_reason = got[1] })
  end

  T["i, " .. engine .. ": the same for a split"] = function()
    local child = child_for(engine)
    put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej och välkommen. ")
    child.type_keys(",I")
    wait_mode(child, "s")
    child.type_keys("Zed")
    child.jump()
    finish(child)
    eq(lines_of(child)[2], "SPEAKER_Zed: Jag heter Anna.")
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], "line 2"), true, { fail_reason = got[1] })
  end

  -- a label whose colon or space was removed

  T["o, " .. engine .. ": the space removed, then the colon"] = function()
    local child = child_for(engine)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.jump()
    child.type_keys("<BS>", "Mm.")
    finish(child)
    eq(lines_of(child)[2], "SPEAKER_01:Mm.")
    local got = notes(child)
    eq(#got, 1)
    eq(contains(got[1], "line 2 does not start with a speaker label"), true, { fail_reason = got[1] })
    eq(contains(got[1], "Start the line with SPEAKER_nn"), true, { fail_reason = got[1] })
    -- The colon too.
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.jump()
    child.type_keys("<BS>", "<BS>", "Mm.")
    finish(child)
    eq(lines_of(child)[2], "SPEAKER_01Mm.")
    eq(#notes(child), 2)
  end

  -- what gives no notice

  T["o, " .. engine .. ": a label the reader knows gives no notice"] = function()
    local child = child_for(engine)
    -- The suggestion kept, and a SPEAKER_nn typed over the number.
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.jump()
    child.type_keys("Mm.")
    finish(child)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.type_keys("7")
    child.jump()
    child.type_keys("Ja.")
    finish(child)
    eq({ lines_of(child)[2], lines_of(child)[3] }, { "SPEAKER_07: Ja.", "SPEAKER_01: Mm." })
    eq(notes(child), {})
  end

  T["o, " .. engine .. ": a name of the clip gives no notice, in the transcript or in corrections.json"] = function()
    local child = child_for(engine, {
      "[00:00.00] SPEAKER_00: Hej och välkommen. Jag heter Anna.",
      "[00:05.00] SPEAKER_00: Tack så mycket.",
    }, {
      machine = { { 0, "Hej och välkommen. Jag heter Anna." }, { 5, "Tack så mycket.", "Eva" } },
      corrections = { speakers = { Zed = "Zed" } },
    })
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    -- The suggestion is Eva (the transcript's), a name over it Zed (corrections.json's).
    eq(lines_of(child)[2], "Eva: ")
    child.jump()
    child.type_keys("Mm.")
    finish(child)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.jump()
    child.clear_before_cursor()
    child.type_keys("Zed: Mm.")
    finish(child)
    eq(notes(child), {})
  end
end

T["o: the empty reply, SPEAKER_01 with nothing after it, gives no notice and the save reports it"] = function()
  local child = open_child(make_clip(LINES), { config = { save_warnings = "messages" } })
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_01: ")
  eq(notes(child), {})
  child.cmd("write")
  local got = notes(child)
  local seen = false
  for _, note in ipairs(got) do
    if note:find("line 2 has an empty speaker label", 1, true) then
      seen = true
    end
  end
  eq(seen, true, { fail_reason = vim.inspect(got) })
end

T["o: the line undone or deleted before insert mode is left gives no notice"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.", "<C-o>dd")
  finish(child)
  eq(lines_of(child), LINES)
  eq(notes(child), {})
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.", "<C-o>u")
  finish(child)
  eq(lines_of(child), LINES)
  eq(notes(child), {})
end

T["a line the keys did not write gives no notice"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("2G", "A", " Zed: x", "<Esc>")
  child.type_keys("o", "Zed: Mm.", "<Esc>")
  eq(lines_of(child)[3], "Zed: Mm.")
  eq(notes(child), {})
  -- Nor one of a later insert after the key's own is finished.
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("<Tab>", "Mm.")
  finish(child)
  child.type_keys("G", "o", "Zed: Nej.", "<Esc>")
  eq(notes(child), {})
end

T["o: the line is followed when lines are typed above and below it"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.")
  -- Two lines above the written one (it is line 4 then), one below it.
  child.type_keys("<C-o>gg", "<CR><CR>")
  child.type_keys("<C-o>G", "<CR>", "x")
  finish(child)
  eq(lines_of(child)[4], "SPEAKER_Zed: Mm.")
  local got = notes(child)
  eq(#got, 1)
  eq(contains(got[1], "line 4"), true, { fail_reason = got[1] })
end

T["o: the notice comes once, when insert mode is left, not while the line is written"] = function()
  local child = open_child(make_clip(LINES))
  child.type_keys("1G", ",o")
  wait_mode(child, "s")
  child.type_keys("Zed", "<Tab>", "Mm.", " Och mer.")
  eq(notes(child), {})
  finish(child)
  eq(#notes(child), 1)
  -- Leaving insert mode again later says nothing more.
  child.type_keys("A", "!", "<Esc>")
  eq(#notes(child), 1)
end

-- Emptying the number (hljod.nvim#67)
--
-- <BS> and <Del> in the selected number used to leave for normal mode at once, so the next keys
-- ran as commands and the notice came before the text was written. They empty the number and stay
-- in insert mode; and a line that is still read as text of the speaker above gets its notice again
-- when insert mode is left on it a second time.

local JAG = #"[00:00.00] SPEAKER_00: Hej och välkommen. "

local function problems(child)
  local out = {}
  for _, note in ipairs(notes(child)) do
    if contains(note, "is not a speaker the reader knows") then
      out[#out + 1] = note
    end
  end
  return out
end

local STARTS = {
  {
    name = "o",
    row = 2,
    start = function(child)
      child.type_keys("1G", ",o")
    end,
  },
  {
    name = "i",
    row = 2,
    start = function(child)
      put_cursor(child, 1, JAG)
      child.type_keys(",i")
    end,
  },
  {
    name = "I",
    row = 2,
    start = function(child)
      put_cursor(child, 1, JAG)
      child.type_keys(",I")
    end,
  },
}

local EMPTYING = {
  { name = "<BS>", keys = { "<BS>" } },
  { name = "<Del>", keys = { "<Del>" } },
  { name = "<C-h>", keys = { "<C-h>" } },
  { name = "a digit typed and deleted", keys = { "7", "<BS>" } },
}

for _, engine in ipairs(ENGINES) do
  for _, start in ipairs(STARTS) do
    for _, emptying in ipairs(EMPTYING) do
      local title = start.name .. ", " .. engine .. ", " .. emptying.name .. ": "

      T[title .. "insert mode stays, the notice comes once the text is written"] = function()
        local child = child_for(engine)
        start.start(child)
        wait_mode(child, "s")
        for _, key in ipairs(emptying.keys) do
          child.type_keys(key)
        end
        eq(child.fn.mode(), "i")
        eq(lines_of(child)[start.row]:sub(1, #"SPEAKER_: "), "SPEAKER_: ")
        eq(problems(child), {})
        child.jump()
        child.type_keys("Mm.")
        finish(child)
        eq(lines_of(child)[start.row]:sub(1, #"SPEAKER_: Mm."), "SPEAKER_: Mm.")
        eq(#problems(child), 1)
        eq(contains(problems(child)[1], "line " .. start.row), true)
        -- Written to again later and still wrong: the notice is given again.
        put_cursor(child, start.row, 0)
        child.type_keys("A", "!")
        finish(child)
        eq(#problems(child), 2)
      end

      T[title .. "left at once, the notice comes at <Esc>"] = function()
        local child = child_for(engine)
        start.start(child)
        wait_mode(child, "s")
        for _, key in ipairs(emptying.keys) do
          child.type_keys(key)
        end
        eq(child.fn.mode(), "i")
        finish(child)
        eq(#problems(child), 1)
      end
    end
  end

  T["o, " .. engine .. ": no mapping of ours is left, and the user's own select-mode mappings come back"] = function()
    local child = child_for(engine)
    child.lua([[
      vim.keymap.set("s", "<Del>", "<Cmd>let g:mine = 1<CR>", { buffer = 0 })
      vim.keymap.set("s", "<C-h>", "<Cmd>let g:global = 1<CR>")
    ]])
    local function rhs(lhs)
      return child.lua_get(string.format("vim.fn.maparg(%q, 's', false, true).rhs or ''", lhs))
    end
    eq(rhs("<BS>"), "")
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    eq(rhs("<BS>") ~= "", true)
    child.type_keys("<BS>")
    finish(child)
    eq(rhs("<BS>"), "")
    eq(rhs("<Del>"), "<Cmd>let g:mine = 1<CR>")
    eq(rhs("<C-h>"), "<Cmd>let g:global = 1<CR>")
    eq(child.lua_get("vim.fn.maparg('<C-h>', 's', false, true).buffer"), 0)
  end

  T["o, " .. engine .. ": a mapping put on the key while the number is selected is not taken away"] = function()
    local child = child_for(engine)
    local function rhs(lhs)
      return child.lua_get(string.format("vim.fn.maparg(%q, 's', false, true).rhs or ''", lhs))
    end
    child.lua([[vim.keymap.set("s", "<Del>", "<Cmd>let g:before = 1<CR>", { buffer = 0 })]])
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    -- another plugin or the user maps over ours now
    child.lua([[vim.keymap.set("s", "<BS>", "<Cmd>let g:later = 1<CR>", { buffer = 0 })]])
    child.lua([[vim.keymap.set("s", "<Del>", "<Cmd>let g:later = 2<CR>", { buffer = 0 })]])
    child.type_keys("7")
    finish(child)
    eq(rhs("<BS>"), "<Cmd>let g:later = 1<CR>")
    -- theirs on a key that had a mapping before: the older one does not come back over it
    eq(rhs("<Del>"), "<Cmd>let g:later = 2<CR>")
  end
end

-- What ends the watch of an unfinished label and what keeps it silent (hljod.nvim#68)
--
-- The line `SPEAKER_: Mm.` got its notice and is watched. The notice comes again only when insert
-- mode is left with the cursor on that line (the line the mark follows, wherever it has moved to),
-- and only while the label is still not finished: a name that was chosen gets one more notice and
-- the watch ends. Every cell is the number of notices that insert mode left in that place gives,
-- after the line was brought into the state of the row.

local WATCHED_STATES = {
  { name = "left unfinished", set = function(_) end, on = 1, elsewhere = 0, away = 0 },
  {
    name = "mended",
    set = function(child)
      child.fn.setline(2, "SPEAKER_01: Mm.")
    end,
    on = 0,
    elsewhere = 0,
    away = 0,
  },
  {
    name = "made blank",
    set = function(child)
      child.fn.setline(2, "")
    end,
    on = 0,
    elsewhere = 0,
    away = 0,
  },
  {
    name = "deleted",
    set = function(child)
      child.api.nvim_buf_set_lines(0, 1, 2, false, {})
    end,
    on = 0,
    elsewhere = 0,
    away = 0,
  },
  {
    name = "given a name",
    set = function(child)
      child.fn.setline(2, "Zed: Mm.")
    end,
    on = 1,
    elsewhere = 0,
    away = 0,
  },
  {
    name = "given a known label",
    set = function(child)
      child.fn.setline(2, "SPEAKER_00: Mm.")
    end,
    on = 0,
    elsewhere = 0,
    away = 0,
  },
  {
    name = "undone",
    set = function(child)
      child.type_keys("u")
    end,
    on = 0,
    elsewhere = 0,
    away = 0,
  },
}

--- Insert mode left once on a line, with a character typed when `typed` is given; the number of
--- notices it gave.
local function append_on(child, row, typed)
  local before = #notes(child)
  put_cursor(child, row, 0)
  child.type_keys("A")
  if typed then
    child.type_keys(typed)
  end
  finish(child)
  return #notes(child) - before
end

for _, engine in ipairs(ENGINES) do
  for _, state in ipairs(WATCHED_STATES) do
    local function watched_line()
      local child = child_for(engine)
      child.type_keys("1G", ",o")
      wait_mode(child, "s")
      child.type_keys("<BS>")
      child.jump()
      child.type_keys("Mm.")
      finish(child)
      eq(lines_of(child)[2], "SPEAKER_: Mm.")
      eq(#notes(child), 1)
      state.set(child)
      return child
    end

    T["watch, " .. engine .. ", " .. state.name .. ": insert mode left on the line"] = function()
      eq(append_on(watched_line(), 2), state.on)
    end

    T["watch, " .. engine .. ", " .. state.name .. ": insert mode left on another line"] = function()
      eq(append_on(watched_line(), 1, "!"), state.elsewhere)
    end

    T["watch, " .. engine .. ", " .. state.name .. ": insert mode left in another buffer and back"] = function()
      local child = watched_line()
      child.o.hidden = true
      child.cmd("enew")
      child.type_keys("A", "x")
      finish(child)
      child.cmd("buffer #")
      eq(append_on(child, 2), state.away)
    end
  end

  T["watch, " .. engine .. ": a name gets one more notice and then none"] = function()
    local child = child_for(engine)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.type_keys("<BS>")
    child.jump()
    child.type_keys("Mm.")
    finish(child)
    child.fn.setline(2, "Zed: Mm.")
    eq(append_on(child, 2), 1)
    eq(append_on(child, 2), 0)
  end

  T["watch, " .. engine .. ": an insert that began on the line and ended on another gives no notice"] = function()
    local child = child_for(engine)
    child.type_keys("1G", ",o")
    wait_mode(child, "s")
    child.type_keys("<BS>")
    child.jump()
    child.type_keys("Mm.")
    finish(child)
    local before = #notes(child)
    put_cursor(child, 2, 0)
    child.type_keys("A", "!", "<Down>")
    finish(child)
    eq(#notes(child) - before, 0)
    -- The line is still watched: leaving insert mode on it later gives the notice.
    eq(append_on(child, 2), 1)
  end
end

return T

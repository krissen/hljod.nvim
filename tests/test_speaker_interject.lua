-- The interjection (`i`): a reply of the other speaker put in at the cursor word, the rest of the
-- line keeping its speaker. Typed into a child Neovim with both snippet engines, so the three
-- stops, the jump between them, undo and the segment table are the real ones. The invariant
-- matrices that cover it with `o` and `I` are in test_speaker_lines.lua, test_speaker_labels.lua
-- and test_speaker_save.lua.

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

--- A child for the engine with its own key function and jump: LuaSnip leaves E490 in v:errmsg,
--- which type_keys reports after the keys have been sent, so its keys go through pcall.
local function child_for(engine, lines, opts)
  local open = { config = { snippet_engine = engine } }
  if engine == "luasnip" then
    local dir = luasnip_dir()
    if not dir then
      MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
    end
    open.runtimepath = dir
  end
  local child = open_child(make_clip(lines, opts), open)
  local type_keys = child.type_keys
  child.keys = function(...)
    pcall(type_keys, ...)
  end
  child.jump = function()
    if engine == "luasnip" then
      child.lua('require("luasnip").jump(1)')
      wait_mode(child, "i")
    else
      type_keys("<Tab>")
    end
  end
  return child
end

local TURN = {
  "[00:00.00] SPEAKER_00: Hej.",
  "[00:10.00] SPEAKER_01: bla bla bla",
  "[00:20.00] SPEAKER_00: Tack.",
}

local function notes(child)
  return child.lua_get("_G.notes")
end

for _, engine in ipairs({ "builtin", "luasnip" }) do
  T["the example of the issue: three stops, a complete result at the second (" .. engine .. ")"] = function()
    local child = child_for(engine, TURN)
    put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
    child.keys(",i")
    wait_mode(child, "s")
    eq(lines_of(child), {
      TURN[1],
      "[00:10.00] SPEAKER_01: bla",
      "SPEAKER_00: ",
      "SPEAKER_01: bla bla",
      TURN[3],
    })
    -- The first stop is the number of the middle label, which is selected.
    eq(child.fn.mode(), "s")
    child.jump()
    eq({ child.fn.mode(), cursor_of(child) }, { "i", { 3, #"SPEAKER_00: " } })
    child.keys("mm")
    -- The reply is complete the moment insert mode is left at the second stop.
    finish(child)
    eq(lines_of(child)[3], "SPEAKER_00: mm")
    eq(lines_of(child)[4], "SPEAKER_01: bla bla")
    eq(notes(child), {})
    -- One u restores the line.
    child.keys("u")
    eq(lines_of(child), TURN)
  end

  T["the third stop is after the colon of the third line (" .. engine .. ")"] = function()
    local child = child_for(engine, TURN)
    put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
    child.keys(",i")
    wait_mode(child, "s")
    child.jump()
    child.keys("mm")
    child.jump()
    eq({ child.fn.mode(), cursor_of(child) }, { "i", { 4, #"SPEAKER_01: " } })
    child.keys("(sic) ")
    finish(child)
    eq(lines_of(child)[4], "SPEAKER_01: (sic) bla bla")
    child.keys("u")
    eq(lines_of(child), TURN)
  end

  T["a changed number in the middle label leaves the label of the third line (" .. engine .. ")"] = function()
    local lines = {
      "[00:00.00] SPEAKER_00: Hej.",
      "[00:05.00] SPEAKER_02: Ja.",
      "[00:10.00] SPEAKER_01: bla bla bla",
    }
    local child = child_for(engine, lines)
    put_cursor(child, 3, #"[00:10.00] SPEAKER_01: bla ")
    child.keys(",i")
    wait_mode(child, "s")
    -- The suggestion is the one who spoke before; 2 is typed over its number.
    eq(lines_of(child)[4], "SPEAKER_02: ")
    child.keys("0")
    child.jump()
    child.keys("mm")
    finish(child)
    eq(lines_of(child)[4], "SPEAKER_00: mm")
    eq(lines_of(child)[5], "SPEAKER_01: bla bla")
    child.keys("u")
    eq(lines_of(child), lines)
  end

  T["a number typed over the field of the middle label is padded as for the other keys (" .. engine .. ")"] = function()
    local child = child_for(engine, TURN)
    put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
    child.keys(",i")
    wait_mode(child, "s")
    child.keys("3")
    child.jump()
    child.keys("mm")
    finish(child)
    eq(lines_of(child)[3], "SPEAKER_03: mm")
    eq(lines_of(child)[4], "SPEAKER_01: bla bla")
  end
end

T["the segment table and the revised srt read the three lines as three speakers"] = function()
  local child = child_for("builtin", TURN)
  put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
  child.keys(",i")
  wait_mode(child, "s")
  child.jump()
  child.keys("mm")
  finish(child)
  local parts = child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local out = {}
    for _, part in ipairs(session.segments[2].parts) do
      out[#out + 1] = { part.speaker, part.text }
    end
    return out
  end)()]])
  eq(parts, { { "SPEAKER_01", "bla" }, { "SPEAKER_00", "mm" }, { "SPEAKER_01", "bla bla" } })
end

T["a name typed over the number that the reader does not know gets the notice, for the reply line"] = function()
  local child = child_for("builtin", TURN)
  put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
  child.keys(",i")
  wait_mode(child, "s")
  child.keys("Zed")
  child.jump()
  child.keys("mm")
  finish(child)
  eq(lines_of(child)[3], "SPEAKER_Zed: mm")
  local got = notes(child)
  eq(#got, 1)
  eq(
    got[1]:find("line 3:", 1, true) ~= nil and got[1]:find("SPEAKER_Zed", 1, true) ~= nil,
    true,
    { fail_reason = got[1] }
  )
end

T["an interjection left empty is an empty label, and the save says so"] = function()
  local child = child_for("builtin", TURN)
  put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
  child.keys(",i")
  wait_mode(child, "s")
  finish(child)
  eq(lines_of(child)[3], "SPEAKER_00: ")
  child.cmd("silent write")
  local found = child.lua_get("vim.tbl_map(function(d) return { d.lnum + 1, d.code } end, vim.diagnostic.get(0))")
  eq(found, { { 3, "empty_label" } })
end

T["a speaker of the cursor line that is only a guess is not written on the moved text"] = function()
  -- A timestamped line without a label and no transcript: its speaker is the one before it.
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] bla bla bla" }
  local child = child_for("builtin", lines)
  put_cursor(child, 2, #"[00:10.00] bla ")
  child.keys(",i")
  wait_mode(child, "s")
  eq(lines_of(child), { lines[1], "[00:10.00] bla", "SPEAKER_01: ", "bla bla" })
  local said = table.concat(notes(child), "\n")
  eq(said:find("line 4, the text after the reply, has no speaker label", 1, true) ~= nil, true, { fail_reason = said })
  -- The last stop is at the start of the third line, where the label can be written.
  child.jump()
  child.keys("mm")
  child.jump()
  eq(cursor_of(child), { 4, 0 })
  child.keys("SPEAKER_00: ")
  finish(child)
  eq(lines_of(child), { lines[1], "[00:10.00] bla", "SPEAKER_01: mm", "SPEAKER_00: bla bla" })
  child.keys("u")
  eq(lines_of(child), lines)
end

T["the transcript's speaker for the cursor line is written on the moved text"] = function()
  local lines = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] bla bla bla" }
  local child = child_for("builtin", lines, { machine = { { 0, "Hej." }, { 10, "bla bla bla", "SPEAKER_01" } } })
  put_cursor(child, 2, #"[00:10.00] bla ")
  child.keys(",i")
  wait_mode(child, "s")
  eq(lines_of(child), { lines[1], "[00:10.00] bla", "SPEAKER_00: ", "SPEAKER_01: bla bla" })
  eq(notes(child), {})
  finish(child)
end

T["refused where there is nothing to cut, with a notice and no change"] = function()
  for _, case in ipairs({
    { 0, "timestamp or the label" },
    { #"[00:10.00] SPEAKER_01: ", "first word" },
    { #TURN[2] - 1, nil },
  }) do
    local child = child_for("builtin", TURN)
    put_cursor(child, 2, case[1])
    child.keys(",i")
    if case[2] then
      eq(child.fn.mode(), "n")
      eq(lines_of(child), TURN)
      local got = notes(child)
      eq(#got, 1)
      eq(got[1]:find(case[2], 1, true) ~= nil, true, { fail_reason = got[1] })
    else
      -- The last word is cut off by itself.
      wait_mode(child, "s")
      eq(lines_of(child)[4], "SPEAKER_01: bla")
      finish(child)
    end
  end
end

T["the command does the same as the key, and a macro is refused"] = function()
  local child = child_for("builtin", TURN)
  put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
  child.type_keys(":HljodSpeakerInterject<CR>")
  wait_mode(child, "s")
  eq(#lines_of(child), 5)
  finish(child)
  child.keys("u")
  eq(lines_of(child), TURN)
  child.lua([[vim.fn.setreg("q", vim.keycode(",i<Tab>Mm.<Esc>"))]])
  put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
  pcall(child.type_keys, "@q")
  eq(lines_of(child), TURN)
  eq(child.fn.mode(), "n")
  local messages = child.lua_get('vim.fn.execute("messages")')
  eq(messages:find("do not work in a macro", 1, true) ~= nil, true, { fail_reason = messages })
end

-- After the line is finished the snippet is over: a <Tab> of the user's own mapping (jump when a
-- snippet is jumpable, else a plain <Tab>) must not jump to the stops of the finished line.

--- The mapping that completion setups use: a jump when there is a snippet to jump in, else a Tab.
local function map_user_tab(child, engine)
  if engine == "luasnip" then
    child.lua([[
      local ls = require("luasnip")
      vim.keymap.set({ "i", "s" }, "<Tab>", function()
        if ls.locally_jumpable(1) then
          ls.jump(1)
        else
          vim.api.nvim_feedkeys(vim.keycode("<Tab>"), "n", false)
        end
      end)
      vim.keymap.set({ "i", "s" }, "<S-Tab>", function()
        if ls.locally_jumpable(-1) then
          ls.jump(-1)
        end
      end)
    ]])
  else
    child.lua([[
      vim.keymap.set({ "i", "s" }, "<Tab>", function()
        if vim.snippet.active({ direction = 1 }) then
          vim.snippet.jump(1)
        else
          vim.api.nvim_feedkeys(vim.keycode("<Tab>"), "n", false)
        end
      end)
      vim.keymap.set({ "i", "s" }, "<S-Tab>", function()
        if vim.snippet.active({ direction = -1 }) then
          vim.snippet.jump(-1)
        end
      end)
    ]])
  end
end

for _, engine in ipairs({ "builtin", "luasnip" }) do
  for _, key in ipairs({ ",i", ",I", ",o" }) do
    T["a Tab of the user's own after the line is finished does not jump into it, " .. key .. " (" .. engine .. ")"] = function()
      local child = child_for(engine, TURN)
      map_user_tab(child, engine)
      put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
      child.keys(key)
      wait_mode(child, "s")
      child.jump()
      child.keys("mm")
      finish(child)
      local finished = lines_of(child)
      -- A, Tab, X on the line that was written, and on the line after it: X ends the line, with
      -- the Tab before it, and no line was added.
      for _, row in ipairs({ 3, 4 }) do
        local before = lines_of(child)[row]
        put_cursor(child, row, 0)
        child.keys("A<Tab>X<Esc>")
        local after = lines_of(child)[row]
        eq(after:sub(1, #before), before, { fail_reason = after })
        eq(after:sub(#before + 1):match("^%s*X$") ~= nil, true, { fail_reason = after })
        eq(#lines_of(child), #finished)
      end
      -- After an undo as well.
      child.keys("uuu")
      eq(lines_of(child), TURN)
      put_cursor(child, 2, 0)
      child.keys("A<Tab>X<Esc>")
      eq(lines_of(child)[2]:sub(#TURN[2] + 1):match("^%s*X$") ~= nil, true, { fail_reason = lines_of(child)[2] })
    end
  end

  T["a save at the second stop leaves typing and the jump to the third (" .. engine .. ")"] = function()
    local child = child_for(engine, TURN)
    put_cursor(child, 2, #"[00:10.00] SPEAKER_01: bla ")
    child.keys(",i")
    wait_mode(child, "s")
    child.jump()
    child.keys("mm")
    child.keys("<C-o>:write<CR>")
    child.keys("nn")
    eq(lines_of(child)[3], "SPEAKER_00: mmnn")
    child.jump()
    child.keys("X")
    finish(child)
    eq(lines_of(child)[3], "SPEAKER_00: mmnn")
    eq(lines_of(child)[4], "SPEAKER_01: Xbla bla")
    child.keys("u")
    eq(lines_of(child), TURN)
  end
end

-- A label typed on the third line after a guess is settled and judged like the one on the reply line.

local GUESS = { "[00:00.00] SPEAKER_00: Hej.", "[00:10.00] bla bla bla" }

for _, engine in ipairs({ "builtin", "luasnip" }) do
  local function guess_to_third(child)
    put_cursor(child, 2, #"[00:10.00] bla ")
    child.keys(",i")
    wait_mode(child, "s")
    child.jump()
    child.keys("mm")
    child.jump()
    child.lua("_G.notes = {}")
  end

  T["a label typed on the third line is written with the width of the clip's labels (" .. engine .. ")"] = function()
    local child = child_for(engine, GUESS)
    guess_to_third(child)
    child.keys("SPEAKER_0: ")
    finish(child)
    eq(lines_of(child)[4], "SPEAKER_00: bla bla")
    eq(notes(child), {})
    child.keys("u")
    eq(lines_of(child), GUESS)
  end

  T["a label typed on the third line that the reader does not know gets the notice (" .. engine .. ")"] = function()
    local child = child_for(engine, GUESS)
    guess_to_third(child)
    child.keys("Zed: ")
    finish(child)
    eq(lines_of(child)[4], "Zed: bla bla")
    local got = notes(child)
    eq(#got, 1)
    eq(got[1]:find("line 4:", 1, true) ~= nil and got[1]:find("Zed", 1, true) ~= nil, true, { fail_reason = got[1] })
  end

  T["the third line left as it is gives no second notice (" .. engine .. ")"] = function()
    local child = child_for(engine, GUESS)
    guess_to_third(child)
    finish(child)
    eq(lines_of(child)[4], "bla bla")
    eq(notes(child), {})
  end
end

return T

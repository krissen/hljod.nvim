-- A save while a speaker line is being written (`<C-o>:w`, an autosave, `<C-o>:wq`): the file on
-- disk and the revised srt have the label with the width the clip's labels have, typing can go on
-- after the save, insert mode being left changes nothing a second time, and one `u` restores the
-- buffer. Typed into a child Neovim, with both engines.

local eq = MiniTest.expect.equality

local TWO = {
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

--- A child for the engine; `jump()` goes to the text after the label, and keys are typed with
--- pcall for LuaSnip (it leaves E490 in v:errmsg, which type_keys reports).
local function child_for(engine, stem)
  local open = { config = { snippet_engine = engine, save_warnings = "messages" } }
  if engine == "luasnip" then
    local dir = luasnip_dir()
    if not dir then
      MiniTest.skip("LuaSnip not found (set HLJOD_LUASNIP to its checkout)")
    end
    open.runtimepath = dir
  end
  local child = open_child(stem, open)
  local keys = child.type_keys
  child.keys = function(...)
    pcall(keys, ...)
  end
  child.jump = function()
    if engine == "luasnip" then
      child.lua('require("luasnip").jump(1)')
      wait_mode(child, "i")
    else
      keys("<Tab>")
    end
  end
  return child
end

local function srt_path(child)
  return child.lua_get('require("hljod.player").get_session_for_buffer(0).revised_srt')
end

local function srt_of(path)
  return table.concat(vim.fn.readfile(path), "\n")
end

local function start(child, action)
  if action == "o" then
    put_cursor(child, 1, 0)
    child.keys(",o")
  else
    put_cursor(child, 1, #"[00:00.00] SPEAKER_00: Hej och välkommen. ")
    child.keys("," .. action)
  end
  wait_mode(child, "s")
  child.keys("1")
end

--- The finished buffer for a key and what is typed after the label.
local function finished(action, typed)
  if action == "o" then
    return { TWO[1], "SPEAKER_01: " .. typed, TWO[2], TWO[3] }
  end
  if action == "i" then
    return {
      "[00:00.00] SPEAKER_00: Hej och välkommen.",
      "SPEAKER_01: " .. typed,
      "SPEAKER_00: Jag heter Anna.",
      TWO[2],
      TWO[3],
    }
  end
  return {
    "[00:00.00] SPEAKER_00: Hej och välkommen.",
    "SPEAKER_01: " .. typed .. "Jag heter Anna.",
    TWO[2],
    TWO[3],
  }
end

local function disk_lines(stem)
  return vim.fn.readfile(stem .. "_proof.txt")
end

for _, engine in ipairs({ "builtin", "luasnip" }) do
  for _, action in ipairs({ "o", "I", "i" }) do
    for _, how in ipairs({ "<C-o>:w", "an autosave" }) do
      T[string.format("save: %s, %s, %s", how, action, engine)] = function()
        local stem = make_clip(TWO)
        local child = child_for(engine, stem)
        local srt = srt_path(child)
        start(child, action)
        child.jump()
        if how == "<C-o>:w" then
          child.keys("<C-o>:write<CR>")
        else
          child.cmd("silent write")
        end
        -- On disk, in the srt and in the buffer, the label has the width of the clip's labels.
        eq(disk_lines(stem)[2]:match("^[^:]+"), "SPEAKER_01")
        eq(srt_of(srt):find("[SPEAKER_01]: ", 1, true) ~= nil, true)
        eq(lines_of(child)[2]:match("^[^:]+"), "SPEAKER_01")
        -- Typing goes on at the right place and insert mode is left without a second change.
        local before_leave = vim.deepcopy(lines_of(child))
        local typed = action ~= "I" and "Mm." or ""
        if typed ~= "" then
          child.keys(typed)
        end
        finish(child)
        eq(lines_of(child), finished(action, typed))
        -- The save of a reply that has no text yet says so (an empty speaker label); nothing else is
        -- said, and nothing twice.
        local notes = child.lua_get("_G.notes")
        eq(#notes, action ~= "I" and 1 or 0, { fail_reason = vim.inspect(notes) })
        if action ~= "I" then
          eq(notes[1]:find("empty speaker label", 1, true) ~= nil, true)
        end
        eq(#before_leave, action == "i" and 5 or 4)
        -- One u restores the buffer: the undo steps are the whole key, however many saves came.
        child.keys("u")
        eq(lines_of(child), TWO)
      end
    end

    T[string.format("save: <C-o>:wq, %s, %s", action, engine)] = function()
      local stem = make_clip(TWO)
      local child = child_for(engine, stem)
      local srt = srt_path(child)
      start(child, action)
      child.jump()
      child.keys("<C-o>:wq<CR>")
      vim.wait(1000, function()
        return child.fn == nil
      end)
      eq(disk_lines(stem)[2]:match("^[^:]+"), "SPEAKER_01")
      eq(srt_of(srt):find("[SPEAKER_01]: ", 1, true) ~= nil, true)
    end
  end
end

T["save: to another file name has the normalised label too, and :wall from the buffer"] = function()
  local stem = make_clip(TWO)
  local child = child_for("builtin", stem)
  start(child, "o")
  child.jump()
  local other = stem .. "_copy.txt"
  child.cmd("silent write " .. vim.fn.fnameescape(other))
  eq(vim.fn.readfile(other)[2]:match("^[^:]+"), "SPEAKER_01")
  child.cmd("silent wall")
  eq(vim.fn.readfile(stem .. "_proof.txt")[2]:match("^[^:]+"), "SPEAKER_01")
  child.keys("Mm.")
  finish(child)
  eq(lines_of(child)[2], "SPEAKER_01: Mm.")
end

-- Every way to save and leave, with the cursor in the number and after <Tab>. The invariant: when
-- the buffer is left or closed, or insert mode was left before the save (a mapping with <Esc>,
-- a command run through <C-o>), the file has the number as the clip writes it. Only a save that
-- fires while insert mode really is on (an autosave) with the cursor still in the number writes it
-- as typed: the number may get another digit. Real mappings are used for the <Esc> flows.

local FLOWS = {
  { name = "<Esc>:w<CR> in a mapping", keys = "<C-s>", quits = false, insert_after = false },
  { name = "<Esc>:wq<CR> in a mapping", keys = "<C-q>", quits = true },
  { name = "<C-o>:w", keys = "<C-o>:write<CR>", quits = false, insert_after = true },
  { name = "<C-o>:wq", keys = "<C-o>:wq<CR>", quits = true },
  { name = "<C-o>ZZ", keys = "<C-o>ZZ", quits = true },
  { name = "an autosave in insert mode", autosave = true, quits = false, insert_after = true },
}

for _, engine in ipairs({ "builtin", "luasnip" }) do
  for _, action in ipairs({ "o", "I", "i" }) do
    for _, where in ipairs({ "cursor in the number", "after Tab" }) do
      for _, flow in ipairs(FLOWS) do
        T[string.format("flows: %s, %s, %s, %s", flow.name, where, action, engine)] = function()
          local stem = make_clip(TWO)
          local child = child_for(engine, stem)
          child.cmd("inoremap <C-s> <Esc>:write<CR>")
          child.cmd("inoremap <C-q> <Esc>:wq<CR>")
          local srt = srt_path(child)
          start(child, action)
          if where == "after Tab" then
            child.jump()
          end
          if flow.autosave then
            child.cmd("silent write")
          else
            child.keys(flow.keys)
          end
          local settled = not (flow.autosave and where == "cursor in the number")
          local want = settled and "SPEAKER_01" or "SPEAKER_1"
          eq(disk_lines(stem)[2]:match("^[^:]+"), want, { fail_reason = "the file" })
          -- A split's text is in the srt under its label; an empty reply has no text there at all.
          if action == "I" then
            eq(srt_of(srt):find("[" .. want .. "]: Jag heter Anna.", 1, true) ~= nil, true, { fail_reason = "the srt" })
          else
            eq(srt_of(srt):find("[SPEAKER_1]", 1, true), nil, { fail_reason = "the srt" })
          end
          if flow.quits then
            return
          end
          -- Just after the save the buffer is what the file has.
          eq(child.lua_get("vim.bo.modified"), false, { fail_reason = "modified after the save" })
          if flow.insert_after then
            wait_mode(child, "i")
            finish(child)
          end
          -- Insert mode left: the label is settled, and what the file has was settled too unless it
          -- was written as typed, which leaves the buffer modified.
          eq(lines_of(child)[2]:match("^[^:]+"), "SPEAKER_01")
          eq(child.lua_get("vim.bo.modified"), not settled, { fail_reason = "modified after leaving" })
          child.keys("u")
          eq(lines_of(child), TWO, { fail_reason = "one u" })
        end
      end
    end
  end
end

T["flows: a second digit after a save from inside the number"] = function()
  for _, engine in ipairs({ "builtin", "luasnip" }) do
    local stem = make_clip(TWO)
    local child = child_for(engine, stem)
    start(child, "o")
    child.keys("<C-o>:write<CR>")
    wait_mode(child, "i")
    child.keys("2")
    local label = lines_of(child)[2]
    -- The save wrote SPEAKER_01 and the cursor stayed after it, so the digit is added to it: the
    -- label is SPEAKER_012, which is what it says (a speaker nobody has, kept as typed).
    eq(label:match("^[^:]+"), "SPEAKER_012", { fail_reason = engine })
    child.jump()
    finish(child)
    eq(lines_of(child)[2], "SPEAKER_012: ", { fail_reason = engine })
  end
end

return T

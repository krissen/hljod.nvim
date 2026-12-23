-- The one rule of the operators of the word and sentence keys (krissen/hljod.nvim#55), over every
-- kind of line under the cursor x every key x operator x count x the way the operator is run:
-- whatever the plan is (go, cancel, Vim's own key), no timestamp or label is changed, the editor is
-- in Normal mode afterwards, nothing is reported, and one more typed key (`j`) is a motion. With
-- the cursor itself in a timestamp or a label the key is Vim's own, and there Vim without our keys
-- is the oracle. The keys are typed into a child Neovim with nvim_input, so that an operator that is
-- left pending, or an insert that was started, is still there to be seen.
--
-- A fixed sample runs by default; HLJOD_MOTIONS_FULL=1 runs every cell.

local eq = MiniTest.expect.equality

local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""

local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      child.start({ "--headless", "--noplugin", "-u", "tests/minimal_init.lua" })
    end,
    post_once = child.stop,
  },
})

local TARGET = "[00:02.00] SPEAKER_01: Ja nej. Kanske då"
local TEXT0 = #"[00:02.00] SPEAKER_01: "

-- { name, the line under the cursor, the column, whether the key there is Vim's own }
local KINDS = {
  { "text, first", TARGET, TEXT0 },
  { "text, middle", TARGET, TEXT0 + #"Ja " },
  { "text, last", TARGET, #TARGET - 2 },
  { "timestamp", TARGET, 3, true },
  { "label", TARGET, 14, true },
  { "label alone", "[00:02.00] SPEAKER_01:", 14 },
  { "timestamp alone", "[00:02.00] ", 3 },
  { "timestamp without a space", "[00:02.00]", 3 },
  { "blanks", "   ", 1 },
  { "empty", "", 0 },
}

local KEYS = { "w", "b", "e", "ge", "W", "B", "E", "gE", ")", "(", "is", "as" }
local OPERATORS = { "d", "c", "gU", ">" }
local COUNTS = { "", "2", "9" }
-- typed; `.` after a go on another line; after Vim's own key; after a cancel, typed or in a macro;
-- in a macro
local RUNS = { "typed", "dot after go", "dot after native", "dot after cancel", "dot after a cancelled macro", "macro" }

local PREPARE = [==[
  local line, plugin = ...
  vim.cmd("silent! %bwipeout!")
  vim.o.swapfile = false
  vim.cmd("enew!")
  vim.bo.iskeyword = "@,48-57,_,192-255"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {
    "[00:00.00] SPEAKER_00: Noll ett. Två tre.",
    "[00:01.00] SPEAKER_01: Fyra fem. Sex.",
    line,
    "[00:03.00] SPEAKER_00: Sju åtta. Nio.",
    "[00:04.00] SPEAKER_01: Tio.",
    "en rad utan stämpel. och en till.",
  })
  if plugin then
    require("hljod.motions").attach(0)
  end
  vim.fn.setreg('"', "")
  vim.cmd("messages clear")
]==]

local RESTORE = [==[
  vim.api.nvim_buf_set_lines(0, 0, -1, false, ...)
]==]

local STATE = [==[
  return {
    mode = vim.fn.mode(1),
    lines = vim.api.nvim_buf_get_lines(0, 0, -1, false),
    cursor = vim.api.nvim_win_get_cursor(0),
    register = vim.fn.getreg('"'),
    messages = vim.api.nvim_exec2("messages", { output = true }).output,
  }
]==]

local function state()
  return child.lua(STATE)
end

-- whether a prompt has held the child up in this cell (the traceback of an error does)
local prompted = false

local function input(keys)
  child.api.nvim_input(keys)
  local ok, mode = pcall(child.lua, "return vim.fn.mode(1)")
  if not ok then
    prompted = true
    child.api.nvim_input("<CR>")
    return input("")
  end
  return mode
end

local function at(row, col)
  child.lua("vim.api.nvim_win_set_cursor(0, { ... })", { row, col })
end

--- Type an operator, and the text of a change when the change has started.
local function operate(keys)
  if input(keys) == "i" then
    input("XX<Esc>")
  end
end

local function prepare(kind, plugin)
  input("<Esc>")
  child.lua(PREPARE, { kind[2], plugin })
end

--- What is left of the timestamps and labels of `before` in `after`: nil when every one is still at
--- the start of a line, in order.
local function lost(before, after)
  local at_line = 1
  for _, line in ipairs(before) do
    local prefix = line:match("^%[[^%]]*%] ?SPEAKER_%d+: ?") or line:match("^%[[^%]]*%] ?")
    if prefix then
      prefix = prefix:gsub(" $", "")
      while after[at_line] and after[at_line]:sub(1, #prefix) ~= prefix do
        at_line = at_line + 1
      end
      if not after[at_line] then
        return prefix
      end
      at_line = at_line + 1
    end
  end
end

--- One cell: what is wrong with it, or nil.
local function cell(kind, run, operator, count, key)
  local op = operator .. count .. key
  prepare(kind, true)
  prompted = false
  local buffer = child.api.nvim_buf_get_lines(0, 0, -1, false)
  if run == "typed" then
    at(3, kind[3])
  elseif run == "macro" then
    at(3, kind[3])
    child.lua("vim.fn.setreg('q', vim.keycode(...))", { op .. (operator == "c" and "XX<Esc>" or "") })
  else
    if run == "dot after native" then
      -- with lines enough on both sides for the key not to fail
      local around = {}
      for row = 1, 40 do
        around[row] = buffer[1]
      end
      child.lua(RESTORE, { around })
      at(20, 14)
      operate(op)
    else
      -- a shift is not done on a line with a prefix, so there it goes on the line without one
      if operator == ">" then
        at(6, #"en rad utan ")
      else
        at(1, TEXT0 + #"Noll ")
      end
      operate(op)
      if run == "dot after cancel" then
        at(2, TEXT0)
        input(operator .. "b")
      elseif run == "dot after a cancelled macro" then
        input("<Esc>")
        at(2, TEXT0)
        child.lua("vim.fn.setreg('q', (...))", { operator .. "b" })
        input("@q")
      end
    end
    input("<Esc>")
    -- the buffer as it was (what `.` repeats does not depend on it)
    child.lua(RESTORE, { buffer })
    at(3, kind[3])
  end
  local before = state()
  if before.mode ~= "n" then
    return "the preparation left mode " .. before.mode
  end
  child.cmd("messages clear")
  if run == "typed" then
    operate(op)
  elseif run == "macro" then
    input("@q")
  else
    input(".")
  end
  local after = state()
  if prompted then
    return "a prompt held the editor up"
  end
  if after.mode ~= "n" then
    return "mode " .. after.mode .. " afterwards: " .. vim.inspect(after.lines)
  end
  if after.messages:find("E%d+:") or after.messages:find("traceback") then
    return "reported: " .. after.messages:gsub("\n", " "):sub(1, 80)
  end
  input("j")
  local moved = state()
  if moved.mode ~= "n" or not vim.deep_equal(moved.lines, after.lines) then
    return "the next j was not a motion: " .. vim.inspect(moved.lines)
  end
  -- Vim's own key, where the cursor is in the prefix: the same keys with Vim alone, from the same
  -- buffer and place (after `.`, typed out: that is what a repeat is)
  if kind[4] then
    prepare(kind, false)
    child.api.nvim_buf_set_lines(0, 0, -1, false, before.lines)
    at(before.cursor[1], before.cursor[2])
    -- Known limit: a shift that was cancelled in a macro is what `.` repeats (Vim has no refusal of
    -- an empty range for it)
    operate(operator == ">" and run == "dot after a cancelled macro" and operator .. "b" or op)
    local native = state()
    if not vim.deep_equal(after.lines, native.lines) then
      return "not Vim's: " .. vim.inspect(after.lines) .. " want " .. vim.inspect(native.lines)
    end
    return
  end
  local prefix = lost(before.lines, after.lines)
  if prefix then
    return "lost " .. prefix .. ": " .. vim.inspect(after.lines)
  end
end

for kind_index, kind in ipairs(KINDS) do
  for run_index, run in ipairs(RUNS) do
    T["operators, " .. kind[1] .. ", " .. run] = function()
      local failures, cells, number = {}, 0, kind_index + run_index
      for _, key in ipairs(KEYS) do
        for _, operator in ipairs(OPERATORS) do
          for _, count in ipairs(COUNTS) do
            number = number + 1
            if FULL or number % 25 == 0 then
              cells = cells + 1
              local wrong = cell(kind, run, operator, count, key)
              if wrong then
                failures[#failures + 1] = operator .. count .. key .. ": " .. wrong:gsub("\n%s*", "")
              end
            end
          end
        end
      end
      eq(table.concat(failures, "\n", 1, math.min(#failures, 4)), "", {
        fail_reason = #failures .. " of " .. cells .. " cells fail",
      })
    end
  end
end

return T

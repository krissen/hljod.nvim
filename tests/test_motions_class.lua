-- The one rule of the operators of the word and sentence keys (krissen/hljod.nvim#55), over every
-- kind of line and cursor place x where the line is in the buffer x key x operator x count x the way
-- the operator is run: no line but the one under the cursor changes, the editor is in Normal mode
-- afterwards, nothing is reported, and one more typed key (`j`) is a motion. With the cursor in the
-- text no timestamp or label changes. With the cursor in a timestamp or a label the key stays in
-- the line, so there the oracle is Vim without our keys in a buffer with only that line, except that
-- `>` is not done. The keys are typed into a child Neovim with nvim_input, so that an operator that
-- is left pending, or an insert that was started, is still there to be seen. A macro is also run
-- over several lines with `:%normal` and `:g`, against the same keys run on each line by itself.
--
-- A fixed sample runs by default; HLJOD_MOTIONS_FULL=1 runs every cell. HLJOD_MOTIONS_LOG=<file>
-- appends one line per failing cell (kind, way, cell), for counting them.

local eq = MiniTest.expect.equality

local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""
local LOG = vim.env.HLJOD_MOTIONS_LOG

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

-- { name, the line under the cursor, the column, whether that is in a timestamp or a label }
local KINDS = {
  { "text, first", TARGET, TEXT0 },
  { "text, middle", TARGET, TEXT0 + #"Ja " },
  { "text, last", TARGET, #TARGET - 2 },
  { "timestamp, column 0", TARGET, 0, true },
  { "timestamp, middle", TARGET, 3, true },
  { "label", TARGET, 14, true },
  { "label, last character", TARGET, TEXT0 - 2, true },
  { "label alone", "[00:02.00] SPEAKER_01:", 14, true },
  { "timestamp alone", "[00:02.00] ", 3, true },
  { "timestamp without a space", "[00:02.00]", 3, true },
  { "blanks", "   ", 1 },
  { "empty", "", 0 },
}

local ABOVE = { "[00:00.00] SPEAKER_00: Noll ett. Två tre.", "[00:01.00] SPEAKER_01: Fyra fem. Sex." }
local BELOW =
  { "[00:03.00] SPEAKER_00: Sju åtta. Nio.", "[00:04.00] SPEAKER_01: Tio.", "en rad utan stämpel. och en till." }

-- where the line under the cursor is: { name, the lines before it, the lines after it }
local PLACES = {
  { "first line", {}, vim.list_extend(vim.list_extend({}, ABOVE), BELOW) },
  { "middle line", ABOVE, BELOW },
  { "last line", vim.list_extend(vim.list_extend({}, ABOVE), BELOW), {} },
  { "an empty line below", ABOVE, vim.list_extend({ "" }, BELOW) },
}

local KEYS = { "w", "b", "e", "ge", "W", "B", "E", "gE", ")", "(", "is", "as" }
local OPERATORS = { "d", "c", "y", "gU", ">", "<" }
local COUNTS = { "", "2", "9" }
-- typed; `.` after a go on another line; after the key in a label; after a cancel, typed or in a
-- macro; in a macro
local RUNS =
  { "typed", "dot after go", "dot after a label", "dot after cancel", "dot after a cancelled macro", "macro" }

local PREPARE = [==[
  local lines, plugin = ...
  vim.cmd("silent! %bwipeout!")
  vim.o.swapfile = false
  vim.cmd("enew!")
  vim.bo.iskeyword = "@,48-57,_,192-255"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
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
  -- (nvim_input reads key names: a `<` that is typed is <lt>)
  if input((keys:gsub("^<", "<lt>"))) == "i" then
    input("XX<Esc>")
  end
end

local function prepare(lines, plugin)
  input("<Esc>")
  child.lua(PREPARE, { lines, plugin })
end

local function typed(op)
  return op .. (op:sub(1, 1) == "c" and "XX<Esc>" or "")
end

local BACKWARD = { b = true, B = true, ge = true, gE = true, ["("] = true }

--- What Vim's own key gives from column `col` of `line` alone: the line and the register, and
--- whether that is for a smaller count. A count stops at the ends of the line, where Vim's may fail:
--- the largest one that does something. Backwards from the first column there is nothing to take.
local function alone(line, col, operator, count, key)
  if col == 0 and BACKWARD[key] then
    return { lines = { line }, register = "" }
  end
  for n = tonumber(count) or 1, 1, -1 do
    prepare({ line }, false)
    at(1, col)
    operate(operator .. n .. key)
    local got = state()
    if got.lines[1] ~= line or got.register ~= "" or #got.lines > 1 then
      got.clamped = n < (tonumber(count) or 1)
      return got
    end
  end
  return { lines = { line }, register = "" }
end

--- What is wrong with the lines around the one under the cursor, or nil.
local function others_changed(before, after, row)
  local rest = vim.list_extend({}, before)
  table.remove(rest, row)
  local kept = vim.list_extend({}, after)
  if #after == #before then
    table.remove(kept, row)
  elseif before[row] ~= "" then
    return "the number of lines changed: " .. vim.inspect(after)
  end
  if not vim.deep_equal(kept, rest) then
    return "another line changed: " .. vim.inspect(after)
  end
end

--- One cell: what is wrong with it, or nil.
local function cell(kind, place, run, operator, count, key)
  local op = operator .. count .. key
  local row = #place[2] + 1
  local lines = vim.list_extend(vim.list_extend(vim.list_extend({}, place[2]), { kind[2] }), place[3])
  local standard = vim.list_extend(vim.list_extend(vim.list_extend({}, ABOVE), { TARGET }), BELOW)
  prompted = false
  if run == "typed" or run == "macro" then
    prepare(lines, true)
    at(row, kind[3])
    if run == "macro" then
      child.lua("vim.fn.setreg('q', vim.keycode(...))", { typed(op) })
    end
  else
    -- with an indented line at the end, so that `<` has something to take
    standard[#standard] = "\t\t" .. standard[#standard]
    prepare(standard, true)
    -- a shift to the right is not done on a line with a prefix, so it goes on the line without one,
    -- where a shift to the left has something to do
    if operator == ">" or operator == "<" then
      at(6, #"\t\ten rad utan ")
    elseif run == "dot after a label" then
      at(1, 14)
    else
      at(1, TEXT0 + #"Noll ")
    end
    operate(op)
    if run == "dot after cancel" then
      at(2, TEXT0)
      input((operator:gsub("<", "<lt>")) .. "b")
    elseif run == "dot after a cancelled macro" then
      input("<Esc>")
      at(2, TEXT0)
      child.lua("vim.fn.setreg('q', (...))", { operator .. "b" })
      input("@q")
    end
    input("<Esc>")
    -- the buffer of the cell (what `.` repeats does not depend on it)
    child.lua(RESTORE, { lines })
    at(row, kind[3])
  end
  local before = state()
  if before.mode ~= "n" then
    return "the preparation left mode " .. before.mode
  end
  child.lua([[vim.fn.setreg('"', "") vim.cmd("messages clear")]])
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
  local wrong = others_changed(before.lines, after.lines, row)
  if wrong then
    return wrong
  end
  if kind[4] then
    local want = operator == ">" and { lines = { kind[2] }, register = "" }
      or alone(kind[2], kind[3], operator, count, key)
    -- (past the end of the line, the blanks at its end may be taken too)
    local function comparable(text)
      local past_end = want.clamped or (key == "is" and count == "9") -- Vim's `9is` leaves them
      return past_end and (text or ""):gsub("%s+$", "") or text
    end
    local differs = comparable(after.lines[row]) ~= comparable(want.lines[1])
      or (operator ~= ">" and comparable(after.register) ~= comparable(want.register))
    if differs then
      return ("not Vim's on the line alone: %s register %q, want %s register %q"):format(
        vim.inspect(after.lines[row]),
        after.register,
        vim.inspect(want.lines[1]),
        want.register
      )
    end
    return
  end
  local prefix = kind[2]:match("^%[[^%]]*%] SPEAKER_%d+: ")
  if prefix and (after.lines[row] or ""):sub(1, #prefix) ~= prefix then
    return "lost the prefix: " .. vim.inspect(after.lines)
  end
end

--- A macro over several lines, one of them without text, against the same keys on each line by
--- itself: what is wrong, or nil.
local function over_lines(kind, how, operator, count, key)
  local lines = { ABOVE[1], kind[2], "[00:03.00] SPEAKER_01:", "[00:04.00] SPEAKER_00: Tio elva." }
  local keys = (kind[3] + 1) .. "|" .. typed(operator .. count .. key)
  local run = [==[
    local lines, keys, how, how_to = ...
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.fn.setreg('q', vim.keycode(keys))
    vim.cmd("messages clear")
    if how == "" then
      -- as the command goes: `:%normal` by line number, `:g` to every line that was there
      local first, last, step = 1, #lines, 1
      if how_to:find("^g") then
        first, last, step = #lines, 1, -1
      end
      for row = first, last, step do
        -- past the end the command takes the last line again
        pcall(vim.cmd --[[@as function]], math.min(row, vim.api.nvim_buf_line_count(0)) .. "normal " .. vim.keycode(keys))
      end
      return true
    end
    return pcall(vim.cmd --[[@as function]], how)
  ]==]
  prompted = false
  prepare(lines, true)
  child.lua(run, { lines, keys, "", how })
  local want = state()
  prepare(lines, true)
  local ok = child.lua(run, { lines, keys, how, how })
  local after = state()
  if prompted or after.mode ~= "n" then
    return "mode " .. after.mode .. " afterwards"
  end
  if not ok then
    return "the command was stopped"
  end
  if after.messages:find("E%d+:") or after.messages:find("traceback") or after.messages:find("Interrupted") then
    return "reported: " .. after.messages:gsub("\n", " "):sub(1, 80)
  end
  if not vim.deep_equal(after.lines, want.lines) then
    return "not as line by line: " .. vim.inspect(after.lines) .. " want " .. vim.inspect(want.lines)
  end
end

--- The test of one set of cells: every key x operator x count (a sample of them unless FULL).
local function check(name, offset, skip, one)
  T[name] = function()
    local failures, cells, number = {}, 0, offset
    for _, key in ipairs(KEYS) do
      for _, operator in ipairs(OPERATORS) do
        for _, count in ipairs(COUNTS) do
          number = number + 1
          if (FULL or number % 97 == 0) and not skip(operator) then
            cells = cells + 1
            local wrong = one(operator, count, key)
            if wrong then
              local text = operator .. count .. key .. ": " .. wrong:gsub("\n%s*", "")
              failures[#failures + 1] = text
              if LOG then
                vim.fn.writefile({ name .. "\t" .. text:sub(1, 300) }, LOG, "a")
              end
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

for kind_index, kind in ipairs(KINDS) do
  for place_index, place in ipairs(PLACES) do
    for run_index, run in ipairs(RUNS) do
      check(
        "operators | " .. kind[1] .. " | " .. place[1] .. " | " .. run,
        kind_index + 7 * place_index + 31 * run_index,
        function(operator)
          return operator == "y" and run:find("^dot") ~= nil -- `.` does not repeat a yank
        end,
        function(operator, count, key)
          return cell(kind, place, run, operator, count, key)
        end
      )
    end
  end
  for how_index, how in ipairs({ "%normal @q", "g/^/normal @q" }) do
    check("over lines | " .. kind[1] .. " | :" .. how, kind_index + 13 * how_index, function()
      return false
    end, function(operator, count, key)
      return over_lines(kind, how, operator, count, key)
    end)
  end
end

return T

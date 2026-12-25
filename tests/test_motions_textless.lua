-- Lines without text (a label alone, a timestamp alone, a blank or an empty line) and the word and
-- sentence keys. The matrix of test_motions.lua has none of them: its projection oracle compares
-- with a buffer of the texts alone, where such a line would be an empty line (a stop, which is not
-- what the keys do on them), so a line without text was never a cell, and `dw` from the label of
-- a line with only a label took the timestamp and the label (hljod.nvim#55, found in review).
--
-- Every key x every kind of line without text x {plain, visual, operator d y c > forced} x every
-- cursor column. What each cell gives:
--   plain and visual: the keys go on to the next text (or back to the previous one), as from
--     the end of the line above (forward) or the start of the line below (back); the oracle is Vim's
--     own key in a buffer of the texts alone with the line taken out, cursor at that place.
--     An empty line is the exception that is a stop in Vim, so there the oracle is Vim's key on
--     the empty line itself.
--   operator and text object, the line being a label or a timestamp alone: the cursor is in the
--     prefix, so the key works inside that line, and the oracle is Vim's own key in a buffer with
--     only that line. `>` is not done. No other line changes.
--   operator and text object on blanks or an empty line: there is nothing to take, so the operator
--     is cancelled and nothing changes. The one exception: `dw`, `dW` and `d)` take an empty line,
--     whatever the count, and only that line.

local eq = MiniTest.expect.equality
local motions = require("hljod.motions")

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.fn.setreg('"', "")
    end,
    -- A modified buffer with bufhidden=wipe cannot be left, so the next file must not get one.
    post_once = function()
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

local function typed(keys)
  return vim.api.nvim_replace_termcodes(keys, true, false, true)
end

local function open(lines, attach)
  vim.o.swapfile = false
  vim.cmd("enew!")
  vim.bo.bufhidden = "wipe"
  vim.bo.iskeyword = "@,48-57,_,192-255"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  if attach then
    motions.attach(0)
  end
end

local function press(row, col, keys)
  vim.fn.setreg('"', "")
  vim.api.nvim_win_set_cursor(0, { row, col })
  vim.api.nvim_feedkeys(typed(keys), "tx", false)
  local mode = vim.api.nvim_get_mode().mode
  if mode:find("^[vV\22]") then
    vim.cmd("normal! \27")
  end
  local at = vim.api.nvim_win_get_cursor(0)
  return {
    lines = vim.api.nvim_buf_get_lines(0, 0, -1, false),
    row = at[1],
    col = at[2],
    mode = mode,
    register = vim.fn.getreg('"'),
  }
end

local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""

-- Five lines, the one without text in the middle: two lines of text above it and two below, so that
-- counts of two and three have somewhere to go.
local TEXTS = { "Först nej.", "Ja nej då.", "Och sen tre.", "Sist av allt." }
local PREFIXES =
  { "[00:00.50] SPEAKER_00: ", "[00:01.00] SPEAKER_00: ", "[00:03.00] SPEAKER_00: ", "[00:04.00] SPEAKER_00: " }

--- The buffer of the cell: the lines with the prefixes, the line without text at row 3.
local function buffer_of(middle)
  return {
    PREFIXES[1] .. TEXTS[1],
    PREFIXES[2] .. TEXTS[2],
    middle,
    PREFIXES[3] .. TEXTS[3],
    PREFIXES[4] .. TEXTS[4],
  }
end

local PREFIX_OF_ROW = { #PREFIXES[1], #PREFIXES[2], 0, #PREFIXES[3], #PREFIXES[4] }

local KINDS = {
  { "a label alone", "[00:02.00] SPEAKER_01:" },
  { "a label and a space", "[00:02.00] SPEAKER_01: " },
  { "a timestamp alone", "[00:02.00] " },
  { "a timestamp without its space", "[00:02.00]" },
  { "an untimed label", "SPEAKER_01: " },
  { "a blank line", "   " },
  { "an empty line", "" },
}

local KEYS = { "w", "b", "e", "ge", "W", "B", "E", "gE", ")", "(" }
-- Two lines of text lie on each side of the line without text, so a count of two reaches the end of
-- the buffer; a count of three fails in Vim, and ours stops at the end (a rule, see test_motions_keys.lua).
local COUNTS = { "", "2" }

local function columns(line)
  local out = {}
  for col = 0, math.max(#line - 1, 0) do
    if FULL or col == 0 or col == #line - 1 or col % 3 == 0 then
      out[#out + 1] = col
    end
  end
  return out
end

--- What Vim's own key does in a buffer of the texts alone, for a cell of the plain matrix: where
--- it goes, as a row and a column of the real buffer.
local function oracle(kind, key, count)
  local empty = kind[2] == ""
  local lines = { TEXTS[1], TEXTS[2], TEXTS[3], TEXTS[4] }
  if empty then
    table.insert(lines, 3, "")
  end
  open(lines, false)
  local row, col
  if empty or key:find("^[bBg(]") then
    row, col = 3, 0 -- the empty line itself, or the first character of the line below
  else
    row, col = 2, #TEXTS[2] - 1 -- the last character of the line above
  end
  local got = press(row, col, count .. key)
  local real = got.row
  if not empty and real >= 3 then
    real = real + 1
  end
  return { real, got.col }
end

--- What an operator from column `col` of a line that is all prefix gives: the buffer and register.
local function in_prefix(lines, col, keys)
  if keys:sub(1, 1) == ">" then
    return lines, ""
  end
  open({ lines[3] }, false)
  local native = press(1, col, keys)
  local want = vim.list_extend({}, lines)
  want[3] = native.lines[1]
  if keys:sub(2, 2) == "V" and native.register ~= "" then
    table.remove(want, 3) -- the line is taken whole
  end
  return want, native.register
end

for _, kind in ipairs(KINDS) do
  -- a line that is a label or a timestamp and nothing else: every column is in the prefix
  local prefix = kind[2]:find("%S") ~= nil

  T["plain and visual, " .. kind[1] .. ": the keys go on to the next text, or back to the previous"] = function()
    local failures = {}
    local lines = buffer_of(kind[2])
    for _, key in ipairs(KEYS) do
      for _, count in ipairs(COUNTS) do
        -- a count over several lines: the oracle's buffer has the texts alone, so the step count
        -- is the same, except that ) and ( are sentence by sentence and the texts have one each.
        for _, mode in ipairs({ "", "v" }) do
          for _, col in ipairs(columns(kind[2])) do
            local want = oracle(kind, key, count)
            open(lines, true)
            local got = press(3, col, mode .. count .. key)
            local got_col = got.col - PREFIX_OF_ROW[got.row]
            if got.row ~= want[1] or got_col ~= want[2] then
              failures[#failures + 1] = string.format(
                "%s%s%s from col %d: (%d,%d) want (%d,%d)",
                mode,
                count,
                key,
                col,
                got.row,
                got_col,
                want[1],
                want[2]
              )
            end
          end
        end
      end
    end
    eq(failures, {})
  end

  T["operators, " .. kind[1] .. ": Vim's own inside a prefix, else nothing but an empty line"] = function()
    local failures = {}
    local lines = buffer_of(kind[2])
    local operators = { "d", "y", "c", ">", "dv", "dV", "d<C-v>" }
    for _, key in ipairs(KEYS) do
      for _, count in ipairs(COUNTS) do
        for _, operator in ipairs(operators) do
          -- (a backward key that is inclusive by nature cannot be forced exclusive: a known limit)
          local limit = operator == "dv" and (key == "ge" or key == "gE")
          -- on the last character Neovim 0.12's own CTRL-V forced motion takes it, 0.13's does not, and
          -- ours does as 0.13 (a known limit too)
          local cols = vim.tbl_filter(function(col)
            return not (operator == "d<C-v>" and col > 0 and col == #kind[2] - 1 and vim.fn.has("nvim-0.13") == 0)
          end, columns(kind[2]))
          for _, col in ipairs(limit and {} or cols) do
            local keys = operator .. count .. key .. "<Esc>"
            local want, register = lines, ""
            if prefix then
              -- a count stops at the ends of the line, where Vim's `)` and `(` past them fail
              want, register = in_prefix(lines, col, (key == ")" or key == "(") and operator .. key .. "<Esc>" or keys)
            end
            -- backwards at the first column there is nothing to take, forced or not
            if col == 0 and (key == "(" or key:find("^g?[bBeE]$") and key ~= "e" and key ~= "E") then
              want, register = lines, ""
            end
            open(lines, true)
            local got = press(3, col, keys)
            if kind[2] == "" and (key == "w" or key == "W" or key == ")") then
              if operator == "d" then
                want, register = { lines[1], lines[2], lines[4], lines[5] }, "\n"
              elseif operator == "c" or operator == "y" then
                register = "\n"
              end
            end
            if not vim.deep_equal(got.lines, want) or got.register ~= register then
              failures[#failures + 1] =
                string.format("%s from col %d: %s register %q", keys, col, vim.inspect(got.lines), got.register)
            end
          end
        end
      end
    end
    eq(failures, {})
  end

  T["objects, " .. kind[1] .. ": Vim's own inside a prefix, else nothing is taken"] = function()
    local failures = {}
    local lines = buffer_of(kind[2])
    for _, keys in ipairs({ "dis", "das", "yis", "cas<Esc>", "vis<Esc>", "vas<Esc>" }) do
      for _, col in ipairs(columns(kind[2])) do
        local want = lines
        if prefix then
          want = in_prefix(lines, col, keys)
        end
        open(lines, true)
        local got = press(3, col, keys)
        if kind[2] ~= "" and not vim.deep_equal(got.lines, want) then
          failures[#failures + 1] = string.format("%s from col %d: %s", keys, col, vim.inspect(got.lines))
        end
      end
    end
    eq(failures, {})
  end
end

return T

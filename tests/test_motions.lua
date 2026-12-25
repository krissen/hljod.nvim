-- The word and sentence keys (lua/hljod/motions.lua), typed into the test Neovim itself: no mpv
-- is needed, the keys only read the buffer. Three oracles run over a matrix of line kinds, keys,
-- counts and cursor places:
--   projection: a motion from the text of a line goes where Vim's own key goes in a copy of the
--     buffer that holds only the texts (and an operator does what Vim's own does to that one line);
--   invariant: after every operator the reader's timestamps and labels are what they were, because
--     the lines are the prefix and what the oracle says the text becomes;
--   no timestamps: in a file without one, every key and operator is Vim's own.
-- The rest is tables of what the issue (krissen/hljod.nvim#55) and its decisions say.

local eq = MiniTest.expect.equality
local motions = require("hljod.motions")
local parser = require("hljod.parser")

-- The value of 'selection' the cases run with: the matrices below run once for each of the three,
-- and Vim is the oracle with the same value in both buffers.
local SELECTION = "inclusive"
local SELECTIONS = { "inclusive", "exclusive", "old" }

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      SELECTION = "inclusive"
      vim.cmd("silent! %bwipeout!")
      vim.fn.setreg('"', "")
      vim.fn.setreg("q", "")
    end,
    post_case = function()
      vim.o.selection = "inclusive"
    end,
    -- A modified buffer with bufhidden=wipe cannot be left, so the next file must not get one.
    post_once = function()
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

--- Register `fn` once for each value of 'selection'.
local function selected(title, fn)
  for _, selection in ipairs(SELECTIONS) do
    T[title .. ", selection=" .. selection] = function()
      SELECTION = selection
      fn()
    end
  end
end

local function typed(keys)
  return vim.api.nvim_replace_termcodes(keys, true, false, true)
end

--- A scratch buffer with `lines`; the keys are attached to it when `attach`.
local function open(lines, attach)
  vim.o.swapfile = false
  vim.o.selection = SELECTION
  vim.cmd("enew!")
  vim.bo.bufhidden = "wipe"
  vim.bo.iskeyword = "@,48-57,_,192-255"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  if attach then
    motions.attach(0)
  end
end

--- What the buffer looks like after `keys` typed at (`row`, `col`): { lines, row, col, mode, register }.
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

-- ---------------------------------------------------------------------------
-- The fixture: every kind of line, as { prefix, text }
-- ---------------------------------------------------------------------------

local ROWS = {
  { "[00:01.00] SPEAKER_00: ", "Ja, den första var jag med på." },
  { "[00:02.00] ", "Och sen   två  besök, eller 3.5 stycken" },
  { "SPEAKER_01: ", "Nej... kanske (2 s) då. Åke ö" },
  { "", "plain continuation line" },
  { "", "" },
  { "[00:03.00] SPEAKER_00: ", "Mm" },
  { "", "  indented    with   spaces  " },
  { "[00:04.00] SPEAKER_01: ", "日本語 テスト 😀 hej då." },
  { "[00:05.00] SPEAKER_00: ", "foo_bar baz-qux (a)" },
}

local function prefixed(rows)
  local out = {}
  for _, row in ipairs(rows) do
    out[#out + 1] = row[1] .. row[2]
  end
  return out
end

local PREFIXED = prefixed(ROWS)

local function texts(rows)
  local out = {}
  for _, row in ipairs(rows) do
    out[#out + 1] = row[2]
  end
  return out
end

--- The byte columns of the characters of `text` (0-based).
local function char_cols(text)
  local out = {}
  local at = 0
  for char in text:gmatch("[^\128-\191][\128-\191]*") do
    out[#out + 1] = at
    at = at + #char
  end
  if #out == 0 then
    out[1] = 0
  end
  return out
end

--- Compare `got` and `want` (tables of results) and fail with the first few differences.
local function check(failures, label)
  if #failures > 0 then
    -- one example of each kind (the keys typed, without the count and the place)
    local seen, shown = {}, {}
    for _, failure in ipairs(failures) do
      local kind = failure:match("^(%S+)"):gsub("%d+", "")
      if not seen[kind] and #shown < 10 then
        seen[kind] = true
        shown[#shown + 1] = failure
      end
    end
    eq(table.concat(shown, "\n"), "", { fail_reason = label .. ": " .. #failures .. " differ" })
  end
end

-- The full matrix takes minutes, so by default a fixed sample runs (HLJOD_MOTIONS_FULL=1 runs
-- everything). The sample has every kind of line x key x mode, and every rule of the issue: of the
-- cursor places of a line the first, the last and every fourth, which cover the start of a word,
-- the middle, the end, a blank and a multibyte character in every row; counts are one and, going
-- over a line end, a few. It leaves out the other cursor places and the counts 2 and 9 (or 12).
local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""

local function sample(list)
  if FULL then
    return list
  end
  local out = {}
  -- the other values of 'selection' are checked on a coarser sample: the first, the last and every
  -- eighth place of a line (the ends of a line and of a word are where they differ)
  local step = SELECTION == "inclusive" and 4 or 8
  for index, item in ipairs(list) do
    if index == 1 or index == #list or index % step == 0 then
      out[#out + 1] = item
    end
  end
  return out
end

local WORD_KEYS = { "w", "b", "e", "ge", "W", "B", "E", "gE" }
local COUNTS = FULL and { "", "2", "3", "9" } or { "", "3" }

-- ---------------------------------------------------------------------------
-- Oracle 1, projection: motions
-- ---------------------------------------------------------------------------

for _, mode_keys in ipairs({ { "n", "" }, { "visual", "v" } }) do
  selected("projection: the word keys go where Vim's go in the texts, " .. mode_keys[1], function()
    local failures = {}
    local firsts = {}
    for index, row in ipairs(ROWS) do
      firsts[index] = #row[1]
    end
    for _, key in ipairs(WORD_KEYS) do
      for _, count in ipairs(COUNTS) do
        for index, row in ipairs(ROWS) do
          for _, col in ipairs(sample(char_cols(row[2]))) do
            open(texts(ROWS), false)
            local native = press(index, col, mode_keys[2] .. count .. key)
            open(prefixed(ROWS), true)
            local ours = press(index, firsts[index] + col, mode_keys[2] .. count .. key)
            local ours_col = ours.col - (firsts[ours.row] or 0)
            if ours.row ~= native.row or ours_col ~= native.col then
              failures[#failures + 1] = string.format(
                "%s%s%s from (%d,%d): native (%d,%d), ours (%d,%d)",
                mode_keys[2],
                count,
                key,
                index,
                col,
                native.row,
                native.col,
                ours.row,
                ours_col
              )
            end
          end
        end
      end
    end
    check(failures, "projection of motions")
  end)
end

-- ---------------------------------------------------------------------------
-- Oracle 1, projection: operators, on the one line they start on
-- ---------------------------------------------------------------------------

local OPERATORS = { { "d", "" }, { "y", "" }, { "c", "<Esc>" } }

for _, force in ipairs({ "", "v" }) do
  -- A forced motion that comes out empty (`cvw` on the last character of a word) cancels the operator
  -- here and starts an insert in Vim, so there the cursor is not compared.
  selected(
    "projection: operators do to the text of their line what Vim's do to a line of its own"
      .. (force ~= "" and ", forced with v" or ""),
    function()
      local failures = {}
      for _, operator in ipairs(OPERATORS) do
        for _, key in ipairs(WORD_KEYS) do
          for _, count in ipairs(FULL and { "", "2", "5", "12" } or { "", "5" }) do
            for index, row in ipairs(ROWS) do
              -- Known limit: a backward motion that is inclusive by nature (ge, gE) cannot be made
              -- exclusive by a v typed after the operator, which includes the character it started on.
              if row[2] ~= "" and not (force == "v" and (key == "ge" or key == "gE")) then
                for _, col in ipairs(sample(char_cols(row[2]))) do
                  local keys = operator[1] .. force .. count .. key .. operator[2]
                  open({ row[2] }, false)
                  local native = press(1, col, keys)
                  open(prefixed(ROWS), true)
                  local ours = press(index, #row[1] + col, keys)
                  local want = prefixed(ROWS)
                  want[index] = row[1] .. native.lines[1]
                  local what = string.format("%s from row %d col %d", keys, index, col)
                  -- oracle 2: whatever the operator did, the reader still finds the timestamp and
                  -- the label of every line where they were
                  local reader = parser.text_reader(ours.lines)
                  local moved_prefix = false
                  for lnum, line in ipairs(ours.lines) do
                    local prefix = PREFIXED[lnum]:sub(1, #ROWS[lnum][1])
                    if line:sub(1, #prefix) ~= prefix or (ROWS[lnum][2] ~= "" and reader.span(lnum) < #prefix) then
                      moved_prefix = true
                    end
                  end
                  if moved_prefix then
                    failures[#failures + 1] = what .. ": a timestamp or a label changed"
                  elseif not vim.deep_equal(ours.lines, want) then
                    failures[#failures + 1] = what
                      .. ": "
                      .. vim.inspect(ours.lines[index])
                      .. " want "
                      .. vim.inspect(want[index])
                  elseif ours.register ~= native.register then
                    failures[#failures + 1] = what
                      .. ": register "
                      .. vim.inspect(ours.register)
                      .. " want "
                      .. vim.inspect(native.register)
                  elseif force == "" and (ours.row ~= index or math.max(ours.col - #row[1], 0) ~= native.col) then
                    failures[#failures + 1] =
                      string.format("%s: cursor (%d,%d) want %d", what, ours.row, ours.col - #row[1], native.col)
                  end
                end
              end
            end
          end
        end
      end
      check(failures, "projection of operators")
    end
  )
end

-- ---------------------------------------------------------------------------
-- Oracle 3: without a timestamp the keys are Vim's own
-- ---------------------------------------------------------------------------

T["no timestamps: every word key, with every operator and count, is Vim's own"] = function()
  local plain = {}
  for _, row in ipairs(ROWS) do
    plain[#plain + 1] = row[1] .. row[2]
  end
  -- the file has no timestamped line: drop the ones that have one
  local lines = {}
  for _, line in ipairs(plain) do
    lines[#lines + 1] = (line:gsub("^%[%d+:%d+%.%d+%] ", ""))
  end
  local failures = {}
  for _, prefix in ipairs({ "", "d", "y", "c", "v" }) do
    for _, key in ipairs(WORD_KEYS) do
      for _, count in ipairs(FULL and { "", "2", "5" } or { "", "5" }) do
        for index, line in ipairs(lines) do
          for _, col in ipairs(sample(char_cols(line))) do
            local keys = prefix .. count .. key .. (prefix == "c" and "<Esc>" or "")
            open(lines, false)
            local native = press(index, col, keys)
            open(lines, true)
            local ours = press(index, col, keys)
            if
              not vim.deep_equal(
                { ours.lines, ours.row, ours.col, ours.register },
                { native.lines, native.row, native.col, native.register }
              )
            then
              failures[#failures + 1] = string.format("%s from (%d,%d)", keys, index, col)
            end
          end
        end
      end
    end
  end
  check(failures, "a file without timestamps")
end

return T

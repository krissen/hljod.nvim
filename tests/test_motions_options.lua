-- The options that change what a motion or a Visual range gives, as dimensions of a matrix with
-- Vim as the oracle (krissen/hljod.nvim#55): 'selection' (inclusive, exclusive, old), 'virtualedit',
-- 'whichwrap', 'startofline', 'cpoptions' (`_` and `E`; Neovim has no `w`) and 'iskeyword'. The same keys are typed in
-- a buffer of the texts alone, where they are Vim's own, and in a proofreading buffer with a
-- timestamp and a label, where they are ours; the range an operator takes, the register, the
-- cursor and a Visual area (by what `d` takes from it) must be the same, with the same options in
-- both.
--
-- The matrices have only the cells in which ours is Vim's with the options at their defaults:
-- where the rules of the issue make ours differ (a sentence is read per line, an operator stops at
-- the end of the text of its line) a case in test_motions_keys.lua says so, and what an option
-- adds to that is not what this file looks at. A cell is "plain" (the key alone), "visual" (`v`,
-- the key, then `d`) or an operator, with a count of one or three.
--
-- A cheap sample runs by default; HLJOD_MOTIONS_FULL=1 runs every cell.

local eq = MiniTest.expect.equality
local motions = require("hljod.motions")

local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""

local DEFAULTS = {
  selection = "inclusive",
  virtualedit = "",
  whichwrap = "b,s",
  startofline = false,
  cpoptions = vim.o.cpoptions,
  iskeyword = "@,48-57,_,192-255",
}
local ORIGINAL_CPO = vim.o.cpoptions

-- the settings of the cell: name -> value of an option
local SETTINGS = vim.deepcopy(DEFAULTS)

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.fn.setreg('"', "")
      SETTINGS = vim.deepcopy(DEFAULTS)
    end,
    post_case = function()
      vim.o.selection, vim.o.virtualedit, vim.o.whichwrap = "inclusive", "", "b,s"
      vim.o.startofline, vim.o.cpoptions = false, ORIGINAL_CPO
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
  vim.o.selection = SETTINGS.selection
  vim.o.virtualedit = SETTINGS.virtualedit
  vim.o.whichwrap = SETTINGS.whichwrap
  vim.o.startofline = SETTINGS.startofline
  vim.o.cpoptions = SETTINGS.cpoptions
  vim.bo.iskeyword = SETTINGS.iskeyword
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  if attach then
    motions.attach(0)
  end
end

--- What the buffer looks like after `keys` typed at (`row`, `col`).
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
    register = vim.fn.getreg('"'),
  }
end

--- The byte columns of the characters of `text`, and the column just after the last one.
local function char_cols(text, with_end)
  local out, at = {}, 0
  for char in text:gmatch("[^\128-\191][\128-\191]*") do
    out[#out + 1] = at
    at = at + #char
  end
  if #out == 0 or with_end then
    out[#out + 1] = at
  end
  return out
end

local function sample(list)
  if FULL then
    return list
  end
  local out = {}
  for index, item in ipairs(list) do
    if index == 1 or index == #list or index % 8 == 0 then
      out[#out + 1] = item
    end
  end
  return out
end

--- Run `keys` from (1, col) of a one-line buffer: in the texts alone (Vim's own) and with the
--- prefix (ours); the cursor of ours is given back relative to the text.
local function both(text, prefix, col, keys)
  open({ text }, false)
  local native = press(1, col, keys)
  open({ prefix .. text }, true)
  local ours = press(1, #prefix + col, keys)
  ours.col = math.max(ours.col - #prefix, 0)
  ours.lines[1] = ours.lines[1]:sub(#prefix + 1)
  if ours.register:sub(-1) == "\n" and ours.register:sub(1, #prefix) == prefix then
    ours.register = ours.register:sub(#prefix + 1) -- `V` takes the line, prefix and all
  end
  return native, ours
end

-- With 'virtualedit' "all" a motion that ends past the last character of a line takes a space of
-- the virtual column into the register, which is not in the buffer, and one that takes nothing
-- takes that space: a space at the end of one register and not of the other is left out of the
-- comparison.
local function same(a, b)
  local register = a.register
  if SETTINGS.virtualedit == "all" and (register == b.register .. " " or b.register == register .. " ") then
    register = b.register
  end
  return vim.deep_equal({ a.lines, a.row, a.col, register }, { b.lines, b.row, b.col, b.register })
end

local function show(result)
  return string.format(
    "%s @(%d,%d) reg %s",
    vim.inspect(result.lines[1]),
    result.row,
    result.col,
    vim.inspect(result.register)
  )
end

local PREFIX = "[00:01.00] SPEAKER_00: "

--- The matrix: every key of `keys` from every sampled place of every text. A cell counts only when
--- ours equals Vim's with the defaults, and then it must with the settings of the cell too.
local function matrix(texts, keys, settings, label, skip)
  skip = skip or {}
  local failures, cells = {}, 0
  for _, text in ipairs(texts) do
    for _, col in ipairs(sample(char_cols(text, not skip.nul))) do
      for _, key in ipairs(keys) do
        SETTINGS = vim.deepcopy(DEFAULTS)
        local base_native, base_ours = both(text, PREFIX, col, key)
        if same(base_native, base_ours) then
          SETTINGS = vim.tbl_extend("force", vim.deepcopy(DEFAULTS), settings)
          local native, ours = both(text, PREFIX, col, key)
          cells = cells + 1
          -- Neovim 0.12 does not delete a forced block of one column that the motion of a mapping
          -- makes with 'selection' exclusive (its own `d<C-v>l` too): a `d` or `c` that left the
          -- line as it was is not compared there; a yank works
          local defect = vim.fn.has("nvim-0.13") == 0
            and settings.selection == "exclusive"
            and key:find("<C-v>", 1, true)
            and vim.fn.strchars(native.register) == 1
            and key:sub(1, 1) ~= "y"
            and ours.lines[1] == text
          if not defect and not same(native, ours) then
            failures[#failures + 1] =
              string.format("%s from col %d of %q: Vim %s, ours %s", key, col, text, show(native), show(ours))
          end
        end
      end
    end
  end
  SETTINGS = vim.deepcopy(DEFAULTS)
  local shown = {}
  for index = 1, math.min(#failures, 8) do
    shown[index] = failures[index]
  end
  eq(table.concat(shown, "\n"), "", { fail_reason = label .. ": " .. #failures .. " of " .. cells .. " cells differ" })
  eq(cells > 0, true)
end

-- ---------------------------------------------------------------------------
-- The keys of the matrices
-- ---------------------------------------------------------------------------

-- plain, visual and operator forms of every key; the counts are one and three
local function forms(key, count_list)
  local out = {}
  for _, count in ipairs(count_list) do
    out[#out + 1] = count .. key
    out[#out + 1] = "v" .. count .. key
    out[#out + 1] = "v" .. count .. key .. "d"
    out[#out + 1] = "d" .. count .. key
    if FULL then
      out[#out + 1] = "y" .. count .. key
    end
    out[#out + 1] = "c" .. count .. key .. "<Esc>"
    out[#out + 1] = "dv" .. count .. key
    out[#out + 1] = ">" .. count .. key
  end
  return out
end

local COUNTS = FULL and { "", "2", "3" } or { "", "3" }

local function all_forms(list)
  local out = {}
  for _, key in ipairs(list) do
    vim.list_extend(out, forms(key, COUNTS))
  end
  return out
end

local WORD_KEYS = all_forms({ "w", "e", "b", "ge", "W", "E", "B", "gE" })
local SENTENCE_KEYS = all_forms({ ")", "(" })

local OBJECT_KEYS = {}
for _, count in ipairs(COUNTS) do
  for _, object in ipairs({ "is", "as" }) do
    vim.list_extend(OBJECT_KEYS, {
      "d" .. count .. object,
      "y" .. count .. object,
      "c" .. count .. object .. "<Esc>",
      "v" .. count .. object .. "d",
      "v" .. count .. object .. "<Esc>",
      "v" .. count .. object .. object .. "d",
      "v" .. count .. object .. object .. "<Esc>",
      "dv" .. count .. object,
      "dV" .. count .. object,
      "d<C-v>" .. count .. object,
      "y<C-v>" .. count .. object,
      "c<C-v>" .. count .. object .. "<Esc>",
    })
  end
end

local WORD_TEXTS = {
  "Ja, den första var jag med på.",
  "Och sen   två  besök, eller 3.5 stycken",
  "foo_bar baz-qux (a)",
  "Mm",
  "  indented    with   spaces  ",
  "日本語 テスト 😀 hej då.",
}

-- Sentences that Vim and the reader read in the same way: one line, a full stop, a question mark
-- or an exclamation mark and a space; a last sentence with or without its end; a multibyte end.
local SENTENCE_TEXTS = {
  "Ett två. Tre fyra. Fem.",
  "Hej då.",
  "Fråga? Ja! Nej.",
  "Åke ö. Är det så? Ja",
  "slut utan punkt",
  "En.  Två.   Tre.",
  " leading space. Och mer.",
  "Sist ö",
}

-- ---------------------------------------------------------------------------
-- 'selection'
-- ---------------------------------------------------------------------------

for _, selection in ipairs({ "exclusive", "old" }) do
  T["selection=" .. selection .. ": the word keys, in every mode, are Vim's"] = function()
    matrix(WORD_TEXTS, WORD_KEYS, { selection = selection }, "word keys")
  end

  T["selection=" .. selection .. ": ) and ( are Vim's"] = function()
    matrix(SENTENCE_TEXTS, SENTENCE_KEYS, { selection = selection }, "sentence keys")
  end

  T["selection=" .. selection .. ": is and as, with an operator, from nothing and growing, are Vim's"] = function()
    local texts = SENTENCE_TEXTS
    if selection == "exclusive" then
      -- Vim ends the area one byte, not one character, after a last character that is multibyte,
      -- so that the character is left out of it: a defect of Vim's that is not copied
      texts = vim.tbl_filter(function(text)
        return text ~= "Sist ö"
      end, SENTENCE_TEXTS)
    end
    matrix(texts, OBJECT_KEYS, { selection = selection }, "objects", { nul = true })
  end
end

-- Not through `matrix`, which leaves out a cell that differs with the defaults
T["a forced linewise yank leaves the cursor where Vim does"] = function()
  for _, selection in ipairs({ "inclusive", "exclusive", "old" }) do
    for _, text in ipairs(SENTENCE_TEXTS) do
      -- a leading space is part of the prefix in ours, so the columns are not Vim's there
      for _, col in ipairs(text:find("^ ") and {} or sample(char_cols(text))) do
        for _, key in ipairs({ "yVis", "yVas", "yV3is", "yV3as", "yVw", "yV3w", "yVe", "yV)" }) do
          SETTINGS = vim.tbl_extend("force", vim.deepcopy(DEFAULTS), { selection = selection })
          local native, ours = both(text, PREFIX, col, key)
          eq({ selection, text, col, key, ours }, { selection, text, col, key, native })
        end
      end
    end
  end
end

-- ---------------------------------------------------------------------------
-- The other options
-- ---------------------------------------------------------------------------

local OTHER = {
  { "virtualedit=onemore", { virtualedit = "onemore" } },
  { "virtualedit=all", { virtualedit = "all" } },
  { "virtualedit=block", { virtualedit = "block" } },
  { "whichwrap=b,s,h,l,<,>,[,],~", { whichwrap = "b,s,h,l,<,>,[,],~" } },
  { "startofline", { startofline = true } },
  { "cpoptions without _", { cpoptions = (ORIGINAL_CPO:gsub("_", "")) } },
  { "cpoptions with E", { cpoptions = ORIGINAL_CPO .. "E" } },
  { "iskeyword with - and .", { iskeyword = "@,48-57,_,192-255,-,." } },
  { "iskeyword of only digits", { iskeyword = "48-57" } },
}

for _, option in ipairs(OTHER) do
  T[option[1] .. ": the word keys are Vim's"] = function()
    matrix(WORD_TEXTS, WORD_KEYS, option[2], "word keys")
  end

  T[option[1] .. ": ) ( is and as are Vim's"] = function()
    matrix(SENTENCE_TEXTS, SENTENCE_KEYS, option[2], "sentence keys")
    -- Vim's results for is and as with the cursor on the NUL after the last character depend on the
    -- mode and on what comes before the line, so that place is left out
    matrix(SENTENCE_TEXTS, OBJECT_KEYS, option[2], "objects", { nul = true })
  end
end

return T

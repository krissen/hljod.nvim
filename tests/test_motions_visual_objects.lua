-- `is` and `as` pressed in Visual mode, in every state a Visual selection can have
-- (krissen/hljod.nvim#55), with Vim as the oracle: the same keys typed in a buffer of the texts
-- alone, where they are Vim's own, and in a proofreading buffer with a timestamp and a label before
-- every text, where they are ours. What is compared is the mode, the two ends of the selection
-- ('v' and '.', relative to the text) and what `d` then takes (the lines and the register).
--
-- The dimensions: the cursor after the anchor, before it, or on it; the ends at the border of a
-- piece (a sentence or the spaces between two) or in the middle of one; the first, a middle and the
-- last piece; `is` and `as`; a count of one or two; 'selection' inclusive, exclusive and old; `v`,
-- `V` and CTRL-V; the anchor on the same line or on another.
--
-- A cheap sample runs by default; HLJOD_MOTIONS_FULL=1 runs every cell.
--
-- Where ours is not Vim's on purpose, and what it does instead (see docs/design.md):
-- - a selection over several lines: a sentence is read per line here, and Vim's goes across the
--   line break; ours takes the pieces of the line of the cursor, so those cells are not compared
--   with Vim but by what ours must do: the anchor stays, the cursor stays on its line and the area
--   grows (or is shrunk by nothing) in the direction of the cursor;
-- - an anchor in the prefix (the timestamp or the label): the anchor is where it is, the sentence
--   is read from the cursor as if the anchor were at the start of the text.

local eq = MiniTest.expect.equality
local motions = require("hljod.motions")

local FULL = vim.env.HLJOD_MOTIONS_FULL ~= nil and vim.env.HLJOD_MOTIONS_FULL ~= ""
local PREFIX = "[00:01.00] SPEAKER_00: "
local SELECTION = "inclusive"
local TEXT = "Aaa bb. Cc dd. Ee ff."
local OTHER = "Xx yy. Zz ww."

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.fn.setreg('"', "")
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

local function typed(keys)
  return vim.api.nvim_replace_termcodes(keys, true, false, true)
end

local function open(lines, attach)
  vim.o.swapfile = false
  vim.cmd("enew!")
  vim.bo.bufhidden = "wipe"
  vim.o.selection = SELECTION
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  if attach then
    motions.attach(0)
  end
end

--- Put a Visual selection of mode `vmode` from `anchor` to `cursor` ({ row, col }), press `keys` and
--- say what is selected, then what `d` takes. Columns are given back relative to `shift`.
local function run(anchor, cursor, vmode, keys, shift)
  vim.fn.setreg('"', "")
  vim.api.nvim_win_set_cursor(0, anchor)
  vim.api.nvim_feedkeys(typed(vmode), "tx", false)
  vim.api.nvim_win_set_cursor(0, cursor)
  vim.api.nvim_feedkeys(typed(keys), "tx", false)
  local mode = vim.api.nvim_get_mode().mode
  local a, c = vim.fn.getpos("v"), vim.fn.getpos(".")
  local out = {
    mode = mode,
    anchor = { a[2], math.max(a[3] - 1 - shift, 0) },
    cursor = { c[2], math.max(c[3] - 1 - shift, 0) },
  }
  vim.api.nvim_feedkeys(typed("d"), "tx", false)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  for index, line in ipairs(lines) do
    lines[index] = line:sub(shift + 1)
  end
  -- a linewise register has the prefix in front of the text
  out.lines, out.register = lines, (vim.fn.getreg('"'):gsub("^" .. vim.pesc(PREFIX), ""))
  return out
end

local function char_cols(text)
  local out, at = {}, 0
  for char in text:gmatch("[^\128-\191][\128-\191]*") do
    out[#out + 1] = at
    at = at + #char
  end
  return out
end

--- Both runs of one cell; `lines` are the texts, `a` and `c` ({ row, col }) places in them.
local function both(lines, a, c, vmode, keys)
  open(lines, false)
  local native = run(a, c, vmode, keys, 0)
  local prefixed = {}
  for index, line in ipairs(lines) do
    prefixed[index] = PREFIX .. line
  end
  open(prefixed, true)
  local ours = run({ a[1], a[2] + #PREFIX }, { c[1], c[2] + #PREFIX }, vmode, keys, #PREFIX)
  return native, ours
end

local function show(r)
  return string.format(
    "%q mode %s anchor %s cursor %s d %s reg %q",
    r.lines[1] or "",
    r.mode,
    vim.inspect(r.anchor, { newline = "", indent = "" }),
    vim.inspect(r.cursor, { newline = "", indent = "" }),
    vim.inspect(r.lines, { newline = "", indent = "" }),
    r.register
  )
end

-- the columns of the text that are the border of a piece or in the middle of one, and the last
-- character
local function places(text)
  local cols = char_cols(text)
  if FULL then
    return cols
  end
  local out = {}
  for index, col in ipairs(cols) do
    if index == 1 or index == #cols or index % 3 == 0 then
      out[#out + 1] = col
    end
  end
  return out
end

local VMODES = { "v", "V", "<C-v>" }
local OBJECTS = { "is", "as" }
local COUNTS = FULL and { "", "2" } or { "", "2" }

local function check(label, cells, failures)
  local shown = {}
  for index = 1, math.min(#failures, 10) do
    shown[index] = failures[index]
  end
  eq(table.concat(shown, "\n"), "", { fail_reason = label .. ": " .. #failures .. " of " .. cells .. " cells differ" })
  eq(cells > 0, true)
end

-- No text begins with spaces: the reader begins a text at its first non-blank, so the spaces are
-- the label's and not part of the first piece as in Vim.
-- No text ends in a one-character sentence with no end of its own either: with the cursor on the
-- space before it `as` and `2as` in Visual mode, from a selection of that space alone, select the two
-- characters before the cursor in Vim, which is a defect of Vim's and not copied (see the case below).
local TEXTS = {
  TEXT,
  "Lead. Two  gaps.   Tre",
  "Åke ö. Är det så? Ja",
  "Fråga? Ja! Nej.",
  "A. B. Cc",
  "En",
}

for _, selection in ipairs({ "inclusive", "exclusive", "old" }) do
  T["selection=" .. selection .. ": is and as in Visual mode on one line are Vim's"] = function()
    SELECTION = selection
    local failures, cells = {}, 0
    for _, text in ipairs(TEXTS) do
      local cols = places(text)
      for _, vmode in ipairs(VMODES) do
        for _, object in ipairs(OBJECTS) do
          for _, count in ipairs(COUNTS) do
            for _, a in ipairs(cols) do
              for _, c in ipairs(cols) do
                local keys = count .. object
                local native, ours = both({ text }, { 1, a }, { 1, c }, vmode, keys)
                cells = cells + 1
                if not vim.deep_equal(native, ours) then
                  failures[#failures + 1] = string.format(
                    "%q %s %s anchor %d cursor %d: Vim %s, ours %s",
                    text,
                    vmode,
                    keys,
                    a,
                    c,
                    show(native),
                    show(ours)
                  )
                end
              end
            end
          end
        end
      end
    end
    SELECTION = "inclusive"
    check("one line", cells, failures)
  end
end

T["as on the space before a last sentence of one character takes the space and the sentence"] = function()
  SELECTION = "inclusive"
  open({ PREFIX .. "A. B. C" }, true)
  local at = #PREFIX
  local result = run({ 1, at + 5 }, { 1, at + 5 }, "v", "as", #PREFIX)
  eq(result.lines[1], "A. B.")
  eq(result.register, " C")
  open({ PREFIX .. "A. B. C" }, true)
  result = run({ 1, at + 2 }, { 1, at + 2 }, "v", "2as", #PREFIX)
  eq(result.lines[1], "A.")
  eq(result.register, " B. C")
end

-- The cells where ours is not Vim's, and what ours does (the sentences of a line are read per line,
-- so the line break is no part of a sentence): an anchor on another line is before the whole text of
-- the cursor's line (an earlier line) or after it (a later one), and an anchor in the timestamp or
-- the label is before it.
local function ours_at(lines, anchor, cursor, keys)
  open(lines, true)
  vim.api.nvim_win_set_cursor(0, anchor)
  vim.api.nvim_feedkeys(typed("v"), "tx", false)
  vim.api.nvim_win_set_cursor(0, cursor)
  vim.api.nvim_feedkeys(typed(keys), "tx", false)
  local a, c = vim.fn.getpos("v"), vim.fn.getpos(".")
  vim.cmd("normal! \27")
  return { a[2], a[3] - 1 }, { c[2], c[3] - 1 }
end

T["is with the anchor on an earlier line grows the selection forward, to the end of the sentence"] = function()
  SELECTION = "inclusive"
  local at = #PREFIX
  local anchor, cursor = ours_at({ PREFIX .. TEXT, PREFIX .. OTHER }, { 1, at + 3 }, { 2, at + 2 }, "is")
  eq(anchor, { 1, at + 3 })
  eq(cursor, { 2, at + 5 })
  anchor, cursor = ours_at({ PREFIX .. TEXT, PREFIX .. OTHER }, { 1, at + 3 }, { 2, at + 5 }, "is")
  eq(cursor, { 2, at + 6 })
end

T["is with the anchor on a later line grows the selection backward, to the start of the sentence"] = function()
  SELECTION = "inclusive"
  local at = #PREFIX
  local anchor, cursor = ours_at({ PREFIX .. TEXT, PREFIX .. OTHER }, { 2, at + 3 }, { 1, at + 10 }, "is")
  eq(anchor, { 2, at + 3 })
  eq(cursor, { 1, at + 8 })
  anchor, cursor = ours_at({ PREFIX .. TEXT, PREFIX .. OTHER }, { 2, at + 3 }, { 1, at + 8 }, "is")
  eq(cursor, { 1, at + 7 })
end

T["is with the anchor in the timestamp grows the selection forward from the cursor"] = function()
  SELECTION = "inclusive"
  local at = #PREFIX
  local anchor, cursor = ours_at({ PREFIX .. TEXT }, { 1, 3 }, { 1, at + 2 }, "is")
  eq(anchor, { 1, 3 })
  eq(cursor, { 1, at + 6 })
  anchor, cursor = ours_at({ PREFIX .. TEXT }, { 1, 3 }, { 1, at + 6 }, "as")
  eq(cursor, { 1, at + 13 })
end

return T

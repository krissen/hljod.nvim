-- The word and sentence keys (lua/hljod/motions.lua): what the issue (krissen/hljod.nvim#55) and
-- its decisions say, as tables of what happens. The oracles over every kind of line are in
-- test_motions.lua; this file has the rules that are not Vim's (sentences, the stop at the end of
-- the text of a line, the jump mark) and how the keys are installed.

local eq = MiniTest.expect.equality
local motions = require("hljod.motions")
local config = require("hljod.config")

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.fn.setreg('"', "")
      config.current = vim.deepcopy(config.defaults)
      pcall(vim.keymap.del, "n", "w")
      pcall(vim.keymap.del, "n", ")")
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
  if attach ~= false then
    motions.attach(0)
  end
end

--- The byte column (0-based) of the `nth` occurrence of `needle` in line `row` of the buffer.
local function at(row, needle, nth)
  local line = vim.api.nvim_buf_get_lines(0, row - 1, row, true)[1]
  local from = 1
  local found
  for _ = 1, nth or 1 do
    found = line:find(needle, from, true)
    assert(found, needle .. " is not in " .. line)
    from = found + 1
  end
  return found - 1
end

local function type_at(row, col, keys)
  vim.api.nvim_win_set_cursor(0, { row, col })
  vim.api.nvim_feedkeys(typed(keys), "tx", false)
  return vim.api.nvim_win_get_cursor(0)
end

local function lines_now()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

-- The transcript the tables below read.
local LINES = {
  "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Ja, precis. Det tyckte jag var kul.", -- 1: three sentences
  "[00:02.00] SPEAKER_01: Och sen två besök, eller tre", -- 2: no full stop at the end
  "SPEAKER_00: Okej. Bra", -- 3: an untimed label
  "[00:04.00] Hej", -- 4: no label
  "", -- 5: an empty line
  "[00:05.00] SPEAKER_01: på.. eh två besök. Nej... vet inte (2 s) kanske. Huset= sedan. Så.", -- 6: pauses
  "[00:06.00] SPEAKER_00: *Ja.* Nej. ↑Så.↑ [hesitantly: Ja.] Okej.", -- 7: marks
}

-- ---------------------------------------------------------------------------
-- Words
-- ---------------------------------------------------------------------------

T["words: w, e, b and ge walk from text to text over the line ends"] = function()
  open(LINES)
  eq(type_at(2, at(2, "eller tre") + 6, "w"), { 3, #"SPEAKER_00: " })
  eq(type_at(3, at(3, "Bra"), "w"), { 4, #"[00:04.00] " })
  eq(type_at(4, at(4, "Hej"), "w"), { 5, 0 }) -- an empty line is a stop
  eq(type_at(5, 0, "w"), { 6, #"[00:05.00] SPEAKER_01: " })
  eq(type_at(2, #"[00:02.00] SPEAKER_01: ", "b"), { 1, #LINES[1] - 1 })
  eq(type_at(2, #"[00:02.00] SPEAKER_01: ", "ge"), { 1, #LINES[1] - 1 })
  eq(type_at(2, #LINES[2] - 1, "e"), { 3, #"SPEAKER_00: Okej" - 1 })
  eq(type_at(6, #"[00:05.00] SPEAKER_01: ", "3w"), { 6, at(6, "två") })
  eq(type_at(2, at(2, "eller tre") + 6, "3w"), { 3, at(3, "Bra") })
  eq(type_at(3, #"SPEAKER_00: ", "2b"), { 2, at(2, "eller") })
end

T["words: a line that is only a label has no text and is passed over, as is a blank one"] = function()
  open({ "[00:01.00] SPEAKER_00: Ett", "[00:02.00] SPEAKER_01:", "   ", "[00:03.00] SPEAKER_00: Tre" })
  eq(type_at(1, at(1, "Ett"), "w"), { 4, #"[00:03.00] SPEAKER_00: " })
  eq(type_at(4, #"[00:03.00] SPEAKER_00: ", "b"), { 1, at(1, "Ett") })
end

T["words: on a line with no text the keys go on to the next text, in either direction"] = function()
  open({ "[00:01.00] SPEAKER_00: Ett", "[00:02.00] SPEAKER_01:", "[00:03.00] SPEAKER_00: Tre" })
  eq(type_at(2, 5, "w"), { 3, #"[00:03.00] SPEAKER_00: " })
  eq(type_at(2, 5, "b"), { 1, at(1, "Ett") })
  eq(type_at(2, 5, "e"), { 3, #"[00:03.00] SPEAKER_00: Tre" - 1 })
end

T["words: the cursor in the timestamp or the label gets Vim's own key, for the whole count"] = function()
  local lines = { "[00:01.00] SPEAKER_00: Ja, den första", "[00:02.00] SPEAKER_01: Nej" }
  for _, case in ipairs({
    { 1, 0, "w" },
    { 1, 3, "3w" },
    { 1, 12, "2w" },
    { 1, 20, "w" },
    { 2, 5, "b" },
    { 2, 14, "e" },
  }) do
    open(lines, false)
    local native = type_at(case[1], case[2], case[3])
    open(lines, true)
    eq(type_at(case[1], case[2], case[3]), native, case[3] .. " from " .. case[2])
  end
end

T["words: counts stop at the end of the buffer, and going back at the first character of its text"] = function()
  open(LINES)
  eq(type_at(7, #"[00:06.00] SPEAKER_00: ", "99w"), { 7, #LINES[7] - 1 })
  eq(type_at(2, #"[00:02.00] SPEAKER_01: ", "99b"), { 1, #"[00:01.00] SPEAKER_00: " })
end

-- ---------------------------------------------------------------------------
-- Operators never take a timestamp or a label
-- ---------------------------------------------------------------------------

T["operators: a count over the end of the line stops there, for dw, de, d), y and c"] = function()
  local want = { "[00:02.00] SPEAKER_01: Och sen två ", "[00:02.00] SPEAKER_01: Och sen två besök, eller tre" }
  for _, keys in ipairs({ "d2w", "d5w", "d9W", "d9e" }) do
    open(LINES)
    type_at(2, at(2, "besök"), keys)
    eq(lines_now()[2]:sub(1, #want[1]), want[1], keys)
    eq(#lines_now(), #LINES, keys .. " joined lines")
    eq(lines_now()[3], LINES[3], keys)
  end
  open(LINES)
  type_at(2, at(2, "två"), "y9w")
  eq(vim.fn.getreg('"'), "två besök, eller tre")
  open(LINES)
  type_at(2, at(2, "två"), "c9w<Esc>")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: Och sen ")
  eq(lines_now()[3], LINES[3])
end

T["operators: backwards they stop at the first character of the text, and from there take nothing"] = function()
  for _, keys in ipairs({ "db", "dB", "dge", "dgE", "d(", "yb", "cb", "cge", "c(", ">b" }) do
    open(LINES)
    local before = lines_now()
    type_at(2, #"[00:02.00] SPEAKER_01: ", keys .. "<Esc>")
    eq(lines_now(), before, keys .. " changed the buffer")
    eq(vim.fn.getreg('"'), "", keys .. " yanked")
    eq(vim.api.nvim_get_mode().mode, "n", keys)
  end
  open(LINES)
  type_at(2, at(2, "sen") + 1, "d5b")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: en två besök, eller tre")
  open(LINES)
  type_at(2, at(2, "sen"), "d9(")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: sen två besök, eller tre")
end

T["operators: the whole text goes with a count, the label and the timestamp stay"] = function()
  open(LINES)
  type_at(1, #"[00:01.00] SPEAKER_00: ", "d99w")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: ")
  open(LINES)
  type_at(2, #LINES[2] - 1, "d99b")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: e")
end

T["operators: in the label Vim's own keys take what they take"] = function()
  open(LINES)
  type_at(1, at(1, "SPEAKER"), "dw")
  eq(lines_now()[1], "[00:01.00] : Ja, den första var jag med på. Ja, precis. Det tyckte jag var kul.")
end

T["operators: cw asks about the whole character under the cursor (a ring, a quote, a no-break space)"] = function()
  local text = "åter ”hej” a\194\160b ö"
  local prefix = "[00:01.00] SPEAKER_00: "
  local failures = {}
  local col = 0
  while col < #text do
    for _, keys in ipairs({ "cwX<Esc>", "cWX<Esc>", "dw", "cw<Esc>" }) do
      open({ text }, false)
      type_at(1, col, keys)
      local native = lines_now()[1]
      open({ prefix .. text }, true)
      type_at(1, #prefix + col, keys)
      if lines_now()[1] ~= prefix .. native then
        failures[#failures + 1] = keys .. " at " .. col
      end
    end
    col = col + #vim.fn.strpart(text, col, 1, 1)
  end
  eq(failures, {})
end

T["operators: dVw takes the line, d<C-v>w a block, as in Vim"] = function()
  open(LINES)
  type_at(2, at(2, "sen"), "dVw")
  eq(#lines_now(), #LINES - 1)
  eq(lines_now()[2], LINES[3])
end

T["operators: dot repeats, also after a count that stopped at the end of the line"] = function()
  open(LINES)
  type_at(1, #"[00:01.00] SPEAKER_00: ", "dw.")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: den första var jag med på. Ja, precis. Det tyckte jag var kul.")
  open(LINES)
  type_at(2, at(2, "två"), "d9w")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: Och sen ")
  type_at(1, #"[00:01.00] SPEAKER_00: ", "d9w")
  type_at(2, #"[00:02.00] SPEAKER_01: ", ".")
  eq(lines_now()[2], "[00:02.00] SPEAKER_01: ")
  eq(lines_now()[3], LINES[3])
  open(LINES)
  type_at(1, #"[00:01.00] SPEAKER_00: ", "cwX<Esc>w.")
  eq(lines_now()[1]:sub(1, 30), "[00:01.00] SPEAKER_00: XX den ")
end

T["macros: the keys work in one, and a key that cannot move ends it"] = function()
  open({ "[00:01.00] SPEAKER_00: a b c" })
  vim.api.nvim_win_set_cursor(0, { 1, #"[00:01.00] SPEAKER_00: " })
  vim.api.nvim_feedkeys(typed("qqxwq"), "tx", false)
  vim.api.nvim_feedkeys(typed("20@q"), "tx", false)
  -- x on each of the three words, then w cannot move at the end and the macro stops
  eq(lines_now()[1], "[00:01.00] SPEAKER_00:   ")
  open({ "[00:01.00] SPEAKER_00: a b c", "[00:02.00] SPEAKER_01: d e" })
  vim.api.nvim_win_set_cursor(0, { 1, #"[00:01.00] SPEAKER_00: " })
  vim.api.nvim_feedkeys(typed("qqxwq"), "tx", false)
  vim.api.nvim_feedkeys(typed("20@q"), "tx", false)
  eq(lines_now(), { "[00:01.00] SPEAKER_00:   ", "[00:02.00] SPEAKER_01:  " })
end

-- ---------------------------------------------------------------------------
-- Sentences
-- ---------------------------------------------------------------------------

--- The columns `)` visits from the beginning of the text of `row`, as "row:text" of the first
--- words, until the cursor stops moving.
local function visits(row, key, only_row)
  local out = {}
  local col = #(vim.api.nvim_buf_get_lines(0, row - 1, row, true)[1]:match("^%b[] [%w_]*: ") or "")
  vim.api.nvim_win_set_cursor(0, { row, col })
  for _ = 1, 12 do
    local before = vim.api.nvim_win_get_cursor(0)
    vim.api.nvim_feedkeys(typed(key), "tx", false)
    local now = vim.api.nvim_win_get_cursor(0)
    if vim.deep_equal(before, now) or (only_row and now[1] ~= row) then
      break
    end
    out[#out + 1] = now[1]
      .. ":"
      .. vim.api.nvim_buf_get_lines(0, now[1] - 1, now[1], true)[1]:sub(now[2] + 1, now[2] + 4)
  end
  return out
end

T["sentences: ) walks from sentence to sentence and from line to line, an empty line is a stop"] = function()
  open(LINES)
  eq(
    visits(1, ")"),
    { "1:Ja, ", "1:Det ", "2:Och ", "3:Okej", "3:Bra", "4:Hej", "5:", "6:på.", "6:Nej.", "6:Huse", "6:Så.", "7:*Ja." }
  )
end

T["sentences: ( walks back to the beginning of the sentence, then to the last one of the line above"] = function()
  open(LINES)
  vim.api.nvim_win_set_cursor(0, { 3, #LINES[3] - 1 })
  local out = {}
  for _ = 1, 6 do
    vim.api.nvim_feedkeys(typed("("), "tx", false)
    local now = vim.api.nvim_win_get_cursor(0)
    out[#out + 1] = now[1] .. ":" .. LINES[now[1]]:sub(now[2] + 1, now[2] + 4)
  end
  eq(out, { "3:Bra", "3:Okej", "2:Och ", "1:Det ", "1:Ja, ", "1:Ja, " })
end

T["sentences: two dots, three dots, a timed pause and = end nothing; a mark belongs to its sentence"] = function()
  open(LINES)
  -- "på.. eh två besök." is one sentence, as is "Nej... vet inte (2 s) kanske." and "Huset= sedan."
  eq(visits(6, ")", true), { "6:Nej.", "6:Huse", "6:Så." })
  -- "[hesitantly: Ja.] Okej." is one: a full stop inside a mark ends nothing
  eq(visits(7, ")", true), { "7:Nej.", "7:↑S", "7:[hes", "7:." }) -- the last: ) at the end of the buffer goes to its last character
end

T["sentences: counts walk over line ends, and stop at the last character of the buffer"] = function()
  open(LINES)
  eq(type_at(1, #"[00:01.00] SPEAKER_00: ", "3)"), { 2, #"[00:02.00] SPEAKER_01: " })
  eq(type_at(1, #"[00:01.00] SPEAKER_00: ", "99)"), { 7, #LINES[7] - 1 })
  eq(type_at(2, #"[00:02.00] SPEAKER_01: ", "99("), { 1, #"[00:01.00] SPEAKER_00: " })
end

T["a forced `is` and `as` take what Vim's take"] = function()
  local prefix, text = "[00:01.00] SPEAKER_00: ", "Ett. Två. Tre."
  for _, col in ipairs({ 0, text:find("Två") - 1, text:find("Tre") - 1 }) do
    for _, keys in ipairs({ "dvis", "dvas", "dVis", "dVas", "d<C-v>is", "d<C-v>as" }) do
      open({ text }, false)
      type_at(1, col, keys)
      local native = { lines_now()[1], (vim.fn.getreg('"'):gsub("%s+$", "")), vim.fn.getregtype('"'):sub(1, 1) }
      open({ prefix .. text })
      type_at(1, #prefix + col, keys)
      local ours = { lines_now()[1], (vim.fn.getreg('"'):gsub("%s+$", "")), vim.fn.getregtype('"'):sub(1, 1) }
      -- `V` takes the line, prefix and all
      if keys:sub(2, 2) == "V" then
        ours[2] = ours[2]:sub(#prefix + 1)
      else
        ours[1] = ours[1]:sub(#prefix + 1)
      end
      eq({ keys, col, ours }, { keys, col, native })
    end
  end
end

T["an operator leaves the marks of the last Visual area as they were"] = function()
  for _, keys in ipairs({ "cwX<Esc>", "de", "dis", "dw" }) do
    open({ "[00:00.00] a b c d" })
    local first = at(1, "a b")
    type_at(1, first, "vl<Esc>")
    type_at(1, first + 4, keys)
    vim.wait(20)
    eq({ keys, vim.fn.getpos("'<")[3], vim.fn.getpos("'>")[3] }, { keys, first + 1, first + 2 })
  end
end

T["two cancels before the event loop gets a turn leave 'cpoptions' as it was"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  local cpoptions = vim.o.cpoptions
  for _, keys in ipairs({ ".", "@q" }) do
    open({ prefix .. "a b c" })
    vim.fn.setreg("q", "db")
    type_at(1, #prefix + 2, "db")
    vim.api.nvim_win_set_cursor(0, { 1, #prefix })
    pcall(vim.cmd --[[@as function]], "normal " .. keys) -- the interrupt() that ends a macro reaches the caller
    pcall(vim.cmd --[[@as function]], "normal " .. keys) -- the interrupt() that ends a macro reaches the caller
    vim.wait(20)
    eq({ keys, vim.o.cpoptions, lines_now()[1] }, { keys, cpoptions, prefix .. "b c" })
  end
end

T["what is put back after an operator is back before the next keys"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  local function marks()
    return { vim.fn.getpos("'<")[3], vim.fn.getpos("'>")[3] }
  end
  for _, again in ipairs({ "dw", ".", "vl\27" }) do
    open({ prefix .. "a b c d e f" })
    type_at(1, #prefix + 4, "vl\27")
    local before = marks()
    vim.api.nvim_win_set_cursor(0, { 1, #prefix })
    vim.cmd("normal de")
    vim.cmd("normal " .. vim.keycode(again == "vl\27" and "vl<Esc>" or again))
    if again == "vl\27" then
      before = marks()
    end
    vim.wait(20)
    eq({ again, marks() }, { again, before })
  end
  -- a cancel by `.`: nothing of it is left for the script that goes on
  open({ prefix .. "a b c" })
  local cpoptions = vim.o.cpoptions
  type_at(1, #prefix + 2, "db")
  vim.api.nvim_win_set_cursor(0, { 1, #prefix })
  vim.cmd("normal .")
  eq(vim.o.cpoptions, cpoptions)
  vim.wait(20)
end

T["a key that fails in a macro ends the macro, not the command that runs it"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  -- `w` with nowhere to go, plain and in Visual mode (where the macro must not touch the numbers):
  -- the `x` after it is not run
  for _, macro in ipairs({ "$wx", "v$wx" }) do
    open({ prefix .. "ett 1", prefix .. "två 2" })
    vim.cmd("2")
    open({ prefix .. "ett 1" })
    vim.fn.setreg("q", macro)
    vim.cmd("messages clear")
    local ok = pcall(vim.cmd --[[@as function]], "%normal @q")
    local reported = vim.api.nvim_exec2("messages", { output = true }).output
    vim.cmd("normal! " .. vim.keycode("<Esc>"))
    eq({ macro, ok, reported, lines_now()[1] }, { macro, true, "", prefix .. "ett 1" })
  end
  -- `.` that cancels, in a macro over lines: that line is left, the next one is done
  open({ prefix .. "a b c", "   ", prefix .. "d e f" })
  type_at(1, #prefix, "dw")
  vim.fn.setreg("q", "0" .. #prefix .. "l.")
  vim.cmd("2,3normal @q")
  eq(lines_now(), { prefix .. "b c", "   ", prefix .. "e f" })
end

T["a key that fails after insert-mode CTRL-O in a macro writes nothing"] = function()
  local prefix = "[00:01.00] SPEAKER_00: "
  -- where each key has nowhere to go: forward after the last character, back at the first
  for _, case in ipairs({ { "a", "$", { "w", "W", "e", "E", ")" } }, { "i", "", { "b", "B", "ge", "gE", "(" } } }) do
    for _, key in ipairs(case[3]) do
      open({ prefix .. "x" })
      type_at(1, #prefix, "aZZ<Esc>") -- an inserted text, which CTRL-A would insert again
      vim.fn.setreg("q", vim.keycode(case[1] .. "<C-o>" .. key .. "Q<Esc>"))
      vim.cmd("messages clear")
      type_at(1, case[2] == "$" and #prefix + 2 or #prefix, "@q")
      eq({ key, lines_now() }, { key, { prefix .. "xZZ" } })
    end
  end
end

T["a character is Vim's, with what is composed onto it"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  -- a heart with a variation selector, a joined emoji, a decomposed å
  for _, text in ipairs({
    "\226\157\164\239\184\143 ja",
    "\240\159\145\169\226\128\141\240\159\148\172 ja",
    "sa\204\138 ja",
  }) do
    for _, keys in ipairs({ "dw", "de", "dve", "x", "wx", "ex", "$bx" }) do
      open({ text }, false)
      type_at(1, 0, keys)
      local native = { lines_now()[1], vim.fn.getreg('"') }
      open({ prefix .. text })
      type_at(1, #prefix, keys)
      eq({ keys, lines_now()[1]:sub(#prefix + 1), vim.fn.getreg('"') }, { keys, native[1], native[2] })
    end
  end
end

T["sentences: a count one past the NUL lands on it only where the buffer ends a sentence"] = function()
  -- `v` lets the cursor stand on the NUL; from the last character, one step reaches it
  for _, case in ipairs({ { "Ett. Ja", 0 }, { "Ett. Ja.", 1 }, { 'Ett. "Ja?" ', 1 } }) do
    open({ "[00:01.00] SPEAKER_00: " .. case[1] })
    local last = #lines_now()[1] - 1
    vim.api.nvim_win_set_cursor(0, { 1, last })
    vim.api.nvim_feedkeys(typed("v2)"), "tx", false)
    eq({ case[1], vim.api.nvim_win_get_cursor(0)[2] - last }, { case[1], case[2] })
    vim.cmd("normal! \27")
  end
end

T["sentences: d) c) and y) stop at the end of the line, d( at the first character"] = function()
  open(LINES)
  type_at(1, at(1, "Det"), "d)")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Ja, precis. ")
  eq(lines_now()[2], LINES[2])
  open(LINES)
  type_at(1, at(1, "Ja, den"), "d9)")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: ")
  eq(lines_now()[2], LINES[2])
  open(LINES)
  type_at(1, at(1, "Det") + 4, "d(")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Ja, precis. tyckte jag var kul.")
  open(LINES)
  type_at(1, at(1, "Ja, precis"), "y2)")
  eq(vim.fn.getreg('"'), "Ja, precis. Det tyckte jag var kul.")
end

T["sentences: ) and ( set the previous context mark, w and its kin do not"] = function()
  open(LINES)
  local start = #"[00:01.00] SPEAKER_00: "
  vim.api.nvim_buf_set_mark(0, "'", 3, 0, {})
  vim.api.nvim_win_set_cursor(0, { 1, start })
  vim.api.nvim_feedkeys(typed("wwwe"), "tx", false)
  eq(vim.api.nvim_buf_get_mark(0, "'"), { 3, 0 })
  vim.api.nvim_win_set_cursor(0, { 1, start })
  vim.api.nvim_feedkeys(typed(")"), "tx", false)
  eq(vim.api.nvim_buf_get_mark(0, "'"), { 1, start })
  vim.api.nvim_feedkeys(typed("2)"), "tx", false)
  eq(vim.api.nvim_buf_get_mark(0, "'"), { 1, at(1, "Ja, precis") })
  vim.api.nvim_feedkeys(typed("("), "tx", false)
  eq(vim.api.nvim_buf_get_mark(0, "'"), { 2, #"[00:02.00] SPEAKER_01: " })
  -- an operator is no jump
  vim.api.nvim_buf_set_mark(0, "'", 3, 0, {})
  type_at(1, at(1, "Det"), "d)")
  eq(vim.api.nvim_buf_get_mark(0, "'"), { 3, 0 })
end

T["sentences: the cursor in the label gets Vim's own ) and ("] = function()
  local lines = { "[00:01.00] SPEAKER_00: Ja. Nej.", "[00:02.00] SPEAKER_01: Sedan." }
  open(lines, false)
  local native = type_at(1, 3, "2)")
  open(lines, true)
  eq(type_at(1, 3, "2)"), native)
end

-- ---------------------------------------------------------------------------
-- is and as
-- ---------------------------------------------------------------------------

local OBJECTS = {
  { "dis", 1, "Ja, precis", "[00:01.00] SPEAKER_00: Ja, den första var jag med på.  Det tyckte jag var kul." },
  { "das", 1, "Ja, precis", "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Det tyckte jag var kul." },
  { "das", 1, "Det", "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Ja, precis." },
  { "dis", 1, "Det", "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Ja, precis. " },
  { "d2as", 1, "Ja, den", "[00:01.00] SPEAKER_00: Det tyckte jag var kul." },
  { "d2is", 1, "Ja, den", "[00:01.00] SPEAKER_00: Ja, precis. Det tyckte jag var kul." },
  { "das", 2, "Och", "[00:02.00] SPEAKER_01: " },
  { "dis", 6, "Nej...", "[00:05.00] SPEAKER_01: på.. eh två besök.  Huset= sedan. Så." },
}

for index, case in ipairs(OBJECTS) do
  T["objects " .. index .. ": " .. case[1] .. " in line " .. case[2] .. " from " .. case[3]] = function()
    open(LINES)
    type_at(case[2], at(case[2], case[3]) + 1, case[1])
    eq(lines_now()[case[2]], case[4])
    eq(#lines_now(), #LINES)
  end
end

T["objects: on the blanks between two sentences, is takes the blanks and as the blanks and the next sentence"] = function()
  open(LINES)
  type_at(1, at(1, "på.") + #"på.", "dis")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på.Ja, precis. Det tyckte jag var kul.")
  open(LINES)
  type_at(1, at(1, "på.") + #"på.", "das")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på. Det tyckte jag var kul.")
end

T["objects: visual mode selects, and the next is grows the selection by a piece"] = function()
  open(LINES)
  vim.api.nvim_win_set_cursor(0, { 1, at(1, "Ja, precis") })
  vim.api.nvim_feedkeys(typed("visd"), "tx", false)
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på.  Det tyckte jag var kul.")
  open(LINES)
  vim.api.nvim_win_set_cursor(0, { 1, at(1, "Ja, precis") })
  vim.api.nvim_feedkeys(typed("vasasd"), "tx", false)
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på. ")
end

T["objects: in the label Vim's own is and as"] = function()
  local lines = { "[00:01.00] SPEAKER_00: Ja. Nej.", "x" }
  open(lines, false)
  vim.api.nvim_win_set_cursor(0, { 1, 3 })
  vim.api.nvim_feedkeys(typed("dis"), "tx", false)
  local native = lines_now()
  open(lines, true)
  vim.api.nvim_win_set_cursor(0, { 1, 3 })
  vim.api.nvim_feedkeys(typed("dis"), "tx", false)
  eq(lines_now(), native)
end

-- ---------------------------------------------------------------------------
-- Comments in brackets (hljod.nvim#60, #65): the keys ask the parser where the text begins
-- ---------------------------------------------------------------------------

local COMMENTS = {
  { "[00:01.00] SPEAKER_00: ", "Ja." },
  { "[00:02.00] ", "[refers to: the headmaster] yes" },
  { "", "[refers to: the headmaster] yes" },
  { "", "[2 people laugh] Yes." },
  { "", "[00:o4.00] SPEAKER_00: damaged" },
  { "[00:06.00] SPEAKER_01: ", "Ja. [refers to: him] Nej. Okej." },
  { "[00:07.00] SPEAKER_00: ", "[refers to: the headmaster] yes" },
}

local function comment_lines(with_prefix)
  local out = {}
  for _, row in ipairs(COMMENTS) do
    out[#out + 1] = (with_prefix and row[1] or "") .. row[2]
  end
  return out
end

T["comments: the parser says where the text of each line begins"] = function()
  local reader = require("hljod.parser").text_reader(comment_lines(true))
  for index, row in ipairs(COMMENTS) do
    eq(reader.span(index), #row[1], "line " .. index)
  end
end

T["comments: the word keys and the operators are Vim's on the text alone"] = function()
  local failures = {}
  local text_only = comment_lines(false)
  local with = comment_lines(true)
  for _, keys in ipairs({ "w", "3w", "b", "3b", "e", "ge", "W", "B", "dw", "d3w", "yw", "cwX<Esc>", "db", "dW" }) do
    for index, row in ipairs(COMMENTS) do
      local col = 0
      while col < #row[2] do
        -- an operator is compared on a line of its own, as in test_motions.lua
        local single = keys:sub(1, 1) == "d" or keys:sub(1, 1) == "y" or keys:sub(1, 1) == "c"
        open(single and { row[2] } or text_only, false)
        local native = type_at(single and 1 or index, col, keys)
        local native_lines = lines_now()
        open(with, true)
        local ours = type_at(index, #row[1] + col, keys)
        local ours_col = ours[2] - #(COMMENTS[ours[1]] or { "" })[1]
        local want_row = single and index or native[1]
        local want_lines = with
        if single then
          want_lines = vim.deepcopy(with)
          want_lines[index] = row[1] .. native_lines[1]
        end
        if
          ours[1] ~= want_row
          or (not single and ours_col ~= native[2])
          or not vim.deep_equal(lines_now(), want_lines)
        then
          failures[#failures + 1] = string.format("%s from (%d,%d)", keys, index, col)
        end
        col = col + #vim.fn.strpart(row[2], col, 1, 1)
      end
    end
  end
  eq(failures, {})
end

T["comments: ) ( and is see a comment as part of its sentence"] = function()
  open(comment_lines(true))
  local row = 6
  local start = #COMMENTS[row][1]
  -- Ja. | [refers to: him] Nej. | Okej.
  eq(type_at(row, start, ")"), { row, at(row, "[refers") })
  eq(type_at(row, start, "2)"), { row, at(row, "Okej") })
  eq(type_at(row, at(row, "Okej"), "("), { row, at(row, "[refers") })
  type_at(row, at(row, "him") + 1, "dis")
  eq(lines_now()[row], COMMENTS[row][1] .. "Ja.  Okej.")
  open(comment_lines(true))
  type_at(row, at(row, "him") + 1, "das")
  eq(lines_now()[row], COMMENTS[row][1] .. "Ja. Okej.")
  -- A line that begins with a comment: the comment is the first sentence.
  open(comment_lines(true))
  eq(type_at(4, 0, ")"), { 5, 0 }) -- one sentence, so ) goes on to the next text
  open(comment_lines(true))
  type_at(7, #COMMENTS[7][1], "d)")
  eq(lines_now()[7], COMMENTS[7][1])
end

-- ---------------------------------------------------------------------------
-- Files without timestamps
-- ---------------------------------------------------------------------------

T["a file without a timestamp: every key is Vim's own, sentences and objects included"] = function()
  local lines = { "Ja. Nej", "SPEAKER_00: Okej. Bra.", "", "Slut" }
  for _, keys in ipairs({ ")", "2)", "(", "d)", "dis", "das", "d2w", "d3b", "vasd" }) do
    open(lines, false)
    local native = { type_at(2, 13, keys), lines_now() }
    open(lines, true)
    eq({ type_at(2, 13, keys), lines_now() }, native, keys)
  end
end

-- ---------------------------------------------------------------------------
-- Installing the keys
-- ---------------------------------------------------------------------------

local function mapped(mode, lhs)
  local found = vim.fn.maparg(lhs, mode, false, true)
  return type(found) == "table" and found.desc ~= nil and found.desc:find("hljod motions", 1, true) == 1
end

T["keys: every key is mapped in the modes it belongs in, buffer-locally"] = function()
  open(LINES)
  for _, key in ipairs({ "w", "b", "e", "ge", "W", "B", "E", "gE", ")", "(" }) do
    for _, mode in ipairs({ "n", "x", "o" }) do
      eq(mapped(mode, key), true, mode .. " " .. key)
    end
  end
  for _, key in ipairs({ "is", "as" }) do
    eq(mapped("x", key), true)
    eq(mapped("o", key), true)
    eq(mapped("n", key), false)
  end
  vim.cmd("enew!")
  eq(mapped("n", "w"), false)
end

T["keys: words and sentences are turned off separately"] = function()
  config.current.motions = { words = false, sentences = true }
  open(LINES)
  eq(mapped("n", "w"), false)
  eq(mapped("o", "e"), false)
  eq(mapped("n", ")"), true)
  eq(mapped("x", "is"), true)
  config.current.motions = { words = true, sentences = false }
  open(LINES)
  eq(mapped("n", "w"), true)
  eq(mapped("n", ")"), false)
  eq(mapped("o", "as"), false)
  config.current.motions = { words = false, sentences = false }
  open(LINES)
  eq(mapped("n", "w"), false)
  eq(mapped("n", ")"), false)
end

T["keys: the settings are checked"] = function()
  for _, bad in ipairs({ { words = "yes" }, { paragraphs = true }, "no", { sentences = 1 } }) do
    local ok = pcall(config.setup, { motions = bad })
    eq(ok, false, vim.inspect(bad))
  end
  eq(pcall(config.setup, { motions = { words = false } }), true)
  eq(config.current.motions.sentences, true)
  config.current = vim.deepcopy(config.defaults)
end

T["keys: a mapping of the user's own, global or in the buffer, is never overwritten"] = function()
  vim.keymap.set("n", "w", "<Cmd>let g:mine = 'global w'<CR>")
  open(LINES)
  eq(mapped("n", "w"), false)
  eq(mapped("n", "b"), true)
  vim.cmd("normal w")
  eq(vim.g.mine, "global w")
  vim.keymap.del("n", "w")
  vim.cmd("enew!")
  vim.bo.bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, LINES)
  vim.keymap.set("n", ")", "<Cmd>let g:mine = 'buffer )'<CR>", { buffer = 0 })
  motions.attach(0)
  eq(mapped("n", ")"), false)
  eq(mapped("n", "("), true)
  vim.cmd("normal )")
  eq(vim.g.mine, "buffer )")
  -- Attaching again does not mistake the keys it has mapped for the user's.
  motions.attach(0)
  eq(mapped("n", "("), true)
  eq(mapped("n", "w"), true)
end

T["keys: detach takes them away, and <Plug> names work in a proofreading buffer and are Vim's elsewhere"] = function()
  open(LINES)
  motions.detach(0)
  eq(mapped("n", "w"), false)
  eq(vim.b.hljod_motions, nil)
  motions.define_plugs()
  vim.keymap.set({ "n", "x", "o" }, "gw", "<Plug>(hljod-word-w)")
  vim.keymap.set({ "n" }, "g)", "<Plug>(hljod-sentence-next)")
  vim.keymap.set({ "x", "o" }, "gs", "<Plug>(hljod-inner-sentence)")
  open(LINES, false)
  eq(type_at(2, at(2, "tre"), "gw"), { 3, 0 }) -- Vim's own w
  motions.attach(0)
  eq(type_at(2, at(2, "tre"), "gw"), { 3, #"SPEAKER_00: " })
  eq(type_at(1, #"[00:01.00] SPEAKER_00: ", "g)"), { 1, at(1, "Ja, precis") })
  type_at(1, at(1, "Ja, precis") + 1, "dgs")
  eq(lines_now()[1], "[00:01.00] SPEAKER_00: Ja, den första var jag med på.  Det tyckte jag var kul.")
  pcall(vim.keymap.del, { "n", "x", "o" }, "gw")
  pcall(vim.keymap.del, "n", "g)")
  pcall(vim.keymap.del, { "x", "o" }, "gs")
end

T["keys: a view is read once per change, and again after one"] = function()
  open(LINES)
  eq(type_at(1, #"[00:01.00] SPEAKER_00: ", "w"), { 1, #"[00:01.00] SPEAKER_00: Ja" })
  vim.api.nvim_buf_set_lines(0, 0, 1, false, { "[00:01.00] SPEAKER_00: Ja Nej" })
  eq(type_at(1, #"[00:01.00] SPEAKER_00: ", "w"), { 1, #"[00:01.00] SPEAKER_00: Ja " })
end

T["keys: detach and a second attach take away only their own mappings"] = function()
  open(LINES)
  local buffer = vim.api.nvim_get_current_buf()
  -- another plugin or the user maps keys over ours after we attached: one in normal mode, one in
  -- operator-pending mode (which ours maps as an expression)
  vim.keymap.set("n", "w", "<Cmd>let g:mine = 'later w'<CR>", { buffer = buffer, desc = "theirs" })
  vim.keymap.set("o", "e", "<Cmd>let g:mine = 'later e'<CR>", { buffer = buffer, desc = "theirs" })
  motions.attach(buffer)
  eq(vim.fn.maparg("w", "n", false, true).desc, "theirs")
  eq(vim.fn.maparg("e", "o", false, true).desc, "theirs")
  eq(mapped("n", "b"), true)
  motions.detach(buffer)
  eq(vim.fn.maparg("w", "n", false, true).desc, "theirs")
  eq(vim.fn.maparg("e", "o", false, true).desc, "theirs")
  eq(mapped("n", "b"), false)
  eq(mapped("o", "b"), false)
end

T["keys: a mapping put over ours after attach is not removed by detach"] = function()
  open(LINES)
  local buffer = vim.api.nvim_get_current_buf()
  vim.keymap.set("n", "b", "<Cmd>let g:mine = 'later b'<CR>", { buffer = buffer, desc = "theirs" })
  vim.keymap.set("o", "b", "<Cmd>let g:mine = 'later b'<CR>", { buffer = buffer, desc = "theirs" })
  motions.detach(buffer)
  eq(vim.fn.maparg("b", "n", false, true).desc, "theirs")
  eq(vim.fn.maparg("b", "o", false, true).desc, "theirs")
  eq(mapped("n", "w"), false)
end

return T

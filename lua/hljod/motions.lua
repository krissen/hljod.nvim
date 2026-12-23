-- Word and sentence keys that skip the timestamp and the speaker label (krissen/hljod.nvim#55).
-- The text of a line, and where its sentences begin, is asked of the parser (parser.text_reader,
-- parser.sentences); this file knows nothing about the format of a line. What a word is comes
-- from Neovim (`charclass()`, which follows 'iskeyword'), so it is what Vim's own keys say.
--
-- One function per key, mapped buffer-locally in normal, visual and operator-pending mode, that
-- moves the cursor itself. In operator-pending mode it also decides how far the range goes:
-- never past the end of the line the operator starts on, and never back past the first character
-- of its text, so no operator takes a timestamp or a label with it. The cursor in the timestamp or
-- the label gets Vim's own key.
local config = require("hljod.config")
local maps = require("hljod.maps")
local parser = require("hljod.parser")

local M = {}

local GROUP = "hljod motions"

-- ---------------------------------------------------------------------------
-- What the buffer says, read once per change
-- ---------------------------------------------------------------------------

local views = {}

local function labels_of(bufnr)
  local ok, session = pcall(function()
    return require("hljod.player").get_session_for_buffer(bufnr)
  end)
  return ok and session and session.clip_labels or nil
end

--- The reading of buffer `bufnr`: its lines, the text reader and what is worked out from them,
--- all of it kept until the buffer changes (or its labels, or 'iskeyword', which words depend on).
local function view_of(bufnr)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  local labels = labels_of(bufnr)
  local iskeyword = vim.bo[bufnr].iskeyword
  local view = views[bufnr]
  if view and view.tick == tick and view.labels == labels and view.iskeyword == iskeyword then
    return view
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  view = {
    tick = tick,
    labels = labels,
    iskeyword = iskeyword,
    lines = lines,
    reader = parser.text_reader(lines, labels),
    classes = {},
    words = {},
    sentences = {},
  }
  views[bufnr] = view
  return view
end

-- A character here is Vim's: with what is composed onto it (a variation selector, a joined emoji,
-- a combining ring).

--- The byte column of the character that holds byte `col` of `line` (0-based).
local function char_start(line, col)
  col = math.max(math.min(col, #line - 1), 0)
  return math.max(vim.fn.byteidx(line, vim.fn.charidx(line, col)), 0)
end

--- The stops of the words in the text of line `lnum`: { starts, ends } (0-based byte columns of
--- the first and last character of each word). A word is a run of characters of one class
--- (`charclass()`); for WORDs (`big`) it is a run of anything that is not blank.
local function stops_of(view, lnum, big)
  local cache = big and view.big or view.words
  if big and not view.big then
    view.big = {}
    cache = view.big
  end
  local hit = cache[lnum]
  if hit then
    return hit
  end
  local first, stop = view.reader.span(lnum)
  local starts, ends = {}, {}
  local previous, last, offset = 0, 0, first
  for _, char in ipairs(vim.fn.split(view.lines[lnum]:sub(first + 1, stop), "\\zs")) do
    local class = view.classes[char]
    if not class then
      class = vim.fn.charclass(char)
      view.classes[char] = class
    end
    if big and class ~= 0 then
      class = 1
    end
    if class ~= previous then
      if previous ~= 0 then
        ends[#ends + 1] = last
      end
      if class ~= 0 then
        starts[#starts + 1] = offset
      end
    end
    last, previous, offset = offset, class, offset + #char
  end
  if previous ~= 0 then
    ends[#ends + 1] = last
  end
  hit = { starts = starts, ends = ends }
  cache[lnum] = hit
  return hit
end

local function sentences_of(view, lnum)
  local hit = view.sentences[lnum]
  if not hit then
    local first, stop = view.reader.span(lnum)
    hit = parser.sentences(view.lines[lnum], first, stop)
    view.sentences[lnum] = hit
  end
  return hit
end

-- ---------------------------------------------------------------------------
-- Finding the next stop
-- ---------------------------------------------------------------------------

--- The stop after (`col`, 0-based) in line `row` or the lines below: { row, col }, or nil. `list_of`
--- gives the columns of a line (ascending); an empty line is a stop when `empty_stops`.
local function forward(view, row, col, list_of, empty_stops, here)
  for _, c in ipairs(list_of(row)) do
    if c > col or (here and c == col) then
      return row, c
    end
  end
  for r = row + 1, #view.lines do
    if view.lines[r] == "" then
      if empty_stops then
        return r, 0
      end
    else
      local list = list_of(r)
      if list[1] then
        return r, list[1]
      end
    end
  end
  return nil
end

--- The stop before `col` in line `row` or the lines above, as `forward`.
local function backward(view, row, col, list_of, empty_stops)
  local list = list_of(row)
  for index = #list, 1, -1 do
    if list[index] < col then
      return row, list[index]
    end
  end
  for r = row - 1, 1, -1 do
    if view.lines[r] == "" then
      if empty_stops then
        return r, 0
      end
    else
      list = list_of(r)
      if list[1] then
        return r, list[#list]
      end
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Planning the move, and doing it
-- ---------------------------------------------------------------------------
--
-- Every key first makes a plan from what is typed and what the buffer says, and then the plan is
-- carried out. In operator-pending mode a mapping is an expression that returns a call, and the
-- call makes the plan and carries it out, whatever it is (Vim keeps the call for `.`, so a repeat
-- plans again). A plan that cannot be carried out there is cancelled (see `cancel_operator`). In
-- the other modes one callback does both.
--
-- A plan is { kind = "native" } (Vim's own key), { kind = "cancel" } (a failing key: it cancels the
-- operator and ends a macro), or { kind = "go", row, col, inclusive, jump, count, key } (put the
-- cursor there; in operator-pending mode the range ends with the character there when `inclusive`).

--- The cursor is where Vim's own keys apply: in the timestamp or the label of a line that has text,
--- or in a file that has no timestamp at all.
local function is_native(view, row, col)
  if not view.reader.stamped then
    return true
  end
  local first, stop = view.reader.span(row)
  -- a line with no text (only a label) has nothing to be before: the keys go on to the next text
  return col < first and stop > first
end

-- A command that no mode has: Vim beeps at it, which drops a pending operator, leaves `.` as it was
-- and ends a macro, and says nothing and does not stop `:%normal` or `:g`.
local FAIL = "[\1"

--- Fail as a motion that cannot move does: it ends a macro (outside a macro nothing is said).
local function end_macro()
  if vim.fn.reg_executing() ~= "" then
    vim.api.nvim_feedkeys(FAIL, "ni", false)
  end
end

--- The end of the range of an operator that would leave the line (or has nowhere to go): the last
--- character of the line.
local function line_end(view, row)
  return row, char_start(view.lines[row], #view.lines[row] - 1)
end

--- The byte length of the character at byte column `col` of `line` (0 past the end).
local function char_len(line, col)
  return #vim.fn.matchstr(line, ".", col)
end

--- Whether the end of a Visual area leaves out the character under the cursor ('selection').
local function exclusive()
  return vim.o.selection == "exclusive"
end

--- Whether the cursor may stand on the NUL after the last character of a line, where Vim's forward
--- motions leave it when they run out of text (adjust_cursor): in Visual mode (unless 'selection' is
--- "old"), with 'virtualedit' "onemore" or "all", and in Visual block mode with "block".
local function nul_allowed(mode)
  local ve = vim.api.nvim_get_option_value("virtualedit", { win = 0 })
  local visual = mode:find("^[vV\22]") ~= nil
  return (visual and vim.o.selection ~= "old")
    or ve:find("onemore", 1, true) ~= nil
    or ve:find("all", 1, true) ~= nil
    or (mode:sub(1, 1) == "\22" and ve:find("block", 1, true) ~= nil)
end

local WORD_KEYS = {
  w = { kind = "starts", back = false, big = false, inclusive = false, empty = true },
  W = { kind = "starts", back = false, big = true, inclusive = false, empty = true },
  e = { kind = "ends", back = false, big = false, inclusive = true, empty = false },
  E = { kind = "ends", back = false, big = true, inclusive = true, empty = false },
  b = { kind = "starts", back = true, big = false, inclusive = false, empty = true },
  B = { kind = "starts", back = true, big = true, inclusive = false, empty = true },
  ge = { kind = "ends", back = true, big = false, inclusive = true, empty = true },
  gE = { kind = "ends", back = true, big = true, inclusive = true, empty = true },
}

--- The stops, count times, from the cursor. A count stops where the buffer does: at the last
--- character of the last line going forward, at the first character of the text of the first line
--- going back. Returns row, col, whether any step left the line the cursor started on (or hit the
--- end of the buffer), whether a step was taken at all, and the number of the first step that ran
--- out of text going forward, if any (where Vim leaves the cursor on the NUL after the last
--- character, see `nul_allowed`).
local function walk(view, spec, list_of, row, col, count, here)
  local start_row = row
  local left, moved, ran = false, false, nil
  for step = 1, count do
    local r, c
    if spec.back then
      r, c = backward(view, row, col, list_of, spec.empty)
    else
      r, c = forward(view, row, col, list_of, spec.empty, here and step == 1)
    end
    if not r then
      if spec.back then
        local first = view.reader.span(1)
        if row > 1 or col > first then
          r, c = 1, first
        end
      else
        left = true
        ran = ran or step
        r, c = line_end(view, #view.lines)
        if r == row and c <= col then
          r = nil
        end
      end
    end
    if not r then
      break
    end
    moved = true
    row, col = r, c
    left = left or row ~= start_row
  end
  return row, col, left, moved, ran
end

--- The plan of a key that is not under an operator: go to the stop, or fail. A forward walk that ran
--- out of text goes on to the NUL after the last character where Vim's cursor would stand there; when
--- it did not move at all that is still a failing key (it ends a macro) that has moved the cursor.
local function plan_move(view, mode, r, c, moved, ran, extra)
  if ran and nul_allowed(mode) then
    local last = #view.lines
    local nul = #view.lines[last]
    local here = vim.api.nvim_win_get_cursor(0)
    if not (here[1] == last and here[2] >= nul) then
      return vim.tbl_extend("force", { kind = "go", row = last, col = nul, inclusive = false, fail = not moved }, extra)
    end
  end
  if not moved then
    return { kind = "cancel" }
  end
  return vim.tbl_extend("force", { kind = "go", row = r, col = c, inclusive = false }, extra)
end

--- What an operator does with the walk: it never goes past the end of the line it starts on, and
--- never back past the first character of its text; from there backwards it takes nothing. Returns
--- a plan.
local function operator_plan(view, spec, mode, origin, first, row, col, left, moved, inclusive, ran)
  if spec.back then
    if origin[2] <= first then
      return { kind = "cancel" }
    end
    if row ~= origin[1] then
      row, col = origin[1], first
    end
  elseif left or not moved then
    row, col = line_end(view, origin[1])
    inclusive = true
    if col < origin[2] then
      return { kind = "cancel" }
    end
  end
  -- A motion forced with v (mode nov) is made inclusive by Vim whatever it is, so one that is
  -- inclusive by nature stops a character short to come out exclusive, as Vim's `dve` does. A
  -- backward one cannot be made exclusive this way and stays inclusive.
  if mode:sub(3, 3) == "v" and inclusive and not spec.back then
    if ran and origin[1] == #view.lines and nul_allowed(mode) then
      -- 'virtualedit' lets the motion end on the NUL after the last character, and the forced
      -- motion takes that position too: the whole rest of the line, also from its last character
      return { kind = "go", row = row, col = col, inclusive = false }
    end
    local line = view.lines[row]
    local before = col > 0 and char_start(line, col - 1) or col
    if row == origin[1] and col <= origin[2] then
      return { kind = "cancel" }
    end
    col, inclusive = before, false
  end
  return { kind = "go", row = row, col = col, inclusive = inclusive }
end

--- An operator on an empty line, which has no prefix to lose but neighbours that do: `w`, `W` and
--- `)` take the empty line, whatever the count, and nothing else is taken. A forced motion would
--- reach into the line below, so it takes nothing either.
local function empty_line_plan(view, row, key)
  if (key ~= "w" and key ~= "W" and key ~= ")") or #vim.api.nvim_get_mode().mode > 2 then
    return { kind = "cancel" }
  end
  -- the start of the line below: Vim makes such an exclusive motion linewise
  return { kind = "go", row = math.min(row + 1, #view.lines), col = 0, inclusive = false }
end

--- Whether the operator is an indent of a line whose text begins at column `first`: white space in
--- front of a timestamp or a label makes it unreadable, so it is not done.
local function indents(first)
  return first > 0 and vim.v.operator == ">"
end

--- The plan of a word key: `w b e ge W B E gE`.
local function plan_word(key)
  local count, mode = vim.v.count1, vim.api.nvim_get_mode().mode
  local operator = mode:sub(1, 2) == "no"
  local view = view_of(vim.api.nvim_get_current_buf())
  local origin = vim.api.nvim_win_get_cursor(0)
  local row, col = origin[1], origin[2]
  if is_native(view, row, col) then
    return { kind = "native", key = key, count = count, stamped = view.reader.stamped }
  end
  local first, stop = view.reader.span(row)
  if operator and view.lines[row] == "" then
    return empty_line_plan(view, row, key)
  end
  if operator and (stop <= first or indents(first)) then
    -- a line with no text (a label alone, a timestamp alone, blanks): nothing to take, and the
    -- range would go through the prefix to the text of a later line
    return { kind = "cancel" }
  end
  local spec = WORD_KEYS[key]
  if operator and not spec.back and col > 0 and col >= #view.lines[row] then
    -- on the NUL after the last character ('virtualedit'): nothing lies ahead on the line
    return { kind = "go", row = row, col = col, inclusive = false }
  end
  local kind, inclusive, here = spec.kind, spec.inclusive, false
  -- ('cpoptions' without "_": `cw` is `dw`, blanks after the word included)
  if operator and vim.v.operator == "c" and (key == "w" or key == "W") and vim.o.cpoptions:find("_", 1, true) then
    -- :help cw: on a word, change up to its end, not the blanks after it.
    local line = view.lines[row]
    -- Vim asks whether the character is a space or a tab (a no-break space is not), and a
    -- byte of a multibyte character is never one
    local byte = line:sub(col + 1, col + 1)
    if byte ~= "" and byte ~= " " and byte ~= "\t" then
      kind, inclusive, here = "ends", true, true
      spec = vim.tbl_extend("force", spec, { kind = "ends", empty = false })
    end
  end
  local function list_of(lnum)
    return stops_of(view, lnum, spec.big)[kind]
  end
  local r, c, left, moved, ran = walk(view, spec, list_of, row, col, count, here)
  if operator then
    return operator_plan(view, spec, mode, { row, col }, first, r, c, left, moved, inclusive, ran)
  end
  -- in Visual mode with 'selection' exclusive, `e` and `E` go one character further (:help 'selection')
  return plan_move(view, mode, r, c, moved, ran, { adjust = key == "e" or key == "E" })
end

--- The plan of `)` and `(`. The beginning of the text of a line is the beginning of a sentence, so
--- a count walks from text to text over the line ends; an empty line is a stop, as in Vim. They are
--- jump motions, as in Vim: the previous context mark is set when the cursor moves.
local function plan_sentence(key)
  local count, mode = vim.v.count1, vim.api.nvim_get_mode().mode
  local operator = mode:sub(1, 2) == "no"
  local view = view_of(vim.api.nvim_get_current_buf())
  local origin = vim.api.nvim_win_get_cursor(0)
  local row, col = origin[1], origin[2]
  if is_native(view, row, col) then
    return { kind = "native", key = key, count = count, stamped = view.reader.stamped }
  end
  local first, stop = view.reader.span(row)
  if operator and view.lines[row] == "" then
    return empty_line_plan(view, row, key)
  end
  if operator and (stop <= first or indents(first)) then
    return { kind = "cancel" } -- see plan_word
  end
  local spec = { back = key == "(", empty = true }
  if operator and not spec.back and col > 0 and col >= #view.lines[row] then
    -- see plan_word; a count of more than one fails in Vim, where the last sentence ends
    if count > 1 then
      return { kind = "cancel" }
    end
    return { kind = "go", row = row, col = col, inclusive = false }
  end
  local function list_of(lnum)
    local starts = {}
    for index, sentence in ipairs(sentences_of(view, lnum)) do
      starts[index] = sentence.start
    end
    return starts
  end
  local r, c, left, moved, ran = walk(view, spec, list_of, row, col, count, false)
  -- The NUL after the last sentence is a stop of `)` in Vim. Where the buffer ends a sentence (a
  -- `.`, `!` or `?`, then closers and blanks) a count that ends there or one step after it lands on
  -- it, otherwise only one that ends there; a count that goes further fails.
  local slack = view.lines[#view.lines]:find("[.!?][%)%]\"']*[ \t]*$") and 1 or 0
  local nul = ran ~= nil and ran >= count - slack
  if operator then
    return operator_plan(view, spec, mode, { row, col }, first, r, c, left, moved, false, nul)
  end
  return plan_move(view, mode, r, c, moved, nul, { jump = true })
end

--- The pieces of line `lnum` from the first sentence to the last: sentences and the spaces
--- between them, as { first, last, sentence } (0-based byte columns of the first and last
--- character), the spaces before the first sentence included when there are any.
local function pieces_of(view, lnum)
  local line = view.lines[lnum]
  local out = {}
  local first = view.reader.span(lnum)
  local sentences = sentences_of(view, lnum)
  local at = first
  for _, sentence in ipairs(sentences) do
    if sentence.start > at then
      out[#out + 1] = { first = at, last = sentence.start - 1, sentence = false }
    end
    out[#out + 1] = { first = sentence.start, last = char_start(line, sentence.stop - 1), sentence = true }
    at = sentence.stop
  end
  local _, stop = view.reader.span(lnum)
  if #sentences > 0 and #line > stop then
    out[#out + 1] = { first = stop, last = char_start(line, #line - 1), sentence = false }
  end
  return out
end

--- The first and last piece of the range that starts at piece `from` and takes `count` sentences:
--- with `around` each sentence takes the spaces after it, and a sentence that has none after it
--- (the last of the line) takes the spaces before it. Without `around` the spaces between
--- sentences count as pieces too.
local function range_of(pieces, from, count, around)
  if not around then
    return from, math.min(from + count - 1, #pieces)
  end
  local blank_start = not pieces[from].sentence
  local to = from
  local index, want = from, count
  while index <= #pieces and want > 0 do
    to = index
    if pieces[index].sentence then
      want = want - 1
      local after = pieces[index + 1]
      if after and not after.sentence and (want > 0 or not blank_start) then
        to = index + 1
        index = index + 1
      elseif not after and pieces[from].sentence and pieces[from - 1] and not pieces[from - 1].sentence then
        -- the last sentence has no spaces after it: the range takes the spaces before it instead
        from = from - 1
      end
    end
    index = index + 1
  end
  return from, to
end

--- Where `is` or `as` takes a Visual selection that is more than one character, as Vim's
--- current_sent does it, on the pieces of one line. `chars` are the byte columns of the characters
--- of the text with the line's end (the NUL) last; `cursor` and `anchor` are indexes into it, the
--- anchor -1 when it is before the text (another line before, or the prefix) and #chars when after.
--- Gives the index the cursor goes to ('selection' exclusive: one past the last character taken).
local function grow_in_sentences(view, row, pieces, chars, cursor, anchor, around, count, ahead)
  local line = view.lines[row]
  local last = #chars - 1 -- the index of the NUL
  local index = {}
  for at, col in ipairs(chars) do
    index[col] = at - 1
  end
  local starts = {}
  for _, piece in ipairs(pieces) do
    if piece.sentence then
      starts[#starts + 1] = index[piece.first]
    end
  end
  local function next_start(at)
    for _, start in ipairs(starts) do
      if start > at then
        return start
      end
    end
    return last
  end
  local function prev_start(at)
    local found = starts[1]
    for _, start in ipairs(starts) do
      if start < at then
        found = start
      end
    end
    return found
  end
  local function white(at)
    local byte = line:byte(chars[at + 1] + 1)
    return byte == 32 or byte == 9
  end
  local function incl(at)
    return math.min(at + 1, last)
  end
  local function decl(at)
    return math.max(at - 1, 0)
  end
  -- the start of the white space before a sentence start
  local function first_blank(at)
    while at > 0 do
      if not white(at - 1) then
        return at
      end
      at = at - 1
    end
    return at
  end
  ahead = ahead or next_start(cursor)
  if around then
    count = count * 2
  end
  if cursor < anchor then
    -- the cursor is at the start of the area
    local at_start = true
    local pos = decl(cursor)
    while pos < ahead do
      if not white(pos) then
        at_start = false
        break
      end
      pos = incl(pos)
    end
    local to = ahead
    if not at_start then
      to = prev_start(to)
      if to == cursor then
        at_start = true
      else
        to = next_start(to)
      end
    end
    while count > 0 do
      count = count - 1
      if at_start then
        to = first_blank(to)
      end
      if not at_start or (not around and (to >= last or not white(to))) then
        to = prev_start(to)
      end
      at_start = not at_start
    end
    return to
  end
  local pos = incl(cursor)
  local at_start = true
  local to = ahead
  if pos ~= ahead then
    at_start = false
    while pos < ahead do
      if not white(pos) then
        at_start = true
        break
      end
      pos = incl(pos)
    end
    if at_start then
      to = prev_start(to)
    else
      to = cursor
    end
  end
  while count > 0 do
    count = count - 1
    to = next_start(to)
    if at_start then
      to = first_blank(to)
    end
    if count == 0 or at_start then
      to = decl(to)
    end
    at_start = not at_start
  end
  return to + (exclusive() and 1 or 0)
end

--- The plan of `is` and `as`, within the text of one line. `is` is the sentence, or the spaces
--- between two when the cursor is on them; `as` the sentence and the spaces after it (the spaces
--- before it when it is the last and has none after, as in Vim), or the spaces and the sentence
--- after them. A count takes that many sentences, the spaces between included for `is`. In visual
--- mode with a selection they grow it as Vim does, from the cursor, forward when the cursor is after
--- the anchor and backward when it is before. { kind = "select", row, from, to } or
--- { kind = "grow", row, col }.
local function plan_object(around)
  local count, mode = vim.v.count1, vim.api.nvim_get_mode().mode
  local view = view_of(vim.api.nvim_get_current_buf())
  local origin = vim.api.nvim_win_get_cursor(0)
  local row, col = origin[1], origin[2]
  if is_native(view, row, col) then
    return { kind = "native", key = (around and "a" or "i") .. "s", count = count, stamped = view.reader.stamped }
  end
  if mode:sub(1, 2) == "no" and indents((view.reader.span(row))) then
    return { kind = "cancel" }
  end
  -- A cursor on the NUL after the last character ('virtualedit') is on the last character here. Vim's
  -- own results there depend on the mode and on what comes before the line.
  if col > 0 and col >= #view.lines[row] then
    col = char_start(view.lines[row], #view.lines[row] - 1)
  end
  local pieces = pieces_of(view, row)
  local anchor = mode:find("^[vV\22]") and vim.fn.getpos("v") or nil
  local function grow(from_row, from_col, ahead)
    local line = view.lines[row]
    local chars, at = {}, view.reader.span(row)
    while at < #line do
      chars[#chars + 1] = at
      at = at + char_len(line, at)
    end
    chars[#chars + 1] = #line
    local function index_of(byte)
      local found = -1
      for i, start in ipairs(chars) do
        if start <= byte then
          found = i - 1
        end
      end
      return found
    end
    local cursor = index_of(col)
    local from
    if from_row < row then
      from = -1
    elseif from_row > row then
      from = #chars
    else
      from = index_of(from_col)
    end
    if cursor < 0 or #pieces == 0 then
      return { kind = "cancel" }
    end
    local to = grow_in_sentences(view, row, pieces, chars, cursor, from, around, count, ahead and index_of(ahead))
    return { kind = "grow", row = row, col = chars[to + 1] }
  end
  if anchor and (anchor[2] ~= row or anchor[3] - 1 ~= col) then
    return grow(anchor[2], anchor[3] - 1)
  end
  local at = nil
  for index, piece in ipairs(pieces) do
    if col >= piece.first and col <= piece.last then
      at = index
    end
  end
  if not at then
    return { kind = "cancel" }
  end
  -- `as` on the blanks after the last sentence fails, as in Vim
  if around and mode:sub(1, 2) == "no" and not pieces[at].sentence and not pieces[at + 1] then
    return { kind = "cancel" }
  end
  local from, to = range_of(pieces, at, count, around)
  if anchor and pieces[from].first == char_start(view.lines[row], pieces[to].last) then
    -- Vim: a range of one character (a single space) is no progress: the selection grows, with that
    -- character where the next sentence would have been looked for
    return grow(row, col, pieces[from].first)
  end
  return { kind = "select", row = row, from = pieces[from].first, to = pieces[to].last }
end

--- The column just after the character at (`row`, `col`): where the end of a Visual area stands
--- when 'selection' is exclusive and the character is the last one in it.
local function past(row, col)
  local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
  return col + char_len(line, col)
end

--- Run `restore` (which must stand being run twice) when the mode next changes, which is when the
--- operator is done. The scheduled call is for where no event comes: after interrupt(), and with
--- 'eventignore'.
local function after_operator(restore)
  vim.api.nvim_create_autocmd("ModeChanged", {
    once = true,
    callback = function()
      restore()
    end,
  })
  vim.schedule(restore)
end

-- The Visual marks to put back, per buffer, until that is done.
local marks = {}

--- An operator that goes through a Visual area of ours must not leave it as the last one (`'<`,
--- `'>`, `gv`): Neovim 0.12 does. Call before the area is made; what it returns is called after.
local function keep_visual_marks()
  if vim.api.nvim_get_mode().mode:sub(1, 2) ~= "no" then
    return function() end
  end
  local bufnr, from, to = vim.api.nvim_get_current_buf(), vim.fn.getpos("'<"), vim.fn.getpos("'>")
  return function()
    marks[bufnr] = marks[bufnr] or { from, to } -- the first one's, if they are not back yet
    after_operator(function()
      local kept = marks[bufnr]
      marks[bufnr] = nil
      if kept and kept[1][2] > 0 and vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_call(bufnr, function()
          pcall(vim.fn.setpos, "'<", kept[1])
          pcall(vim.fn.setpos, "'>", kept[2])
        end)
      end
    end)
  end
end

--- Whether the operator shifts lines. A shift of a Visual area shifts `count` times where a shift
--- of a motion shifts once, and `count` is the key's here: a shift goes without a Visual area.
local function shifting()
  return vim.v.operator == ">" or vim.v.operator == "<"
end

--- Carry out a plan of kind go, grow or select.
local function carry_out(plan)
  local mode = vim.api.nvim_get_mode().mode
  if plan.kind == "select" then
    if mode:sub(1, 2) == "no" and shifting() then
      return -- the sentence is on the line of the cursor, which the empty motion shifts
    end
    if mode:find("^[vV\22]") then
      vim.cmd("normal! \27")
    end
    local to, kind = plan.to, "v"
    local force = mode:sub(1, 2) == "no" and mode:sub(3, 3) or ""
    if force ~= "" then
      -- as Vim's own objects: `V` takes the line, `v` and CTRL-V take the character after the
      -- object too, and `v` with none after it leaves the last one out
      kind = force
      local line = vim.api.nvim_buf_get_lines(0, plan.row - 1, plan.row, false)[1]
      if past(plan.row, to) < #line then
        to = past(plan.row, to)
      elseif force == "v" then
        to = char_start(line, to - 1)
      end
    end
    local marked = keep_visual_marks()
    vim.api.nvim_win_set_cursor(0, { plan.row, plan.from })
    vim.cmd("normal! " .. kind)
    vim.api.nvim_win_set_cursor(0, { plan.row, exclusive() and past(plan.row, to) or to })
    marked()
    return
  end
  if plan.kind == "grow" then
    vim.api.nvim_win_set_cursor(0, { plan.row, plan.col })
    return
  end
  local anchor, marked = nil, nil
  if mode:sub(1, 2) == "no" then
    local force = mode:sub(3, 3)
    local origin = vim.api.nvim_win_get_cursor(0)
    local back = plan.row < origin[1] or (plan.row == origin[1] and plan.col < origin[2])
    if plan.inclusive and shifting() and not (back and origin[2] == 0) then
      -- the same lines without a Visual area: up to after the last character
      vim.api.nvim_win_set_cursor(0, { plan.row, back and plan.col or past(plan.row, plan.col) })
      return
    end
    if plan.inclusive and force ~= "v" and force ~= "V" and force ~= "\22" then
      marked = keep_visual_marks()
      vim.cmd("normal! v")
      if exclusive() then
        -- the character under the end of the area is not in it, so the end goes one character
        -- further: the cursor when the key moves forward, the place the key was typed when it
        -- moves back
        if not back then
          vim.api.nvim_win_set_cursor(0, { plan.row, past(plan.row, plan.col) })
          marked()
          return
        end
        vim.cmd("normal! o")
        vim.api.nvim_win_set_cursor(0, { origin[1], past(origin[1], origin[2]) })
        vim.cmd("normal! o")
      end
    end
  elseif plan.jump then
    vim.cmd("normal! m'")
  elseif mode:find("^[vV\22]") then
    anchor = vim.fn.getpos("v")
  end
  vim.api.nvim_win_set_cursor(0, { plan.row, plan.col })
  if marked then
    marked() -- after the last `normal!`, which changes the mode too
  end
  if
    plan.adjust
    and anchor
    and exclusive()
    and (anchor[2] < plan.row or (anchor[2] == plan.row and anchor[3] - 1 < plan.col))
  then
    -- :help 'selection': with exclusive `e` in Visual mode goes one character further, as the end of
    -- the area is not in it
    vim.api.nvim_win_set_cursor(0, { plan.row, past(plan.row, plan.col) })
  end
  if mode == "n" and vim.o.foldopen:find("hor", 1, true) then
    vim.cmd("normal! zv")
  end
  if plan.fail then
    end_macro() -- the key could not move on, but Vim has moved the cursor
  end
end

--- Vim's own key outside operator-pending mode, or in the other modes a cancel or the move.
local function apply(plan)
  if plan.kind == "native" then
    local before = vim.api.nvim_win_get_cursor(0)
    vim.cmd("normal! " .. plan.count .. plan.key)
    if vim.deep_equal(before, vim.api.nvim_win_get_cursor(0)) then
      end_macro() -- `:normal` does not say that the key failed
    end
  elseif plan.kind == "cancel" then
    end_macro()
  else
    carry_out(plan)
  end
end

local BACKWARD = { b = true, B = true, ge = true, gE = true, ["("] = true }
local INCLUSIVE = { e = true, E = true, ge = true, gE = true }

--- Vim's own key under an operator, from inside our call (the key itself cannot be given to Vim
--- there, and `.` must run the call to plan again): the motion is made with `normal!`, with what
--- Vim does differently for an operator (`cw`, and `w` over a line end or at the end of the
--- buffer). Returns false where the key fails.
local function native_operator(plan)
  local key, count = plan.key, plan.count
  local force = vim.api.nvim_get_mode().mode:sub(3, 3)
  local change = vim.v.operator == "c"
  local origin = vim.api.nvim_win_get_cursor(0)
  if key == "is" or key == "as" then
    vim.cmd("normal! v" .. count .. key)
    local start, stop = vim.fn.getpos("v"), vim.fn.getpos(".")
    if start[2] > stop[2] then
      start, stop = stop, start
    end
    -- Vim's delete takes the lines whole when the object spans several and only blanks are left of
    -- them, which it does not do for a Visual area
    if
      vim.v.operator == "d"
      and stop[2] > start[2]
      and vim.fn.getline(start[2]):sub(1, start[3] - 1):match("^%s*$")
      and vim.fn.getline(stop[2]):sub(stop[3] + char_len(vim.fn.getline(stop[2]), stop[3] - 1)):match("^%s*$")
    then
      vim.cmd("normal! V")
    elseif shifting() then
      local from, to = start[2], stop[2]
      vim.cmd("normal! \27")
      vim.api.nvim_win_set_cursor(0, origin)
      if to > origin[1] then
        vim.api.nvim_win_set_cursor(0, { to, 1 })
      elseif from < origin[1] then
        vim.api.nvim_win_set_cursor(0, { from, 0 })
      end
    end
    return true
  end
  local function move(times, motion)
    if times > 0 then
      vim.cmd("normal! " .. times .. motion)
    end
    return vim.api.nvim_win_get_cursor(0)
  end
  local function line_of(row)
    return vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]
  end
  local function class_at(line, col)
    local class = vim.fn.charclass(vim.fn.matchstr(line, ".", col))
    return (key == "W" and class ~= 0) and 1 or class
  end
  local inclusive, to = INCLUSIVE[key] or false, nil
  local line = line_of(origin[1])
  local words = key == "w" or key == "W"
  if words and change and class_at(line, origin[2]) ~= 0 and vim.o.cpoptions:find("_", 1, true) then
    local at_end = class_at(line, origin[2] + char_len(line, origin[2])) ~= class_at(line, origin[2])
    to = move(at_end and count - 1 or count, key == "W" and "E" or "e")
    inclusive = true
  elseif words then
    local from = move(count - 1, key)
    to = move(1, key)
    local last = vim.api.nvim_buf_line_count(0)
    local from_line = line_of(from[1])
    if to[1] > from[1] and from_line ~= "" then
      to, inclusive = { from[1], char_start(from_line, #from_line - 1) }, true
    elseif to[1] == last and to[2] + char_len(line_of(last), to[2]) >= #line_of(last) then
      -- the end of the buffer: the last character is taken too, unless a word begins there
      local at = line_of(last)
      inclusive = vim.deep_equal(to, from)
        or (to[2] > 0 and class_at(at, char_start(at, to[2] - 1)) == class_at(at, to[2]))
    end
  else
    to = move(count, key)
  end
  vim.api.nvim_win_set_cursor(0, origin)
  if not inclusive and vim.deep_equal(to, origin) then
    return false
  end
  if force == "v" and inclusive and not BACKWARD[key] then
    local at = line_of(to[1])
    to, inclusive = { to[1], to[2] > 0 and char_start(at, to[2] - 1) or 0 }, false
  end
  carry_out({ kind = "go", row = to[1], col = to[2], inclusive = inclusive })
  return true
end

local PLANNERS = {}

-- The operators that Vim itself refuses on an empty range, with 'cpoptions' `E`.
local REFUSES_EMPTY = { y = true, d = true, c = true, ["g~"] = true, gu = true, gU = true }

--- Cancel the pending operator from inside our call, where the cursor has not moved. For the
--- operators above, the empty range is refused by Vim as its own, so that no change is left for
--- `.` to repeat (a `c` left there would start an insert that has no text). Returns false when the
--- call has to interrupt() as well: to end a macro, or for an operator that takes an empty range.
local function cancel_operator()
  if not REFUSES_EMPTY[vim.v.operator] then
    return false
  end
  -- only an `E` of ours is taken out again, so two cancels in a row cannot leave one behind
  if not vim.o.cpoptions:find("E", 1, true) then
    vim.o.cpoptions = vim.o.cpoptions .. "E"
    after_operator(function()
      vim.o.cpoptions = (vim.o.cpoptions:gsub("E", ""))
    end)
  end
  end_macro()
  return true
end

--- What the call that operator-pending mode maps to runs: the plan is made when Vim runs it, not
--- before, so that `.` (which Vim repeats by running the same call) plans again. false: the key
--- fails, and the call interrupts.
function M.run(index)
  local plan = PLANNERS[index]()
  if plan.kind == "cancel" then
    return cancel_operator()
  elseif plan.kind == "native" then
    return native_operator(plan) or cancel_operator()
  end
  carry_out(plan)
  return true
end

-- ---------------------------------------------------------------------------
-- Keys
-- ---------------------------------------------------------------------------

--- What the keys are: { lhs, modes, group ("words" or "sentences"), plug, callback, expression }.
local KEYS = {}

local function add(lhs, modes, group, planner, desc)
  local plug = "<Plug>(hljod-" .. desc:gsub("[^%w]+", "-") .. ")"
  local index = #KEYS + 1
  PLANNERS[index] = planner
  local function callback()
    apply(planner())
  end
  local function expression()
    local plan = planner()
    if plan.kind == "native" and not plan.stamped then
      return plan.key -- a file without timestamps: Vim's own key, also for `.`
    elseif plan.kind == "cancel" then
      return FAIL
    end
    -- Vimscript's interrupt() says nothing; an error from Lua would print its traceback
    return ("<Cmd>if !v:lua.require'hljod.motions'.run(%d) | call interrupt() | endif<CR>"):format(index)
  end
  KEYS[index] =
    { lhs = lhs, modes = modes, group = group, desc = desc, plug = plug, callback = callback, expression = expression }
end

for _, key in ipairs({ "w", "b", "e", "ge", "W", "B", "E", "gE" }) do
  add(key, { "n", "x", "o" }, "words", function()
    return plan_word(key)
  end, "word " .. key)
end
add(")", { "n", "x", "o" }, "sentences", function()
  return plan_sentence(")")
end, "sentence next")
add("(", { "n", "x", "o" }, "sentences", function()
  return plan_sentence("(")
end, "sentence previous")
add("is", { "x", "o" }, "sentences", function()
  return plan_object(false)
end, "inner sentence")
add("as", { "x", "o" }, "sentences", function()
  return plan_object(true)
end, "a sentence")

local mapped = {}

--- Whether the user has a mapping of their own on `lhs` in `mode` for buffer `bufnr`, a global one
--- or one of the buffer's (ours are marked with the description and do not count).
local function taken(bufnr, mode, lhs)
  local found = vim.api.nvim_buf_call(bufnr, function()
    return vim.fn.maparg(lhs, mode, false, true)
  end)
  if type(found) ~= "table" or next(found) == nil then
    return false
  end
  return not (type(found.desc) == "string" and found.desc:find(GROUP, 1, true) == 1)
end

--- Map `lhs` in `mode` to the key's callback, or in operator-pending mode to its expression.
local function map(mode, lhs, entry, opts)
  opts.desc = GROUP .. ": " .. entry.desc
  if mode == "o" then
    opts.expr = true
    vim.keymap.set(mode, lhs, entry.expression, opts)
  else
    vim.keymap.set(mode, lhs, entry.callback, opts)
  end
end

--- <Plug> names for every key, so that other keys can be given to them: `<Plug>(hljod-word-w)`,
--- `<Plug>(hljod-sentence-next)`, `<Plug>(hljod-inner-sentence)`, `<Plug>(hljod-a-sentence)` and so
--- on. They work in every buffer; in one that is not a proofreading buffer they are Vim's keys.
function M.define_plugs()
  for _, entry in ipairs(KEYS) do
    for _, mode in ipairs(entry.modes) do
      if mode == "o" then
        vim.keymap.set(mode, entry.plug, function()
          return vim.b.hljod_motions and entry.expression() or entry.lhs
        end, { expr = true, desc = GROUP .. ": " .. entry.desc })
      else
        vim.keymap.set(mode, entry.plug, function()
          if vim.b.hljod_motions then
            return entry.callback()
          end
          return vim.cmd("normal! " .. vim.v.count1 .. entry.lhs)
        end, { desc = GROUP .. ": " .. entry.desc })
      end
    end
  end
end

--- Map the keys in proofreading buffer `bufnr`: the words and the sentences each when the setting
--- says so, and a key the user has a mapping on, global or the buffer's own, is left alone.
function M.attach(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  M.detach(bufnr)
  local settings = config.current.motions or {}
  vim.b[bufnr].hljod_motions = true
  mapped[bufnr] = {}
  for _, entry in ipairs(KEYS) do
    if settings[entry.group] ~= false then
      for _, mode in ipairs(entry.modes) do
        if not taken(bufnr, mode, entry.lhs) then
          map(mode, entry.lhs, entry, { buffer = bufnr, silent = true })
          mapped[bufnr][#mapped[bufnr] + 1] = {
            mode = mode,
            lhs = entry.lhs,
            callback = mode == "o" and entry.expression or entry.callback,
          }
        end
      end
    end
  end
end

function M.detach(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  for _, item in ipairs(mapped[bufnr] or {}) do
    -- only what is still ours: a mapping put on the key since is the user's
    maps.delete_ours(bufnr, item.mode, item.lhs, maps.by_callback(item.callback))
  end
  mapped[bufnr] = nil
  views[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.b[bufnr].hljod_motions = nil
  end
end

M.keys = KEYS

return M

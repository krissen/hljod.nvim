-- The key that puts a measured pause in before the cursor word (`pause_put`).
--
-- A pause is written as hljod writes one for the same gap (transcript2pandoc.py, text_with_pauses):
-- one dot more than the half seconds it lasts (`..` for 0.5 s, `...` for 1 s), in the place of the
-- comma or full stop that ends the word before it, and for a gap of 15 s or more the marker
-- `[ingen transkription, N s]` after the word, which is what hljod writes between segments. The
-- length is the machine's own gap between the two words, found by laying the words of the file
-- against the machine's as the compare does (proof_rules.gap_before). Where it cannot be measured
-- (no word times, no certain match, a gap under half a second) `..` is put in and the message says
-- so. A count is the number of half seconds, given by hand, and nothing is measured then.
--
-- The pause goes between two words: before the word the cursor is on (on a space, before the next
-- word), as the split keys cut; on a pause, before the word after it. A pause that is already there
-- is replaced, not added to.

local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")
local pyunicode = require("hljod.pyunicode")
local speaker = require("hljod.speaker")

local M = {}

local function notify(message, level)
  vim.notify("hljod: " .. message, level or vim.log.levels.WARN, { title = "hljod" })
end

-- hljod: PAUSE_STEP and GAP_THRESHOLD.
local STEP = 0.5
local GAP_THRESHOLD = 15
-- From this many half seconds a pause given by hand is written in figures, not in dots.
local MOST_DOTS = 20

--- Python's round(): halves go to the even integer.
local function py_round(value)
  local floor = math.floor(value)
  local diff = value - floor
  if diff < 0.5 then
    return floor
  elseif diff > 0.5 then
    return floor + 1
  end
  return floor % 2 == 0 and floor or floor + 1
end

--- What a pause of `steps` half seconds is written as: one dot more than the steps.
local function dots(steps)
  return string.rep(".", steps + 1)
end

-- A written pause that is a word or words of its own: the marker, figures and `(..)`.
local PIECES = { "%[ingen transkription, %d+ s%]", "%(%d+[.,]?%d* ?s%)[.,]?", "%(%.%.+%)[.,]?" }

--- The last byte of the pause that starts at byte `at` of `flat`, or nil: a written pause, dots, or
--- a stop or "=" that stands alone.
local function pause_at(flat, at)
  for _, piece in ipairs(PIECES) do
    local _, last = flat:find("^" .. piece, at)
    if last then
      return last
    end
  end
  local _, last = flat:find("^%.%.+", at)
  if last then
    return last
  end
  _, last = flat:find("^[.,=]+", at)
  if last and flat:find("^%s", last + 1) then
    return last
  end
end

--- `text` without the closing marks `*`, `)` and the arrows it ends with: its length.
local function before_closers(text)
  local last = #text
  while last > 0 do
    if text:find("^[*)]", last) then
      last = last - 1
    elseif last > 2 and text:find("^\226\134[\145\147]", last - 2) then
      last = last - 3
    else
      break
    end
  end
  return last
end

--- What the pause replaces at the end of `head` (flat text before the word it goes in front of):
--- written pauses, and stops, dots and a joining "=", also those inside closing marks (hljod's
--- _PRINTED_PAUSE: stop, then close). Returns the bytes of `head` that stay as they are, the closing
--- marks that followed what was taken away, the stops taken (the one nearest the word last), and
--- whether there was a pause.
local function without_pause(head)
  local last, closers, stops, paused = #head, "", {}, false
  while true do
    local text = head:sub(1, last):match("^(.-)%s*$")
    local at
    for _, piece in ipairs(PIECES) do
      at = at or text:find(piece .. "$")
    end
    if at then
      paused = true
    else
      local core = text:sub(1, before_closers(text))
      for _, piece in ipairs(PIECES) do
        at = at or core:find(piece .. "$")
      end
      if at then
        paused = true
      else
        at = core:find("[.,=]+$")
        if not at then
          return #text, closers, stops, paused
        end
        local run = core:sub(at)
        stops[#stops + 1] = run
        paused = paused or run:find("..", 1, true) ~= nil
      end
      closers = text:sub(#core + 1) .. closers
    end
    last = at - 1
  end
end

--- Whether `char`, the first character of a word, is a lower-case letter.
local function lower_case(char)
  return char ~= "" and char:match("^[%a\128-\255]") ~= nil and vim.fn.toupper(char) ~= char
end

--- The plan for a pause before the cursor word of line `lnum` (the cursor at byte column `col0`,
--- 0-based): { lnum, first, last, text, cursor, note }, the bytes `first` to `last` (0-based, `last`
--- not included) of the line are replaced with `text`, and `cursor` is the column the cursor goes to.
--- `note` is a message to give. `count` is the number of half seconds when given by hand.
--- Without an edit the plan is { reason = ... } (a message and nothing changed).
function M.plan(lines, lnum, col0, count, ctx)
  local labels = ctx and proof_rules.known_labels(ctx.segments, ctx.corrections) or nil
  local parts, part
  for _, segment in ipairs(parser.parse_lines(lines, labels)) do
    for number, candidate in ipairs(segment.parts) do
      if candidate.lnum == lnum then
        parts, part = segment.parts, number
      end
    end
  end
  if not parts then
    return { reason = "this line has no transcript text to put a pause in" }
  end
  local line = lines[lnum]
  local text_col0 = parts[part].text_col0
  if col0 < text_col0 then
    return { reason = "the cursor is in the timestamp or the label; put it on the word after the pause" }
  end
  local words = parser.word_spans(line, text_col0 + 1)
  local target
  for index, word in ipairs(words) do
    if col0 <= word[2] - 1 then
      target = index
      break
    end
  end
  if not target then
    return { reason = "no word follows the cursor on this line; put the cursor on the word after the pause" }
  end
  -- Spaces as the word spans see them (a no-break space is one), byte for byte.
  local flat = parser.flat_spaces(line)
  -- With the cursor on a pause, the pause goes before the word that follows it.
  local start = words[target][1]
  for _, word in ipairs(words) do
    local stop = word[1] <= start and pause_at(flat, word[1])
    if stop and start <= stop then
      start = flat:match("^%s*()", stop + 1)
    end
  end
  while words[target] and words[target][2] < start do
    target = target + 1
  end
  if not words[target] then
    return { reason = "no word follows the pause on this line; a pause goes between two words" }
  end
  if target == 1 and start == words[1][1] then
    return { reason = "the cursor is on the first word of the line; a pause goes between two words" }
  end
  local said, before = speaker.words_of_reply(lines, parts, part)
  if speaker.cuts_a_mark(proof_rules.marks_in(said), before + target) then
    return {
      reason = "the cursor is inside a mark (a sound, a comment, an emphasis or a pause in figures); put it between two words outside it",
    }
  end

  -- What stands before the word: the word before it, and the pause and stops that may be there.
  local text_start = text_col0 + 1
  local head = flat:sub(text_start, start - 1)
  local kept, closers, stops, paused = without_pause(head)
  if kept == 0 then
    return { reason = "there is no word before the cursor word to put the pause after" }
  end
  local first = text_col0 + kept -- 0-based end of what stays, where the replaced bytes start
  local last = text_col0 + #head:match("^(.-)%s*$")
  local bare = line:sub(text_start, first) .. closers
  local next_char = pyunicode.char_at(line, start)

  local text, note
  if count and count > 0 then
    if count > MOST_DOTS then
      text = string.format(" (%g s)", count * STEP)
    else
      text = dots(count)
    end
  else
    -- The words are laid out without what the pause replaces: a stop that stands alone is no word.
    local without = vim.list_slice(lines)
    without[lnum] = line:sub(1, first) .. closers .. " " .. line:sub(start)
    local gap, why = proof_rules.gap_before(without, lnum, bare, ctx)
    -- The gap itself, as hljod compares it: the tolerance is only for counting half seconds.
    if gap and gap >= GAP_THRESHOLD then
      local keep = (stops[#stops] or ""):gsub("=", "")
      if table.concat(stops):find("..", 1, true) then
        keep = (bare:sub(-1):match("[?!]") or lower_case(next_char)) and "" or "."
      end
      text = keep .. " [ingen transkription, " .. py_round(gap) .. " s]"
    elseif gap and gap + 1e-6 >= STEP then
      text = dots(math.floor((gap + 1e-6) / STEP))
      note = string.format("a pause of %.1f s", gap)
    elseif paused then
      return {
        reason = "a pause is already there and its length was not measured ("
          .. (gap and "the gap is under half a second" or why or "no match")
          .. "); it is left as it is. A count puts in a length by hand",
      }
    else
      text = dots(1)
      note = "the length of the pause was not measured ("
        .. (gap and "the gap is under half a second" or why or "no match")
        .. "): .. is put in, half a second. A count puts in a length by hand"
    end
  end
  text = closers .. text
  if last == start - 1 then
    text = text .. " " -- the pause stood against the word
  end
  local replaced = line:sub(first + 1, last)
  if replaced == text then
    return { reason = "the pause is already as long as it is measured" }
  end
  return {
    lnum = lnum,
    first = first,
    last = last,
    text = text,
    cursor = start - 1 + (#text - (last - first)),
    note = note,
    warn = note ~= nil and note:find("not measured", 1, true) ~= nil,
  }
end

local function writable(bufnr)
  if not vim.bo[bufnr].modifiable then
    notify("this buffer is not modifiable; no pause was put in")
    return false
  end
  return true
end

--- The edit of a plan: one change of the buffer, so one undo step.
local function perform(bufnr, plan)
  vim.api.nvim_buf_set_text(bufnr, plan.lnum - 1, plan.first, plan.lnum - 1, plan.last, { plan.text })
  pcall(vim.api.nvim_win_set_cursor, 0, { plan.lnum, math.max(0, plan.cursor) })
  if plan.note then
    notify(plan.note, plan.warn and vim.log.levels.WARN or vim.log.levels.INFO)
  end
end

--- Put the pause in at `cursor` ({ row, byte column }, as nvim_win_get_cursor), `count` half
--- seconds when given.
local function put_at(bufnr, cursor, count)
  if not writable(bufnr) then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local ok, ctx = pcall(speaker.context, bufnr)
  local plan = M.plan(lines, cursor[1], cursor[2], count, ok and ctx or nil)
  if plan.reason then
    notify(plan.reason)
    return nil
  end
  perform(bufnr, plan)
  return plan
end

--- The operator function that makes the key repeat with `.`: the count of the operator is the
--- count of the key (half seconds); none measures. The motion is `l`, so that the start of the
--- operated text is the cursor, also when `.` repeats it somewhere else (the cursor is at the start
--- of the line while the function runs, whatever the motion was).
function M.opfunc()
  local bufnr = vim.api.nvim_get_current_buf()
  local count = vim.v.count
  local start = vim.api.nvim_buf_get_mark(bufnr, "[")
  put_at(bufnr, start, count > 0 and count or nil)
end

--- The key: put a pause in before the cursor word. Through `g@` so that `.` repeats it at the
--- cursor, with the same count.
function M.put(bufnr, count)
  if not writable(bufnr) then
    return nil
  end
  count = count or vim.v.count
  vim.go.operatorfunc = "v:lua.require'hljod.pause'.opfunc"
  vim.cmd("normal! " .. (count > 0 and count or "") .. "g@l")
end

return M

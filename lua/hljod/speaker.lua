-- Speaker lines in a proofreading buffer: a new reply below the cursor line (`speaker_reply`), an
-- interjection at the cursor word (`speaker_interject`: the line is cut, a reply of the other
-- speaker comes between, and the rest keeps its speaker), a split of the cursor line, the rest
-- going to the other speaker (`speaker_split`), and a change of the cursor line's speaker
-- (`speaker_switch`). The first three put the label in as a snippet whose first field is the
-- speaker, so typing over it changes the speaker and the next jump goes to the text. The
-- decisions are in docs/design.md ("Speaker lines").
--
-- The first half of this file is pure (lines in, plan out); the second half does the editing.
local config = require("hljod.config")
local maps = require("hljod.maps")
local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")

local M = {}

local function notify(message, level)
  vim.notify("hljod: " .. message, level or vim.log.levels.WARN, { title = "hljod" })
end

-- hljod matches a timestamp with a machine segment's start within this many seconds.
local START_TOLERANCE = 0.0101

--- The machine segments of the transcript by start in centiseconds, for the lookup of the
--- speaker of a timestamped line that has no label.
local function machine_by_start(machine)
  local by_start = {}
  for _, segment in ipairs(machine or {}) do
    if type(segment.start) == "number" and segment.speaker ~= "UNKNOWN" then
      local key = math.floor(segment.start * 100 + 0.5)
      by_start[key] = by_start[key] or segment
    end
  end
  return by_start
end

local function machine_speaker(by_start, start)
  local key = math.floor(start * 100 + 0.5)
  for _, candidate in ipairs({ key, key - 1, key + 1 }) do
    local segment = by_start[candidate]
    if segment and math.abs(segment.start - start) <= START_TOLERANCE then
      return segment.speaker
    end
  end
  return nil
end

--- The speaker of every line that belongs to a segment: { { lnum, speaker, source } } in line
--- order. A line without a label has the speaker of the line above it in its segment. A
--- timestamped line without a label (its segment's own speaker) has the transcript's speaker for
--- that start when the clip has one, otherwise the speaker of the line before, which belongs to
--- another segment and is only a guess. `source` says which of the three it is, so that nothing
--- takes a guess for a fact: "label" (a label in this segment), "transcript" (the transcript's
--- speaker for this segment) or "carried" (the speaker of the segment before, or none:
--- `speaker` is "" before any speaker is known). A guess does for a suggestion and is never
--- written into the file.
function M.sequence(lines, machine, labels)
  local by_start = machine_by_start(machine)
  local entries = {}
  local previous = ""
  for _, segment in ipairs(parser.parse_lines(lines, labels)) do
    local base = segment.parts[1].speaker
    local base_source = "label"
    if base == "" then
      base = machine_speaker(by_start, segment.start)
      base_source = "transcript"
      if base == nil then
        base = previous
        base_source = "carried"
      end
    end
    for _, part in ipairs(segment.parts) do
      local speaker, source = base, base_source
      if part.speaker ~= "" then
        speaker, source = part.speaker, "label"
      end
      entries[#entries + 1] = { lnum = part.lnum, speaker = speaker, source = source }
      previous = speaker
    end
  end
  return entries
end

--- The labels the reader takes as speakers besides those in the buffer: the set of the clip's
--- files, the same one the session's segment table is built with. Nil without a context.
local function labels_of(ctx)
  return ctx and proof_rules.known_labels(ctx.segments, ctx.corrections) or nil
end

--- The speakers before and after a line, split from a sequence: `before` holds the entries up to
--- and including line `lnum`, `after` the ones below it, both as lists of labels.
function M.around(entries, lnum)
  local before, after = {}, {}
  for _, entry in ipairs(entries) do
    if entry.speaker ~= "" then
      local list = entry.lnum <= lnum and before or after
      list[#list + 1] = entry.speaker
    end
  end
  return before, after
end

--- The speakers the clip's files know besides the transcript's own lines, in a fixed order: the
--- machine transcript's in order of first appearance, then the names in the corrections file's
--- `speakers`, sorted.
function M.known_elsewhere(ctx)
  local found, seen = {}, {}
  local function add(label)
    if type(label) == "string" and label ~= "" and label ~= "UNKNOWN" and not seen[label] then
      seen[label] = true
      found[#found + 1] = label
    end
  end
  for _, segment in ipairs(ctx and ctx.segments or {}) do
    add(segment.speaker)
  end
  local named = ctx and ctx.corrections and ctx.corrections.speakers
  if type(named) == "table" then
    local labels = vim.tbl_keys(named)
    table.sort(labels)
    for _, label in ipairs(labels) do
      add(label)
    end
  end
  return found
end

--- The speaker to suggest for a new line. `before` and `after` are the speakers of the lines up to
--- the cursor line and below it, `others` those known from the clip's files (known_elsewhere).
--- In order: who spoke most recently before and is not the current speaker (the last of
--- `before`); else the nearest other speaker below; else another speaker of the clip's files;
--- else, with one speaker only, the next free SPEAKER_nn (the lowest number that is not the
--- current speaker's, as many digits as that label has, two for a named speaker); SPEAKER_00
--- when nobody is known.
function M.suggest(before, after, others)
  local current = before[#before]
  -- UNKNOWN is the transcript's name for a voice it could not place, not a speaker to give a
  -- line to, whoever has it in the buffer.
  for index = #before - 1, 1, -1 do
    if before[index] ~= current and before[index] ~= "UNKNOWN" then
      return before[index]
    end
  end
  for _, list in ipairs({ after, others or {} }) do
    for _, speaker in ipairs(list) do
      if speaker ~= current and speaker ~= "UNKNOWN" then
        return speaker
      end
    end
  end
  -- Everybody known is the current speaker, so only that label is taken.
  local digits = current and parser.speaker_digits(current)
  local width = digits and #digits or 2
  local number = 0
  while true do
    local label = string.format("SPEAKER_%0" .. width .. "d", number)
    if label ~= current then
      return label
    end
    number = number + 1
  end
end

local function escape_snippet(label)
  return (label:gsub("[%$}\\]", "\\%0"))
end

--- The snippet that writes a label and ends right after the colon and its space ($0): the
--- number of a SPEAKER_nn label is the first field, so typing over it changes the speaker; the
--- whole label is the field for any other speaker. `$`, `}` and `\` are escaped, as the snippet
--- syntax asks. The text a split moves stays in the buffer and is not part of the snippet.
--- With `third` (an interjection) the snippet is two lines: the reply's label with a stop for the
--- reply text ($2), and a line of its own for the text that was moved, which has the label
--- `third` when it is a string and none when it is false (the last stop is then at the start of
--- the line, for the reader to write the label there). The third line's label is plain text, not a
--- field, so changing the number of the first does not touch it.
function M.snippet_body(label, third)
  local digits = parser.speaker_digits(label)
  local head
  if digits then
    head = "SPEAKER_${1:" .. digits .. "}: "
  else
    head = "${1:" .. escape_snippet(label) .. "}: "
  end
  if third == nil then
    return head .. "$0"
  end
  return head .. "$2\n" .. (third and (escape_snippet(third) .. ": ") or "") .. "$0"
end

--- The lines no key may write a label in front of: a line the reader reports as unreadable (a
--- timestamp that does not parse) and everything after it up to the next timestamped line, since
--- that belongs to it once it is mended. { [lnum] = true }. A label in front of such a line would
--- hide its warning on save, so below_of and the switch both look past them with this. The value
--- is the line number of the line whose timestamp does not parse.
local function unreadable_lines(lines, labels)
  local out = {}
  for _, entry in ipairs(parser.unparsed_lines(lines, labels)) do
    if entry.category == "malformed" then
      local index = entry.lnum
      repeat
        out[index] = entry.lnum
        index = index + 1
      until index > #lines or parser.parse_line(lines[index])
    end
  end
  return out
end

--- Why no key may be pressed on line `lnum`, or nil: the line is unreadable (a timestamp that does
--- not parse) or belongs to such a line (see unreadable_lines). The reader gives such a line the
--- speaker of the line above, which is not the speaker it has once the timestamp is mended, so a
--- label chosen from it, or written on it, would be a guess from the wrong reading. One question to
--- one helper for the four keys.
local function unreadable_reason(lines, lnum, labels)
  local broken = unreadable_lines(lines, labels)[lnum]
  if not broken then
    return nil
  end
  if broken == lnum then
    return "the timestamp of this line does not parse; mend it first, then this key can be used here"
  end
  return string.format(
    "the timestamp of line %d does not parse and this line belongs to it; mend it first, then this key can be used here",
    broken
  )
end

--- The line below `lnum` that a new line put right after it would give another speaker, found
--- with the reader itself: the lines are read before, and again with a line of an unused speaker
--- inserted, and the first line whose speaker differs is the one (a plain line below follows the
--- speaker above it, so an empty label, a blank line or anything else the reader skips is looked
--- past). Returns { lnum, label } with the label to write on it, which is the speaker it has now
--- when that is a fact (a label of its segment or the transcript's speaker for it, see sequence)
--- and the reader recognises it on that line; { lnum } when there is none to write (the speaker
--- is carried over from the segment before, or unknown, or not a label); nil when no line below
--- changes, or when the first one is unreadable to the reader (see parser.unparsed_lines).
function M.below_of(lines, lnum, ctx)
  local labels = labels_of(ctx)
  local function speakers_of(source)
    local out = {}
    for _, segment in ipairs(parser.parse_lines(source, labels)) do
      for _, part in ipairs(segment.parts) do
        out[part.lnum] = part.speaker
      end
    end
    return out
  end
  local before = speakers_of(lines)
  -- A line the reader reports as unreadable (a timestamp that does not parse) is never changed:
  -- no label in front of it, so its own warning stays, nor is anything that belongs to it.
  local unreadable = unreadable_lines(lines, labels)
  local simulated = vim.list_slice(lines)
  table.insert(simulated, lnum + 1, "SPEAKER_9999999: x")
  local after = speakers_of(simulated)
  for index = lnum + 1, #lines do
    if before[index] ~= nil and after[index + 1] ~= before[index] then
      if unreadable[index] then
        return nil
      end
      local speaker, source = "", "carried"
      for _, entry in ipairs(M.sequence(lines, ctx and ctx.segments, labels)) do
        if entry.lnum == index then
          speaker, source = entry.speaker, entry.source
        end
      end
      if speaker ~= "" and source ~= "carried" then
        local with_label = vim.list_slice(lines)
        with_label[index] = speaker .. ": " .. lines[index]
        if parser.starts_a_speaker_line(with_label, index, labels) then
          return { lnum = index, label = speaker }
        end
      end
      return { lnum = index }
    end
  end
  return nil
end

--- The plan for a new reply below line `lnum`: { kind = "reply", lnum, label, below } (`below` as
--- in below_of).
function M.plan_reply(lines, lnum, ctx)
  local reason = unreadable_reason(lines, lnum, labels_of(ctx))
  if reason then
    return { reason = reason }
  end
  local before, after = M.around(M.sequence(lines, ctx and ctx.segments, labels_of(ctx)), lnum)
  return {
    kind = "reply",
    lnum = lnum,
    label = M.suggest(before, after, M.known_elsewhere(ctx)),
    below = M.below_of(lines, lnum, ctx),
  }
end

--- The words of the reply that part number `part` of a segment belongs to, as the reader joins them
--- before it looks for marks (the lines of one speaker that follow each other), and how many of them
--- are on the lines before that part.
local function words_of_reply(lines, parts, part)
  local first, last = part, part
  while first > 1 and parts[first - 1].speaker == parts[part].speaker do
    first = first - 1
  end
  while last < #parts and parts[last + 1].speaker == parts[part].speaker do
    last = last + 1
  end
  local words, before = {}, 0
  for number = first, last do
    if number == part then
      before = #words
    end
    local line = lines[parts[number].lnum]
    for _, span in ipairs(parser.word_spans(line, parts[number].text_col0 + 1)) do
      words[#words + 1] = line:sub(span[1], span[2])
    end
  end
  return words, before
end

--- Whether a cut before word `number` is inside one of `marks` (proof_rules.marks_in): the mark
--- begins before the cut and ends after it.
local function cuts_a_mark(marks, number)
  for _, mark in ipairs(marks) do
    if mark[1] < number and number <= mark[2] then
      return true
    end
  end
  return false
end

--- Where a split of line `lnum` at byte column `col0` (0-based, the cursor) is made:
--- { cut, first }, where the line keeps its bytes up to `cut` and the text from byte `first` (both
--- 0-based, `cut` <= `first`, what lies between is spaces and is dropped) moves to a new line
--- below. A split is between words: the word under the cursor moves with everything after it, and
--- on a space it is the next word. No mark is cut in two (hljod.nvim#66): where the split would cut
--- one, it is made at the last word before that where it cuts none. Without such a split it is
--- { reason = ... }: the cursor is in the timestamp or the label, on the first word of the text or
--- in a mark that leaves none before it (there would be nothing to keep), or nothing follows it.
local function split_point(lines, lnum, col0, ctx)
  local line = lines[lnum]
  local parts, part = nil, nil
  for _, segment in ipairs(parser.parse_lines(lines, labels_of(ctx))) do
    for number, candidate in ipairs(segment.parts) do
      if candidate.lnum == lnum then
        parts, part = segment.parts, number
      end
    end
  end
  if not parts then
    return { reason = "this line has no transcript text to split" }
  end
  local text_col0 = parts[part].text_col0
  if col0 < text_col0 then
    return { reason = "the cursor is in the timestamp or the label; put it on the word that starts the new reply" }
  end
  local words = parser.word_spans(line, text_col0 + 1)
  local target = nil
  for index, word in ipairs(words) do
    if col0 <= word[2] - 1 then
      target = index
      break
    end
  end
  if not target then
    return { reason = "nothing follows the cursor on this line" }
  end
  local said, before = words_of_reply(lines, parts, part)
  local marks = proof_rules.marks_in(said)
  while target > 1 and cuts_a_mark(marks, before + target) do
    target = target - 1
  end
  if target == 1 then
    return { reason = "the cursor is on the first word of the text; there is nothing before it to keep" }
  end
  return { cut = words[target - 1][2], first = words[target][1] - 1 }
end

--- The plan for a split of line `lnum` at byte column `col0` (0-based, the cursor):
--- { kind = "split", lnum, cut, first, label, below }, see split_point for the cut. Without a split
--- the plan is { reason = ... }.
function M.plan_split(lines, lnum, col0, ctx)
  local reason = unreadable_reason(lines, lnum, labels_of(ctx))
  if reason then
    return { reason = reason }
  end
  local point = split_point(lines, lnum, col0, ctx)
  if point.reason then
    return point
  end
  local before, after = M.around(M.sequence(lines, ctx and ctx.segments, labels_of(ctx)), lnum)
  return {
    kind = "split",
    lnum = lnum,
    cut = point.cut,
    first = point.first,
    label = M.suggest(before, after, M.known_elsewhere(ctx)),
    below = M.below_of(lines, lnum, ctx),
  }
end

--- The label the text of an interjection that follows the reply is written with: the speaker of
--- the cursor line, when that is a fact (a label in its segment, or the transcript's speaker for
--- it, see sequence) and the reader recognises the label on the moved line. Nil otherwise, as for
--- a line below (below_of): a speaker that is only a guess is never written.
local function own_label(lines, lnum, point, ctx)
  local labels = labels_of(ctx)
  local speaker, source = "", "carried"
  for _, entry in ipairs(M.sequence(lines, ctx and ctx.segments, labels)) do
    if entry.lnum == lnum then
      speaker, source = entry.speaker, entry.source
    end
  end
  if speaker == "" or source == "carried" then
    return nil
  end
  local line = lines[lnum]
  local simulated = vim.list_slice(lines)
  simulated[lnum] = line:sub(1, point.cut)
  table.insert(simulated, lnum + 1, speaker .. ": " .. line:sub(point.first + 1))
  if parser.starts_a_speaker_line(simulated, lnum + 1, labels) then
    return speaker
  end
  return nil
end

--- The plan for an interjection at the cursor word of line `lnum`: the line is cut as a split does
--- (see split_point), a line for the other speaker comes between, and the text that moved keeps
--- the speaker of the cursor line: { kind = "interject", lnum, cut, first, label, own, below }.
--- `label` is the speaker of the reply (suggest) and `own` the label of the moved text, false when
--- there is none to write (the cursor line's speaker is a guess); the moved text then follows the
--- reply's speaker like the text of a split, so `below` is as for a split. With `own` the moved
--- text carries on the cursor line's speaker, so the lines below keep theirs and `below` is nil.
function M.plan_interject(lines, lnum, col0, ctx)
  local reason = unreadable_reason(lines, lnum, labels_of(ctx))
  if reason then
    return { reason = reason }
  end
  local point = split_point(lines, lnum, col0, ctx)
  if point.reason then
    return point
  end
  local before, after = M.around(M.sequence(lines, ctx and ctx.segments, labels_of(ctx)), lnum)
  local own = own_label(lines, lnum, point, ctx)
  return {
    kind = "interject",
    lnum = lnum,
    cut = point.cut,
    first = point.first,
    label = M.suggest(before, after, M.known_elsewhere(ctx)),
    own = own or false,
    below = not own and M.below_of(lines, lnum, ctx) or nil,
  }
end

--- The order the speakers are taken in when a line is switched: SPEAKER_nn by number, then the
--- other names alphabetically. It does not depend on where in the buffer a speaker is first
--- heard, so the order is the same after each press.
local function speaker_order(a, b)
  local digits_a, digits_b = parser.speaker_digits(a), parser.speaker_digits(b)
  if digits_a and digits_b and tonumber(digits_a) ~= tonumber(digits_b) then
    return tonumber(digits_a) < tonumber(digits_b)
  end
  if (digits_a ~= nil) ~= (digits_b ~= nil) then
    return digits_a ~= nil
  end
  return a < b
end

--- The speaker a line is switched to: the next speaker the reader knows after `current`, in
--- speaker_order and round again (with two speakers that is the other one). The speakers are
--- those the buffer has (parser.speakers_in) and those of the clip's files (known_elsewhere);
--- UNKNOWN never. Where fewer than two are known, the suggestion is taken (the next free
--- SPEAKER_nn). `remembered` (a list, optional) is a set of speakers that were known at the press
--- before on the same line: a speaker that is only on this line is gone from the buffer once the
--- line has another, and the next press has to be able to come back to it.
--- Returns the speaker and the sorted list of the speakers it chose from.
function M.next_speaker(lines, current, before, after, ctx, remembered)
  local set = parser.speakers_in(lines, labels_of(ctx))
  for _, label in ipairs(M.known_elsewhere(ctx)) do
    set[label] = true
  end
  for _, label in ipairs(remembered or {}) do
    set[label] = true
  end
  set[current] = current ~= "" or nil
  set["UNKNOWN"] = nil
  set[""] = nil
  local known = vim.tbl_keys(set)
  table.sort(known, speaker_order)
  if #known < 2 then
    return M.suggest(before, after, M.known_elsewhere(ctx)), known
  end
  for index, label in ipairs(known) do
    if label == current then
      return known[index % #known + 1], known
    end
  end
  return known[1], known
end

--- The speaker the reader gives each line that belongs to a segment: { [lnum] = speaker }.
local function readers_of(lines, labels)
  local out = {}
  for _, segment in ipairs(parser.parse_lines(lines, labels)) do
    for _, part in ipairs(segment.parts) do
      out[part.lnum] = part.speaker
    end
  end
  return out
end

--- The line numbers as text for a notice: "4", "4 and 6", "4, 6 and 9", at most five, then
--- "(and more)" when there are more (keep_others stops looking a little past five).
local function list_lines(lnums)
  local shown = {}
  for index = 1, math.min(#lnums, 5) do
    shown[index] = tostring(lnums[index])
  end
  local text = table.concat(shown, ", ", 1, math.max(#shown - 1, 1))
  if #shown > 1 then
    text = text .. " and " .. shown[#shown]
  end
  return #lnums > 5 and text .. " (and more)" or text
end

--- The finished lines of a switch, checked by the reader: every line but the cursor line must have
--- the speaker it had before the run of presses began (`base_lines`, the lines before the first
--- press), as `sequence` gives it (a label, else the speaker above in the segment, else the
--- transcript's). `finished` has the cursor line switched; a line that differs gets its own
--- speaker as a label (written into `finished`, listed in `writes`) when that speaker was a fact
--- before the run (a label in its segment, or the transcript's speaker) and the reader recognises
--- the label on it. A line whose speaker was only a guess is never written, however many presses
--- there have been, and is listed in `guessed`; a line whose speaker was a fact but cannot be
--- written (a name the reader knows only from the line that was switched: an untimed `Eva:` is
--- text of the speaker above without it) is listed in `lost`, and the search stops at the sixth
--- (the notice shows five). A line whose speaker was UNKNOWN is a guess in that sense: it is the
--- same voice the transcript could not place, so it follows the new speaker and is listed in
--- `guessed`. Lines the reader calls unreadable (see unreadable_lines) are left alone. A
--- timestamped line without a label whose speaker is a guess is left out: the file does not say
--- whose it is before or after.
--- Passes repeat, since a label written on one line may be what keeps the lines after it right.
local function keep_others(base_lines, finished, lnum, ctx)
  local labels = labels_of(ctx)
  local unreadable = unreadable_lines(finished, labels)
  local segments = ctx and ctx.segments
  local base_entry = {}
  for _, entry in ipairs(M.sequence(base_lines, segments, labels)) do
    base_entry[entry.lnum] = entry
  end
  local writes, tried = {}, {}
  -- A line that is only an empty label (`Eva:`, which the reader skips and warns about) is read as
  -- a label while its name is known; once the name is gone it is text of the speaker above, and the
  -- warning with it. Such a line has no speaker to keep, but it must stay what it is.
  local function empty_labels(source)
    local out = {}
    for _, entry in ipairs(parser.unparsed_lines(source, labels)) do
      if entry.category == "empty" then
        out[entry.lnum] = parser.empty_label(source[entry.lnum])
      end
    end
    return out
  end
  local empty_before = empty_labels(base_lines)
  while true do
    local guessed, lost, written_now = {}, {}, false
    for _, entry in ipairs(M.sequence(finished, segments, labels)) do
      local index = entry.lnum
      local base = base_entry[index]
      if index ~= lnum and base and entry.speaker ~= base.speaker then
        local fact = base.speaker ~= "" and base.source ~= "carried"
        -- An untimed line with a label of its own in the lines before the run: the label is what
        -- the reader read it by, and it is not put in front of the line a second time.
        local labelled = not parser.parse_line(base_lines[index])
          and parser.starts_a_speaker_line(base_lines, index, labels)
        if unreadable[index] then
          -- Never written on, whatever it is, but a labelled line that loses its label is lost.
          if fact and labelled then
            lost[#lost + 1] = index
          end
        elseif fact then
          if not labelled and not tried[index] then
            tried[index] = true
            local before = finished[index]
            finished[index] = base.speaker .. ": " .. before
            if parser.starts_a_speaker_line(finished, index, labels) then
              writes[index] = base.speaker
              written_now = true
              break
            end
            finished[index] = before
          end
          if base.speaker == "UNKNOWN" and not labelled and not parser.parse_line(finished[index]) then
            -- The transcript's name for a voice it could not place: a plain line is the same
            -- unplaced voice, so it follows the new speaker (a notice names it) and nothing known
            -- is lost. A line with an UNKNOWN label of its own is lost like any other name.
            guessed[#guessed + 1] = index
          else
            lost[#lost + 1] = index
          end
        elseif not parser.parse_line(finished[index]) then
          guessed[#guessed + 1] = index
        end
        if #lost > 5 then
          -- The notice shows five, and every line costs a reading of the whole buffer.
          return writes, guessed, lost, base_entry
        end
      end
    end
    if not written_now then
      local empty_after = empty_labels(finished)
      for index = 1, #base_lines do
        if empty_before[index] and index ~= lnum and not empty_after[index] then
          base_entry[index] = { speaker = empty_before[index], source = "label" }
          lost[#lost + 1] = index
        end
      end
      table.sort(lost)
      return writes, guessed, lost, base_entry
    end
  end
end

--- The first line of each stretch of consecutive line numbers.
local function stretch_starts(lnums)
  local out = {}
  for index, lnum in ipairs(lnums) do
    if index == 1 or lnums[index - 1] ~= lnum - 1 then
      out[#out + 1] = lnum
    end
  end
  return out
end

--- The plan for changing the speaker of line `lnum`: { kind = "switch", lnum, from, to, separator,
--- label, current, guess, known, writes, guessed, finished } where the 0-based byte columns `from`
--- to `to` (exclusive) are the label that is replaced by `label`; an empty one (`[00:12.34] : text`)
--- is a label, and keeps its separator, while a line that has no label gets `label .. ": "` written
--- at `from` (`separator` is true, and from == to), `current` is the speaker the line has now (`guess` when that is carried over
--- from the segment before), `writes` is { [lnum] = label } for the lines that get their own
--- speaker as a label so that they keep it, `guessed` the lines that follow the new speaker
--- because their speaker was only a guess (nothing is written on them), `known` the speakers it
--- chose from and `finished` the lines as they will be. A line with a label gets it replaced, a
--- line without one (a timestamped line, or an untimed one, which is text of the speaker above)
--- gets the label written in front of its text. The line must be a line of a segment: not a blank
--- one, one before the first timestamp, an empty label (which the reader skips) or a timestamp
--- that does not parse; the plan is then { reason = ... }, as it is when the switch would take a
--- speaker away from other lines that cannot be given a label to keep it (see keep_others).
---
--- `run` (optional) is what the presses before this one on the same line left: { lines, known }, the
--- lines before the first press and the speakers it chose from. Every line is judged against those
--- lines, and the speakers are chosen from them as well: a speaker that only the line had is gone
--- from the buffer once the line has another, and has to be able to come back.
function M.plan_switch(lines, lnum, ctx, run)
  local labels = labels_of(ctx)
  local line = lines[lnum]
  -- A line the reader reports as unreadable (a timestamp that does not parse), and what belongs to
  -- it, is never changed, whatever it looks like to the parser: it is read as text of the line
  -- above until it is mended.
  local reason = unreadable_reason(lines, lnum, labels)
  if reason then
    return { reason = reason }
  end
  local category = nil
  for _, entry in ipairs(parser.unparsed_lines(lines, labels)) do
    if entry.lnum == lnum then
      category = entry.category
    end
  end
  local part = nil
  for _, segment in ipairs(parser.parse_lines(lines, labels)) do
    for _, candidate in ipairs(segment.parts) do
      if candidate.lnum == lnum then
        part = candidate
      end
    end
  end
  if not part then
    if category == "empty" then
      return {
        reason = "this line is an empty label, which is not read as a line of the transcript; give it text first",
      }
    end
    return { reason = "this line has no transcript text, so it has no speaker to change" }
  end
  local bom = line:sub(1, 3) == "\239\187\191" and 3 or 0
  -- The bytes `from` to `to` (0-based, exclusive) are the label that is replaced; a line that has
  -- no label gets `label .. ": "` written at `from` (`separator`). Whether there is a label is
  -- asked of the parser (split_label, which also finds an empty one, as in `[00:12.34] : text`),
  -- not guessed from the length of the speaker; an existing label keeps the separator it has.
  local from, to, separator = 0, 0, true
  local timestamped = parser.parse_line(line) ~= nil
  if timestamped then
    local _, _, _, rest, at = parser.split_timestamp(line:sub(bom + 1))
    from = bom + at - 1
    to = from
    local existing = parser.split_label(rest)
    if not existing then
      -- "label:" with nothing after the colon, for a label the reader knows.
      local bare = parser.empty_label(rest)
      existing = bare ~= nil and bare == part.speaker and bare or nil
    end
    if existing then
      to = from + #existing
      separator = false
    end
  elseif parser.starts_a_speaker_line(lines, lnum, labels) then
    to = #parser.split_label(line)
    separator = false
  end
  local entries = M.sequence(lines, ctx and ctx.segments, labels)
  local current, source = "", "carried"
  for _, entry in ipairs(entries) do
    if entry.lnum == lnum then
      current, source = entry.speaker, entry.source
    end
  end
  local before, after = M.around(entries, lnum)
  local base_lines = run and run.lines or lines
  local label, known = M.next_speaker(lines, current, before, after, ctx, run and run.known)
  -- The next speaker the reader would take for this line: a name that no timestamped line, no
  -- file of the clip has any more is text of the speaker above on an untimed line, so the next
  -- one in the order is tried.
  local function switched_lines(candidate)
    local finished = vim.list_slice(lines)
    finished[lnum] = line:sub(1, from) .. candidate .. (separator and ": " or "") .. line:sub(to + 1)
    return finished
  end
  local finished
  local tried = 0
  while true do
    finished = switched_lines(label)
    if readers_of(finished, labels)[lnum] == label or tried >= #known then
      break
    end
    tried = tried + 1
    label = M.next_speaker(lines, label, before, after, ctx, known)
  end
  if readers_of(finished, labels)[lnum] ~= label then
    return { reason = "the reader would not take " .. label .. " for a speaker on this line" }
  end
  local writes, guessed, lost, base_entry = keep_others(base_lines, finished, lnum, ctx)
  if #lost > 0 then
    local names, seen = {}, {}
    for _, index in ipairs(lost) do
      local name = base_entry[index].speaker
      if not seen[name] then
        seen[name] = true
        names[#names + 1] = name
      end
    end
    local advice = ' give %s a timestamped line, or add it to "speakers" in corrections.json'
    if #names == 1 and names[1] == "UNKNOWN" then
      -- A voice the transcript could not place is not a speaker to add: say who spoke first.
      advice = " give the line a speaker first (UNKNOWN stands for a voice the transcript could not place)"
    end
    return {
      reason = string.format(
        "nothing is changed: line %s would become text of the speaker above, since %s is known to the reader"
          .. " only from this line (an untimed label is read only for a speaker that a timestamped line or"
          .. " a file of the clip has);"
          .. advice,
        list_lines(lost),
        table.concat(names, ", "),
        #names > 1 and "them" or names[1]
      ),
    }
  end
  return {
    kind = "switch",
    lnum = lnum,
    from = from,
    to = to,
    separator = separator,
    label = label,
    current = current,
    guess = source == "carried",
    known = known,
    writes = writes,
    guessed = guessed,
    finished = finished,
    base_lines = base_lines,
  }
end

--- What the reader makes of a line that a speaker key wrote and the user then edited: nil when
--- it is a speaker line of its own (a label the reader knows, with or without text), a blank
--- line, or a timestamped line; else { lnum, kind, name } for a line the reader takes for text of
--- the speaker above. kind is "unknown" (`name` is the word before the first ": ") or "missing"
--- (there is no "label: " at the start at all, as when the colon or the space was removed).
function M.judge(lines, lnum, labels)
  local line = lines[lnum]
  if not line or not parser.flat_spaces(line):match("%S") then
    return nil
  end
  if parser.starts_a_speaker_line(lines, lnum, labels) then
    return nil
  end
  local name = parser.split_label(line)
  if name and name ~= "" then
    return { lnum = lnum, kind = "unknown", name = name }
  end
  return { lnum = lnum, kind = "missing" }
end

--- The notice for a judged line. `clip` is true when the buffer has a clip: the clip's own
--- speakers (the transcript's and the `speakers` of corrections.json) are then known to the
--- reader, and a name added to `speakers` makes the file accept the line as that speaker's.
function M.notice(problem, clip)
  local head
  if problem.kind == "unknown" then
    head = string.format(
      'line %d: "%s" is not a speaker the reader knows, so the line is read as text of the speaker above.',
      problem.lnum,
      problem.name
    )
  else
    head = string.format(
      'line %d does not start with a speaker label ("name: ", with the colon and the space),'
        .. " so it is read as text of the speaker above.",
      problem.lnum
    )
  end
  local advice
  if clip then
    advice = " Write SPEAKER_nn or a speaker of this clip,"
      .. ' or add the name to "speakers" in corrections.json (it is read again when you save'
      .. " or return to this window)."
  else
    advice = " Write SPEAKER_nn or a speaker that has a timestamped line."
  end
  if problem.kind == "missing" then
    advice = advice:gsub("^ Write", " Start the line with")
  end
  return head .. advice
end

-- The editing half.

-- Buffers in which a speaker line is being written: the snippet is active, or its field is
-- being typed over. bufnr -> augroup name.
local armed = {}

--- Insert, replace or select mode is on right now. The one-key normal mode of `<C-o>` is not
--- (`mode()` says "n" there), nor is a mapping that has typed <Esc>.
local function editing_mode()
  return vim.fn.mode():match("^[iRsS\19]") ~= nil
end

--- True from the moment a speaker line is put in until insert mode is left. The handler that
--- turns cursor following off when typing starts (player.lua) reads it: the keys pass through
--- normal mode on the way to the field, and that is not the end of the typing.
function M.active(bufnr)
  return armed[bufnr] ~= nil
end

local key_namespace = vim.api.nvim_create_namespace("hljod_speaker_keys")

-- The line the keys wrote, until insert mode is left: an extmark over it, which follows the line
-- when lines are typed above or below. Once the line is deleted or undone the mark is empty (and
-- an emptied line is blank, which gets no notice either). bufnr -> { id, width, third }, `width`
-- being the number of digits of the suggested label, which a number typed over the field is
-- padded to. `third` is the same kind of mark over the line of moved text of an interjection
-- whose label was left for the reader to write ({ id, original }, the text it had), so that a
-- label typed there is settled and judged like the one on the reply line.
local written_namespace = vim.api.nvim_create_namespace("hljod_speaker_written")
local written = {}

local function mark_line(bufnr, row)
  local line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
  return vim.api.nvim_buf_set_extmark(bufnr, written_namespace, row - 1, 0, {
    end_row = row - 1,
    end_col = #line,
    right_gravity = false,
    end_right_gravity = true,
  })
end

local function mark_written(bufnr, row, width, third_row)
  written[bufnr] = { width = width, id = mark_line(bufnr, row) }
  if third_row then
    written[bufnr].third = {
      id = mark_line(bufnr, third_row),
      original = vim.api.nvim_buf_get_lines(bufnr, third_row - 1, third_row, false)[1] or "",
    }
  end
end

local function forget_written(bufnr)
  written[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, written_namespace, 0, -1)
  end
end

--- The line the keys wrote, now: the first line inside the mark that is not blank (a <CR> typed
--- before the text leaves the mark starting on a blank line). Nil when the line is gone.
local function written_line(bufnr, id)
  local entry = written[bufnr]
  if not entry or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, written_namespace, id or entry.id, { details = true })
  local details = mark[3]
  if not mark[1] or not details or (details.end_row == mark[1] and details.end_col == mark[2]) then
    return nil
  end
  for row = mark[1], details.end_row do
    local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
    if parser.flat_spaces(line):match("%S") then
      return row + 1
    end
  end
  return nil
end

--- The label a number typed over the field makes: SPEAKER_1 next to SPEAKER_01 is a speaker
--- nobody has. A label the buffer or the clip has is kept; else the known SPEAKER_nn of the same
--- value; else the number padded to `width` digits. What was typed is never shortened. Nil when
--- the label is already right or is no SPEAKER_nn.
function M.normalise_label(label, known, width)
  local digits = parser.speaker_digits(label)
  if not digits or known[label] then
    return nil
  end
  local same = {}
  for other in pairs(known) do
    local other_digits = parser.speaker_digits(other)
    if other_digits and tonumber(other_digits) == tonumber(digits) then
      same[#same + 1] = other
    end
  end
  table.sort(same)
  if same[1] then
    return same[1]
  end
  local padded = string.rep("0", (width or 2) - #digits) .. digits
  return padded ~= digits and "SPEAKER_" .. padded or nil
end

--- The label of the written line, written with the width the clip's labels have, in the undo
--- step of the line itself. Only the label is touched, and the cursor stays on its character.
local function normalise_written(bufnr, lnum, session)
  local entry = written[bufnr]
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local line = lines[lnum]
  local label = line and (parser.split_label(line) or parser.empty_label(line))
  if not label or line:sub(1, #label) ~= label then
    return
  end
  local replacement =
    M.normalise_label(label, parser.speakers_in(lines, session and session.clip_labels, lnum), entry.width)
  if not replacement then
    return
  end
  -- Where the cursor is, before the edit: Neovim moves a cursor on the line itself when text is
  -- put in before it, and in `<C-o>` differently from normal mode, so the position is set
  -- explicitly afterwards (a cursor after the label stays on its character, one inside it stays).
  local on_line = vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_win_get_cursor(0)[1] == lnum
  local col = on_line and vim.api.nvim_win_get_cursor(0)[2] or nil
  vim.api.nvim_buf_call(bufnr, function()
    pcall(vim.cmd, "undojoin")
    vim.api.nvim_buf_set_text(bufnr, lnum - 1, 0, lnum - 1, #label, { replacement })
  end)
  if col then
    pcall(vim.api.nvim_win_set_cursor, 0, { lnum, col >= #label and col + #replacement - #label or col })
  end
end

--- Whether the number of the label is still being typed: a window that shows the buffer has its
--- cursor in the label (up to the colon) of the written line, or select mode has the field
--- selected. Normalising then would change the text under the snippet's field and the digits
--- still to come.
local function typing_in_label(bufnr, lnum)
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  local label = parser.split_label(line) or parser.empty_label(line)
  if not label then
    return true
  end
  -- A number can only get another digit while insert or select mode is on. After an <Esc> in a
  -- mapping, or in a command run through <C-o>, it cannot (typing goes on after the save with
  -- the label as it is written, see the notes in design.md), and a save that quits has to write it.
  if not editing_mode() then
    return false
  end
  if vim.api.nvim_get_current_buf() == bufnr and vim.fn.mode():match("^[sS\19]") then
    return true
  end
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    local cursor = vim.api.nvim_win_get_cursor(win)
    if cursor[1] == lnum and cursor[2] <= #label then
      return true
    end
  end
  return false
end

--- Before the buffer is written while the line is still being written (`<C-o>:w`, an autosave,
--- `:wq` from insert mode): the file and the revised srt built from it get the label as it will
--- be, not as typed. The line stays armed: it is settled again when insert mode is left, which
--- then finds nothing to change, and typing goes on where the cursor is. Not while the number is
--- still being typed (it may get another digit), then the file has it as typed.
local function normalise_before_write(bufnr)
  local session = require("hljod.player").get_session_for_buffer(bufnr)
  local entry = written[bufnr]
  for _, id in ipairs({ entry and entry.id or -1, entry and entry.third and entry.third.id or -1 }) do
    local lnum = id ~= -1 and written_line(bufnr, id) or nil
    if lnum and not typing_in_label(bufnr, lnum) then
      normalise_written(bufnr, lnum, session)
    end
  end
end

--- A label that is not finished: the number is gone (`SPEAKER_:`), or the colon or the space.
--- A name the user chose (`Zed:`) is finished, only not known, and gets its notice once.
local function incomplete(problem)
  return problem.kind == "missing" or problem.name:match("^SPEAKER_?$") ~= nil
end

-- A line that got a notice, and whose label is not finished, stays watched: when insert mode is
-- left on it again and it is still a line the reader takes for text of the speaker above, the
-- notice is given again (the text was written after the notice, as when the number was emptied
-- by a key of the user's own and insert mode was left at once). Only an insert mode left with the
-- cursor on the line counts. bufnr -> { id = the mark of the line }. The watch ends when the line is
-- right, blank, gone or given a name, or the buffer is left.
local watch_namespace = vim.api.nvim_create_namespace("hljod_speaker_watch")
local watching = {}

local function unwatch(bufnr)
  local entry = watching[bufnr]
  watching[bufnr] = nil
  if entry then
    pcall(vim.api.nvim_del_augroup_by_name, entry.group)
  end
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, watch_namespace, 0, -1)
  end
end

local function watch(bufnr, lnum)
  unwatch(bufnr)
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  local id = vim.api.nvim_buf_set_extmark(bufnr, watch_namespace, lnum - 1, 0, {
    end_row = lnum - 1,
    end_col = #line,
    right_gravity = false,
    end_right_gravity = true,
  })
  local group = "HljodSpeakerWatch" .. bufnr
  watching[bufnr] = { id = id, group = group }
  vim.api.nvim_create_augroup(group, { clear = true })
  vim.api.nvim_create_autocmd("InsertLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      -- Not while a speaker line is being written: that one is settled and judged by itself.
      if armed[bufnr] then
        return
      end
      local mark = vim.api.nvim_buf_get_extmark_by_id(bufnr, watch_namespace, id, { details = true })
      local details = mark[3]
      if not mark[1] or not details or (details.end_row == mark[1] and details.end_col == mark[2]) then
        return unwatch(bufnr)
      end
      local row = mark[1] + 1
      -- Insert mode left on another line (the cursor is where it was left) is work elsewhere: the
      -- line is judged when insert mode is left on it, not before.
      if vim.api.nvim_win_get_cursor(0)[1] ~= row then
        return
      end
      local session = require("hljod.player").get_session_for_buffer(bufnr)
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      local problem = M.judge(lines, row, session and session.clip_labels)
      if problem then
        notify(M.notice(problem, session ~= nil))
      end
      -- Over when the line is right or blank, and when the label is a name the user chose: that
      -- is finished, only not known, and has had its notice.
      if not (problem and incomplete(problem)) then
        unwatch(bufnr)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "BufWipeout" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      unwatch(bufnr)
    end,
  })
end

--- What is left of the speaker line when insert mode is left (or the buffer is): the number
--- written with the width of the clip's labels, then the one notice if the reader does not know
--- the label. Nothing for a line that is gone, undone or blank. The same for the line of moved
--- text of an interjection when a label was typed on it (it is left alone when its text is as it
--- was: then the notice that it has no label has been given).
local function settle_written(bufnr)
  local entry = written[bufnr]
  if not entry then
    return
  end
  local session = require("hljod.player").get_session_for_buffer(bufnr)
  local marks = { entry.id }
  if entry.third then
    marks[#marks + 1] = entry.third.id
  end
  for index, id in ipairs(marks) do
    local lnum = written_line(bufnr, id)
    local line = lnum and vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    if lnum and not (index == 2 and line == entry.third.original) then
      normalise_written(bufnr, lnum, session)
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      local problem = M.judge(lines, lnum, session and session.clip_labels)
      if problem then
        notify(M.notice(problem, session ~= nil))
        if incomplete(problem) then
          watch(bufnr, lnum)
        end
      end
    end
  end
end

-- The snippet session this module started in a buffer, to end it with the line: bufnr ->
-- { engine, handle }. The handle is the session (built-in) or the snippet (LuaSnip), and a
-- session is only ended when it is still the one the module started: a snippet of the user's
-- own that came after it is theirs.
local own_snippet = {}

--- End the snippet session that the key started, when it is still the current one. A snippet that
--- stays jumpable after the line is finished would turn a later <Tab> of the user's own mapping
--- into a jump to the stops of this line.
local function end_own_snippet(bufnr)
  local own = own_snippet[bufnr]
  own_snippet[bufnr] = nil
  if not own or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  pcall(vim.api.nvim_buf_call, bufnr, function()
    if own.engine == "luasnip" then
      local ok, luasnip = pcall(require, "luasnip")
      local node = ok and luasnip.session and luasnip.session.current_nodes[bufnr]
      local snippet = node and node.parent and node.parent.snippet
      if snippet and snippet == own.handle then
        luasnip.unlink_current()
      end
    elseif vim.snippet._session ~= nil and vim.snippet._session == own.handle then
      vim.snippet.stop()
    end
  end)
end

-- The keys that empty the selected number. In select mode that was entered from insert mode
-- they delete the selection and leave for normal mode (what is typed next then runs as commands),
-- where typing a character replaces it and stays in insert mode. So while a speaker line is being
-- written they are mapped to the same thing typing does: change the selection to nothing. bufnr ->
-- { [lhs] = the buffer's own select-mode mapping of the user's (a maparg dict) or false }.
local EMPTYING_KEYS = { "<BS>", "<Del>", "<C-h>" }
local EMPTYING_DESC = "hljod: empty the selected number"
local emptying = {}

local function is_emptying_map(found)
  return found.desc == EMPTYING_DESC
end

local function map_emptying(bufnr)
  if emptying[bufnr] then
    return
  end
  local saved = {}
  emptying[bufnr] = saved
  vim.api.nvim_buf_call(bufnr, function()
    for _, lhs in ipairs(EMPTYING_KEYS) do
      local old = vim.fn.maparg(lhs, "s", false, true)
      -- Only a mapping of this buffer is taken away and put back; a global one is only hidden.
      saved[lhs] = type(old) == "table" and old.buffer == 1 and next(old) ~= nil and old or false
      pcall(vim.keymap.set, "s", lhs, '<C-g>"_c', {
        buffer = bufnr,
        noremap = true,
        silent = true,
        nowait = true,
        desc = EMPTYING_DESC,
      })
    end
  end)
end

local function unmap_emptying(bufnr)
  local saved = emptying[bufnr]
  emptying[bufnr] = nil
  if not saved or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  for _, lhs in ipairs(EMPTYING_KEYS) do
    -- only our own mapping is taken away, and what was there before comes back only then: a
    -- mapping put on the key since is the user's and stays
    local result = maps.delete_ours(bufnr, "s", lhs, is_emptying_map)
    local old = saved[lhs]
    if old and result ~= "theirs" then
      pcall(vim.fn.mapset, "s", false, old)
    end
  end
end

local function disarm(bufnr)
  local group = armed[bufnr]
  armed[bufnr] = nil
  unmap_emptying(bufnr)
  end_own_snippet(bufnr)
  forget_written(bufnr)
  if group then
    pcall(vim.api.nvim_del_augroup_by_name, group)
  end
  if next(armed) == nil then
    vim.on_key(nil, key_namespace)
  end
end

--- Make what is typed into the snippet one undo step with the line itself. Undo is synced while
--- Neovim waits for a key in select mode (the field is selected) and again around the snippet's
--- own jumps, so the typed text would otherwise be a step of its own and one `u` would leave
--- the label behind. The join has to come with the key itself, before it is processed (a key
--- typed over the field deletes it before any autocommand runs), so it is done in `on_key`. It
--- applies to the keys typed in insert mode and select mode until insert mode is left.
local function arm(bufnr)
  pcall(settle_written, bufnr)
  disarm(bufnr)
  local name = "HljodSpeaker" .. bufnr
  local group = vim.api.nvim_create_augroup(name, { clear = true })
  armed[bufnr] = name
  map_emptying(bufnr)
  vim.on_key(function()
    if armed[vim.api.nvim_get_current_buf()] and editing_mode() then
      pcall(vim.cmd, "undojoin")
    end
  end, key_namespace)
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    buffer = bufnr,
    callback = function()
      if vim.v.event.new_mode == "n" then
        -- Leaving insert mode through the snippet's own steps passes normal mode on the way to
        -- the next field; only the mode after the dust has settled counts.
        vim.schedule(function()
          if armed[bufnr] == name and not editing_mode() then
            pcall(settle_written, bufnr)
            disarm(bufnr)
          end
        end)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePre", {
    group = group,
    buffer = bufnr,
    callback = function()
      pcall(normalise_before_write, bufnr)
    end,
  })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      pcall(settle_written, bufnr)
      disarm(bufnr)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      disarm(bufnr)
    end,
  })
end

local warned_luasnip = false

--- The engine to expand with: "luasnip" when chosen and installed (its module), else the
--- built-in one. LuaSnip is not looked at unless chosen; chosen but missing gives one notice.
local function engine()
  if config.current.snippet_engine == "luasnip" then
    local ok, luasnip = pcall(require, "luasnip")
    if ok then
      return "luasnip", luasnip
    end
    if not warned_luasnip then
      warned_luasnip = true
      notify(
        'snippet_engine is "luasnip" but LuaSnip is not installed; using the built-in snippets',
        vim.log.levels.INFO
      )
    end
  end
  return "builtin", nil
end

--- Put the label in at the cursor (column 0 of the new line) and select its field. `third` is for
--- an interjection (see snippet_body).
local function expand(label, third, bufnr)
  local kind, luasnip = engine()
  local body = M.snippet_body(label, third)
  if kind == "luasnip" then
    luasnip.lsp_expand(body)
    local node = luasnip.session and luasnip.session.current_nodes[bufnr]
    local snippet = node and node.parent and node.parent.snippet
    own_snippet[bufnr] = snippet and { engine = "luasnip", handle = snippet } or nil
    return
  end
  if vim.snippet.active() then
    vim.snippet.stop()
  end
  vim.snippet.expand(body)
  own_snippet[bufnr] = vim.snippet._session and { engine = "builtin", handle = vim.snippet._session } or nil
end

--- Plain text instead of a snippet, for when insert mode could not be entered.
local function put_plain(plan, bufnr, row)
  local text = plan.label .. ": "
  local put = { text }
  if plan.kind == "interject" then
    put[2] = plan.own and (plan.own .. ": ") or ""
  end
  vim.api.nvim_buf_set_text(bufnr, row - 1, 0, row - 1, 0, put)
  vim.api.nvim_win_set_cursor(0, { row, #text })
end

--- Carry out a plan in the current window, from insert mode: edit the lines, then expand the
--- label. Everything happens in one insert session, so one `u` undoes all of it.
local function perform(bufnr, plan)
  local row
  local below = plan.below
  if below and below.label then
    -- The line below has the speaker of the line above it; it keeps it as its own label, now
    -- that the new line comes between.
    vim.api.nvim_buf_set_text(bufnr, below.lnum - 1, 0, below.lnum - 1, 0, { below.label .. ": " })
  end
  if plan.kind == "reply" then
    vim.api.nvim_buf_set_lines(bufnr, plan.lnum, plan.lnum, false, { "" })
    row = plan.lnum + 1
  else
    -- The line is cut where the text before the new reply ends; the spaces up to the moved word
    -- go, the rest stays byte for byte and becomes the new line.
    vim.api.nvim_buf_set_text(bufnr, plan.lnum - 1, plan.cut, plan.lnum - 1, plan.first, { "", "" })
    row = plan.lnum + 1
  end
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  -- The lines the plan puts in before the line below: one, two for an interjection.
  local added = plan.kind == "interject" and 2 or 1
  if below and not below.label then
    notify(
      string.format(
        "line %d has no speaker label and none is known for it, so it now follows the new speaker;"
          .. " write its label if it should not",
        below.lnum + added
      )
    )
  end
  if plan.kind == "interject" and not plan.own then
    notify(
      string.format(
        "line %d, the text after the reply, has no speaker label and none is known for it, so it follows the"
          .. " reply's speaker; write its label at the last stop (Tab) if it should not",
        plan.lnum + 2
      )
    )
  end
  if not editing_mode() then
    put_plain(plan, bufnr, row)
    return
  end
  arm(bufnr)
  local third = nil
  if plan.kind == "interject" then
    third = plan.own
  end
  expand(plan.label, third, bufnr)
  local digits = parser.speaker_digits(plan.label)
  mark_written(bufnr, row, digits and #digits or 2, plan.kind == "interject" and not plan.own and row + 1 or nil)
end

--- Run a plan: from normal mode, insert mode is entered first and the editing runs in it.
local function run(bufnr, plan)
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)
  vim.cmd("startinsert")
  vim.schedule(function()
    if not vim.api.nvim_buf_is_valid(bufnr) or vim.api.nvim_get_current_buf() ~= bufnr then
      return
    end
    if vim.api.nvim_buf_get_changedtick(bufnr) ~= tick then
      vim.cmd("stopinsert")
      notify(
        "keys typed ahead went into the current line before the speaker line could be added, so nothing"
          .. " was added; `u` removes what was typed"
      )
      return
    end
    local ok, err = pcall(perform, bufnr, plan)
    if not ok then
      vim.cmd("stopinsert")
      notify("could not add the speaker line (" .. tostring(err) .. ")")
    end
  end)
end

--- What the clip's files say about speakers, for the buffer's session. Read again now (the set
--- the reader uses is refreshed with it), so that a label suggested here is one the reader
--- recognises on the new line. Without a session the reader knows no files, so neither does
--- the suggestion: only the buffer's own speakers and SPEAKER_nn.
local function context(bufnr)
  local ok, result = pcall(function()
    local session = require("hljod.player").get_session_for_buffer(bufnr)
    if not session then
      return nil
    end
    return (require("hljod.subs").refresh_labels(session, bufnr))
  end)
  return ok and result or nil
end

--- The keys write in insert mode in a callback that runs after the keys already typed ahead, and
--- a macro is all typeahead: what it types would end up in the line the cursor is on. An error
--- ends the macro, so none of the rest of it runs either.
local function refuse_in_macro()
  if vim.fn.reg_executing() ~= "" then
    error("hljod: the speaker keys do not work in a macro", 0)
  end
end

local function writable(bufnr)
  if not vim.bo[bufnr].modifiable then
    notify("this buffer is not modifiable; no speaker line was added")
    return false
  end
  return true
end

--- An empty reply below the cursor line, whatever the column, for the speaker who is not the
--- current one.
function M.new_reply(bufnr)
  refuse_in_macro()
  if not writable(bufnr) then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local plan = M.plan_reply(lines, vim.api.nvim_win_get_cursor(0)[1], context(bufnr))
  if plan.reason then
    notify(plan.reason)
    return nil
  end
  run(bufnr, plan)
  return plan
end

--- The plan of a key that cuts the cursor line, made from the buffer and the cursor, and run.
local function cut_and_run(bufnr, plan_of)
  refuse_in_macro()
  if not writable(bufnr) then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local plan = plan_of(lines, cursor[1], cursor[2], context(bufnr))
  if plan.reason then
    notify(plan.reason)
    return nil
  end
  run(bufnr, plan)
  return plan
end

--- Split the cursor line between words; the rest goes to a new line for the other speaker.
function M.split(bufnr)
  return cut_and_run(bufnr, M.plan_split)
end

--- Put a reply of the other speaker in at the cursor word: the line is cut there, an empty line
--- for the other speaker comes between, and the rest keeps its speaker, label written out.
function M.interject(bufnr)
  return cut_and_run(bufnr, M.plan_interject)
end

-- The run of presses on one line: bufnr -> { lnum, lines, known, states }. `lines` are the
-- lines before the first press, `known` the speakers chosen from, `states` every text the run
-- has left the buffer in (the lines before the first press, and after each press, the last 32).
-- Another press on the same line while the buffer is exactly one of them belongs to the run,
-- and is judged against its lines, so an undo or a redo inside the run does not end it; any other
-- edit does. A write is no edit, and neither is an autosave, since they leave the text as it is.
local switched = {}

--- Change the speaker of the cursor line to the next one the reader knows, the label only. It
--- is a plain edit in normal mode, so it works in a macro (a count is ignored) and is one undo
--- step; it is not repeated by `.`.
function M.switch(bufnr)
  if not writable(bufnr) then
    return nil
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local series = switched[bufnr]
  -- A run goes on from any state it has been in: the lines before the first press, and those after
  -- each press, so an undo or a redo inside the run does not start a new one (and a guess would
  -- be taken for a fact).
  local matches = false
  if series and series.lnum == lnum then
    for _, state in ipairs(series.states) do
      if vim.deep_equal(state, lines) then
        matches = true
        break
      end
    end
  end
  if not matches then
    series = nil
  end
  local plan = M.plan_switch(lines, lnum, context(bufnr), series)
  if plan.reason then
    notify(plan.reason)
    return nil
  end
  for index, label in pairs(plan.writes) do
    vim.api.nvim_buf_set_text(bufnr, index - 1, 0, index - 1, 0, { label .. ": " })
  end
  vim.api.nvim_buf_set_text(
    bufnr,
    plan.lnum - 1,
    plan.from,
    plan.lnum - 1,
    plan.to,
    { plan.label .. (plan.separator and ": " or "") }
  )
  local states = series and series.states or { plan.base_lines }
  if #states >= 32 then
    table.remove(states, 2)
  end
  states[#states + 1] = plan.finished
  switched[bufnr] = { lnum = plan.lnum, lines = plan.base_lines, known = plan.known, states = states }
  for _, index in ipairs(stretch_starts(plan.guessed)) do
    notify(
      string.format(
        "line %d has no speaker label and none is known for it, so it now follows the new speaker;"
          .. " write its label if it should not",
        index
      )
    )
  end
  return plan
end

return M

-- Pure parsing of proofreading lines: [mm:ss.cc] SPEAKER: text
local pyunicode = require("hljod.pyunicode")
local char_kind, is_word_kind = pyunicode.char_kind, pyunicode.is_word_kind
local char_at, char_before = pyunicode.char_at, pyunicode.char_before

local M = {}

--- Normalize external text: strip UTF-8 BOM and normalize CRLF/CR to LF.
function M.normalize_text(text)
  text = tostring(text)
  if text:sub(1, 3) == "\239\187\191" then
    text = text:sub(4)
  end
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  return text
end

--- Normalize one line read from external text or a buffer.
function M.normalize_line(line)
  line = tostring(line)
  if line:sub(1, 3) == "\239\187\191" then
    line = line:sub(4)
  end
  -- Strip line-ending CR only; trailing spaces may be syntax (e.g. an
  -- empty speaker utterance "SPEAKER_00: ") and are trimmed from text
  -- after parsing.
  return (line:gsub("\r+$", ""))
end

--- The line with every space that Python's \s counts written as ASCII spaces (pyunicode).
M.flat_spaces = pyunicode.flat_spaces

--- The line syntax in one place, on the line as the file has it: the reader (parse_line,
--- parse_lines, unparsed_lines, proof_rules) and the writer (proof_line, below) all go
--- through these, so what one writes the other reads back the same. Each works on
--- flat_spaces(text) and cuts its parts from the original text, so Unicode spaces count
--- as spaces for the syntax and the text keeps its own characters. They return nil when
--- the text does not have the syntax. Positions are 1-based byte positions.

--- "[mm:ss.cc]" followed by a space: minutes, seconds, fraction (strings) and the rest of
--- the line after the spaces.
function M.split_timestamp(line)
  local minutes, seconds, fraction, at = M.flat_spaces(line):match("^%[(%d+):(%d+)%.(%d+)%]%s+()")
  if minutes then
    return minutes, seconds, fraction, line:sub(at), at
  end
  return nil
end

--- hljod: _ASIDE at byte `at`, a "<" or a "[". "<laughs>" is something that is heard or happens: a
--- letter, then word characters, spaces, commas, full stops and hyphens, the last one a word
--- character. "[hesitant:]" is the transcriber's own words: free text with a letter in it and none
--- of the signs of the other marks, nor the characters that stand for a mark while a text is read
--- (proof_rules, read_marks). Returns the byte after it, or nil.
function M.aside_at(text, at)
  if text:byte(at) == 0x5B then
    local close = text:find("[%[%]<>()*]", at + 1)
    if not close or text:byte(close) ~= 0x5D then
      return nil
    end
    local inside = text:sub(at + 1, close - 1)
    if inside:find("\226\134[\145\147]") or inside:find("\238\128[\128-\130]") then
      return nil
    end
    if inside:find("%a") then
      return close + 1
    end
    for char in inside:gmatch("[\194-\244][\128-\191]*") do
      if char_kind(char) == "letter" then
        return close + 1
      end
    end
    return nil
  end
  local _, last = text:find("^[%w_ ,.%-\128-\255]+", at + 1)
  if not last or text:byte(last + 1) ~= 0x3E then
    return nil
  end
  if char_kind(char_at(text, at + 1)) ~= "letter" or not is_word_kind(char_kind(char_before(text, last + 1))) then
    return nil
  end
  local from = at + 1
  while true do
    local high = text:find("[\128-\255]", from)
    if not high or high > last then
      return last + 2
    end
    local char = char_at(text, high)
    if not is_word_kind(char_kind(char)) then
      return nil
    end
    from = high + #char
  end
end

--- hljod: _without_comment_colons. The text with the same length, where a colon in a comment
--- ("[refers to: the headmaster]") ends no speaker label. Only for finding the colons.
function M.without_comment_colons(text)
  if not (text:find("[", 1, true) and text:find(":", 1, true)) then
    return text
  end
  local out, done, from = {}, 1, 1
  while true do
    local at = text:find("[", from, true)
    if not at then
      break
    end
    local after = M.aside_at(text, at)
    if after then
      out[#out + 1] = text:sub(done, at - 1)
      out[#out + 1] = text:sub(at, after - 1):gsub(":", ";")
      done, from = after, after
    else
      from = at + 1
    end
  end
  out[#out + 1] = text:sub(done)
  return table.concat(out)
end

--- hljod: _starts_with_comment, for a line that begins with "[" and a digit: true for
--- "[2 people laugh] ...", false for a damaged timestamp ("[00:o1.00] ..."). A comment has a word
--- in it: two letters in a row that are not only o and l typed for a digit. What begins as a
--- timestamp does ("[12:30 ...") is taken for one.
local function starts_with_comment(line)
  local after = M.aside_at(line, 1)
  local colon = after and pyunicode.digits_at(line, 2)
  if not after or (colon and line:byte(colon) == 0x3A and char_kind(char_at(line, colon + 1)) == "digit") then
    return false
  end
  local letters, word = 0, false
  for char in line:sub(1, after - 1):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if char_kind(char) == "letter" then
      letters, word = letters + 1, word or not char:find("^[oOlI]$")
      if letters > 1 and word then
        return true
      end
    else
      letters, word = 0, false
    end
  end
  return false
end

--- Whether a line that split_timestamp does not take begins as a timestamp all the same, with "["
--- and a digit, and is no comment: a damaged timestamp.
function M.damaged_timestamp(line)
  return line:byte(1) == 0x5B and char_kind(char_at(line, 2)) == "digit" and not starts_with_comment(line)
end

--- "label: text" (the first colon followed by a space, not counting those in a comment): label,
--- text and the position of the text. The label may be empty and the text may be empty.
function M.split_label(text)
  local colon, at = M.flat_spaces(M.without_comment_colons(text)):match("^.-():%s+()")
  if colon then
    return text:sub(1, colon - 1), text:sub(at), at
  end
  return nil
end

--- "label:" with nothing after the colon but spaces: the label.
function M.empty_label(text)
  local colon = M.flat_spaces(M.without_comment_colons(text)):match("^.-():%s*$")
  if colon then
    return text:sub(1, colon - 1)
  end
  return nil
end

--- The text without the spaces at its ends (Python's str.strip()).
function M.strip(text)
  text = tostring(text)
  local flat = M.flat_spaces(text)
  local first = flat:match("^%s*()")
  if first > #flat then
    return ""
  end
  return text:sub(first, flat:match("()%s*$") - 1)
end

--- The words of a line from byte `from` (1-based, default 1), as { first, last } byte positions
--- (1-based, inclusive), split where Python's str.split() splits: on every space the syntax
--- counts, Unicode ones too, so a word never contains one and the cut at a word keeps the
--- line's own characters.
function M.word_spans(line, from)
  from = from or 1
  local spans = {}
  for first, after in M.flat_spaces(line):sub(from):gmatch("()%S+()") do
    spans[#spans + 1] = { first + from - 1, after + from - 2 }
  end
  return spans
end

--- The digits of a label of the form SPEAKER_00 (the labels the format always recognises), or
--- nil for any other label.
function M.speaker_digits(label)
  return label:match("^SPEAKER_(%d+)$")
end

--- What parse_line reads out of a line without `known`, or false for a line without a timestamp.
--- `bare` is the label of a "[ts] LABEL:" line that only `known` can make a label, `bare_col` its
--- text_col0 then.
local function read_line(line)
  line = M.normalize_line(line)
  local minutes, seconds, fraction, rest, at = M.split_timestamp(line)
  if not minutes then
    return false
  end
  local speaker, text, text_at = M.split_label(rest)
  local col = at - 1
  local bare = nil
  if speaker then
    col = col + text_at - 1
  else
    local label = M.empty_label(rest)
    if label and M.speaker_digits(label) then
      speaker, text = label, ""
      col = #line
    else
      speaker = ""
      text = rest
      bare = label
    end
  end
  -- Trailing whitespace is not syntax; strip it from the parsed reply.
  local kept = M.strip(text)
  local start = tonumber(minutes) * 60 + tonumber(seconds) + tonumber("0." .. fraction)
  -- Leading spaces are the separator's (the label's colon takes all of them).
  return { start = start, speaker = speaker, text = kept, text_col0 = col, bare = bare, bare_col = #line }
end

-- Every change of a buffer reads all its lines again, so what a line gave is kept, by its text.
-- Each new text is an entry (one per key typed), so all are dropped at the limit; the next reading
-- is then a full one. The limit is in bytes of line text, plus ENTRY_COST a line for its tables.
local MEMORY_LIMIT, ENTRY_COST = 16 * 1024 * 1024, 200
local memory, remembered = {}, 0

---@class hljod.Part
---@field lnum integer
---@field speaker string
---@field text string
---@field text_col0 integer 0-based byte column of the text

--- What parse_line reads out of a timestamped line.
---@class hljod.Line
---@field start number
---@field speaker string
---@field text string
---@field text_col0 integer

--- A line as parse_lines gives it, with what continues it.
---@class hljod.Segment : hljod.Line
---@field lnum integer
---@field parts hljod.Part[]

---@class hljod.TimeEntry
---@field start number
---@field lnum integer

--- Parse one line. Returns { start, speaker, text, text_col0 } or nil, a new table every time.
--- text_col0 is the 0-based byte column where the text part starts.
--- `known` is an optional set of speaker labels: "[ts] LABEL:" with nothing after the colon is
--- a label with no text when LABEL is a SPEAKER_00-style label or in `known` (hljod reads it so
--- since krissen/hljod#26: the words of that segment go to the speaker of the next line), and
--- otherwise text that happens to end in a colon.
---@return hljod.Line?
function M.parse_line(line, known)
  if type(line) ~= "string" then
    return nil
  end
  local read = memory[line]
  if read == nil then
    if remembered >= MEMORY_LIMIT then
      memory, remembered = {}, 0
    end
    read = read_line(line)
    memory[line], remembered = read, remembered + #line + ENTRY_COST
  end
  if not read then
    return nil
  end
  if read.bare and known and known[read.bare] then
    return { start = read.start, speaker = read.bare, text = "", text_col0 = read.bare_col }
  end
  return { start = read.start, speaker = read.speaker, text = read.text, text_col0 = read.text_col0 }
end

--- The labels that make a line a speaker change: those on timestamped lines of the buffer, plus
--- `labels` (a set: the clip's own, see proof_rules.known_labels), and SPEAKER_00-style ones.
local function known_speakers(lines, labels)
  local known = {}
  for label in pairs(labels or {}) do
    known[label] = true
  end
  for _, line in ipairs(lines) do
    local segment = M.parse_line(line)
    if segment and segment.speaker ~= "" then
      known[segment.speaker] = true
    end
  end
  return known
end

local function speaker_label_of(line, known)
  local label, text = M.split_label(line)
  if label and text ~= "" and (known[label] or M.speaker_digits(label)) then
    return label, text
  end
  return nil
end

local function empty_speaker_label(line, known)
  local label = M.empty_label(line)
  if label and (known[label] or M.speaker_digits(label)) then
    return label
  end
  return nil
end

--- Every speaker the buffer has: the speaker the reader gives any line (parse_lines, all parts, so
--- labels on untimed lines count as well as those on timestamped ones), the label of a line that
--- is only an empty label (`SPEAKER_01: `, which the reader skips but which names a speaker), and
--- `labels` (the clip's own). Line `except` (a number, optional) is left out, as if it were blank:
--- a line cannot vouch for its own label. Returns a set.
function M.speakers_in(lines, labels, except)
  local copy = vim.list_slice(lines)
  if except then
    copy[except] = ""
  end
  local known = known_speakers(copy, labels)
  local out = {}
  for label in pairs(labels or {}) do
    out[label] = true
  end
  for _, segment in ipairs(M.parse_lines(copy, labels)) do
    for _, part in ipairs(segment.parts) do
      if part.speaker ~= "" then
        out[part.speaker] = true
      end
    end
  end
  for _, line in ipairs(copy) do
    if not M.parse_line(line) then
      local label = empty_speaker_label(line, known)
      if label then
        out[label] = true
      end
    end
  end
  return out
end

--- Whether the reader takes line `lnum` for a line of its own and not for text of the line above:
--- a timestamped line, or one that starts with a speaker label it knows (`labels`, see
--- parse_lines), with or without text after it.
function M.starts_a_speaker_line(lines, lnum, labels)
  local line = lines[lnum]
  if not line or M.parse_line(line) then
    return line ~= nil
  end
  local known = known_speakers(lines, labels)
  return speaker_label_of(line, known) ~= nil or empty_speaker_label(line, known) ~= nil
end

--- Parse buffer lines into segments with 1-based line numbers.
--- A segment is a timestamped line plus any following continuation
--- lines: a line starting with a speaker label switches
--- the speaker inside the segment, a plain line continues it with
--- the same speaker. Continuations carry parts[] entries
--- { lnum, speaker, text, text_col0 }; the segment's own speaker/text
--- fields describe its first line. Blank lines and orphan lines
--- before the first timestamped line are skipped here (orphans are
--- reported by unparsed_lines for the D4 warning).
--- `labels` is an optional set of the clip's own speaker labels (proof_rules.known_labels):
--- a line that starts with one is a speaker change like one that starts with a label found
--- on a timestamped line. Without it only those and SPEAKER_00-style labels count.
---@return hljod.Segment[]
function M.parse_lines(lines, labels)
  local known = known_speakers(lines, labels)
  local segments = {}
  local current = nil
  for i, line in ipairs(lines) do
    local segment = M.parse_line(line, known) --[[@as hljod.Segment?]]
    if segment then
      segment.lnum = i
      segment.parts = {
        { lnum = i, speaker = segment.speaker, text = segment.text, text_col0 = segment.text_col0 },
      }
      segments[#segments + 1] = segment
      current = segment
    elseif current and M.flat_spaces(line):match("%S") then
      local speaker, text = speaker_label_of(line, known)
      if speaker then
        current.parts[#current.parts + 1] = {
          lnum = i,
          speaker = speaker,
          text = text,
          text_col0 = #line - #text,
        }
      elseif not empty_speaker_label(line, known) then
        -- Empty speaker labels contribute no part (warned via unparsed_lines, H4).
        current.parts[#current.parts + 1] = {
          lnum = i,
          speaker = current.parts[#current.parts].speaker,
          text = line,
          text_col0 = 0,
        }
      end
    end
  end
  return segments
end

--- The words of the reply that part number `part` of a segment belongs to, as the reader joins them
--- before it looks for marks (the lines of one speaker that follow each other): { words, places, last },
--- where a place is { lnum, first, last }, the line of a word and its bytes there (1-based), and
--- `last` is the number of the reply's last part.
function M.reply_words(lines, parts, part)
  local first, last = part, part
  while first > 1 and parts[first - 1].speaker == parts[part].speaker do
    first = first - 1
  end
  while last < #parts and parts[last + 1].speaker == parts[part].speaker do
    last = last + 1
  end
  local words, places = {}, {}
  for number = first, last do
    local lnum = parts[number].lnum
    for _, span in ipairs(M.word_spans(lines[lnum], parts[number].text_col0 + 1)) do
      words[#words + 1] = lines[lnum]:sub(span[1], span[2])
      places[#places + 1] = { lnum = lnum, first = span[1], last = span[2] }
    end
  end
  return { words = words, places = places, last = last }
end

--- Line numbers worth warning about at save time, with a category
--- for each: "orphan" (before the first timestamped segment),
--- "malformed" (timestamp-like but does not parse), "empty"
--- (empty speaker label). Each entry is { lnum = n, category = c }.
function M.unparsed_lines(lines, labels)
  local known = known_speakers(lines, labels)
  local bad = {}
  local seen_segment = false
  for i, line in ipairs(lines) do
    if M.parse_line(line) then
      seen_segment = true
    elseif
      M.flat_spaces(line):match("%S")
      and (not seen_segment or M.damaged_timestamp(line) or empty_speaker_label(line, known))
    then
      local category = "orphan"
      if M.damaged_timestamp(line) then
        category = "malformed"
      elseif empty_speaker_label(line, known) then
        category = "empty"
      end
      bad[#bad + 1] = { lnum = i, category = category }
    end
  end
  return bad
end

--- Wording for the unparsed_lines entries, for the save warning.
--- Each bad line gets a clause that says what actually happened to it:
--- orphans and empty labels are skipped, malformed timestamps are
--- kept as continuation text of the previous segment.
function M.unparsed_warning(bad)
  local lnums = {}
  local clauses = {}
  for _, entry in ipairs(bad) do
    lnums[#lnums + 1] = entry.lnum
    if entry.category == "malformed" then
      clauses[#clauses + 1] = "line "
        .. entry.lnum
        .. " looks like a timestamp but does not parse; kept as text of the previous segment, fix the timestamp"
    elseif entry.category == "empty" then
      clauses[#clauses + 1] = "line " .. entry.lnum .. " has an empty speaker label; skipped in revised srt"
    else
      clauses[#clauses + 1] = "line "
        .. entry.lnum
        .. " is an orphan before the first timestamped segment; skipped in revised srt"
    end
  end
  return tostring(#bad)
    .. " line(s) not parsed as segments (lines "
    .. table.concat(lnums, ", ")
    .. "): "
    .. table.concat(clauses, "; ")
end

--- Time table sorted by start time; entries keep their buffer line number.
---@param segments hljod.Segment[]
---@return hljod.TimeEntry[]
function M.build_time_table(segments)
  local entries = {}
  for _, segment in ipairs(segments) do
    entries[#entries + 1] = { start = segment.start, lnum = segment.lnum }
  end
  table.sort(entries, function(a, b)
    if a.start ~= b.start then
      return a.start < b.start
    end
    return a.lnum < b.lnum
  end)
  return entries
end

--- Binary search: last entry with start <= time, or nil before the first.
---@param time_table hljod.TimeEntry[]
---@return hljod.TimeEntry?
function M.line_for_time(time_table, time)
  local lo, hi, found = 1, #time_table, nil
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local entry = time_table[mid]
    if entry.start <= time then
      found = entry
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  return found
end

-- SRT generation lives here too (used from step 5 on); keep it pure.

local function format_srt_time(seconds)
  local total_ms = math.floor(seconds * 1000 + 0.5)
  local ms = total_ms % 1000
  local total_s = math.floor(total_ms / 1000)
  local s = total_s % 60
  local total_m = math.floor(total_s / 60)
  local m = total_m % 60
  local h = math.floor(total_m / 60)
  return string.format("%02d:%02d:%02d,%03d", h, m, s, ms)
end

--- Cue text for one segment: speaker runs joined in order, each
--- rendered as "[SPEAKER_xx]: text" (the hljod srt convention), a
--- speaker change inside the segment starting a new line in the cue.
function M.cue_text(segment)
  local parts = segment.parts or { { speaker = segment.speaker, text = segment.text } }
  local runs = {}
  for _, part in ipairs(parts) do
    local last = runs[#runs]
    if last and last.speaker == part.speaker then
      last.text = last.text .. " " .. part.text
    else
      runs[#runs + 1] = { speaker = part.speaker, text = part.text }
    end
  end
  local lines = {}
  for _, run in ipairs(runs) do
    if run.text ~= "" then
      if run.speaker ~= "" then
        lines[#lines + 1] = "[" .. run.speaker .. "]: " .. run.text
      else
        lines[#lines + 1] = run.text
      end
    end
  end
  return table.concat(lines, "\n")
end

--- Subtitle text that mpv draws as it is typed. mpv takes `<laughs>` and `{...}` for markup and
--- leaves them out, makes `<b>` bold and reads `\N` as a line break. An invisible character (U+2060,
--- word joiner) after the sign stops that; a brace needs the escape of ASS before it too.
function M.srt_as_typed(text)
  return (text:gsub("[<{\\]", { ["<"] = "<\226\129\160", ["{"] = "\\{\226\129\160", ["\\"] = "\\\226\129\160" }))
end

--- Build SRT text from proofreading lines.
--- Each segment ends where the next segment starts; the last segment ends
--- at last_end. Returns (text, ok). ok is false when the parseable segment
--- times are not monotonic, in which case text is nil.
function M.to_srt(lines, last_end, labels)
  local segments = M.parse_lines(lines, labels)
  for i = 2, #segments do
    if segments[i].start < segments[i - 1].start then
      return nil, false
    end
  end
  local blocks = {}
  for i, segment in ipairs(segments) do
    local end_time = last_end
    if segments[i + 1] then
      end_time = segments[i + 1].start
    end
    if end_time == nil then
      end_time = segment.start + 10
    end
    local text = M.cue_text(segment)
    blocks[#blocks + 1] = table.concat({
      tostring(i),
      format_srt_time(segment.start) .. " --> " .. format_srt_time(end_time),
      text,
      "",
    }, "\n")
  end
  return table.concat(blocks, "\n"), true
end

--- Format a start time given in centiseconds as "[mm:ss.cc]". Integer
--- arithmetic: 59.996 s is 6000 cs and lands at [01:00.00], not [00:60.00].
local function format_proof_stamp(start_cs)
  local minutes = math.floor(start_cs / 6000)
  local sec_cs = start_cs % 6000
  return string.format("[%02d:%02d.%02d]", minutes, math.floor(sec_cs / 100), sec_cs % 100)
end

--- One proofreading line from a start (centiseconds), a speaker and text.
--- Without a speaker the line is "[ts] text", except that text which parse_line
--- would read as "X: rest" gets an explicit empty label, "[ts] : text", so the
--- line parses back to speaker "" and the full text, but only when guard_colon
--- is set: JSON text is unambiguous, srt cue text is taken as written ("Anna: hi"
--- is a named speaker there, as in older proofreading files).
local function proof_line(start_cs, speaker, text, guard_colon, labels)
  local stamp = format_proof_stamp(start_cs)
  if speaker and speaker ~= "" then
    return stamp .. " " .. speaker .. ": " .. text
  end
  -- The reader's own split decides (a Unicode space after the colon counts), and so does
  -- a text that is only a speaker's label and a colon.
  local empty = M.empty_label(text)
  if guard_colon and (M.split_label(text) or (empty and (labels[empty] or empty:match("^SPEAKER_%d+$")))) then
    return stamp .. " : " .. text
  end
  return stamp .. " " .. text
end

--- Rebuild proof-format lines ("[mm:ss.cc] SPEAKER: text") from SRT cues,
--- for use as the mini.diff reference text. Returns a list of lines.
function M.srt_to_proof_lines(srt_text)
  local normalized = M.normalize_text(srt_text)
  local blocks = {}
  local current = {}
  for line in (normalized .. "\n"):gmatch("([^\n]*)\n") do
    line = M.normalize_line(line)
    if line == "" then
      if #current > 0 then
        blocks[#blocks + 1] = current
        current = {}
      end
    else
      current[#current + 1] = line
    end
  end
  if #current > 0 then
    blocks[#blocks + 1] = current
  end

  local lines = {}
  for _, block in ipairs(blocks) do
    local time_idx = nil
    for i, line in ipairs(block) do
      if line:find("-->", 1, true) then
        time_idx = i
        break
      end
    end
    if time_idx then
      local h, m, s, ms = block[time_idx]:match("^(%d+):(%d+):(%d+),(%d+)")
      if h then
        local total_ms = ((tonumber(h) * 60 + tonumber(m)) * 60 + tonumber(s)) * 1000 + tonumber(ms)
        local block_start_cs = math.floor((total_ms + 5) / 10)
        local block_text = {}
        for i = time_idx + 1, #block do
          block_text[#block_text + 1] = block[i]
        end
        if #block_text > 0 then
          local text = table.concat(block_text, " ")
          -- SRT cues from the hljod tools carry "[SPEAKER_01]:"; proofreading lines
          -- use "SPEAKER_01:". Normalize so overlay reference lines align.
          local speaker, rest = text:match("^%[(SPEAKER_%d+)%]:(.*)$")
          if speaker then
            text = speaker .. ":" .. rest
          end
          -- The proofreading files stamp the raw float times rounded to cs,
          -- so this aligns overlay reference lines with the buffer.
          lines[#lines + 1] = proof_line(block_start_cs, nil, text, false, {})
        end
      end
    end
  end
  return lines
end

local trim = M.strip

--- Speaker of a WhisperX segment: its own label, otherwise the speaker of
--- its words when they all agree, otherwise nil (the line then carries no
--- label, like an SRT cue without one).
local function segment_speaker(segment)
  if type(segment.speaker) == "string" and trim(segment.speaker) ~= "" then
    return trim(segment.speaker)
  end
  local found = nil
  for _, word in ipairs(type(segment.words) == "table" and segment.words or {}) do
    local speaker = type(word) == "table" and word.speaker or nil
    if type(speaker) == "string" and trim(speaker) ~= "" then
      if found and found ~= trim(speaker) then
        return nil
      end
      found = trim(speaker)
    end
  end
  return found
end

--- Proof-format lines ("[mm:ss.cc] SPEAKER: text") from decoded WhisperX
--- JSON ({ segments = { { start, text, speaker, words }, ... } }), one line
--- per segment with the start rounded once, straight to centiseconds,
--- and formatted as srt_to_proof_lines does. The JSON starts are the times the downstream
--- tools match on. Segments without a numeric start or without text are
--- skipped. Returns the list of lines (empty when there is nothing usable).
function M.json_to_proof_lines(data)
  local lines = {}
  local segments = type(data) == "table" and data.segments or nil
  if type(segments) ~= "table" then
    return lines
  end
  local labels = {}
  for _, segment in ipairs(segments) do
    if type(segment) == "table" then
      local speaker = segment_speaker(segment)
      if speaker then
        labels[speaker] = true
      end
    end
  end
  for _, segment in ipairs(segments) do
    if
      type(segment) == "table"
      and type(segment.start) == "number"
      and segment.start >= 0
      and segment.start < math.huge
      and type(segment.text) == "string"
    then
      -- Newlines inside a segment would turn into continuation lines.
      local text = trim(segment.text:gsub("%s+", " "))
      if text ~= "" then
        -- Round the start once, straight to centiseconds: rounding to ms
        -- first can move a sub-millisecond start (1.2346) up a centisecond.
        local start_cs = math.floor(segment.start * 100 + 0.5)
        lines[#lines + 1] = proof_line(start_cs, segment_speaker(segment), text, true, labels)
      end
    end
  end
  return lines
end

-- ---------------------------------------------------------------------------
-- Where the text of a line is, and where its sentences begin: the one definition the word and
-- sentence keys (motions.lua) read, so that nothing else knows the format of a line.
-- ---------------------------------------------------------------------------

--- A reader of the text parts of `lines` (a list; `labels` as for parse_lines). `span(lnum)` is
--- `first, stop`: the 0-based byte column where the text of line `lnum` begins, and the column
--- after its last character that is not a space (stop >= first; equal for a line with no text).
--- The text of a timestamped line starts after the timestamp and the label (an empty label, or a
--- label with nothing after it, has no text); a line that starts with a speaker label the reader
--- knows, after the first timestamped line, starts after that label; any other line is all text.
--- Nil for a line that is not in `lines`. The reader's `stamped` says whether any line is timestamped. The speakers are collected once, when the reader is made;
--- each line is read when it is asked for.
function M.text_reader(lines, labels)
  local known = known_speakers(lines, labels)
  local first_stamp = nil
  for index, line in ipairs(lines) do
    if M.parse_line(line) then
      first_stamp = index
      break
    end
  end
  local cache = {}
  --- `stamped` is whether the lines have a timestamped line at all; without one nothing is a prefix.
  local reader = { stamped = first_stamp ~= nil }
  function reader.span(lnum)
    local cached = cache[lnum]
    if cached then
      return cached[1], cached[2]
    end
    local line = lines[lnum]
    if not line then
      return nil
    end
    local bom = line:sub(1, 3) == "\239\187\191" and 3 or 0
    local first = 0
    local segment = M.parse_line(line, known)
    -- a timestamp whose space has been trimmed off the end of the line has no text either
    local bare = not segment and M.parse_line(line .. " ", known)
    if segment then
      first = segment.text_col0 + bom
    elseif bare and bare.text == "" then
      first = #line
    elseif first_stamp and lnum > first_stamp then
      local _, text = speaker_label_of(line, known)
      if text then
        first = #line - #text
      elseif empty_speaker_label(line, known) then
        first = #line
      end
    end
    local stop = #M.flat_spaces(line):match("^(.-)%s*$")
    if stop < first then
      stop = first
    end
    cache[lnum] = { first, stop }
    return first, stop
  end
  return reader
end

-- What may follow the full stop that ends a sentence and still belongs to it: closing quotes and
-- brackets (hljod: SENTENCE_CLOSERS), and the marks that close a stretch (`*so.*`, `so.↑`).
local SENTENCE_CLOSERS = {
  '"',
  "'",
  "\226\128\157",
  "\226\128\153",
  "\194\187",
  ")",
  "]",
  ">",
  "*",
  "\226\134\145",
  "\226\134\147",
}

--- Whether a word ends a sentence: after the closing marks it ends in `.`, `?` or `!`, but not
--- in two dots or more (a pause, hljod#13), and it is not inside a bracketed mark (`[laughs.]`,
--- `<laughs.>`, which `depth` says: the number of marks still open before the word, and a word
--- that opens one it does not close). A word that ends in `=` (the speaker goes straight on) or
--- in a timed pause `(2 s)` is not a full stop, so it does not end one.
local function ends_a_sentence(word, depth)
  local changed = true
  while changed do
    changed = false
    for _, closer in ipairs(SENTENCE_CLOSERS) do
      if #word > #closer and word:sub(-#closer) == closer then
        word = word:sub(1, -#closer - 1)
        changed = true
      end
    end
  end
  if depth > 0 or not word:match("[.?!]$") or word:match("%.%.$") then
    return false
  end
  local _, opened = word:gsub("[%[<]", "")
  local _, closed = word:gsub("[%]>]", "")
  return opened <= closed
end

--- The sentences of the text of one line: `line`, from byte `first` to byte `stop` (the columns
--- text_reader gives). A list of { start, stop, next }, 0-based byte columns: where the sentence
--- begins (its first character, a mark before its first word included: `*so*`, `↑so`,
--- `[hesitantly:] so`), the column after its last non-space character, and where the next one
--- begins (or `stop` for the last). Words are cut as Python's str.split() cuts them (word_spans).
--- A sentence ends at a word that ends in a full stop, a question mark or an exclamation mark,
--- and a closing mark after it belongs to the sentence; see ends_a_sentence for what does not end
--- one. Abbreviations are not known: `t.ex.` before a space ends one, as in Vim.
function M.sentences(line, first, stop)
  local out = {}
  local current = nil
  local depth = 0
  for _, span in ipairs(M.word_spans(line:sub(1, stop), first + 1)) do
    local word = line:sub(span[1], span[2])
    if not current then
      current = { start = span[1] - 1 }
      out[#out + 1] = current
    end
    current.stop = span[2]
    if ends_a_sentence(word, depth) then
      current = nil
    end
    for char in word:gmatch("[%[<%]>]") do
      depth = (char == "[" or char == "<") and depth + 1 or math.max(0, depth - 1)
    end
  end
  for index, sentence in ipairs(out) do
    sentence.next = out[index + 1] and out[index + 1].start or stop
  end
  return out
end

return M

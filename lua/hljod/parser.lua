-- Pure parsing of proofreading lines: [mm:ss.cc] SPEAKER: text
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

--- Parse one line. Returns { start, speaker, text, text_col0 } or nil.
--- text_col0 is the 0-based byte column where the text part starts.
function M.parse_line(line)
  if type(line) ~= "string" then
    return nil
  end
  line = M.normalize_line(line)
  local minutes, seconds, fraction, rest = line:match("^%[(%d+):(%d+)%.(%d+)%]%s+(.*)$")
  if not minutes then
    return nil
  end
  local speaker, text = rest:match("^(.-):%s+(.*)$")
  if not speaker then
    speaker = ""
    text = rest
  end
  -- Trailing whitespace is not syntax; strip it from the parsed reply.
  text = text:gsub("[ \t]+$", "")
  local start = tonumber(minutes) * 60 + tonumber(seconds) + tonumber("0." .. fraction)
  return {
    start = start,
    speaker = speaker,
    text = text,
    text_col0 = #line - #text,
  }
end

local function known_speakers(lines)
  local known = {}
  for _, line in ipairs(lines) do
    local segment = M.parse_line(line)
    if segment and segment.speaker ~= "" then
      known[segment.speaker] = true
    end
  end
  return known
end

local function speaker_label_of(line, known)
  local label, text = line:match("^(.-):%s+(.+)$")
  if label and (known[label] or label:match("^SPEAKER_%d+$")) then
    return label, text
  end
  return nil
end

local function empty_speaker_label(line, known)
  local label = line:match("^(.-):%s*$")
  if label and (known[label] or label:match("^SPEAKER_%d+$")) then
    return label
  end
  return nil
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
function M.parse_lines(lines)
  local known = known_speakers(lines)
  local segments = {}
  local current = nil
  for i, line in ipairs(lines) do
    local segment = M.parse_line(line)
    if segment then
      segment.lnum = i
      segment.parts = {
        { lnum = i, speaker = segment.speaker, text = segment.text, text_col0 = segment.text_col0 },
      }
      segments[#segments + 1] = segment
      current = segment
    elseif current and line:match("%S") then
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

--- Line numbers worth warning about at save time, with a category
--- for each: "orphan" (before the first timestamped segment),
--- "malformed" (timestamp-like but does not parse), "empty"
--- (empty speaker label). Each entry is { lnum = n, category = c }.
function M.unparsed_lines(lines)
  local known = known_speakers(lines)
  local bad = {}
  local seen_segment = false
  for i, line in ipairs(lines) do
    if M.parse_line(line) then
      seen_segment = true
    elseif line:match("%S") and (not seen_segment or line:match("^%[%d") or empty_speaker_label(line, known)) then
      local category = "orphan"
      if line:match("^%[%d") then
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

--- Build SRT text from proofreading lines.
--- Each segment ends where the next segment starts; the last segment ends
--- at last_end. Returns (text, ok). ok is false when the parseable segment
--- times are not monotonic, in which case text is nil.
function M.to_srt(lines, last_end)
  local segments = M.parse_lines(lines)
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
local function proof_line(start_cs, speaker, text, guard_colon)
  local stamp = format_proof_stamp(start_cs)
  if speaker and speaker ~= "" then
    return stamp .. " " .. speaker .. ": " .. text
  end
  if guard_colon and text:match("^(.-):%s") then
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
          lines[#lines + 1] = proof_line(block_start_cs, nil, text, false)
        end
      end
    end
  end
  return lines
end

local function trim(text)
  return (tostring(text):gsub("^%s+", ""):gsub("%s+$", ""))
end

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
        lines[#lines + 1] = proof_line(start_cs, segment_speaker(segment), text, true)
      end
    end
  end
  return lines
end

-- ---------------------------------------------------------------------------
-- Save warnings: edits that transcript2pandoc.py --proof refuses.
--
-- This section mirrors hljod's proofreading-file conversion (transcript2pandoc.py
-- on hljod's development branch: parse_proof_lines, _match_proof_segments,
-- _match_with_offset, _deleted_members, _split_rule, _diff_pieces, _segment_key,
-- corrections_from_proof). One comment per rule names the function it follows;
-- when hljod changes a rule, change it here and in docs/design.md. A rule is
-- implemented only where it can be decided exactly from the buffer, the machine
-- JSON and the corrections file; the rest is listed in docs/design.md as not
-- checked. The functions are pure: callers decode the JSON and read the files.
-- ---------------------------------------------------------------------------

-- hljod: _PROOF_TIME_TOLERANCE (a timestamp is the start rounded to 0.01 s,
-- possibly rounded twice on its way through an srt).
local PROOF_TIME_TOLERANCE = 0.0101

-- Python's str.split() and str.strip() treat these as whitespace besides ASCII.
local function py_spaces(text)
  return (
    text
      :gsub("\194[\133\160]", " ")
      :gsub("\225\154\128", " ")
      :gsub("\226\128[\128-\138\168\169\175]", " ")
      :gsub("\226\129\159", " ")
      :gsub("\227\128\128", " ")
      :gsub("[\28-\31]", " ")
  )
end

local function py_split(text)
  local words = {}
  for word in py_spaces(text):gmatch("%S+") do
    words[#words + 1] = word
  end
  return words
end

local function py_strip(text)
  return (py_spaces(text):gsub("^%s+", ""):gsub("%s+$", ""))
end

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

-- hljod: _SENTENCE_END, [.?!]+ and then closing quotes or brackets, at the end.
local SENTENCE_CLOSERS = { '"', "'", "\226\128\157", "\226\128\153", "\194\187", ")", "]" }

local function ends_sentence(token)
  local changed = true
  while changed do
    changed = false
    for _, closer in ipairs(SENTENCE_CLOSERS) do
      if #token > #closer and token:sub(-#closer) == closer then
        token = token:sub(1, -#closer - 1)
        changed = true
      end
    end
  end
  return token:match("[.?!]$") ~= nil
end

--- hljod: _sentence_starts. Indices (0-based) of the words that start a sentence.
local function sentence_starts(words)
  local starts = { 0 }
  for i = 1, #words - 1 do
    if ends_sentence(words[i]) then
      starts[#starts + 1] = i
    end
  end
  return starts
end

--- hljod: _group_sentences. Sentences as lists of tokens.
local function group_sentences(tokens)
  local sentences, current = {}, {}
  for _, token in ipairs(tokens) do
    current[#current + 1] = token
    if ends_sentence(token) then
      sentences[#sentences + 1] = current
      current = {}
    end
  end
  if #current > 0 then
    sentences[#sentences + 1] = current
  end
  return sentences
end

-- hljod: seconds_to_timestamp / join_time_range. The time column of a segment.
local function seconds_to_timestamp(seconds)
  if type(seconds) ~= "number" or seconds ~= seconds or math.abs(seconds) == math.huge then
    return nil
  end
  if seconds < 0 then
    seconds = 0
  end
  local total = py_round(seconds)
  local hours = math.floor(total / 3600)
  local minutes = math.floor((total % 3600) / 60)
  if hours > 0 then
    return string.format("%02d:%02d:%02d", hours, minutes, total % 60)
  end
  return string.format("%02d:%02d", minutes, total % 60)
end

local function number_or_nil(value)
  if type(value) == "number" and value == value and math.abs(value) ~= math.huge then
    return value
  end
  return nil
end

--- The machine transcript as hljod's load_segments_from_json reads it, from
--- decoded JSON (a list of segments or { segments = list }). Each entry is
--- { time, speaker, text, start, words } where words are the word tokens and time is the start of the time
--- column ("MM:SS"), speaker is "UNKNOWN" when the segment has none, and start
--- is nil when the segment has no numeric start.
function M.machine_segments(data)
  local list = data
  if type(data) == "table" and data[1] == nil and type(data.segments) == "table" then
    list = data.segments
  end
  local segments = {}
  if type(list) ~= "table" then
    return segments
  end
  for _, seg in ipairs(list) do
    if type(seg) == "table" then
      local start, finish = number_or_nil(seg.start), number_or_nil(seg["end"])
      local speaker = seg.speaker
      if type(speaker) ~= "string" or speaker == "" then
        speaker = (speaker ~= nil and speaker ~= vim.NIL and speaker ~= false) and tostring(speaker) or "UNKNOWN"
      end
      -- hljod: normalize_words. Only the word tokens matter here.
      local words = {}
      for _, entry in ipairs(type(seg.words) == "table" and seg.words or {}) do
        local word = type(entry) == "table" and type(entry.word) == "string" and py_strip(entry.word) or ""
        if word ~= "" then
          words[#words + 1] = word
        end
      end
      segments[#segments + 1] = {
        words = words,
        time = seconds_to_timestamp(start) or seconds_to_timestamp(finish) or "",
        speaker = speaker,
        text = py_strip(seg.text == nil and "" or (seg.text == vim.NIL and "None" or tostring(seg.text))),
        start = start,
      }
    end
  end
  return segments
end

--- hljod: timestamp_to_seconds for the key forms (MM:SS, HH:MM:SS, MM:SS.s).
local function key_seconds(key)
  local parts = {}
  for part in (py_strip(key):gsub(",", ".") .. ":"):gmatch("([^:]*):") do
    parts[#parts + 1] = part
  end
  if #parts < 1 or #parts > 3 then
    return nil
  end
  local numbers = {}
  for _, part in ipairs(parts) do
    if not part:match("^%d*%.?%d*$") or not part:match("%d") then
      return nil
    end
    numbers[#numbers + 1] = tonumber(part)
  end
  local hours, minutes, seconds = 0, 0, numbers[#numbers]
  if #numbers == 3 then
    hours, minutes = numbers[1], numbers[2]
  elseif #numbers == 2 then
    minutes = numbers[1]
  end
  return hours * 3600 + minutes * 60 + seconds
end

local function round1(value)
  return tonumber(string.format("%.1f", value))
end

--- hljod: _segment_start_matches. True if `key` names the segment's start.
local function start_matches(seg, key)
  if key:find(".", 1, true) then
    local wanted = key_seconds(key)
    return seg.start ~= nil and wanted ~= nil and round1(seg.start) == round1(wanted)
  end
  return seg.time == key
end

-- hljod: parse_proof_lines. Segments as { lnum, start, parts = { { lnum, speaker,
-- text } } } and the problems that stop it. `known` maps the speaker labels the
-- conversion accepts; SPEAKER_00-style labels always count. With `strict` unset
-- the label set is only a lower bound (no machine JSON), so an unknown label
-- on a timestamped line is taken as a speaker rather than reported.
local function parse_proof(lines, known, strict)
  local function is_label(label)
    return known[label] == true or label:match("^SPEAKER_%d+$") ~= nil
  end

  -- hljod: parse_proof_lines.inline_syntax (two lines joined with J).
  local function inline_problem(lnum, text)
    if text:find("%[%d+:%d+%.%d+%]") then
      return { lnum = lnum, rule = "inline_timestamp", category = "inline" }
    end
    local normalized = py_spaces(text)
    for pos, token in normalized:gmatch("()(%S+)") do
      local label = token:match("^([^:]+):$")
      if pos > 1 and label and is_label(label) then
        return { lnum = lnum, rule = "inline_label", category = "inline", label = label }
      end
    end
    return nil
  end

  local segments, problems = {}, {}
  for lnum, raw in ipairs(lines) do
    local line = M.normalize_line(raw)
    if #py_split(line) > 0 then
      local minutes, seconds, fraction, rest = line:match("^%[(%d+):(%d+)%.(%d+)%]%s+(.*)$")
      if minutes then
        local start = tonumber(minutes) * 60 + tonumber(seconds) + tonumber("0." .. fraction)
        local label, text = rest:match("^(.-):%s+(.*)$")
        local empty = rest:match("^(.-):%s*$")
        local speaker
        local problem
        if label and label == "" then
          speaker = ""
        elseif label and (is_label(label) or not strict) then
          speaker = label
        elseif empty and is_label(empty) then
          speaker, text = empty, ""
        elseif label then
          problem = { lnum = lnum, rule = "unknown_label", category = "label", label = label }
        else
          speaker, text = "", rest
        end
        if not problem then
          problem = inline_problem(lnum, text)
        end
        if problem then
          problems[#problems + 1] = problem
        else
          segments[#segments + 1] = {
            lnum = lnum,
            start = start,
            parts = { { lnum = lnum, speaker = speaker, text = (text:gsub("[ \t]+$", "")) } },
          }
        end
      else
        local empty = line:match("^(.-):%s*$")
        local labelled, rest_text = line:match("^(.-):%s+(.*)$")
        if line:match("^%[%d") then
          problems[#problems + 1] = { lnum = lnum, rule = "malformed_timestamp", category = "malformed" }
        elseif #segments == 0 then
          problems[#problems + 1] = { lnum = lnum, rule = "orphan_line", category = "orphan" }
        elseif empty and is_label(empty) then
          problems[#problems + 1] = { lnum = lnum, rule = "empty_label", category = "empty" }
        else
          local parts = segments[#segments].parts
          local speaker, text
          if labelled and is_label(labelled) then
            speaker, text = labelled, rest_text
          else
            speaker, text = parts[#parts].speaker, line
          end
          local problem = inline_problem(lnum, text)
          if problem then
            problems[#problems + 1] = problem
          else
            parts[#parts + 1] = { lnum = lnum, speaker = speaker, text = py_strip(text) }
          end
        end
      end
    end
  end
  return segments, problems
end

--- hljod: _proof_runs. Consecutive parts with the same speaker joined; a part
--- without a label has the segment's speaker. Each run is { lnum, speaker, text }.
local function proof_runs(segment, speaker)
  local runs = {}
  for _, part in ipairs(segment.parts) do
    local who = part.speaker ~= "" and part.speaker or speaker
    local last = runs[#runs]
    if last and last.speaker == who then
      last.texts[#last.texts + 1] = part.text
    else
      runs[#runs + 1] = { lnum = part.lnum, speaker = who, texts = { part.text } }
    end
  end
  for _, run in ipairs(runs) do
    run.text = table.concat(py_split(table.concat(run.texts, " ")), " ")
    run.texts = nil
  end
  return runs
end

--- hljod: _match_proof_segments. Pairs each proofreading segment with a machine
--- segment in order. Returns triples { proof, seg, merged = { ... } } or nil and
--- the problems; a machine segment the file leaves out is merged into the line above.
local function match_segments(proofs, pending, offset)
  local triples, problems = {}, {}
  local position = 1
  for _, proof in ipairs(proofs) do
    local found
    for index = position, #pending do
      if math.abs(pending[index].start - offset - proof.start) <= PROOF_TIME_TOLERANCE then
        found = index
        break
      end
    end
    if not found then
      problems[#problems + 1] = { lnum = proof.lnum, rule = "unmatched_timestamp" }
    else
      local skipped = {}
      for index = position, found - 1 do
        skipped[#skipped + 1] = pending[index]
      end
      if #triples > 0 then
        for _, seg in ipairs(skipped) do
          local merged = triples[#triples].merged
          merged[#merged + 1] = seg
        end
      else
        for _, seg in ipairs(skipped) do
          problems[#problems + 1] = { lnum = proof.lnum, rule = "leading_segment_missing", at = seg.time }
        end
      end
      triples[#triples + 1] = { proof = proof, seg = pending[found], merged = {} }
      position = found + 1
    end
  end
  if #triples > 0 then
    for index = position, #pending do
      local merged = triples[#triples].merged
      merged[#merged + 1] = pending[index]
    end
  elseif #problems == 0 and #pending > 0 then
    problems[1] = { rule = "empty_file", count = #pending }
  end
  if #problems > 0 then
    return nil, problems
  end
  return triples
end

--- hljod: _match_with_offset. The file matched at its own times, then at the one
--- constant offset that puts its first line on the first segment (a file made
--- from a clip's srt counts time from the clip's start).
local function match_with_offset(proofs, pending)
  local triples, plain = match_segments(proofs, pending, 0)
  if triples then
    return triples
  end
  local first = pending[1]
  if not first or #proofs == 0 then
    return nil, plain
  end
  -- hljod stops here when the first line names a segment at its own time (so a
  -- file whose first line was deleted is not read as shifted), which also refuses
  -- a clip file whose first time happens to coincide with a segment (hljod#134,
  -- open). That refusal is not mirrored: the shifted match is tried in that case
  -- too, and used when it holds, which a file with a deleted first line does not do in practice.
  local at_own_time = false
  for _, seg in ipairs(pending) do
    if math.abs(seg.start - proofs[1].start) <= PROOF_TIME_TOLERANCE then
      at_own_time = true
    end
  end
  local shifted, shifted_problems = match_segments(proofs, pending, first.start - proofs[1].start)
  if shifted then
    return shifted
  end
  if not at_own_time and #shifted_problems < #plain then
    return nil, shifted_problems
  end
  return nil, plain
end

--- difflib.SequenceMatcher(autojunk=False).get_matching_blocks() for two word
--- lists: { { a_index, b_index, size } } with 0-based indices.
local function matching_blocks(a, b)
  local b2j = {}
  for j, word in ipairs(b) do
    local list = b2j[word]
    if not list then
      list = {}
      b2j[word] = list
    end
    list[#list + 1] = j - 1
  end
  local function longest(alo, ahi, blo, bhi)
    local besti, bestj, bestsize = alo, blo, 0
    local j2len = {}
    for i = alo, ahi - 1 do
      local newj2len = {}
      for _, j in ipairs(b2j[a[i + 1]] or {}) do
        if j >= blo then
          if j >= bhi then
            break
          end
          local k = (j2len[j - 1] or 0) + 1
          newj2len[j] = k
          if k > bestsize then
            besti, bestj, bestsize = i - k + 1, j - k + 1, k
          end
        end
      end
      j2len = newj2len
    end
    return besti, bestj, bestsize
  end
  local blocks, queue = {}, { { 0, #a, 0, #b } }
  while #queue > 0 do
    local alo, ahi, blo, bhi = unpack(table.remove(queue))
    local i, j, k = longest(alo, ahi, blo, bhi)
    if k > 0 then
      blocks[#blocks + 1] = { i, j, k }
      if alo < i and blo < j then
        queue[#queue + 1] = { alo, i, blo, j }
      end
      if i + k < ahi and j + k < bhi then
        queue[#queue + 1] = { i + k, ahi, j + k, bhi }
      end
    end
  end
  return blocks
end

--- hljod: _deleted_members. Merged segments of a row that keep none of their own
--- words in the word diff against the row's text; returns the time columns.
local function deleted_members(row)
  local old_words = py_split(row.base)
  local blocks = matching_blocks(old_words, py_split(row.new_text))
  local missing = {}
  local start = 0
  for index, member in ipairs(row.group) do
    local finish = start + #py_split(member.text)
    if index > 1 and finish > start then
      local kept = false
      for _, block in ipairs(blocks) do
        if block[1] < finish and block[1] + block[3] > start then
          kept = true
          break
        end
      end
      if not kept then
        missing[#missing + 1] = member.time
      end
    end
    start = finish
  end
  return missing
end

--- hljod: _split_rule. The problem lines of a speaker change that does not start
--- a sentence, and the split entries { text, speaker } of the runs that differ
--- from the segment's speaker.
local function split_rule(runs, speaker)
  if #runs == 1 then
    return {}, {}
  end
  local bad = {}
  for index = 2, #runs do
    if not ends_sentence(runs[index - 1].text) then
      bad[#bad + 1] = runs[index].lnum
    end
  end
  if #bad > 0 then
    return nil, bad
  end
  local split = {}
  for _, run in ipairs(runs) do
    if run.speaker ~= speaker then
      for _, sentence in ipairs(group_sentences(py_split(run.text))) do
        split[#split + 1] = { text = table.concat(sentence, " "), speaker = run.speaker }
      end
    end
  end
  return split, {}
end

--- hljod: _split_boundaries. Word indices where a split sentence starts or ends.
local function split_boundaries(new_words, split)
  local starts = sentence_starts(new_words)
  starts[#starts + 1] = #new_words
  local bounds = {}
  for index = 1, #starts - 1 do
    local text = table.concat(new_words, " ", starts[index] + 1, starts[index + 1])
    if not bounds[text] then
      bounds[text] = { starts[index], starts[index + 1] }
    end
  end
  local cuts = {}
  for _, entry in ipairs(split) do
    local bound = bounds[table.concat(py_split(entry.text), " ")] or { 0, #new_words }
    cuts[bound[1]] = true
    cuts[bound[2]] = true
  end
  return cuts
end

--- hljod: _diff_pieces' sentence check. When a speaker change or a split cuts the
--- segment, the edited text must have as many sentences as the machine text.
--- Returns { old = n, new = m } on a mismatch.
local function sentence_mismatch(base, new_text, runs, split)
  local old_words, new_words = py_split(base), py_split(new_text)
  local boundaries = {}
  local total = 0
  for index = 1, #runs - 1 do
    total = total + #py_split(runs[index].text)
    boundaries[total] = true
  end
  for cut in pairs(split_boundaries(new_words, split)) do
    if cut > 0 and cut < #new_words then
      boundaries[cut] = true
    end
  end
  boundaries[0] = nil
  if next(boundaries) == nil then
    return nil
  end
  local old_count, new_count = #sentence_starts(old_words), #sentence_starts(new_words)
  if old_count ~= new_count then
    return { old = old_count, new = new_count }
  end
  return nil
end

--- hljod: _segment_key. True when no corrections key names `seg` alone: the time
--- column (MM:SS) and the start to 0.1 s (MM:SS.s) both also match another segment.
local function key_is_ambiguous(seg, all)
  local hours = math.floor(round1(seg.start) / 3600)
  local rest = round1(seg.start) - hours * 3600
  local minutes = math.floor(rest / 60)
  local seconds = rest - minutes * 60
  local decimal = string.format("%02d:%04.1f", minutes, seconds)
  local candidates = { seg.time, hours > 0 and string.format("%02d:", hours) .. decimal or decimal }
  for _, key in ipairs(candidates) do
    local count, only = 0, nil
    for _, other in ipairs(all) do
      if start_matches(other, key) then
        count = count + 1
        only = other
      end
    end
    if count == 1 and only == seg then
      return false
    end
  end
  return true
end

--- hljod: _merge_into. The word timestamps of machine segments joined by merges:
--- they cover the joined text only if every part that has text has words.
local function joined_words(group)
  local head, words = group[1].text, group[1].words
  for index = 2, #group do
    local tail = group[index]
    local complete = (#words > 0 or head == "") and (#tail.words > 0 or tail.text == "")
    if complete then
      words = { unpack(words) }
      for _, word in ipairs(tail.words) do
        words[#words + 1] = word
      end
    else
      words = {}
    end
    head = (head ~= "" and tail.text ~= "") and (head .. " " .. tail.text) or (head ~= "" and head or tail.text)
  end
  return words
end

--- hljod: split_segment_by_sentences. The first problem of a row with a speaker
--- change: no word timestamps, a sentence count that differs from the words',
--- or a sentence that occurs more than once in the text.
local function split_word_problem(row)
  local words = joined_words(row.group)
  if #words == 0 then
    return { lnum = row.lnum, rule = "split_without_words" }
  end
  local sentences = group_sentences(py_split(row.new_text))
  local word_sentences = group_sentences(words)
  if #sentences ~= #word_sentences then
    return { lnum = row.lnum, rule = "split_word_sentences", text = #sentences, words = #word_sentences }
  end
  local counts = {}
  for _, sentence in ipairs(sentences) do
    local text = table.concat(sentence, " ")
    counts[text] = (counts[text] or 0) + 1
  end
  for _, entry in ipairs(row.split) do
    local text = table.concat(py_split(entry.text), " ")
    if (counts[text] or 0) > 1 then
      return { lnum = row.lnum, rule = "split_repeated_sentence", sentence = text, count = counts[text] }
    end
  end
  return nil
end

local function nonempty_table(value)
  return type(value) == "table" and next(value) ~= nil
end

--- Notes an existing corrections rule carries (hljod: the notes a rule whose key
--- names no segment would take with it).
local function rule_notes(rule)
  local notes = {}
  local function add(value)
    if type(value) == "string" and value ~= "" then
      notes[#notes + 1] = value
    end
  end
  if type(rule) ~= "table" then
    return notes
  end
  local replace = rule
  if rule[1] == nil then
    add(rule.note)
    replace = rule.replace
    for _, entry in ipairs(type(rule.split) == "table" and rule.split or {}) do
      add(type(entry) == "table" and entry.note or nil)
    end
  end
  for _, item in ipairs(type(replace) == "table" and replace or {}) do
    add(type(item) == "table" and item.note or nil)
  end
  return notes
end

-- Rules whose line is already reported by unparsed_lines (the categories map to
-- its orphan, malformed and empty entries); they are not reported twice.
local UNPARSED_CATEGORY = { orphan = true, malformed = true, empty = true }

--- Problems the conversion `transcript2pandoc.py --proof` would refuse, for
--- proofreading lines and, when known, the machine transcript and the corrections
--- file. ctx = { segments = machine_segments(...) or nil, corrections = decoded
--- corrections.json or nil, include_reported = true to keep what unparsed_lines reports }. Returns a list of { lnum, rule, ... } sorted by
--- line; without ctx.segments only the rules that need no machine data run.
--- A machine-data rule runs only when the lines parse, as in hljod.
function M.save_problems(lines, ctx)
  ctx = ctx or {}
  local machine = ctx.segments
  local corrections = type(ctx.corrections) == "table" and ctx.corrections or nil
  local found = {}
  local matched = false
  local splits = {} -- rows with a speaker change, for the word checks at the end

  -- Speaker labels the conversion accepts: the transcript's, the corrections
  -- file's, and (without machine data, as a lower bound) the file's own.
  local known = {}
  if machine then
    for _, seg in ipairs(machine) do
      known[seg.speaker] = true
    end
  else
    for _, seg in ipairs(M.parse_lines(lines)) do
      if seg.speaker ~= "" then
        known[seg.speaker] = true
      end
    end
  end
  if corrections and type(corrections.speakers) == "table" then
    for label in pairs(corrections.speakers) do
      known[label] = true
    end
  end

  -- hljod: corrections_from_proof, an existing file with global or insert rules.
  if corrections and (nonempty_table(corrections.global) or nonempty_table(corrections.insert)) then
    found[#found + 1] = { rule = "corrections_global_insert" }
  end

  local proofs, parse_problems = parse_proof(lines, known, machine ~= nil)
  if #parse_problems > 0 then
    local reported = {}
    for _, entry in ipairs(M.unparsed_lines(lines)) do
      reported[entry.lnum] = true
    end
    for _, problem in ipairs(parse_problems) do
      if ctx.include_reported or not (UNPARSED_CATEGORY[problem.category] and reported[problem.lnum]) then
        found[#found + 1] = problem
      end
    end
  else
    local pending = {}
    local triples
    if machine then
      for _, seg in ipairs(machine) do
        if seg.start ~= nil then
          pending[#pending + 1] = seg
        end
      end
      local match_problems
      triples, match_problems = match_with_offset(proofs, pending)
      for _, problem in ipairs(match_problems or {}) do
        found[#found + 1] = problem
      end
    else
      triples = {}
      for _, proof in ipairs(proofs) do
        triples[#triples + 1] = { proof = proof, merged = {} }
      end
    end
    if triples then
      matched = true
      local ruled = {} -- rows (and merged members) that get a corrections rule
      for _, triple in ipairs(triples) do
        local proof, seg = triple.proof, triple.seg
        local speaker = proof.parts[1].speaker ~= "" and proof.parts[1].speaker or (seg and seg.speaker)
        if speaker then
          local runs = proof_runs(proof, speaker)
          local split, bad = split_rule(runs, speaker)
          if not split then
            for _, lnum in ipairs(bad) do
              found[#found + 1] = { lnum = lnum, rule = "speaker_change_mid_sentence" }
            end
          elseif seg then
            local texts = {}
            for _, run in ipairs(runs) do
              if run.text ~= "" then
                texts[#texts + 1] = run.text
              end
            end
            local group = { seg }
            for _, member in ipairs(triple.merged) do
              group[#group + 1] = member
            end
            local bases = {}
            for _, member in ipairs(group) do
              if member.text ~= "" then
                bases[#bases + 1] = member.text
              end
            end
            local row = { base = table.concat(bases, " "), new_text = table.concat(texts, " "), group = group }
            local missing = deleted_members(row)
            if #missing > 0 then
              for _, time in ipairs(missing) do
                found[#found + 1] = { lnum = proof.lnum, rule = "merged_segment_without_words", at = time }
              end
            else
              local mismatch = sentence_mismatch(row.base, row.new_text, runs, split)
              local added = #py_split(row.base) == 0 and #py_split(row.new_text) > 0
              if mismatch then
                found[#found + 1] =
                  { lnum = proof.lnum, rule = "sentence_count", old = mismatch.old, new = mismatch.new }
              elseif added then
                -- hljod: _text_replacements, text added to a segment that has none.
                found[#found + 1] = { lnum = proof.lnum, rule = "text_added_to_empty" }
              else
                local changed = speaker ~= seg.speaker
                  or table.concat(py_split(row.base), " ") ~= table.concat(py_split(row.new_text), " ")
                  or #split > 0
                if changed then
                  ruled[#ruled + 1] = { seg = seg, lnum = proof.lnum }
                end
                for index = 2, #group do
                  ruled[#ruled + 1] = { seg = group[index], lnum = proof.lnum }
                end
                if #split > 0 then
                  splits[#splits + 1] = { lnum = proof.lnum, group = group, new_text = row.new_text, split = split }
                end
              end
            end
          end
        end
      end
      if machine then
        -- hljod: _segment_key. A segment note of the existing file keeps a rule on its segment.
        local existing = corrections and type(corrections.segments) == "table" and corrections.segments or {}
        for key, rule in pairs(existing) do
          if type(rule) == "table" and type(rule.note) == "string" and rule.note ~= "" then
            -- A key naming several segments is refused before any segment is keyed.
            local named = 0
            for _, seg in ipairs(machine) do
              if start_matches(seg, key) then
                named = named + 1
              end
            end
            for _, triple in ipairs(triples) do
              for _, member in ipairs({ triple.seg, unpack(triple.merged) }) do
                if named == 1 and start_matches(member, key) then
                  ruled[#ruled + 1] = { seg = member, lnum = triple.proof.lnum }
                end
              end
            end
          end
        end
        local keyed = {}
        for _, entry in ipairs(ruled) do
          if not keyed[entry.seg] then
            keyed[entry.seg] = true
            if key_is_ambiguous(entry.seg, machine) then
              found[#found + 1] = { lnum = entry.lnum, rule = "ambiguous_key", at = entry.seg.time }
            end
          end
        end
      end
    end
  end

  if machine and corrections and type(corrections.segments) == "table" then
    local keys = {}
    for key in pairs(corrections.segments) do
      keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
      local rule = corrections.segments[key]
      local count, speech = 0, 0
      for _, seg in ipairs(machine) do
        if start_matches(seg, key) then
          count = count + 1
          if seg.start ~= nil then
            speech = speech + 1
          end
        end
      end
      -- hljod: corrections_from_proof, a key of the existing file naming several segments.
      if count > 1 then
        found[#found + 1] = { rule = "corrections_ambiguous_key", key = key, count = count }
      elseif speech == 0 and matched then
        -- hljod: corrections_from_proof, a rule whose key names no segment takes its notes with it.
        local notes = rule_notes(rule)
        if #notes > 0 then
          found[#found + 1] = { rule = "corrections_orphan_note", key = key, note = notes[1] }
        end
      end
    end
  end

  -- hljod: apply_corrections / split_segment_by_sentences, the last step: the
  -- rules are applied to the machine transcript and a speaker change needs the
  -- word timestamps. It runs when nothing earlier was found, as in hljod.
  if #found == 0 then
    for _, row in ipairs(splits) do
      local problem = split_word_problem(row)
      if problem then
        found[#found + 1] = problem
      end
    end
  end

  table.sort(found, function(a, b)
    if (a.lnum or 0) ~= (b.lnum or 0) then
      return (a.lnum or 0) < (b.lnum or 0)
    end
    return a.rule < b.rule
  end)
  return found
end

--- One-line wording for a save_problems entry (without its line number).
function M.save_problem_text(problem)
  local rule = problem.rule
  local texts = {
    inline_timestamp = "a timestamp stands inside the line (two lines joined?); split the line or remove the timestamp",
    inline_label = "a speaker label ("
      .. tostring(problem.label)
      .. ":) stands inside the line (two lines joined?); a label is only read first on a line",
    unknown_label = "'"
      .. tostring(problem.label)
      .. "' is not a speaker of the transcript; write ': ' first on the line if the text has no speaker",
    malformed_timestamp = "the timestamp does not parse",
    orphan_line = "text before the first timestamp",
    empty_label = "a speaker label without text",
    unmatched_timestamp = "no segment of the transcript starts at this timestamp; restore the original timestamp",
    leading_segment_missing = "the segment at "
      .. tostring(problem.at)
      .. " is missing before this line and has no line above to join; restore its line",
    empty_file = "the file has no timestamped lines but the transcript has "
      .. tostring(problem.count)
      .. " segments; restore the lines",
    merged_segment_without_words = "the segment at "
      .. tostring(problem.at)
      .. " lost its timestamp and none of its words is left under this line, so it cannot be told from a deleted"
      .. " line; restore the line, or keep the timestamp if the text should go or be rewritten completely",
    speaker_change_mid_sentence = "a speaker change must start a new sentence, but the text before it does not"
      .. " end in . ? or !; end the sentence or move the label",
    sentence_count = "the segment has " .. tostring(problem.new) .. " sentences but the transcript has " .. tostring(
      problem.old
    ) .. "; a speaker change inside a segment needs the sentence boundaries to stay as they were",
    ambiguous_key = "the segment at "
      .. tostring(problem.at)
      .. " cannot be named: another segment starts within 0.1 s; leave one of the two unchanged",
    corrections_global_insert = "corrections.json has 'global' or 'insert' rules, which --proof cannot combine"
      .. " with a proofreading file; move them into the file and remove them there",
    corrections_ambiguous_key = "corrections.json key '" .. tostring(problem.key) .. "' names " .. tostring(
      problem.count
    ) .. " segments; use MM:SS.s",
    text_added_to_empty = "the transcript has no text in this segment, so text cannot be added to it;"
      .. " keep it empty or restore the original",
    split_without_words = "a speaker change in this segment needs its word timestamps, and the transcript JSON has none"
      .. " for it (or for a segment merged into it); remove the speaker change",
    split_word_sentences = "the text has "
      .. tostring(problem.text)
      .. " sentences but the word timestamps "
      .. tostring(problem.words)
      .. "; a speaker change needs the sentence ends to match them",
    split_repeated_sentence = "the sentence '"
      .. tostring(problem.sentence)
      .. "' occurs "
      .. tostring(problem.count)
      .. " times in the segment, so a speaker change cannot point at one of them; reword one or drop the speaker change",
    corrections_orphan_note = "corrections.json key '"
      .. tostring(problem.key)
      .. "' names no segment but carries a note ("
      .. tostring(problem.note)
      .. "); remove the rule or restore the timestamp",
  }
  return texts[rule] or rule
end

return M

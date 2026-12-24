-- The save-warning rule set: edits that transcript2pandoc.py --proof refuses.
-- Kept apart from parser.lua because it changes in step with hljod, not with the
-- proofreading-line grammar. Pure: callers decode the JSON and read the files.
local parser = require("hljod.parser")
local pyunicode = require("hljod.pyunicode")
local aside_at = parser.aside_at
local bit = require("bit")

local M = {}

-- ---------------------------------------------------------------------------
-- Save warnings: edits that transcript2pandoc.py --proof refuses.
--
-- This section mirrors hljod's proofreading-file conversion (transcript2pandoc.py
-- as of krissen/hljod@9fd4e64, the word-parts conversion of hljod#25 and #26, the
-- transcription marks of hljod#43 and #46, the pauses of hljod#13, the segments that start together
-- of hljod#51, the damaged speaker labels of hljod#50 and the replies below a segment without text
-- of hljod#40: _scan_proof_lines, _damage_by_hand, _match_proof_segments,
-- _match_with_offset, _proof_runs, read_marks, _align_runs, _deleted_members,
-- _diff_pieces, _segment_key, _stale_parts, _carry_placed_notes, _unmarked_word,
-- corrections_from_proof). One comment per rule names the function it follows;
-- when hljod changes a rule, change it here and in docs/design.md. A rule is
-- implemented only where it can be decided exactly from the buffer, the machine
-- JSON and the corrections file; the rest is listed in docs/design.md as not
-- checked. The functions are pure: callers decode the JSON and read the files.
-- ---------------------------------------------------------------------------

-- hljod: _PROOF_TIME_TOLERANCE (a timestamp is the start rounded to 0.01 s,
-- possibly rounded twice on its way through an srt).
local PROOF_TIME_TOLERANCE = 0.0101

--- Python's str.split(). Where the spaces are is read from parser.flat_spaces, which is for
--- matching only: a text that is stored or compared keeps its own characters (parser.strip for
--- its ends), since a mark or a replacement with another space in it is another text to hljod.
local function py_split(text)
  local words = {}
  for word in parser.flat_spaces(text):gmatch("%S+") do
    words[#words + 1] = word
  end
  return words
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

-- ---------------------------------------------------------------------------
-- hljod: _bare_words. The words of a text without case and punctuation, to compare
-- what was said: re.sub(r"[^\w]+", "", word).casefold() or word, per word. Python's
-- \w is Unicode (letters and numbers and the underscore; combining marks, punctuation
-- and symbols are not) and casefold() is full case folding. Neovim's Lua has neither,
-- so both come as data generated from Python (scripts/gen-pyunicode.py), and
-- scripts/crosscheck-proof.py --chars compares every code point.
-- ---------------------------------------------------------------------------

local is_word_codepoint, fold_codepoint = pyunicode.is_word_codepoint, pyunicode.fold_codepoint
local utf8_codepoint = pyunicode.utf8_codepoint
local char_kind, is_word_kind = pyunicode.char_kind, pyunicode.is_word_kind
local char_at, char_before, digits_at = pyunicode.char_at, pyunicode.char_before, pyunicode.digits_at

local bare_cache = {}

--- One word of _bare_words.
local function bare_word(word)
  local hit = bare_cache[word]
  if hit then
    return hit
  end
  local result
  if not word:find("[\128-\255]") then
    local stripped = word:gsub("[^A-Za-z0-9_]+", "")
    result = stripped ~= "" and stripped:lower() or word
  else
    local kept = {}
    for char in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      local cp = utf8_codepoint(char)
      if cp and is_word_codepoint(cp) then
        if cp < 0x80 then
          kept[#kept + 1] = (cp >= 0x41 and cp <= 0x5A) and string.char(cp + 32) or char
        else
          kept[#kept + 1] = fold_codepoint(cp) or char
        end
      end
    end
    result = #kept > 0 and table.concat(kept) or word
  end
  bare_cache[word] = result
  return result
end

--- hljod: _bare_words. The words of `text` as bare_word gives them.
local function bare_words(text)
  local words = py_split(text)
  for index, word in ipairs(words) do
    words[index] = bare_word(word)
  end
  return words
end

M.bare_words = bare_words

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

-- ---------------------------------------------------------------------------
-- The transcription marks (hljod#43): hljod: read_marks. What was said in a text, without the
-- marks a proofreader writes in it:
--   *so*        emphasis, closed and with no space just inside
--   <laughs>    something that is heard or happens
--   [hesitant:] the transcriber's own words: how the following is said, or a comment
--   temple..    a pause, two dots or more; (2s) and (2 s) give it in figures
--   houses= So  the speaker goes straight on
--   ↑so↑ ↓so↓   raised and lowered voice
--   (so)        an uncertain hearing: the words count as said
--   ( )         inaudible, as [ohörbart]: stands for words that were said, one word
-- hljod reads them with regular expressions; here each is a scan from its first character, which
-- passes over the text once whatever is in it. Python's classes are Unicode: \w, \d and \s
-- come from char_kind. Anything that does not match is ordinary text.
-- ---------------------------------------------------------------------------

-- The signs looked at since the count was last taken (signs_cost).
local signs_seen = 0

--- re.sub with a scan for a pattern: wherever the Lua pattern `openers` is found, `match(at)` gives
--- the byte after the match and what to put in its place, or nil. Returns the text and how many
--- places were looked at. `places` (see marks_in) follows the text through the change: which byte of the
--- text as it was written each byte is, and what was found, as `kind` (not what is only taken away,
--- an arrow, which has none).
local function replace_each(text, openers, match, places, kind)
  local out, done, from, looked = {}, 1, 1, 0
  local byte_of = {}
  local function keep_to(last)
    out[#out + 1] = text:sub(done, last)
    for byte = done, places and last or 0 do
      byte_of[#byte_of + 1] = places.byte_of[byte]
    end
  end
  while true do
    local at = text:find(openers, from)
    if not at then
      break
    end
    looked = looked + 1
    local after, put = match(at)
    if after then
      keep_to(at - 1)
      out[#out + 1] = put
      if places and kind then
        places.marks[#places.marks + 1] = { first = places.byte_of[at], last = places.byte_of[after - 1], kind = kind }
        -- Where the words inside a mark are put, byte for byte; a sign in its place is no opener.
        for byte = 1, #put do
          byte_of[#byte_of + 1] = places.byte_of[math.min(at + byte, after - 1)]
        end
      end
      done, from = after, after
    else
      from = at + 1
    end
  end
  if done == 1 then
    return text, looked
  end
  keep_to(#text)
  if places then
    places.byte_of = byte_of
  end
  return table.concat(out), looked
end

--- `replace_each` for the signs of the marks, which are counted (signs_cost).
local function replace_marks(text, openers, match, places, kind)
  local replaced, looked = replace_each(text, openers, match, places, kind)
  signs_seen = signs_seen + looked
  return replaced
end

--- hljod: _TIMED_PAUSE at byte `at`, a "(": digits, a fraction, one space or none, "s". Returns
--- the byte after it, or nil. With `any_case` as re.IGNORECASE reads it (the long s counts).
local function timed_pause_at(text, at, any_case)
  local from = digits_at(text, at + 1)
  if not from then
    return nil
  end
  if text:find("^[.,]", from) then
    from = digits_at(text, from + 1)
    if not from then
      return nil
    end
  end
  return text:match("^ ?s%)()", from)
    or (any_case and (text:match("^ ?S%)()", from) or text:match("^ ?\197\191%)()", from)))
    or nil
end

--- hljod: INAUDIBLE_MARK at byte `at`, a "(", "<" or "[", in a text with flat spaces
--- (parser.flat_spaces). Returns the byte after it, or nil.
local function inaudible_at(flat, at)
  return flat:match("^.%s*[oO][hH]\195[\150\182][rR][bB][aA][rR][tT]%s*[>%])]()", at) or flat:match("^%(%s*%)()", at)
end

--- _EMPHASIS at byte `at`, a "*": no digit or asterisk outside it, no space just inside. Returns the
--- byte after it and the words inside, or nil.
local function emphasis_at(text, at)
  local before, first = char_before(text, at), char_at(text, at + 1)
  if before == "*" or char_kind(before) == "digit" or first == "*" or char_kind(first) == "space" then
    return nil
  end
  local close = text:find("*", at + 1, true)
  if not close or char_kind(char_before(text, close)) == "space" then
    return nil
  end
  local after = char_at(text, close + 1)
  if after == "*" or char_kind(after) == "digit" then
    return nil
  end
  return close + 1, text:sub(at + 1, close - 1)
end

--- _UNCERTAIN at byte `at`, a "(": a pair of round brackets with a word character and no bracket
--- inside, which is not an inaudible passage or a timed pause (`flat` is the text with flat spaces).
--- Returns the byte after it and the words inside, or nil.
local function uncertain_at(text, flat, at)
  if inaudible_at(flat, at) or timed_pause_at(text, at, true) then
    return nil
  end
  local close = text:find("[()]", at + 1)
  if not close or text:byte(close) ~= 0x29 then
    return nil
  end
  local inside = text:sub(at + 1, close - 1)
  if inside:find("[%w_]") then
    return close + 1, inside
  end
  for char in inside:gmatch("[\194-\244][\128-\191]*") do
    if is_word_kind(char_kind(char)) then
      return close + 1, inside
    end
  end
end

-- hljod: _HOLE, _PAUSE, _GO_ON. The private-use characters that stand for an inaudible passage, a
-- pause and a direct continuation while a text is read (U+E000 to U+E002).
local HOLE, PAUSE, GO_ON = "\238\128\128", "\238\128\129", "\238\128\130"

--- The machine's text as read_marks needs it when a text is compared with it word by word (its
--- `keep`): the words, and the sounds, comments and timed pauses, in two sets that are made when asked for.
--- hljod looks for each mark anywhere in the text; a mark can only stand where one of the same
--- form starts, so the set holds the same ones and a text with many marks costs one pass.
local function machine_signs(text)
  return setmetatable({}, {
    __index = function(signs, field)
      local set = {}
      if field == "words" then
        for _, word in ipairs(py_split(text)) do
          set[word] = true
        end
      else
        replace_marks(text, "[<%[(]", function(at)
          local after = (text:byte(at) == 0x28 and timed_pause_at or aside_at)(text, at)
          if after then
            set[text:sub(at, after - 1)] = true
          end
          return nil
        end)
      end
      rawset(signs, field, set)
      return set
    end,
  })
end

-- A raised or a lowered voice, three bytes.
local ARROW = "\226\134[\145\147]"

--- The first half of read_marks: the text with its marks taken away one kind after the other, so that
--- a mark may stand around another or across it, and the inaudible passages in it (HOLE), in order.
--- `keep` is as in read_marks and `places` as in marks_in.
local function without_marks(text, keep, places)
  text = text:gsub("\238\128[\128-\130]", "\239\191\189") -- as many bytes

  local holes = {}
  local flat = parser.flat_spaces(text)
  text = replace_marks(text, "[<%[(]", function(at)
    local after = inaudible_at(flat, at)
    if after then
      holes[#holes + 1] = table.concat(py_split(text:sub(at, after - 1)))
    end
    return after, HOLE
  end, places, "inaudible")

  -- _EMPHASIS: no digit or asterisk outside it, no space just inside.
  text = replace_marks(text, "%*", function(at)
    return emphasis_at(text, at)
  end, places, "emphasis")

  text = replace_each(text, ARROW, function(at)
    return at + 3, ""
  end, places)

  text = replace_marks(text, "[<%[]", function(at)
    local after = aside_at(text, at)
    if after then
      local mark = text:sub(at, after - 1)
      return after, keep and keep.marks[mark] and mark or " "
    end
  end, places, "aside")
  text = replace_marks(text, "%(", function(at)
    local after = timed_pause_at(text, at)
    if after then
      local mark = text:sub(at, after - 1)
      return after, keep and keep.marks[mark] and mark or (" " .. PAUSE .. " ")
    end
  end, places, "pause")
  -- What is left around a sound or a comment.
  flat = parser.flat_spaces(text)
  text = replace_marks(text, "%(", function(at)
    return flat:match("^%(%s*%)()", at), " "
  end, places, "aside")

  -- _UNCERTAIN: a pair of round brackets with a word character and no bracket inside.
  flat = parser.flat_spaces(text)
  text = replace_marks(text, "%(", function(at)
    return uncertain_at(text, flat, at)
  end, places, "uncertain")
  return text, holes
end

-- A pause written as dots in a word.
local DOTS = "%.%.+"

--- What is written in a word once the other marks are gone: the word without the brackets round a
--- pause, `(..)`, and whether it ends in the "=" of a speaker who goes straight on.
local function signs_of_word(token)
  token = token:match("^%((" .. DOTS .. ")%)$") or token
  if token:sub(-1) ~= "=" then
    return token, false
  end
  local before = char_before(token, #token)
  return token, before == "" or before:find("^[.,?!]$") ~= nil or is_word_kind(char_kind(before))
end

--- Whether a text has anything that read_marks takes for more than a word.
local function has_signs(text)
  return text:find("[*<>%[%]()=]") ~= nil
    or text:find("..", 1, true) ~= nil
    or text:find(ARROW) ~= nil
    or text:find("\238\128[\128-\130]") ~= nil
end

--- hljod: read_marks, the words. Returns the words of `text` without marks and a set of the numbers
--- of those that run on: a pause or "=" follows, which has taken the place of a comma or full stop.
--- An inaudible passage is one word. `keep` (machine_signs) is the machine's text when `text` is
--- compared with it word by word: the signs the machine wrote itself stay as the words they are.
local function read_marks(text, keep)
  local words, runs_on = {}, {}
  if not has_signs(text) then
    return py_split(text), runs_on
  end
  local holes
  text, holes = without_marks(text, keep)

  local taken = 0
  local function add(token)
    if token == PAUSE or token == GO_ON then
      if #words > 0 then
        runs_on[#words] = true
      end
      return
    end
    words[#words + 1] = token:gsub(HOLE, function()
      taken = taken + 1
      return holes[taken]
    end)
  end
  for _, token in ipairs(py_split(text)) do
    if keep and keep.words[token] then
      add(token)
    else
      local goes_on
      token, goes_on = signs_of_word(token)
      if goes_on then
        token = token:sub(1, -2) .. " " .. GO_ON
        signs_seen = signs_seen + 1
      end
      local pauses
      token, pauses = token:gsub(DOTS, " " .. PAUSE .. " ")
      signs_seen = signs_seen + pauses
      for piece in token:gmatch("%S+") do
        add(piece)
      end
    end
  end
  return words, runs_on
end

-- The units one sign of a mark costs (see work_limit). Reading alone takes 2 to 3 microseconds for
-- each sign looked at (30000 words with a mark on every third: 0.06 s, nvim 0.13, Apple M2), but a
-- whole save of such a file took about 8 microseconds a sign more than the same file without marks.
-- A text without any sign is only split into words, which is not counted, as no such pass is.
local SIGN_COST = 250

--- The units of the marks read since the last call.
local function signs_cost()
  local units = signs_seen * SIGN_COST
  signs_seen = 0
  return units
end

--- The words of a text without its marks and which of them run on (see read_marks), for the tests
--- and scripts/crosscheck-proof.py --marks. `machine` is the machine's text it is compared with.
function M.read_marks(text, machine)
  return read_marks(text, machine and machine_signs(machine) or nil)
end

--- The marks in a text given as its words, as a list of { first, last, from, to, kind }: the numbers
--- of the words a mark begins and ends in, and the byte of its first character in the first one and
--- of its last in the last one (1-based). Every mark read_marks takes away is there, in no order, also
--- one inside another or across one. `kind` is "emphasis", "voice" (raised or lowered, an arrow to the
--- next one of the same kind; read_marks takes each arrow away by itself), "aside" (a sound or a
--- comment), "pause", "go_on" (the "=" of a speaker who goes straight on), "inaudible" or "uncertain".
--- A sign that is not closed is no mark.
function M.marks_in(words)
  local text = table.concat(words, " ")
  if not has_signs(text) then
    return {}
  end
  local byte_of, word_of, starts = {}, {}, {}
  for number, word in ipairs(words) do
    starts[number] = #word_of
    for _ = 1, #word + 1 do -- the space after it too
      word_of[#word_of + 1] = number
      byte_of[#byte_of + 1] = #word_of
    end
  end

  local places = { byte_of = byte_of, marks = {} }
  local marks = places.marks
  local open = {}
  for at, arrow in text:gmatch("()(" .. ARROW .. ")") do
    if open[arrow] then
      marks[#marks + 1] = { first = open[arrow], last = at + 2, kind = "voice" }
      open[arrow] = nil
    else
      open[arrow] = at
    end
  end
  local seen = signs_seen
  text = without_marks(text, nil, places)
  signs_seen = seen -- no part of a save (signs_cost)
  byte_of = places.byte_of
  local function add(first, last, kind)
    marks[#marks + 1] = { first = byte_of[first], last = byte_of[last], kind = kind }
  end
  for at, token in text:gmatch("()(%S+)") do
    local bare, goes_on = signs_of_word(token)
    if bare ~= token then
      add(at, at + #token - 1, "pause")
    else
      for first, after in token:gmatch("()" .. DOTS .. "()") do
        add(at + first - 1, at + after - 2, "pause")
      end
    end
    if goes_on then
      add(at + #token - 1, at + #token - 1, "go_on")
    end
  end

  local out = {}
  for index, mark in ipairs(marks) do
    local first, last = word_of[mark.first], word_of[mark.last]
    out[index] = {
      first = first,
      last = last,
      from = mark.first - starts[first],
      to = mark.last - starts[last],
      kind = mark.kind,
    }
  end
  return out
end

--- hljod: _unmarked_word. `word` as written but without marks, for finding a noted text again. One
--- word at a time, so that places in a list of words stay the same; an emphasis over several words
--- leaves an asterisk on the first and the last.
local function unmarked_word(word)
  local plain = word:gsub("=$", ""):gsub("%.%.+", ""):gsub("[*()]", ""):gsub("\226\134[\145\147]", "")
  return plain ~= "" and plain or word
end

M.unmarked_word = unmarked_word

--- `word` without the commas and full stops it ends with (Python's rstrip(".,")).
local function without_stops(word)
  local last = #word
  while last > 0 and word:find("^[.,]", last) do
    last = last - 1
  end
  return word:sub(1, last)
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

--- Python's round() to a number of decimals: both go by the exact value of the number.
local function round_to(value, decimals)
  return tonumber(string.format("%." .. decimals .. "f", value))
end

--- The longest common subsequence of `a` and `b`: at [i][j] its length for the first i words of
--- `a` and the first j of `b`.
local function common_lengths(a, b)
  local rows = { [0] = {} }
  for j = 0, #b do
    rows[0][j] = 0
  end
  for i = 1, #a do
    local above, row = rows[i - 1], { [0] = 0 }
    for j = 1, #b do
      row[j] = a[i] == b[j] and above[j - 1] + 1 or math.max(above[j], row[j - 1])
    end
    rows[i] = row
  end
  return rows
end

--- The places of `heard`, other than `at`, where the words said[before] and said[before + 1] could
--- stand as well: they follow each other there, and the words before and after them match at least
--- as many as at `at` (1-based). A repeated word that was taken away gives such places.
local function other_places(said, heard, before, at)
  local function reversed(list, from)
    local out = {}
    for index = #list, from, -1 do
      out[#out + 1] = list[index]
    end
    return out
  end
  local head = {}
  for index = 1, before - 1 do
    head[index] = said[index]
  end
  local ahead = common_lengths(head, heard)
  local behind = common_lengths(reversed(said, before + 2), reversed(heard, 1))
  local function matched(place)
    return ahead[#head][place - 1] + behind[#said - before - 1][#heard - place - 1]
  end
  local places, least = {}, matched(at)
  for place = 1, #heard - 1 do
    if
      place ~= at
      and heard[place] == said[before]
      and heard[place + 1] == said[before + 1]
      and matched(place) >= least
    then
      places[#places + 1] = place
    end
  end
  return places
end

--- The time between each word of a machine segment and the next, as hljod's text_with_pauses
--- measures it (the start of the next word minus the end of this one; 0 where the two words are of
--- different speakers), for the key that puts a pause in: `gaps[n]` is the gap after word n, or
--- false where a time is missing. Nil for a segment that hljod does not measure either: no word
--- list, or one whose words are not the words of the text.
local function word_gaps(seg, text)
  local words = seg.words
  if type(words) ~= "table" or #words == 0 then
    return nil
  end
  local tokens = py_split(text)
  if #tokens ~= #words then
    return nil
  end
  local function speaker_of(word)
    local own = type(word) == "table" and word.speaker or nil
    if type(own) == "string" and own ~= "" then
      return own
    end
    local whole = seg.speaker
    return type(whole) == "string" and whole ~= "" and whole or nil
  end
  for index, word in ipairs(words) do
    if type(word) ~= "table" or word.word ~= tokens[index] then
      return nil
    end
  end
  local gaps = {}
  for index = 1, #words - 1 do
    local this, after = words[index], words[index + 1]
    local finish, start = number_or_nil(this["end"]), number_or_nil(after.start)
    if finish == nil or start == nil then
      gaps[index] = false
    elseif speaker_of(this) == speaker_of(after) then
      gaps[index] = start - finish
    else
      gaps[index] = 0.0
    end
  end
  return gaps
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
      local text = parser.strip(seg.text == nil and "" or (seg.text == vim.NIL and "None" or tostring(seg.text)))
      segments[#segments + 1] = {
        time = seconds_to_timestamp(start) or seconds_to_timestamp(finish) or "",
        speaker = speaker,
        -- str.strip(): the spaces inside keep their characters, which a mark and a replacement of
        -- corrections.json tell apart.
        text = text,
        start = start,
        gaps = word_gaps(seg, text),
      }
    end
  end
  return segments
end

--- hljod: timestamp_to_seconds for the key forms (MM:SS, HH:MM:SS, MM:SS.s). Python's float()
--- takes a number with spaces around it, but not with the control characters 0x1c-0x1f.
local function key_seconds(key)
  local parts = {}
  for part in (parser.strip(key):gsub(",", ".") .. ":"):gmatch("([^:]*):") do
    parts[#parts + 1] = part:find("[\28-\31]") and part or parser.strip(part)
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

-- Parsed decimal keys, by key: { seconds, decimals } or false; cleared per save_problems call.
local key_cache = {}

--- The time a decimal key names, rounded to as many decimals as it is compared with: those it has, 1 to
--- 3. Nil when it is no time.
local function decimal_time(key)
  local wanted = key_cache[key]
  if wanted == nil then
    local seconds = key_seconds(key)
    local written = key:match("[^.]*$"):gsub("[\128-\191]", "") -- one byte for each character
    local decimals = math.min(math.max(#written, 1), 3)
    wanted = seconds and { round_to(seconds, decimals), decimals } or false
    key_cache[key] = wanted
  end
  if wanted then
    return wanted[1], wanted[2]
  end
end

-- The index behind segments_named, one for each list of segments and save: by the time column ([0])
-- and by the start to 1, 2 and 3 decimals. Without it the keys of the corrections file and the rows of
-- the file would each go through every segment, which is the square of the segments.
local name_index = {}

--- hljod: _segment_start_matches. The segments of the list `all` that `key` names, in the order
--- of the list: a key with a decimal point (MM:SS.s) names those whose start is that, to as many
--- decimals as the key has (0.1 s to 0.001 s), any other (MM:SS) those with that time column.
local function segments_named(all, key)
  local wanted, decimals = key, 0
  if key:find(".", 1, true) then
    wanted, decimals = decimal_time(key)
    if not wanted then
      return {}
    end
  end
  local indexes = name_index[all] or {}
  name_index[all] = indexes
  local index = indexes[decimals]
  if not index then
    index = {}
    indexes[decimals] = index
    for _, seg in ipairs(all) do
      local at = seg.time
      if decimals > 0 then
        at = seg.start and round_to(seg.start, decimals)
      end
      if at then
        index[at] = index[at] or {}
        table.insert(index[at], seg)
      end
    end
  end
  return index[wanted] or {}
end

--- The speaker labels the conversion accepts besides SPEAKER_00-style ones, as a set: the
--- machine transcript's and the names in the corrections file's `speakers`. The reader takes
--- the same set (`parser.parse_lines(lines, labels)`), so a line the conversion reads as a
--- reply of a named speaker is read that way by the segment table, the subtitles and the
--- winbar too.
function M.known_labels(machine, corrections)
  local known = {}
  for _, seg in ipairs(machine or {}) do
    known[seg.speaker] = true
  end
  if corrections and type(corrections.speakers) == "table" then
    for label in pairs(corrections.speakers) do
      known[label] = true
    end
  end
  return known
end

-- A text that begins with one of these begins with a damaged SPEAKER_nn label: no sentence does.
-- `SPEAKER_` in any case, whatever follows (`SPEAKER_:`, `SPEAKER_O1:`, `speaker_01:`,
-- `SPEAKER_01 Ja`); a word, an underscore and a number before a colon (`SPEAKR_01:`); and SPEAKER in
-- capitals before a colon, with or without a number (`SPEAKER:`, `SPEAKER 01:`, `SPEAKER-01:`).
-- `Speaker: Anna` and `Speaker 1 ...` may be speech. "#" stands for a number, where O, o, l and I
-- may have been typed for a digit. The colon's end is the end of what is shown.
local DAMAGED_LABELS = {
  "^[Ss][Pp][Ee][Aa][Kk][Ee][Rr]_[^%s:]*%s*:?()",
  "^%a*_#%s*:()",
  "^SPEAKER[%s%-]*#%s*:()",
  "^SPEAKER%s*:()",
}
for index, pattern in ipairs(DAMAGED_LABELS) do
  DAMAGED_LABELS[index] = pattern:gsub("#", "[OolI]*%%d[OolI%%d]*")
end

--- hljod: _damaged_label. The damaged speaker label a text begins with, or nil.
local function damaged_label(text)
  local flat = parser.flat_spaces(text)
  for _, pattern in ipairs(DAMAGED_LABELS) do
    local after = flat:match(pattern)
    if after then
      local label = text:sub(1, after - 1)
      while true do
        local shorter = label:match("^(.*)[ \t.]$") or label:match("^(.*)\226\128\166$") -- "…"
        if not shorter then
          return label
        end
        label = shorter
      end
    end
  end
  return nil
end

-- hljod: _scan_proof_lines. Segments as { lnum, start, parts = { { lnum, speaker,
-- text } }, broken } and the problems found, none of which stops the scan. A segment
-- with a line that cannot be read has broken = true, so the rest of the file can be
-- checked in the same run without judging that segment. `known` maps the speaker
-- labels the conversion accepts; SPEAKER_00-style labels always count. With `strict`
-- unset the label set is only a lower bound (no machine JSON), so an unknown label
-- on a timestamped line is taken as a speaker rather than reported.
-- A line without a timestamp that begins with a damaged speaker label cannot be read
-- (krissen/hljod#50). A timestamped one has it in `damaged` and is no problem yet: only the segment
-- it belongs to can tell whether the machine wrote it (see damage_by_hand).
local function parse_proof(lines, known, strict)
  local function is_label(label)
    return known[label] == true or label:match("^SPEAKER_%d+$") ~= nil
  end

  -- hljod: _scan_proof_lines.inline_syntax: two lines joined with J, or a mark that is not used.
  -- The first that is found is the line's one problem. `before` is the number of bytes of the line
  -- before `text`, for the place on the line (`range`, as problem_range returns it).
  local function inline_problem(lnum, text, before)
    local first, last = text:find("%[%d+:%d+%.%d+%]")
    if first then
      local range = { before + first - 1, before + last }
      return { lnum = lnum, rule = "inline_timestamp", category = "inline", range = range }
    end
    for pos, token in parser.flat_spaces(parser.without_comment_colons(text)):gmatch("()(%S+)") do
      local label = token:match("^([^:]+):$")
      if pos > 1 and label and is_label(label) then
        local range = { before + pos - 1, before + pos - 1 + #token }
        return { lnum = lnum, rule = "inline_label", category = "inline", label = label, range = range }
      end
    end
    -- One level of emphasis (hljod#43): strong emphasis is put right, not guessed.
    first, last = text:find("%*%*+[^*]+%*%*+")
    if not first then
      first, last = text:find("%*%*+")
    end
    if first then
      local range = { before + first - 1, before + last }
      return { lnum = lnum, rule = "strong_emphasis", category = "inline", range = range }
    end
    return nil
  end

  local segments, problems = {}, {}
  local stamped = {} -- without `strict`: the labels of the timestamped lines, taken for speakers

  -- hljod: _scan_proof_lines.damage. The problem of a text that begins with a damaged speaker label.
  local function damage(lnum, text, before)
    local label = damaged_label(parser.strip(text))
    if label then
      local at = before + #parser.flat_spaces(text):match("^%s*")
      local name = parser.split_label(text) or parser.empty_label(text)
      return {
        lnum = lnum,
        rule = "damaged_label",
        category = "damaged",
        label = label,
        name = name,
        range = { at, at + #label },
      }
    end
  end

  -- hljod: _scan_proof_lines.broken_line. A problem on a timestamped line keeps the line as
  -- a segment (so it still matches the transcript); one on another line marks the
  -- segment above.
  local function broken_line(problem, start, lnum)
    problems[#problems + 1] = problem
    if start ~= nil then
      segments[#segments + 1] = {
        lnum = lnum,
        start = start,
        parts = { { lnum = lnum, speaker = "", text = "" } },
        broken = true,
      }
    elseif #segments > 0 then
      segments[#segments].broken = true
    end
  end

  for lnum, raw in ipairs(lines) do
    -- parser.split_* match with Unicode spaces as ASCII ones and cut from the line as the
    -- file has it, so the text and the label keep their characters.
    local line = parser.normalize_line(raw)
    if #py_split(line) > 0 then
      local minutes, seconds, fraction, rest = parser.split_timestamp(line)
      if minutes then
        local start = tonumber(minutes) * 60 + tonumber(seconds) + tonumber("0." .. fraction)
        local label, text = parser.split_label(rest)
        local empty = parser.empty_label(rest)
        local speaker
        local problem
        if label and label ~= "" then
          stamped[label] = true
        end
        if label and label == "" then
          speaker = ""
        elseif label and (is_label(label) or not strict) then
          speaker = label
        elseif empty and is_label(empty) then
          speaker, text = empty, ""
        elseif label then
          problem = { lnum = lnum, rule = "unknown_label", category = "label", label = label }
          problem.range = { #line - #rest, #line - #rest + #label + 1 }
        else
          speaker, text = "", rest
        end
        if not problem then
          problem = inline_problem(lnum, text, #line - #text)
        end
        if problem then
          broken_line(problem, start, lnum)
        else
          segments[#segments + 1] = {
            lnum = lnum,
            start = start,
            parts = { { lnum = lnum, speaker = speaker, text = parser.strip(text) } },
          }
          -- (An explicit empty label, "[mm:ss.cc] : ...", says that what follows is text.)
          local damaged = label ~= "" and damage(lnum, text, #line - #text) or nil
          if damaged then
            -- With a label on the line ": " in front would make that label text as well.
            damaged.way_out = speaker == ""
            segments[#segments].damaged = damaged
          end
        end
      else
        local empty = parser.empty_label(line)
        local labelled, rest_text = parser.split_label(line)
        if parser.damaged_timestamp(line) then
          broken_line({ lnum = lnum, rule = "malformed_timestamp", category = "malformed" })
        elseif #segments == 0 then
          problems[#problems + 1] = { lnum = lnum, rule = "orphan_line", category = "orphan" }
        elseif empty and is_label(empty) then
          broken_line({ lnum = lnum, rule = "empty_label", category = "empty" })
        else
          local parts = segments[#segments].parts
          local speaker, text
          if labelled and is_label(labelled) then
            speaker, text = labelled, rest_text
          else
            speaker, text = parts[#parts].speaker, line
          end
          local problem = inline_problem(lnum, text, #line - #text) or damage(lnum, text, #line - #text)
          if problem then
            broken_line(problem)
          else
            parts[#parts + 1] = { lnum = lnum, speaker = speaker, text = parser.strip(text) }
          end
        end
      end
    end
  end
  if not strict then
    -- The speakers of the transcript are not known, and a name that a timestamped line has may be one.
    problems = vim.tbl_filter(function(problem)
      return not (problem.rule == "damaged_label" and problem.name and stamped[problem.name])
    end, problems)
  end
  return segments, problems
end

--- hljod: _damage_by_hand. The problems of the timestamped lines that begin with a damaged speaker
--- label. Not when the line's own segment begins with the same in the transcript: the machine wrote
--- it, and an unchanged file is always read. What another segment begins with says nothing about this
--- line. A line with a problem is marked broken. `paired` is every line that has a segment.
local function damage_by_hand(proofs, paired)
  --- A pause that was written out replaces the comma or full stop of a word.
  local function bare(label)
    return label and (parser.flat_spaces(label):gsub("[%s.,]", ""):gsub("\226\128\166", ""))
  end
  local own = {}
  for _, triple in ipairs(paired) do
    own[triple.proof] = bare(damaged_label(parser.strip(triple.seg.text or "")))
  end
  local problems = {}
  for _, proof in ipairs(proofs) do
    if proof.damaged and own[proof] ~= bare(proof.damaged.label) then
      proof.broken = true
      problems[#problems + 1] = proof.damaged
    end
  end
  return problems
end

--- hljod: _proof_runs. Consecutive parts with the same speaker joined; a part
--- without a label has the segment's speaker. A run without text (a timestamped line whose
--- words all went to the next speaker) is left out, unless the whole segment is empty, and
--- runs of one speaker that then follow each other are joined again (_merge_speaker_runs).
--- Here, and only here, hljod writes every space in the file's text as an ASCII one: "(2 s)" with
--- an em space in it is a timed pause in the file, and two words in the machine's text.
--- In a `silent` segment, one without machine words, the timestamped line is a run of its own, also
--- when it is empty or has the speaker of the line below: the lines below it are replies (hljod#40).
--- Each run is { lnum, speaker, text }.
local function proof_runs(segment, speaker, silent)
  if silent and #segment.parts > 1 then
    local first = segment.parts[1]
    local own = first.speaker ~= "" and first.speaker or speaker
    local split = { { lnum = first.lnum, speaker = own, text = table.concat(py_split(first.text), " ") } }
    for _, run in ipairs(proof_runs({ parts = vim.list_slice(segment.parts, 2) }, speaker)) do
      if run.text ~= "" then
        split[#split + 1] = run
      end
    end
    return split
  end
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
  local kept = {}
  for _, run in ipairs(runs) do
    run.text = table.concat(py_split(table.concat(run.texts, " ")), " ")
    run.texts = nil
    if run.text ~= "" then
      local last = kept[#kept]
      if last and last.speaker == run.speaker then
        last.text = last.text .. " " .. run.text
      else
        kept[#kept + 1] = run
      end
    end
  end
  return #kept > 0 and kept or { runs[1] }
end

--- True for a machine segment with text; machine_segments has taken the spaces at its ends.
local function has_text(seg)
  return seg.text ~= ""
end

--- hljod: _match_proof_segments, fitting and place. Returns a function (number, position) that gives the
--- segments, as indices of `pending`, of line `number` and of those after it that share them, from index
--- `position` on; false stands last, at a line that has none.
--- The first one that fits, as a rule. When segments start together a timestamp fits several; then the
--- lines share them, in order, so that the fewest segments with text are left without a line. One
--- without text has no line in a new file, but may have one in an older file (hljod#51).
local function placing(proofs, pending, offset)
  -- By start time, so that the transcript need not be in order of time.
  local by_start = {}
  for index, seg in ipairs(pending) do
    by_start[index] = { seg.start - offset, index }
  end
  table.sort(by_start, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[2] < b[2]
  end)
  -- How many segments with text there are before each index.
  local texts = { 0 }
  for index, seg in ipairs(pending) do
    texts[index + 1] = texts[index] + (has_text(seg) and 1 or 0)
  end
  local WORST = #pending + 1 -- no segment left for a line: worse than any other

  --- The first place in a sorted list where `value_of` the entry is not below `value`.
  local function first_from(list, value, value_of)
    local low, high = 1, #list + 1
    while low < high do
      local middle = math.floor((low + high) / 2)
      if value_of(list[middle]) < value then
        low = middle + 1
      else
        high = middle
      end
    end
    return low
  end
  local function start_of(entry)
    return entry[1]
  end
  local function itself(index)
    return index
  end

  --- The segments from `position` on that a line's timestamp fits, in file order.
  local function fitting(number, position)
    local start = proofs[number].start
    local out = {}
    -- A little wider than the tolerance; the comparison itself decides.
    for at = first_from(by_start, start - 2 * PROOF_TIME_TOLERANCE, start_of), #by_start do
      local time, index = by_start[at][1], by_start[at][2]
      if time > start + 2 * PROOF_TIME_TOLERANCE then
        break
      end
      if index >= position and math.abs(time - start) <= PROOF_TIME_TOLERANCE then
        out[#out + 1] = index
      end
    end
    table.sort(out)
    return out
  end

  return function(number, position)
    local runs = { fitting(number, position) }
    if #runs[1] == 0 then
      return { false }
    end
    while number + #runs <= #proofs do
      local last = runs[#runs]
      local following = fitting(number + #runs, last[1])
      if #following == 0 or following[1] > last[#last] then
        break
      end
      runs[#runs + 1] = following
    end
    if #runs == 1 and #runs[1] == 1 then
      return { runs[1][1] }
    end

    -- From the last line to the first: for each segment that fits a line, how many segments with
    -- text are left over from there on (`costs`), and whether the line then takes that one or a later
    -- one (`takes`).
    local takes = {}
    local later, later_costs
    for at = #runs, 1, -1 do
      local run = runs[at]
      local costs, take = {}, {}
      local passed = WORST
      for i = #run, 1, -1 do
        local after = run[i] + 1
        local taken
        if later then
          local next_at = first_from(later, after, itself)
          taken = next_at <= #later and texts[later[next_at]] - texts[after] + later_costs[next_at] or WORST
        else
          taken = texts[run[#run] + 1] - texts[after]
        end
        take[i] = taken <= passed
        costs[i] = math.min(taken, passed)
        passed = i > 1 and costs[i] + texts[run[i]] - texts[run[i - 1]] or 0
      end
      takes[at] = take
      later, later_costs = run, costs
    end

    local places = {}
    for at, run in ipairs(runs) do
      local found = false
      for i = first_from(run, position, itself), #run do
        if takes[at][i] then
          found = run[i]
          break
        end
      end
      places[at] = found
      if not found then
        break
      end
      position = found + 1
    end
    return places
  end
end

--- hljod: _match_proof_segments. Pairs each proofreading segment with a machine
--- segment in order. Returns triples { proof, seg, merged = { ... } } or nil, the
--- problems and the triples that can still be checked; a machine segment the file
--- leaves out is merged into the line above. A segment without text needs no line: nothing is
--- lost with it, and it is merged only when it stands between two segments that are, as the row
--- spans it (hljod#13). A row right above a line that matched
--- nothing is left out of the last list: it seems to have taken in that line's segment.
local function match_segments(proofs, pending, offset)
  local triples, problems = {}, {}
  local unsure = {} -- line numbers of the rows right above a line that matched nothing
  local position = 1

  --- hljod: joined. Merges the segments `first` to `last` of `pending` into the last row.
  local function join(first, last)
    while last >= first and not has_text(pending[last]) do
      last = last - 1
    end
    local merged = triples[#triples].merged
    for index = first, last do
      merged[#merged + 1] = pending[index]
    end
  end

  local place = placing(proofs, pending, offset)
  local places, taken = {}, 0 -- of the lines that share segments, and how many of them are used
  for number, proof in ipairs(proofs) do
    if taken == #places then
      places, taken = place(number, position), 0
    end
    taken = taken + 1
    local found = places[taken]
    if not found then
      if #triples > 0 then
        unsure[triples[#triples].proof.lnum] = true
      end
      problems[#problems + 1] = { lnum = proof.lnum, rule = "unmatched_timestamp" }
    else
      if #triples > 0 then
        join(position, found - 1)
      else
        for index = position, found - 1 do
          if has_text(pending[index]) then
            problems[#problems + 1] = { lnum = proof.lnum, rule = "leading_segment_missing", at = pending[index].time }
          end
        end
      end
      triples[#triples + 1] = { proof = proof, seg = pending[found], merged = {} }
      position = found + 1
    end
  end
  if #triples > 0 then
    join(position, #pending)
  elseif #problems == 0 then
    -- An empty file. A segment without text has no line, so that is the file of a silent recording.
    local count = #vim.tbl_filter(has_text, pending)
    if count > 0 then
      problems[1] = { rule = "empty_file", count = count }
    end
  end
  if #problems > 0 then
    local usable = {}
    for _, triple in ipairs(triples) do
      if not unsure[triple.proof.lnum] then
        usable[#usable + 1] = triple
      end
    end
    return nil, problems, usable, triples
  end
  return triples
end

--- hljod: _match_with_offset. The file matched at its own times, then at the one
--- constant offset that puts its first line on the first segment with text (a file made
--- from a clip's srt counts time from the clip's start), and then on the very first segment, which
--- an older file may have a line for although it has no text; unless its first line already
--- names a segment at its own time: then the segments before it are missing, not merged
--- (hljod#18, closed unchanged: a clip file whose first time coincides with a segment is
--- refused too). On failure: nil, the problems of the attempt that came closest and its
--- usable triples, and all of them: every line that has a segment, also the unsure ones.
local function match_with_offset(proofs, pending)
  local triples, plain, plain_usable, plain_paired = match_segments(proofs, pending, 0)
  if triples then
    return triples
  end
  if #pending == 0 or #proofs == 0 then
    return nil, plain, plain_usable, plain_paired
  end
  local with_text
  for _, seg in ipairs(pending) do
    if math.abs(seg.start - proofs[1].start) <= PROOF_TIME_TOLERANCE then
      return nil, plain, plain_usable, plain_paired
    end
    with_text = with_text or (has_text(seg) and seg or nil)
  end
  local closest, usable, paired = plain, plain_usable, plain_paired
  for _, first in ipairs(with_text ~= pending[1] and { with_text or pending[1], pending[1] } or { pending[1] }) do
    local shifted, shifted_problems, shifted_usable, shifted_paired =
      match_segments(proofs, pending, first.start - proofs[1].start)
    if shifted then
      return shifted
    end
    if #shifted_problems < #closest then
      closest, usable, paired = shifted_problems, shifted_usable, shifted_paired
    end
  end
  return nil, closest, usable, paired
end

-- The work of one save is counted, not timed, so that the same file always gives the same
-- warnings: a unit is about the cost of one cell of the alignment table (a word of the machine
-- text against a word of the file), and a pair of words that meets for the first time costs more
-- the more of the comparison it takes (see word_change_cost). When the units of a save are
-- spent, the row that is being judged is left out, and so are the rows after it, which are the
-- larger ones, since the rows are judged smallest first (see docs/design.md, Speed).
M.work_limit = 28000000
local work_left = M.work_limit
local OVER_LIMIT = {}

local function spend(units)
  if units < 0 then
    -- A negative amount would give units back, and raise the limit for what follows.
    error("work is counted up, not down: " .. units, 2)
  end
  work_left = work_left - units
  if work_left < 0 then
    error(OVER_LIMIT, 0)
  end
end

-- The units one step of the word diff costs: an entry of b2j looked at, or a word of the machine's
-- text taken up. Measured with the limit lifted (nvim 0.13, Apple M2), a step took 5 to 8 ns with
-- two, ten and a hundred different words and 3000 to 16000 words in the row, and a cell of the
-- alignment table, pairs included, 16 to 22 ns: a step is about a third of a unit.
local DIFF_STEP = 0.35

--- difflib.SequenceMatcher(autojunk=False).get_matching_blocks() for two word
--- lists: { { a_index, b_index, size } } with 0-based indices. The steps are charged to the work
--- of the save (see work_limit) once for each word of `a`, and the diff ends with OVER_LIMIT when
--- they are spent, wherever it is asked for (the rows, and the places of the notes): a word that
--- is common in `b` makes the diff look at every place it stands in each time a stretch is
--- searched again, which is more than the one pass of cells that the table of the row is charged.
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
  -- difflib's j2len, the length of the match that ends at each place of `b`, as two arrays over
  -- the places (place j at index j + 1, 0 for none) that are used in turn and cleared place by
  -- place, with the places that were set kept in a list: a table made anew for each word of `a`
  -- costs more the denser it is, which made a step cost five times as much with ten different
  -- words as with two.
  local previous, current, previous_set, current_set = {}, {}, {}, {}
  for index = 0, #b do
    previous[index], current[index] = 0, 0
  end
  local function longest(alo, ahi, blo, bhi)
    local besti, bestj, bestsize = alo, blo, 0
    local before, now, before_set, now_set = previous, current, previous_set, current_set
    local before_n, now_n = 0, 0
    for i = alo, ahi - 1 do
      for index = 1, now_n do
        now[now_set[index]] = 0
      end
      now_n = 0
      local list = b2j[a[i + 1]]
      local steps = 1
      if list then
        for index = 1, #list do
          local j = list[index]
          steps = steps + 1
          if j >= blo then
            if j >= bhi then
              break
            end
            local k = before[j] + 1
            now[j + 1] = k
            now_n = now_n + 1
            now_set[now_n] = j + 1
            if k > bestsize then
              besti, bestj, bestsize = i - k + 1, j - k + 1, k
            end
          end
        end
      end
      work_left = work_left - steps * DIFF_STEP
      if work_left < 0 then
        error(OVER_LIMIT, 0)
      end
      before, now = now, before
      before_set, now_set = now_set, before_set
      before_n, now_n = now_n, before_n
    end
    for index = 1, before_n do
      before[before_set[index]] = 0
    end
    for index = 1, now_n do
      now[now_set[index]] = 0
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

--- hljod: _kept_words. Calls `keep(i, j)` for every word of `old_words` that is unchanged in the
--- word diff, with its number and the number of the word it is now (1-based).
local function each_kept_word(old_words, new_words, keep)
  for _, block in ipairs(matching_blocks(old_words, new_words)) do
    for step = 1, block[3] do
      keep(block[1] + step, block[2] + step)
    end
  end
end

local function same_list(a, b)
  if #a ~= #b then
    return false
  end
  for index, word in ipairs(a) do
    if b[index] ~= word then
      return false
    end
  end
  return true
end

--- hljod: _same_word. True if two words of read_marks differ at most in a pause: one in the file
--- takes the place of a comma or full stop, and the machine's own dots (`heard_on`) may have become
--- one of those, or nothing. The words without their stops are `bare_heard` and `bare_said`.
local function same_word(heard, heard_on, bare_heard, said, said_on, bare_said)
  return heard == said or (said_on and bare_heard == said) or (heard_on and bare_said == heard) or false
end

--- hljod: _deleted_members. Merged segments of a row that may be deleted lines. That is one that starts
--- together with the row's own segment: the line's timestamp fits both, and the words cannot tell which
--- of them it was (hljod#51). And it is one that keeps none of its own words, but for
--- marks (hljod#43) and pauses (hljod#13), in the word diff against the row's text (the runs before
--- its missed replies). Returns { at = the time column, rule } for each. hljod makes three diffs; here the second and the
--- third are made only when a segment is still without a word and they could give it one, since
--- each can only add to what is kept.
local function deleted_members(row)
  local group = row.group
  if #group < 2 then
    return {}
  end
  -- The machine's words as typed and without marks, and the number of the segment each is from.
  local typed, typed_member, said, said_member, said_on = {}, {}, {}, {}, {}
  local lost, has_words, left = {}, {}, 0
  local together = {}
  for number, member in ipairs(group) do
    local words = py_split(member.text)
    for _, word in ipairs(words) do
      typed[#typed + 1] = word
      typed_member[#typed] = number
    end
    local heard, heard_on = read_marks(member.text)
    for index, word in ipairs(heard) do
      said[#said + 1] = word
      said_member[#said] = number
      said_on[#said] = heard_on[index]
      has_words[number] = true
    end
    if number > 1 and #words > 0 then
      if math.abs(member.start - row.seg.start) <= 2 * PROOF_TIME_TOLERANCE then
        together[number] = true
      else
        lost[number] = true
        left = left + 1
      end
    end
  end
  local spoken, runs_on = read_marks(row.new_text)
  spend(#group + signs_cost())
  local function found(number)
    if lost[number] then
      lost[number] = nil
      left = left - 1
    end
  end

  if left > 0 then
    -- "hem.." may stand for "hem", "hem." or "hem,", and the machine's "hem..." may have become any
    -- of them: the place decides which, not the word.
    local bare_said, bare_spoken = {}, {}
    for index, word in ipairs(said) do
      bare_said[index] = without_stops(word)
    end
    for index, word in ipairs(spoken) do
      bare_spoken[index] = without_stops(word)
    end
    local placed = {}
    each_kept_word(bare_said, bare_spoken, function(i, j)
      if same_word(said[i], said_on[i], bare_said[i], spoken[j], runs_on[j], bare_spoken[j]) then
        placed[j] = true
        found(said_member[i])
      end
    end)
    -- As written, for the words that have no place yet: "ja" may stand where "ja." and "ja," do
    -- too. Without a stop in either text the diff is the same one.
    if left > 0 and not (same_list(bare_said, said) and same_list(bare_spoken, spoken)) then
      each_kept_word(said, spoken, function(i, j)
        if not runs_on[j] and not placed[j] then
          found(said_member[i])
        end
      end)
    end
  end
  if left > 0 then
    -- As typed, for a segment that is only a sound, a comment or a pause, with no words to find, and for the
    -- machine's own brackets and asterisks, which may pair up across two segments.
    local function counts(i)
      local number = typed_member[i]
      return lost[number] and (not has_words[number] or typed[i]:find("[%]%[()<>*]")) and number or nil
    end
    local possible = false
    for i = 1, #typed do
      if counts(i) then
        possible = true
        break
      end
    end
    local new_typed = possible and py_split(row.new_text)
    if possible and not (same_list(typed, said) and same_list(new_typed, spoken)) then
      each_kept_word(typed, new_typed, function(i)
        local number = counts(i)
        if number then
          found(number)
        end
      end)
    end
  end
  local missing = {}
  for number, member in ipairs(group) do
    if together[number] then
      missing[#missing + 1] = { at = member.time, rule = "segments_start_together" }
    elseif lost[number] then
      missing[#missing + 1] = { at = member.time, rule = "merged_segment_without_words" }
    end
  end
  return missing
end

-- ---------------------------------------------------------------------------
-- Speaker runs and the machine's words (hljod#25): hljod: _align_runs. A speaker change
-- may stand between any two words; the words of the file's row are put against the machine's
-- by the cost of the word edits over the whole row, and a run that is best read as added
-- text gets an empty range: a reply the machine missed. What follows the last run with
-- machine words is said after the segment (an untimed insert). Only the ranges are needed
-- here, not the places where hljod says the file may be read another way.
-- ---------------------------------------------------------------------------

-- hljod: _ALIGN_*. A changed word costs less the more alike the two are; unlike words cost
-- as much as a word that was added or taken away. A speaker change is a little more likely
-- at a sentence end, and a line that shares nothing with the machine's words a little more
-- likely a missed reply than a rewrite; both only settle near ties.
local ALIGN_WORD = 100
local ALIGN_ALIKE = 60
local ALIGN_SENTENCE = 10
local ALIGN_MISSED = 5

local char_info_cache, change_cost_cache = {}, {}

-- The number of set bits of a number below 65536, for the character masks below.
local bits_set = { [0] = 0 }
for number = 1, 65535 do
  bits_set[number] = bits_set[math.floor(number / 2)] + number % 2
end

-- The bit of a letter in a word's mask: a to z, then å, ä and ö (what a casefolded Swedish word
-- is made of). Any other character has none, and a word with one has no mask.
local LETTER_BITS = { ["å"] = 26, ["ä"] = 27, ["ö"] = 28 }
for code = 97, 122 do
  LETTER_BITS[string.char(code)] = code - 97
end

--- What the comparison of a word needs, once per word and save: its code points (difflib compares
--- the characters of a str), their number, and each different one with how often it occurs, as
--- difflib's quick_ratio counts them.
local function char_info(word)
  local info = char_info_cache[word]
  if not info then
    local chars, uniq, counts, of = {}, {}, {}, {}
    for char in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      chars[#chars + 1] = char
      local seen = of[char]
      if seen then
        counts[seen] = counts[seen] + 1
      else
        uniq[#uniq + 1] = char
        counts[#uniq] = 1
        of[char] = #uniq
      end
    end
    -- The different characters as bits (an upper and a lower half, for the table of set bits),
    -- and the most often one of them occurs; no mask for a word with another character.
    local low, high, most = 0, 0, 0 ---@type integer?, integer?, integer
    for _, char in ipairs(uniq) do
      local at = LETTER_BITS[char]
      if at == nil then
        low, high = nil, nil
        break
      end
      if at < 16 then
        low = low + 2 ^ at
      else
        high = high + 2 ^ (at - 16)
      end
    end
    for _, count in ipairs(counts) do
      most = math.max(most, count)
    end
    info = { n = #chars, chars = chars, uniq = uniq, counts = counts, of = of, low = low, high = high, most = most }
    char_info_cache[word] = info
  end
  return info
end

--- The characters difflib.SequenceMatcher(autojunk=False) matches in two short words: the sum
--- of the sizes of its matching blocks (the longest block, earliest in `a` and then in `b`, and
--- the same again on each side of it). A table of the characters would cost more than it saves
--- on a word, so the blocks are found by comparing them all.
local function matched_chars(a, b)
  local total = 0
  local stack = { { 0, #a, 0, #b } }
  while #stack > 0 do
    local range = table.remove(stack)
    local alo, ahi, blo, bhi = range[1], range[2], range[3], range[4]
    local besti, bestj, bestsize = alo, blo, 0
    local previous = {}
    for i = alo, ahi - 1 do
      local current = {}
      local char = a[i + 1]
      for j = blo, bhi - 1 do
        if b[j + 1] == char then
          local k = (previous[j - 1] or 0) + 1
          current[j] = k
          if k > bestsize then
            besti, bestj, bestsize = i - k + 1, j - k + 1, k
          end
        end
      end
      previous = current
    end
    if bestsize > 0 then
      total = total + bestsize
      if alo < besti and blo < bestj then
        stack[#stack + 1] = { alo, besti, blo, bestj }
      end
      if besti + bestsize < ahi and bestj + bestsize < bhi then
        stack[#stack + 1] = { besti + bestsize, ahi, bestj + bestsize, bhi }
      end
    end
  end
  return total
end

--- hljod: _word_change_cost. The cost of `old` having become `new` (both _bare_words):
--- ALIGN_WORD less 60 times difflib's ratio when that is 0.5 or more (Python's round()).
--- The costs of one `new` word are kept in one table, by `old`.
---
--- Only a ratio of 0.5 or more counts, and two upper bounds of the ratio rule most pairs out
--- without the comparison, with the same result: ratio() <= quick_ratio() <= real_quick_ratio()
--- as in difflib, so a pair whose bound is below 0.5 costs ALIGN_WORD exactly as one whose ratio
--- is. The first bound is the lengths (2 * min / (la + lb)), the second the characters the two
--- words share, each as often as both have it. The counted work is the bound that was
--- evaluated; the comparison itself costs about the product of the lengths.
local function word_change_cost(known, old, new)
  local cost = ALIGN_WORD
  local a, b = char_info(old), char_info(new)
  local length = a.n + b.n
  local pass = false
  spend(3)
  if length > 0 and 4 * math.min(a.n, b.n) >= length then
    -- The characters the words share, as letters in a mask: each shared letter counts at most
    -- as often as the commonest letter of either word.
    pass = true
    if a.low and b.low then
      local mask_low, mask_high = bit.band(a.low, b.low), bit.band(a.high, b.high)
      pass = 4 * (bits_set[mask_low] + bits_set[mask_high]) * math.min(a.most, b.most) >= length
    end
    local small, other = a, b
    if #a.uniq > #b.uniq then
      small, other = b, a
    end
    local shared = 0
    if pass then
      spend(6)
      local of, counts = other.of, other.counts
      for index, char in ipairs(small.uniq) do
        local at = of[char]
        if at then
          shared = shared + math.min(counts[at], small.counts[index])
        end
      end
    end
    if pass and 4 * shared >= length then
      spend(45 + a.n * b.n)
      local ratio = 2.0 * matched_chars(a.chars, b.chars) / length
      if ratio >= 0.5 then
        cost = ALIGN_WORD - py_round(ALIGN_ALIKE * ratio)
      end
    end
  end
  known[old] = cost
  return cost
end

--- The cost of `old` having become `new` as the alignment counts it (hljod: _word_change_cost),
--- for the tests and scripts/crosscheck-proof.py --costs. Not counted against the work limit.
function M.word_change_cost(old, new)
  if old == new then
    return 0
  end
  local saved = work_left
  work_left = math.huge
  local cost = word_change_cost({}, old, new)
  work_left = saved
  return cost
end

--- The same without the bounds: always the whole comparison. What the bounds must equal.
function M.word_change_cost_unbounded(old, new)
  if old == new then
    return 0
  end
  local a, b = char_info(old), char_info(new)
  local ratio = 2.0 * matched_chars(a.chars, b.chars) / (a.n + b.n)
  return ratio >= 0.5 and ALIGN_WORD - py_round(ALIGN_ALIKE * ratio) or ALIGN_WORD
end

--- hljod: _align_step. One speaker's words `new` against a stretch of the machine's words
--- `old`. `starts[i]` is the cost of everything before this speaker when the stretch starts
--- at word i (0-based, 0..#old). Returns { cost = ..., neg = ... } per place where the stretch
--- may end: the cost, and minus where it started, so that of equally good starts the latest
--- wins (words that were cut belong to the speaker before). An empty stretch is a reply the
--- machine missed. Pairs compare as Python's (cost, -start) tuples.
local function align_step(starts, total, old, new)
  local cost, neg = {}, {}
  for i = 0, total do
    local c, n = starts[i], -i
    if i > 0 then
      local left_c, left_n = cost[i - 1] + ALIGN_WORD, neg[i - 1]
      if left_c < c or (left_c == c and left_n < n) then
        c, n = left_c, left_n
      end
    end
    cost[i], neg[i] = c, n
  end
  -- Two rows of the table, used in turn.
  local spare_c, spare_n = {}, {}
  for _, word in ipairs(new) do
    local known = change_cost_cache[word]
    if not known then
      known = {}
      change_cost_cache[word] = known
    end
    local above_c, above_n = cost, neg
    cost, neg = spare_c, spare_n
    cost[0], neg[0] = above_c[0] + ALIGN_WORD, above_n[0]
    local left_c, left_n = cost[0], neg[0]
    for i = 1, total do
      local heard = old[i]
      local change = 0
      if heard ~= word then
        change = known[heard] or word_change_cost(known, heard, word)
      end
      local c, n = above_c[i - 1] + change, above_n[i - 1]
      local up_c, up_n = above_c[i] + ALIGN_WORD, above_n[i]
      if up_c < c or (up_c == c and up_n < n) then
        c, n = up_c, up_n
      end
      left_c = left_c + ALIGN_WORD
      if left_c < c or (left_c == c and left_n < n) then
        c, n = left_c, left_n
      end
      cost[i], neg[i] = c, n
      left_c, left_n = c, n
    end
    spare_c, spare_n = above_c, above_n
  end
  local missed = ALIGN_WORD * #new - ALIGN_MISSED
  local out_c, out_n = {}, {}
  for i = 0, total do
    local c, n = cost[i], neg[i]
    local miss_c, miss_n = starts[i] + missed, -i
    if miss_c < c or (miss_c == c and miss_n < n) then
      c, n = miss_c, miss_n
    end
    out_c[i], out_n[i] = c, n
  end
  return { cost = out_c, neg = out_n }
end

--- hljod: _align_runs, the ranges. `said` has the words of each of the row's speaker runs
--- (_proof_runs) without marks, { words, runs_on } as read_marks gives them with the machine's text
--- kept (a sound, a comment or a pause stands for nothing the machine heard), and `base_text` is the machine's
--- text for the row. Returns { first, end } (0-based, end excluded) for each run, following on each
--- other from 0 to the last word.
local function align_ranges(base_text, said)
  local tokens = py_split(base_text)
  local old = bare_words(base_text)
  local total = #old
  if #said == 1 then
    return { { 0, total } }
  end
  local words = {}
  for number, run in ipairs(said) do
    words[number] = {}
    for index, word in ipairs(run.words) do
      words[number][index] = bare_word(word)
    end
  end

  -- Whether each run, and each of the machine's words, ends a sentence. A pause after the last
  -- word of a run may have replaced the full stop of that very word: `run_stops` has the word.
  local run_ends, run_stops, token_ends = {}, {}, {}
  for number, run in ipairs(said) do
    local last = #run.words
    run_ends[number] = last > 0 and ends_sentence(run.words[last])
    run_stops[number] = run.runs_on[last] and words[number][last] or nil
  end
  for index, token in ipairs(tokens) do
    token_ends[index] = ends_sentence(token)
  end

  --- Discount for a change of speaker before word `index`, after run `before`.
  local function bonus(index, before)
    if index > 0 and index < total and token_ends[index] and (run_ends[before] or run_stops[before] == old[index]) then
      return ALIGN_SENTENCE
    end
    return 0
  end

  local starts = { [0] = 0 }
  for i = 1, total do
    starts[i] = math.huge
  end
  local ends = {}
  for number = 1, #said do
    ends[number] = align_step(starts, total, old, words[number])
    starts = {}
    for i = 0, total do
      starts[i] = ends[number].cost[i] - bonus(i, number)
    end
  end
  local ranges = {}
  local finish = total
  for number = #said, 1, -1 do
    local first = -ends[number].neg[finish]
    ranges[number] = { first, finish }
    finish = first
  end
  return ranges
end

-- ---------------------------------------------------------------------------
-- Keys and notes of the existing corrections.json
-- ---------------------------------------------------------------------------

--- hljod: _segment_key. The corrections key that names `seg` alone, or nil: the time column (MM:SS),
--- else the start to 0.1 s, and to 0.01 or 0.001 s when segments start closer together than that.
local function segment_key(seg, all)
  local key = seg.time
  for decimals = 0, 3 do
    if decimals > 0 then
      -- In whole units, so that 59.96 to 0.1 s is 01:00.0.
      local unit = 10 ^ decimals
      local units = math.floor(round_to(seg.start, decimals) * unit + 0.5)
      local minutes = math.floor(units / (60 * unit))
      local hours = math.floor(minutes / 60)
      units = units - minutes * 60 * unit
      key = string.format("%02d:%02d.%0" .. decimals .. "d", minutes % 60, math.floor(units / unit), units % unit)
      key = hours ~= 0 and string.format("%02d:", hours) .. key or key
    end
    local named = segments_named(all, key)
    if #named == 1 and named[1] == seg then
      return key
    end
  end
  return nil
end

local function nonempty_table(value)
  return type(value) == "table" and next(value) ~= nil
end

local function nonempty_string(value)
  return type(value) == "string" and parser.strip(value) ~= ""
end

local function whole_number(value)
  return type(value) == "number" and value == math.floor(value) and math.abs(value) ~= math.huge
end

--- hljod: normalize_corrections, `_validate_parts_rule` and the check that `parts` stands
--- alone (a note may go with it). The text of the refusal, or nil when the rule is valid.
--- The rest of the file's content is not checked (docs/design.md).
local function parts_problem(key, rule)
  local where = "'parts' for segment '" .. tostring(key) .. "'"
  local parts = type(rule) == "table" and rule.parts or nil
  if parts == nil then
    return nil
  end
  if type(parts) ~= "table" or parts[1] == nil then
    return where .. " must be a non-empty list"
  end
  for field in pairs(rule) do
    if field ~= "parts" and field ~= "note" then
      return "the segment has 'parts', which gives the whole segment, and may have only 'note' besides it"
    end
  end
  local position = 0
  for number, part in ipairs(parts) do
    if type(part) ~= "table" or part[1] ~= nil then
      return where .. " must hold objects with 'speaker', 'words' and 'text'"
    end
    for _, field in ipairs({ "speaker", "words", "text" }) do
      if part[field] == nil then
        return where .. " must hold objects with 'speaker', 'words' and 'text'"
      end
    end
    for field, value in pairs(part) do
      local plain = field == "speaker" or field == "text" or field == "old" or field == "note"
      if not (plain or field == "words" or field == "notes") then
        return where .. " must hold objects with 'speaker', 'words' and 'text'"
      end
      if plain and not nonempty_string(value) then
        return where .. " must hold objects with 'speaker', 'words' and 'text'"
      end
    end
    local words = part.words
    if
      type(words) ~= "table"
      or #words ~= 2
      or not whole_number(words[1])
      or not whole_number(words[2])
      or words[1] ~= position
      or words[2] < words[1]
    then
      return where .. ": 'words' of part " .. number .. " must be [first, end] and start at " .. position
    end
    local missed = words[1] == words[2]
    position = words[2]
    if missed and (part.old ~= nil or part.notes ~= nil) then
      return where .. ": part " .. number .. " has no machine words and cannot have 'old' or 'notes'"
    end
    if part.notes ~= nil then
      local ok = type(part.notes) == "table"
      for _, entry in ipairs(ok and part.notes or {}) do
        local fields = 0
        for field, value in pairs(type(entry) == "table" and entry or {}) do
          fields = fields + 1
          if not ((field == "old" or field == "new" or field == "note") and type(value) == "string") then
            ok = false
          end
        end
        if type(entry) ~= "table" or fields ~= 3 or not nonempty_string(entry.note) then
          ok = false
        end
      end
      if not ok then
        return where .. ": 'notes' of part " .. number .. " must be objects with 'old', 'new' and 'note'"
      end
    end
  end
  if position == 0 then
    return where .. " must have at least one part with machine words"
  end
  return nil
end

--- A rule of the existing corrections.json in one shape: { replace, split, parts, note, merge }.
--- A list is a list of replacements. Content that is not what hljod accepts is left out, as
--- hljod does not read such a file at all.
local function normal_rule(rule)
  local out = { replace = {}, split = {}, parts = {}, merge = false }
  if type(rule) ~= "table" then
    return out
  end
  local own = rule
  if rule[1] ~= nil then
    own = { replace = rule }
  end
  if type(own.note) == "string" and own.note ~= "" then
    out.note = own.note
  end
  out.merge = own.merge == "previous"
  for _, item in ipairs(type(own.replace) == "table" and own.replace or {}) do
    if type(item) == "table" and item[1] ~= nil and type(item[1]) == "string" and type(item[2]) == "string" then
      out.replace[#out.replace + 1] = { old = item[1], new = item[2] }
    elseif type(item) == "table" and type(item.old) == "string" and type(item.new) == "string" then
      out.replace[#out.replace + 1] = {
        old = item.old,
        new = item.new,
        note = nonempty_string(item.note) and item.note or nil,
      }
    end
  end
  for _, entry in ipairs(type(own.split) == "table" and own.split or {}) do
    if type(entry) == "table" and type(entry.text) == "string" then
      out.split[#out.split + 1] = { text = entry.text, note = nonempty_string(entry.note) and entry.note or nil }
    end
  end
  if type(own.parts) == "table" and not parts_problem("", own) then
    out.parts = own.parts
  end
  return out
end

--- Notes an existing corrections rule carries (hljod: the notes a rule whose key
--- names no segment would take with it): the segment's, those of its replacements and
--- sentences, of its parts and of the replacements inside a part.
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
    for _, part in ipairs(type(rule.parts) == "table" and rule.parts or {}) do
      if type(part) == "table" then
        add(part.note)
        for _, entry in ipairs(type(part.notes) == "table" and part.notes or {}) do
          add(type(entry) == "table" and entry.note or nil)
        end
      end
    end
  end
  for _, item in ipairs(type(replace) == "table" and replace or {}) do
    add(type(item) == "table" and item.note or nil)
  end
  return notes
end

-- Every rule a problem can have, and how severe it is: ERROR is what --proof refuses, WARN is what
-- it accepts but reads in another way than was meant, or what keeps the check from running, and INFO
-- is what was not checked. This is the only place that says so: the diagnostics and the wording of
-- the messages go by it.
M.SEVERITY = {
  inline_timestamp = "ERROR",
  inline_label = "ERROR",
  strong_emphasis = "ERROR",
  unknown_label = "ERROR",
  damaged_label = "ERROR",
  malformed_timestamp = "ERROR",
  orphan_line = "ERROR",
  empty_label = "ERROR",
  unmatched_timestamp = "ERROR",
  leading_segment_missing = "ERROR",
  empty_file = "ERROR",
  merged_segment_without_words = "ERROR",
  segments_start_together = "ERROR",
  text_added_to_empty = "ERROR",
  ambiguous_key = "ERROR",
  corrections_invalid_parts = "ERROR",
  corrections_global_insert = "ERROR",
  corrections_ambiguous_key = "ERROR",
  corrections_merge_without_start = "ERROR",
  corrections_stale_parts = "ERROR",
  corrections_orphan_note = "ERROR",
  corrections_orphan_insert_note = "ERROR",
  corrections_orphan_part_note = "ERROR",
  corrections_unknown_speaker = "ERROR",
  -- Not of save_problems: what the reader leaves out of the subtitles though hljod accepts it, and
  -- what could not be checked (M.unchecked and subs.lua).
  skipped_label = "WARN",
  corrections_unreadable = "WARN",
  check_failed = "WARN",
  row_not_checked = "INFO",
  notes_not_checked = "INFO",
}

function M.severity(rule)
  return M.SEVERITY[rule] or "ERROR"
end

-- Rules whose line is already reported by unparsed_lines (the categories map to
-- its orphan, malformed and empty entries); they are not reported twice.
local UNPARSED_CATEGORY = { orphan = true, malformed = true, empty = true }

--- hljod: corrections_from_proof, an existing corrections file with `global` rules
--- or an `insert` with times. An untimed insert is replaced by the file and may stay.
local function refused_by_proof(corrections)
  if nonempty_table(corrections.global) then
    return true
  end
  local insert = corrections.insert
  if not nonempty_table(insert) then
    return false
  end
  if insert[1] == nil then
    return true
  end
  for _, entry in ipairs(insert) do
    if not (type(entry) == "table" and entry.untimed == true and entry.start == nil and entry["end"] == nil) then
      return true
    end
  end
  return false
end

--- hljod: _stale_parts. What in an existing `parts` rule does not agree with the machine's
--- words (of the segment and the segments merged into it), as texts.
local function stale_parts(parts, machine_words)
  local last = parts[#parts].words[2]
  if last ~= #machine_words then
    return { "'parts' counts " .. last .. " words but the transcript has " .. #machine_words }
  end
  local problems = {}
  for _, part in ipairs(parts) do
    local first, finish = part.words[1], part.words[2]
    if first < finish then
      local heard = table.concat(machine_words, " ", first + 1, finish)
      local expected = table.concat(py_split(part.old or part.text), " ")
      if expected ~= heard then
        problems[#problems + 1] = "words " .. first .. "-" .. finish .. " are '" .. heard .. "' in the transcript"
      end
    end
  end
  return problems
end

-- ---------------------------------------------------------------------------
-- hljod: _carry_placed_notes. Notes of the existing corrections.json on a part, a sentence
-- or a missed reply are moved onto the rows of the file, so that each stays with its words.
-- The question is where the note's own text stands now: a note needs its own text, word for
-- word, at a place that stands for the same machine words; a missed reply must still be a
-- whole turn at the same place. What has no place makes the run stop.
-- ---------------------------------------------------------------------------

--- difflib's get_opcodes() as { i1, i2, j1, j2 } (0-based, the end excluded), the equal
--- stretches and the changed ones alike.
local function diff_pieces(a, b)
  local blocks = matching_blocks(a, b)
  table.sort(blocks, function(x, y)
    if x[1] ~= y[1] then
      return x[1] < y[1]
    end
    return x[2] < y[2]
  end)
  local pieces, i, j = {}, 0, 0
  for _, block in ipairs(blocks) do
    if i < block[1] or j < block[2] then
      pieces[#pieces + 1] = { i, block[1], j, block[2] }
    end
    if block[3] > 0 then
      pieces[#pieces + 1] = { block[1], block[1] + block[3], block[2], block[2] + block[3] }
    end
    i, j = block[1] + block[3], block[2] + block[3]
  end
  if i < #a or j < #b then
    pieces[#pieces + 1] = { i, #a, j, #b }
  end
  return pieces
end

--- hljod: _cut_positions. Where the positions `cuts` between the words of `words` fall in the
--- word list `other`; the two are versions of one text. A cut between two equal words keeps
--- its place, one inside a changed stretch falls in proportion to its length.
local function cut_positions(words, other, cuts)
  local bare, bare_other = {}, {}
  for index, word in ipairs(words) do
    bare[index] = bare_word(word)
  end
  for index, word in ipairs(other) do
    bare_other[index] = bare_word(word)
  end
  local pieces = diff_pieces(bare, bare_other)
  spend(#words + #other + #cuts * #pieces)
  local positions = {}
  for index, cut in ipairs(cuts) do
    local position = #other
    for _, piece in ipairs(pieces) do
      if piece[1] <= cut and cut < piece[2] then
        position = piece[3] + py_round((cut - piece[1]) * (piece[4] - piece[3]) / (piece[2] - piece[1]))
        break
      end
    end
    positions[index] = position
  end
  return positions
end

--- hljod: _run_places. Positions in `machine` for the `cuts` in a run's `words`, which stand
--- for `span`. Every stretch between two cuts gets at least one machine word, as long as there
--- are enough: one without any would be read as a reply the machine missed.
local function run_places(words, machine, span, cuts)
  local first, finish = span[1], span[2]
  spend(math.max(0, finish - first) + #cuts + #words)
  local slice = {}
  for index = first + 1, finish do
    slice[#slice + 1] = machine[index]
  end
  local inner = cut_positions(words, slice, cuts)
  local places = { first }
  for index = 2, #inner - 1 do
    places[#places + 1] = first + inner[index]
  end
  places[#places + 1] = finish
  if finish - first >= #cuts - 1 then
    for index = 2, #places - 1 do
      local latest = finish - (#places - index)
      places[index] = math.min(math.max(places[index], places[index - 1] + 1), latest)
    end
  end
  return places
end

--- hljod: _shared_span. How far two ranges of machine words agree; 0 when they have nothing in
--- common. Two missed replies agree when they stand at the same place; a missed reply and words
--- the machine heard never agree.
local function shared_span(old, new)
  if old[1] == old[2] or new[1] == new[2] then
    return old[1] == new[1] and old[2] == new[2] and 1 or 0
  end
  return math.max(0, math.min(old[2], new[2]) - math.max(old[1], new[1]))
end

--- hljod: _note_stretch. Gives words [start, finish) of a run a part of their own with `note`,
--- if possible: the stretch, and what is left of the run on each side, must each stand for some
--- of the machine's words, so a missed reply can only be noted whole. A stretch may not cut
--- through one that already has a note. Returns true when done.
local function note_stretch(row, run, start, finish, note)
  local length = #py_split(row.runs[run].text)
  for _, entry in ipairs(row.noted) do
    if entry.run == run then
      if entry.first == start and entry.finish == finish then
        entry.note = entry.note .. "; " .. note
        return true
      end
      if entry.first < finish and start < entry.finish then
        return false
      end
    end
  end
  local edges = { [0] = true, [length] = true, [start] = true, [finish] = true }
  for _, entry in ipairs(row.noted) do
    if entry.run == run then
      edges[entry.first], edges[entry.finish] = true, true
    end
  end
  local stretches = -1
  for _ in pairs(edges) do
    stretches = stretches + 1
  end
  local range = row.ranges[run] or { 0, 0 }
  if stretches > math.max(1, range[2] - range[1]) then
    return false
  end
  row.noted[#row.noted + 1] = { run = run, first = start, finish = finish, note = note }
  return true
end

--- The text an earlier corrections file gave one segment (the machine's text of the segment
--- and those merged into it), and the notes in it: hljod: _old_layout. `rules` are the file's
--- normalised rules for the segment, `inserts` its untimed replies. Returns the words of the
--- result in order, replies included; the items (a noted part, a noted sentence or a missed
--- reply, with its place `at` in those words, its `span` in the machine's words and its note;
--- a missed reply without a note is listed so that an equal one cannot take its place); and
--- the notes the earlier rules did not place themselves.
local function old_layout(rules, inserts, machine_text, where)
  local machine = py_split(machine_text)
  local tokens, items, lost = {}, {}, {}
  local function add(text, span, note)
    local words = py_split(text)
    if note or span[1] == span[2] then
      local start = #tokens
      items[#items + 1] = { at = { start, start + #words }, span = span, note = note, where = where }
    end
    for _, word in ipairs(words) do
      tokens[#tokens + 1] = word
    end
  end
  local parts
  for _, rule in ipairs(rules) do
    if #rule.parts > 0 then
      parts = rule.parts
      break
    end
  end
  if parts then
    for _, part in ipairs(parts) do
      add(part.text, { part.words[1], part.words[2] }, part.note)
    end
  else
    local corrected = machine_text
    for _, rule in ipairs(rules) do
      for _, change in ipairs(rule.replace) do
        spend(math.floor(#corrected / 8) + 1)
        local out, from = {}, 1
        while change.old ~= "" do
          local at = corrected:find(change.old, from, true)
          if not at then
            break
          end
          out[#out + 1] = corrected:sub(from, at - 1)
          out[#out + 1] = change.new
          from = at + #change.old
        end
        out[#out + 1] = corrected:sub(from)
        corrected = table.concat(out)
      end
    end
    tokens = py_split(corrected)
    spend(#tokens)
    local sentences = group_sentences(tokens)
    local ends, total = {}, 0
    for index, sentence in ipairs(sentences) do
      total = total + #sentence
      ends[index] = total
    end
    for _, rule in ipairs(rules) do
      for _, entry in ipairs(rule.split) do
        if entry.note then
          local wanted = py_split(entry.text)
          local found = {}
          spend(#tokens + #sentences)
          for index, sentence in ipairs(sentences) do
            if table.concat(sentence, " ") == table.concat(wanted, " ") and #sentence == #wanted then
              found[#found + 1] = ends[index]
            end
          end
          if #found ~= 1 then
            lost[#lost + 1] = { kind = "text", where = where, text = table.concat(wanted, " "), note = entry.note }
          else
            local at = { found[1] - #wanted, found[1] }
            local cut = cut_positions(tokens, machine, at)
            local span = { cut[1], cut[2] }
            if cut[1] >= cut[2] then
              span = { math.max(0, cut[1] - 1), math.min(#machine, cut[2] + 1) }
            end
            items[#items + 1] = { at = at, span = span, note = entry.note, where = where }
          end
        end
      end
    end
  end
  for _, entry in ipairs(inserts) do
    add(entry.text, { #machine, #machine }, entry.note)
  end
  return tokens, items, lost
end

--- hljod: _place_notes. Gives each noted item of the earlier text (old_layout) its place in
--- `rows`. When the text is unchanged every item stays where it is, whoever the file now says
--- spoke it. Otherwise a note needs its own text, word for word but for marks on the words
--- (_unmarked_word), at a place that stands for the same machine words. A missed reply must still
--- be a whole turn at the same place between them: its words inside a longer turn may be somebody
--- else's. The same text anywhere else is something else. Among equally good places the one a
--- comparison of the two texts leads to is taken. Returns the notes without a place.
local function place_notes(tokens, items, rows, word_offset)
  local words, plain_words, units = {}, {}, {}
  for _, row in ipairs(rows) do
    for _, kind in ipairs({ "run", "reply" }) do
      for number, run in ipairs(kind == "run" and row.runs or row.replies) do
        local said, plain = py_split(run.text), {}
        units[#units + 1] = { row = row, kind = kind, number = number, start = #words, said = said, plain = plain }
        for index, word in ipairs(said) do
          plain[index] = unmarked_word(word)
          words[#words + 1] = word
          plain_words[#plain_words + 1] = plain[index]
        end
      end
    end
  end
  spend(#words + #tokens)
  local plain_tokens = {}
  local unchanged = #tokens == #words
  for index, word in ipairs(tokens) do
    plain_tokens[index] = unmarked_word(word)
    unchanged = unchanged and plain_words[index] == plain_tokens[index]
  end
  local cuts = {}
  for _, item in ipairs(items) do
    cuts[#cuts + 1] = item.at[1]
    cuts[#cuts + 1] = item.at[2]
  end
  local led = cut_positions(tokens, words, cuts)

  local machine_of = {}
  -- The words of each item without marks, and its text as written, built once.
  local wanted_of, texts, item_words = {}, {}, 0
  for index, item in ipairs(items) do
    local wanted = {}
    for position = item.at[1] + 1, item.at[2] do
      wanted[#wanted + 1] = plain_tokens[position]
    end
    wanted_of[index] = wanted
    texts[index] = table.concat(tokens, " ", item.at[1] + 1, item.at[2])
    item_words = item_words + #wanted
  end
  spend(item_words + #items)

  --- Where the words `wanted` (without marks) stand at word `a` of `unit` and how far that agrees
  --- with `span` (the machine's words the item stood for), or nil when they do not stand there as
  --- the item needs. With `target` (the text is unchanged) only the place the item had counts.
  local function consider(unit, a, wanted, missed, span, target)
    local row, said = unit.row, unit.said
    local b = a + #wanted
    local place = { unit.start + a, unit.start + b }
    local whole = unit.kind == "reply" or (missed and not unchanged)
    for index = 1, #wanted do
      if unit.plain[a + index] ~= wanted[index] then
        return nil
      end
    end
    if whole and #said ~= #wanted then
      return nil
    end
    local agreement
    if unchanged then
      agreement = place[1] == target[1] and place[2] == target[2] and 1 or 0
    else
      local machine = machine_of[row]
      if not machine then
        machine = py_split(row.base)
        machine_of[row] = machine
      end
      local edges = {}
      local seen = {}
      for _, edge in ipairs({ 0, a, b, #said }) do
        if not seen[edge] then
          seen[edge] = true
          edges[#edges + 1] = edge
        end
      end
      table.sort(edges)
      local range = unit.kind == "run" and (row.ranges[unit.number] or { 0, 0 }) or { #machine, #machine }
      local at = run_places(said, machine, range, edges)
      local function index_of(edge)
        for index, value in ipairs(edges) do
          if value == edge then
            return index
          end
        end
      end
      local row_start = word_offset[row.seg]
      agreement = shared_span(span, { at[index_of(a)] + row_start, at[index_of(b)] + row_start })
    end
    if agreement == 0 then
      return nil
    end
    return { agreement = agreement, place = place, row = row, kind = unit.kind, number = unit.number, a = a, b = b }
  end

  local function with_places(list)
    list.at = {}
    for _, found in ipairs(list) do
      -- Two places are the same only for a text without words; the first of them counts.
      local key = found.place[1] .. ":" .. found.place[2]
      list.at[key] = list.at[key] or found
    end
    return list
  end

  -- The places a text may take, for every item with the same text and the same machine words
  -- once: they do not depend on the item, only on those two. Best agreement first, then in the
  -- order of the words.
  local by_text = {}
  local function places_of(index)
    local item, wanted = items[index], wanted_of[index]
    local missed = item.span[1] == item.span[2]
    local target = { led[2 * index - 1], led[2 * index] }
    if unchanged then
      -- Only the place the item had: found by position, not by going through every word.
      local list = {}
      local low, high = 1, #units + 1
      while low < high do
        local middle = math.floor((low + high) / 2)
        if units[middle].start + #units[middle].said >= target[1] then
          high = middle
        else
          low = middle + 1
        end
      end
      for at = low, #units do
        local unit = units[at]
        if unit.start > target[1] then
          break
        end
        local a = target[1] - unit.start
        if a >= 0 and a <= #unit.said - #wanted then
          list[#list + 1] = consider(unit, a, wanted, missed, item.span, target)
        end
      end
      spend(#list + 2)
      return with_places(list)
    end
    local key = texts[index] .. "\0" .. item.span[1] .. ":" .. item.span[2]
    local list = by_text[key]
    if not list then
      list = {}
      for _, unit in ipairs(units) do
        spend(math.max(0, #unit.said - #wanted) + 2)
        for a = 0, #unit.said - #wanted do
          list[#list + 1] = consider(unit, a, wanted, missed, item.span, target)
        end
      end
      for order, found in ipairs(list) do
        found.order = order
      end
      table.sort(list, function(x, y)
        if x.agreement ~= y.agreement then
          return x.agreement > y.agreement
        end
        return x.order < y.order
      end)
      by_text[key] = with_places(list)
    end
    return list
  end

  -- Of equal replies at one place, some are gone: nobody can tell which. How many there are of
  -- each text and place, counted once.
  local same_reply = {}
  for index, item in ipairs(items) do
    if item.span[1] == item.span[2] then
      local key = texts[index] .. "\0" .. item.span[1]
      same_reply[key] = (same_reply[key] or 0) + 1
    end
  end

  local taken, dropped = {}, {}
  for index, item in ipairs(items) do
    local missed = item.span[1] == item.span[2]
    local list = places_of(index)
    local equal = missed and same_reply[texts[index] .. "\0" .. item.span[1]] or 0
    local placed = false
    if not (equal > #list and not unchanged) then
      local function try(candidate)
        local key = candidate.place[1] .. ":" .. candidate.place[2]
        if taken[key] then
          return false
        end
        local ok = true
        if item.note == nil then
          ok = true
        elseif candidate.kind == "reply" then
          candidate.row.reply_notes[candidate.number] = item.note
        else
          local a, b = candidate.a, candidate.b
          if missed then
            -- Joined to the line beside it, the reply still has no machine words of its
            -- own, so it cannot be a part: the note covers the whole run.
            a, b = 0, #py_split(candidate.row.runs[candidate.number].text)
          end
          ok = note_stretch(candidate.row, candidate.number, a, b, item.note)
        end
        if ok then
          taken[key] = true
          placed = true
          return true
        end
        return false
      end
      -- The place the item had comes first among those that agree as well.
      local front = list.at[led[2 * index - 1] .. ":" .. led[2 * index]]
      local yielded, visits = false, 0
      for _, candidate in ipairs(list) do
        visits = visits + 1
        if front and not yielded and candidate.agreement <= front.agreement then
          yielded = true
          if try(front) then
            break
          end
        end
        if candidate ~= front and try(candidate) then
          break
        end
      end
      spend(visits)
    end
    if not placed and item.note then
      dropped[#dropped + 1] =
        { kind = missed and "reply" or "text", where = item.where, text = texts[index], note = item.note }
    end
  end
  return dropped
end

--- The machine's text for a row: the texts of the segments joined, as _merge_into joins them.
local function joined_text(group)
  local texts = {}
  for _, seg in ipairs(group) do
    if seg.text ~= "" then
      texts[#texts + 1] = seg.text
    end
  end
  return table.concat(texts, " ")
end

--- hljod: _merge_groups. The segments each segment shares a row with under the existing
--- file's merges: { [segment] = list of the head and the segments merged into it }.
local function merge_groups(speech, rules)
  local merged = {}
  for key, rule in pairs(rules) do
    if rule.merge then
      local named = segments_named(speech, key)
      if #named == 1 then
        merged[named[1]] = true
      end
    end
  end
  local groups, current = {}, nil
  for index, seg in ipairs(speech) do
    if index == 1 or not merged[seg] then
      current = { seg }
    else
      current[#current + 1] = seg
    end
    groups[seg] = current
  end
  return groups
end

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do
    if type(key) == "string" then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  return keys
end

--- hljod: corrections_from_proof, the untimed inserts of the existing file as
--- { after, text, note }: only well-formed ones count.
local function existing_inserts(corrections)
  local inserts = {}
  for _, entry in ipairs(type(corrections.insert) == "table" and corrections.insert or {}) do
    if type(entry) == "table" and type(entry.after) == "string" and type(entry.text) == "string" then
      inserts[#inserts + 1] = {
        after = entry.after,
        text = table.concat(py_split(entry.text), " "),
        note = nonempty_string(entry.note) and entry.note or nil,
      }
    end
  end
  return inserts
end

--- hljod: _carry_placed_notes. Moves every note on a part, a sentence or a missed reply of the
--- existing file onto `rows`, in place (`noted`, `reply_notes`), and returns the notes that have
--- no place. `rules` are the existing file's normalised rules by key. Segments that belong
--- together in the existing file or in the new one are handled in one go, so two notes never take
--- the same place.
local function carry_placed_notes(corrections, rules, speech, rows, word_offset, old_groups)
  local row_of = {}
  for _, row in ipairs(rows) do
    for _, member in ipairs(row.group) do
      row_of[member] = row
    end
  end
  local sections = {}
  for _, seg in ipairs(speech) do
    local row = row_of[seg]
    local starts_row = row == nil or row.seg == seg
    if old_groups[seg][1] == seg and starts_row or #sections == 0 then
      sections[#sections + 1] = {}
    end
    local section = sections[#sections]
    section[#section + 1] = seg
  end
  local keys = sorted_keys(rules)
  local inserts = existing_inserts(corrections)
  local dropped = {}
  -- Which keys and which untimed replies name each segment: found once from the index of the
  -- keys, not by going through every key and reply for every segment.
  local keys_of, inserts_of = {}, {}
  for _, key in ipairs(keys) do
    for _, seg in ipairs(segments_named(speech, key)) do
      keys_of[seg] = keys_of[seg] or {}
      table.insert(keys_of[seg], key)
    end
  end
  for index, entry in ipairs(inserts) do
    for _, seg in ipairs(segments_named(speech, entry.after)) do
      inserts_of[seg] = inserts_of[seg] or {}
      table.insert(inserts_of[seg], index)
    end
  end
  local claimed = {}
  for _, section in ipairs(sections) do
    local tokens, items = {}, {}
    for _, seg in ipairs(section) do
      local group = old_groups[seg]
      if group[1] == seg then
        local own, named = {}, {}
        local named_keys, own_index, seen_key, seen_insert = {}, {}, {}, {}
        for _, member in ipairs(group) do
          for _, key in ipairs(keys_of[member] or {}) do
            if not seen_key[key] then
              seen_key[key] = true
              named_keys[#named_keys + 1] = key
            end
          end
          for _, index in ipairs(inserts_of[member] or {}) do
            if not seen_insert[index] then
              seen_insert[index] = true
              own_index[#own_index + 1] = index
            end
          end
        end
        table.sort(named_keys)
        table.sort(own_index)
        for _, key in ipairs(named_keys) do
          named[#named + 1] = rules[key]
        end
        for _, index in ipairs(own_index) do
          own[#own + 1] = inserts[index]
          claimed[inserts[index]] = true
        end
        local words, found, lost = old_layout(named, own, joined_text(group), seg.time)
        for _, entry in ipairs(lost) do
          dropped[#dropped + 1] = entry
        end
        local first = word_offset[seg]
        for _, item in ipairs(found) do
          item.at = { #tokens + item.at[1], #tokens + item.at[2] }
          item.span = { first + item.span[1], first + item.span[2] }
          items[#items + 1] = item
        end
        for _, word in ipairs(words) do
          tokens[#tokens + 1] = word
        end
      end
    end
    local noted = false
    for _, item in ipairs(items) do
      noted = noted or item.note ~= nil
    end
    if noted then
      local section_rows, seen = {}, {}
      for _, seg in ipairs(section) do
        local row = row_of[seg]
        if row and not seen[row] then
          seen[row] = true
          section_rows[#section_rows + 1] = row
        end
      end
      for _, entry in ipairs(place_notes(tokens, items, section_rows, word_offset)) do
        dropped[#dropped + 1] = entry
      end
    end
  end
  for _, entry in ipairs(inserts) do
    if entry.note and not claimed[entry] then
      dropped[#dropped + 1] = { kind = "reply", where = entry.after, text = entry.text, note = entry.note }
    end
  end
  return dropped
end

--- hljod: _row_rules, up to the first check that fails. A text cannot be added to a segment
--- that has none, and every segment that gets a rule (the row's own, each segment merged into
--- it, and the last segment of the row when a missed reply follows it) needs a key that names it
--- alone (_segment_key). The row's own rule is `parts` when it has several speaker runs or a
--- note of the existing file on a part, otherwise a speaker or word change. Returns a problem or
--- nil.
local function row_problem(row, machine)
  local base_words = py_split(row.base)
  if #base_words == 0 and row.new_text ~= "" then
    -- hljod: _row_rules, text added to a segment that has none (the replies below it are not, hljod#40).
    return { lnum = row.lnum, rule = "text_added_to_empty" }
  end
  local keyed = {}
  local changed = #row.runs > 1
    or #row.noted > 0
    or row.speaker ~= row.seg.speaker
    or table.concat(base_words, " ") ~= table.concat(py_split(row.new_text), " ")
  if changed then
    keyed[#keyed + 1] = { seg = row.seg, kind = "edit" }
  end
  for index = 2, #row.group do
    keyed[#keyed + 1] = { seg = row.group[index], kind = "merged" }
  end
  if #row.replies > 0 then
    keyed[#keyed + 1] = { seg = row.group[#row.group], kind = "insert" }
  end
  for _, entry in ipairs(keyed) do
    if not segment_key(entry.seg, machine) then
      return { lnum = row.lnum, rule = "ambiguous_key", at = entry.seg.time, kind = entry.kind }
    end
  end
  return nil
end

--- What a matched line needs before it is judged: the machine segments it covers, the speaker runs
--- of the file (cut into the runs that have machine words and the replies after them, _align_runs),
--- the text, and two sizes in units. `cells` is the alignment table (the machine's words times the
--- words of the file's row without marks, one a cell; a run of nothing but marks still takes a
--- pass over the machine's words, so it counts as one), which is built only for a row with more
--- than one run; it is charged when the row starts. `size` is what the rows are put in order by:
--- the cells of the table, and for a row of one run that has merged segments the same product,
--- which is the one pass of the word diff (the diff is charged by its steps as it goes, not up
--- front); a row of one segment and one run needs neither and is 0. Every row is sized before the
--- first is judged, whatever is left of the limit; the caller charges the marks read for it.
local function plan_row(proof, seg, merged)
  local speaker = proof.parts[1].speaker ~= "" and proof.parts[1].speaker or seg.speaker
  local group = { seg }
  for _, member in ipairs(merged) do
    group[#group + 1] = member
  end
  local base = joined_text(group)
  local base_words = #py_split(base)
  local all_runs = proof_runs(proof, speaker, base_words == 0)
  local row_words, said = 0, {}
  if #all_runs > 1 then
    local keep = machine_signs(base)
    for number, run in ipairs(all_runs) do
      local words, runs_on = read_marks(run.text, keep)
      said[number] = { words = words, runs_on = runs_on }
      row_words = row_words + math.max(1, #words)
    end
  else
    said[1] = { words = {}, runs_on = {} } -- not looked at: one run has all the machine's words
    row_words = #group > 1 and #py_split(all_runs[1].text) or 0
  end
  local size = base_words * row_words
  return {
    cells = #all_runs > 1 and size or 0,
    said = said,
    proof = proof,
    seg = seg,
    group = group,
    base = base,
    all_runs = all_runs,
    base_words = base_words,
    size = size,
  }
end

--- The row of a planned line (see plan_row), judged: the alignment of the file's words with the
--- machine's, then, for merged segments, the word diff that says which of them keep none of their
--- words. Returns the row and the time columns of the merged segments that keep none, or nil when
--- the row is too much work to judge in time (see work_limit): nothing of it is kept then.
--- The table is charged by its cells when the row starts, and only when it is built (more than one
--- run), so a row of one run that has merged segments pays for its diff steps and nothing else;
--- the diff is charged by its steps (matching_blocks), since what it does depends on the words.
local function prepare_row(plan)
  local proof, seg, group = plan.proof, plan.seg, plan.group
  local base, all_runs, base_words = plan.base, plan.all_runs, plan.base_words
  -- Without machine words only the timestamped line is the segment; the rest are replies (hljod#40).
  local ranges, heard = {}, 1
  if plan.size > 0 and work_left < 0 then
    return nil
  end
  if plan.cells > work_left then
    return nil
  end
  work_left = work_left - plan.cells
  if base_words > 0 then
    local ok, aligned = pcall(align_ranges, base, plan.said)
    if not ok then
      if aligned == OVER_LIMIT then
        return nil
      end
      error(aligned, 0)
    end
    ranges = aligned
    local last = 0
    for index, range in ipairs(ranges) do
      if range[1] < range[2] then
        last = index
      end
    end
    -- What follows the last run with machine words is said after the segment.
    heard = last > 0 and last or #all_runs
  end
  local runs, replies, texts, kept = {}, {}, {}, {}
  for index, run in ipairs(all_runs) do
    if index <= heard then
      runs[#runs + 1] = run
      kept[#kept + 1] = ranges[index]
      if run.text ~= "" then
        texts[#texts + 1] = run.text
      end
    else
      replies[#replies + 1] = run
    end
  end
  local row = {
    lnum = proof.lnum,
    seg = seg,
    group = group,
    base = base,
    all_runs = all_runs,
    runs = runs,
    replies = replies,
    ranges = kept,
    new_text = table.concat(texts, " "),
    speaker = runs[1].speaker,
    noted = {},
    reply_notes = {},
  }
  local ok, missing = pcall(deleted_members, row)
  if not ok then
    if missing == OVER_LIMIT then
      return nil
    end
    error(missing, 0)
  end
  return row, missing
end

--- The words of `machine_texts` (the segments of one row) that each of `run_texts` stands for, and
--- the numbers of the segments after the first that keep none of their words in `new_text`, for
--- scripts/crosscheck-proof.py --marks. Not counted against the work limit.
function M.row_reading(machine_texts, run_texts, new_text)
  local group = {}
  for index, text in ipairs(machine_texts) do
    group[index] = { text = text, time = index, start = index }
  end
  local base = joined_text(group)
  local keep, said = machine_signs(base), {}
  for index, text in ipairs(run_texts) do
    local words, runs_on = read_marks(text, keep)
    said[index] = { words = words, runs_on = runs_on }
  end
  local saved = work_left
  work_left = math.huge
  local ranges = align_ranges(base, said)
  local missing = {}
  for _, gone in ipairs(deleted_members({ group = group, seg = group[1], new_text = new_text })) do
    missing[#missing + 1] = gone.at
  end
  work_left = saved
  return ranges, missing
end

--- The time in seconds between the word before a place in a line of the file and the word after it,
--- for the key that puts a pause in. `prefix` is the text of line `lnum` (after the timestamp and
--- the label) up to the place; `ctx` is as for save_problems. The line is paired with its row of
--- the machine's segments as the save check pairs it (match_with_offset, the offset of a clip file
--- and the merged segments), the file's words (marks taken away, as read_marks reads them) are
--- laid against the machine's words with the word diff of the compare (matching_blocks), and the
--- gap is the machine's own when the words on both sides of the place are in one block of that
--- diff: then they are two words that follow each other in one machine segment, whatever was
--- changed around them. Where repeated words let the two stand elsewhere as well, with as many
--- words around them matching and another gap, it is not measured. Returns the gap, or nil and the
--- reason it was not measured.
function M.gap_before(lines, lnum, prefix, ctx)
  local machine = ctx and ctx.segments
  if not machine then
    return nil, "there is no machine transcript"
  end
  local saved = work_left
  work_left = math.huge
  local ok, gap, reason = pcall(function()
    local proofs = parse_proof(lines, M.known_labels(machine, ctx.corrections), true)
    local pending = {}
    for _, seg in ipairs(machine) do
      if seg.start ~= nil then
        pending[#pending + 1] = seg
      end
    end
    local triples, _, usable = match_with_offset(proofs, pending)
    local triple
    ---@cast usable -nil  (given whenever triples is not)
    for _, candidate in ipairs(triples or usable) do
      for _, part in ipairs(candidate.proof.parts) do
        if part.lnum == lnum then
          triple = candidate
        end
      end
    end
    if not triple or triple.proof.broken then
      return nil, "the line matches no segment of the machine transcript"
    end
    local proof, group = triple.proof, { triple.seg }
    for _, member in ipairs(triple.merged) do
      group[#group + 1] = member
    end
    local base = joined_text(group)
    local speaker = proof.parts[1].speaker ~= "" and proof.parts[1].speaker or triple.seg.speaker
    local runs = proof_runs(proof, speaker)
    -- The parts as the runs are made of them, to know which words stand before the place.
    local groups = {}
    for _, part in ipairs(proof.parts) do
      local who = part.speaker ~= "" and part.speaker or speaker
      local last = groups[#groups]
      if last and last.who == who then
        last.parts[#last.parts + 1] = part
      else
        groups[#groups + 1] = { who = who, parts = { part } }
      end
    end
    if #groups ~= #runs then
      return nil, "the line is in a row that is read in another way than it is written"
    end
    local keep = machine_signs(base)
    local typed, before = {}, nil
    for number, run in ipairs(runs) do
      local words = read_marks(run.text, keep)
      local first = #typed
      for _, word in ipairs(words) do
        typed[#typed + 1] = word
      end
      local texts = {}
      for _, part in ipairs(groups[number].parts) do
        if part.lnum == lnum then
          texts[#texts + 1] = prefix
          local ahead = read_marks(table.concat(py_split(table.concat(texts, " ")), " "), keep)
          for index, word in ipairs(ahead) do
            if words[index] == nil or bare_word(words[index]) ~= bare_word(word) then
              return nil, "the words before the place are not read as the line reads them"
            end
          end
          before = first + #ahead
          break
        end
        texts[#texts + 1] = part.text
      end
    end
    if not before or before < 1 or before >= #typed then
      return nil, "there is no word on one side of the place"
    end
    local said, heard = {}, bare_words(base)
    for index, word in ipairs(typed) do
      said[index] = bare_word(word)
    end
    -- The machine's gap after its word `at` (0-based in the group), or nil and why there is none.
    local function gap_at(at)
      local offset = 0
      for _, seg in ipairs(group) do
        local count = #py_split(seg.text)
        if at < offset + count then
          if at + 1 >= offset + count then
            return nil, "the words are in two segments of the machine transcript"
          end
          if not seg.gaps then
            return nil, "the machine transcript has no word times for this segment"
          end
          local between = seg.gaps[at - offset + 1]
          if between == false or between == nil then
            return nil, "a word time is missing"
          end
          return between
        end
        offset = offset + count
      end
    end
    local function half_seconds(seconds)
      return math.floor((seconds + 1e-6) / 0.5)
    end
    for _, block in ipairs(matching_blocks(said, heard)) do
      local first, second, size = block[1], block[2], block[3]
      if first <= before - 1 and before < first + size then
        local at = second + (before - 1 - first) -- 0-based place in the machine's words
        local measured, why = gap_at(at)
        if measured then
          for _, other in ipairs(other_places(said, heard, before, at + 1)) do
            local elsewhere = gap_at(other - 1)
            if not elsewhere or half_seconds(elsewhere) ~= half_seconds(measured) then
              return nil, "the words are repeated and could be others of the machine's"
            end
          end
        end
        return measured, why
      end
    end
    return nil, "the words around the place are not certainly the machine's"
  end)
  work_left = saved
  if not ok then
    return nil, "the line could not be matched (" .. tostring(gap) .. ")"
  end
  return gap, reason
end

--- Problems the conversion `transcript2pandoc.py --proof` would refuse, for
--- proofreading lines and, when known, the machine transcript and the corrections
--- file. ctx = { segments = machine_segments(...) or nil, corrections = decoded
--- corrections.json or nil, include_reported = true to keep what unparsed_lines reports (those
--- have `reported` set) }. An entry may have a `range`; see problem_range.
--- Returns a list of { lnum, rule, ... } sorted by line; without ctx.segments only the
--- lines that cannot be read are checked, since everything else needs the machine's text.
---
--- The checks run as in hljod, which reports everything it finds in one run: the lines
--- that cannot be read, the timestamps that match nothing and the problems of each
--- row. It does not judge a row with a line that cannot be read, the row above a line
--- that matched nothing, or anything at all when the file's first line cannot be read.
--- What needs the final result of the whole file (the notes carried over from the
--- existing corrections.json) is checked only when nothing else was found.
function M.save_problems(lines, ctx)
  ctx = ctx or {}
  for key in pairs(key_cache) do
    key_cache[key] = nil
  end
  name_index = {}
  for _, cache in ipairs({ bare_cache, char_info_cache, change_cost_cache }) do
    for key in pairs(cache) do
      cache[key] = nil
    end
  end
  work_left = M.work_limit
  M.last_run = { rows = 0, skipped = 0, work = 0, notes_left_out = false, left_out = {} }
  local machine = ctx.segments
  local corrections = type(ctx.corrections) == "table" and ctx.corrections or nil
  local found = {}
  local rows = {} -- the rows of the file that were judged and have no word-less merged segment
  local labels = {} -- the speaker labels of the segments the file leaves, for corrections.speakers
  local judged_all = true

  -- Speaker labels the conversion accepts: the transcript's and the corrections
  -- file's, plus SPEAKER_00-style ones. Without machine data this is a lower bound:
  -- the file's own labels are not added, since a word before a colon on a timestamped
  -- line may be text that hljod reads another way.
  local known = M.known_labels(machine, corrections)

  -- hljod: normalize_corrections, read before anything else.
  local segment_rules = corrections and type(corrections.segments) == "table" and corrections.segments or {}
  local keys = sorted_keys(segment_rules)
  for _, key in ipairs(keys) do
    local problem = parts_problem(key, segment_rules[key])
    if problem then
      found[#found + 1] = { rule = "corrections_invalid_parts", key = key, detail = problem }
    end
  end

  if corrections and refused_by_proof(corrections) then
    found[#found + 1] = { rule = "corrections_global_insert" }
  end

  local proofs, unreadable = parse_proof(lines, known, machine ~= nil)
  if #unreadable > 0 then
    local reported = {}
    for _, entry in ipairs(parser.unparsed_lines(lines, known)) do
      reported[entry.lnum] = true
    end
    for _, problem in ipairs(unreadable) do
      problem.reported = UNPARSED_CATEGORY[problem.category] and reported[problem.lnum] or nil
      if ctx.include_reported or not problem.reported then
        found[#found + 1] = problem
      end
    end
  end

  -- hljod: corrections_from_proof. A file that starts with a line that cannot be
  -- read has neither a first segment nor a time offset, so nothing else is judged.
  local first_line
  for lnum, raw in ipairs(lines) do
    if parser.strip(raw) ~= "" then
      first_line = lnum
      break
    end
  end
  local started = #unreadable == 0 or (#proofs > 0 and proofs[1].lnum == first_line)

  local orphans = {}
  local dropped = {}
  if not machine then
    -- No segment to compare with, and no transcript is known to begin a segment so.
    vim.list_extend(found, damage_by_hand(proofs, {}))
  end
  if machine and started then
    local pending = {}
    for _, seg in ipairs(machine) do
      if seg.start ~= nil then
        pending[#pending + 1] = seg
      end
    end
    local triples, mismatches, usable, paired = match_with_offset(proofs, pending)
    paired = triples or paired
    if not triples then
      ---@cast mismatches -nil  (given whenever triples is not)
      for _, problem in ipairs(mismatches) do
        found[#found + 1] = problem
      end
      triples = usable
    end
    vim.list_extend(found, damage_by_hand(proofs, paired))

    -- hljod: corrections_from_proof, the existing file's own keys: one that names several
    -- segments is refused (its notes would land on each), and so is a merge by hand of a
    -- segment that has no start time, since the file never shows it (hljod#26). hljod stops at
    -- these alone, so here they come beside the others.
    local unseen = {}
    for _, key in ipairs(keys) do
      local rule = segment_rules[key]
      local count = 0
      local no_start = false
      local named_by_key = segments_named(machine, key)
      for _, seg in ipairs(named_by_key) do
        count = count + 1
        no_start = no_start or seg.start == nil
      end
      if count > 1 then
        -- hljod only says "ange MM:SS.s"; that helps only when a key with decimals names each.
        local decimal_keys, distinct = {}, true
        for _, seg in ipairs(named_by_key) do
          local decimal = seg.start ~= nil and segment_key(seg, machine) or nil
          if decimal then
            decimal_keys[#decimal_keys + 1] = decimal
          else
            distinct = false
          end
        end
        found[#found + 1] = {
          rule = "corrections_ambiguous_key",
          key = key,
          count = count,
          distinct = distinct,
          decimal_keys = decimal_keys,
        }
      else
        if no_start and type(rule) == "table" and rule.merge == "previous" then
          unseen[#unseen + 1] = key
        end
      end
    end
    if #unseen > 0 then
      found[#found + 1] = { rule = "corrections_merge_without_start", keys = unseen }
    end

    -- The rows are judged smallest first (by the units of their alignment table, ties in file
    -- order), so that one very long row cannot spend the units that short rows need: a row
    -- that is left out is then at least as large as each one that was judged. What follows is
    -- told in file order, whatever the order of judgement was.
    local plans = {}
    signs_cost() -- what is counted from here is this save's
    ---@cast triples -nil  (usable took its place above)
    for _, triple in ipairs(triples) do
      -- The segment of a line that could not be read is not judged either.
      if not triple.proof.broken then
        plans[#plans + 1] = plan_row(triple.proof, triple.seg, triple.merged)
      end
    end
    -- The marks read to size the rows, also those of the rows that are left out.
    work_left = work_left - signs_cost()
    local order = {}
    for index = 1, #plans do
      order[index] = index
    end
    table.sort(order, function(x, y)
      if plans[x].size ~= plans[y].size then
        return plans[x].size < plans[y].size
      end
      return x < y
    end)
    local judged = {}
    for _, index in ipairs(order) do
      local row, missing = prepare_row(plans[index])
      if row then
        judged[index] = { row = row, missing = missing }
      end
    end
    for index, plan in ipairs(plans) do
      M.last_run.rows = M.last_run.rows + 1
      local result = judged[index]
      if not result then
        M.last_run.skipped = M.last_run.skipped + 1
        M.last_run.left_out[M.last_run.skipped] = plan.proof.lnum
        -- Too much work to judge in time (see work_limit).
        judged_all = false
      elseif #result.missing > 0 then
        for _, gone in ipairs(result.missing) do
          found[#found + 1] = { lnum = plan.proof.lnum, rule = gone.rule, at = gone.at }
        end
      else
        rows[#rows + 1] = result.row
      end
    end

    -- hljod: corrections_from_proof, a rule whose key names no segment of a row takes its notes
    -- with it. A segment without text has no row when the file has no line for it.
    local in_rows = {}
    for _, row in ipairs(rows) do
      for _, member in ipairs(row.group) do
        in_rows[member] = true
      end
    end
    for _, key in ipairs(keys) do
      local notes = rule_notes(segment_rules[key])
      if #notes > 0 then
        local named, without_text = false, false
        for _, seg in ipairs(segments_named(pending, key)) do
          named = named or in_rows[seg] == true
          without_text = without_text or not has_text(seg)
        end
        if not named then
          orphans[#orphans + 1] =
            { rule = "corrections_orphan_note", key = key, note = notes[1], without_text = without_text }
        end
      end
    end

    -- hljod: corrections_from_proof, what the existing file's rules need of the rows: a `parts`
    -- rule must still fit the machine's words, and the notes on a part, a sentence or a missed
    -- reply need a place among the words of the file. They need the final result of the whole
    -- file, so they are judged only when nothing else was found.
    if #found == 0 and #unreadable == 0 and judged_all and corrections then
      local speech, word_offset, total = {}, {}, 0
      for _, seg in ipairs(pending) do
        speech[#speech + 1] = seg
        word_offset[seg] = total
        total = total + #py_split(seg.text)
      end
      local rules = {}
      for _, key in ipairs(keys) do
        rules[key] = normal_rule(segment_rules[key])
      end
      -- The counted work goes on here too (the diffs and scans that place the notes), and when
      -- it is spent the stage says nothing, as when a row is left out: what it had put on the
      -- rows is taken off again, so that no half of it is read as a warning.
      local ok, stale, carried = pcall(function()
        local groups = merge_groups(speech, rules)
        local stale_keys = {}
        for _, key in ipairs(keys) do
          local rule = rules[key]
          local member
          for _, other in ipairs(segments_named(pending, key)) do
            if in_rows[other] then
              member = other
              break
            end
          end
          if member and #rule.parts > 0 and groups[member] then
            local words = py_split(joined_text(groups[member]))
            spend(#words + #rule.parts)
            if #stale_parts(rule.parts, words) > 0 then
              stale_keys[#stale_keys + 1] = key
            end
          end
        end
        if #stale_keys > 0 then
          return stale_keys, {}
        end
        return stale_keys, carry_placed_notes(corrections, rules, speech, rows, word_offset, groups)
      end)
      if not ok then
        if stale ~= OVER_LIMIT then
          error(stale, 0)
        end
        for _, row in ipairs(rows) do
          row.noted, row.reply_notes = {}, {}
        end
        judged_all = false
        M.last_run.notes_left_out = true
      elseif #stale > 0 then
        found[#found + 1] = { rule = "corrections_stale_parts", keys = stale }
      else
        dropped = carried
      end
    end

    for _, row in ipairs(rows) do
      local problem = row_problem(row, machine)
      if problem then
        found[#found + 1] = problem
      else
        for _, run in ipairs(row.all_runs) do
          labels[run.speaker] = true
        end
      end
    end
  end

  -- hljod: corrections_from_proof, the notes of the existing corrections.json that
  -- cannot follow their change: carried over only when the file itself has no problem.
  local function nothing_found()
    -- Lines that unparsed_lines reports are not in `found` but are problems all the same.
    -- A row that was not judged may hold a problem that stops hljod before these.
    return #found == 0 and #unreadable == 0 and judged_all
  end
  if nothing_found() and machine then
    for _, problem in ipairs(orphans) do
      found[#found + 1] = problem
    end
    for _, entry in ipairs(dropped) do
      if entry.kind == "reply" then
        found[#found + 1] =
          { rule = "corrections_orphan_insert_note", key = entry.where, reply = entry.text, note = entry.note }
      else
        found[#found + 1] =
          { rule = "corrections_orphan_part_note", key = entry.where, text = entry.text, note = entry.note }
      end
    end
  end

  -- hljod: apply_corrections, after the inserts: a name in `speakers` for a label that
  -- no segment has, neither the transcript's nor one the file leaves (a new reply or a
  -- speaker change counts). It is the last step, so it is reached only when no
  -- earlier step found anything.
  if nothing_found() and machine and corrections and type(corrections.speakers) == "table" then
    local machine_labels = {}
    for _, seg in ipairs(machine) do
      machine_labels[seg.speaker] = true
    end
    local unknown = {}
    for label in pairs(corrections.speakers) do
      if type(label) == "string" and not machine_labels[label] and not labels[label] then
        unknown[#unknown + 1] = label
      end
    end
    if #unknown > 0 then
      table.sort(unknown)
      found[#found + 1] = { rule = "corrections_unknown_speaker", labels = unknown }
    end
  end

  M.last_run.work = M.work_limit - work_left
  table.sort(found, function(a, b)
    if (a.lnum or 0) ~= (b.lnum or 0) then
      return (a.lnum or 0) < (b.lnum or 0)
    end
    return a.rule < b.rule
  end)
  return found
end

--- What the last save_problems left unchecked, as entries like those it returns: the rows that were
--- too much work, and the notes of the corrections file.
function M.unchecked()
  local entries = {}
  for _, lnum in ipairs(M.last_run.left_out) do
    entries[#entries + 1] = { lnum = lnum, rule = "row_not_checked" }
  end
  if M.last_run.notes_left_out then
    entries[#entries + 1] = { rule = "notes_not_checked" }
  end
  return entries
end

-- The rules that are about the time of their line.
local ABOUT_TIMESTAMP =
  { unmatched_timestamp = true, leading_segment_missing = true, ambiguous_key = true, segments_start_together = true }

--- Where on its line a problem stands: the first byte (from 0) and the byte after the last, as
--- vim.diagnostic counts. What is wrong where the rule knows it, otherwise the text of the line.
function M.problem_range(problem, raw)
  local line = parser.normalize_line(raw)
  local shift = raw:sub(1, 3) == "\239\187\191" and 3 or 0 -- a byte order mark, which the rules do not see
  if problem.range then
    return problem.range[1] + shift, problem.range[2] + shift
  end
  local flat = parser.flat_spaces(line)
  local first, last = flat:match("^%s*()"), flat:match("()%s*$")
  if ABOUT_TIMESTAMP[problem.rule] then
    last = flat:match("^%[[^%]]*%]()") or last
  elseif problem.rule == "malformed_timestamp" then
    last = flat:match("^%[[%d%s:;.,]*%]?()") or last
    last = flat:sub(1, last - 1):match("()%s*$")
  elseif problem.rule == "text_added_to_empty" then
    local _, _, _, rest, at = parser.split_timestamp(line)
    if at then
      local _, _, after = parser.split_label(rest)
      first = at + (after and after - 1 or 0)
    end
  end
  return math.min(first, last) - 1 + shift, last - 1 + shift
end

local function ambiguous_key_text(problem)
  local named = "the segment at "
    .. tostring(problem.at)
    .. " cannot be named in corrections.json (another segment starts at the same time); "
  if problem.kind == "merged" then
    return named .. "restore its timestamp line and leave its text as it was"
  elseif problem.kind == "insert" then
    -- A new reply is placed after its segment by that key.
    return named .. "a new reply after it cannot be placed: remove the new reply line"
  end
  -- Leaving only the other segment unchanged does not help: the key still names both.
  return named
    .. "restore your edits to it (text, speaker, speaker change); changing the other segment back does not help"
end

local function ambiguous_corrections_text(problem)
  local head = "corrections.json key '"
    .. tostring(problem.key)
    .. "' names "
    .. tostring(problem.count)
    .. " segments; "
  if problem.distinct then
    return head .. "use one key per segment: " .. table.concat(problem.decimal_keys, ", ")
  end
  return head .. "they start at the same time, so no key can name them apart: remove the rule under that key"
end

--- One-line wording for a save_problems entry (without its line number).
function M.save_problem_text(problem)
  local rule = problem.rule
  local texts = {
    skipped_label = "a speaker label without text is left out of the revised subtitle; add the text or remove the label",
    corrections_unreadable = tostring(problem.file)
      .. " cannot be read; what depends on it is not checked until it can be",
    check_failed = "the save check failed ("
      .. tostring(problem.detail)
      .. "), so no problem in the file is shown; saving is not affected",
    row_not_checked = "not checked: too many segments without a timestamp of their own are joined in this line;"
      .. " restore some of the timestamps to have it checked",
    notes_not_checked = "the notes in corrections.json were not checked against the text: the file is too much work",
    damaged_label = "'"
      .. tostring(problem.label)
      .. "' looks like a damaged speaker label; write SPEAKER_nn: with the number, the colon and a space,"
      .. " or remove it"
      .. (problem.way_out and " (if it is text, write ': ' after the timestamp)" or ""),
    inline_timestamp = "a timestamp stands inside the line (two lines joined?); split the line before it, or remove the timestamp",
    inline_label = "a speaker label ("
      .. tostring(problem.label)
      .. ":) stands inside the line (two lines joined?); split the line before the label, or remove the label",
    strong_emphasis = "** is not used; write emphasis with one asterisk, *so*",
    unknown_label = "'"
      .. tostring(problem.label)
      .. "' is not a speaker of the transcript; use a speaker of the transcript, or write ': ' first on the line"
      .. " if the text has no speaker",
    malformed_timestamp = "the timestamp does not parse; write it as [mm:ss.cc] followed by a space",
    orphan_line = "text before the first timestamp; move it under a timestamped line or remove it",
    empty_label = "a speaker label without text; add the text or remove the label",
    unmatched_timestamp = "no segment of the transcript starts at this timestamp; restore the original timestamp",
    leading_segment_missing = "the segment at "
      .. tostring(problem.at)
      .. " is missing before this line and has no line above to join; restore its line above this one",
    empty_file = "the file has no timestamped lines but the transcript has "
      .. tostring(problem.count)
      .. " segments; restore the lines (one timestamped line per segment)",
    merged_segment_without_words = "the segment at "
      .. tostring(problem.at)
      .. " lost its timestamp and none of its words is left under this line, so it cannot be told from a deleted"
      .. " line; restore the line, or keep the timestamp if the text should go or be rewritten completely",
    segments_start_together = "another segment starts together with this one, at "
      .. tostring(problem.at)
      .. ", and there is only one line for the two, so it cannot be told which one is gone; restore the line,"
      .. " and keep its timestamp if the text should go",
    ambiguous_key = ambiguous_key_text(problem),
    corrections_global_insert = "corrections.json has 'global' rules or 'insert' rules with times, which --proof cannot"
      .. " combine with a proofreading file; make those changes as edits in the proofreading file and remove them"
      .. ' from corrections.json (an insert with "untimed": true is replaced by the file and may stay)',
    corrections_ambiguous_key = ambiguous_corrections_text(problem),
    text_added_to_empty = "the transcript has no text in this segment, so text cannot be added to it;"
      .. " keep it empty or restore the original",
    corrections_orphan_insert_note = "corrections.json has a note ("
      .. tostring(problem.note)
      .. ") on the untimed insert after '"
      .. tostring(problem.key)
      .. "' with the reply '"
      .. tostring(problem.reply)
      .. "', which the proofreading file no longer has as a line of its own with the same text at the same place"
      .. " (a reply changed, removed or joined with more text by the same speaker has no place for the note);"
      .. " restore the reply line under that segment, or remove the note",
    corrections_orphan_part_note = "corrections.json has a note ("
      .. tostring(problem.note)
      .. ") on the words '"
      .. tostring(problem.text)
      .. "' of the segment at "
      .. tostring(problem.key)
      .. ", which the proofreading file no longer has in the same place; restore those words, or remove the note",
    corrections_invalid_parts = "corrections.json is not valid for hljod: "
      .. tostring(problem.detail)
      .. " (key '"
      .. tostring(problem.key)
      .. "'); correct the `parts` rule or remove it",
    corrections_stale_parts = "the `parts` rule of corrections.json under "
      .. table.concat(problem.keys or {}, ", ")
      .. " does not fit the words of the transcript (the transcript changed, or the rule was edited by hand);"
      .. " remove the rule, or make it fit the machine's words",
    corrections_merge_without_start = "corrections.json merges a segment that has no start time ("
      .. table.concat(problem.keys or {}, ", ")
      .. "), which the proofreading file never shows, so the notes among the words of the joined text"
      .. " have no reliable place; remove the merge rule",
    corrections_unknown_speaker = "corrections.json names the speaker label "
      .. table.concat(problem.labels or {}, ", ")
      .. " in `speakers`, which no segment has any more (hljod: talaretiketter finns inte i transkriptet);"
      .. " restore a line with that label, or remove the name from `speakers`",
    corrections_orphan_note = "corrections.json key '"
      .. tostring(problem.key)
      .. (problem.without_text and "' names a segment without text, which has no line here, but carries a note (" or "' names no segment but carries a note (")
      .. tostring(problem.note)
      .. "); change the key to the start of the segment it belongs to, or remove the note",
  }
  return texts[rule] or rule
end

return M

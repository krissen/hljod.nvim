-- Pure parsing of korr lines: [mm:ss.cc] SPEAKER: text
local M = {}

--- Parse one line. Returns { start, speaker, text, text_col0 } or nil.
--- text_col0 is the 0-based byte column where the text part starts.
function M.parse_line(line)
  if type(line) ~= "string" then
    return nil
  end
  local minutes, seconds, fraction, rest = line:match("^%[(%d+):(%d+)%.(%d+)%]%s+(.*)$")
  if not minutes then
    return nil
  end
  local speaker, text = rest:match("^(.-):%s+(.*)$")
  if not speaker then
    speaker = ""
    text = rest
  end
  local start = tonumber(minutes) * 60 + tonumber(seconds) + tonumber("0." .. fraction)
  return {
    start = start,
    speaker = speaker,
    text = text,
    text_col0 = #line - #text,
  }
end

--- Parse buffer lines into segments with 1-based line numbers.
--- Blank and unparseable lines are skipped.
function M.parse_lines(lines)
  local segments = {}
  for i, line in ipairs(lines) do
    local segment = M.parse_line(line)
    if segment then
      segment.lnum = i
      segments[#segments + 1] = segment
    end
  end
  return segments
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

--- Build SRT text from korr lines.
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
    local text = segment.text
    if segment.speaker ~= "" then
      text = segment.speaker .. ": " .. text
    end
    blocks[#blocks + 1] = table.concat({
      tostring(i),
      format_srt_time(segment.start) .. " --> " .. format_srt_time(end_time),
      text,
      "",
    }, "\n")
  end
  return table.concat(blocks, "\n"), true
end

--- Rebuild korr-format lines ("[mm:ss.cc] SPEAKER: text") from SRT cues,
--- for use as the mini.diff reference text. Returns a list of lines.
function M.srt_to_korr_lines(srt_text)
  local lines = {}
  local block_start_cs, block_text = nil, nil
  local function flush()
    if block_start_cs then
      local text = table.concat(block_text, " ")
      -- SRT cues from the hljod tools carry "[SPEAKER_01]:"; korr lines
      -- use "SPEAKER_01:". Normalize so overlay reference lines align.
      local speaker, rest = text:match("^%[(SPEAKER_%d+)%]:(.*)$")
      if speaker then
        text = speaker .. ":" .. rest
      end
      -- Round to centiseconds with integer arithmetic: a 59.996 s cue
      -- becomes 6000 cs and lands at [01:00.00], not [00:60.00] (H1).
      -- (The korr files stamp the raw float times rounded to cs, so
      -- this aligns overlay reference lines with the buffer.)
      local minutes = math.floor(block_start_cs / 6000)
      local sec_cs = block_start_cs % 6000
      lines[#lines + 1] = string.format("[%02d:%02d.%02d] %s", minutes, math.floor(sec_cs / 100), sec_cs % 100, text)
    end
    block_start_cs, block_text = nil, nil
  end
  for line in tostring(srt_text):gmatch("[^\n]+") do
    local h, m, s, ms = line:match("^(%d+):(%d+):(%d+),(%d+)")
    if h then
      flush()
      local total_ms = ((tonumber(h) * 60 + tonumber(m)) * 60 + tonumber(s)) * 1000 + tonumber(ms)
      block_start_cs = math.floor((total_ms + 5) / 10)
      block_text = {}
    elseif block_start_cs and line:match("%S") and not line:match("^%d+$") then
      block_text[#block_text + 1] = line
    elseif line == "" then
      flush()
    end
  end
  flush()
  return lines
end

return M

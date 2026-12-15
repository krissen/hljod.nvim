-- Coverage sidecar: which parts of the recording were played, and at what
-- speed. Pure Lua apart from the file functions (read, append) and the
-- timestamp; nothing here touches a session. The wiring is in player.lua.
--
-- File format: JSON Lines, one object per closed played span:
--   {"start":12.5,"end":47.25,"speed":1,"mode":"play","created":"2026-12-14T21:00:00Z"}
-- Times are seconds of the recording, rounded to milliseconds. The file is
-- append-only: earlier lines are never rewritten.
local M = {}

--- Largest position step, in seconds of recording per unit of playback
--- speed, that still counts as continuous playing. Position events arrive
--- every few tens of milliseconds, so a step beyond this is a seek, a loop
--- wrap or a stall, and the span is closed there. Scaling by speed keeps a
--- normal step at high speed inside the limit.
M.JUMP_LIMIT = 1.0

--- Slack, in seconds, at each edge of a segment and between two spans that
--- still counts as covered. Position events are discrete, so a span never
--- starts exactly on a segment start.
M.TOLERANCE = 0.05

local EPS = 1e-9

--- Round to milliseconds.
function M.round_ms(value)
  return math.floor(value * 1000 + 0.5) / 1000
end

local function number_text(value)
  local text = string.format("%.3f", value)
  text = text:gsub("0+$", ""):gsub("%.$", "")
  return text
end

--- ISO 8601 UTC timestamp for "created".
function M.timestamp(time)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", time)
end

--- One JSON line (without the newline) for a span. The key order is fixed.
function M.encode(span)
  return string.format(
    '{"start":%s,"end":%s,"speed":%s,"mode":%s,"created":%s}',
    number_text(span.start),
    number_text(span["end"]),
    number_text(span.speed),
    vim.json.encode(span.mode),
    vim.json.encode(span.created)
  )
end

--- True when the file exists, is not empty and its last byte is not a
--- newline: a torn write or a hand edit left a partial last line.
local function ends_without_newline(path)
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.size == 0 then
    return false
  end
  local fd = vim.uv.fs_open(path, "r", 438)
  if not fd then
    return false
  end
  local last = vim.uv.fs_read(fd, 1, stat.size - 1)
  vim.uv.fs_close(fd)
  return last ~= nil and last ~= "\n"
end

--- Append one span to the file with a single write. If the file ends in a
--- partial line, a newline is written first so the new span stays on its
--- own line. Returns true, or nil and an error message.
function M.append(path, span)
  local prefix = ends_without_newline(path) and "\n" or ""
  local handle, err = io.open(path, "a")
  if not handle then
    return nil, err
  end
  local ok, write_err = handle:write(prefix .. M.encode(span) .. "\n")
  -- A buffered write can fail only at close (disk full, quota).
  local closed, close_err = handle:close()
  if not ok then
    return nil, write_err
  end
  if not closed then
    return nil, close_err
  end
  return true
end

local function valid_span(span)
  return type(span) == "table"
    and type(span.start) == "number"
    and type(span["end"]) == "number"
    and span["end"] > span.start
    and type(span.speed) == "number"
    and span.speed > 0
    and (span.mode == nil or type(span.mode) == "string")
end

--- Spans from decoded lines. A line that does not decode, or decodes to
--- something that is not a span, is skipped and counted.
--- Returns spans, skipped.
function M.parse_lines(lines)
  local spans, skipped = {}, 0
  for _, line in ipairs(lines) do
    if line:match("%S") then
      local ok, decoded = pcall(vim.json.decode, line)
      if ok and valid_span(decoded) then
        spans[#spans + 1] = decoded
      else
        skipped = skipped + 1
      end
    end
  end
  return spans, skipped
end

--- Read a coverage file. A missing file is an empty list. Returns
--- spans, skipped (the number of lines that were not usable).
function M.read(path)
  if vim.fn.filereadable(path) ~= 1 then
    return {}, 0
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return {}, 0
  end
  return M.parse_lines(lines)
end

--- Union of intervals { lo, hi }, sorted. Intervals closer than `gap`
--- (default 0) are joined.
function M.merge(intervals, gap)
  gap = gap or 0
  local sorted = {}
  for _, interval in ipairs(intervals) do
    sorted[#sorted + 1] = { interval[1], interval[2] }
  end
  table.sort(sorted, function(a, b)
    if a[1] ~= b[1] then
      return a[1] < b[1]
    end
    return a[2] < b[2]
  end)
  local merged = {}
  for _, interval in ipairs(sorted) do
    local last = merged[#merged]
    if last and interval[1] <= last[2] + gap + EPS then
      if interval[2] > last[2] then
        last[2] = interval[2]
      end
    else
      merged[#merged + 1] = interval
    end
  end
  return merged
end

--- Spans that count as listened: speed at or below max_speed, or every
--- span when max_speed is false (no limit).
function M.counting(spans, max_speed)
  local out = {}
  for _, span in ipairs(spans) do
    if max_speed == false or span.speed <= max_speed + EPS then
      out[#out + 1] = { span.start, span["end"] }
    end
  end
  return out
end

--- The span of every segment: sorted by start (stable on the order in the
--- file), each ending where the next one starts. The last one ends at
--- opts.duration, or at its start + opts.last_seconds (default 10) when
--- the duration is unknown or not past its start. Coverage and annotations
--- both derive segment spans here, so they cannot differ.
---
--- segments: list of { start = seconds }, in any order
--- Returns list of { index (position in `segments`), start, end_ }.
function M.segment_spans(segments, opts)
  opts = opts or {}
  local last_seconds = opts.last_seconds or 10
  local ordered = {}
  for index, segment in ipairs(segments) do
    ordered[#ordered + 1] = { index = index, start = segment.start }
  end
  table.sort(ordered, function(a, b)
    if a.start ~= b.start then
      return a.start < b.start
    end
    return a.index < b.index
  end)
  for i, segment in ipairs(ordered) do
    if ordered[i + 1] then
      segment.end_ = ordered[i + 1].start
    elseif opts.duration and opts.duration > segment.start then
      segment.end_ = opts.duration
    else
      segment.end_ = segment.start + last_seconds
    end
  end
  return ordered
end

--- Status per segment. A segment [start, next start) is "avlyssnad" when
--- the union of the counting spans covers it completely, within the
--- tolerance at each edge, and "ogranskad" otherwise. The last segment
--- ends at opts.duration, or at its start + opts.last_seconds when the
--- duration is unknown or not past its start.
---
--- segments: list of { start = seconds }, in any order
--- spans: list of { start, end, speed }
--- opts: { max_speed, duration, last_seconds, tolerance }
--- Returns { segments = { { index, start, end_, status } ... } sorted by
--- start, listened_seconds, total_seconds, percent (nil when the total is
--- zero) }.
function M.derive(segments, spans, opts)
  opts = opts or {}
  local tolerance = opts.tolerance or M.TOLERANCE
  local max_speed = opts.max_speed
  if max_speed == nil then
    max_speed = 1.5
  end
  local ordered = M.segment_spans(segments, opts)
  local union = M.merge(M.counting(spans, max_speed), tolerance)
  local result = { segments = {}, listened_seconds = 0, total_seconds = 0 }
  for _, segment in ipairs(ordered) do
    local end_ = segment.end_
    local covered = false
    for _, interval in ipairs(union) do
      if interval[1] <= segment.start + tolerance + EPS and interval[2] >= end_ - tolerance - EPS then
        covered = true
        break
      end
    end
    local length = end_ - segment.start
    result.total_seconds = result.total_seconds + length
    if covered then
      result.listened_seconds = result.listened_seconds + length
    end
    result.segments[#result.segments + 1] = {
      index = segment.index,
      start = segment.start,
      end_ = end_,
      status = covered and "avlyssnad" or "ogranskad",
    }
  end
  if result.total_seconds > 0 then
    result.percent = 100 * result.listened_seconds / result.total_seconds
  end
  return result
end

--- The segment (index into the segment list, in file order) that line
--- `lnum` belongs to: the last segment starting at or before it, so
--- continuation and blank lines count with the segment above. 0 when the
--- line is before the first segment.
---
--- segments: list of { lnum }, in file order
function M.segment_at_line(segments, lnum)
  local current = 0
  for index, segment in ipairs(segments) do
    if segment.lnum <= lnum then
      current = index
    else
      break
    end
  end
  return current
end

--- Where "next unreviewed" / "previous unreviewed" goes. Walks the
--- unreviewed segments of a `derive` result in file order, `count` steps
--- from `current` (a segment index, 0 for before the first segment), and
--- continues from the other end past the last (first) one.
---
--- direction: 1 for next, -1 for previous
--- Returns target segment index and whether the walk wrapped, or nil when
--- no segment is unreviewed.
function M.unreviewed_target(result, current, direction, count)
  local indexes = {}
  for _, segment in ipairs(result.segments) do
    if segment.status == "ogranskad" then
      indexes[#indexes + 1] = segment.index
    end
  end
  if #indexes == 0 then
    return nil
  end
  table.sort(indexes)
  local n = #indexes
  -- Position of the walk in `indexes`, starting between entries: the
  -- number of unreviewed segments strictly before the current one.
  local before = 0
  local on_current = false
  for _, index in ipairs(indexes) do
    if index < current then
      before = before + 1
    elseif index == current then
      on_current = true
    end
  end
  local position
  if direction > 0 then
    position = before + (on_current and 1 or 0) -- 0-based slot of the first one after
  else
    position = before - 1
  end
  position = position + (math.max(count or 1, 1) - 1) * direction
  local wrapped = position < 0 or position >= n
  return indexes[position % n + 1], wrapped
end

-- Span tracker: a small state machine fed with position events.

--- A fresh tracker with no open span.
function M.new_tracker()
  return { span = nil }
end

--- Close the open span. Returns { start, end, speed, mode } rounded to
--- milliseconds, or nil when nothing was open or the span has no length.
function M.close(tracker)
  local open = tracker.span
  tracker.span = nil
  if not open then
    return nil
  end
  local start, end_ = M.round_ms(open.start), M.round_ms(open.last)
  if end_ <= start then
    return nil
  end
  return { start = start, ["end"] = end_, speed = open.speed, mode = open.mode }
end

--- Open a span at pos. Any span still open is dropped, so close first.
function M.open_at(tracker, pos, speed, mode)
  tracker.span = { start = pos, last = pos, speed = speed, mode = mode }
end

--- A backward step smaller than this is jitter, not a seek.
M.BACKWARD_EPSILON = 0.005

--- mpv started a seek (a user seek, a play-from-line, or an A-B loop wrap):
--- close the open span at the last position seen before the seek, and
--- ignore positions until the seek has finished. Position events are in
--- order on the socket, so everything seen before this call is a position
--- from before the seek. Returns the closed span, if any.
function M.on_seek(tracker)
  tracker.seeking = true
  tracker.fresh = false
  tracker.landing = nil
  return M.close(tracker)
end

--- mpv finished the seek (playback-restart): positions count again, and the
--- next one opens a new span.
function M.on_restart(tracker)
  tracker.seeking = false
end

--- Note a numeric position from mpv, whether or not playing. After a seek
--- the first one is a position at or after the landing, so a resume may
--- open a span there.
function M.observe(tracker)
  tracker.fresh = true
end

--- Playback resumed at pos (the last position seen). A span opens only when
--- that position is known to come after the latest seek; otherwise the next
--- position event opens it, so a pre-seek position never starts a span.
function M.resume(tracker, pos, speed, mode)
  if tracker.fresh and type(pos) == "number" then
    M.open_at(tracker, pos, speed, mode)
  end
end

--- Feed a position observed while playing. Spans are bounded by what mpv
--- reports: a seek event closes the open span (see on_seek), and positions
--- during the seek only record where playback lands; the span opens there
--- once the seek is done. Three rules remain for what mpv does
--- not announce:
---
--- * a backward step (beyond BACKWARD_EPSILON) always closes the span,
---   whatever its size, because playing never moves backwards;
--- * a forward step beyond JUMP_LIMIT times the speed closes too, as a
---   safety net for a stall;
--- * a speed or mode change on a continuous step shares one boundary
---   between the two spans: the interval between the last event of the old
---   span and this one is played audio, attributed to the faster of the two
---   speeds (the conservative choice for the listened threshold).
---
--- Returns the spans closed by this event, as a list.
function M.track(tracker, pos, speed, mode)
  local closed = {}
  if tracker.seeking then
    -- Positions during a seek: the last one is where playback lands.
    tracker.landing = pos
    return closed
  end
  local open = tracker.span
  if tracker.landing then
    if not open then
      M.open_at(tracker, tracker.landing, speed, mode)
      open = tracker.span
    end
    tracker.landing = nil
  end
  local function push(span)
    if span then
      closed[#closed + 1] = span
    end
  end
  if not open then
    M.open_at(tracker, pos, speed, mode)
    return closed
  end
  local step = pos - open.last
  local continuous = step >= -M.BACKWARD_EPSILON and step <= M.JUMP_LIMIT * open.speed
  if not continuous then
    push(M.close(tracker))
    M.open_at(tracker, pos, speed, mode)
    return closed
  end
  if open.speed == speed and open.mode == mode then
    if pos > open.last then
      open.last = pos
    end
    return closed
  end
  if open.speed >= speed then
    if pos > open.last then
      open.last = pos
    end
    push(M.close(tracker))
    M.open_at(tracker, pos, speed, mode)
  else
    local boundary = open.last
    push(M.close(tracker))
    M.open_at(tracker, boundary, speed, mode)
    tracker.span.last = math.max(boundary, pos)
  end
  return closed
end

return M

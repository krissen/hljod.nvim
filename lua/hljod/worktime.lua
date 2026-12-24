-- Working time sidecar: when the proofreading buffer had the focus, and what happened meanwhile.
--
-- File format: JSON Lines, one object per piece of a stretch of focus:
--   {"run":"9f2c41d0","start":"2026-12-14T12:00:00Z","end":"2026-12-14T12:01:00Z",
--    "focus_events":true,"active":[[0,12],[40,41]],"play":[[10,30]],"loop":[]}
-- The lists are times in whole seconds from `start`. The file is append-only. Only times are in it:
-- never a key, a text or a place. No limit for a pause is built in; `derive` takes it.
--
-- The first half is pure apart from the file functions; the second half is the logging.
local config = require("hljod.config")
local coverage = require("hljod.coverage")

local M = {}

--- Two keys closer than this, in seconds, are one entry in the file.
M.BURST = 10
--- How often the heartbeat looks at the clock and the playback, in seconds.
M.TICK = 10
--- A heartbeat that is later than this did not come because the machine slept (or Neovim hung).
M.GAP = 30
--- The longest time between two lines while something happens: what a crash may take.
M.WRITE = 60

-- The file ------------------------------------------------------------------------------------------

--- Days from 1970-01-01 to a date of the Gregorian calendar.
local function days_from_epoch(year, month, day)
  if month <= 2 then
    year, month = year - 1, month + 12
  end
  return 365 * year
    + math.floor(year / 4)
    - math.floor(year / 100)
    + math.floor(year / 400)
    + math.floor((153 * (month - 3) + 2) / 5)
    + day
    - 719469
end

--- Seconds since the epoch of an ISO 8601 UTC time as `coverage.timestamp` writes it, or nil.
local function parse_time(text)
  if type(text) ~= "string" then
    return nil
  end
  local year, month, day, hour, minute, second = text:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):(%d%d)Z$")
  if not year then
    return nil
  end
  return days_from_epoch(tonumber(year), tonumber(month), tonumber(day)) * 86400
    + tonumber(hour) * 3600
    + tonumber(minute) * 60
    + tonumber(second)
end

local LISTS = { "active", "play", "loop" }

--- One JSON line (without the newline) for a record. The key order is fixed.
function M.encode(record)
  local fields = {
    string.format('"run":%s', vim.json.encode(record.run)),
    string.format('"start":"%s"', coverage.timestamp(record.start)),
    string.format('"end":"%s"', coverage.timestamp(record["end"])),
    string.format('"focus_events":%s', tostring(record.focus_events)),
  }
  for _, name in ipairs(LISTS) do
    local spans = {}
    for _, span in ipairs(record[name]) do
      spans[#spans + 1] = string.format("[%d,%d]", span[1], span[2])
    end
    fields[#fields + 1] = string.format('"%s":[%s]', name, table.concat(spans, ","))
  end
  return "{" .. table.concat(fields, ",") .. "}"
end

--- A decoded line as a record with its times in seconds since the epoch, or nil.
local function to_record(decoded)
  if type(decoded) ~= "table" or type(decoded.run) ~= "string" then
    return nil
  end
  local start, end_ = parse_time(decoded.start), parse_time(decoded["end"])
  if not start or not end_ or end_ < start then
    return nil
  end
  ---@type table<string, any>
  local record = { run = decoded.run, start = start, ["end"] = end_, focus_events = decoded.focus_events == true }
  for _, name in ipairs(LISTS) do
    local list = decoded[name] or {}
    if type(list) ~= "table" then
      return nil
    end
    record[name] = {}
    for _, span in ipairs(list) do
      if type(span) ~= "table" or type(span[1]) ~= "number" or type(span[2]) ~= "number" then
        return nil
      end
      if span[1] < 0 or span[2] < span[1] or span[2] > end_ - start then
        return nil
      end
      table.insert(record[name], { span[1], span[2] })
    end
  end
  return record
end

--- Records from lines. One that cannot be used is skipped and counted. Returns records, skipped.
function M.parse_lines(lines)
  local records, skipped = {}, 0
  for _, line in ipairs(lines) do
    if line:match("%S") then
      local ok, decoded = pcall(vim.json.decode, line)
      local record = ok and to_record(decoded) or nil
      if record then
        records[#records + 1] = record
      else
        skipped = skipped + 1
      end
    end
  end
  return records, skipped
end

--- Read a working time file. A missing file is an empty list. Returns records, skipped.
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

-- Adding up -----------------------------------------------------------------------------------------

--- The stretches of focus of the records: pieces of one run where one begins when the other ends are
--- one stretch. Each is { run, last, active }, with what shows that somebody is there as intervals in
--- seconds since the epoch. A loop is not among them: it goes on by itself when nobody is there.
local function stretches(records)
  local ordered = {}
  for index, record in ipairs(records) do
    ordered[index] = { record = record, index = index }
  end
  table.sort(ordered, function(a, b)
    if a.record.start ~= b.record.start then
      return a.record.start < b.record.start
    elseif a.record["end"] ~= b.record["end"] then
      return a.record["end"] < b.record["end"]
    end
    return a.index < b.index
  end)
  local out, open = {}, {}
  for _, entry in ipairs(ordered) do
    local record = entry.record
    local stretch = open[record.run]
    if not stretch or stretch.last ~= record.start then
      stretch = { run = record.run, active = {} }
      open[record.run] = stretch
      out[#out + 1] = stretch
    end
    stretch.last = record["end"]
    for _, name in ipairs({ "active", "play" }) do
      for _, span in ipairs(record[name]) do
        table.insert(stretch.active, { record.start + span[1], record.start + span[2] })
      end
    end
  end
  return out
end

--- The first second after `time` that has another local date, and no later than `limit`.
local function next_day(time, limit)
  local function date(at)
    return os.date("%Y-%m-%d", at)
  end
  local low, high = time, math.min(time + 26 * 3600, limit)
  if date(high) == date(low) then
    return limit
  end
  local today = date(time)
  while high - low > 1 do
    local middle = math.floor((low + high) / 2)
    if date(middle) == today then
      low = middle
    else
      high = middle
    end
  end
  return high
end

--- Add the length of every interval to `days[date][field]`, and return the sum.
local function add_days(intervals, days, field)
  local sum = 0
  for _, interval in ipairs(intervals) do
    local at = interval[1]
    while at < interval[2] do
      local stop = next_day(at, interval[2])
      local date = os.date("%Y-%m-%d", at)
      days[date] = days[date] or { date = date, seconds = 0, at_most = 0 }
      days[date][field] = days[date][field] + (stop - at)
      sum = sum + (stop - at)
      at = stop
    end
  end
  return sum
end

--- What of the sorted, disjoint intervals `from` is not in the sorted, disjoint `taken`.
local function subtract(from, taken)
  local out = {}
  for _, interval in ipairs(from) do
    local at = interval[1]
    for _, other in ipairs(taken) do
      if other[2] > at and other[1] < interval[2] then
        if other[1] > at then
          out[#out + 1] = { at, other[1] }
        end
        at = math.max(at, other[2])
      end
    end
    if at < interval[2] then
      out[#out + 1] = { at, interval[2] }
    end
  end
  return out
end

--- The working time of the records. A pause between two signs of somebody being there counts in full
--- when it is at most opts.idle_seconds, and not at all when it is longer: nobody knows when in it the
--- work stopped. Nothing is counted over a break in the focus, and time that two runs share is
--- counted once. A run that never got a focus event may have been behind another window, so its time
--- is an upper bound.
--- Returns { seconds, at_most (seconds on top of those), runs_unknown, idle_seconds,
--- days = { { date, seconds, at_most } ... } }, the days in local time and in order.
function M.derive(records, opts)
  local known_runs, unknown_runs = {}, {}
  for _, record in ipairs(records) do
    known_runs[record.run] = known_runs[record.run] or record.focus_events
  end
  local known, unknown = {}, {}
  for _, stretch in ipairs(stretches(records)) do
    local out = known
    if not known_runs[stretch.run] then
      out = unknown
      unknown_runs[stretch.run] = true
    end
    vim.list_extend(out, coverage.merge(stretch.active, opts.idle_seconds))
  end
  known = coverage.merge(known)
  unknown = subtract(coverage.merge(unknown), known)
  local days = {}
  local result = {
    seconds = add_days(known, days, "seconds"),
    at_most = add_days(unknown, days, "at_most"),
    runs_unknown = vim.tbl_count(unknown_runs),
    idle_seconds = opts.idle_seconds,
    days = {},
  }
  for _, date in ipairs(vim.fn.sort(vim.tbl_keys(days))) do
    result.days[#result.days + 1] = days[date]
  end
  return result
end

local function duration_text(seconds)
  local minutes = math.floor(seconds / 60 + 0.5)
  if minutes >= 60 then
    return string.format("%d h %d min", math.floor(minutes / 60), minutes % 60)
  end
  return minutes .. " min"
end

--- The lines of the answer of :HljodWorktime.
function M.report(result, skipped)
  local limit =
    string.format("(pauses up to %s min counted)", tonumber(string.format("%.2f", result.idle_seconds / 60)))
  local lines = {}
  if result.seconds > 0 or result.at_most == 0 then
    local more = result.at_most > 0 and ", and at most " .. duration_text(result.at_most) .. " more" or ""
    lines[1] = "hljod: working time " .. duration_text(result.seconds) .. more .. " " .. limit
  else
    lines[1] = "hljod: working time not known, at most " .. duration_text(result.at_most) .. " " .. limit
  end
  for _, day in ipairs(result.days) do
    local parts = {}
    if day.seconds > 0 then
      parts[1] = duration_text(day.seconds)
    end
    if day.at_most > 0 then
      parts[#parts + 1] = "at most " .. duration_text(day.at_most) .. (day.seconds > 0 and " more" or "")
    end
    lines[#lines + 1] = "  " .. day.date .. "  " .. table.concat(parts, ", ")
  end
  if result.at_most > 0 then
    lines[#lines + 1] = string.format(
      "At most: in %d session%s there were no focus events. Either Neovim had the focus all the time, or the "
        .. "terminal does not tell and time in other programs is in it (tmux needs `set -g focus-events on`).",
      result.runs_unknown,
      result.runs_unknown == 1 and "" or "s"
    )
  end
  if skipped > 0 then
    lines[#lines + 1] = skipped .. (skipped == 1 and " line" or " lines") .. " of the file could not be read"
  end
  return lines
end

-- Logging -------------------------------------------------------------------------------------------

--- The time in whole seconds; replaced by the tests.
M.clock = os.time

local KEYS = vim.api.nvim_create_namespace("hljod_worktime")

local state = {
  run = nil, -- names this Neovim in the file
  focused = true, -- until an event says otherwise
  focus_seen = false, -- whether a focus event has ever come
  open = nil, -- the piece being logged: { path, bufnr, start, seen, touched, pos, active, play, loop }
  timer = nil,
  failed = {}, -- the files that could not be written, told once
}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

--- Note that something went on from `from` to `to`.
local function note(open, name, from, to)
  local list = open[name]
  local last = list[#list]
  if last and from - last[2] <= M.BURST then
    last[2] = math.max(last[2], to)
  else
    list[#list + 1] = { from, to }
  end
end

--- Write the open piece as it is at `seen`, and go on with an empty one from there.
local function write(open)
  ---@type table<string, any>
  local record = { run = state.run, start = open.start, ["end"] = open.seen, focus_events = state.focus_seen }
  for _, name in ipairs(LISTS) do
    record[name] = {}
    for _, span in ipairs(open[name]) do
      table.insert(record[name], { span[1] - open.start, span[2] - open.start })
    end
    open[name] = {}
  end
  local nothing = open.fresh and record["end"] == record.start -- only passed through
  open.start, open.touched, open.fresh = open.seen, false, false
  if nothing then
    return
  end
  local ok, err = coverage.append_line(open.path, M.encode(record))
  if not ok and not state.failed[open.path] then
    state.failed[open.path] = true
    notify("hljod: could not write the working time: " .. tostring(err), vim.log.levels.WARN)
  end
end

--- Go on to `now`. When the clock has made a jump (the machine slept, or the clock was set), the piece
--- ends where it was last seen, and another stretch begins now.
local function advance(open, now)
  if now >= open.seen and now - open.seen <= M.GAP then
    open.seen = now
    return
  end
  write(open)
  open.start, open.seen, open.pos, open.fresh = now, now, nil, true
end

--- The heartbeat runs while the log is on and a buffer is attached (`leaving` is about not to be), and
--- also while nothing is being logged: a return to the buffer need not fire an event.
local function heartbeat(leaving)
  local wanted = false
  if config.current.worktime then
    for _, session in pairs(require("hljod.player").sessions) do
      wanted = wanted or (session.bufnr ~= nil and session.bufnr ~= leaving)
    end
  end
  if not wanted then
    if state.timer then
      state.timer:stop()
    end
    return
  end
  state.timer = state.timer or vim.uv.new_timer()
  if state.timer and not state.timer:is_active() then
    state.timer:start(M.TICK * 1000, M.TICK * 1000, vim.schedule_wrap(M.tick))
  end
end

local function begin(path, bufnr)
  local now = M.clock()
  state.open = { path = path, bufnr = bufnr, start = now, seen = now, fresh = true, active = {}, play = {}, loop = {} }
  note(state.open, "active", now, now) -- somebody came here
end

local function finish()
  local open = state.open
  if not open then
    return
  end
  state.open = nil
  local now = M.clock()
  advance(open, now)
  note(open, "active", now, now) -- and left
  write(open)
end

--- Whether the current window is a float (a prompt for a comment, the key help, a picker) over the
--- buffer that is being logged: that is still work on it. A terminal in a float is something else.
local function in_float_over(open)
  return vim.api.nvim_win_get_config(0).relative ~= ""
    and vim.bo.buftype ~= "terminal"
    and vim.fn.bufwinid(open.bufnr) ~= -1
end

--- The file and the buffer to log for, or nil: an attached buffer in the current window, with the
--- focus in this Neovim.
local function target()
  if not config.current.worktime or not state.focused then
    return nil
  end
  local bufnr = vim.api.nvim_get_current_buf()
  if state.open and bufnr ~= state.open.bufnr and in_float_over(state.open) then
    bufnr = state.open.bufnr
  end
  local session = require("hljod.player").get_session_for_buffer(bufnr)
  if session and session.bufnr == bufnr then
    return session.worktime_path, bufnr, session
  end
end

--- Begin, end or go on, as the focus and the current buffer are now.
function M.sync()
  local path, bufnr = target()
  local open = state.open
  if open and (open.path ~= path or open.bufnr ~= bufnr) then
    finish()
  end
  if path and not state.open then
    begin(path, bufnr)
  end
  heartbeat()
end

--- A key or an edit.
local function touch()
  local open = state.open
  if open then
    local now = M.clock()
    advance(open, now)
    note(open, "active", now, now)
    open.touched, open.fresh = true, false
  end
end

--- The heartbeat: how the clock and the playback have moved, and a line once a minute if there is
--- something to write.
function M.tick()
  M.sync()
  local open = state.open
  if not open then
    return
  end
  local before = open.seen
  advance(open, M.clock())
  local _, _, session = target()
  local pos = session and session.paused == false and session.last_time_pos or nil
  if pos and open.pos and pos ~= open.pos and open.seen > before and before >= open.start then
    ---@cast session -nil  (pos came from it)
    note(open, session.loop_on and "loop" or "play", before, open.seen)
    open.touched = true
  end
  open.pos = pos
  if open.touched and open.seen - open.start >= M.WRITE then
    write(open)
  end
end

--- A focus event. The first one that comes and says "gained" tells that Neovim was without the focus
--- until now, so what was begun before it is dropped when nothing had been typed.
local function on_focus(gained)
  local first = not state.focus_seen
  state.focus_seen, state.focused = true, gained
  if first and gained and state.open and state.open.fresh then
    state.open = nil
  end
  M.sync()
end

--- The buffer is no longer attached.
function M.on_detach(bufnr)
  if state.open and state.open.bufnr == bufnr then
    finish()
  end
  heartbeat(bufnr)
end

--- Turn the logging on or off, as the settings have it.
function M.setup()
  local group = vim.api.nvim_create_augroup("HljodWorktime", { clear = true })
  vim.on_key(nil, KEYS)
  if not config.current.worktime then
    M.sync()
    return
  end
  state.run = state.run or vim.fn.sha256(vim.uv.hrtime() .. " " .. vim.fn.getpid() .. " " .. os.time()):sub(1, 8)
  -- `typed` is empty for what a mapping or a script sends.
  vim.on_key(function(_, typed)
    if state.open and typed and typed ~= "" then
      touch()
    end
  end, KEYS)
  local function on(events, callback)
    vim.api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  on("FocusGained", function()
    on_focus(true)
  end)
  on("FocusLost", function()
    on_focus(false)
  end)
  on({ "VimSuspend", "VimResume" }, function(args)
    state.focused = args.event == "VimResume"
    M.sync()
  end)
  on({ "BufEnter", "WinEnter" }, function()
    M.sync()
  end)
  -- An edit without a key: a paste from the system, dictation.
  on({ "TextChanged", "TextChangedI", "TextChangedP" }, function(args)
    if state.open and args.buf == state.open.bufnr then
      touch()
    end
  end)
  on("VimLeavePre", function()
    finish()
    if state.timer then
      state.timer:stop()
    end
  end)
  M.sync() -- turned on again with the buffer already current; at startup nothing is attached yet
end

--- :HljodWorktime [minutes].
function M.show(arg)
  local minutes = config.current.worktime_idle_minutes ---@type number?
  if arg and arg ~= "" then
    minutes = tonumber(arg)
    if not minutes or not (minutes > 0 and minutes < math.huge) then
      notify("hljod: give the longest pause that counts as a number of minutes", vim.log.levels.WARN)
      return
    end
  end
  local session = require("hljod.player").get_session_for_buffer(vim.api.nvim_get_current_buf())
  if not session or not session.worktime_path then
    notify("hljod: no working time for this buffer (not attached to a recording)", vim.log.levels.WARN)
    return
  end
  if state.open then
    advance(state.open, M.clock())
    write(state.open)
  end
  if vim.uv.fs_stat(session.worktime_path) and vim.fn.filereadable(session.worktime_path) ~= 1 then
    notify("hljod: could not read the working time: " .. session.worktime_path, vim.log.levels.WARN)
    return
  end
  local records, skipped = M.read(session.worktime_path)
  local off = not config.current.worktime
  if #records == 0 and skipped == 0 then
    notify("hljod: no working time is logged for this recording" .. (off and " (the log is turned off)" or ""))
    return
  end
  local lines = M.report(M.derive(records, { idle_seconds = minutes * 60 }), skipped)
  if off then
    lines[#lines + 1] = "The log is turned off now (`worktime = false`)."
  end
  notify(table.concat(lines, "\n"))
end

return M

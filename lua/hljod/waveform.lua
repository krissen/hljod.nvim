-- Editor waveform: peaks computed once per audio file (ffmpeg decode to
-- raw PCM, max per bucket in Lua), rendered as stacked block characters
-- in a thin split window above the proofreading buffer. Position and loop span
-- are extmarks; redraws happen only when the position column changes.
local config = require("hljod.config")

local M = {}

local BLOCKS = { " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }
local SAMPLE_RATE = 44100

-- Pure peak bucketizer over raw s16le mono data (testable without ffmpeg).
function M.new_bucketizer(sample_rate, bucket_seconds)
  local samples_per_bucket = math.max(1, math.floor(sample_rate * bucket_seconds + 0.5))
  return {
    peaks = {},
    peak_max = 0,
    samples_per_bucket = samples_per_bucket,
    _carry = "",
    _bucket_max = 0,
    _count = 0,
    feed = function(self, data)
      local buffer = self._carry .. data
      local usable = #buffer - (#buffer % 2)
      for i = 1, usable, 2 do
        local b1, b2 = string.byte(buffer, i, i + 1)
        local value = b1 + b2 * 256
        if value >= 32768 then
          value = value - 65536
        end
        if value < 0 then
          value = -value
        end
        if value > self._bucket_max then
          self._bucket_max = value
        end
        self._count = self._count + 1
        if self._count >= self.samples_per_bucket then
          self.peaks[#self.peaks + 1] = self._bucket_max
          if self._bucket_max > self.peak_max then
            self.peak_max = self._bucket_max
          end
          self._bucket_max = 0
          self._count = 0
        end
      end
      self._carry = buffer:sub(usable + 1)
    end,
    finish = function(self)
      if self._count > 0 then
        self.peaks[#self.peaks + 1] = self._bucket_max
        if self._bucket_max > self.peak_max then
          self.peak_max = self._bucket_max
        end
        self._bucket_max = 0
        self._count = 0
      end
      return self.peaks, self.peak_max
    end,
  }
end

function M.peaks_from_raw(data, sample_rate, bucket_seconds)
  local bucketizer = M.new_bucketizer(sample_rate, bucket_seconds)
  bucketizer:feed(data)
  return bucketizer:finish()
end

--- Compute peaks for an audio file with ffmpeg (async, uv.spawn).
--- on_done(peaks, peak_max, err) with peaks as raw 0..32768 maxima.
function M.compute_peaks(audio_path, on_done)
  if vim.fn.exepath("ffmpeg") == "" then
    vim.schedule(function()
      on_done(nil, nil, "ffmpeg not found on PATH")
    end)
    return nil
  end
  local bucketizer = M.new_bucketizer(SAMPLE_RATE, config.current.waveform_bucket_seconds)
  local stdout = assert(vim.uv.new_pipe(false))
  local stderr = assert(vim.uv.new_pipe(false))
  local stderr_tail = {}
  local handle = nil
  local exit_code = nil
  local stdout_eof = false
  local finished = false
  -- Finish only after BOTH process exit and stdout EOF: libuv does not
  -- guarantee EOF (final chunk) has been delivered when exit fires.
  local function finish()
    if finished or exit_code == nil or not stdout_eof then
      return
    end
    finished = true
    if handle then
      handle:close()
      handle = nil
    end
    pcall(function()
      stdout:close()
    end)
    pcall(function()
      stderr:close()
    end)
    local peaks, peak_max = bucketizer:finish()
    vim.schedule(function()
      if exit_code == 0 and #peaks > 0 then
        on_done(peaks, peak_max, nil)
      else
        on_done(nil, nil, "ffmpeg peaks failed (" .. tostring(exit_code) .. "): " .. table.concat(stderr_tail, " | "))
      end
    end)
  end
  handle = vim.uv.spawn("ffmpeg", {
    args = { "-v", "error", "-i", audio_path, "-f", "s16le", "-ac", "1", "-ar", tostring(SAMPLE_RATE), "-" },
    stdio = { nil, stdout, stderr },
  }, function(code)
    exit_code = code
    finish()
  end)
  if not handle then
    vim.schedule(function()
      on_done(nil, nil, "could not spawn ffmpeg")
    end)
    return nil
  end
  stdout:read_start(function(_, data)
    if data then
      if not finished then
        bucketizer:feed(data)
      end
    else
      stdout_eof = true
      finish()
    end
  end)
  stderr:read_start(function(_, data)
    if data then
      stderr_tail[#stderr_tail + 1] = data
      while #stderr_tail > 5 do
        table.remove(stderr_tail, 1)
      end
    end
  end)
  return handle
end

-- Column <-> time mapping for a view [view_start, view_start + view_seconds).

function M.column_for_time(time, view_start, view_seconds, width)
  if width <= 0 or view_seconds <= 0 then
    return nil
  end
  local offset = time - view_start
  if offset < 0 or offset >= view_seconds then
    return nil
  end
  return math.floor(offset / view_seconds * width)
end

function M.time_for_column(column, view_start, view_seconds, width)
  return view_start + (column / width) * view_seconds
end

local function format_mmss(seconds)
  local total = math.floor(seconds + 0.5)
  return string.format("%02d:%02d", math.floor(total / 60), total % 60)
end

local function utf8_chars(text)
  local chars = {}
  local i = 1
  while i <= #text do
    local byte = text:byte(i)
    local length = 1
    if byte >= 0xF0 then
      length = 4
    elseif byte >= 0xE0 then
      length = 3
    elseif byte >= 0xC0 then
      length = 2
    end
    chars[#chars + 1] = text:sub(i, i + length - 1)
    i = i + length
  end
  return chars
end

--- Convert a 0-based character column (display cells, one per char in
--- our rendered lines) to the byte column Neovim APIs expect.
function M.char_to_byte_col(line, char_col)
  if char_col <= 0 then
    return 0
  end
  local chars = utf8_chars(line)
  local byte_col = 0
  for i = 1, math.min(char_col, #chars) do
    byte_col = byte_col + #chars[i]
  end
  return byte_col
end

local function place_label(chars, width, column, text)
  if column < 0 or column >= width then
    return
  end
  for offset, char in ipairs(utf8_chars(text)) do
    local index = column + offset - 1
    if index >= 1 and index <= width then
      chars[index] = char
    end
  end
end

--- Render the band. opts: width, rows, span_rows, time_rows, view_start,
--- view_seconds, bucket_seconds, pos, loop_a, loop_b.
--- Returns { waveform = {lines}, span = line|nil, time = line|nil }.
function M.render(peaks, peak_max, opts)
  local width = opts.width
  local rows = opts.rows
  local levels = math.max(1, rows) * 8
  local columns = {}
  for column = 0, width - 1 do
    local t0 = opts.view_start + (column / width) * opts.view_seconds
    local t1 = opts.view_start + ((column + 1) / width) * opts.view_seconds
    local first_bucket = math.floor(t0 / opts.bucket_seconds) + 1
    local last_bucket = math.max(first_bucket, math.ceil(t1 / opts.bucket_seconds))
    local value = 0
    if peaks and peak_max and peak_max > 0 then
      for bucket = first_bucket, last_bucket do
        local peak = peaks[bucket]
        if peak and peak > value then
          value = peak
        end
      end
      value = value / peak_max
    end
    local level = math.floor(value * (levels - 1)) + 1
    if level < 1 then
      level = 1
    elseif level > levels then
      level = levels
    end
    columns[column + 1] = level
  end

  local waveform_lines = {}
  for row = 0, rows - 1 do
    local chars = {}
    local base = (rows - 1 - row) * 8
    for column = 1, width do
      local chunk = math.min(8, math.max(0, columns[column] - base))
      chars[column] = BLOCKS[chunk + 1]
    end
    waveform_lines[row + 1] = table.concat(chars)
  end

  local span_line = nil
  if opts.span_rows and opts.span_rows > 0 then
    local chars = {}
    for column = 0, width - 1 do
      local t = opts.view_start + ((column + 0.5) / width) * opts.view_seconds
      local inside = opts.loop_a ~= nil and t >= opts.loop_a and t < (opts.loop_b or opts.loop_a)
      chars[column + 1] = inside and "━" or " "
    end
    span_line = table.concat(chars)
  end

  local time_line = nil
  if opts.time_rows and opts.time_rows > 0 then
    local chars = {}
    for column = 1, width do
      chars[column] = " "
    end
    place_label(chars, width, 1, format_mmss(opts.view_start))
    if opts.loop_a ~= nil then
      local start_col = M.column_for_time(opts.loop_a, opts.view_start, opts.view_seconds, width)
      local end_col = M.column_for_time(opts.loop_b or opts.loop_a, opts.view_start, opts.view_seconds, width)
      if start_col then
        place_label(chars, width, start_col + 1, format_mmss(opts.loop_a))
      end
      if end_col then
        place_label(chars, width, end_col + 1, format_mmss(opts.loop_b or opts.loop_a))
      end
    end
    if opts.pos ~= nil then
      local pos_col = M.column_for_time(opts.pos, opts.view_start, opts.view_seconds, width)
      if pos_col then
        place_label(chars, width, pos_col + 1, "▲" .. format_mmss(opts.pos))
      end
    end
    time_line = table.concat(chars)
  end

  return { waveform = waveform_lines, span = span_line, time = time_line }
end

-- Window management (one band window per session).

---@param session hljod.Session
local function effective_view(session)
  local cfg = config.current
  local width = 80
  if session.wave_win and vim.api.nvim_win_is_valid(session.wave_win) then
    width = vim.api.nvim_win_get_width(session.wave_win)
  else
    width = vim.o.columns
  end
  local view_seconds = cfg.waveform_view_seconds
  local view_start = session.wave_view_start or 0
  if session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil then
    view_seconds = math.max(view_seconds, (session.loop_b - session.loop_a) + 20)
    view_start = session.loop_a - 10
  end
  if view_start < 0 then
    view_start = 0
  end
  local duration = session.duration
  if duration and view_start + view_seconds > duration then
    view_start = math.max(0, duration - view_seconds)
  end
  return view_start, view_seconds, width
end

---@param session hljod.Session
local function band_lines(session)
  local cfg = config.current
  local view_start, view_seconds, width = effective_view(session)
  session.wave_view_start = view_start
  session.wave_view_seconds = view_seconds
  local rendered = M.render(session.peaks, session.peak_max, {
    width = width,
    rows = cfg.waveform_rows,
    span_rows = cfg.waveform_span_rows,
    time_rows = cfg.waveform_time_rows,
    view_start = view_start,
    view_seconds = view_seconds,
    bucket_seconds = cfg.waveform_bucket_seconds,
    pos = session.last_time_pos,
    loop_a = session.loop_a,
    loop_b = session.loop_b,
  })
  local lines = {}
  for _, line in ipairs(rendered.waveform) do
    lines[#lines + 1] = line
  end
  for _ = 1, cfg.waveform_span_rows do
    lines[#lines + 1] = rendered.span or string.rep(" ", width)
  end
  for _ = 1, cfg.waveform_time_rows do
    lines[#lines + 1] = rendered.time or string.rep(" ", width)
  end
  return lines, view_start, view_seconds, width
end

---@param session hljod.Session
function M.update(session)
  if not session.wave_win or not vim.api.nvim_win_is_valid(session.wave_win) then
    return false
  end
  if not session.wave_buf or not vim.api.nvim_buf_is_valid(session.wave_buf) then
    return false
  end
  local cfg = config.current
  -- Keep the play position inside the view (recenter when it leaves).
  local pos = session.last_time_pos
  if session.wave_view_start == nil then
    session.wave_view_start = 0
  end
  if pos ~= nil and not session.loop_on then
    local view = session.wave_view_seconds or cfg.waveform_view_seconds
    if pos < session.wave_view_start or pos >= session.wave_view_start + view then
      local new_start = math.max(0, pos - view / 3)
      if session.duration then
        new_start = math.min(new_start, math.max(0, session.duration - view))
      end
      session.wave_view_start = new_start
    end
  end

  -- Cache guard BEFORE rendering: most time-pos events keep the same
  -- position column, view and loop bounds, so there is nothing to do.
  local view_start, view_seconds, width = effective_view(session)
  local pos_col = nil
  if pos ~= nil then
    pos_col = M.column_for_time(pos, view_start, view_seconds, width)
  end
  if
    not session.wave_dirty
    and session.wave_last_col == pos_col
    and session.wave_last_view_start == view_start
    and session.wave_last_width == width
    and session.wave_last_loop_a == session.loop_a
    and session.wave_last_loop_b == session.loop_b
    and session.wave_last_duration == session.duration
    and session.peaks == session.wave_rendered_peaks
    and session.wave_last_buf == session.wave_buf
  then
    return true
  end

  local lines = band_lines(session)
  session.wave_last_col = pos_col
  session.wave_last_view_start = view_start
  session.wave_last_width = width
  session.wave_last_loop_a = session.loop_a
  session.wave_last_loop_b = session.loop_b
  session.wave_last_duration = session.duration
  session.wave_rendered_peaks = session.peaks
  session.wave_last_buf = session.wave_buf
  session.wave_dirty = false

  vim.bo[session.wave_buf].modifiable = true
  vim.api.nvim_buf_set_lines(session.wave_buf, 0, -1, false, lines)
  vim.bo[session.wave_buf].modifiable = false

  local ns = M.namespace()
  vim.api.nvim_buf_clear_namespace(session.wave_buf, ns, 0, -1)
  if pos_col ~= nil then
    for row = 0, cfg.waveform_rows - 1 do
      local line = lines[row + 1] or ""
      vim.api.nvim_buf_set_extmark(session.wave_buf, ns, row, M.char_to_byte_col(line, pos_col), {
        end_col = M.char_to_byte_col(line, pos_col + 1),
        hl_group = cfg.waveform_pos_hl,
      })
    end
  end
  if session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil then
    local a_col = M.column_for_time(session.loop_a, view_start, view_seconds, width)
    local b_col = M.column_for_time(session.loop_b, view_start, view_seconds, width)
    if a_col ~= nil and b_col ~= nil and b_col > a_col then
      for row = 0, #lines - 1 do
        local line = lines[row + 1] or ""
        vim.api.nvim_buf_set_extmark(session.wave_buf, ns, row, M.char_to_byte_col(line, a_col), {
          end_col = M.char_to_byte_col(line, b_col),
          hl_group = cfg.waveform_loop_hl,
        })
      end
    end
  end
  return true
end

local namespace_id = nil
function M.namespace()
  if not namespace_id then
    namespace_id = vim.api.nvim_create_namespace("hljod_waveform")
  end
  return namespace_id
end

---@param session hljod.Session
function M.close(session)
  if session.wave_win and vim.api.nvim_win_is_valid(session.wave_win) then
    local wave_win = session.wave_win
    session.wave_win = nil
    if #vim.api.nvim_list_wins() > 1 then
      pcall(vim.api.nvim_win_close, wave_win, true)
    end
  end
  if session.wave_buf and vim.api.nvim_buf_is_valid(session.wave_buf) then
    local buf = session.wave_buf
    session.wave_buf = nil
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

--- Open (or reuse) the band window for a session and draw it.
--- The proof window keeps focus.
---@param session hljod.Session
function M.open(session)
  local height = config.waveform_height()
  if height <= 0 then
    return false
  end
  if session.wave_win and vim.api.nvim_win_is_valid(session.wave_win) then
    if vim.api.nvim_win_get_height(session.wave_win) ~= height then
      -- deprecated from Neovim 0.13, whose replacement the supported versions lack
      ---@diagnostic disable-next-line: deprecated
      vim.api.nvim_win_set_height(session.wave_win, height)
    end
    return M.update(session)
  end
  local previous_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  session.wave_buf = buf
  vim.cmd("topleft " .. tostring(height) .. "split")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].cursorline = false
  session.wave_win = win
  vim.api.nvim_set_current_win(previous_win)
  return M.update(session)
end

--- Start peak computation for a session exactly once (async).
--- Peaks are derived from the audio file, so they belong to the
--- session identity, not to the buffer that started the
--- computation: accept them while this session object is still the
--- registered session for its audio, whatever buffer is attached
--- now. A rejected or failed computation clears peaks_started so a
--- later ensure_peaks can recompute.
---@param session hljod.Session
function M.ensure_peaks(session)
  if session.peaks_started then
    return
  end
  session.peaks_started = true
  local player = require("hljod.player")
  M.compute_peaks(session.audio, function(peaks, peak_max, err)
    if player.sessions[session.key] ~= session then
      session.peaks_started = false
      return
    end
    if err then
      session.peaks_started = false
      session.peaks = nil
      session.peak_max = nil
      if not session.peaks_warned then
        session.peaks_warned = true
        vim.notify("hljod: " .. err, vim.log.levels.WARN, { title = "hljod" })
      end
    else
      session.peaks = peaks
      session.peak_max = peak_max
    end
    M.update(session)
  end)
end

return M

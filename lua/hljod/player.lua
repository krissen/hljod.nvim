-- mpv process lifecycle and playback commands, one session per audio file.
local config = require("hljod.config")
local ipc_module = require("hljod.ipc")
local parser = require("hljod.parser")

local M = {}
M.sessions = {}

local OBSERVE_TIME_POS_ID = 1

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

local function audio_key(audio_path)
  return vim.fn.fnamemodify(audio_path, ":p")
end

function M.socket_path_for(audio_path)
  local hash = vim.fn.sha256(audio_key(audio_path)):sub(1, 8)
  return "/tmp/hljod-" .. hash .. ".sock"
end

function M.get_session_for_buffer(bufnr)
  local key = vim.b[bufnr].hljod_audio_key
  if key then
    return M.sessions[key]
  end
  return nil
end

local function session_buffers(session)
  local buffers = {}
  for bufnr in pairs(session.buffers) do
    buffers[#buffers + 1] = bufnr
  end
  table.sort(buffers)
  return buffers
end
M.session_buffers = session_buffers

--- Rebuild segments and the time table from a buffer's current lines.
function M.rebuild_table(session, bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  session.segments = parser.parse_lines(lines)
  session.time_table = parser.build_time_table(session.segments)
  session.lines = lines
  return session.segments
end

local function new_session(paths)
  local session = {
    key = audio_key(paths.audio),
    audio = paths.audio,
    korr_path = nil,
    original_srt = paths.original_srt,
    revised_srt = paths.revised_srt,
    socket_path = M.socket_path_for(paths.audio),
    buffers = {},
    job = nil,
    proc_dead = true,
    ipc = nil,
    duration = nil,
    last_time_pos = nil,
    current_lnum = nil,
    segments = {},
    time_table = {},
    lines = {},
    loop_on = false,
    loop_a = nil,
    loop_b = nil,
    follow_cursor = false,
    log_tail = {},
  }
  return session
end

--- Attach a buffer to the session for its derived audio file.
--- Returns the session, or nil (with a notification) when no audio exists.
function M.attach_buffer(bufnr, audio_override)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return nil
  end
  local paths = config.derive_paths(name)
  if audio_override then
    paths.audio = audio_override
  end
  if not paths.audio then
    notify("no audio file found for " .. vim.fn.fnamemodify(name, ":t"), vim.log.levels.ERROR)
    return nil
  end
  local key = audio_key(paths.audio)
  local session = M.sessions[key]
  if not session then
    session = new_session(paths)
    M.sessions[key] = session
  end
  session.korr_path = name
  session.buffers[bufnr] = true
  vim.b[bufnr].hljod_audio_key = key
  M.rebuild_table(session, bufnr)
  return session
end

function M.detach_buffer(bufnr)
  local session = M.get_session_for_buffer(bufnr)
  vim.b[bufnr].hljod_audio_key = nil
  if not session then
    return
  end
  session.buffers[bufnr] = nil
  if next(session.buffers) == nil and session.job then
    M.stop(session)
  else
    session.buffers[bufnr] = nil
  end
end

local function mpv_args(session)
  local cfg = config.current
  local args = {
    "mpv",
    "--idle=yes",
    "--pause",
    "--keep-open=yes",
    "--input-ipc-server=" .. session.socket_path,
    "--audio-pitch-correction=yes",
  }
  if cfg.window then
    args[#args + 1] = "--force-window=yes"
    args[#args + 1] = "--lavfi-complex=[aid1] asplit [t1] [ao] ; [t1] showwaves=s=900x160:mode=cline [vo]"
  else
    args[#args + 1] = "--force-window=no"
    args[#args + 1] = "--no-video"
  end
  for _, extra in ipairs(cfg.mpv_args_extra) do
    args[#args + 1] = extra
  end
  args[#args + 1] = session.audio
  return args
end

local function cleanup_session(session)
  session.job = nil
  session.proc_dead = true
  session.duration = nil
  session.last_time_pos = nil
  session.current_lnum = nil
  session.loop_on = false
  session.loop_a = nil
  session.loop_b = nil
  if vim.fn.filereadable(session.socket_path) == 1 or vim.fn.getftype(session.socket_path) ~= "" then
    vim.uv.fs_unlink(session.socket_path)
  end
  if M.sessions[session.key] == session then
    M.sessions[session.key] = nil
  end
end

local function on_time_pos(session, data)
  if type(data) ~= "number" then
    session.last_time_pos = nil
    session.current_lnum = nil
    return
  end
  session.last_time_pos = data
  local entry = parser.line_for_time(session.time_table, data)
  session.current_lnum = entry and entry.lnum or nil
end

function M.get_property(session, name, cb)
  session.ipc:send({ "get_property", name }, cb)
end

function M.set_property(session, name, value, cb)
  session.ipc:send({ "set_property", name, value }, cb)
end

local function launch(session)
  local args = mpv_args(session)
  session.proc_dead = false
  session.job = vim.fn.jobstart(args, {
    on_stdout = function(_, data)
      for _, line in ipairs(data or {}) do
        if line ~= "" then
          session.log_tail[#session.log_tail + 1] = line
          if #session.log_tail > 50 then
            table.remove(session.log_tail, 1)
          end
        end
      end
    end,
    on_stderr = function(_, data)
      for _, line in ipairs(data or {}) do
        if line ~= "" then
          session.log_tail[#session.log_tail + 1] = line
          if #session.log_tail > 50 then
            table.remove(session.log_tail, 1)
          end
        end
      end
    end,
    on_exit = function()
      vim.schedule(function()
        if session.ipc then
          local client = session.ipc
          session.ipc = nil
          client:close()
        end
        cleanup_session(session)
        for _, bufnr in ipairs(session_buffers(session)) do
          -- Buffers stay attached for a restart; only stop state is cleared.
          local _ = bufnr
        end
      end)
    end,
  })
  if session.job <= 0 then
    session.proc_dead = true
    notify("could not start mpv", vim.log.levels.ERROR)
    return false
  end
  local client = ipc_module.new()
  session.ipc = client
  client:connect(session.socket_path, {
    on_connect = function()
      client:observe(OBSERVE_TIME_POS_ID, "time-pos", function(data)
        on_time_pos(session, data)
      end)
      M.get_property(session, "duration", function(err, data)
        if not err and type(data) == "number" then
          session.duration = data
        end
      end)
    end,
    on_error = function(message)
      session.connect_error = message
      notify(message, vim.log.levels.ERROR)
      if session.job then
        vim.fn.jobstop(session.job)
      end
    end,
  })
  return true
end

--- Start mpv for the session attached to bufnr. Returns true when a start
--- was initiated (connection completes asynchronously), false on refusal.
function M.start(bufnr)
  local session = M.get_session_for_buffer(bufnr) or M.attach_buffer(bufnr)
  if not session then
    return false
  end
  if session.job then
    return true
  end
  if vim.fn.exepath("mpv") == "" then
    notify("mpv not found on PATH", vim.log.levels.ERROR)
    return false
  end
  local socket_path = session.socket_path
  ipc_module.probe(socket_path, function(connectable)
    if connectable then
      local type_ = vim.fn.getftype(socket_path)
      if type_ ~= "" then
        notify("mpv socket already in use: " .. socket_path, vim.log.levels.ERROR)
      end
      return
    end
    if vim.fn.getftype(socket_path) ~= "" then
      vim.uv.fs_unlink(socket_path)
    end
    if not M.sessions[session.key] and session.job == nil then
      M.sessions[session.key] = session
    end
    session.buffers[bufnr] = true
    vim.b[bufnr].hljod_audio_key = session.key
    launch(session)
  end)
  return true
end

--- Stop mpv for a session (or the session of bufnr when given a number).
function M.stop(session_or_bufnr)
  local session = session_or_bufnr
  if type(session_or_bufnr) == "number" then
    session = M.get_session_for_buffer(session_or_bufnr)
  end
  if not session then
    return
  end
  local client = session.ipc
  local job = session.job
  if client and client.connected then
    client:send({ "quit" })
  end
  vim.defer_fn(function()
    if session.ipc then
      local closing = session.ipc
      session.ipc = nil
      closing:close()
    end
    if job and vim.fn.jobwait({ job }, 0)[1] == -1 then
      vim.fn.jobstop(job)
    end
  end, 100)
  if not job then
    cleanup_session(session)
  end
end

local function require_session(session_or_bufnr)
  local session = session_or_bufnr
  if type(session_or_bufnr) == "number" then
    session = M.get_session_for_buffer(session_or_bufnr)
  end
  if not session then
    notify("hljod: no session for this buffer", vim.log.levels.WARN)
  end
  return session
end

function M.toggle_pause(session_or_bufnr, cb)
  local session = require_session(session_or_bufnr)
  if session then
    session.ipc:send({ "cycle", "pause" }, cb)
  end
end

function M.set_pause(session_or_bufnr, paused, cb)
  local session = require_session(session_or_bufnr)
  if session then
    M.set_property(session, "pause", paused, cb)
  end
end

function M.seek_absolute(session_or_bufnr, time, cb)
  local session = require_session(session_or_bufnr)
  if session then
    session.ipc:send({ "seek", time, "absolute+exact" }, cb)
  end
end

function M.seek_relative(session_or_bufnr, delta, cb)
  local session = require_session(session_or_bufnr)
  if session then
    session.ipc:send({ "seek", delta, "relative+exact" }, cb)
  end
end

local function clamp_speed(factor)
  local cfg = config.current
  return math.max(cfg.speed_min, math.min(cfg.speed_max, factor))
end

function M.set_speed(session_or_bufnr, factor, cb)
  local session = require_session(session_or_bufnr)
  if session then
    M.set_property(session, "speed", clamp_speed(factor), cb)
  end
end

function M.set_speed_percent(session_or_bufnr, percent, cb)
  M.set_speed(session_or_bufnr, percent / 100, cb)
end

--- Additive percentage-point step (100 -> 103 -> 106), per ORDER 2.
function M.speed_step(session_or_bufnr, delta_percent, cb)
  local session = require_session(session_or_bufnr)
  if not session then
    return
  end
  local cfg = config.current
  M.get_property(session, "speed", function(err, data)
    local percent = 100
    if not err and type(data) == "number" then
      percent = math.floor(data * 100 + 0.5)
    end
    local next_percent = percent + delta_percent
    next_percent =
      math.max(math.floor(cfg.speed_min * 100 + 0.5), math.min(math.floor(cfg.speed_max * 100 + 0.5), next_percent))
    M.set_property(session, "speed", next_percent / 100, cb)
  end)
end

function M.segment_for_line(session, lnum)
  for _, segment in ipairs(session.segments) do
    if segment.lnum == lnum then
      return segment
    end
  end
  return nil
end

--- Seek to the start of the segment on the cursor line and play.
function M.play_from_line(bufnr, cb)
  local session = require_session(bufnr)
  if not session then
    return
  end
  M.rebuild_table(session, bufnr)
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local segment = M.segment_for_line(session, lnum)
  if not segment then
    -- Fall back to the segment that owns the cursor position by time order:
    -- nearest preceding segment when the cursor sits on a non-segment line.
    for i = #session.segments, 1, -1 do
      if session.segments[i].lnum <= lnum then
        segment = session.segments[i]
        break
      end
    end
  end
  if not segment then
    notify("hljod: no segment on this line", vim.log.levels.WARN)
    return
  end
  session.ipc:send({ "seek", segment.start, "absolute+exact" }, function(err)
    if not err then
      M.set_property(session, "pause", false, cb)
    elseif cb then
      cb(err)
    end
  end)
end

--- Seek to zero and play.
function M.play_from_start(session_or_bufnr, cb)
  local session = require_session(session_or_bufnr)
  if not session then
    return
  end
  session.ipc:send({ "seek", 0, "absolute+exact" }, function(err)
    if not err then
      M.set_property(session, "pause", false, cb)
    elseif cb then
      cb(err)
    end
  end)
end

return M

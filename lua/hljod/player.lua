-- mpv process lifecycle and playback commands, one session per audio file.
local config = require("hljod.config")
local coverage = require("hljod.coverage")
local diagnostics = require("hljod.diagnostics")
local mark_display = require("hljod.mark_display")
local diff = require("hljod.diff")
local follow = require("hljod.follow")
local ipc_module = require("hljod.ipc")
local parser = require("hljod.parser")
local paths = require("hljod.paths")
local status = require("hljod.status")
local subs = require("hljod.subs")
local waveform = require("hljod.waveform")
local worktime = require("hljod.worktime")

local M = {}
---@type table<string, hljod.Session>
M.sessions = {}

local OBSERVE_TIME_POS_ID = 1
local OBSERVE_PAUSE_ID = 2
local OBSERVE_SPEED_ID = 3

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

--- Short action notification. The stable opts.id lets
--- snacks.nvim replace the previous message of the same kind instead
--- of stacking; plain vim.notify simply ignores the id.
local function action_notify(kind, message)
  local setting = config.current.notify
  if setting == false then
    return
  end
  if type(setting) == "table" and setting[kind] == false then
    return
  end
  vim.notify(message, vim.log.levels.INFO, { title = "hljod", id = "hljod-" .. kind })
end

local function audio_key(audio_path)
  return paths.normalize(audio_path) or vim.fn.fnamemodify(audio_path, ":p")
end

function M.socket_path_for(audio_path)
  local hash = vim.fn.sha256(audio_key(audio_path)):sub(1, 8)
  return "/tmp/hljod-" .. hash .. ".sock"
end

---@return hljod.Session?
function M.get_session_for_buffer(bufnr)
  local key = vim.b[bufnr].hljod_audio_key
  if key then
    return M.sessions[key]
  end
  return nil
end

---@param session hljod.Session
local function session_buffer(session)
  if session and session.bufnr and vim.api.nvim_buf_is_valid(session.bufnr) then
    return session.bufnr
  end
  return nil
end

local function session_buffers(session)
  local bufnr = session_buffer(session)
  if bufnr then
    return { bufnr }
  end
  return {}
end
M.session_buffers = session_buffers

--- Guard for async callbacks. Returns false when the callback should stop.
---@param session hljod.Session
---@param proc hljod.Process?
function M.callback_live(session, proc, bufnr, err)
  if err ~= nil then
    return false
  end
  if type(session) ~= "table" then
    return false
  end
  if proc ~= nil and session.process ~= proc then
    return false
  end
  if bufnr ~= nil then
    if not vim.api.nvim_buf_is_valid(bufnr) or session.bufnr ~= bufnr then
      return false
    end
  end
  if bufnr == nil and proc == nil and session.bufnr == nil then
    return false
  end
  return true
end

--- Property generations: several kinds of user action write the
--- same mpv property (play_from_line's unpause and the pause key
--- both write pause; a play seek and a seek keypress both write
--- position), so supersession follows the property, not the action
--- name: the latest user action per property wins. begin_writes
--- bumps the generation of every property the action will write
--- and returns a token; each chain step checks writes_live for the
--- property it is about to write and stops, reporting "superseded"
--- through chain_abort, when a newer user action wrote that
--- property in the meantime. Generations
--- live on the session, not the process: actions are issued while
--- connecting (socket probe running, no process yet) and queue;
--- belonging to the current process is callback_live's job. They
--- are monotonic per session and never reset (survives process
--- changes and detach; a stale token can never collide).
---@param session hljod.Session
function M.writes_live(session, token, property)
  return session ~= nil
    and token ~= nil
    and token[property] ~= nil
    and session.property_generation ~= nil
    and session.property_generation[property] == token[property]
end

M.SUPERSEDED_ERR = "superseded"
M.STALE_ERR = "stale"

--- Guard for one step of an action chain. Returns nil when the step
--- may proceed, otherwise the error the chain reports to its caller:
--- mpv's own error, STALE_ERR when the process or buffer changed, or
--- SUPERSEDED_ERR when a newer user action wrote the property. An
--- abandoned chain never reports success.
---@param session hljod.Session
---@param proc hljod.Process?
function M.chain_abort(session, proc, bufnr, err, token, property)
  if err ~= nil then
    return err
  end
  if not M.callback_live(session, proc, bufnr, nil) then
    return M.STALE_ERR
  end
  if not M.writes_live(session, token, property) then
    return M.SUPERSEDED_ERR
  end
  return nil
end

--- chain_abort for every property the action's token covers: a step
--- that waited (for the duration, say) must not write on after a newer
--- action took over any of them.
---@param session hljod.Session
---@param proc hljod.Process?
local function chain_abort_any(session, proc, bufnr, err, token)
  for property in pairs(token or {}) do
    local abort = M.chain_abort(session, proc, bufnr, err, token, property)
    if abort then
      return abort
    end
  end
  return nil
end

---@param session hljod.Session
---@return table<string, integer>
local function begin_writes(session, properties)
  session.property_generation = session.property_generation or {}
  local token = {}
  for _, property in ipairs(properties) do
    if property == "position" or property == "pause" then
      -- Any other writer of position or pause ends a play-once boundary.
      session.play_until = nil
    end
    session.property_generation[property] = (session.property_generation[property] or 0) + 1
    token[property] = session.property_generation[property]
  end
  return token
end

--- Add the pause write to a token made without it (the loop key decides
--- its direction after it has been pressed).
---@param session hljod.Session
local function claim_pause(session, token)
  token.pause = begin_writes(session, { "pause" }).pause
end

--- Tell listeners that what depends on the segment table or the duration
--- changed (the annotation display maps starts to lines through both).
--- User event HljodSegmentsChanged, data = { bufnr = ... }.
local function announce_segments_changed(bufnr)
  vim.api.nvim_exec_autocmds("User", { pattern = "HljodSegmentsChanged", data = { bufnr = bufnr }, modeline = false })
end

--- Set the known duration; a change is announced for the session's buffers.
---@param session hljod.Session
local function set_duration(session, value)
  if session.duration == value then
    return
  end
  session.duration = value
  for _, bufnr in ipairs(session_buffers(session)) do
    announce_segments_changed(bufnr)
  end
end

M.set_duration = set_duration

local function buffer_speed_choice(bufnr)
  local value = vim.b[bufnr].hljod_speed
  if type(value) == "number" then
    return value
  end
  return 1.0
end

local function buffer_follow_choice(bufnr)
  local value = vim.b[bufnr].hljod_follow
  if type(value) == "boolean" then
    return value
  end
  return config.current.follow_cursor
end

---@param session hljod.Session
function M.buf_state(session, bufnr)
  if not session then
    return nil
  end
  bufnr = bufnr or session.bufnr
  if bufnr and session.bufnr == bufnr then
    return session
  end
  return nil
end

--- The per-segment status of the bound buffer's coverage, derived with
--- the same inputs for the winbar share and for the jump to unreviewed
--- segments, so the two cannot disagree. Only closed spans count (the
--- span being listened to is counted once it closes). nil when no
--- coverage is loaded.
---@param session hljod.Session
local function coverage_derive(session)
  if not session.bufnr or not session.coverage_spans then
    return nil
  end
  local cfg = config.current
  return coverage.derive(session.segments or {}, session.coverage_spans, {
    max_speed = cfg.coverage_max_speed,
    duration = session.duration,
    last_seconds = cfg.srt_last_seconds,
  })
end

--- Recompute the listened share from the loaded spans and the segments.
---@param session hljod.Session
local function coverage_recompute(session)
  local result = coverage_derive(session)
  if not result then
    session.coverage_percent = nil
    return
  end
  session.coverage_percent = result.percent
  status.update(session)
end

--- Load the coverage file once per binding (a malformed line is skipped
--- with one warning per load).
---@param session hljod.Session
local function coverage_load(session)
  if session.coverage_spans ~= nil or not session.coverage_path then
    return
  end
  local spans, skipped = coverage.read(session.coverage_path)
  session.coverage_spans = spans
  if skipped > 0 then
    notify(
      "hljod: skipped " .. skipped .. " unreadable line(s) in " .. vim.fn.fnamemodify(session.coverage_path, ":t"),
      vim.log.levels.WARN
    )
  end
end

--- Append a closed span to the coverage file and to the loaded spans.
---@param session hljod.Session
local function coverage_record(session, span)
  if not span or not session.coverage_path then
    return
  end
  span.created = coverage.timestamp()
  local ok, err = coverage.append(session.coverage_path, span)
  if not ok then
    notify("hljod: could not write coverage: " .. tostring(err), vim.log.levels.WARN)
    return
  end
  coverage_load(session)
  session.coverage_spans[#session.coverage_spans + 1] = span
  coverage_recompute(session)
end

--- Close the open span, if any, and record it.
---@param session hljod.Session
local function coverage_close(session)
  if session.coverage_tracker then
    coverage_record(session, coverage.close(session.coverage_tracker))
  end
end

--- The speed mpv reports, not the one last requested: a refused or
--- not yet applied speed change must not label a span.
---@param session hljod.Session
local function coverage_speed(session)
  return session.mpv_speed or 1.0
end

local function coverage_mode(session)
  return session.loop_on and "loop" or "play"
end

--- Rebuild segments and the time table from a buffer's current lines.
---@param session hljod.Session
function M.rebuild_table(session, bufnr)
  bufnr = bufnr or session.bufnr
  if not session or session.bufnr ~= bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return session and session.segments or {}
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  session.segments = parser.parse_lines(lines, session.clip_labels)
  session.time_table = parser.build_time_table(session.segments)
  session.lines = lines
  session.table_tick = vim.api.nvim_buf_get_changedtick(bufnr)
  session.ref_lines = nil
  if session.compare_on then
    -- The pairing of machine cues with proofreading lines depends on the
    -- line timestamps; a stale reference shows changes a fresh toggle
    -- does not.
    diff.set_overlay(session, bufnr, true)
  end
  if session.loop_on then
    follow.apply_loop_range(session)
  end
  -- Rebuilt segments may have gained/lost continuation lines: force
  -- the current-line marking to be recomputed on the next event (and
  -- immediately, when a position is already known).
  session.current_lnum = nil
  session.marks_dirty = true
  if session.last_time_pos ~= nil then
    follow.on_time_pos(session, { move_cursor = false })
  end
  coverage_load(session)
  coverage_recompute(session)
  announce_segments_changed(bufnr)
  return session.segments
end

--- Rebuild the segment table only when the buffer changed since the last
--- build (its changedtick moved). For user actions that map the cursor or
--- a time to a segment: a macro or a callback can edit the buffer and act
--- before TextChanged has rebuilt the table. An unchanged buffer is left
--- alone, so nothing a rebuild redoes (the compare overlay a user turned
--- off by hand) is touched.
---@param session hljod.Session
function M.refresh_table(session, bufnr)
  bufnr = bufnr or (session and session.bufnr)
  if session and bufnr and session.bufnr == bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    if session.table_tick ~= vim.api.nvim_buf_get_changedtick(bufnr) then
      return M.rebuild_table(session, bufnr)
    end
  end
  return session and session.segments or {}
end

-- Central command dispatch: the ONE place that touches session.ipc.
-- States: "idle" (attached, never started), "connecting" (start/probe/
-- connect in flight; commands queue FIFO and flush on connect),
-- "connected", "dead" (mpv died or connect failed), "stopped".
-- In idle/dead/stopped commands fail via cb with NOT_RUNNING_ERR and a
-- single notification per state entry, never a Lua error. Every public
-- playback action in every module goes through dispatch (directly or
-- via session.send_command), so there are no per-call-site nil checks.
local NOT_RUNNING_ERR = "mpv is not running"

---@param session hljod.Session
local function fail_queue(session, err)
  local queue = session.command_queue
  session.command_queue = {}
  for _, item in ipairs(queue) do
    if item.cb then
      local cb = item.cb ---@cast cb -nil
      vim.schedule(function()
        cb(err)
      end)
    end
  end
end

--- The not-running warning, once per state entry (set_state clears the
--- flag on connect) and never after an explicit stop.
---@param session hljod.Session
local function warn_not_running(session)
  if not session.not_running_warned and not session.stop_requested then
    session.not_running_warned = true
    notify("hljod: mpv not running: :HljodStart or play", vim.log.levels.WARN)
  end
end

local function dispatch(session, command, cb)
  if session.state == "connected" then
    session.ipc:send(command, cb)
    return true
  end
  if session.state == "connecting" then
    session.command_queue[#session.command_queue + 1] = { command = command, cb = cb }
    return true
  end
  warn_not_running(session)
  if cb then
    vim.schedule(function()
      cb(NOT_RUNNING_ERR)
    end)
  end
  return false
end
M.dispatch = dispatch
M.NOT_RUNNING_ERR = NOT_RUNNING_ERR

---@param session hljod.Session
local function flush_queue(session)
  local queue = session.command_queue
  session.command_queue = {}
  for _, item in ipairs(queue) do
    dispatch(session, item.command, item.cb)
  end
end

---@param session hljod.Session
local function set_state(session, state)
  session.state = state
  if state == "connected" then
    session.not_running_warned = false
    flush_queue(session)
  elseif state == "dead" or state == "stopped" then
    fail_queue(session, NOT_RUNNING_ERR)
  end
end

---@class hljod.Span
---@field from number
---@field to? number

--- One per audio file, made by new_session; detach clears what belongs to the buffer.
---@class hljod.Session
---@field key string
---@field audio string
---@field socket_path string
---@field proof_path? string
---@field worktime_path? string
---@field coverage_path string
---@field original_srt? string
---@field revised_srt? string
---@field bufnr? integer
---@field segments hljod.Segment[]
---@field time_table hljod.TimeEntry[]
---@field lines string[]
---@field current_lnum? integer
---@field table_tick? integer
---@field marks_dirty? boolean
---@field cursor_pending? boolean
---@field process? hljod.Process
---@field job? integer
---@field proc_dead boolean
---@field ipc hljod.Ipc
---@field state "idle"|"connecting"|"connected"|"dead"|"stopped"
---@field command_queue { command: any[], cb?: function }[]
---@field send_command fun(command: any[], cb?: function): boolean?
---@field property_generation table<string, integer>
---@field not_running_warned boolean
---@field generation integer
---@field start_generation integer
---@field cleaned? boolean
---@field stop_requested? boolean
---@field restart_pending? boolean
---@field pending_play? { run: fun(), cb?: function }
---@field lifecycle_start? fun(bufnr: integer)
---@field finish_connect? function
---@field duration? number
---@field last_time_pos? number
---@field paused? boolean
---@field pause_note? { pos: number, moves: integer, moved: boolean }
---@field resume_pending? { token: table<string, integer>, at: integer }
---@field play_span? hljod.Span
---@field play_until? hljod.Span
---@field own_seeks? integer
---@field seeks_unanswered? integer
---@field moves? integer
---@field mpv_speed? number
---@field speed_cache? number
---@field speed_choice? number
---@field follow_cursor? string|boolean
---@field coverage_tracker hljod.Tracker
---@field coverage_spans? table[]
---@field coverage_percent? number
---@field loop_on boolean
---@field loop_a? number
---@field loop_b? number
---@field sub_ids? { revised?: integer, original?: integer }
---@field subs_ready? boolean
---@field pending_sub_reload? boolean
---@field check_due? boolean
---@field save_check_failed? boolean
---@field corrections_warned? string
---@field machine_cache? { path: string, key: string?, segments: table[]? }
---@field clip_labels? table<string, boolean>
---@field compare_on? boolean
---@field diff_warned? boolean
---@field ref_lines? string[]
---@field ref_base? string[]
---@field pause_ref? integer|string[]|false  the fetch under way, its lines, or false when it failed
---@field peaks? number[]
---@field peak_max? number
---@field peaks_started? boolean
---@field peaks_warned? boolean
---@field wave_buf? integer
---@field wave_win? integer
---@field wave_dirty? boolean
---@field wave_view_start? number
---@field wave_view_seconds? number
---@field wave_last_col? integer
---@field wave_last_view_start? number
---@field wave_last_width? integer
---@field wave_last_loop_a? number
---@field wave_last_loop_b? number
---@field wave_last_duration? number
---@field wave_rendered_peaks? number[]
---@field wave_last_buf? integer

---@param layout hljod.Layout
---@return hljod.Session
local function new_session(layout)
  local session = {
    key = audio_key(layout.audio),
    audio = layout.audio,
    proof_path = nil,
    original_srt = layout.original_srt,
    revised_srt = layout.revised_srt,
    socket_path = M.socket_path_for(layout.audio),
    bufnr = nil,
    segments = {},
    time_table = {},
    lines = {},
    current_lnum = nil,
    ref_lines = nil,
    process = nil,
    job = nil,
    proc_dead = true,
    ipc = ipc_module.new(),
    state = "idle",
    command_queue = {},
    property_generation = {},
    not_running_warned = false,
    generation = 0,
    start_generation = 0,
    duration = nil,
    last_time_pos = nil,
    paused = nil,
    coverage_path = layout.coverage,
    coverage_tracker = coverage.new_tracker(),
    coverage_spans = nil,
    coverage_percent = nil,
    loop_on = false,
    loop_a = nil,
    loop_b = nil,
    follow_cursor = config.current.follow_cursor,
    speed_cache = 1.0,
    speed_choice = 1.0,
    sub_ids = nil,
    subs_ready = nil,
    pending_sub_reload = nil,
  }
  session.send_command = function(command, cb)
    return dispatch(session, command, cb)
  end
  return session
end

--- One per mpv started for a session.
---@class hljod.Process
---@field session hljod.Session
---@field generation integer
---@field start_generation integer
---@field job? integer
---@field ipc hljod.Ipc
---@field owns_socket boolean
---@field stop_requested boolean
---@field load_failed boolean
---@field load_error_notified boolean
---@field connect_error? string
---@field log_tail string[]
---@field speed_target_touched boolean
---@field subs_generation integer
---@field cleaned boolean

---@return hljod.Process
---@param session hljod.Session
local function new_process(session, generation, start_generation)
  return {
    session = session,
    generation = generation,
    start_generation = start_generation,
    job = nil,
    ipc = ipc_module.new(),
    owns_socket = false,
    stop_requested = false,
    load_failed = false,
    load_error_notified = false,
    connect_error = nil,
    log_tail = {},
    speed_target_touched = false,
    subs_generation = 0,
    cleaned = false,
  }
end

--- Attach a buffer to the session for its derived audio file.
--- Returns the session, or nil (with a notification) when no audio exists.
--- An explicit audio override is stored on the buffer and survives
--- stop/restart; only detach or a new explicit override replaces it.
---@return hljod.Session?
function M.attach_buffer(bufnr, audio_override)
  -- plan (no side effects)
  local raw_name = vim.api.nvim_buf_get_name(bufnr)
  local name = paths.normalize(raw_name) or raw_name
  local explicit = paths.normalize(audio_override)
  local chosen = explicit or paths.normalize(vim.b[bufnr].hljod_audio_override)
  local derived = name ~= "" and config.derive_paths(name) or nil
  if derived and chosen and chosen ~= "" then
    derived.audio = chosen
  end
  local key = (derived and derived.audio) and audio_key(derived.audio) or nil
  local old_key = vim.b[bufnr].hljod_audio_key
  local existing = key and M.sessions[key] or nil

  -- validate (no state writes)
  if name == "" then
    return nil
  end
  if not derived or not derived.audio then
    notify("no audio file found for " .. vim.fn.fnamemodify(name, ":t"), vim.log.levels.ERROR)
    return nil
  end
  if existing and existing.bufnr and existing.bufnr ~= bufnr and vim.api.nvim_buf_is_valid(existing.bufnr) then
    local owner = vim.api.nvim_buf_get_name(existing.bufnr)
    notify(
      "hljod: audio is already attached to " .. vim.fn.fnamemodify(owner, ":t") .. "; one buffer per audio file",
      vim.log.levels.WARN
    )
    return nil
  end

  -- commit
  ---@cast key -nil  (derived.audio was checked above)
  if old_key and old_key ~= key then
    M.detach_buffer(bufnr)
    -- Detach clears the buffer choice; restore the chosen value.
    if chosen and chosen ~= "" then
      vim.b[bufnr].hljod_audio_override = chosen
    end
  end
  if explicit then
    vim.b[bufnr].hljod_audio_override = explicit
  end
  local session = M.sessions[key]
  if not session then
    session = new_session(derived)
    M.sessions[key] = session
  end
  session.proof_path = name
  if session.coverage_path ~= derived.coverage then
    session.coverage_path = derived.coverage
    session.coverage_spans = nil
  end
  session.worktime_path = derived.worktime
  session.original_srt = derived.original_srt
  session.revised_srt = derived.revised_srt
  session.bufnr = bufnr
  vim.b[bufnr].hljod_audio_key = key
  session.speed_choice = buffer_speed_choice(bufnr)
  session.speed_cache = session.speed_choice
  session.follow_cursor = buffer_follow_choice(bufnr)
  subs.refresh_labels(session, bufnr)
  M.rebuild_table(session, bufnr)
  if config.current.waveform_editor then
    waveform.ensure_peaks(session)
  end
  return session
end

---@param session hljod.Session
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

---@param session hljod.Session
local function on_detach(session)
  local bufnr = session.bufnr
  coverage_close(session)
  if bufnr then
    worktime.on_detach(bufnr)
    if session.compare_on then
      diff.set_overlay(session, bufnr, false)
    end
    follow.clear_session(session)
    follow.clear_loop_range(session)
    diagnostics.clear(bufnr)
    mark_display.clear(bufnr)
    pcall(vim.api.nvim_del_augroup_by_name, "HljodBuffer" .. bufnr)
    if vim.api.nvim_buf_is_valid(bufnr) then
      pcall(require("hljod.keys").restore, bufnr)
      pcall(require("hljod.motions").detach, bufnr)
      pcall(require("hljod.marks").detach, bufnr)
      if vim.b[bufnr].hljod_audio_key == session.key then
        vim.b[bufnr].hljod_audio_key = nil
        vim.b[bufnr].hljod_audio_override = nil
      end
    end
  end
  waveform.close(session)
  status.clear(session)
  session.bufnr = nil
  session.proof_path = nil
  session.worktime_path = nil
  session.original_srt = nil
  session.revised_srt = nil
  session.segments = {}
  session.time_table = {}
  session.lines = {}
  session.current_lnum = nil
  session.ref_lines = nil
  set_duration(session, nil)
  session.last_time_pos = nil
  session.paused = nil
  session.pause_note = nil
  session.resume_pending = nil
  session.play_span = nil
  session.own_seeks = 0
  session.seeks_unanswered = 0
  session.mpv_speed = nil
  session.coverage_tracker = coverage.new_tracker()
  session.coverage_spans = nil
  session.coverage_percent = nil
  session.loop_on = false
  session.loop_a = nil
  session.loop_b = nil
  session.play_until = nil
  session.compare_on = false
  session.ref_base = nil
  session.pause_ref = nil
  session.speed_choice = nil
  session.speed_cache = nil
  session.follow_cursor = nil
  session.sub_ids = nil
  session.subs_ready = nil
  session.pending_sub_reload = nil
end

---@param session hljod.Session
local function on_process_exit(session)
  coverage_close(session)
  -- Process state: dies with the process and is cleared with its display.
  session.paused = nil
  session.pause_note = nil
  session.resume_pending = nil
  session.play_span = nil
  session.own_seeks = 0
  session.seeks_unanswered = 0
  session.mpv_speed = nil
  session.coverage_tracker = coverage.new_tracker()
  session.loop_on = false
  session.loop_a = nil
  session.loop_b = nil
  session.play_until = nil
  session.last_time_pos = nil
  set_duration(session, nil)
  session.sub_ids = nil
  session.subs_ready = nil
  session.pending_sub_reload = nil
  session.finish_connect = nil
  session.wave_dirty = true
  session.speed_cache = session.speed_choice or 1.0

  -- Display tied to process state. The compare overlay is not: it shows
  -- the text against the machine transcript and stays until toggled off
  -- or the buffer is detached.
  local bufnr = session_buffer(session)
  follow.clear_session(session)
  if bufnr then
    follow.clear_loop_range(session)
  end
  waveform.update(session)
end

---@param session hljod.Session
local function on_process_connect(session)
  -- Buffer choice applied on every new process at connect.
  local proc = session.process
  local bufnr = session_buffer(session)
  local choice = bufnr and buffer_speed_choice(bufnr) or (session.speed_choice or 1.0)
  session.speed_choice = choice
  session.speed_cache = choice
  if proc then
    proc.speed_target_touched = false
  end
  coverage_recompute(session)
  status.update(session)
  M.set_property(session, "speed", choice, function(err)
    if not M.callback_live(session, proc, bufnr, err) then
      return
    end
  end)
end

--- The one process-ending transition, used by every teardown path
--- (process exit, session cleanup, stop): mark the stop request,
--- move to the terminal state ("stopped" when a stop was requested,
--- else "dead") from the states that can end, and fail queued
--- commands. With `clear_fields` the process is gone, so the
--- session's process fields are cleared too; without it (stop
--- requested while mpv still exits) the process reference stays
--- until the exit path finalizes it.
---@param session hljod.Session
---@param proc hljod.Process?
local function end_process(session, proc, stop_requested, clear_fields)
  if proc then
    proc.stop_requested = stop_requested
  end
  session.stop_requested = stop_requested
  if clear_fields then
    session.process = nil
    session.job = nil
    session.ipc = ipc_module.new()
    session.proc_dead = true
  end
  if stop_requested then
    if session.state == "connecting" or session.state == "connected" or session.state == "idle" then
      set_state(session, "stopped")
    end
  else
    if session.state == "connecting" or session.state == "connected" then
      set_state(session, "dead")
    end
  end
  if session.command_queue and #session.command_queue > 0 then
    fail_queue(session, NOT_RUNNING_ERR)
  end
end

---@param proc hljod.Process
local function cleanup_process(proc)
  if proc.cleaned then
    return false
  end
  proc.cleaned = true
  local session = proc.session
  local is_current = session.process == proc

  -- Process resources are owned by proc; close only proc resources.
  if proc.ipc then
    proc.ipc:close()
  end
  if proc.owns_socket then
    local owned_by_current = session.process == proc
    proc.owns_socket = false
    if owned_by_current then
      if vim.fn.filereadable(session.socket_path) == 1 or vim.fn.getftype(session.socket_path) ~= "" then
        pcall(vim.uv.fs_unlink, session.socket_path)
      end
    end
    -- A non-current process must not unlink a socket another process owns.
  end

  if not is_current then
    return false
  end

  -- Current process: clear session process state only.
  on_process_exit(session)
  end_process(session, proc, proc.stop_requested, true)
  status.update(session)
  return true
end

--- Run the play action kept for a deferred restart, if any. The action
--- looks its session up again by buffer, since a restart may replace it.
---@param session hljod.Session
local function run_pending_play(session)
  local pending = session.pending_play
  session.pending_play = nil
  if pending then
    pending.run()
  end
end

--- Drop the play action kept for a deferred restart without running it,
--- reporting err to its callback (on a later tick, exactly once).
---@param session hljod.Session
local function fail_pending_play(session, err)
  local pending = session.pending_play
  session.pending_play = nil
  if pending and pending.cb then
    local cb = pending.cb ---@cast cb -nil
    vim.schedule(function()
      cb(err)
    end)
  end
end

---@param session hljod.Session
local function maybe_restart_after_process(session)
  if not session.restart_pending then
    return false
  end
  local restart_buf = session.restart_pending and session.bufnr or nil
  local restart_fn = session.lifecycle_start
  session.restart_pending = false
  if restart_buf and vim.api.nvim_buf_is_valid(restart_buf) then
    if restart_fn then
      restart_fn(restart_buf)
    else
      M.start(restart_buf)
    end
    run_pending_play(session)
    return true
  end
  fail_pending_play(session, NOT_RUNNING_ERR)
  return false
end

---@param proc hljod.Process
local function finalize_dead_current_process(proc)
  local session = proc.session
  local was_current = cleanup_process(proc)
  if not was_current then
    return
  end
  if maybe_restart_after_process(session) then
    return
  end
  if proc.stop_requested then
    -- Stopped process exit must never tear down binding (may have been rebound).
    if session.bufnr == nil and not session.cleaned then
      session.cleaned = true
      session.generation = (session.generation or 0) + 1
      if M.sessions[session.key] == session then
        M.sessions[session.key] = nil
      end
    end
    return
  end
  -- Unexpected death of the current process: like a stop with an
  -- error. A live binding (keymaps, augroup, winbar) and the
  -- session stay; only a binding-less session is removed from
  -- the registry.
  if session.bufnr == nil and not session.cleaned then
    session.cleaned = true
    session.generation = (session.generation or 0) + 1
    if M.sessions[session.key] == session then
      M.sessions[session.key] = nil
    end
  end
end

---@param session hljod.Session
local function cleanup_session(session)
  local proc = session.process
  local restart_buf = session.restart_pending and session.bufnr or nil
  local was_connected = session.state == "connected"
  local had_process = proc ~= nil and not proc.cleaned

  -- Explicit stop/detach: tear down binding now.
  on_detach(session)

  if had_process then
    ---@cast proc -nil  (had_process says so)
    end_process(session, proc, true, false)
    if was_connected then
      proc.ipc:send({ "quit" })
    end
    if proc.job then
      local job = proc.job
      local ipc = proc.ipc
      vim.defer_fn(function()
        if not proc.cleaned then
          ipc:close()
        end
        if job and vim.fn.jobwait({ job }, 0)[1] == -1 then
          vim.fn.jobstop(job)
        end
      end, 100)
      -- on_exit will finalize process state/removal.
      return
    end
    cleanup_process(proc)
  end

  if session.cleaned then
    return
  end
  session.cleaned = true
  session.generation = (session.generation or 0) + 1
  end_process(session, proc, session.stop_requested, true)
  local restart_fn = session.lifecycle_start
  if M.sessions[session.key] == session then
    M.sessions[session.key] = nil
  end
  if session.restart_pending then
    session.restart_pending = false
    if restart_buf and vim.api.nvim_buf_is_valid(restart_buf) then
      if restart_fn then
        restart_fn(restart_buf)
      else
        M.start(restart_buf)
      end
      run_pending_play(session)
    else
      fail_pending_play(session, NOT_RUNNING_ERR)
    end
  end
end

--- Detach the buffer from its session.
--- `explicit` marks an explicit user detach (command or key): it
--- sets the buffer-local vim.b.hljod_detached flag so auto-attach
--- does not re-attach the buffer; BufWipeout and internal re-attach
--- detaches do not.
function M.detach_buffer(bufnr, explicit)
  local session = M.get_session_for_buffer(bufnr)
  if not session or session.bufnr ~= bufnr then
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.b[bufnr].hljod_audio_key = nil
      vim.b[bufnr].hljod_audio_override = nil
    end
    return
  end
  if explicit then
    vim.b[bufnr].hljod_detached = true
  end
  session.stop_requested = true
  vim.b[bufnr].hljod_audio_override = nil
  cleanup_session(session)
end

--- Play-once boundary of a range play: pause when the position has
--- reached the end of the selected span. Positions before the span
--- start (reports that were already in flight when the seek was sent)
--- do not count. Cleared when it fires and by begin_writes.
---@param session hljod.Session
function M.check_play_until(session, pos)
  local boundary = session.play_until
  if not boundary or pos < boundary.from - 0.5 then
    return
  end
  if pos >= boundary.to then
    session.play_until = nil
    M.set_property(session, "pause", true)
  end
end

---@param session hljod.Session
local function on_time_pos(session, data)
  if type(data) ~= "number" then
    -- Transient "unavailable" events arrive around seeks; the last
    -- known position stands until a real value replaces it (cleanup
    -- on stop/death clears it). Clearing here lost the heard line.
    return
  end
  if session.state ~= "connecting" and session.state ~= "connected" then
    return
  end
  session.last_time_pos = data
  coverage.observe(session.coverage_tracker)
  if session.paused == false then
    local closed = coverage.track(session.coverage_tracker, data, coverage_speed(session), coverage_mode(session))
    for _, span in ipairs(closed) do
      coverage_record(session, span)
    end
  end
  M.check_play_until(session, data)
  follow.on_time_pos(session)
  waveform.update(session)
  if session.duration ~= nil and session.finish_connect then
    session.finish_connect()
  end
end

--- Pause state from mpv: pausing closes the open span, resuming opens a
--- new one at the last known position (a seek made while paused has
--- already moved it).
---@param session hljod.Session
local function on_pause(session, data)
  if type(data) ~= "boolean" then
    return
  end
  local was_playing = session.paused == false
  session.paused = data
  session.resume_pending = nil
  if data == true then
    if was_playing then
      -- Where playback stopped, and how many moves (seeks the user made)
      -- there had been: the resume rewind needs both.
      session.pause_note = { pos = session.last_time_pos, moves = session.moves or 0, moved = false }
    end
  else
    session.pause_note = nil
  end
  coverage_close(session)
  if data == false then
    coverage.resume(session.coverage_tracker, session.last_time_pos, coverage_speed(session), coverage_mode(session))
  end
end

--- Speed reported by mpv. A change while playing is picked up by the next
--- position event, which gives the two spans a shared boundary.
---@param session hljod.Session
local function on_speed(session, data)
  if type(data) == "number" and data > 0 then
    session.mpv_speed = data
  end
end

--- Seek and playback-restart events bound spans (user seeks, play from
--- line and A-B loop wraps all emit them).
---@param session hljod.Session
local function on_coverage_event(session, event_name)
  if event_name == "seek" then
    local answered = (session.own_seeks or 0) - (session.seeks_unanswered or 0)
    if answered > 0 then
      -- One event for every seek mpv has answered: those that arrived together were run as one.
      session.own_seeks = session.own_seeks - answered
    else
      -- A seek nobody here sent (mpv's own window; not a loop wrap or the end of a range, which
      -- are in the loop and the play-until boundary and which turn the floor off in turn): the
      -- lines played once are not what is playing any more, so their start is no floor.
      session.play_span = nil
      if session.paused == true and session.pause_note then
        -- While paused: no resume rewind.
        session.pause_note.moved = true
      end
    end
    coverage_record(session, coverage.on_seek(session.coverage_tracker))
  elseif event_name == "playback-restart" then
    coverage.on_restart(session.coverage_tracker)
  end
end

---@param session hljod.Session
function M.get_property(session, name, cb)
  return dispatch(session, { "get_property", name }, cb)
end

function M.set_property(session, name, value, cb)
  return dispatch(session, { "set_property", name, value }, cb)
end

---@param session hljod.Session
local function session_current(session, generation)
  return session ~= nil
    and M.sessions[session.key] == session
    and (generation == nil or session.generation == generation)
end

local function buffer_owns_session(session, bufnr)
  return vim.api.nvim_buf_is_valid(bufnr) and vim.b[bufnr].hljod_audio_key == session.key and session.bufnr == bufnr
end

---@param session hljod.Session
local function launch(session, generation, start_generation)
  generation = generation or session.generation
  start_generation = start_generation or session.start_generation
  local proc = new_process(session, generation, start_generation)
  session.process = proc
  session.ipc = proc.ipc
  session.job = nil
  session.stop_requested = false
  session.proc_dead = false

  local function alive()
    return M.callback_live(session, proc) and session.start_generation == start_generation
  end
  local args = mpv_args(session)
  set_state(session, "connecting")
  session.restart_pending = false
  proc.stop_requested = false
  session.stop_requested = false
  proc.job = vim.fn.jobstart(args, {
    on_stdout = function(_, data)
      if not M.callback_live(session, proc) then
        return
      end
      for _, line in ipairs(data or {}) do
        if line ~= "" then
          proc.log_tail[#proc.log_tail + 1] = line
          if #proc.log_tail > 50 then
            table.remove(proc.log_tail, 1)
          end
        end
      end
    end,
    on_stderr = function(_, data)
      if not M.callback_live(session, proc) then
        return
      end
      for _, line in ipairs(data or {}) do
        if line ~= "" then
          proc.log_tail[#proc.log_tail + 1] = line
          if #proc.log_tail > 50 then
            table.remove(proc.log_tail, 1)
          end
        end
      end
    end,
    on_exit = function(_, code)
      vim.schedule(function()
        if proc.cleaned then
          return
        end
        if not M.callback_live(session, proc) then
          -- Stale process: clean only this process's own resources.
          if proc.ipc then
            proc.ipc:close()
          end
          proc.owns_socket = false
          proc.cleaned = true
          return
        end
        if not proc.stop_requested and not proc.load_error_notified then
          local tail_lines = {}
          for i = math.max(1, #proc.log_tail - 2), #proc.log_tail do
            tail_lines[#tail_lines + 1] = proc.log_tail[i]
          end
          local tail = table.concat(tail_lines, " | ")
          notify(
            "hljod: mpv exited (code " .. tostring(code) .. ")" .. (tail ~= "" and ": " .. tail or ""),
            vim.log.levels.ERROR
          )
        end
        finalize_dead_current_process(proc)
      end)
    end,
  })
  session.job = proc.job
  if proc.job > 0 then
    proc.owns_socket = true
  end
  if proc.job <= 0 then
    proc.cleaned = true
    end_process(session, proc, false, true)
    notify("could not start mpv", vim.log.levels.ERROR)
    return false
  end
  local client = proc.ipc
  session.ipc = client
  local function fail_load(detail)
    if not alive() or proc.load_failed then
      return
    end
    proc.load_failed = true
    local tail_lines = {}
    for i = math.max(1, #proc.log_tail - 2), #proc.log_tail do
      tail_lines[#tail_lines + 1] = proc.log_tail[i]
    end
    local tail = table.concat(tail_lines, " | ")
    notify(
      "hljod: mpv could not load the audio file" .. detail .. (tail ~= "" and (": " .. tail) or ""),
      vim.log.levels.ERROR
    )
    proc.load_error_notified = true
    set_state(session, "dead")
    if proc.job then
      vim.fn.jobstop(proc.job)
    end
  end
  client.on_event = function(event_name, event)
    if not alive() then
      return
    end
    on_coverage_event(session, event_name)
    if event_name == "end-file" and event.reason == "error" and session.state == "connecting" then
      fail_load(event.file_error and (": " .. tostring(event.file_error)) or "")
    end
  end
  client.on_close = function()
    if not alive() then
      return
    end
    if session.state == "connecting" or session.state == "connected" then
      set_state(session, "dead")
    end
  end
  client:connect(session.socket_path, {
    on_connect = function()
      if not alive() then
        return
      end
      client:observe(OBSERVE_TIME_POS_ID, "time-pos", function(data)
        if not alive() then
          return
        end
        on_time_pos(session, data)
      end)
      client:observe(OBSERVE_PAUSE_ID, "pause", function(data)
        if not alive() then
          return
        end
        on_pause(session, data)
      end)
      client:observe(OBSERVE_SPEED_ID, "speed", function(data)
        if not alive() then
          return
        end
        on_speed(session, data)
      end)
      -- The socket can come up before the file is loaded. Fetch the
      -- duration with retries (direct client send: this fetch is part
      -- of opening the player queue, so it must not queue behind
      -- itself), and only then -- once a first numeric time-pos has
      -- also been observed, or after a generous fallback -- flip to
      -- "connected" and flush the queue. That keeps seeks issued
      -- while connecting from hitting a still-loading demuxer.
      local function finish_connect()
        if not alive() then
          return
        end
        if proc.load_failed then
          if session.state == "connecting" then
            set_state(session, "dead")
          end
          return
        end
        if session.state ~= "connecting" then
          return
        end
        set_state(session, "connected")
        on_process_connect(session)
        subs.load_tracks(session)
      end
      session.finish_connect = finish_connect
      vim.defer_fn(function()
        if not alive() or session.state ~= "connecting" then
          return
        end
        finish_connect()
      end, 10000)
      local duration_attempts = 0
      local function fetch_duration()
        if not alive() or session.state ~= "connecting" then
          return
        end
        duration_attempts = duration_attempts + 1
        client:send({ "get_property", "duration" }, function(err, data)
          if not alive() then
            return
          end
          if (err or type(data) ~= "number") and duration_attempts < 100 and session.state == "connecting" then
            -- The end-file event can fire before our client connects;
            -- idle-active + no duration is the reliable fallback signal.
            if duration_attempts % 5 == 0 then
              client:send({ "get_property", "idle-active" }, function(_, idle)
                if not alive() then
                  return
                end
                if idle == true and session.state == "connecting" then
                  fail_load(": player idle without a loaded file")
                end
              end)
            end
            vim.defer_fn(function()
              if not alive() or session.state ~= "connecting" then
                return
              end
              fetch_duration()
            end, 100)
            return
          end
          if not err and type(data) == "number" then
            set_duration(session, data)
            local target = nil
            for _, buf in ipairs(session_buffers(session)) do
              if vim.api.nvim_buf_is_valid(buf) then
                target = buf
                break
              end
            end
            if target then
              subs.write_revised(session, target)
            end
            if session.last_time_pos ~= nil then
              finish_connect()
            end
            -- Otherwise on_time_pos completes the connection when
            -- the first numeric time-pos arrives.
          else
            finish_connect()
          end
        end)
      end
      fetch_duration()
    end,
    on_error = function(message)
      if not alive() then
        return
      end
      set_state(session, "dead")
      proc.connect_error = message
      notify(message, vim.log.levels.ERROR)
      if proc.job then
        vim.fn.jobstop(proc.job)
      end
    end,
  })
  return true
end

--- Start mpv for the session attached to bufnr. Returns true when a start
--- was initiated (connection completes asynchronously) or deferred until a
--- stopped mpv has exited, false on refusal (with a notice), including a
--- dead session whose mpv is still exiting.
function M.start(bufnr)
  local session = M.get_session_for_buffer(bufnr) or M.attach_buffer(bufnr)
  if not session then
    return false
  end
  if session.state == "connecting" then
    return true
  end
  if session.job then
    if session.state == "stopped" then
      -- Previous mpv still exiting: start again once it has died
      -- (cleanup_session honours restart_pending).
      session.restart_pending = true
    elseif session.state == "dead" then
      -- The socket is gone but the old mpv has not exited yet (crash,
      -- failed load or connect error before on_exit): nothing can be
      -- started until it has, and no restart is deferred.
      notify("hljod: mpv is still shutting down; start again when it has exited", vim.log.levels.WARN)
      return false
    end
    return true
  end
  if vim.fn.exepath("mpv") == "" then
    notify("mpv not found on PATH", vim.log.levels.ERROR)
    return false
  end
  if vim.fn.filereadable(session.audio) ~= 1 then
    set_state(session, "dead")
    notify("hljod: audio file not found: " .. session.audio, vim.log.levels.ERROR)
    return false
  end
  set_state(session, "connecting")
  session.start_generation = (session.start_generation or 0) + 1
  local generation = session.generation
  local start_generation = session.start_generation
  local socket_path = session.socket_path
  ipc_module.probe(socket_path, function(connectable)
    if not session_current(session, generation) then
      return
    end
    if session.state ~= "connecting" or session.start_generation ~= start_generation then
      return
    end
    if not buffer_owns_session(session, bufnr) then
      return
    end
    if connectable then
      set_state(session, "dead")
      notify("mpv socket already in use: " .. socket_path, vim.log.levels.ERROR)
      return
    end
    if vim.fn.getftype(socket_path) ~= "" then
      vim.uv.fs_unlink(socket_path)
    end
    subs.write_revised(session, bufnr)
    launch(session, generation, start_generation)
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
  local proc = session.process
  if not proc or proc.cleaned then
    coverage_close(session)
    end_process(session, proc, true, true)
    status.update(session)
    return
  end
  session.restart_pending = false
  coverage_close(session)
  fail_pending_play(session, NOT_RUNNING_ERR)
  end_process(session, proc, true, false)
  status.update(session)
  local was_connected = proc.ipc and proc.ipc.connected
  if was_connected then
    proc.ipc:send({ "quit" })
  end
  if proc.job then
    local job = proc.job
    local ipc = proc.ipc
    vim.defer_fn(function()
      if not proc.cleaned then
        ipc:close()
      end
      if job and vim.fn.jobwait({ job }, 0)[1] == -1 then
        vim.fn.jobstop(job)
      end
    end, 100)
  else
    finalize_dead_current_process(proc)
  end
end

M.NO_SESSION_ERR = "no session"

--- Report a result decided before any command is sent (a failed
--- precondition, or toggle_pause starting a stopped player) to cb on
--- the next tick, as dispatch does for a refused command, so a
--- callback never runs synchronously and runs once on every path.
local function report_later(cb, err)
  if cb then
    vim.schedule(function()
      cb(err)
    end)
  end
end

--- The session for a session or buffer. Without one it warns and, when
--- cb is given, reports NO_SESSION_ERR to it.
local function require_session(session_or_bufnr, cb)
  local session = session_or_bufnr
  if type(session_or_bufnr) == "number" then
    session = M.get_session_for_buffer(session_or_bufnr)
  end
  if not session then
    notify("hljod: no session for this buffer", vim.log.levels.WARN)
    report_later(cb, M.NO_SESSION_ERR)
  end
  return session
end

--- Start mpv for a play action when it is not running (never started,
--- stopped, or dead). Returns:
---   nil        mpv is running (connected): the action proceeds as usual;
---   "started"  mpv is starting, so the action's commands queue and run
---              once the connection is up (the caller binds its chain to
---              whatever process comes up);
---   "pending"  a stopped mpv is still exiting: `rerun` is kept and called
---              once the restart has begun, and the action ends here;
---   "refused"  nothing could be started (a dead mpv still exiting, mpv or
---              the audio missing, no buffer to start from). The user has
---              been told why, once, and cb gets NOT_RUNNING_ERR on a later
---              tick: the action ends here and must dispatch nothing, or
---              dispatch would add a contradicting not-running notice.
---@param session hljod.Session
local function start_for_play(session, bufnr, rerun, cb)
  if session.state ~= "idle" and session.state ~= "stopped" and session.state ~= "dead" then
    return nil
  end
  local target = bufnr or session.bufnr
  if not (target and vim.api.nvim_buf_is_valid(target)) then
    warn_not_running(session)
    report_later(cb, NOT_RUNNING_ERR)
    return "refused"
  end
  if not M.start(target) then
    -- start has told the user why.
    report_later(cb, NOT_RUNNING_ERR)
    return "refused"
  end
  if session.state == "connecting" then
    return "started"
  end
  if session.restart_pending then
    -- A newer play replaces a deferred one: the older one ends here.
    fail_pending_play(session, M.SUPERSEDED_ERR)
    session.pending_play = { run = rerun, cb = cb }
    return "pending"
  end
  -- start returned true without connecting or deferring: not expected,
  -- but the action must not run against a player that is not there.
  report_later(cb, NOT_RUNNING_ERR)
  return "refused"
end

--- Send a seek. Every seek sent from here is counted, so that the seek
--- event it causes is told from one nobody here sent (a loop wrap, mpv's
--- own window). A seek the listener asked for (user) also counts as a move:
--- the resume rewind is not made from a pause the position was moved in,
--- even by a seek that landed where it started.
---@param session hljod.Session
local function send_seek(session, command, cb, user)
  if user then
    session.moves = (session.moves or 0) + 1
    -- A range played once lasts until the position is moved by hand again.
    session.play_span = nil
  end
  -- The count is of events to expect, so it is right when mpv gives fewer than the seeks sent:
  --   * a seek that fails (an error reply) or that is not sent (no mpv) gives no event, and is
  --     taken back;
  --   * seeks that reach mpv together are run as one and give one event: an event settles every
  --     seek whose reply has come, since mpv writes a reply before the event of its seek (own_seeks
  --     counts the seeks sent and not failed, seeks_unanswered those without a reply yet).
  local proc = session.process
  session.own_seeks = (session.own_seeks or 0) + 1
  session.seeks_unanswered = (session.seeks_unanswered or 0) + 1
  -- The answer counts for the process the seek was sent to only: its counts were reset when it went.
  local sent = dispatch(session, command, function(err, ...)
    if M.callback_live(session, proc) and (session.seeks_unanswered or 0) > 0 then
      session.seeks_unanswered = session.seeks_unanswered - 1
      if err ~= nil then
        session.own_seeks = math.max((session.own_seeks or 0) - 1, 0)
      end
    end
    if cb then
      return cb(err, ...)
    end
  end)
  return sent
end

--- How far apart, in seconds, the position at the pause and the position
--- at the resume may be before the position counts as changed meanwhile
--- (mpv's own window). The pause is noted from the last position event,
--- which can lag the true position by a few tens of milliseconds.
local MOVED_TOLERANCE = 0.3

--- How close to the end of the file, in seconds, a pause counts as a
--- pause at the end (mpv keeps the file open there): resumed in place.
local END_TOLERANCE = 0.25

--- How long, in milliseconds, a resume chain can be in flight and still
--- make the next press of the key a pause.
local RESUME_PENDING_MS = 2000

--- Where a resume from the pause in `note` starts, or nil to resume in
--- place. `pos` is the position now.
---   * the position was moved while paused (a seek, a play action, a loop
---     on, seen in note.moves; a seek in mpv's own window, note.moved; or
---     pos differs from the position noted): no rewind. Turning the loop
---     off moves nothing;
---   * paused at the end of the file: no rewind;
---   * otherwise pos - rewind, always the full length, also past where the
---     listening began and also when that makes short pauses creep back;
---     never before the start of a loop span, of the lines played once
---     (play_span), or of the file.
---@param session hljod.Session
local function resume_target(session, note, pos, rewind)
  if type(pos) ~= "number" or note == nil or type(note.pos) ~= "number" then
    return nil
  end
  if note.moved or note.moves ~= (session.moves or 0) or math.abs(pos - note.pos) > MOVED_TOLERANCE then
    return nil
  end
  if session.duration ~= nil and pos >= session.duration - END_TOLERANCE then
    return nil
  end
  local target = pos - rewind
  if session.loop_on and session.loop_a ~= nil then
    target = math.max(target, session.loop_a)
  end
  -- A floor after the place of the pause belongs to something else than this playback.
  if session.play_span ~= nil and session.play_span.from <= pos then
    target = math.max(target, session.play_span.from)
  end
  target = math.max(math.min(target, pos), 0)
  if pos - target < 0.01 then
    return nil
  end
  return target
end

--- Resume from a pause with the key, starting a little earlier when the
--- rules in resume_target allow it. The position is read first (the pause may
--- have been noted a moment before it settled), then the seek and the
--- unpause are sent back to back: mpv runs them in order, so nothing is
--- heard from the old place. A newer action that took over the position
--- (a seek key, loop off) leaves the user's request to play standing: the
--- unpause goes out without the seek, as without the rewind.
---@param session hljod.Session
local function resume_key(session, note, rewind, cb)
  local proc, bound = session.process, session.bufnr
  local token = begin_writes(session, { "position", "pause" })
  session.resume_pending = { token = token, at = vim.uv.now() }
  local function fail(err)
    if session.resume_pending and session.resume_pending.token == token then
      session.resume_pending = nil
    end
    if cb then
      cb(err)
    end
  end
  local function unpause(seek_failed)
    M.set_property(session, "pause", false, function(err3)
      local abort3 = M.chain_abort(session, proc, bound, (seek_failed and seek_failed()) or err3, token, "pause")
      if abort3 then
        fail(abort3)
      elseif cb then
        cb(nil)
      end
    end)
  end
  local accepted = M.get_property(session, "time-pos", function(err, pos)
    local abort = M.chain_abort(session, proc, bound, err, token, "pause")
    if abort then
      fail(abort)
      return
    end
    if not M.writes_live(session, token, "position") then
      unpause()
      return
    end
    local target = resume_target(session, note, pos, rewind)
    if target ~= nil then
      local seek_err
      send_seek(session, { "seek", target, "absolute+exact" }, function(err2)
        seek_err = M.chain_abort(session, proc, bound, err2, token, "position")
      end)
      unpause(function()
        return seek_err
      end)
      return
    end
    unpause()
  end)
  if not accepted then
    fail(NOT_RUNNING_ERR)
  end
end

function M.toggle_pause(session_or_bufnr, cb)
  local bufnr = type(session_or_bufnr) == "number" and session_or_bufnr or nil
  local session = require_session(session_or_bufnr, cb)
  if not session then
    return
  end
  local pending = session.resume_pending
  local note = session.pause_note
  local rewind = config.current.resume_rewind_seconds
  begin_writes(session, { "pause" })
  if session.state == "idle" or session.state == "stopped" or session.state == "dead" then
    -- Play when nothing is playing: start mpv (which opens paused) and
    -- unpause once connected. A stopped mpv still exiting restarts once
    -- it has gone, and the action runs again then.
    local target = bufnr or session.bufnr
    local started = start_for_play(session, bufnr, function()
      M.toggle_pause(target, cb)
    end, cb)
    if started == "started" then
      M.set_property(session, "pause", false, cb)
    end
    -- "pending" and "refused" end here (start_for_play reported the
    -- refusal to cb).
    return
  end
  if pending and vim.uv.now() - pending.at < RESUME_PENDING_MS then
    -- A second press before the resume has shown in the pause property:
    -- the user meant resume, then pause.
    session.resume_pending = nil
    M.set_property(session, "pause", true, cb)
    return
  end
  if rewind > 0 and session.paused == true and note and session.state == "connected" then
    -- Only a pause that was seen being made (note), with the pause state
    -- known: a first start, an unknown state, or rewind 0 resumes with the
    -- cycle, as before the rewind existed.
    resume_key(session, note, rewind, cb)
    return
  end
  dispatch(session, { "cycle", "pause" }, cb)
end

--- Set the pause property as it is: no resume rewind, also for
--- set_pause(session, false), so a mapping of one's own that wants a plain
--- unpause gets one.
function M.set_pause(session_or_bufnr, paused, cb)
  local session = require_session(session_or_bufnr, cb)
  if session then
    begin_writes(session, { "pause" })
    M.set_property(session, "pause", paused, cb)
  end
end

function M.seek_absolute(session_or_bufnr, time, cb)
  local session = require_session(session_or_bufnr, cb)
  if session then
    begin_writes(session, { "position" })
    send_seek(session, { "seek", time, "absolute+exact" }, cb, true)
  end
end

local function format_delta_seconds(delta)
  local abs = math.abs(delta)
  local n
  if abs == math.floor(abs) then
    n = string.format("%d", abs)
  else
    n = string.format("%.1f", abs)
  end
  return (delta > 0 and "+" or "-") .. n .. " s"
end

function M.seek_relative(session_or_bufnr, delta, cb)
  local session = require_session(session_or_bufnr, cb)
  if session then
    begin_writes(session, { "position" })
    -- no-state: the seek response callback only notifies; it touches no session state
    send_seek(session, { "seek", delta, "relative+exact" }, function(err)
      if not err then
        action_notify("seek", format_delta_seconds(delta))
      end
      if cb then
        cb(err)
      end
    end, true)
  end
end

local function clamp_speed(factor)
  local cfg = config.current
  return math.max(cfg.speed_min, math.min(cfg.speed_max, factor))
end

function M.set_speed(session_or_bufnr, factor, cb)
  local session = require_session(session_or_bufnr, cb)
  if not session then
    return false
  end
  begin_writes(session, { "speed" })
  local clamped = clamp_speed(factor)
  local next_percent = math.floor(clamped * 100 + 0.5)
  -- no-state: the speed response callback only notifies; it touches no session state
  local accepted = M.set_property(session, "speed", clamped, function(err)
    if not err then
      action_notify("speed", string.format("Speed %g%%", next_percent))
    end
    if cb then
      cb(err)
    end
  end)
  if accepted then
    session.speed_cache = clamped
    session.speed_choice = clamped
    if session.bufnr and vim.api.nvim_buf_is_valid(session.bufnr) then
      vim.b[session.bufnr].hljod_speed = clamped
    end
    if session.process then
      session.process.speed_target_touched = true
    end
    status.update(session)
  end
  return accepted
end

function M.set_speed_percent(session_or_bufnr, percent, cb)
  M.set_speed(session_or_bufnr, percent / 100, cb)
end

--- Additive percentage-point step (100 -> 103 -> 106).
function M.speed_step(session_or_bufnr, delta_percent, cb)
  local session = require_session(session_or_bufnr, cb)
  if not session then
    return
  end
  begin_writes(session, { "speed" })
  local cfg = config.current
  local base = session.speed_choice or session.speed_cache or 1.0
  -- Fractions are kept (a step of 0.25 points must advance); rounding to
  -- four decimals only removes float noise.
  local function round4(value)
    return math.floor(value * 10000 + 0.5) / 10000
  end
  local next_percent = round4(base * 100) + delta_percent
  next_percent = round4(math.max(cfg.speed_min * 100, math.min(cfg.speed_max * 100, next_percent)))
  local next_speed = next_percent / 100
  local accepted = M.set_property(session, "speed", next_speed, function(set_err)
    if not set_err then
      action_notify("speed", "Speed " .. tostring(next_percent) .. "%")
    end
    if cb then
      cb(set_err)
    end
  end)
  if accepted then
    session.speed_cache = next_speed
    session.speed_choice = next_speed
    if session.bufnr and vim.api.nvim_buf_is_valid(session.bufnr) then
      vim.b[session.bufnr].hljod_speed = next_speed
    end
    if session.process then
      session.process.speed_target_touched = true
    end
    status.update(session)
  end
  return accepted
end

---@param session hljod.Session
function M.segment_for_line(session, bufnr, lnum)
  local bstate = M.buf_state(session, bufnr)
  if not bstate then
    return nil
  end
  for _, segment in ipairs(bstate.segments) do
    if segment.lnum == lnum then
      return segment
    end
  end
  return nil
end

--- Seek to a segment start and play. The start is chosen when the key is
--- pressed and kept across a deferred restart (the cursor may have moved
--- by then), as is the buffer.
local function play_segment_start(bufnr, start, cb)
  local session = require_session(bufnr, cb)
  if not session then
    return
  end
  M.rebuild_table(session, bufnr)
  local started = start_for_play(session, bufnr, function()
    play_segment_start(bufnr, start, cb)
  end, cb)
  if started == "pending" or started == "refused" then
    return
  end
  local proc = started == nil and session.process or nil
  local bound = session.bufnr
  local token = begin_writes(session, { "position", "pause" })
  send_seek(session, { "seek", start, "absolute+exact" }, function(err)
    local abort = M.chain_abort(session, proc, bound, err, token, "pause")
    if abort then
      if cb then
        cb(abort)
      end
      return
    end
    M.set_property(session, "pause", false, function(err2)
      local abort2 = M.chain_abort(session, proc, bound, err2, token, "pause")
      if abort2 then
        if cb then
          cb(abort2)
        end
        return
      end
      if cb then
        cb(nil)
      end
    end)
  end, true)
end

--- Index of the segment a line belongs to: the last timestamped line
--- at or above it (lines without a timestamp belong to the segment
--- above). nil before the first timestamped line.
function M.segment_index_at(segments, lnum)
  for i = #segments, 1, -1 do
    if segments[i].lnum <= lnum then
      return i
    end
  end
  return nil
end

--- Seek to the start of the segment on the cursor line and play.
function M.play_from_line(bufnr, cb)
  local session = require_session(bufnr, cb)
  if not session then
    return
  end
  -- plan: compute target segment without writing session state
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local segments = parser.parse_lines(lines, session.clip_labels)
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local segment = segments[M.segment_index_at(segments, lnum) or 0]
  -- validate
  if not segment then
    notify("hljod: no segment on this line", vim.log.levels.WARN)
    report_later(cb, "no segment")
    return
  end
  -- commit
  play_segment_start(bufnr, segment.start, cb)
end

--- Seek to zero and play; starts mpv first when it is not running.
function M.play_from_start(session_or_bufnr, cb)
  local session = require_session(session_or_bufnr, cb)
  if not session then
    return
  end
  local bufnr = session_buffer(session)
  local target = bufnr or session_or_bufnr
  local started = start_for_play(session, bufnr, function()
    M.play_from_start(target, cb)
  end, cb)
  if started == "pending" or started == "refused" then
    return
  end
  local proc = started == nil and session.process or nil
  local token = begin_writes(session, { "position", "pause" })
  send_seek(session, { "seek", 0, "absolute+exact" }, function(err)
    local abort = M.chain_abort(session, proc, bufnr, err, token, "pause")
    if abort then
      if cb then
        cb(abort)
      end
      return
    end
    M.set_property(session, "pause", false, function(err2)
      local abort2 = M.chain_abort(session, proc, bufnr, err2, token, "pause")
      if abort2 then
        if cb then
          cb(abort2)
        end
        return
      end
      if cb then
        cb(nil)
      end
    end)
  end, true)
end

---@param session hljod.Session
local function move_cursor_to_entry(bufnr, session, entry, keep_column)
  if not entry then
    return
  end
  local segment = M.segment_for_line(session, bufnr, entry.lnum)
  local col = segment and segment.text_col0 or 0
  follow.set_cursor(bufnr, entry.lnum, col, keep_column)
end

---@param session hljod.Session
local function set_loop_bounds(session, start_t, end_t, cb, token)
  local proc = session.process
  local bufnr = session.bufnr
  local accepted = dispatch(session, { "set_property", "ab-loop-a", start_t }, function(err1)
    local abort1 = M.chain_abort(session, proc, bufnr, err1, token, "abloop")
    if abort1 then
      if cb then
        cb(abort1)
      end
      return
    end
    dispatch(session, { "set_property", "ab-loop-b", end_t }, function(err2)
      local abort2 = M.chain_abort(session, proc, bufnr, err2, token, "abloop")
      if abort2 then
        if cb then
          cb(abort2)
        end
        return
      end
      if cb then
        cb(nil)
      end
    end)
  end)
  return accepted
end

--- Set the loop bounds, seek to the span start and play: the chain
--- shared by loop entry from a position (toggle_loop) and from a
--- selection (loop_range). Replaces the bounds when a loop is already
--- on. entry (optional) is the time-table entry the cursor moves to.
--- Returns false when dispatch refused the first command (it has then
--- already reported to cb).
---@param session hljod.Session
---@param proc hljod.Process?
local function engage_loop(session, bufnr, proc, bound, token, start_t, end_t, entry, cb)
  local accepted = set_loop_bounds(session, start_t, end_t, function(err_bounds)
    local abort_bounds = M.chain_abort(session, proc, bound, err_bounds, token, "position")
    if abort_bounds then
      if cb then
        cb(abort_bounds)
      end
      return
    end
    send_seek(session, { "seek", start_t, "absolute+exact" }, function(err_seek)
      local abort_seek = M.chain_abort(session, proc, bound, err_seek, token, "pause")
      if abort_seek then
        if cb then
          cb(abort_seek)
        end
        return
      end
      M.set_property(session, "pause", false, function(err3)
        local abort3 = M.chain_abort(session, proc, bound, err3, token, "abloop")
        if abort3 then
          if cb then
            cb(abort3)
          end
          return
        end
        waveform.update(session)
        if not err3 then
          action_notify("loop", "Loop " .. status.mmss(start_t) .. "–" .. status.mmss(end_t))
        end
        if cb then
          cb(err3)
        end
      end)
    end, true)
  end, token)
  if not accepted then
    return false
  end
  session.loop_on = true
  session.loop_a = start_t
  session.loop_b = end_t
  follow.apply_loop_range(session)
  status.update(session)
  move_cursor_to_entry(bufnr, session, entry, false)
  return true
end

--- Toggle loop mode (design point c). Entering seeks back N seconds,
--- loops M seconds and puts the cursor on the heard line. Leaving clears the bounds in place and resumes
--- cursor following if it is enabled. cb(err) optional.
function M.toggle_loop(bufnr, cb)
  local session = require_session(bufnr, cb)
  if not session then
    return
  end
  local proc = session.process
  local bound = session.bufnr
  -- Turning the loop off writes no pause: it must not cancel a play key
  -- pressed just before it (the chain of that key checks the pause
  -- generation). Turning it on unpauses, and writes pause.
  local token = begin_writes(session, session.loop_on and { "abloop", "position" } or { "abloop", "position", "pause" })
  local cfg = config.current
  M.get_property(session, "time-pos", function(err, data)
    local abort = M.chain_abort(session, proc, bound, err, token, "abloop")
    if abort then
      if cb then
        cb(abort)
      end
      return
    end
    if err or type(data) ~= "number" then
      notify("hljod: no playback position; loop not engaged", vim.log.levels.WARN)
      if cb then
        cb(err or "no position")
      end
      return
    end
    local pos = data

    -- The buffer may have changed since the key was pressed, with no
    -- TextChanged yet (a macro): map the position on the current text.
    M.refresh_table(session, bufnr)
    local bstate = M.buf_state(session, bufnr)
    local time_table = bstate and bstate.time_table or {}

    if session.loop_on then
      local accepted = dispatch(session, { "set_property", "ab-loop-a", "no" })
      if not accepted then
        if cb then
          cb(NOT_RUNNING_ERR)
        end
        return
      end
      session.loop_on = false
      session.loop_a = nil
      session.loop_b = nil
      dispatch(session, { "set_property", "ab-loop-b", "no" }, function(err2)
        local abort2 = M.chain_abort(session, proc, bound, err2, token, "abloop")
        if abort2 then
          if cb then
            cb(abort2)
          end
          return
        end
        follow.clear_loop_range(session)
        status.update(session)
        waveform.update(session)
        if session.follow_cursor and pos ~= nil then
          local entry = parser.line_for_time(time_table, pos)
          move_cursor_to_entry(bufnr, session, entry, true)
        end
        if not err2 then
          action_notify("loop", "Loop off")
        end
        if cb then
          cb(err2)
        end
      end)
      return
    end

    local function proceed(duration)
      local entry = parser.line_for_time(time_table, pos) or time_table[1]
      local start_t = math.max(0, pos - cfg.loop_back_seconds)
      local end_t = start_t + cfg.loop_seconds
      if duration then
        end_t = math.min(end_t, duration)
      end
      if end_t <= start_t then
        end_t = start_t + cfg.loop_seconds
      end
      if token.pause == nil then
        -- The loop was on when the key was pressed and is off now.
        claim_pause(session, token)
      end
      engage_loop(session, bufnr, proc, bound, token, start_t, end_t, entry, cb)
    end

    if session.duration then
      proceed(session.duration)
    else
      M.get_property(session, "duration", function(err2, duration)
        local abort2 = M.chain_abort(session, proc, bound, err2, token, "abloop")
        if abort2 then
          if cb then
            cb(abort2)
          end
          return
        end
        if not err2 and type(duration) == "number" then
          set_duration(session, duration)
        end
        proceed(session.duration)
      end)
    end
  end)
end

--- Shift the loop span by the configured step (default: loop_seconds).
--- Only meaningful in loop mode; otherwise a notification and no-op.
function M.shift_loop(bufnr, direction, cb)
  local session = require_session(bufnr, cb)
  if not session then
    return
  end
  if not session.loop_on or session.loop_a == nil or session.loop_b == nil then
    notify("hljod: loop is off (shift ignored)", vim.log.levels.WARN)
    report_later(cb, "loop off")
    return
  end
  local cfg = config.current
  local proc = session.process
  local bound = session.bufnr
  local token = begin_writes(session, { "abloop", "position", "pause" })
  local length = session.loop_b - session.loop_a
  local step = cfg.loop_shift_seconds or cfg.loop_seconds
  local new_a = session.loop_a + direction * step
  local max_a = nil
  if session.duration then
    max_a = math.max(0, session.duration - length)
  end
  new_a = math.max(0, new_a)
  if max_a then
    new_a = math.min(new_a, max_a)
  end
  local new_b = new_a + length
  if session.duration then
    new_b = math.min(new_b, session.duration)
  end
  M.refresh_table(session, bufnr)
  local bstate = M.buf_state(session, bufnr)
  local time_table = bstate and bstate.time_table or {}
  local entry = parser.line_for_time(time_table, new_a)
  engage_loop(session, bufnr, proc, bound, token, new_a, new_b, entry, cb)
end

--- Time span of the segments touched by lines first..last, from the
--- start of the first line's segment to the start of the segment after
--- the last line's (end_t is nil for the last segment of the file: the
--- caller falls back to the duration, then to start + 10, as to_srt).
local function plan_range(bufnr, first, last, cb)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local session = M.get_session_for_buffer(bufnr)
  local segments = parser.parse_lines(lines, session and session.clip_labels)
  local first_idx = M.segment_index_at(segments, first)
  local last_idx = M.segment_index_at(segments, last)
  if not first_idx or not last_idx then
    notify("hljod: no segment on the selected lines", vim.log.levels.WARN)
    report_later(cb, "no segment")
    return nil
  end
  local next_segment = segments[last_idx + 1]
  return { start_t = segments[first_idx].start, end_t = next_segment and next_segment.start or nil }
end

--- Common start of the two range actions: refresh the segment table and
--- start mpv when it is not running. The plan (span chosen when the key
--- was pressed) is kept across a deferred restart. Returns a copy of the
--- plan with the session and the process/buffer the chain binds to, or
--- nil when the action ended here (reported, or kept for a deferred
--- restart that runs `rerun`).
local function begin_range(bufnr, plan0, cb, rerun)
  local session = require_session(bufnr, cb)
  if not session then
    return nil
  end
  M.rebuild_table(session, bufnr)
  local started = start_for_play(session, bufnr, rerun, cb)
  if started == "pending" or started == "refused" then
    return nil
  end
  return {
    start_t = plan0.start_t,
    end_t = plan0.end_t,
    session = session,
    proc = started == nil and session.process or nil,
    bound = session.bufnr,
  }
end

--- Call fn(end_t) with the end of the span. The end of the last
--- segment needs the duration, fetched (queued behind a connecting
--- mpv) when it is not known yet.
local function with_range_end(plan, token, cb, fn)
  local session = plan.session
  local function finish(duration)
    local end_t = plan.end_t or duration or (plan.start_t + 10)
    if end_t <= plan.start_t then
      end_t = plan.start_t + 10
    end
    fn(end_t)
  end
  if plan.end_t or session.duration then
    finish(session.duration)
    return
  end
  M.get_property(session, "duration", function(err, duration)
    local abort = chain_abort_any(session, plan.proc, plan.bound, err, token)
    if abort then
      if cb then
        cb(abort)
      end
      return
    end
    if type(duration) == "number" then
      set_duration(session, duration)
    end
    finish(session.duration)
  end)
end

--- Play the segments touched by lines first..last once, from the start
--- of the first to the end of the last, then pause there. Starts mpv
--- when it is not running. An active loop is turned off first, since
--- mpv would otherwise loop instead of reaching the end.
local function run_play_range(bufnr, plan0, cb)
  local plan = begin_range(bufnr, plan0, cb, function()
    run_play_range(bufnr, plan0, cb)
  end)
  if not plan then
    return
  end
  local session, proc, bound = plan.session, plan.proc, plan.bound
  local token = begin_writes(session, { "abloop", "position", "pause" })
  with_range_end(plan, token, cb, function(end_t)
    if session.loop_on then
      session.loop_on = false
      session.loop_a = nil
      session.loop_b = nil
      dispatch(session, { "set_property", "ab-loop-a", "no" })
      dispatch(session, { "set_property", "ab-loop-b", "no" })
      follow.clear_loop_range(session)
      status.update(session)
    end
    send_seek(session, { "seek", plan.start_t, "absolute+exact" }, function(err)
      local abort = M.chain_abort(session, proc, bound, err, token, "pause")
      if abort then
        if cb then
          cb(abort)
        end
        return
      end
      M.set_property(session, "pause", false, function(err2)
        local abort2 = M.chain_abort(session, proc, bound, err2, token, "pause")
          or M.chain_abort(session, proc, bound, nil, token, "position")
        if abort2 then
          if cb then
            cb(abort2)
          end
          return
        end
        session.play_until = { from = plan.start_t, to = end_t }
        if cb then
          cb(nil)
        end
      end)
    end, true)
    -- The lines played once: a resume rewind stays inside them.
    session.play_span = { from = plan.start_t }
  end)
end

function M.play_range(bufnr, first, last, cb)
  if not require_session(bufnr, cb) then
    return
  end
  local plan = plan_range(bufnr, math.min(first, last), math.max(first, last), cb)
  if plan then
    run_play_range(bufnr, plan, cb)
  end
end

--- Loop the segments touched by lines first..last (ab-loop over the
--- span) and play. Starts mpv when it is not running; replaces the
--- bounds of a loop that is already on.
local function run_loop_range(bufnr, plan0, cb)
  local plan = begin_range(bufnr, plan0, cb, function()
    run_loop_range(bufnr, plan0, cb)
  end)
  if not plan then
    return
  end
  local session, proc, bound = plan.session, plan.proc, plan.bound
  local token = begin_writes(session, { "abloop", "position", "pause" })
  with_range_end(plan, token, cb, function(end_t)
    engage_loop(session, bufnr, proc, bound, token, plan.start_t, end_t, nil, cb)
  end)
end

function M.loop_range(bufnr, first, last, cb)
  if not require_session(bufnr, cb) then
    return
  end
  local plan = plan_range(bufnr, math.min(first, last), math.max(first, last), cb)
  if plan then
    run_loop_range(bufnr, plan, cb)
  end
end

--- Compare overlay (mini.diff against the machine transcript) on/off,
--- independent of loop mode. Returns the new state.
function M.toggle_compare(bufnr)
  local session = require_session(bufnr)
  if not session then
    return false
  end
  local target = session.bufnr or bufnr
  local wanted = not session.compare_on
  if wanted and not config.current.diff_overlay then
    notify("hljod: compare is disabled (diff_overlay = false)", vim.log.levels.WARN)
    return false
  end
  if not diff.set_overlay(session, target, wanted) and wanted then
    return false
  end
  session.compare_on = wanted
  status.update(session)
  action_notify("compare", wanted and "Compare on" or "Compare off")
  return wanted
end

--- Move the cursor to the next (direction 1) or previous (-1) segment
--- that is not yet listened to, `count` unreviewed segments on, wrapping
--- past either end with a notice. The cursor moves; the player is not
--- touched. Without a session for the buffer there is no coverage to
--- read: a notice, no error and no movement. Returns the target line, or
--- nil when the cursor did not move.
function M.goto_unreviewed(bufnr, direction, count)
  local session = M.get_session_for_buffer(bufnr)
  if not session or session.bufnr ~= bufnr then
    notify("hljod: no coverage for this buffer (not attached to a recording)", vim.log.levels.WARN)
    return nil
  end
  -- Segments and coverage as of now, not as of the last TextChanged: a
  -- macro can edit the buffer and jump before that fires.
  M.refresh_table(session, bufnr)
  local result = coverage_derive(session)
  if not result then
    notify("hljod: no coverage loaded for this buffer", vim.log.levels.WARN)
    return nil
  end
  local win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(win) ~= bufnr then
    win = vim.fn.bufwinid(bufnr)
    if win == -1 then
      return nil
    end
  end
  local segments = session.segments or {}
  local lnum = vim.api.nvim_win_get_cursor(win)[1]
  local current = M.segment_index_at(segments, lnum) or 0
  local target, wrapped = coverage.unreviewed_target(result, current, direction, count)
  if not target then
    notify("hljod: every segment is listened to", vim.log.levels.INFO)
    return nil
  end
  local target_lnum = segments[target].lnum
  -- Like Vim's n: the start goes on the jumplist (`` and <C-o> return to
  -- it) and a fold around the target opens.
  vim.api.nvim_win_call(win, function()
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(win, { target_lnum, 0 })
    vim.cmd("normal! zv")
  end)
  if wrapped then
    notify(
      direction > 0 and "hljod: search hit BOTTOM, continuing at TOP" or "hljod: search hit TOP, continuing at BOTTOM",
      vim.log.levels.WARN
    )
  end
  return target_lnum
end

--- Move the cursor to the line being heard, as turning follow on does.
---@param session hljod.Session
local function sync_cursor_to_heard_line(session, bufnr)
  if session.last_time_pos == nil or session.loop_on then
    return
  end
  M.refresh_table(session, bufnr)
  local bstate = M.buf_state(session, bufnr)
  local time_table = bstate and bstate.time_table or {}
  local entry = parser.line_for_time(time_table, session.last_time_pos)
  move_cursor_to_entry(bufnr, session, entry, true)
end

-- Buffers in which insert or replace mode is on (and select mode inside it: a snippet's field).
-- bufnr -> true. Entering insert or replace mode while it is not set turns follow off.
local editing = {}

--- Set cursor following for a session and say so. The one path for the follow key and for
--- insert mode turning follow off, so state, buffer choice and message cannot differ.
--- Turning it on while a mode that holds the cursor is on (follow.moves_in: insert, visual, the
--- command line ...) does not move the cursor: the first position event after the mode is left
--- does.
---@param session hljod.Session
local function set_follow(session, bufnr, on)
  local target = session.bufnr or bufnr
  session.follow_cursor = on
  if target and vim.api.nvim_buf_is_valid(target) then
    vim.b[target].hljod_follow = on
  end
  local mode = vim.fn.mode(1)
  if not follow.editing(mode) then
    -- The follow key pressed outside the editing modes ends the typing it came after, whatever
    -- ModeChanged has been told: an insert that follows is a new one.
    editing[target] = nil
  elseif on and target == vim.api.nvim_get_current_buf() then
    -- Follow turned on while in insert mode (`<C-o>` and the key or the command), also in insert
    -- mode that was carried in and has seen no text yet: it is meant to stay on through this
    -- insert, so the decision has been made.
    editing[target] = true
  end
  if on then
    if target == vim.api.nvim_get_current_buf() and not follow.moves_in(mode) then
      session.cursor_pending = true
    else
      sync_cursor_to_heard_line(session, bufnr)
    end
  end
  action_notify("follow", on and "Follow on" or "Follow off")
  return on
end

--- Flip cursor following for a buffer's session. Returns the new state.
--- Enabling syncs the cursor to the currently heard line immediately.
function M.toggle_follow(bufnr)
  local session = require_session(bufnr)
  if not session then
    return false
  end
  return set_follow(session, bufnr, not session.follow_cursor)
end

-- Typing must not be moved to another line: entering insert or replace mode in the proofreading
-- buffer turns follow off, as the follow key does, and the follow key turns it on again. Select
-- mode alone (`gh`, a mouse selection) does not turn it off, but typing over the selection enters
-- insert mode and does. Only the current buffer counts: a prompt or another window changes
-- nothing.
--
-- `editing[bufnr]` says that typing is under way, so that coming back into insert mode from a
-- temporary leave is not an entry. The typing ends when normal mode is reached ("n" exactly);
-- every other mode that is left for (the command line, an operator, visual mode, a completion
-- mode) is a leave that returns to the typing. Two exceptions are believed once the command is
-- done, because normal mode is passed on the way back: a snippet's jump ("s>n", "n>i") and the
-- speaker keys ("i>n", "n>v", "v>s"). The follow key and the `:` command that turn follow on
-- while typing change nothing about this. Insert mode that was carried into the buffer (a click
-- or a window switch from another buffer's insert mode) is entered with no mode change at all:
-- the first text change in it counts as the entry.
local typing_group = vim.api.nvim_create_augroup("HljodFollowTyping", { clear = true })
vim.api.nvim_create_autocmd({ "BufLeave", "BufWipeout" }, {
  group = typing_group,
  callback = function(args)
    editing[args.buf] = nil
  end,
})

-- The changedtick of each buffer as it was last seen with nothing being typed: when the buffer
-- becomes current in a window, after an edit in normal mode, and when typing ends. Neovim fires
-- `TextChangedI` when insert mode is carried in after an earlier change, and that is not typing:
-- only a tick that differs from this one is. bufnr -> changedtick; dropped when the buffer is
-- wiped.
local ticks = {}
local function note_tick(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    ticks[bufnr] = vim.api.nvim_buf_get_changedtick(bufnr)
  end
end
vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "TextChanged" }, {
  group = typing_group,
  callback = function(args)
    if args.event == "TextChanged" then
      -- Not in the one-key normal mode of `<C-o>` (`X<C-o>l` in one chunk): the text typed
      -- before it must not be taken for a quiet edit.
      if vim.fn.mode(1) == "n" then
        note_tick(args.buf)
      end
    else
      note_tick(vim.api.nvim_get_current_buf())
    end
  end,
})
vim.api.nvim_create_autocmd("BufWipeout", {
  group = typing_group,
  callback = function(args)
    ticks[args.buf] = nil
  end,
})

--- The typing state kept for a buffer: whether typing is under way, and the last quiet changedtick.
function M.typing_state(bufnr)
  return { editing[bufnr], ticks[bufnr] }
end

--- The session of the current buffer, when it is its proofreading buffer.
local function typing_session()
  local bufnr = vim.api.nvim_get_current_buf()
  local session = vim.b[bufnr].hljod_audio_key and M.get_session_for_buffer(bufnr) or nil
  if session and session.bufnr == bufnr then
    return session, bufnr
  end
  return nil, bufnr
end

vim.api.nvim_create_autocmd("ModeChanged", {
  group = typing_group,
  callback = function()
    local session, bufnr = typing_session()
    local event = vim.v.event --[[@as table]]
    local old, new = event.old_mode, event.new_mode
    if new == "n" then
      -- Insert or replace mode ends with the text already changed and no typing known (carried
      -- in, and the text and <Esc> were in the typeahead, so no TextChangedI came): that was
      -- typing.
      if
        session
        and follow.typing(old)
        and not editing[bufnr]
        and session.follow_cursor
        and ticks[bufnr] ~= vim.api.nvim_buf_get_changedtick(bufnr)
      then
        set_follow(session, bufnr, false)
      end
      note_tick(bufnr)
    end
    if not session then
      return
    end
    -- `:startreplace` and `:startgreplace` go "n>niR", "niR>R": the first step is the entry.
    local into_ni = old == "n" and new:match("^ni")
    if follow.typing(new) or into_ni then
      -- Coming back from `<C-o>` or a completion mode of insert or replace mode is not an entry
      -- even when no typing is known (insert mode carried in): the first text is.
      local returning = not into_ni and (old:match("^[iR]") or old:match("^ni") or old:match("^c"))
      if not editing[bufnr] and session.follow_cursor and not returning then
        set_follow(session, bufnr, false)
      end
      if not returning or editing[bufnr] then
        editing[bufnr] = true
      end
    elseif new == "n" and editing[bufnr] then
      -- Normal mode ends the typing, whichever mode it was left from (`<C-o>:stopinsert<CR>` too),
      -- except on the way through of a snippet's jump or a speaker line.
      local passing = old:match("^[sS\19]") or require("hljod.speaker").active(bufnr) or vim.snippet.active()
      if passing then
        vim.schedule(function()
          if vim.api.nvim_get_current_buf() == bufnr and not follow.editing(vim.fn.mode(1)) then
            editing[bufnr] = nil
          end
        end)
      else
        editing[bufnr] = nil
      end
    end
  end,
})

-- Text changed in insert or replace mode (a typed character, <BS>, <CR>, a paste, a completion)
-- in a buffer where no typing is known: the mode came in without a mode change. A change made
-- earlier is not that (see `ticks`).
vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
  group = typing_group,
  callback = function()
    local session, bufnr = typing_session()
    -- A tick that is the one last seen quiet is Neovim reporting an earlier change.
    if session and not editing[bufnr] and ticks[bufnr] ~= vim.api.nvim_buf_get_changedtick(bufnr) then
      editing[bufnr] = true
      if session.follow_cursor then
        set_follow(session, bufnr, false)
      end
    end
  end,
})

-- A span still open when the editor quits is written before exit.
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("HljodCoverage", { clear = true }),
  callback = function()
    for _, session in pairs(M.sessions) do
      coverage_close(session)
    end
  end,
})

return M

-- Revised subtitles generated from the proofreading buffer, and the two mpv
-- subtitle tracks (revised primary, machine original secondary).
local atomic = require("hljod.atomic")
local config = require("hljod.config")
local diagnostics = require("hljod.diagnostics")
local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")
local paths = require("hljod.paths")

local M = {}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

local function write_atomic(path, text)
  local ok, err = atomic.write(path, text)
  if not ok then
    return false, "could not write " .. path .. ": " .. tostring(err)
  end
  return true
end

---@param session hljod.Session
local function last_end_for(session, segments)
  if session.duration then
    return session.duration
  end
  local last = segments and segments[#segments] or nil
  if last then
    return last.start + config.current.srt_last_seconds
  end
  return nil
end

--- Generate the revised srt from buffer lines. Returns true on success, and the lines it could not
--- read (parser.unparsed_lines).
--- One session owns one buffer; the saved buffer writes the revised srt.
---@param session hljod.Session
function M.write_revised(session, bufnr)
  bufnr = bufnr or session.bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  -- plan
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local unparsed = parser.unparsed_lines(lines, session.clip_labels)
  local segments = parser.parse_lines(lines, session.clip_labels)
  local time_table = parser.build_time_table(segments)
  local text, ok = parser.to_srt(lines, last_end_for(session, segments), session.clip_labels)
  -- validate
  if #unparsed > 0 and config.current.save_warnings ~= "diagnostics" then
    notify("hljod: " .. parser.unparsed_warning(unparsed), vim.log.levels.WARN)
  end
  if not ok or not text then
    notify("hljod: segment times are not monotonic; revised srt not written", vim.log.levels.WARN)
    return false, unparsed
  end
  -- commit
  if session.bufnr == bufnr then
    session.segments = segments
    session.time_table = time_table
    session.lines = lines
    session.ref_lines = nil
  end
  -- mpv is the only reader of this file.
  local wrote, err = write_atomic(session.revised_srt, parser.srt_as_typed(text))
  if not wrote then
    notify("hljod: " .. tostring(err), vim.log.levels.ERROR)
    return false, unparsed
  end
  return true, unparsed
end

local MAX_SAVE_WARNINGS = 8

local function read_json_file(path)
  local file = io.open(path, "rb")
  if not file then
    return nil, "cannot read the file"
  end
  local text = file:read("*a")
  file:close()
  local ok, data = pcall(vim.json.decode, text)
  if not ok then
    return nil, "not valid JSON"
  end
  return data
end

local function stat_key(path)
  local uv = vim.uv or vim.loop
  local stat = uv.fs_stat(path)
  if not stat then
    return nil
  end
  return string.format("%d:%d:%d", stat.mtime.sec, stat.mtime.nsec, stat.size)
end

--- The machine transcript (WhisperX JSON) of the clip, parsed once per change of
--- the file. Nil when the clip has no usable JSON: the rules that need it are skipped.
---@param session hljod.Session
local function machine_segments(session, json_path)
  local key = stat_key(json_path)
  local cache = session.machine_cache
  if cache and cache.path == json_path and cache.key == key then
    return cache.segments
  end
  local data = read_json_file(json_path)
  local segments = data and proof_rules.machine_segments(data) or nil
  if segments and #segments == 0 then
    segments = nil
  end
  session.machine_cache = { path = json_path, key = key, segments = segments }
  return segments
end

--- The decoded corrections file next to the clip, or nil. A file that cannot be
--- read warns once per version of the file.
---@param session hljod.Session
local function corrections_file(session, path)
  local data, err = read_json_file(path)
  if data ~= nil and (type(data) ~= "table" or data[1] ~= nil) then
    data, err = nil, "not a JSON object"
  end
  if data == nil then
    local key = path .. ":" .. tostring(stat_key(path))
    if session.corrections_warned ~= key then
      session.corrections_warned = key
      notify(
        "hljod: "
          .. vim.fn.fnamemodify(path, ":t")
          .. " is unreadable ("
          .. err
          .. "); save checks that need it are skipped",
        vim.log.levels.WARN
      )
    end
    return nil
  end
  session.corrections_warned = nil
  return data
end

--- What the files next to the clip say, as `proof_rules.save_problems` takes it:
--- { segments = the machine transcript, corrections = the decoded corrections file }, each nil
--- when the clip has none (or it cannot be read). `unreadable` is the name of a corrections file that
--- is there and cannot be read. The files are parsed once per change.
---@param session hljod.Session
function M.clip_context(session, bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  local dir, stem = paths.clip_stem(name, config.current.proof_suffix, config.current.audio_exts)
  local sources = paths.find_sources(dir, stem, config.current.proof_suffix)
  local corrections_path = paths.find_corrections(dir, stem)
  local corrections = corrections_path and corrections_file(session, corrections_path) or nil
  return {
    segments = sources.json and machine_segments(session, sources.json) or nil,
    corrections = corrections,
    unreadable = corrections_path and not corrections and vim.fn.fnamemodify(corrections_path, ":t") or nil,
  }
end

--- Read the clip's speaker labels (the machine transcript's and the names of the corrections
--- file) into `session.clip_labels`, the set the reader takes (`parser.parse_lines(lines,
--- labels)`) so that it knows the labels the conversion knows. This reads files (stat-keyed
--- cache), so it is done at attach, at save, when the buffer is entered again or Neovim gets
--- focus, and by the speaker keys; never per cursor move or edit. Returns the clip context
--- and whether the set changed.
---@param session hljod.Session
function M.refresh_labels(session, bufnr)
  local ok, ctx = pcall(M.clip_context, session, bufnr)
  if not ok then
    ctx = { segments = nil, corrections = nil }
  end
  local labels = proof_rules.known_labels(ctx.segments, ctx.corrections)
  local changed = not vim.deep_equal(labels, session.clip_labels or {})
  session.clip_labels = labels
  return ctx, changed
end

--- Everything there is to say about the buffer's lines, sorted as proof_rules.save_problems does:
--- its problems, the lines the reader skips though hljod accepts them, and what was not checked.
--- The entries that save_problems did not make have `extra` set. `unparsed` is what
--- parser.unparsed_lines gave for these lines, when the caller has it.
---@param session hljod.Session
local function check(session, bufnr, unparsed)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local unreadable
  local ok, entries = pcall(function()
    local ctx = M.clip_context(session, bufnr)
    unreadable = ctx.unreadable
    return proof_rules.save_problems(
      lines,
      { segments = ctx.segments, corrections = ctx.corrections, include_reported = true }
    )
  end)
  if not ok then
    if not session.save_check_failed then
      session.save_check_failed = true
      notify("hljod: the save check failed (" .. tostring(entries) .. "); saving is not affected", vim.log.levels.WARN)
    end
    return { { rule = "check_failed", detail = entries, extra = true } }
  end
  local function add(entry)
    entry.extra = true
    entries[#entries + 1] = entry
  end
  local told = {}
  for _, entry in ipairs(entries) do
    told[entry.lnum or 0] = true
  end
  for _, entry in ipairs(unparsed or parser.unparsed_lines(lines, session.clip_labels)) do
    if not told[entry.lnum] then
      add({ lnum = entry.lnum, rule = "skipped_label" })
    end
  end
  for _, entry in ipairs(proof_rules.unchecked()) do
    add(entry)
  end
  if unreadable then
    add({ rule = "corrections_unreadable", file = unreadable })
  end
  return entries
end

--- One message per problem of save_problems (what --proof refuses), with the line number and what to
--- do; those that write_revised has already told are not repeated.
local function tell_each(entries)
  local problems = vim.tbl_filter(function(entry)
    return not entry.extra and not entry.reported
  end, entries)
  for index, problem in ipairs(problems) do
    if index > MAX_SAVE_WARNINGS then
      notify("hljod: " .. (#problems - MAX_SAVE_WARNINGS) .. " more problems in the file", vim.log.levels.WARN)
      break
    end
    local where = problem.lnum and ("line " .. problem.lnum) or "the file"
    notify("hljod: --proof refuses " .. where .. ": " .. proof_rules.save_problem_text(problem), vim.log.levels.WARN)
  end
end

--- Check the saved buffer, once, and say what was found, as `save_warnings` has it: diagnostics and
--- one short message, a message for each problem, or diagnostics and those messages. Never blocks
--- the save. The rule set lives in proof_rules.save_problems.
---@param session hljod.Session
function M.warn_proof_problems(session, bufnr, unparsed)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  session.check_due = nil
  local entries = check(session, bufnr, unparsed)
  local mode = config.current.save_warnings
  if mode == "messages" then
    diagnostics.clear(bufnr)
  else
    diagnostics.show(bufnr, entries)
  end
  if mode == "diagnostics" then
    local summary = diagnostics.summary(bufnr, entries)
    if summary then
      notify(summary, vim.log.levels.WARN)
    end
  else
    tell_each(entries)
  end
end

--- Check a buffer that has just been attached or read again, without a message, once Neovim has
--- shown it. A save in between has already done it.
---@param session hljod.Session
function M.check_soon(session, bufnr)
  if config.current.save_warnings == "messages" then
    return
  end
  session.check_due = true
  vim.schedule(function()
    if session.check_due and session.bufnr == bufnr and vim.api.nvim_buf_is_loaded(bufnr) then
      session.check_due = nil
      diagnostics.show(bufnr, check(session, bufnr))
    end
  end)
end

--- BufWritePost handler: regenerate and reload the primary track in mpv.
-- Reload is queued until track selection is ready so it never lands on
-- the wrong (auto-selected) track during startup.
---@param session hljod.Session
function M.on_buf_write(session, bufnr)
  if not session then
    return
  end
  local player = require("hljod.player")
  local proc = session.process
  local bound = session.bufnr
  local written, unparsed = M.write_revised(session, bufnr)
  M.warn_proof_problems(session, bufnr, unparsed)
  if not written then
    return
  end
  local subs_ready = session.subs_ready and session.sub_ids and session.sub_ids.revised
  if not subs_ready then
    session.pending_sub_reload = true
    return
  end
  session.pending_sub_reload = nil
  session.send_command({ "sub-reload" }, function(err)
    if not player.callback_live(session, proc, bound, err) then
      return
    end
    -- sub-reload can re-add the track with a new id; reselect by filename.
    M.select_tracks(session, nil, proc, bound)
  end)
end

local function canonical(path)
  return paths.normalize(path) or vim.fn.fnamemodify(path, ":p")
end

--- Select the revised and original subtitle tracks by track-list id.
--- (sub-add with "auto" alone selects nothing in mpv 0.42 headless.)
---@param session hljod.Session
---@param proc hljod.Process?
function M.select_tracks(session, done, proc, bufnr)
  local player = require("hljod.player")
  proc = proc or session.process
  bufnr = bufnr or session.bufnr
  local function live(err)
    return player.callback_live(session, proc, bufnr, err)
  end
  local send = function(command, cb)
    session.send_command(command, cb)
  end
  local attempts = 0
  local function drain_pending_reload(finish)
    if not live() then
      return
    end
    session.subs_ready = session.sub_ids and session.sub_ids.revised ~= nil
    local pending = session.pending_sub_reload
    session.pending_sub_reload = nil
    if pending and session.subs_ready and (session.state == "connecting" or session.state == "connected") then
      session.send_command({ "sub-reload" }, function(err)
        if not live(err) then
          return
        end
        -- sub-reload can re-add the track with a new id; reselect by filename.
        M.select_tracks(session, finish, proc, bufnr)
      end)
    else
      if session.subs_ready and proc then
        proc.subs_generation = (proc.subs_generation or 0) + 1
      end
      finish()
    end
  end
  local function try_select()
    if not live() then
      return
    end
    if session.state ~= "connecting" and session.state ~= "connected" then
      return
    end
    attempts = attempts + 1
    send({ "get_property", "track-list" }, function(err, tracks)
      if not live() then
        return
      end
      if session.state ~= "connecting" and session.state ~= "connected" then
        return
      end
      local revised_srt = session.revised_srt
      local original_srt = session.original_srt
      if not revised_srt then
        return
      end
      local revised_id, original_id = nil, nil
      if err == nil and type(tracks) == "table" then
        for _, track in ipairs(tracks) do
          if track.type == "sub" and track["external-filename"] then
            local path = canonical(track["external-filename"])
            if path == canonical(revised_srt) then
              revised_id = track.id
            elseif original_srt and path == canonical(original_srt) then
              original_id = track.id
            end
          end
        end
      end
      if err == "connection closed" or err == "mpv is not running" then
        session.sub_ids = { revised = revised_id, original = original_id }
        return
      end
      local want_original = config.current.subs_original and original_srt and vim.fn.filereadable(original_srt) == 1
      if (not revised_id or (want_original and not original_id)) and attempts < 30 then
        -- Re-issue sub-add for the missing track(s): a sub-add that
        -- raced the file load can be dropped by mpv without a trace.
        if not revised_id then
          send({ "sub-add", revised_srt, "auto" })
        end
        if want_original and not original_id and original_srt then
          send({ "sub-add", original_srt, "auto" })
        end
        vim.defer_fn(function()
          if not live() then
            return
          end
          try_select()
        end, 100)
        return
      end
      session.sub_ids = { revised = revised_id, original = original_id }
      local function finish()
        drain_pending_reload(function()
          if done then
            done()
          end
        end)
      end
      if not revised_id then
        notify("hljod: revised subtitle track not found in mpv", vim.log.levels.WARN)
        session.subs_ready = false
        if done then
          done()
        end
        return
      end
      send({ "set_property", "sid", revised_id }, function(err_set_sid)
        if not live(err_set_sid) then
          return
        end
        if session.state ~= "connecting" and session.state ~= "connected" then
          finish()
          return
        end
        if original_id then
          send({ "set_property", "secondary-sid", original_id }, function(err2)
            if not live(err2) then
              return
            end
            finish()
          end)
        else
          finish()
        end
      end)
    end)
  end
  try_select()
end

--- Load revised (and optionally original) subtitles and select them.
---@param session hljod.Session
function M.load_tracks(session, done)
  local player = require("hljod.player")
  local proc = session.process
  local bufnr = session.bufnr
  local send = function(command, cb)
    session.send_command(command, cb)
  end
  send({ "sub-add", session.revised_srt, "auto" }, function(err)
    if not player.callback_live(session, proc, bufnr, err) then
      return
    end
    local original = session.original_srt
    if config.current.subs_original and original and vim.fn.filereadable(original) == 1 then
      send({ "sub-add", original, "auto" }, function(err2)
        if not player.callback_live(session, proc, bufnr, err2) then
          return
        end
        M.select_tracks(session, done, proc, bufnr)
      end)
    else
      M.select_tracks(session, done, proc, bufnr)
    end
  end)
end

return M

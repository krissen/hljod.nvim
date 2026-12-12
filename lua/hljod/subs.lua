-- Revised subtitles generated from the korr buffer, and the two mpv
-- subtitle tracks (revised primary, machine original secondary).
local config = require("hljod.config")
local parser = require("hljod.parser")

local M = {}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

local function write_atomic(path, text)
  local tmp = path .. ".tmp-" .. tostring(vim.fn.getpid())
  local file = io.open(tmp, "w")
  if not file then
    return false, "could not open " .. tmp
  end
  local written, write_err = file:write(text)
  local closed, close_err = file:close()
  if not written or not closed then
    os.remove(tmp)
    return false, "could not write " .. tmp .. ": " .. tostring(write_err or close_err)
  end
  local ok = os.rename(tmp, path)
  if not ok then
    os.remove(tmp)
    return false, "could not rename " .. tmp .. " to " .. path
  end
  return true
end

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

--- Generate the revised srt from buffer lines. Returns true on success.
--- One session owns one buffer; the saved buffer writes the revised srt.
function M.write_revised(session, bufnr)
  bufnr = bufnr or session.bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  -- Continuation lines (with or without a speaker change) belong to
  -- the segment above and never warn; only lines before the first
  -- timestamped segment are orphans worth reporting.
  local unparsed = parser.unparsed_lines(lines)
  if #unparsed > 0 then
    notify(
      "hljod: "
        .. tostring(#unparsed)
        .. " line(s) before the first timestamped segment (lines "
        .. table.concat(unparsed, ", ")
        .. "); skipped in revised srt",
      vim.log.levels.WARN
    )
  end
  local segments = parser.parse_lines(lines)
  if session.bufnr == bufnr then
    session.segments = segments
    session.time_table = parser.build_time_table(segments)
    session.lines = lines
    session.ref_lines = nil
  end
  local text, ok = parser.to_srt(lines, last_end_for(session, segments))
  if not ok or not text then
    notify("hljod: segment times are not monotonic; revised srt not written", vim.log.levels.WARN)
    return false
  end
  local wrote, err = write_atomic(session.revised_srt, text)
  if not wrote then
    notify("hljod: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

--- BufWritePost handler: regenerate and reload the primary track in mpv.
-- Reload is queued until track selection is ready so it never lands on
-- the wrong (auto-selected) track during startup.
function M.on_buf_write(session, bufnr)
  if not session then
    return
  end
  if not M.write_revised(session, bufnr) then
    return
  end
  local subs_ready = session.subs_ready and session.sub_ids and session.sub_ids.revised
  if not subs_ready then
    session.pending_sub_reload = true
    return
  end
  session.pending_sub_reload = nil
  session.send_command({ "sub-reload" }, function(err)
    if err and err ~= "mpv is not running" then
      notify("hljod: sub-reload failed: " .. tostring(err), vim.log.levels.WARN)
      return
    end
    -- sub-reload can re-add the track with a new id; reselect by filename.
    M.select_tracks(session)
  end)
end

local function canonical(path)
  return vim.fn.fnamemodify(path, ":p")
end

--- Select the revised and original subtitle tracks by track-list id.
--- (sub-add with "auto" alone selects nothing in mpv 0.42 headless.)
function M.select_tracks(session, done)
  local send = function(command, cb)
    session.send_command(command, cb)
  end
  local attempts = 0
  local function refresh_subtitle_display(on_done)
    -- After sub-reload mpv may not decode/render the subtitle until
    -- a real position change. A no-op seek to the same position does
    -- not refresh sub-text. Nudge back then return to the same position.
    session.send_command({ "get_property", "pause" }, function(perr, paused)
      if perr ~= nil or paused ~= true then
        on_done()
        return
      end
      session.send_command({ "get_property", "time-pos" }, function(err, pos)
        if err or type(pos) ~= "number" then
          on_done()
          return
        end
        local nudge = math.max(0, pos - 0.05)
        session.send_command({ "seek", tostring(nudge), "absolute+exact" }, function()
          session.send_command({ "seek", tostring(pos), "absolute+exact" }, function()
            on_done()
          end)
        end)
      end)
    end)
  end

  local function drain_pending_reload(finish)
    local ready = session.sub_ids and session.sub_ids.revised ~= nil
    local pending = session.pending_sub_reload
    session.pending_sub_reload = nil
    if pending and ready and (session.state == "connecting" or session.state == "connected") then
      session.subs_ready = false
      session.send_command({ "sub-reload" }, function(err)
        if err and err ~= "mpv is not running" then
          notify("hljod: sub-reload failed: " .. tostring(err), vim.log.levels.WARN)
        end
        -- sub-reload can re-add the track with a new id; reselect by filename.
        M.select_tracks(session, finish)
      end)
    else
      if ready then
        refresh_subtitle_display(function()
          session.subs_ready = true
          session.subs_generation = (session.subs_generation or 0) + 1
          -- A write may have been queued while refresh was in flight.
          if session.pending_sub_reload and (session.state == "connecting" or session.state == "connected") then
            session.subs_ready = false
            local queued = session.pending_sub_reload
            session.pending_sub_reload = nil
            if queued then
              session.send_command({ "sub-reload" }, function(err)
                if err and err ~= "mpv is not running" then
                  notify("hljod: sub-reload failed: " .. tostring(err), vim.log.levels.WARN)
                end
                M.select_tracks(session, finish)
              end)
              return
            end
          end
          finish()
        end)
      else
        session.subs_ready = false
        finish()
      end
    end
  end
  local function try_select()
    if session.state ~= "connecting" and session.state ~= "connected" then
      if done then
        done()
      end
      return
    end
    attempts = attempts + 1
    send({ "get_property", "track-list" }, function(err, tracks)
      if session.state ~= "connecting" and session.state ~= "connected" then
        if done then
          done()
        end
        return
      end
      local revised_id, original_id = nil, nil
      if not err and type(tracks) == "table" then
        for _, track in ipairs(tracks) do
          if track.type == "sub" and track["external-filename"] then
            local path = canonical(track["external-filename"])
            if path == canonical(session.revised_srt) then
              revised_id = track.id
            elseif path == canonical(session.original_srt) then
              original_id = track.id
            end
          end
        end
      end
      if err == "connection closed" or err == "mpv is not running" then
        session.sub_ids = { revised = revised_id, original = original_id }
        if done then
          done()
        end
        return
      end
      local want_original = config.current.subs_original and vim.fn.filereadable(session.original_srt) == 1
      if (not revised_id or (want_original and not original_id)) and attempts < 30 then
        -- Re-issue sub-add for the missing track(s): a sub-add that
        -- raced the file load can be dropped by mpv without a trace.
        if not revised_id then
          send({ "sub-add", session.revised_srt, "auto" })
        end
        if want_original and not original_id then
          send({ "sub-add", session.original_srt, "auto" })
        end
        vim.defer_fn(try_select, 100)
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
      send({ "set_property", "sid", revised_id }, function()
        if session.state ~= "connecting" and session.state ~= "connected" then
          finish()
          return
        end
        if original_id then
          send({ "set_property", "secondary-sid", original_id }, finish)
        else
          finish()
        end
      end)
    end)
  end
  try_select()
end

--- Load revised (and optionally original) subtitles and select them.
function M.load_tracks(session, done)
  local send = function(command, cb)
    session.send_command(command, cb)
  end
  send({ "sub-add", session.revised_srt, "auto" }, function()
    if config.current.subs_original and vim.fn.filereadable(session.original_srt) == 1 then
      send({ "sub-add", session.original_srt, "auto" }, function()
        M.select_tracks(session, done)
      end)
    else
      M.select_tracks(session, done)
    end
  end)
end

return M

-- Per-buffer session state, stale async continuations, and defensive
-- line handling when buffer content or attachment changes.

local hljod = require("hljod")
local player = require("hljod.player")
local follow = require("hljod.follow")
local parser = require("hljod.parser")
local ipc_module = require("hljod.ipc")

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(session_, name, predicate, what, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, what, timeout_ms)
end

local fixture_dir = nil
local bufnr = nil
local session = nil

local function run(cmd)
  local h = io.popen(cmd .. " 2>/dev/null")
  if not h then
    return ""
  end
  local out = h:read("*a") or ""
  h:close()
  return out
end

local function make_audio(name, duration)
  local path = fixture_dir .. "/" .. name
  run("ffmpeg -y -f lavfi -i sine=frequency=440:duration=" .. tostring(duration) .. " -ar 44100 -ac 1 " .. path)
  return path
end

local function seek_paused(time)
  helpers.seek_paused(player, parser, session, time)
end

local function follow_rows(buf)
  local rows = {}
  local marks = vim.api.nvim_buf_get_extmarks(buf, follow.namespace(), 0, -1, {})
  for _, mark in ipairs(marks) do
    rows[#rows + 1] = mark[2] + 1
  end
  table.sort(rows)
  return rows
end

local function loop_mark_rows(buf)
  local rows = {}
  local marks = vim.api.nvim_buf_get_extmarks(buf, follow.loop_namespace(), 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    rows[#rows + 1] = mark[2]
  end
  table.sort(rows)
  return rows
end

local function mini_diff_overlay(buf)
  local ok, mini_diff = pcall(require, "mini.diff")
  if not ok then
    return nil
  end
  local ok2, data = pcall(mini_diff.get_buf_data, buf)
  if ok2 and data then
    return data.overlay
  end
  return nil
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fixture_dir = vim.fn.tempname()
      vim.fn.mkdir(fixture_dir, "p")
      make_audio("clip.mp3", 30)
      local korr = fixture_dir .. "/clip_korr.txt"
      local lines = {
        "[00:00.00] SPEAKER_00: first",
        "[00:05.00] SPEAKER_01: second",
        "[00:10.00] SPEAKER_00: third",
        "[00:20.00] SPEAKER_01: fourth",
      }
      vim.fn.writefile(lines, korr)
      hljod.setup({
        window = false,
        waveform_editor = false,
        follow_cursor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd("edit " .. vim.fn.fnameescape(korr))
      bufnr = vim.api.nvim_get_current_buf()
      local started = hljod.start(bufnr)
      MiniTest.expect.equality(started, true)
      session = hljod.get_session(bufnr)
      wait_property(session, "duration", function(v)
        return type(v) == "number" and v > 20
      end, "duration")
      -- Confirm initial playback state so seeks are deterministic.
      player.set_pause(session, true)
      wait_property(session, "pause", function(v)
        return v == true
      end, "pause true")
      wait_until(function()
        return type(session.last_time_pos) == "number"
      end, "initial time-pos observed")
    end,
    post_case = function()
      for _, s in pairs(player.sessions) do
        if s.job or s.state == "connecting" then
          player.stop(s)
          wait_until(function()
            return s.job == nil
          end, "session stopped", 10000)
        end
      end
      local dir = fixture_dir
      for _, s in pairs(player.sessions) do
        if s.socket_path and vim.fn.filereadable(s.socket_path) == 1 then
          os.remove(s.socket_path)
        end
      end
      if dir then
        local pids = helpers.mpv_pids(dir)
        if pids ~= "" then
          for pid in pids:gmatch("%d+") do
            vim.fn.system({ "kill", "-9", pid })
          end
        end
        pcall(vim.fn.delete, dir, "rf")
      end
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

T["second buffer on same audio is refused"] = function()
  local audio = session.audio
  local korr2 = fixture_dir .. "/clip_other.txt"
  vim.fn.writefile({
    "[00:00.00] SPEAKER_00: intro",
    "[00:02.00] SPEAKER_01: moved earlier",
  }, korr2)
  vim.cmd("edit " .. vim.fn.fnameescape(korr2))
  local bufnr2 = vim.api.nvim_get_current_buf()
  local warned = nil
  local orig_notify = vim.notify
  vim.notify = function(msg, level, opts)
    warned = { msg = msg, level = level, opts = opts }
    return orig_notify(msg, level, opts)
  end
  local attached = player.attach_buffer(bufnr2, audio)
  vim.notify = orig_notify
  MiniTest.expect.equality(attached, nil)
  MiniTest.expect.equality(player.get_session_for_buffer(bufnr2), nil)
  MiniTest.expect.equality(vim.b[bufnr2].hljod_audio_key, nil)
  MiniTest.expect.equality(type(warned) == "table", true)
  MiniTest.expect.equality(warned.msg:find("already attached", 1, true) ~= nil, true)
  MiniTest.expect.equality(warned.msg:find("clip_korr.txt", 1, true) ~= nil, true)
  -- Original session/buffer is unchanged.
  MiniTest.expect.equality(player.get_session_for_buffer(bufnr), session)
  MiniTest.expect.equality(session.bufnr, bufnr)
end

T["insert-mode shorten does not move cursor or error on stale line"] = function()
  player.toggle_follow(bufnr)
  seek_paused(22)
  MiniTest.expect.equality(session.current_lnum, 4)

  -- Shorten buffer so the previously marked line no longer exists.
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "[00:00.00] SPEAKER_00: only" })
  local ok = pcall(vim.api.nvim_exec_autocmds, "TextChangedI", { buffer = bufnr })
  MiniTest.expect.equality(ok, true)

  -- A later time-pos update must not error and must not mark a missing line.
  session.last_time_pos = 22
  local ok2 = pcall(follow.on_time_pos, session, { move_cursor = false })
  MiniTest.expect.equality(ok2, true)
  -- The shortened buffer has one segment at line 1; mapping must clamp to it.
  MiniTest.expect.equality(session.current_lnum, 1)
  MiniTest.expect.equality(follow_rows(bufnr), { 1 })
  local cursor = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(cursor[1] >= 1 and cursor[1] <= vim.api.nvim_buf_line_count(bufnr), true)
end

T["stale start probe does not revive session after audio switch"] = function()
  local original = session
  local original_job = original.job
  local audio_a = original.audio
  local audio_b = make_audio("other.mp3", 30)

  -- Stop current session so start() will take the probe path.
  player.stop(original)
  wait_until(function()
    return original.job == nil
  end, "original stopped", 10000)
  if original_job and original_job > 0 then
    local waited = vim.fn.jobwait({ original_job }, 0)[1]
    MiniTest.expect.equality(waited ~= -1, true)
  end

  -- Attach to audio A but delay probe callback.
  local session_a = player.attach_buffer(bufnr, audio_a)
  local pending = nil
  local orig_probe = ipc_module.probe
  ipc_module.probe = function(_path, cb)
    pending = cb
  end
  local started = player.start(bufnr)
  MiniTest.expect.equality(started, true)
  MiniTest.expect.equality(type(pending), "function")

  -- Switch buffer to a different audio while start is waiting.
  local session_b = player.attach_buffer(bufnr, audio_b)
  MiniTest.expect.equality(session_b ~= nil, true)
  MiniTest.expect.equality(session_b ~= session_a, true)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, session_b.key)

  -- Release stale probe callback; it must not reattach or restart old session.
  local ok = pcall(pending, false)
  ipc_module.probe = orig_probe
  MiniTest.expect.equality(ok, true)
  vim.wait(200, function()
    return false
  end)

  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, session_b.key)
  MiniTest.expect.equality(player.get_session_for_buffer(bufnr), session_b)
  MiniTest.expect.equality(session_a.bufnr, nil)
  MiniTest.expect.equality(session_a.job, nil)
  MiniTest.expect.equality(session_a.state == "stopped" or session_a.state == "dead" or session_a.state == "idle", true)

  -- The new session can still start normally.
  local started_b = player.start(bufnr)
  MiniTest.expect.equality(started_b, true)
  wait_property(session_b, "duration", function(v)
    return type(v) == "number" and v > 20
  end, "session_b duration")
  player.stop(session_b)
  wait_until(function()
    return session_b.job == nil
  end, "session_b stopped", 10000)
end

T["audio switch in loop mode clears loop marks and overlay"] = function()
  seek_paused(10)
  local loop_done = false
  player.toggle_loop(bufnr, function()
    loop_done = true
  end)
  wait_until(function()
    return loop_done
  end, "loop toggled on")
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(#loop_mark_rows(bufnr) > 0, true)

  local other_audio = make_audio("other2.mp3", 30)
  local session2 = player.attach_buffer(bufnr, other_audio)
  MiniTest.expect.equality(session2 ~= nil, true)
  MiniTest.expect.equality(session2 ~= session, true)

  -- Old buffer: no loop marks/overlay/key left behind.
  MiniTest.expect.equality(loop_mark_rows(bufnr), {})
  MiniTest.expect.equality(follow_rows(bufnr), {})
  MiniTest.expect.equality(mini_diff_overlay(bufnr) == true, false)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, session2.key)

  -- Old session cleaned.
  MiniTest.expect.equality(session.bufnr, nil)
  MiniTest.expect.equality(session.loop_on, false)
end

T["buffer wipe during start probe leaves no connecting session"] = function()
  local original = session
  local audio_a = original.audio
  player.stop(original)
  wait_until(function()
    return original.job == nil
  end, "original stopped", 10000)

  local session_a = hljod.attach(bufnr, audio_a)
  local pending = nil
  local orig_probe = ipc_module.probe
  ipc_module.probe = function(_path, cb)
    pending = cb
  end
  local started = player.start(bufnr)
  MiniTest.expect.equality(started, true)
  MiniTest.expect.equality(type(pending), "function")

  -- Wipe buffer while probe is pending.
  vim.cmd("bwipeout!")
  vim.wait(50, function()
    return false
  end)

  local ok = pcall(pending, false)
  ipc_module.probe = orig_probe
  MiniTest.expect.equality(ok, true)
  vim.wait(200, function()
    return false
  end)

  MiniTest.expect.equality(session_a.bufnr, nil)
  MiniTest.expect.equality(session_a.job, nil)
  MiniTest.expect.equality(session_a.state == "stopped" or session_a.state == "dead" or session_a.state == "idle", true)
  MiniTest.expect.equality(player.sessions[session_a.key] == session_a, false)
  local pids = helpers.mpv_pids(fixture_dir)
  MiniTest.expect.equality(pids, "")
end

T["attach to audio owned by another buffer does not tear down current session"] = function()
  local audio_b = make_audio("other_owned.mp3", 30)
  local korr_b = fixture_dir .. "/other_owned_korr.txt"
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: other" }, korr_b)
  vim.cmd("edit " .. vim.fn.fnameescape(korr_b))
  local bufnr_b = vim.api.nvim_get_current_buf()
  local session_b = hljod.attach(bufnr_b, audio_b)
  MiniTest.expect.equality(session_b ~= nil, true)
  MiniTest.expect.equality(player.start(bufnr_b), true)
  wait_property(session_b, "duration", function(v)
    return type(v) == "number" and v > 20
  end, "b duration")

  vim.api.nvim_set_current_buf(bufnr)
  local warned = nil
  local orig_notify = vim.notify
  vim.notify = function(msg, level, opts)
    warned = { msg = msg, level = level, opts = opts }
    return orig_notify(msg, level, opts)
  end
  local result = player.attach_buffer(bufnr, audio_b)
  vim.notify = orig_notify

  MiniTest.expect.equality(result, nil)
  MiniTest.expect.equality(type(warned) == "table", true)
  MiniTest.expect.equality(warned.msg:find("already attached", 1, true) ~= nil, true)
  -- buffer A keeps its own session/audio/key
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, session.key)
  MiniTest.expect.equality(player.get_session_for_buffer(bufnr), session)
  MiniTest.expect.equality(session.bufnr, bufnr)
  -- mpv for audio A still alive
  MiniTest.expect.equality(session.job ~= nil, true)
  MiniTest.expect.equality(session.cleaned == true, false)
  -- autocommands still present
  local groups = vim.api.nvim_get_autocmds({ group = "HljodBuffer" .. bufnr })
  MiniTest.expect.equality(#groups > 0, true)

  player.stop(session_b)
  wait_until(function()
    return session_b.job == nil
  end, "b stopped", 10000)
end

return T

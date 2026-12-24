-- Integration tests against a real mpv (headless: --ao=null --vo=null).
-- Fixtures are generated with ffmpeg inside ./.tmp/tests/ and every
-- case stops its mpv; post_once asserts nothing is left behind.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil

local function run_system(command)
  local handle = io.popen(command .. " 2>/dev/null")
  if not handle then
    return ""
  end
  local output = handle:read("*a") or ""
  handle:close()
  return output
end

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function wait_property(session_, name, predicate, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, timeout_ms)
end

local near = helpers.near

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      vim.cmd("silent! %bwipeout!") -- an earlier file may leave a modified buffer
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH (integration tests require mpv)")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH (integration tests require ffmpeg)")
      end
      fixture_dir = helpers.fixture_dir("player")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local ffmpeg_cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      local output = run_system(ffmpeg_cmd)
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
      local proof = fixture_dir .. "/tone_proof.txt"
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, proof)
      local srt = {
        "1",
        "00:00:00,000 --> 00:00:05,000",
        "SPEAKER_00: segment 1",
        "",
      }
      vim.fn.writefile(srt, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      local proof = fixture_dir .. "/tone_proof.txt"
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, proof)
      vim.cmd.edit(vim.fn.fnameescape(proof))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
      local started = hljod.start(bufnr)
      MiniTest.expect.equality(started, true)
      local connected = wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end)
      if not connected then
        local detail = "mpv session did not connect"
        if session then
          local proc = session.process
          detail = detail
            .. " connect_error="
            .. tostring(proc and proc.connect_error)
            .. " log="
            .. table.concat(proc and proc.log_tail or {}, " | ")
        end
        error(detail)
      end
      -- Pause is the --pause start state; make sure seeks below are exact.
      helpers.wait_ready(player, session, { pause = true })
    end,
    post_case = function()
      if session then
        pcall(function()
          player.stop(session)
        end)
        wait_until(function()
          return session.proc_dead
        end, 5000)
      end
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.cmd --[[@as function]], "bwipeout! " .. bufnr)
      end
      session = nil --[[@as hljod.Session?]]
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
      MiniTest.expect.equality(vim.fn.getftype(player.socket_path_for(fixture_dir .. "/tone.mp3")), "")
    end,
  },
})

T["seek absolute+exact lands on the requested time while paused"] = function()
  helpers.seek_confirmed(player, session, 12, "seek absolute to 12")
  local ok, _, data = wait_property(session, "time-pos", function(value)
    return near(value, 12, 0.25)
  end)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(near(data, 12, 0.25), true)
end

T["seek relative+exact moves 3 seconds both ways"] = function()
  helpers.seek_confirmed(player, session, 12, "seek absolute to 12 (relative case)")
  wait_property(session, "time-pos", function(value)
    return near(value, 12, 0.25)
  end)
  player.seek_relative(session, -3)
  local ok_back = wait_property(session, "time-pos", function(value)
    return near(value, 9, 0.25)
  end)
  MiniTest.expect.equality(ok_back, true)
  player.seek_relative(session, 3)
  local ok_fwd = wait_property(session, "time-pos", function(value)
    return near(value, 12, 0.25)
  end)
  MiniTest.expect.equality(ok_fwd, true)
end

T["seek relative notify formats the actual delta"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  local done = false
  player.seek_relative(session, 10, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  vim.notify = original_notify
  ---@type table?
  local found = nil
  for _, msg in ipairs(messages) do
    if msg:find("+10 s", 1, true) then
      found = msg
    end
  end
  MiniTest.expect.equality(found ~= nil, true)
end

T["speed set and additive percentage-point step"] = function()
  player.set_speed_percent(session, 70)
  local ok70 = wait_property(session, "speed", function(value)
    return value == 0.7
  end)
  MiniTest.expect.equality(ok70, true)
  player.speed_step(session, 3)
  local ok73 = wait_property(session, "speed", function(value)
    return value == 0.73
  end)
  MiniTest.expect.equality(ok73, true)
  player.set_speed_percent(session, 140)
  local ok140 = wait_property(session, "speed", function(value)
    return value == 1.4
  end)
  MiniTest.expect.equality(ok140, true)
end

T["play from cursor line seeks to its timestamp and plays"] = function()
  vim.api.nvim_win_set_cursor(0, { 4, 0 }) -- segment starting at 15 s
  player.play_from_line(bufnr)
  local ok = wait_property(session, "pause", function(value)
    return value == false
  end)
  MiniTest.expect.equality(ok, true)
  local ok_time, _, data = wait_property(session, "time-pos", function(value)
    return type(value) == "number" and value >= 14.5 and value < 18
  end)
  MiniTest.expect.equality(ok_time, true)
  MiniTest.expect.equality(type(data), "number")
end

T["play from start seeks to zero"] = function()
  player.seek_absolute(session, 20)
  wait_property(session, "time-pos", function(value)
    return near(value, 20, 0.25)
  end)
  player.play_from_start(session)
  local ok = wait_property(session, "time-pos", function(value)
    return type(value) == "number" and value < 3
  end, 5000)
  MiniTest.expect.equality(ok, true)
end

T["buffer-local prefix keys are applied in normal mode only"] = function()
  local keys = require("hljod.keys")
  local effective = keys.effective()
  local mapping = vim.fn.maparg(effective.play_pause, "n", false, true)
  MiniTest.expect.equality(vim.tbl_isempty(mapping), false)
  MiniTest.expect.equality(mapping.buffer, 1)
  local seek = vim.fn.maparg(effective.seek_back_3, "n", false, true)
  MiniTest.expect.equality(vim.tbl_isempty(seek), false)
  local insert_mapping = vim.fn.maparg(effective.play_pause, "i", false, true)
  MiniTest.expect.equality(vim.tbl_isempty(insert_mapping), true)
end

T["observe_property time-pos survives across several commands"] = function()
  player.seek_absolute(session, 5)
  local ok1 = wait_until(function()
    local bs = player.buf_state(session, bufnr)
    return near(session.last_time_pos, 5, 0.3) and bs and bs.current_lnum == 2
  end, "observe confirmation at t=5 (line 2)")
  MiniTest.expect.equality(ok1, true)
  player.seek_absolute(session, 20)
  local ok2 = wait_until(function()
    local bs = player.buf_state(session, bufnr)
    return near(session.last_time_pos, 20, 0.3) and bs and bs.current_lnum == 5
  end, "observe confirmation at t=20 (line 5)")
  MiniTest.expect.equality(ok2, true)
  player.seek_absolute(session, 8)
  local ok3 = wait_until(function()
    local bs = player.buf_state(session, bufnr)
    return near(session.last_time_pos, 8, 0.3) and bs and bs.current_lnum == 2
  end, "observe confirmation at t=8 (line 2)")
  MiniTest.expect.equality(ok3, true)
  MiniTest.expect.equality((player.buf_state(session, bufnr) or {}).current_lnum, 2) -- segment [00:05, 00:10)
end

T["follow_cursor config initializes new sessions"] = function()
  MiniTest.expect.equality(session.follow_cursor, false)
  player.detach_buffer(bufnr)
  local dead = wait_until(function()
    return session.job == nil
  end, "detached", 10000)
  MiniTest.expect.equality(dead, true)

  hljod.setup({
    window = false,
    waveform_editor = false,
    follow_cursor = true,
    mpv_args_extra = { "--ao=null", "--vo=null" },
  })
  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  ---@type hljod.Session?
  local new_session = nil
  local connected = wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session ~= session and new_session.ipc ~= nil and new_session.ipc.connected
  end, "connected with follow_cursor config", 10000)
  MiniTest.expect.equality(connected, true)
  helpers.wait_ready(player, new_session)
  MiniTest.expect.equality(new_session.follow_cursor, true)
  session = new_session
end

T["restart after stop rebinds autocommands to the new session"] = function()
  local old = session
  local old_job = old.job
  player.stop(session)
  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  ---@type hljod.Session?
  local new_session = nil
  local connected = wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session.ipc ~= nil and new_session.ipc.connected
  end, 10000)
  MiniTest.expect.equality(connected, true)
  session = new_session -- hand over early for post_case cleanup
  wait_until(function()
    return old.job ~= old_job
  end, "old session exited after pending restart", 10000)
  helpers.wait_ready(player, new_session)
  if old_job and old_job > 0 then
    local waited = vim.fn.jobwait({ old_job }, 0)[1]
    MiniTest.expect.equality(waited ~= -1, true)
  end

  -- Edit buffer and fire TextChanged: must rebuild the session after restart.
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "[00:28.00] SPEAKER_00: added" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  MiniTest.expect.equality(#player.buf_state(session, bufnr).segments, 7) -- original 6 + 1
  MiniTest.expect.equality(session.bufnr, bufnr)

  -- Save triggers BufWritePost -> subs.on_buf_write on the new session.
  -- User scenario: paused on a cue, correct text, :w, subtitle updates
  -- without the test seeking after the write.
  helpers.seek_confirmed(player, new_session, 29, "seek to cue to correct")
  -- Correct the text at the current position (line 7, 00:28 covers 29s).
  vim.api.nvim_buf_set_lines(bufnr, 6, 7, false, { "[00:28.00] SPEAKER_00: corrected" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  local function subs_gen_of(s)
    return (s.process and s.process.subs_generation) or 0
  end
  local subs_gen = subs_gen_of(new_session)
  vim.cmd("silent write")
  wait_until(function()
    return subs_gen_of(new_session) > subs_gen
  end, "subs reload complete after write")
  -- No seek: the subtitle must refresh at the current paused position.
  local ok = wait_property(new_session, "sub-text", function(value)
    return type(value) == "string" and value:find("corrected", 1, true) ~= nil
  end, 10000)
  MiniTest.expect.equality(ok, true)
end

T["explicit audio attachment survives stop/start and pending restart"] = function()
  local other = fixture_dir .. "/other.mp3"
  if vim.fn.filereadable(other) ~= 1 then
    local cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=660:duration=30' -c:a libmp3lame -b:a 128k "
      .. vim.fn.shellescape(other)
    vim.fn.system(cmd)
  end
  MiniTest.expect.equality(vim.fn.filereadable(other), 1)

  -- Attach explicit other audio and start it.
  local attached = hljod.attach(bufnr, other)
  MiniTest.expect.equality(attached ~= nil, true)
  MiniTest.expect.equality(attached.audio, other)
  local started0 = hljod.start(bufnr)
  MiniTest.expect.equality(started0, true)
  ---@type hljod.Session?
  local s1 = nil
  wait_until(function()
    s1 = hljod.get_session(bufnr)
    return s1 ~= nil and s1.ipc ~= nil and s1.ipc.connected
  end, "connected on other", 10000)
  helpers.wait_ready(player, s1, { pause = true })
  MiniTest.expect.equality(s1.audio, other)
  local ok1 = wait_property(s1, "path", function(v)
    return v == other
  end, "mpv path is other")
  MiniTest.expect.equality(ok1, true)
  session = s1

  -- Stop then start: should keep other.mp3.
  player.stop(s1)
  wait_until(function()
    return s1.job == nil
  end, "stopped", 10000)
  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  ---@type hljod.Session?
  local s2 = nil
  wait_until(function()
    s2 = hljod.get_session(bufnr)
    return s2 ~= nil and s2.ipc ~= nil and s2.ipc.connected
  end, "restarted on other", 10000)
  helpers.wait_ready(player, s2, { pause = true })
  MiniTest.expect.equality(s2.audio, other)
  local ok2 = wait_property(s2, "path", function(v)
    return v == other
  end, "mpv path is other after restart")
  MiniTest.expect.equality(ok2, true)
  session = s2

  -- Pending restart (process death while exiting): should keep other.mp3.
  local old = s2
  local old_job = s2.job
  player.stop(old)
  local started2 = hljod.start(bufnr)
  MiniTest.expect.equality(started2, true)
  ---@type hljod.Session?
  local s3 = nil
  wait_until(function()
    s3 = hljod.get_session(bufnr)
    return s3 ~= nil and s3.ipc ~= nil and s3.ipc.connected
  end, "pending restart on other", 10000)
  wait_until(function()
    return old.job ~= old_job
  end, "old exited", 10000)
  helpers.wait_ready(player, s3)
  MiniTest.expect.equality(s3.audio, other)
  local ok3 = wait_property(s3, "path", function(v)
    return v == other
  end, "mpv path is other after pending restart")
  MiniTest.expect.equality(ok3, true)
  session = s3

  -- Detach clears the explicit choice.
  player.detach_buffer(bufnr)
  wait_until(function()
    return s3.job == nil
  end, "detached", 10000)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_override, nil)
end

return T

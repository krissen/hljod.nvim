-- Invariant matrix: every public playback action in every
-- session state must either succeed via its callback or fail via its
-- callback -- never a Lua error. States: idle (attached, never
-- started), connecting (delayed wrapper mpv), connected, after mpv
-- death, after stop, and failed connect. The delayed wrapper sleeps
-- 2 s before exec'ing the real mpv, which is what exposed the nil-ipc
-- crash in play_from_start (player.lua:453) that headless runs hid.
-- The play actions (play/pause, play from line, play from start) are the
-- exception when mpv is not running: they start it and then play.

local hljod = require("hljod")
local player = require("hljod.player")

local NOT_RUNNING = "mpv is not running"

---@type string?
local fixture_dir = nil
local real_mpv = nil
---@type string?
local original_path = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil

local PRISTINE = {
  "[00:00.00] SPEAKER_00: segment one",
  "[00:10.00] SPEAKER_00: segment two",
  "[00:20.00] SPEAKER_00: segment three",
  "[00:30.00] SPEAKER_00: segment four",
  "[00:40.00] SPEAKER_00: segment five",
  "[00:50.00] SPEAKER_00: segment six",
}

-- Actions that start mpv when it is not running, instead of failing.
local PLAY_ACTIONS = { toggle_pause = true, play_from_start = true, play_from_line = true }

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

local function set_path_mode(mode)
  if mode == "delay" then
    vim.env.PATH = fixture_dir .. "/bin-delay:" .. original_path
  elseif mode == "fail" then
    vim.env.PATH = fixture_dir .. "/bin-fail:" .. original_path
  else
    vim.env.PATH = original_path
  end
end

local function actions()
  return {
    {
      "toggle_pause",
      function(cb)
        player.toggle_pause(session, cb)
      end,
      NOT_RUNNING,
    },
    {
      "set_pause",
      function(cb)
        player.set_pause(session, true, cb)
      end,
      NOT_RUNNING,
    },
    {
      "seek_absolute",
      function(cb)
        player.seek_absolute(session, 5, cb)
      end,
      NOT_RUNNING,
    },
    {
      "seek_relative",
      function(cb)
        player.seek_relative(session, 3, cb)
      end,
      NOT_RUNNING,
    },
    {
      "set_speed",
      function(cb)
        player.set_speed_percent(session, 70, cb)
      end,
      NOT_RUNNING,
    },
    {
      "speed_step",
      function(cb)
        player.speed_step(session, 3, cb)
      end,
      NOT_RUNNING,
    },
    {
      "play_from_start",
      function(cb)
        player.play_from_start(session, cb)
      end,
      NOT_RUNNING,
    },
    {
      "play_from_line",
      function(cb)
        player.play_from_line(bufnr, cb)
      end,
      NOT_RUNNING,
    },
    {
      "toggle_loop",
      function(cb)
        player.toggle_loop(bufnr, cb)
      end,
      NOT_RUNNING,
    },
    {
      "shift_loop",
      function(cb)
        player.shift_loop(bufnr, 1, cb)
      end,
      "loop off",
    },
    {
      "get_property",
      function(cb)
        player.get_property(session, "speed", cb)
      end,
      NOT_RUNNING,
    },
    {
      "set_property",
      function(cb)
        player.set_property(session, "speed", 1, cb)
      end,
      NOT_RUNNING,
    },
  }
end

--- Run one action; returns ok (no Lua error), called, err.
local function run_action(fn)
  local result = { called = false, err = "__pending__" }
  local ok, call_err = pcall(fn, function(err)
    result.called = true
    result.err = err
  end)
  result.ok = ok
  result.call_err = call_err
  if ok then
    vim.wait(3000, function()
      return result.called
    end, 25)
  end
  return result
end

local function expect_action_failure(name, fn, expected_err)
  local result = run_action(fn)
  MiniTest.expect.equality(result.ok, true, { fail_reason = name .. " must not raise: " .. tostring(result.call_err) })
  MiniTest.expect.equality(result.called, true, { fail_reason = name .. " must call back: " .. tostring(result.err) })
  MiniTest.expect.equality(result.err, expected_err, { fail_reason = name .. " error" })
end

local function expect_failure_any(name, fn, allowed)
  local result = run_action(fn)
  MiniTest.expect.equality(result.ok, true, { fail_reason = name .. " must not raise: " .. tostring(result.call_err) })
  MiniTest.expect.equality(result.called, true, { fail_reason = name .. " must call back" })
  local found = false
  for _, allowed_err in ipairs(allowed) do
    if result.err == allowed_err then
      found = true
    end
  end
  MiniTest.expect.equality(
    found,
    true,
    { fail_reason = name .. " error " .. tostring(result.err) .. " not in allowed set" }
  )
end

local function dead_or_stopped_expectation(action_name, default_err)
  -- After death or stop the session object still exists (state
  -- dead/stopped); actions must fail via callback.
  if action_name == "play_from_line" or action_name == "toggle_loop" then
    return { NOT_RUNNING }
  end
  if action_name == "shift_loop" then
    return { "loop off", NOT_RUNNING }
  end
  return { default_err }
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      real_mpv = vim.fn.exepath("mpv")
      if real_mpv == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      original_path = vim.env.PATH
      fixture_dir = helpers.fixture_dir("states")
      helpers.ensure_socket_free(fixture_dir .. "/tone.mp3")
      vim.fn.mkdir(fixture_dir .. "/bin-delay", "p")
      vim.fn.mkdir(fixture_dir .. "/bin-fail", "p")
      vim.fn.writefile({ "#!/bin/sh", "sleep 2", "exec " .. real_mpv .. ' "$@"' }, fixture_dir .. "/bin-delay/mpv")
      vim.fn.writefile({ "#!/bin/sh", "exit 1" }, fixture_dir .. "/bin-fail/mpv")
      os.execute("chmod +x " .. vim.fn.shellescape(fixture_dir .. "/bin-delay/mpv"))
      os.execute("chmod +x " .. vim.fn.shellescape(fixture_dir .. "/bin-fail/mpv"))
      local mp3 = fixture_dir .. "/tone.mp3"
      local output = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=330:duration=60' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
      local broken = fixture_dir .. "/broken.mp3"
      os.execute("head -c 204800 /dev/urandom > " .. vim.fn.shellescape(broken) .. " 2>/dev/null")
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: segment one",
        "[00:10.00] SPEAKER_00: segment two",
      }, fixture_dir .. "/broken_proof.txt")
    end,
    pre_case = function()
      set_path_mode("real")
      vim.fn.writefile(PRISTINE, fixture_dir .. "/tone_proof.txt")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = hljod.attach(bufnr)
      MiniTest.expect.equality(session ~= nil, true)
      MiniTest.expect.equality(session.state, "idle")
      session = hljod.get_session(bufnr)
    end,
    post_case = function()
      set_path_mode("real")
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
      set_path_mode("real")
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
      MiniTest.expect.equality(vim.fn.getftype(player.socket_path_for(fixture_dir .. "/tone.mp3")), "")
    end,
  },
})

T["idle: every action but play fails via callback, never raises"] = function()
  for _, action in ipairs(actions()) do
    if not PLAY_ACTIONS[action[1]] then
      expect_action_failure(action[1], action[2], action[3])
    end
  end
  MiniTest.expect.equality(player.toggle_follow(bufnr), true)
  MiniTest.expect.equality(player.toggle_follow(bufnr), false)
  -- An actual key press before :HljodStart must not throw; the key
  -- buffer attached, mpv never started) must not raise either.
  local keys = require("hljod.keys")
  local effective = keys.effective()
  local loop_map = vim.fn.maparg(effective.loop_toggle, "n", false, true)
  MiniTest.expect.equality(type(loop_map.callback), "function")
  MiniTest.expect.equality(pcall(loop_map.callback), true)
  MiniTest.expect.equality(session.state, "idle")
  MiniTest.expect.equality(session.job, nil)
  MiniTest.expect.equality(pcall(player.stop, session), true)
  MiniTest.expect.equality(session.state, "stopped")
end

T["connecting: actions queue in order and succeed on connect"] = function()
  set_path_mode("delay")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session.state, "connecting")
  -- A second start while the first is still probing must
  -- not spawn a second mpv.
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(session.state, "connecting")

  local results = {}
  local function issue(name, fn)
    results[name] = { called = false, err = "__pending__" }
    local record = results[name]
    local ok, call_err = pcall(fn, function(err)
      record.called = true
      record.err = err
    end)
    MiniTest.expect.equality(ok, true, { fail_reason = name .. " raised: " .. tostring(call_err) })
  end
  issue("seek", function(cb)
    player.seek_absolute(session, 45, cb)
  end)
  issue("speed", function(cb)
    player.set_speed_percent(session, 140, cb)
  end)
  issue("pause_cycle", function(cb)
    player.toggle_pause(session, cb)
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return results.seek.called and results.speed.called and results.pause_cycle.called
    end),
    true
  )
  MiniTest.expect.equality(results.seek.err, nil)
  MiniTest.expect.equality(results.speed.err, nil)
  MiniTest.expect.equality(results.pause_cycle.err, nil)
  MiniTest.expect.equality(session.state, "connected")
  local procs = helpers.mpv_pids(fixture_dir)
  local proc_count = 0
  for _ in procs:gmatch("%d+") do
    proc_count = proc_count + 1
  end
  MiniTest.expect.equality(proc_count, 1)
  local job_before = session.job
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(session.job, job_before)

  local speed_ok = wait_property(session, "speed", function(data)
    return data == 1.4
  end)
  MiniTest.expect.equality(speed_ok, true)

  local loop_err = "__pending__"
  player.toggle_loop(bufnr, function(err)
    loop_err = err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return loop_err ~= "__pending__"
    end),
    true
  )
  MiniTest.expect.equality(loop_err, nil)
  MiniTest.expect.equality(session.loop_a >= 24 and session.loop_a <= 28, true)
  MiniTest.expect.equality(session.loop_b - session.loop_a, 30)
end

T["connected: a rewound resume calls back once;"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
  end)
  helpers.wait_ready(player, session)
  helpers.seek_confirmed(player, session, 20, "seek to 20")
  player.set_pause(session, false)
  wait_until(function()
    return session.paused == false and session.last_time_pos >= 21
  end, "playing")
  player.set_pause(session, true)
  wait_until(function()
    return session.paused == true and session.pause_note ~= nil
  end, "pause noted")
  local calls = {}
  player.toggle_pause(session, function(err)
    calls[#calls + 1] = err == nil and "ok" or err
  end)
  wait_until(function()
    return #calls > 0
  end, "resume called back")
  vim.wait(300)
  MiniTest.expect.equality(calls, { "ok" })
  MiniTest.expect.equality(session.paused, false)
end

T["connecting then stop: queued actions fail via callback, no process left"] = function()
  set_path_mode("delay")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session.state, "connecting")
  local queued = { called = false, err = nil }
  local ok = pcall(function()
    player.seek_absolute(session, 10, function(err)
      queued.called = true
      queued.err = err
    end)
  end)
  MiniTest.expect.equality(ok, true)
  player.stop(session)
  MiniTest.expect.equality(session.state, "stopped")
  MiniTest.expect.equality(
    wait_until(function()
      return queued.called
    end, 3000),
    true
  )
  MiniTest.expect.equality(queued.err, NOT_RUNNING)
  MiniTest.expect.equality(
    wait_until(function()
      return session.proc_dead
    end, 5000),
    true
  )
end

T["connected: every action succeeds via callback"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end),
    true
  )
  helpers.wait_ready(player, session)
  for _, action in ipairs(actions()) do
    if action[1] ~= "shift_loop" then
      local result = run_action(action[2])
      MiniTest.expect.equality(result.ok, true, { fail_reason = action[1] .. " raised: " .. tostring(result.call_err) })
      MiniTest.expect.equality(result.called, true, { fail_reason = action[1] .. " must call back" })
      MiniTest.expect.equality(result.err, nil, { fail_reason = action[1] .. " error: " .. tostring(result.err) })
    end
  end
  local shift = run_action(function(cb)
    player.shift_loop(bufnr, 1, cb)
  end)
  MiniTest.expect.equality(shift.err, nil) -- loop was toggled on above
  player.set_pause(session, true)
end

T["after mpv death: every action but play fails via callback, never raises"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end),
    true
  )
  helpers.wait_ready(player, session)
  local pid = vim.fn.jobpid(session.job)
  MiniTest.expect.equality(pid > 0, true)
  local notify_messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    notify_messages[#notify_messages + 1] = msg
  end
  os.execute("kill -9 " .. pid)
  MiniTest.expect.equality(
    wait_until(function()
      return session.state == "dead" or session.proc_dead
    end, 5000),
    true
  )
  MiniTest.expect.equality(session.state, "dead")
  local death_notified = wait_until(function()
    for _, message in ipairs(notify_messages) do
      if message:find("mpv exited", 1, true) then
        return true
      end
    end
    return false
  end, 3000)
  vim.notify = original_notify
  MiniTest.expect.equality(death_notified, true)
  -- The binding (session, augroup, keymaps) must survive the crash.
  MiniTest.expect.equality(hljod.get_session(bufnr) ~= nil, true)
  MiniTest.expect.equality(session.bufnr, bufnr)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
  local maps = vim.api.nvim_buf_get_keymap(bufnr, "n")
  MiniTest.expect.equality(#maps > 0, true)
  local augroups = vim.api.nvim_get_autocmds({ group = "HljodBuffer" .. bufnr })
  MiniTest.expect.equality(#augroups > 0, true)
  -- A save after the crash rewrites the revised srt.
  local revised_path = fixture_dir .. "/tone_proof.srt"
  local function read_file(path)
    local handle = io.open(path, "r")
    if not handle then
      return nil
    end
    local content = handle:read("*a")
    handle:close()
    return content
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.00] SPEAKER_00: revised EDITED word" })
  vim.cmd.write()
  local after_save = read_file(revised_path)
  MiniTest.expect.equality(after_save ~= nil, true)
  MiniTest.expect.equality(after_save:find("revised EDITED word", 1, true) ~= nil, true)
  for _, action in ipairs(actions()) do
    if not PLAY_ACTIONS[action[1]] then
      expect_failure_any(action[1], action[2], dead_or_stopped_expectation(action[1], action[3]))
    end
  end
  local follow_ok, follow_result = pcall(player.toggle_follow, bufnr)
  MiniTest.expect.equality(follow_ok, true)
  MiniTest.expect.equality(type(follow_result), "boolean")
  -- :HljodStart restarts after the crash.
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected"
    end),
    true
  )
end

T["after stop: every action but play fails via callback, never raises"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end),
    true
  )
  helpers.wait_ready(player, session)
  player.stop(session)
  MiniTest.expect.equality(
    wait_until(function()
      return session.proc_dead
    end, 5000),
    true
  )
  for _, action in ipairs(actions()) do
    if not PLAY_ACTIONS[action[1]] then
      expect_failure_any(action[1], action[2], dead_or_stopped_expectation(action[1], action[3]))
    end
  end
end

T["failed connect: queued actions fail via callback, state dead"] = function()
  set_path_mode("fail")
  -- The exit/connect notifications are expected here: capture them
  -- instead of leaking "Error in command line:" into suite output.
  local notify_messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    notify_messages[#notify_messages + 1] = msg
  end
  MiniTest.expect.equality(hljod.start(bufnr), true)
  session = hljod.get_session(bufnr)
  local queued = { called = false, err = nil }
  local ok = pcall(function()
    player.seek_absolute(session, 10, function(err)
      queued.called = true
      queued.err = err
    end)
  end)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(
    wait_until(function()
      return queued.called
    end, 8000),
    true
  )
  MiniTest.expect.equality(queued.err, NOT_RUNNING)
  MiniTest.expect.equality(
    wait_until(function()
      return session.state == "dead"
    end, 5000),
    true
  )
  local exited_notified = wait_until(function()
    for _, message in ipairs(notify_messages) do
      if message:find("mpv exited", 1, true) then
        return true
      end
    end
    return false
  end, "mpv exited notification after failed connect")
  vim.notify = original_notify
  MiniTest.expect.equality(exited_notified, true)
  -- A failed connect/load keeps the binding too, and :HljodStart
  -- (with the real mpv back on PATH) restarts.
  MiniTest.expect.equality(hljod.get_session(bufnr) ~= nil, true)
  MiniTest.expect.equality(session.bufnr, bufnr)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
  local maps = vim.api.nvim_buf_get_keymap(bufnr, "n")
  MiniTest.expect.equality(#maps > 0, true)
  set_path_mode("real")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected"
    end),
    true
  )
end

T["stop of a never-started session leaves a foreign socket alone"] = function()
  local socket_path = session.socket_path
  MiniTest.expect.equality(session.process == nil or session.process.owns_socket == false, true)
  if vim.fn.getftype(socket_path) ~= "" then
    vim.uv.fs_unlink(socket_path)
  end
  local server = vim.uv.new_pipe(false)
  MiniTest.expect.equality(server:bind(socket_path), 0)
  MiniTest.expect.equality(server:listen(128, function() end), 0)
  local ok = pcall(player.stop, session)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(vim.fn.getftype(socket_path) ~= "", true)
  server:close()
  vim.wait(300, function()
    return false
  end, 25)
  if vim.fn.getftype(socket_path) ~= "" then
    vim.uv.fs_unlink(socket_path)
  end
end

T["detaching the buffer without mpv removes session and band"] = function()
  local waveform_mod = require("hljod.waveform")
  hljod.setup({
    window = false,
    waveform_editor = true,
    mpv_args_extra = { "--ao=null", "--vo=null" },
  })
  MiniTest.expect.equality(waveform_mod.open(session), true)
  local win = session.wave_win
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), true)
  player.detach_buffer(bufnr)
  MiniTest.expect.equality(hljod.get_session(bufnr), nil)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["broken audio file: end-file error notifies once, queue fails, no tracks"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/broken_proof.txt"))
  local broken_buf = vim.api.nvim_get_current_buf()
  local broken_session = hljod.attach(broken_buf)
  MiniTest.expect.equality(broken_session ~= nil, true)
  MiniTest.expect.equality(hljod.start(broken_buf), true)
  local queued = { called = false, err = nil }
  local ok = pcall(function()
    player.seek_absolute(broken_session, 5, function(err)
      queued.called = true
      queued.err = err
    end)
  end)
  MiniTest.expect.equality(ok, true)
  local notified = wait_until(function()
    for _, message in ipairs(messages) do
      if message:find("could not load", 1, true) then
        return true
      end
    end
    return false
  end, "could-not-load notification for broken audio")
  vim.notify = original_notify
  MiniTest.expect.equality(notified, true)
  MiniTest.expect.equality(
    wait_until(function()
      return queued.called
    end, "queued seek fails after load error"),
    true
  )
  MiniTest.expect.equality(queued.err, NOT_RUNNING)
  MiniTest.expect.equality(broken_session.state, "dead")
  MiniTest.expect.equality(broken_session.sub_ids, nil)
  -- The load-failure exit keeps the binding, like a crash.
  MiniTest.expect.equality(hljod.get_session(broken_buf) ~= nil, true)
  MiniTest.expect.equality(broken_session.bufnr, broken_buf)
  MiniTest.expect.equality(vim.b[broken_buf].hljod_audio_key ~= nil, true)
  MiniTest.expect.equality(#vim.api.nvim_buf_get_keymap(broken_buf, "n") > 0, true)
  vim.cmd("bwipeout! " .. broken_buf)
end

T["connecting gate opens promptly after first time-pos"] = function()
  set_path_mode("delay")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session.state, "connecting")
  vim.wait(300, function()
    return false
  end, 25)
  MiniTest.expect.equality(session.state, "connecting")
  MiniTest.expect.equality(session.duration, nil)
  local t_duration = nil
  wait_until(function()
    if session.duration ~= nil and t_duration == nil then
      t_duration = vim.uv.now()
    end
    return session.duration ~= nil
  end, "duration known")
  MiniTest.expect.equality(
    wait_until(function()
      return session.state == "connected"
    end, "connected promptly after duration"),
    true
  )
  local delta = vim.uv.now() - t_duration
  MiniTest.expect.equality(delta <= 2000, true)
end

T["stop followed by start restarts after the old mpv exits"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end, "connected before stop"),
    true
  )
  helpers.wait_ready(player, session)
  local old = session
  local old_job = old.job
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  player.stop(session)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  local reconnected = wait_until(function()
    local current = hljod.get_session(bufnr)
    return current ~= nil and current.state == "connected" and current.last_time_pos ~= nil
  end, "restarted after stop")
  vim.notify = original_notify
  MiniTest.expect.equality(reconnected, true)
  session = hljod.get_session(bufnr)
  helpers.wait_ready(player, session)
  MiniTest.expect.equality(
    wait_until(function()
      return old.job ~= old_job
    end, "old session exited after pending restart"),
    true
  )
  if old_job and old_job > 0 then
    local waited = vim.fn.jobwait({ old_job }, 0)[1]
    MiniTest.expect.equality(waited ~= -1, true)
  end
  for _, message in ipairs(messages) do
    MiniTest.expect.equality(message:find("mpv is not running", 1, true), nil)
  end
  local procs = helpers.mpv_pids(fixture_dir)
  local count = 0
  for _ in procs:gmatch("%d+") do
    count = count + 1
  end
  MiniTest.expect.equality(count, 1)
  local restarted = hljod.get_session(bufnr)
  player.stop(restarted)
  MiniTest.expect.equality(
    wait_until(function()
      return restarted.proc_dead
    end, "restarted session stops"),
    true
  )
end

--- Wait until mpv is connected (it opens paused).
local function expect_connected()
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end),
    true
  )
end

--- Wait until mpv is connected and playing.
local function expect_playing()
  expect_connected()
  wait_property(session, "pause", function(v)
    return v == false
  end)
end

local function run_play(name)
  local by_name = {}
  for _, action in ipairs(actions()) do
    by_name[action[1]] = action[2]
  end
  local result = run_action(by_name[name])
  MiniTest.expect.equality(result.ok, true, { fail_reason = name .. " must not raise" })
  MiniTest.expect.equality(result.called, true, { fail_reason = name .. " must call back" })
  MiniTest.expect.equality(result.err, nil, { fail_reason = name .. " error " .. tostring(result.err) })
end

for _, name in ipairs({ "toggle_pause", "play_from_start", "play_from_line" }) do
  T["idle: " .. name .. " starts mpv and plays"] = function()
    if name == "play_from_line" then
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
    end
    run_play(name)
    expect_playing()
    if name == "play_from_line" then
      wait_property(session, "time-pos", function(v)
        return type(v) == "number" and v >= 19.5
      end)
    end
  end
end

T["idle: the play key starts mpv and plays"] = function()
  local keys = require("hljod.keys")
  local pause_map = vim.fn.maparg(keys.effective().play_pause, "n", false, true)
  MiniTest.expect.equality(type(pause_map.callback), "function")
  MiniTest.expect.equality(pcall(pause_map.callback), true)
  expect_playing()
end

T["after stop: play starts mpv again and plays"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  expect_connected()
  helpers.wait_ready(player, session)
  player.stop(session)
  MiniTest.expect.equality(
    wait_until(function()
      return session.proc_dead
    end, 5000),
    true
  )
  run_play("toggle_pause")
  expect_playing()
end

T["after mpv death: play from start starts mpv again and plays"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  expect_connected()
  helpers.wait_ready(player, session)
  local original_notify = vim.notify
  vim.notify = function() end
  os.execute("kill -9 " .. vim.fn.jobpid(session.job))
  MiniTest.expect.equality(
    wait_until(function()
      return session.state == "dead" and session.proc_dead
    end, 5000),
    true
  )
  vim.notify = original_notify
  run_play("play_from_start")
  expect_playing()
end

T["right after stop: play from line waits for the restart and plays there"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  expect_connected()
  helpers.wait_ready(player, session)
  player.stop(session)
  -- Old mpv still exiting: the play request must survive the restart.
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  run_play("play_from_line")
  expect_playing()
  wait_property(session, "time-pos", function(v)
    return type(v) == "number" and v >= 29.5
  end)
end

--- Start, then stop, leaving the old mpv exiting (restart window).
local function enter_exit_window()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  expect_connected()
  helpers.wait_ready(player, session)
  player.stop(session)
end

local function counting_cb()
  local record = { calls = 0, err = nil }
  record.fn = function(err)
    record.calls = record.calls + 1
    record.err = err
  end
  return record
end

T["right after stop: a second play supersedes the first, which reports superseded once"] = function()
  enter_exit_window()
  local first, second = counting_cb(), counting_cb()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  player.play_from_line(bufnr, first.fn)
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  player.play_from_line(bufnr, second.fn)
  expect_playing()
  MiniTest.expect.equality(
    wait_until(function()
      return first.calls >= 1 and second.calls >= 1
    end, "both callbacks"),
    true
  )
  vim.wait(300)
  MiniTest.expect.equality(first.calls, 1)
  MiniTest.expect.equality(first.err, player.SUPERSEDED_ERR)
  MiniTest.expect.equality(second.calls, 1)
  MiniTest.expect.equality(second.err, nil)
end

T["right after stop: stopping again clears a deferred play with not running"] = function()
  enter_exit_window()
  local pending = counting_cb()
  player.play_from_start(session, pending.fn)
  player.stop(session)
  MiniTest.expect.equality(
    wait_until(function()
      return pending.calls >= 1
    end, "pending callback"),
    true
  )
  vim.wait(300)
  MiniTest.expect.equality(pending.calls, 1)
  MiniTest.expect.equality(pending.err, NOT_RUNNING)
  MiniTest.expect.equality(session.pending_play, nil)
end

T["right after stop: toggle_pause deferral reports superseded once too"] = function()
  enter_exit_window()
  local first, second = counting_cb(), counting_cb()
  player.toggle_pause(bufnr, first.fn)
  player.toggle_pause(bufnr, second.fn)
  expect_playing()
  wait_until(function()
    return first.calls >= 1 and second.calls >= 1
  end, "both callbacks")
  vim.wait(300)
  MiniTest.expect.equality(first.calls, 1)
  MiniTest.expect.equality(first.err, player.SUPERSEDED_ERR)
  MiniTest.expect.equality(second.calls, 1)
end

T["right after stop: play from line starts at the originally chosen segment"] = function()
  enter_exit_window()
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  player.play_from_line(bufnr)
  -- The cursor moves while the old mpv is still exiting.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  expect_playing()
  wait_property(session, "time-pos", function(v)
    return type(v) == "number" and v >= 29.5
  end)
end

T["idle: play with the audio file gone reports not running"] = function()
  session.audio = fixture_dir .. "/missing.mp3"
  local original_notify = vim.notify
  vim.notify = function() end
  local by_name = {}
  for _, action in ipairs(actions()) do
    by_name[action[1]] = action[2]
  end
  for _, name in ipairs({ "toggle_pause", "play_from_start", "play_from_line" }) do
    local result = run_action(by_name[name])
    MiniTest.expect.equality(result.ok, true, { fail_reason = name .. " must not raise" })
    MiniTest.expect.equality(result.called, true, { fail_reason = name .. " must call back" })
    MiniTest.expect.equality(result.err, NOT_RUNNING, { fail_reason = name .. " error" })
  end
  vim.notify = original_notify
end

return T

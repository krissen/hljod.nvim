-- Coverage sidecar wiring against a real mpv (headless), driven with
-- simulated time-pos and pause events through the registered observers.
-- Asserts the lines that land in <clip>_coverage.jsonl.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil
---@type string?
local coverage_file = nil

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
local eq = MiniTest.expect.equality

local TIME_POS_ID = 1
local PAUSE_ID = 2
local SPEED_ID = 3

local function pos(time)
  session.ipc.observers[TIME_POS_ID](time)
end

local function set_paused(value)
  session.ipc.observers[PAUSE_ID](value)
end

--- mpv reports a speed (the observed property, not a request).
local function speed_obs(value)
  session.ipc.observers[SPEED_ID](value)
end

--- mpv's own events: a seek starts, playback restarts after it.
local function seek_event()
  session.ipc.on_event("seek", { event = "seek" })
end

local function restart_event()
  session.ipc.on_event("playback-restart", { event = "playback-restart" })
end

--- Simulate resuming playback from `time` and a run of position events
--- up to `to` in steps of 0.5 s.
local function play(from, to)
  if session.paused ~= true then
    set_paused(true)
  end
  pos(from)
  set_paused(false)
  local t = from
  while t < to do
    t = math.min(t + 0.5, to)
    pos(t)
  end
end

local function written()
  if vim.fn.filereadable(coverage_file) ~= 1 then
    return {}
  end
  local out = {}
  for _, line in ipairs(vim.fn.readfile(coverage_file)) do
    out[#out + 1] = vim.json.decode(line)
  end
  return out
end

local function brief(spans)
  local out = {}
  for _, s in ipairs(spans) do
    out[#out + 1] = string.format("%s-%s@%s/%s", s.start, s["end"], s.speed, s.mode)
  end
  return out
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("coverage")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg failed")
      end
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
    end,
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
      local proof = fixture_dir .. "/tone_proof.txt"
      coverage_file = fixture_dir .. "/tone_coverage.jsonl"
      vim.fn.delete(coverage_file)
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, proof)
      vim.cmd("silent! %bwipeout!")
      vim.cmd.edit(vim.fn.fnameescape(proof))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil
      MiniTest.expect.equality(hljod.start(bufnr), true)
      wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end, "connected", 10000)
      helpers.wait_ready(player, session, { pause = true })
      ---@cast session hljod.Session  (the wait above set it)
      wait_until(function()
        return session.paused == true
      end, "pause observed")
      session.coverage_tracker = require("hljod.coverage").new_tracker()
      session.mpv_speed = 1.0
    end,
    post_case = function()
      if session and session.ipc then
        session.ipc.send = nil
      end
      if session then
        pcall(function()
          player.stop(session)
        end)
        wait_until(function()
          return session.proc_dead
        end, 5000)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      session = nil
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["the coverage file is named after the proofreading file"] = function()
  eq(vim.fn.fnamemodify(session.coverage_path, ":t"), "tone_coverage.jsonl")
end

T["pause is observed from mpv"] = function()
  set_paused(false)
  eq(session.paused, false)
  set_paused(true)
  eq(session.paused, true)
end

T["normal play writes one span on pause"] = function()
  play(10, 12)
  eq(written(), {})
  set_paused(true)
  local spans = written()
  eq(brief(spans), { "10-12@1/play" })
  eq(type(spans[1].created), "string")
  eq(spans[1].created:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil, true)
end

T["position events while paused open no span"] = function()
  session.last_time_pos = 3
  pos(3.5)
  pos(4)
  set_paused(false)
  set_paused(true)
  eq(written(), {})
end

T["seek forward and back close the span"] = function()
  play(10, 12)
  seek_event()
  pos(20)
  restart_event()
  pos(20.5)
  pos(21)
  seek_event()
  pos(2)
  restart_event()
  pos(2.5)
  pos(3)
  set_paused(true)
  eq(brief(written()), { "10-12@1/play", "20-21@1/play", "2-3@1/play" })
end

T["a seek while paused does not bridge the pause"] = function()
  play(10, 11)
  set_paused(true)
  seek_event()
  pos(11.4)
  restart_event()
  set_paused(false)
  pos(11.9)
  set_paused(true)
  eq(brief(written()), { "10-11@1/play", "11.4-11.9@1/play" })
end

T["loop mode and a loop wrap are written as loop spans"] = function()
  play(10, 11)
  session.loop_on = true
  session.loop_a, session.loop_b = 30, 33
  pos(30)
  pos(30.5)
  pos(31)
  pos(31.5)
  pos(32)
  pos(32.5)
  pos(33)
  pos(30)
  pos(30.5)
  pos(31)
  session.loop_on = false
  pos(31.5)
  pos(32)
  set_paused(true)
  -- Loop off without a seek: the 31-31.5 interval stays in the loop span
  -- and the play span starts at the same boundary.
  eq(brief(written()), {
    "10-11@1/play",
    "30-33@1/loop",
    "30-31.5@1/loop",
    "31.5-32@1/play",
  })
end

T["a speed change closes the span and the new speed is recorded"] = function()
  play(10, 11)
  speed_obs(2.0)
  pos(11.5)
  pos(12.5)
  pos(13.5)
  set_paused(true)
  -- The 11-11.5 interval is played audio and goes to the faster span.
  eq(brief(written()), { "10-11@1/play", "11-13.5@2/play" })
end

T["spans above coverage_max_speed are written but do not count"] = function()
  speed_obs(2.0)
  play(0, 30)
  set_paused(true)
  local spans = written()
  eq(#spans > 0, true)
  eq(spans[1].speed, 2)
  eq(session.coverage_percent, 0)
end

T["counting spans give the listened share and the status line shows it"] = function()
  play(0, 15)
  set_paused(true)
  -- Three of six five-second segments are covered.
  eq(math.floor(session.coverage_percent + 0.5), 50)
  local win = vim.api.nvim_get_current_win()
  local bar = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  eq(bar:find("listened 50 %%", 1, true) ~= nil, true)
end

T["rebuild_table recomputes the share from the segments"] = function()
  play(0, 5)
  set_paused(true)
  eq(math.floor(session.coverage_percent + 0.5), 17)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "[00:00.00] SPEAKER_00: segment 1",
    "[00:02.00] SPEAKER_00: segment 2",
  })
  player.rebuild_table(session, bufnr)
  -- Segments [0, 2) and [2, 30): only the first is covered, 2 of 30 s.
  eq(math.floor(session.coverage_percent + 0.5), 7)
end

T["the file is only appended to and survives a restart of the session"] = function()
  play(10, 12)
  set_paused(true)
  local first = vim.fn.readfile(coverage_file)
  eq(#first, 1)
  play(20, 22)
  set_paused(true)
  local second = vim.fn.readfile(coverage_file)
  eq(#second, 2)
  eq(second[1], first[1])
end

T["stop closes the open span"] = function()
  play(10, 12)
  eq(written(), {})
  player.stop(session)
  wait_until(function()
    return session.proc_dead
  end, 5000)
  eq(brief(written()), { "10-12@1/play" })
end

T["detach closes the open span"] = function()
  play(10, 12)
  player.detach_buffer(bufnr)
  eq(brief(written()), { "10-12@1/play" })
end

T["VimLeavePre closes the open span"] = function()
  play(10, 12)
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "HljodCoverage" })
  eq(brief(written()), { "10-12@1/play" })
end

T["a process exit closes the open span"] = function()
  play(10, 12)
  vim.fn.jobstop(session.job)
  wait_until(function()
    return session.proc_dead
  end, 5000)
  eq(brief(written()), { "10-12@1/play" })
end

T["coverage loaded from the file at attach feeds the share"] = function()
  play(0, 15)
  set_paused(true)
  player.detach_buffer(bufnr)
  vim.cmd("silent! %bwipeout!")
  vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
  bufnr = vim.api.nvim_get_current_buf()
  local reattached = player.attach_buffer(bufnr)
  -- The duration is unknown after the detach, so the last segment ends at
  -- its start + srt_last_seconds: 15 of 35 s.
  eq(math.floor(reattached.coverage_percent + 0.5), 43)
  session = reattached
end

T["malformed lines warn once per load and are not fatal"] = function()
  player.detach_buffer(bufnr)
  vim.cmd("silent! %bwipeout!")
  vim.fn.writefile({
    '{"start":0,"end":5,"speed":1,"mode":"play","created":"x"}',
    "garbage",
    '{"broken":',
  }, coverage_file)
  local warnings = {}
  local original = vim.notify
  vim.notify = function(message, level)
    if level == vim.log.levels.WARN and message:find("unreadable", 1, true) then
      warnings[#warnings + 1] = message
    end
  end
  vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
  bufnr = vim.api.nvim_get_current_buf()
  local reattached = player.attach_buffer(bufnr)
  player.rebuild_table(reattached, bufnr)
  vim.notify = original
  session = reattached
  eq(#warnings, 1)
  eq(warnings[1]:find("2 unreadable", 1, true) ~= nil, true)
  eq(#reattached.coverage_spans, 1)
end

--- Pretend mpv accepted every command, so the real actions run without a
--- real seek producing events: the test delivers mpv's events itself.
local function stub_ipc(err)
  session.ipc.send = function(_, _, cb)
    if cb then
      vim.schedule(function()
        cb(err)
      end)
    end
  end
end

local function place_cursor_on_segment(index)
  vim.api.nvim_win_set_cursor(0, { index, 0 })
end

T["matrix"] = MiniTest.new_set()

--- A user seek as mpv reports it while playing: one more position from
--- before the seek is still in flight, then the seek event, the landing
--- position and the restart.
local function seek_while_playing(in_flight, landing)
  pos(in_flight)
  seek_event()
  pos(landing)
  restart_event()
end

T["matrix"]["small forward seek via seek_absolute splits, with an event in flight"] = function()
  stub_ipc()
  play(10, 11)
  player.seek_absolute(session, 11.8)
  seek_while_playing(11.05, 11.8)
  pos(12.3)
  set_paused(true)
  eq(brief(written()), { "10-11.05@1/play", "11.8-12.3@1/play" })
end

T["matrix"]["small forward seek via seek_relative splits, with an event in flight"] = function()
  stub_ipc()
  play(10, 11)
  player.seek_relative(session, 0.8)
  seek_while_playing(11.12, 11.8)
  pos(12.3)
  set_paused(true)
  eq(brief(written()), { "10-11.12@1/play", "11.8-12.3@1/play" })
end

T["matrix"]["small forward seek via play_from_line splits (playing)"] = function()
  stub_ipc()
  play(3.5, 4.2)
  place_cursor_on_segment(2)
  player.play_from_line(bufnr)
  seek_while_playing(4.25, 5)
  pos(5.5)
  set_paused(true)
  eq(brief(written()), { "3.5-4.25@1/play", "5-5.5@1/play" })
end

T["matrix"]["play_from_line from paused: resume before the post-seek position"] = function()
  stub_ipc()
  pos(4.2)
  place_cursor_on_segment(2)
  player.play_from_line(bufnr)
  -- mpv: the seek event, then pause=false arrives before the landing
  -- position, then the position and the restart.
  seek_event()
  set_paused(false)
  pos(5)
  restart_event()
  pos(5.5)
  set_paused(true)
  eq(brief(written()), { "5-5.5@1/play" })
end

T["matrix"]["play_from_line from paused: the landing position before resume"] = function()
  stub_ipc()
  pos(4.2)
  place_cursor_on_segment(2)
  player.play_from_line(bufnr)
  seek_event()
  pos(5)
  restart_event()
  set_paused(false)
  pos(5.5)
  set_paused(true)
  eq(brief(written()), { "5-5.5@1/play" })
end

T["matrix"]["a backward seek of 0.2 s splits"] = function()
  stub_ipc()
  play(10, 11)
  player.seek_relative(session, -0.2)
  seek_while_playing(11.05, 10.8)
  pos(11.3)
  set_paused(true)
  eq(brief(written()), { "10-11.05@1/play", "10.8-11.3@1/play" })
end

T["matrix"]["a backward step with no seek event still splits"] = function()
  play(10, 11)
  pos(10.8)
  pos(11.3)
  set_paused(true)
  eq(brief(written()), { "10-11@1/play", "10.8-11.3@1/play" })
end

T["matrix"]["loop wrap (mpv seek events) splits"] = function()
  session.loop_on = true
  play(30, 33)
  seek_event()
  pos(30)
  restart_event()
  pos(30.5)
  set_paused(true)
  eq(brief(written()), { "30-33@1/loop", "30-30.5@1/loop" })
end

T["matrix"]["loop off without a seek has no gap"] = function()
  session.loop_on = true
  play(30, 31)
  session.loop_on = false
  pos(31.5)
  pos(32)
  set_paused(true)
  eq(brief(written()), { "30-31.5@1/loop", "31.5-32@1/play" })
end

T["matrix"]["loop on without a seek has no gap"] = function()
  play(10, 11)
  session.loop_on = true
  pos(11.5)
  pos(12)
  set_paused(true)
  eq(brief(written()), { "10-11.5@1/play", "11.5-12@1/loop" })
end

T["matrix"]["speed up without a seek gives the interval to the faster span"] = function()
  play(10, 11)
  speed_obs(1.5)
  pos(11.5)
  pos(12.5)
  set_paused(true)
  eq(brief(written()), { "10-11@1/play", "11-12.5@1.5/play" })
end

T["matrix"]["speed down without a seek gives the interval to the faster span"] = function()
  speed_obs(1.5)
  play(10, 11)
  speed_obs(1.0)
  pos(11.5)
  pos(12.5)
  set_paused(true)
  eq(brief(written()), { "10-11.5@1.5/play", "11.5-12.5@1/play" })
end

T["matrix"]["a refused speed change does not change the span's speed"] = function()
  stub_ipc("property unavailable")
  play(10, 11)
  player.set_speed(session, 2.0)
  pos(11.5)
  pos(12)
  set_paused(true)
  eq(brief(written()), { "10-12@1/play" })
end

T["matrix"]["pause and resume are unchanged"] = function()
  play(10, 11)
  set_paused(true)
  pos(11.4)
  set_paused(false)
  pos(11.9)
  set_paused(true)
  eq(brief(written()), { "10-11@1/play", "11.4-11.9@1/play" })
end

return T

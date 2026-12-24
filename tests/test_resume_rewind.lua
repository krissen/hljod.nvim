-- Resume rewind (resume_rewind_seconds) against a real mpv (headless: --ao=null --vo=null).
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
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH (integration tests require mpv)")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH (integration tests require ffmpeg)")
      end
      fixture_dir = helpers.fixture_dir("resume_rewind")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local ffmpeg_cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=150' -c:a libmp3lame -b:a 128k "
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

local config = require("hljod.config")

local function paused_with_note()
  return session.paused == true and session.pause_note ~= nil
end

--- Seek (paused), play until `seconds` have passed in the recording, pause
--- and wait until the pause has been seen. Returns the position noted.
local function play_and_pause(from, seconds)
  helpers.seek_confirmed(player, session, from, "seek to " .. from)
  player.set_pause(session, false)
  helpers.wait_until(function()
    return session.paused == false
      and type(session.last_time_pos) == "number"
      and session.last_time_pos >= from + seconds
  end, "played " .. seconds .. " s from " .. from, 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "pause seen and noted")
  -- Let the last position event land.
  vim.wait(150)
  return session.pause_note.pos
end

local function current_pos()
  local _, _, data = wait_property(session, "time-pos", function(value)
    return type(value) == "number"
  end)
  return data
end

local function resume_and_read(toggle)
  toggle()
  helpers.wait_until(function()
    return session.paused == false
  end, "resumed")
  return current_pos()
end

local function toggle()
  player.toggle_pause(session)
end

T["a resume starts 5 s before the place of the pause, by default"] = function()
  MiniTest.expect.equality(config.current.resume_rewind_seconds, 5)
  local noted = play_and_pause(12, 1.5)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= noted - 5.3 and pos <= noted - 5 + 2.5, true)
end

T["the rewind length is the setting, a fraction included"] = function()
  config.current.resume_rewind_seconds = 1.5
  local noted = play_and_pause(12, 2.5)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= noted - 1.8 and pos <= noted - 1.5 + 2.5, true)
end

T["0 turns the rewind off"] = function()
  config.current.resume_rewind_seconds = 0
  local noted = play_and_pause(12, 1.5)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= noted - 0.1, true)
end

T["the pause itself does not move the position"] = function()
  local noted = play_and_pause(12, 1.5)
  MiniTest.expect.equality(near(current_pos(), noted, 0.3), true)
end

T["no rewind after a seek key while paused"] = function()
  play_and_pause(12, 1.5)
  player.seek_absolute(session, 20)
  helpers.wait_until(function()
    return near(session.last_time_pos, 20, 0.1)
  end, "seek landed")
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= 19.9, true)
end

T["no rewind after a relative seek while paused"] = function()
  play_and_pause(12, 1.5)
  player.seek_relative(session, 3)
  local target = session.pause_note.pos + 3
  helpers.wait_until(function()
    return near(session.last_time_pos, target, 0.2)
  end, "seek landed")
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= target - 0.2, true)
end

T["no rewind after a seek made in mpv's own window"] = function()
  play_and_pause(12, 1.5)
  -- Not through the player's actions: no position writer is recorded.
  player.dispatch(session, { "seek", 22, "absolute+exact" })
  helpers.wait_until(function()
    return near(session.last_time_pos, 22, 0.1)
  end, "seek landed")
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= 21.9, true)
end

T["no rewind after play from start paused again at once"] = function()
  play_and_pause(12, 1.5)
  player.play_from_start(session)
  helpers.wait_until(function()
    return session.paused == false
  end, "playing from start")
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused again")
  vim.wait(150)
  local noted = session.pause_note.pos
  local pos = resume_and_read(toggle)
  -- Rewinds from the new pause, which is near the start: stops at 0.
  MiniTest.expect.equality(pos >= 0 and pos <= noted + 2.5, true)
end

T["a plain unpause with set_pause does not rewind"] = function()
  local noted = play_and_pause(12, 1.5)
  player.set_pause(session, false)
  helpers.wait_until(function()
    return session.paused == false
  end, "resumed")
  MiniTest.expect.equality(current_pos() >= noted - 0.1, true)
end

T["the first start and an unknown pause state resume in place"] = function()
  -- Opened paused and never played: nothing was paused by the listener.
  MiniTest.expect.equality(session.pause_note, nil)
  helpers.seek_confirmed(player, session, 12, "seek to 12")
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= 11.9, true)
  -- The state unknown (not observed yet): the plain toggle.
  local noted = play_and_pause(12, 1.5)
  session.paused = nil
  toggle()
  helpers.wait_until(function()
    return session.paused == false
  end, "resumed")
  MiniTest.expect.equality(current_pos() >= noted - 0.1, true)
end

T["pausing again soon after a resume goes back the full length again"] = function()
  local noted = play_and_pause(14, 2)
  local first = resume_and_read(toggle)
  -- Pause again after about 1 s: less than the 5 s rewind was played.
  helpers.wait_until(function()
    return session.last_time_pos >= first + 1
  end, "played 1 s", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused again")
  vim.wait(150)
  local second_pause = session.pause_note.pos
  local pos = resume_and_read(toggle)
  local first_point = noted - 5
  MiniTest.expect.equality(second_pause - first_point < 5, true)
  MiniTest.expect.equality(
    pos >= second_pause - 5.3 and pos <= second_pause - 5 + 2.5,
    true,
    { fail_reason = "resumed at " .. pos .. " from " .. second_pause }
  )
  MiniTest.expect.equality(pos < first_point - 2, true, { fail_reason = "did not go back again: " .. pos })
end

T["after more than the rewind length the next resume goes back from the new pause"] = function()
  config.current.resume_rewind_seconds = 1
  play_and_pause(10, 1.5)
  local first = resume_and_read(toggle)
  helpers.wait_until(function()
    return session.last_time_pos >= first + 3
  end, "played 3 s", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused again")
  vim.wait(150)
  local second_pause = session.pause_note.pos
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= second_pause - 1.3 and pos <= second_pause - 1 + 2.5, true)
end

T["the rewind stops at the start of the file"] = function()
  local noted = play_and_pause(0, 1)
  MiniTest.expect.equality(noted < 5, true)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= 0 and pos <= 2.5, true)
end

T["the rewind stops at the start of the loop span"] = function()
  local noted = play_and_pause(12, 1.5)
  -- A loop on from the start of the span, set without mpv's own bounds.
  session.loop_on = true
  session.loop_a = noted - 1
  session.loop_b = noted + 10
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= noted - 1.1 and pos <= noted - 1 + 2.5, true)
end

T["paused at the end of the file resumes there"] = function()
  helpers.seek_confirmed(player, session, 149, "seek near the end")
  player.set_pause(session, false)
  helpers.wait_until(function()
    return session.paused == true and session.pause_note ~= nil
  end, "mpv paused at the end (keep-open)", 15000)
  MiniTest.expect.equality(session.pause_note.pos >= 149.5, true)
  toggle()
  -- mpv may stay paused at the end or start over; either way no rewind.
  vim.wait(800)
  local pos = current_pos()
  -- Not rewound by 5 s from the end (145).
  MiniTest.expect.equality(near(pos, 145, 1.5), false)
end

T["two quick presses end paused, as the cycle did"] = function()
  play_and_pause(12, 1.5)
  toggle()
  toggle()
  helpers.wait_until(function()
    return session.paused == true
  end, "paused after two presses")
  vim.wait(400)
  MiniTest.expect.equality(session.paused, true)
  local _, _, paused = wait_property(session, "pause", function(value)
    return type(value) == "boolean"
  end)
  MiniTest.expect.equality(paused, true)
end

T["the second listening is logged as listened time, without a joined or negative span"] = function()
  local noted = play_and_pause(12, 1.5)
  local before = #(session.coverage_spans or {})
  local first_point = noted - 5
  resume_and_read(toggle)
  helpers.wait_until(function()
    return session.last_time_pos >= first_point + 1.2
  end, "played again", 40000)
  player.set_pause(session, true)
  helpers.wait_until(function()
    return #(session.coverage_spans or {}) >= before + 1
  end, "second span logged")
  local spans = session.coverage_spans
  local joined, second = false, false
  for index = before + 1, #spans do
    local span = spans[index]
    MiniTest.expect.equality(span["end"] > span.start, true)
    if span.start < first_point + 0.5 and span["end"] > noted - 0.5 then
      joined = true
    end
    if near(span.start, first_point, 0.5) then
      second = true
    end
  end
  MiniTest.expect.equality(joined, false)
  MiniTest.expect.equality(second, true)
end

--- Three presses (resume, pause, resume) with the first chain at some
--- stage: the result is playing and rewound, by one rewind from the first
--- pause or by two when the pause the second press made was seen first.
local function three_presses(wait_between)
  local noted = play_and_pause(14, 1.5)
  local point = noted - 5
  toggle()
  wait_between(1)
  toggle()
  wait_between(2)
  toggle()
  helpers.wait_until(function()
    return session.paused == false
  end, "playing after three presses")
  vim.wait(400)
  helpers.wait_until(function()
    return session.paused == false
  end, "still playing")
  local pos = current_pos()
  MiniTest.expect.equality(
    pos >= point - 5.5,
    true,
    { fail_reason = "went back too far: " .. pos .. " < " .. point - 5 }
  )
  MiniTest.expect.equality(pos <= point + 4, true, { fail_reason = "not rewound: " .. pos .. " > " .. point })
end

T["three quick presses, nothing waited for: playing, rewound"] = function()
  three_presses(function() end)
end

T["three presses, the first chain has written its seek and unpause"] = function()
  three_presses(function(n)
    if n == 1 then
      -- The first chain has sent its seek (and may have seen its event).
      local before = session.own_seeks or 0
      vim.wait(2000, function()
        return (session.own_seeks or 0) > before
      end, 1)
    end
  end)
end

T["three presses, each landing in the pause property before the next"] = function()
  three_presses(function(n)
    helpers.wait_until(function()
      return session.paused == (n == 2)
    end, "pause property after press " .. (n == 1 and "1" or "2"))
    -- The pause noted after press 2 sits at the rewound position.
    vim.wait(150)
  end)
end

T["a rewound resume stays inside a range played once"] = function()
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  local err = "__pending__"
  -- Line 3 is the segment from 10 s to 15 s.
  player.play_range(bufnr, 3, 3, function(e)
    err = e
  end)
  helpers.wait_until(function()
    return err ~= "__pending__"
  end, "range play started")
  MiniTest.expect.equality(err, nil)
  helpers.wait_until(function()
    return session.paused == false and session.last_time_pos >= 11
  end, "playing in the range", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused in the range")
  vim.wait(150)
  local noted = session.pause_note.pos
  MiniTest.expect.equality(noted < 15, true)
  -- 5 s back from about 11 s would be before the range.
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= 9.9, true, { fail_reason = "before the range: " .. pos })
  MiniTest.expect.equality(pos <= noted + 1, true)
end

T["a rewound resume from the end of a range played once stays inside it"] = function()
  config.current.resume_rewind_seconds = 8
  local err = "__pending__"
  player.play_range(bufnr, 3, 3, function(e)
    err = e
  end)
  helpers.wait_until(function()
    return err ~= "__pending__"
  end, "range play started")
  -- The boundary pauses at the end of the span (15 s).
  helpers.wait_until(function()
    return session.paused == true and session.pause_note ~= nil and session.pause_note.pos >= 14.9
  end, "paused at the end of the range", 30000)
  local pos = resume_and_read(toggle)
  -- 15 - 8 = 7 would be before the range (10 s).
  MiniTest.expect.equality(pos >= 9.9 and pos <= 13, true, { fail_reason = "position " .. pos })
end

--- Wait until the position has landed near `time`, then until mpv has
--- reported it (the observer, not only the property).
local function seek_landed(time)
  helpers.wait_until(function()
    return near(session.last_time_pos, time, 0.2)
  end, "seek landed at " .. time)
end

T["a resume in place is not special: pausing soon after goes back the full length"] = function()
  play_and_pause(40, 1.5)
  player.seek_absolute(session, 60)
  seek_landed(60)
  local first = resume_and_read(toggle)
  MiniTest.expect.equality(first >= 59.9, true)
  helpers.wait_until(function()
    return session.last_time_pos >= 61
  end, "played 1 s", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused again")
  vim.wait(150)
  local second_pause = session.pause_note.pos
  local pos = resume_and_read(toggle)
  -- 5 s back from about 61 s, past the place the listening began (60).
  MiniTest.expect.equality(
    pos >= second_pause - 5.3 and pos <= second_pause - 5 + 2.5,
    true,
    { fail_reason = "resumed at " .. pos .. " from " .. second_pause }
  )
end

T["the first start is resumed in place, and the next resume goes back the full length"] = function()
  helpers.seek_confirmed(player, session, 60, "seek to 60")
  local first = resume_and_read(toggle)
  MiniTest.expect.equality(first >= 59.9, true)
  helpers.wait_until(function()
    return session.last_time_pos >= 61
  end, "played 1 s", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused")
  vim.wait(150)
  local second_pause = session.pause_note.pos
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(
    pos >= second_pause - 5.3 and pos <= second_pause - 5 + 2.5,
    true,
    { fail_reason = "resumed at " .. pos .. " from " .. second_pause }
  )
end

for _, rewind in ipairs({ 5, 0 }) do
  T["the play key and a seek key in one tick: playing, with rewind " .. rewind] = function()
    config.current.resume_rewind_seconds = rewind
    play_and_pause(40, 1.5)
    toggle()
    player.seek_relative(session, 3)
    vim.wait(1200)
    MiniTest.expect.equality(session.paused, false)
    local _, _, paused = wait_property(session, "pause", function(value)
      return type(value) == "boolean"
    end)
    MiniTest.expect.equality(paused, false)
  end
end

T["turning the loop off while paused moves nothing: the resume still rewinds"] = function()
  config.current.loop_back_seconds = 0
  helpers.seek_confirmed(player, session, 40, "seek to 40")
  player.toggle_loop(bufnr)
  helpers.wait_until(function()
    return session.loop_on and session.paused == false and session.last_time_pos >= 45.5
  end, "looping", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused")
  vim.wait(150)
  local noted = session.pause_note.pos
  player.toggle_loop(bufnr)
  helpers.wait_until(function()
    return not session.loop_on
  end, "loop off")
  vim.wait(300)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos <= noted - 4, true, { fail_reason = "resumed in place: " .. pos })
end

T["a loop wrap does not matter: the next resume goes back to the loop start at most"] = function()
  config.current.loop_back_seconds = 0
  config.current.loop_seconds = 3
  helpers.seek_confirmed(player, session, 60, "seek to 60")
  player.toggle_loop(bufnr)
  helpers.wait_until(function()
    return session.loop_on and session.paused == false and session.last_time_pos >= 62.5
  end, "near the end of the loop", 40000)
  helpers.wait_until(function()
    return session.last_time_pos <= 61.5
  end, "wrapped", 40000)
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused")
  vim.wait(150)
  local pos = resume_and_read(toggle)
  -- 5 s back is before the loop start (60): it stops there.
  MiniTest.expect.equality(pos >= 59.5 and pos <= 62.9, true, { fail_reason = "position " .. pos })
end

T["a seek key that lands where it started still counts as a move"] = function()
  local noted = play_and_pause(40, 1.5)
  player.seek_absolute(session, noted)
  seek_landed(noted)
  local pos = resume_and_read(toggle)
  MiniTest.expect.equality(pos >= noted - 0.3, true, { fail_reason = "rewound: " .. pos })
end

local PAIR_ACTIONS = {
  toggle = function()
    player.toggle_pause(session)
  end,
  seek = function()
    player.seek_relative(session, 3)
  end,
  line = function()
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    player.play_from_line(bufnr)
  end,
  loop = function()
    player.toggle_loop(bufnr)
  end,
  speed = function()
    player.set_speed_percent(session, 120)
  end,
}

--- Two presses in one tick from a pause: playing or paused afterwards must
--- be what it is with rewind 0.
local function pair_end_state(first, second, rewind)
  config.current.resume_rewind_seconds = rewind
  config.current.loop_back_seconds = 0
  -- The same start every time: no loop, normal speed.
  if session.loop_on then
    player.toggle_loop(bufnr)
    helpers.wait_until(function()
      return not session.loop_on
    end, "loop off before the pair")
  end
  player.set_speed_percent(session, 100)
  vim.wait(200)
  play_and_pause(40, 1.5)
  PAIR_ACTIONS[first]()
  PAIR_ACTIONS[second]()
  vim.wait(900)
  local _, _, paused = wait_property(session, "pause", function(value)
    return type(value) == "boolean"
  end)
  return paused
end

local pair_names = { "toggle", "seek", "line", "loop", "speed" }
local full_matrix = vim.env.HLJOD_RESUME_MATRIX == "full"
for _, first in ipairs(pair_names) do
  for _, second in ipairs(pair_names) do
    if full_matrix or first == "toggle" or second == "toggle" then
      T["two presses in one tick: " .. first .. " then " .. second .. ", paused as with rewind 0"] = function()
        local with = pair_end_state(first, second, 5)
        -- A fresh start for the comparison.
        player.set_pause(session, true)
        helpers.wait_until(function()
          return session.paused == true
        end, "paused between")
        local without = pair_end_state(first, second, 0)
        MiniTest.expect.equality(with, without)
      end
    end
  end
end

--- Stop with the play key in one tick, both orders: what comes out is what
--- comes out with rewind 0 (compared in the third case).
local stop_results = {}
for _, order in ipairs({ "toggle_stop", "stop_toggle" }) do
  for _, rewind in ipairs({ 5, 0 }) do
    T["the play key and stop in one tick (" .. order .. "), rewind " .. rewind] = function()
      config.current.resume_rewind_seconds = rewind
      play_and_pause(40, 1.5)
      if order == "toggle_stop" then
        toggle()
        player.stop(session)
      else
        player.stop(session)
        toggle()
      end
      -- Stopped and left stopped, or stopped and started again (playing).
      local settled = vim.wait(25000, function()
        if order == "toggle_stop" then
          return session.state == "stopped" and session.proc_dead == true
        end
        return session.state == "connected" and session.paused ~= nil
      end, 50)
      MiniTest.expect.equality(settled, true, { fail_reason = "not settled: " .. tostring(session.state) })
      vim.wait(600)
      stop_results[order .. rewind] = tostring(session.state) .. "/" .. tostring(session.paused)
    end
  end
end

T["the play key and stop in one tick end as they do with rewind 0"] = function()
  for _, order in ipairs({ "toggle_stop", "stop_toggle" }) do
    MiniTest.expect.equality(stop_results[order .. 5], stop_results[order .. 0])
  end
end

-- The floor of a range played once holds only while playback is still that of the played lines:
-- a seek that the plugin did not send (mpv's own window, sent straight over its IPC) ends it,
-- while playing and while paused. The range is lines 4 and 5 (15 s to 25 s).

local function play_the_range_until(pos)
  local err = "__pending__"
  player.play_range(bufnr, 4, 5, function(e)
    err = e
  end)
  helpers.wait_until(function()
    return err ~= "__pending__"
  end, "range play started")
  MiniTest.expect.equality(err, nil)
  helpers.wait_until(function()
    return session.paused == false and session.last_time_pos >= pos
  end, "playing in the range", 40000)
  MiniTest.expect.equality(session.play_span ~= nil, true)
end

local function pause_and_wait()
  player.set_pause(session, true)
  helpers.wait_until(paused_with_note, "paused")
  vim.wait(150)
end

local function listen_to(pos)
  helpers.wait_until(function()
    return session.paused == false and session.last_time_pos >= pos
  end, "listened to " .. pos, 40000)
end

local FOREIGN_SEEKS = { { "before the range", 4 }, { "past the range", 40 }, { "inside the range", 16 } }

for _, where in ipairs(FOREIGN_SEEKS) do
  T["a seek in mpv's own window " .. where[1] .. " ends the floor, while playing"] = function()
    play_the_range_until(16)
    player.dispatch(session, { "seek", where[2], "absolute+exact" })
    helpers.wait_until(function()
      return near(session.last_time_pos, where[2], 0.5) and session.play_span == nil
    end, "seek landed and the floor ended")
    if where[2] > 25 then
      -- Past the end of the range the boundary pauses by itself.
      helpers.wait_until(paused_with_note, "paused by the end of the range")
      vim.wait(150)
    else
      listen_to(where[2] + 1.2)
      pause_and_wait()
    end
    local noted = session.pause_note.pos
    local pos = resume_and_read(toggle)
    -- The full rewind, stopped only by the start of the file.
    MiniTest.expect.equality(near(pos, math.max(noted - 5, 0), 0.5), true, { fail_reason = noted .. " -> " .. pos })
  end

  T["a seek in mpv's own window " .. where[1] .. " ends the floor, while paused"] = function()
    play_the_range_until(16)
    pause_and_wait()
    player.dispatch(session, { "seek", where[2], "absolute+exact" })
    helpers.wait_until(function()
      return near(session.last_time_pos, where[2], 0.5) and session.play_span == nil
    end, "seek landed and the floor ended")
    -- The resume in the window's place is in place, and the next one rewinds.
    local first = resume_and_read(toggle)
    MiniTest.expect.equality(near(first, where[2], 0.6), true, { fail_reason = "first resume at " .. first })
    listen_to(where[2] + 1.2)
    pause_and_wait()
    local noted = session.pause_note.pos
    local pos = resume_and_read(toggle)
    MiniTest.expect.equality(near(pos, math.max(noted - 5, 0), 0.5), true, { fail_reason = noted .. " -> " .. pos })
  end
end

T["the floor of a range played once is not lost by what happens by itself"] = function()
  play_the_range_until(16)
  pause_and_wait()
  local noted = session.pause_note.pos
  MiniTest.expect.equality(session.play_span ~= nil, true)
  local pos = resume_and_read(toggle)
  -- 5 s back from about 16 s is before the range (15 s).
  MiniTest.expect.equality(pos >= 14.9 and pos <= noted + 1, true, { fail_reason = noted .. " -> " .. pos })
end

-- The count of seeks sent here (own_seeks) is of events to expect: mpv runs seeks that reach it
-- together as one and gives one event, and a seek that fails gives none. Left above 0 it would
-- take the next seek of mpv's own window for one of ours.

T["seeks sent together leave no count behind, and the next seek in mpv's own window is told"] = function()
  for round = 1, 3 do
    for i = 1, 4 do
      player.seek_absolute(session, 5 + round * 10 + i)
    end
    helpers.wait_until(function()
      return near(session.last_time_pos, 5 + round * 10 + 4, 0.2)
    end, "the last seek landed")
    vim.wait(300)
    MiniTest.expect.equality(session.own_seeks, 0, { fail_reason = "round " .. round })
    MiniTest.expect.equality(session.seeks_unanswered, 0)
  end
  play_and_pause(12, 1.5)
  player.dispatch(session, { "seek", 22, "absolute+exact" })
  helpers.wait_until(function()
    return session.pause_note.moved == true
  end, "the seek of the window is seen as one nobody here sent")
end

T["a seek that fails leaves no count behind"] = function()
  local err
  player.seek_absolute(session, "abc", function(e)
    err = e or "none"
  end)
  helpers.wait_until(function()
    return err ~= nil
  end, "the failed seek answered")
  MiniTest.expect.equality(err ~= "none", true)
  MiniTest.expect.equality({ session.own_seeks, session.seeks_unanswered }, { 0, 0 })
  play_and_pause(12, 1.5)
  player.dispatch(session, { "seek", 22, "absolute+exact" })
  helpers.wait_until(function()
    return session.pause_note.moved == true
  end, "the seek of the window is seen as one nobody here sent")
end

T["the setting is validated like its neighbours"] = function()
  for _, bad in ipairs({ -1, "5", true, {} }) do
    local ok, err = pcall(config.setup, { resume_rewind_seconds = bad })
    MiniTest.expect.equality(ok, false)
    MiniTest.expect.equality(
      tostring(err):find("resume_rewind_seconds must be a non-negative number", 1, true) ~= nil,
      true
    )
  end
  for _, good in ipairs({ 0, 2.5, 5, 30 }) do
    MiniTest.expect.equality(pcall(config.setup, { resume_rewind_seconds = good }), true)
  end
  hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
end

return T

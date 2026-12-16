-- Model test of the resume rewind against a real mpv (headless).
-- Random sequences of presses and waits are run, and after every resume the
-- position and the playing state are checked against a small reference
-- model of the rules (design.md, "Resume rewind"): a move while paused (a
-- seek, a play action, a loop on) gives a resume in place; otherwise the
-- resume goes to max(pause - rewind, start of the listening, loop start, 0).
-- A fixed seed and a bounded number of sequences run in the suite; more with
--   HLJOD_MODEL_SEQUENCES=300 HLJOD_MODEL_SEED=<n> make test
-- (a sequence takes about 6 s). A failure names the seed of its sequence and
-- prints the steps, so it can be run again with HLJOD_MODEL_SEQUENCES=1 and
-- HLJOD_MODEL_SEED=<that seed>.
-- Fixtures are generated with ffmpeg inside ./.tmp/tests/ and every
-- case stops its mpv; post_once asserts nothing is left behind.

local hljod = require("hljod")
local player = require("hljod.player")

local fixture_dir = nil
local session = nil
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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH (integration tests require mpv)")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH (integration tests require ffmpeg)")
      end
      fixture_dir = helpers.fixture_dir("resume_model")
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
      session = nil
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
        pcall(vim.cmd, "bwipeout! " .. bufnr)
      end
      session = nil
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

local SEED = tonumber(vim.env.HLJOD_MODEL_SEED) or 20261216
local COUNT = tonumber(vim.env.HLJOD_MODEL_SEQUENCES) or 8
local STEPS = 9
local checked = 0
local SETTLE_MS = 350

local function fresh_pos()
  local _, _, data = wait_property(session, "time-pos", function(value)
    return type(value) == "number"
  end)
  return data
end

local function settle(want_paused, what)
  helpers.wait_until(function()
    return session.paused == want_paused
  end, what .. ": paused=" .. tostring(want_paused), 15000)
  vim.wait(SETTLE_MS)
end

local function run_sequence(seed)
  math.randomseed(seed)
  local rewind = ({ 0, 1.5, 5 })[math.random(1, 3)]
  config.current.resume_rewind_seconds = rewind
  config.current.loop_back_seconds = 0
  config.current.loop_seconds = 60
  local log = { string.format("seed %d, rewind %g", seed, rewind) }
  local function check(ok, message)
    if not ok then
      error(message .. "\n  " .. table.concat(log, "\n  "), 0)
    end
  end
  -- The model. start is the start of the listening now going on: a number,
  -- nil (none) or "unknown" (after a pair of presses too quick to tell).
  local m = { paused = true, note = false, moved = false, start = nil, loop_a = nil }
  helpers.seek_confirmed(player, session, math.random(20, 90), "start position")
  local function toggle_key()
    player.toggle_pause(session)
  end

  local function resume()
    local p = fresh_pos()
    local target
    if not m.note or m.moved then
      target = p
    else
      target = math.min(p - rewind, p)
      if m.loop_a then
        target = math.max(target, m.loop_a)
        target = math.min(target, p)
      end
      if type(m.start) == "number" and p >= m.start - 0.5 then
        target = math.max(target, m.start)
      end
      target = math.max(target, 0)
    end
    log[#log + 1] = string.format(
      "resume from %.2f (note %s, moved %s, start %s): model target %.2f",
      p,
      tostring(m.note),
      tostring(m.moved),
      tostring(m.start),
      target
    )
    toggle_key()
    settle(false, "resume")
    local r = fresh_pos()
    check(session.paused == false, "not playing after the resume")
    if m.start == "unknown" then
      check(r >= p - rewind - 0.35 and r <= p + 1.8, string.format("resume at %.2f outside the bounds from %.2f", r, p))
    else
      check(
        r >= target - 0.35 and r <= target + 1.8,
        string.format("resumed at %.2f, model says %.2f (from %.2f)", r, target, p)
      )
    end
    checked = checked + 1
    -- After a pair of presses too quick to tell, where the listening began
    -- stays unknown until something sets it.
    m.paused, m.note, m.moved, m.start = false, false, false, m.start == "unknown" and "unknown" or target
  end

  local function pause()
    toggle_key()
    settle(true, "pause")
    m.paused, m.note, m.moved = true, true, false
    log[#log + 1] = string.format("pause at %.2f", fresh_pos())
  end

  local ops = {
    function() -- listen
      if m.paused then
        resume()
      else
        vim.wait(math.random(300, 1400))
      end
    end,
    function() -- pause
      if not m.paused then
        pause()
      end
    end,
    function() -- seek key
      if m.loop_a then
        return
      end
      local delta = math.random(0, 1) == 0 and -3 or 3
      log[#log + 1] = "seek key " .. delta .. (m.paused and " (paused)" or " (playing)")
      player.seek_relative(session, delta)
      if m.paused then
        m.moved = true
      else
        m.start = nil
      end
      vim.wait(SETTLE_MS)
    end,
    function() -- play from line
      if m.loop_a then
        return
      end
      local line = math.random(1, 6)
      log[#log + 1] = "play from line " .. line
      vim.api.nvim_win_set_cursor(0, { line, 0 })
      player.play_from_line(bufnr)
      settle(false, "play from line")
      m.paused, m.note, m.moved, m.start = false, false, false, (line - 1) * 5
    end,
    function() -- loop on or off
      if m.loop_a then
        log[#log + 1] = "loop off"
        player.toggle_loop(bufnr)
        helpers.wait_until(function()
          return not session.loop_on
        end, "loop off")
        m.loop_a = nil
        vim.wait(SETTLE_MS)
      else
        local p = fresh_pos()
        log[#log + 1] = string.format("loop on at %.2f", p)
        player.toggle_loop(bufnr)
        helpers.wait_until(function()
          return session.loop_on and session.paused == false
        end, "loop on", 15000)
        vim.wait(SETTLE_MS)
        m.loop_a, m.paused, m.note, m.moved, m.start = session.loop_a, false, false, false, session.loop_a
      end
    end,
    function() -- speed
      local percent = ({ 80, 100, 140 })[math.random(1, 3)]
      log[#log + 1] = "speed " .. percent
      player.set_speed_percent(session, percent)
      vim.wait(100)
    end,
    function() -- two quick presses from a pause: paused again, start unknown
      if not m.paused then
        return
      end
      log[#log + 1] = "two quick presses"
      toggle_key()
      if math.random(1, 2) == 1 then
        vim.wait(math.random(1, 25))
      end
      toggle_key()
      vim.wait(SETTLE_MS * 2)
      check(session.paused == true, "two quick presses did not end paused")
      m.start = "unknown"
      m.note = m.note or "unknown"
    end,
  }
  for step = 1, STEPS do
    local index = ({ 1, 1, 1, 2, 2, 3, 4, 5, 6, 7 })[math.random(1, 10)]
    log[#log + 1] = "step " .. step .. " op " .. index
    ops[index]()
    -- The model's idea of the state must match mpv's.
    check(
      session.paused == m.paused,
      "model paused=" .. tostring(m.paused) .. " but session " .. tostring(session.paused)
    )
  end
end

for index = 1, COUNT do
  local seed = SEED + index - 1
  T["sequence with seed " .. seed] = function()
    run_sequence(seed)
  end
end

T["the model checked resumes"] = function()
  io.stdout:write(
    string.format("\nresume model: %d resumes checked in %d sequences, first seed %d\n", checked, COUNT, SEED)
  )
  -- Some sequences hold few resumes (the ops are random and some are
  -- skipped in some states); half as many as there are sequences is the floor.
  MiniTest.expect.equality(
    checked >= math.ceil(COUNT / 2),
    true,
    { fail_reason = "only " .. checked .. " resumes were checked in " .. COUNT .. " sequences" }
  )
end

return T

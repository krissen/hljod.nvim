-- Refused operations must not mutate buffer/session state.
-- Snapshot vim.b.hljod_* and selected session fields before/after a refusal.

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
local wait_property = function(s, name, predicate, timeout_ms)
  return helpers.wait_property(player, s, name, predicate, timeout_ms)
end

local function snapshot_buf(b)
  return {
    audio_key = vim.b[b].hljod_audio_key,
    audio_override = vim.b[b].hljod_audio_override,
  }
end

local function snapshot_session(s)
  if not s then
    return nil
  end
  return {
    state = s.state,
    bufnr = s.bufnr,
    audio = s.audio,
    proof_path = s.proof_path,
    loop_on = s.loop_on,
    loop_a = s.loop_a,
    loop_b = s.loop_b,
    follow_cursor = s.follow_cursor,
    speed_cache = s.speed_cache,
    speed_target_touched = s.process and s.process.speed_target_touched,
    subs_ready = s.subs_ready,
    sub_ids = vim.deepcopy(s.sub_ids),
    restart_pending = s.restart_pending,
    stop_requested = s.stop_requested,
  }
end

local function assert_same_snapshot(label, before, after)
  MiniTest.expect.equality(vim.inspect(after), vim.inspect(before), label)
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH")
      end
      fixture_dir = helpers.fixture_dir("refusal")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      run_system(cmd)
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg failed")
      end
      local other = fixture_dir .. "/other.mp3"
      helpers.ensure_socket_free(other)
      local cmd2 = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=660:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(other)
      run_system(cmd2)
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
      local other_lines = {
        "[00:00.00] SPEAKER_00: other 1",
        "[00:05.00] SPEAKER_00: other 2",
      }
      vim.fn.writefile(other_lines, fixture_dir .. "/other_proof.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: other 1", "" }, fixture_dir .. "/other.srt")
    end,
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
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
      wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end, "connected", 10000)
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
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      session = nil --[[@as hljod.Session?]]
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

T["refused attach (audio owned by other buffer) does not mutate buffer or session"] = function()
  -- bufnr/session from pre_case owns tone.mp3.
  local s_tone = session
  local other_audio = fixture_dir .. "/other.mp3"

  -- second buffer attached to other.mp3
  vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/other_proof.txt"))
  local bufnr_other = vim.api.nvim_get_current_buf()
  local attached = hljod.attach(bufnr_other, other_audio)
  MiniTest.expect.equality(attached ~= nil, true)
  local started = hljod.start(bufnr_other)
  MiniTest.expect.equality(started, true)
  ---@type hljod.Session?
  local s_other = nil
  wait_until(function()
    s_other = hljod.get_session(bufnr_other)
    return s_other ~= nil and s_other.ipc ~= nil and s_other.ipc.connected
  end, "other connected", 10000)
  helpers.wait_ready(player, s_other, { pause = true })

  -- Refuse: try to attach tone.mp3 (owned by bufnr_tone) to bufnr_other.
  local b_before = snapshot_buf(bufnr_other)
  local s_before = snapshot_session(s_other)
  local tone_before = snapshot_session(s_tone)

  local refused = player.attach_buffer(bufnr_other, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(refused, nil)

  assert_same_snapshot("buffer vars changed on refused attach", b_before, snapshot_buf(bufnr_other))
  assert_same_snapshot("other session changed on refused attach", s_before, snapshot_session(s_other))
  assert_same_snapshot("tone session changed on refused attach", tone_before, snapshot_session(s_tone))

  local ok = wait_property(s_other, "path", function(v)
    return v == other_audio
  end, "other path unchanged")
  MiniTest.expect.equality(ok, true)
  local ok2 = wait_property(s_tone, "path", function(v)
    return v == fixture_dir .. "/tone.mp3"
  end, "tone path unchanged")
  MiniTest.expect.equality(ok2, true)

  -- cleanup other session (post_case cleans tone/session global)
  pcall(function()
    player.stop(s_other)
  end)
  wait_until(function()
    return s_other.proc_dead
  end, 5000)
end

T["refused attach (no audio found) does not mutate buffer vars"] = function()
  local name = fixture_dir .. "/noaudio_plain.txt"
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: hi" }, name)
  vim.cmd.edit(vim.fn.fnameescape(name))
  local b = vim.api.nvim_get_current_buf()
  local b_before = snapshot_buf(b)
  local refused = player.attach_buffer(b)
  MiniTest.expect.equality(refused, nil)
  assert_same_snapshot("buffer vars changed on refused attach no-audio", b_before, snapshot_buf(b))
end

T["refused attach (empty buffer name) does not mutate buffer vars"] = function()
  vim.cmd("enew")
  local empty = vim.api.nvim_get_current_buf()
  local b_before = snapshot_buf(empty)
  local refused = player.attach_buffer(empty, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(refused, nil)
  assert_same_snapshot("empty buffer vars changed", b_before, snapshot_buf(empty))
end

T["play_from_line with no segment does not mutate session table"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "no timestamp here", "still nothing" })
  local s_before = snapshot_session(session)
  local seg_before = vim.deepcopy(session.segments)
  local tt_before = vim.deepcopy(session.time_table)
  player.play_from_line(bufnr)
  assert_same_snapshot("session changed on refused play_from_line", s_before, snapshot_session(session))
  MiniTest.expect.equality(vim.inspect(session.segments), vim.inspect(seg_before))
  MiniTest.expect.equality(vim.inspect(session.time_table), vim.inspect(tt_before))
end

T["speed_step when not running does not mutate speed state"] = function()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  -- session is cleaned up; create a fresh attached-not-started session
  local attached = hljod.attach(bufnr, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(attached ~= nil, true)
  local s = hljod.get_session(bufnr)
  local before = snapshot_session(s)
  local accepted = player.speed_step(s, 3)
  MiniTest.expect.equality(accepted, false)
  assert_same_snapshot("speed_step mutated stopped session", before, snapshot_session(s))
  session = s
end

T["set_speed_percent when not running does not mutate speed state"] = function()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  local attached = hljod.attach(bufnr, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(attached ~= nil, true)
  local s = hljod.get_session(bufnr)
  local before = snapshot_session(s)
  local accepted = player.set_speed(s, 0.8)
  MiniTest.expect.equality(accepted, false)
  assert_same_snapshot("set_speed_percent mutated stopped session", before, snapshot_session(s))
  session = s
end

T["shift_loop when loop is off does not mutate loop state"] = function()
  local before = snapshot_session(session)
  local b_before = snapshot_buf(bufnr)
  player.shift_loop(bufnr, 1)
  assert_same_snapshot("shift_loop mutated session when off", before, snapshot_session(session))
  assert_same_snapshot("shift_loop mutated buffer when off", b_before, snapshot_buf(bufnr))
end

return T

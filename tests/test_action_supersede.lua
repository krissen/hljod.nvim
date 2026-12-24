-- A newer user action of the same kind supersedes pending command
-- chains of the older action: loop toggled off before the ab-loop-a
-- answer arrives must not let the stale chain send ab-loop-b, seek
-- or unpause; the same for shift_loop followed by toggle off, and
-- for play_from_line followed by a newer play_from_line.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type integer?
local bufnr = nil
---@type hljod.Session?
local session = nil

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function capture_errors()
  local errors = {}
  local orig_notify = vim.notify
  local orig_schedule = vim.schedule
  vim.notify = function(msg, level, opts)
    if level == vim.log.levels.ERROR then
      errors[#errors + 1] = tostring(msg)
    end
    return orig_notify(msg, level, opts)
  end
  vim.schedule = function(fn)
    return orig_schedule(function()
      local ok, err = pcall(fn)
      if not ok then
        errors[#errors + 1] = tostring(err)
      end
    end)
  end
  return {
    errors = errors,
    restore = function()
      vim.notify = orig_notify
      vim.schedule = orig_schedule
    end,
  }
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("action-supersede")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=60' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: one",
        "[00:10.00] SPEAKER_00: two",
        "[00:20.00] SPEAKER_00: three",
      }, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: one", "" }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
    end,
    post_case = function()
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(player.detach_buffer, bufnr)
      end
      if session then
        pcall(wait_until, function()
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

local function start_connected()
  local s = hljod.attach(bufnr)
  MiniTest.expect.equality(s ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })
  -- Record every player command and defer all responses; the test
  -- fires callbacks manually.
  local pending = {}
  session.ipc.send = function(_, command, cb)
    pending[#pending + 1] = { command = command, cb = cb }
    return true
  end
  return pending
end

local function find_nth(pending, pred, n)
  local seen = 0
  for i = 1, #pending do
    if pred(pending[i].command) then
      seen = seen + 1
      if seen == n then
        return pending[i], i
      end
    end
  end
  return nil, nil
end

local function count_where(pending, pred)
  local n = 0
  for i = 1, #pending do
    if pred(pending[i].command) then
      n = n + 1
    end
  end
  return n
end

local function is_timepos(cmd)
  return cmd[1] == "get_property" and cmd[2] == "time-pos"
end

local function is_ab_a(cmd)
  return cmd[1] == "set_property" and cmd[2] == "ab-loop-a"
end

local function is_ab_b(cmd)
  return cmd[1] == "set_property" and cmd[2] == "ab-loop-b"
end

local function is_seek(cmd)
  return cmd[1] == "seek"
end

local function is_unpause(cmd)
  return cmd[1] == "set_property" and cmd[2] == "pause" and cmd[3] == false
end

local function new_cb()
  local rec = { called = false, err = "__pending__" }
  return rec, function(err)
    rec.called = true
    rec.err = err
  end
end

T["loop toggled off before the ab-loop-a answer: stale chain sends nothing"] = function()
  local pending = start_connected()
  local cap = capture_errors()

  local cb_on, on_fn = new_cb()
  player.toggle_loop(bufnr, on_fn)
  local entry = find_nth(pending, is_timepos, 1)
  MiniTest.expect.equality(entry ~= nil, true)
  entry.cb(nil, 15.0)
  MiniTest.expect.equality(session.loop_on, true)
  local stale, _ = find_nth(pending, is_ab_a, 1)
  MiniTest.expect.equality(stale ~= nil, true)

  -- Toggle off before the ab-loop-a answer arrives.
  local cb_off, off_fn = new_cb()
  player.toggle_loop(bufnr, off_fn)
  local entry2 = find_nth(pending, is_timepos, 2)
  MiniTest.expect.equality(entry2 ~= nil, true)
  entry2.cb(nil, 15.0)
  MiniTest.expect.equality(session.loop_on, false)
  local off_b = find_nth(pending, function(cmd)
    return is_ab_b(cmd) and cmd[3] == "no"
  end, 1)
  MiniTest.expect.equality(off_b ~= nil, true)
  off_b.cb(nil)
  MiniTest.expect.equality(cb_off.called, true)

  local snap = #pending
  local seeks = count_where(pending, is_seek)
  local pauses = count_where(pending, is_unpause)

  -- The stale ab-loop-a answer arrives last.
  stale.cb(nil)
  MiniTest.expect.equality(cb_on.called, true)
  MiniTest.expect.equality(#pending, snap)
  MiniTest.expect.equality(count_where(pending, is_seek), seeks)
  MiniTest.expect.equality(count_where(pending, is_unpause), pauses)
  MiniTest.expect.equality(session.loop_on, false)

  cap.restore()
  MiniTest.expect.equality(#cap.errors, 0)
end

T["shift_loop followed by toggle off: stale shift chain sends nothing"] = function()
  local pending = start_connected()
  local cap = capture_errors()

  -- Engage the loop.
  player.toggle_loop(bufnr, nil)
  local entry = find_nth(pending, is_timepos, 1)
  entry.cb(nil, 15.0)
  MiniTest.expect.equality(session.loop_on, true)

  -- Shift before the engage chain's answers arrive.
  local cb_shift, shift_fn = new_cb()
  player.shift_loop(bufnr, 1, shift_fn)
  local stale, _ = find_nth(pending, is_ab_a, 2)
  MiniTest.expect.equality(stale ~= nil, true)

  -- Toggle off.
  local cb_off, off_fn = new_cb()
  player.toggle_loop(bufnr, off_fn)
  local entry2 = find_nth(pending, is_timepos, 2)
  entry2.cb(nil, 15.0)
  MiniTest.expect.equality(session.loop_on, false)
  local off_b = find_nth(pending, function(cmd)
    return is_ab_b(cmd) and cmd[3] == "no"
  end, 1)
  off_b.cb(nil)
  MiniTest.expect.equality(cb_off.called, true)

  local snap = #pending
  local seeks = count_where(pending, is_seek)
  local pauses = count_where(pending, is_unpause)

  stale.cb(nil)
  MiniTest.expect.equality(cb_shift.called, true)
  MiniTest.expect.equality(#pending, snap)
  MiniTest.expect.equality(count_where(pending, is_seek), seeks)
  MiniTest.expect.equality(count_where(pending, is_unpause), pauses)
  MiniTest.expect.equality(session.loop_on, false)

  cap.restore()
  MiniTest.expect.equality(#cap.errors, 0)
end

T["play_from_line superseded by a newer play_from_line: only the later position plays"] = function()
  local pending = start_connected()
  local cap = capture_errors()

  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local cb_first, first_fn = new_cb()
  player.play_from_line(bufnr, first_fn)
  local first_seek = find_nth(pending, function(cmd)
    return is_seek(cmd) and cmd[2] == 10
  end, 1)
  MiniTest.expect.equality(first_seek ~= nil, true)

  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  local cb_second, second_fn = new_cb()
  player.play_from_line(bufnr, second_fn)
  local second_seek = find_nth(pending, function(cmd)
    return is_seek(cmd) and cmd[2] == 20
  end, 1)
  MiniTest.expect.equality(second_seek ~= nil, true)

  local snap = #pending
  MiniTest.expect.equality(count_where(pending, is_unpause), 0)

  -- The first seek answers late: no unpause from the stale chain.
  first_seek.cb(nil)
  MiniTest.expect.equality(cb_first.called, true)
  MiniTest.expect.equality(#pending, snap)
  MiniTest.expect.equality(count_where(pending, is_unpause), 0)

  -- The second seek answers: exactly one unpause, from the newer action.
  second_seek.cb(nil)
  local pause_entry = find_nth(pending, is_unpause, 1)
  MiniTest.expect.equality(pause_entry ~= nil, true)
  MiniTest.expect.equality(count_where(pending, is_unpause), 1)
  pause_entry.cb(nil)
  MiniTest.expect.equality(cb_second.called, true)
  MiniTest.expect.equality(cb_second.err, nil)

  cap.restore()
  MiniTest.expect.equality(#cap.errors, 0)
end

return T

-- Supersession follows the mpv property: a user pause issued while
-- a play/loop chain is still waiting for an answer supersedes that
-- chain's pending unpause (the chain keeps its other writes: the
-- loop still engages). Latest user action per property wins.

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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("property-supersede")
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
        return pending[i]
      end
    end
  end
  return nil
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

local function is_unpause(cmd)
  return cmd[1] == "set_property" and cmd[2] == "pause" and cmd[3] == false
end

local function is_user_pause(cmd)
  return cmd[1] == "set_property" and cmd[2] == "pause" and cmd[3] == true
end

local function new_cb()
  local rec = { called = false, err = "__pending__", count = 0 }
  return rec, function(err)
    rec.called = true
    rec.err = err
    rec.count = rec.count + 1
  end
end

-- Issue a user pause and answer it; returns nothing.
local function user_pause(pending)
  player.set_pause(session, true, function() end)
  local entry = find_nth(pending, is_user_pause, 1)
  MiniTest.expect.equality(entry ~= nil, true)
  entry.cb(nil)
end

T["play_from_line then user pause before seek answer: stays paused"] = function()
  local pending = start_connected()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local cb_line, line_fn = new_cb()
  player.play_from_line(bufnr, line_fn)
  local seek = find_nth(pending, function(cmd)
    return cmd[1] == "seek" and cmd[2] == 10
  end, 1)
  MiniTest.expect.equality(seek ~= nil, true)

  user_pause(pending)
  local snap = #pending

  seek.cb(nil)
  MiniTest.expect.equality(cb_line.called, true)
  MiniTest.expect.equality(#pending, snap)
  MiniTest.expect.equality(count_where(pending, is_unpause), 0)
end

T["play_from_start then user pause before seek answer: stays paused"] = function()
  local pending = start_connected()
  local cb_start, start_fn = new_cb()
  player.play_from_start(bufnr, start_fn)
  local seek = find_nth(pending, function(cmd)
    return cmd[1] == "seek" and cmd[2] == 0
  end, 1)
  MiniTest.expect.equality(seek ~= nil, true)

  user_pause(pending)
  local snap = #pending

  seek.cb(nil)
  MiniTest.expect.equality(cb_start.called, true)
  MiniTest.expect.equality(#pending, snap)
  MiniTest.expect.equality(count_where(pending, is_unpause), 0)
end

T["toggle_loop on then user pause before first answer: loop engages, stays paused"] = function()
  local pending = start_connected()
  local cb_loop, loop_fn = new_cb()
  player.toggle_loop(bufnr, loop_fn)
  local timepos = find_nth(pending, is_timepos, 1)
  MiniTest.expect.equality(timepos ~= nil, true)

  user_pause(pending)

  timepos.cb(nil, 15.0)
  MiniTest.expect.equality(session.loop_on, true)
  local ab_a = find_nth(pending, function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-a" and type(cmd[3]) == "number"
  end, 1)
  MiniTest.expect.equality(ab_a ~= nil, true)
  ab_a.cb(nil)
  local ab_b = find_nth(pending, function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-b" and type(cmd[3]) == "number"
  end, 1)
  MiniTest.expect.equality(ab_b ~= nil, true)
  ab_b.cb(nil)
  local seek = find_nth(pending, function(cmd)
    return cmd[1] == "seek"
  end, 1)
  MiniTest.expect.equality(seek ~= nil, true)
  seek.cb(nil)

  MiniTest.expect.equality(cb_loop.called, true)
  MiniTest.expect.equality(cb_loop.err, "superseded")
  MiniTest.expect.equality(cb_loop.count, 1)
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(count_where(pending, is_unpause), 0)
end

-- An abandoned chain never reports success to its caller (issue #4).
-- Matrix: every chained action x {superseded by the same action
-- issued again, stale because the process changed}. The first
-- command each chain sends is answered after the abort condition is
-- set; the chain's callback must receive the matching error.
local chained_actions = {
  play_from_line = function(cb)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    player.play_from_line(bufnr, cb)
  end,
  play_from_start = function(cb)
    player.play_from_start(session, cb)
  end,
  toggle_loop = function(cb)
    player.toggle_loop(bufnr, cb)
  end,
  shift_loop = function(cb)
    session.loop_on, session.loop_a, session.loop_b = true, 0, 30
    player.shift_loop(bufnr, 1, cb)
  end,
}

local function first_new(pending, before)
  local entry = pending[before + 1]
  MiniTest.expect.equality(entry ~= nil, true)
  return entry
end

local function answer(entry)
  if entry.command[1] == "get_property" then
    entry.cb(nil, 15.0)
  else
    entry.cb(nil)
  end
end

for name, run in pairs(chained_actions) do
  T["abandoned chain reports superseded: " .. name] = function()
    local pending = start_connected()
    local first, first_fn = new_cb()
    local before = #pending
    run(first_fn)
    local entry = first_new(pending, before)
    run(function() end)
    answer(entry)
    MiniTest.expect.equality(first.called, true)
    MiniTest.expect.equality(first.err, "superseded")
    vim.wait(50)
    MiniTest.expect.equality(first.count, 1)
  end

  T["abandoned chain reports stale: " .. name] = function()
    local pending = start_connected()
    local first, first_fn = new_cb()
    local before = #pending
    run(first_fn)
    local entry = first_new(pending, before)
    local proc = session.process
    session.process = {} --[[@as any]]
    answer(entry)
    session.process = proc
    MiniTest.expect.equality(first.called, true)
    MiniTest.expect.equality(first.err, "stale")
    vim.wait(50)
    MiniTest.expect.equality(first.count, 1)
  end

  -- mpv refuses the chain's commands (not connected): the callback
  -- runs exactly once with the not-running error. toggle_loop is
  -- refused at set_loop_bounds, after its time-pos answer.
  T["refused chain calls back once: " .. name] = function()
    local pending = start_connected()
    local first, first_fn = new_cb()
    local state = session.state
    if name == "toggle_loop" then
      session.duration = 60
      local before = #pending
      run(first_fn)
      local entry = first_new(pending, before)
      session.state = "stopped"
      answer(entry)
    else
      -- "dead" with the old process still present: a play action cannot
      -- start a new mpv yet and is refused. ("stopped" with a live
      -- process would instead wait for the restart and play then.)
      session.state = "dead"
      run(first_fn)
    end
    wait_until(function()
      return first.called
    end, "callback", 2000)
    vim.wait(100)
    session.state = state
    MiniTest.expect.equality(first.count, 1)
    MiniTest.expect.equality(first.err, player.NOT_RUNNING_ERR)
  end
end

-- Preconditions that fail before any command is sent: every public
-- action with a callback reports once, on a later tick, never
-- synchronously. A scratch buffer has no session.
local no_session_actions = {
  toggle_pause = function(b, cb)
    player.toggle_pause(b, cb)
  end,
  set_pause = function(b, cb)
    player.set_pause(b, true, cb)
  end,
  seek_absolute = function(b, cb)
    player.seek_absolute(b, 1, cb)
  end,
  seek_relative = function(b, cb)
    player.seek_relative(b, 1, cb)
  end,
  set_speed = function(b, cb)
    player.set_speed(b, 1.2, cb)
  end,
  speed_step = function(b, cb)
    player.speed_step(b, 3, cb)
  end,
  play_from_line = function(b, cb)
    player.play_from_line(b, cb)
  end,
  play_from_start = function(b, cb)
    player.play_from_start(b, cb)
  end,
  toggle_loop = function(b, cb)
    player.toggle_loop(b, cb)
  end,
  shift_loop = function(b, cb)
    player.shift_loop(b, 1, cb)
  end,
}

for name, run in pairs(no_session_actions) do
  T["no session reports once, later: " .. name] = function()
    local scratch = vim.api.nvim_create_buf(false, true)
    local rec, fn = new_cb()
    run(scratch, fn)
    MiniTest.expect.equality(rec.called, false)
    wait_until(function()
      return rec.called
    end, "callback", 2000)
    vim.wait(50)
    vim.api.nvim_buf_delete(scratch, { force = true })
    MiniTest.expect.equality(rec.count, 1)
    MiniTest.expect.equality(rec.err, "no session")
  end
end

T["play_from_line on a line without a segment reports once, later"] = function()
  start_connected()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "no timestamp here" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local rec, fn = new_cb()
  player.play_from_line(bufnr, fn)
  MiniTest.expect.equality(rec.called, false)
  wait_until(function()
    return rec.called
  end, "callback", 2000)
  vim.wait(50)
  MiniTest.expect.equality(rec.count, 1)
  MiniTest.expect.equality(rec.err, "no segment")
end

T["shift_loop with the loop off reports once, later"] = function()
  start_connected()
  local rec, fn = new_cb()
  player.shift_loop(bufnr, 1, fn)
  MiniTest.expect.equality(rec.called, false)
  wait_until(function()
    return rec.called
  end, "callback", 2000)
  vim.wait(50)
  MiniTest.expect.equality(rec.count, 1)
  MiniTest.expect.equality(rec.err, "loop off")
end

return T

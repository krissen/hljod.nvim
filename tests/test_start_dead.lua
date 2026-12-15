-- start while a dead session's mpv is still running: refused with a
-- notice, nothing started; once the old mpv has exited, start works.

local hljod = require("hljod")
local player = require("hljod.player")

local fixture_dir = nil
local bufnr = nil
local session = nil

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function capture_notify()
  local messages = {}
  local orig = vim.notify
  vim.notify = function(msg, level, opts)
    messages[#messages + 1] = { msg = tostring(msg), level = level }
    return orig(msg, level, opts)
  end
  return {
    messages = messages,
    restore = function()
      vim.notify = orig
    end,
  }
end

local function find_message(messages, text)
  for _, m in ipairs(messages) do
    if m.msg:find(text, 1, true) then
      return m
    end
  end
  return nil
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("start-dead")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: one",
        "[00:05.00] SPEAKER_00: two",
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
      session = nil
    end,
    post_case = function()
      local s = (bufnr and vim.api.nvim_buf_is_valid(bufnr) and hljod.get_session(bufnr)) or session
      if s then
        pcall(player.stop, s)
        if s.job then
          pcall(vim.fn.jobstop, s.job)
        end
        pcall(wait_until, function()
          return s.job == nil
        end, "mpv exit", 5000)
      end
      pcall(vim.cmd, "silent! %bwipeout!")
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

--- Start mpv and wait until connected, then close the IPC connection
--- while mpv keeps running: on_close marks the session "dead" with its
--- job still alive, the window between a lost socket and on_exit.
local function enter_dead_window()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })
  local job = session.job
  session.ipc:close()
  wait_until(function()
    return session.state == "dead"
  end, "state dead after socket close", 5000)
  MiniTest.expect.equality(session.job, job)
  MiniTest.expect.equality(vim.fn.jobwait({ job }, 0)[1], -1)
  return job
end

T["start while dead with mpv still running is refused with a notice"] = function()
  local job = enter_dead_window()

  local cap = capture_notify()
  local ok = hljod.start(bufnr)
  cap.restore()

  MiniTest.expect.equality(ok, false)
  MiniTest.expect.equality(session.state, "dead")
  MiniTest.expect.equality(session.job, job)
  MiniTest.expect.equality(session.restart_pending, false)
  MiniTest.expect.equality(find_message(cap.messages, "still shutting down") ~= nil, true)

  -- Nothing was started: one mpv only, and no restart after it exits.
  local pids = helpers.mpv_pids(fixture_dir)
  local count = 0
  for _ in pids:gmatch("%d+") do
    count = count + 1
  end
  MiniTest.expect.equality(count, 1)
  vim.fn.jobstop(job)
  wait_until(function()
    return session.job == nil
  end, "old mpv exit", 5000)
  vim.wait(300)
  MiniTest.expect.equality(session.job, nil)
  MiniTest.expect.equality(session.state, "dead")
end

T["play while dead with mpv still running is refused"] = function()
  local job = enter_dead_window()

  local done, err = false, nil
  local cap = capture_notify()
  player.toggle_pause(bufnr, function(e)
    done, err = true, e
  end)
  wait_until(function()
    return done
  end, "play callback", 2000)
  cap.restore()

  MiniTest.expect.equality(err, player.NOT_RUNNING_ERR)
  MiniTest.expect.equality(session.job, job)
  MiniTest.expect.equality(session.restart_pending, false)
  MiniTest.expect.equality(find_message(cap.messages, "still shutting down") ~= nil, true)
end

T["start works again once the old mpv has exited"] = function()
  local job = enter_dead_window()
  vim.fn.jobstop(job)
  wait_until(function()
    return session.job == nil
  end, "old mpv exit", 5000)

  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected after restart", 10000)
  MiniTest.expect.equality(session.job ~= nil and session.job ~= job, true)
end

return T

-- Async subtitle callbacks must ignore stale sessions (detach/crash).

local hljod = require("hljod")
local player = require("hljod.player")
local subs = require("hljod.subs")

local fixture_dir = nil
local bufnr = nil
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
      fixture_dir = helpers.fixture_dir("subs-stale")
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
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(player.detach_buffer, bufnr)
      end
      pcall(vim.cmd, "silent! %bwipeout!")
      session = nil
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      MiniTest.expect.equality(helpers.mpv_pids(fixture_dir), "")
    end,
  },
})

T["detach while sub-add waits does not error or send commands"] = function()
  local s = hljod.attach(bufnr)
  MiniTest.expect.equality(s ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  local pending = nil
  local commands_after = {}
  local orig_send = session.send_command
  session.send_command = function(command, cb)
    if pending == nil and command[1] == "sub-add" then
      pending = { command = command, cb = cb }
      return true
    end
    commands_after[#commands_after + 1] = vim.deepcopy(command)
    return orig_send(command, cb)
  end

  subs.load_tracks(session, nil)
  MiniTest.expect.equality(pending ~= nil, true)

  player.detach_buffer(bufnr)
  -- Expose the real window: detach cleared binding/srt fields while the
  -- process callback can still arrive before state settles.
  session.state = "connected"

  local cap = capture_errors()
  -- Simulate mpv response arriving after detach.
  local ok, err = pcall(pending.cb, nil, nil)
  vim.wait(50, function()
    return false
  end)
  cap.restore()

  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(err, nil)
  MiniTest.expect.equality(#cap.errors, 0)
  MiniTest.expect.equality(#commands_after, 0)
end

T["mpv crash while sub-add waits does not error or send commands"] = function()
  local s = hljod.attach(bufnr)
  MiniTest.expect.equality(s ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  local pending = nil
  local commands_after = {}
  local orig_send = session.send_command
  session.send_command = function(command, cb)
    if pending == nil and command[1] == "sub-add" then
      pending = { command = command, cb = cb }
      return true
    end
    if pending ~= nil then
      commands_after[#commands_after + 1] = vim.deepcopy(command)
    end
    return orig_send(command, cb)
  end

  subs.load_tracks(session, nil)
  MiniTest.expect.equality(pending ~= nil, true)

  local cap = capture_errors()
  -- Simulate connection closed/crash response.
  pending.cb("connection closed", nil)
  vim.wait(50, function()
    return false
  end)
  cap.restore()

  MiniTest.expect.equality(#cap.errors, 0)
  MiniTest.expect.equality(#commands_after, 0)
end

return T

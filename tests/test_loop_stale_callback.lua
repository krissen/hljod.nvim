-- Async loop/shift callbacks must ignore stale sessions (detach/crash).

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
      fixture_dir = helpers.fixture_dir("loop-stale")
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
      session = nil --[[@as hljod.Session?]]
    end,
    post_case = function()
      helpers.detach_and_wait(player, bufnr, session)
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

T["loop on and shift_loop with delayed response, detach first sends no commands and no Lua errors"] = function()
  local s = hljod.attach(bufnr)
  MiniTest.expect.equality(s ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  -- Capture player commands: record each (command, cb) and defer all
  -- responses, so the test controls when mpv answers.
  local pending = {}
  session.ipc.send = function(_, command, cb)
    pending[#pending + 1] = { command = command, cb = cb }
    return true
  end

  local function count_pred(pred)
    return function()
      local n = 0
      for i = 1, #pending do
        if pred(pending[i].command) then
          n = n + 1
        end
      end
      return n
    end
  end

  local function wait_count(pred, n, timeout)
    return wait_until(function()
      return count_pred(pred)() >= n
    end, "pending loop command", timeout or 10000)
  end

  local function find_pending_nth(pred, n)
    local seen = 0
    for i = 1, #pending do
      if pred(pending[i].command) then
        seen = seen + 1
        if seen == n then
          return i
        end
      end
    end
    return nil
  end

  -- Engage loop mode: time-pos -> ab-loop-a -> ab-loop-b -> seek.
  player.toggle_loop(bufnr, nil)
  wait_count(function(cmd)
    return cmd[1] == "get_property" and cmd[2] == "time-pos"
  end, 1)
  local i = find_pending_nth(function(cmd)
    return cmd[1] == "get_property" and cmd[2] == "time-pos"
  end, 1)
  pending[i].cb(nil, 5000.0)

  wait_count(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-a"
  end, 1)
  i = find_pending_nth(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-a"
  end, 1)
  pending[i].cb(nil)

  wait_count(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-b"
  end, 1)
  i = find_pending_nth(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-b"
  end, 1)
  pending[i].cb(nil)

  wait_count(function(cmd)
    return cmd[1] == "seek"
  end, 1)

  -- shift_loop (loop is on by now).
  player.shift_loop(bufnr, 1, nil)
  wait_count(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-a"
  end, 2)
  i = find_pending_nth(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-a"
  end, 2)
  pending[i].cb(nil)

  wait_count(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-b"
  end, 2)
  i = find_pending_nth(function(cmd)
    return cmd[1] == "set_property" and cmd[2] == "ab-loop-b"
  end, 2)
  pending[i].cb(nil)

  -- Detach before any further response arrives.
  player.detach_buffer(bufnr)
  -- The window under test: detach cleared the binding, but the exiting
  -- mpv is still the session's process, so only the binding guard can
  -- reject the late callbacks.
  MiniTest.expect.equality(session.process ~= nil and not session.process.cleaned, true)
  -- Report "connected" while the late callbacks run, so that a command
  -- they leaked would be sent rather than refused as not running. The
  -- real state is put back afterwards (left forced, the closing socket
  -- turns it into "dead"; see hljod.nvim#24).
  local real_state = session.state
  session.state = "connected"
  local detach_index = #pending

  local cap = capture_errors()
  local count = #pending
  for j = 1, count do
    if pending[j].cb then
      local ok, err = pcall(pending[j].cb, nil)
      if not ok then
        cap.errors[#cap.errors + 1] = tostring(err)
      end
    end
  end
  vim.wait(200, function()
    return false
  end)
  cap.restore()
  session.state = real_state

  MiniTest.expect.equality(#pending, detach_index)
  MiniTest.expect.equality(#cap.errors, 0)
end

return T

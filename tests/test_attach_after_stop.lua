-- A stale mpv on_exit must not tear down a newer attachment.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH")
      end
      fixture_dir = helpers.fixture_dir("attach_after_stop")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      run_system(cmd)
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg failed")
      end
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
    end,
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
      local proof = fixture_dir .. "/tone_proof.txt"
      local lines = {}
      for i = 0, 5 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines, proof)
      vim.cmd("silent! %bwipeout!")
      vim.cmd.edit(vim.fn.fnameescape(proof))
      bufnr = vim.api.nvim_get_current_buf()
    end,
    post_case = function()
      local session = bufnr and hljod.get_session(bufnr)
      if session then
        pcall(function()
          player.stop(session)
        end)
        pcall(wait_until, function()
          return session.proc_dead
        end, 5000)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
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

T["attach after stop survives old mpv exit and can start again"] = function()
  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  local session
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session and session.ipc and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  local old_job = session.job
  MiniTest.expect.equality(type(old_job), "number")

  -- Stop, then attach immediately (before old mpv exits).
  player.stop(session)
  local reattached = hljod.attach(bufnr)
  MiniTest.expect.equality(reattached ~= nil, true)

  -- Let old on_exit run.
  if old_job and old_job > 0 then
    vim.fn.jobwait({ old_job }, 5000)
  end
  vim.wait(200, function()
    return false
  end)

  -- New binding must survive stale on_exit.
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
  local session2 = hljod.get_session(bufnr)
  MiniTest.expect.equality(session2 ~= nil, true)
  MiniTest.expect.equality(session2.bufnr, bufnr)

  -- Start must work after stale exit.
  local started2 = hljod.start(bufnr)
  MiniTest.expect.equality(started2, true)
  wait_until(function()
    session2 = hljod.get_session(bufnr)
    return session2 and session2.ipc and session2.ipc.connected
  end, "reconnected", 10000)
  helpers.wait_ready(player, session2, { pause = true })
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
end

return T

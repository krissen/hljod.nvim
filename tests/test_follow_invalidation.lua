-- Invalidation must clear stale follow marks when the recomputed state is nil.

local hljod = require("hljod")
local player = require("hljod.player")
local follow = require("hljod.follow")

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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH")
      end
      fixture_dir = helpers.fixture_dir("follow_invalidation")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      run_system(cmd)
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
      local lines = {
        "[00:00.00] SPEAKER_00: segment 1",
        "[00:05.00] SPEAKER_00: segment 2",
        "[00:10.00] SPEAKER_00: segment 3",
      }
      vim.fn.writefile(lines, proof)
      vim.cmd("silent! %bwipeout!")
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

T["paused rebuild that removes current segment clears stale mark"] = function()
  -- Pause at 2s, inside segment 1 (00:00.00).
  helpers.seek_confirmed(player, session, 2.0, "seek to segment 1")
  wait_until(function()
    return session.current_lnum == 1
  end, "current mark on segment 1", 10000)

  local ns = follow.namespace()
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
  MiniTest.expect.equality(#marks > 0, true)

  -- Move segment 1 start after current position; keep playback paused.
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:10.00] SPEAKER_00: segment 1" })
  vim.cmd("silent write")

  -- No current segment matches 2s anymore: mark must be cleared.
  wait_until(function()
    local m = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
    return #m == 0 and session.current_lnum == nil
  end, "stale mark cleared after write", 10000)
end

return T

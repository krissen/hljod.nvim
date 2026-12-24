-- Stop keeps binding and shows stopped state; detach releases.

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

local function winbar_text()
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.api.nvim_win_is_valid(win) then
      local value = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
      if value ~= "" then
        return value
      end
    end
  end
  return ""
end

local function has_autocommands()
  local ok, autocmds = pcall(vim.api.nvim_get_autocmds, { group = "HljodBuffer" .. bufnr })
  return ok and #autocmds > 0
end

local function assert_resources_clean()
  MiniTest.expect.equality(has_autocommands(), false)
  MiniTest.expect.equality(winbar_text():find("HLJOD", 1, true) == nil, true)
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("stop_detach")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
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
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(player.detach_buffer, bufnr)
      elseif session then
        pcall(player.stop, session)
      end
      if session then
        pcall(wait_until, function()
          return session.job == nil
        end, "stopped", 5000)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      bufnr = nil
      session = nil --[[@as hljod.Session?]]
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["stop shows stopped winbar and keeps binding"] = function()
  MiniTest.expect.equality(winbar_text():find("HLJOD", 1, true) ~= nil, true)
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  local bar = winbar_text()
  MiniTest.expect.equality(bar:find("STOPPED", 1, true) ~= nil, true)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
  MiniTest.expect.equality(has_autocommands(), true)
end

T["play_pause after stop starts and connects"] = function()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  MiniTest.expect.equality(session.state, "stopped")

  player.toggle_pause(bufnr)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "restarted by play_pause", 10000)
  helpers.wait_ready(player, session, { pause = true })
  MiniTest.expect.equality(session.state, "connected")
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)
end

T["HljodDetach after stop clears everything"] = function()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key ~= nil, true)

  vim.cmd("HljodDetach")
  assert_resources_clean()
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, nil)
end

T["explicit detach is sticky; :HljodAttach re-attaches"] = function()
  vim.cmd("HljodDetach")
  MiniTest.expect.equality(vim.b[bufnr].hljod_detached, true)
  MiniTest.expect.equality(hljod.get_session(bufnr), nil)
  -- Re-enter the buffer: auto-attach must skip while the flag is set.
  vim.cmd("enew")
  vim.cmd("buffer " .. bufnr)
  MiniTest.expect.equality(hljod.get_session(bufnr), nil)
  -- :HljodAttach re-attaches (clears the flag).
  vim.cmd("HljodAttach")
  MiniTest.expect.equality(hljod.get_session(bufnr) ~= nil, true)
  MiniTest.expect.equality(vim.b[bufnr].hljod_detached, nil)
end

return T

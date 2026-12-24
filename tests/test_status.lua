-- Window-local UI state must follow the proofreading buffer, not the window.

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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH")
      end
      fixture_dir = helpers.fixture_dir("status")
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
      -- A case sets a winbar of the user's own; the window stays for the files after this one.
      vim.wo.winbar = ""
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

T["winbar is restored when leaving the proofreading buffer and reapplied on return"] = function()
  local win = vim.api.nvim_get_current_win()
  -- Leave proofreading buffer so the window shows a normal buffer.
  vim.cmd("enew")
  local other = vim.api.nvim_get_current_buf()
  -- User sets a custom winbar before entering the proofreading buffer.
  vim.api.nvim_set_option_value("winbar", "MYBAR", { win = win, scope = "local" })
  -- Enter proofreading buffer: HLJOD saves MYBAR and applies its winbar.
  vim.cmd.buffer(bufnr)
  local bar = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  MiniTest.expect.equality(bar:find("HLJOD", 1, true) ~= nil, true)

  -- Back to that buffer in the same window: its winbar is there again.
  vim.cmd.buffer(other)
  local bar_after = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  MiniTest.expect.equality(bar_after, "MYBAR")

  -- Return to proofreading buffer: HLJOD winbar again.
  vim.cmd.buffer(bufnr)
  local bar_back = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  MiniTest.expect.equality(bar_back:find("HLJOD", 1, true) ~= nil, true)
end

T["stop while proofreading buffer is hidden clears winbar in all windows"] = function()
  local win = vim.api.nvim_get_current_win()
  local bar = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  MiniTest.expect.equality(bar:find("HLJOD", 1, true) ~= nil, true)

  -- Hide proofreading buffer by switching away.
  vim.cmd("enew")
  local after = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
  MiniTest.expect.equality(after:find("HLJOD", 1, true) == nil, true)

  -- Stop while hidden.
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)

  -- No window should still show the HLJOD winbar.
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(w) then
      local v = vim.api.nvim_get_option_value("winbar", { win = w, scope = "local" })
      MiniTest.expect.equality(v:find("HLJOD", 1, true) == nil, true)
    end
  end
end

return T

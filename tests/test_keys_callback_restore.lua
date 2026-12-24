-- Keymap snapshots must be restorable even when the previous mapping used a
-- Lua callback.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type integer?
local bufnr = nil

local helpers = dofile("tests/helpers.lua")

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("keys-callback")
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
        files = {},
        keys_prefix = "§",
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
    end,
    post_case = function()
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(player.detach_buffer, bufnr)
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

T["attach restores a previous Lua-callback mapping on detach"] = function()
  local called = 0
  vim.keymap.set("n", "§h", function()
    called = called + 1
  end, { buffer = bufnr, desc = "user callback" })

  local attached = hljod.attach(bufnr, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(attached ~= nil, true)

  -- lifecycle handlers exist (attach completed)
  local ok, autocmds = pcall(vim.api.nvim_get_autocmds, { group = "HljodBuffer" .. bufnr })
  MiniTest.expect.equality(ok and #autocmds > 0, true)
  -- snapshot is not stored in vim.b (must be serializable-only there)
  MiniTest.expect.equality(vim.b[bufnr].hljod_keymaps, nil)

  player.detach_buffer(bufnr)

  local map = vim.fn.maparg("§h", "n", false, true)
  MiniTest.expect.equality(map.desc, "user callback")
  MiniTest.expect.equality(map.buffer, 1)

  vim.api.nvim_set_current_buf(bufnr)
  vim.api.nvim_feedkeys("§h", "mx", false)
  MiniTest.expect.equality(called, 1)
end

return T

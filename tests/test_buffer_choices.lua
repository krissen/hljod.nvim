-- Buffer choices (speed, follow) follow the buffer, not the audio session.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type integer?
local bufnr_a = nil
---@type integer?
local bufnr_b = nil

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function winbar_text(bufnr)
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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("buffer-choices")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      vim.fn.writefile(
        { "[00:00.00] SPEAKER_00: a one", "[00:05.00] SPEAKER_00: a two" },
        fixture_dir .. "/a_proof.txt"
      )
      vim.fn.writefile(
        { "[00:00.00] SPEAKER_00: b one", "[00:05.00] SPEAKER_00: b two" },
        fixture_dir .. "/b_proof.txt"
      )
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: a one", "" }, fixture_dir .. "/a.srt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: b one", "" }, fixture_dir .. "/b.srt")
    end,
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        files = {},
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/a_proof.txt"))
      bufnr_a = vim.api.nvim_get_current_buf()
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/b_proof.txt"))
      bufnr_b = vim.api.nvim_get_current_buf()
    end,
    post_case = function()
      if bufnr_b and vim.api.nvim_buf_is_valid(bufnr_b) then
        pcall(player.detach_buffer, bufnr_b)
      end
      if bufnr_a and vim.api.nvim_buf_is_valid(bufnr_a) then
        pcall(player.detach_buffer, bufnr_a)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      bufnr_a = nil
      bufnr_b = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["follow and speed follow the buffer, not the audio session"] = function()
  local audio = fixture_dir .. "/tone.mp3"
  local a = hljod.attach(bufnr_a, audio)
  MiniTest.expect.equality(a ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr_a), true)
  wait_until(function()
    local s = hljod.get_session(bufnr_a)
    return s ~= nil and s.ipc ~= nil and s.ipc.connected
  end, "a connected", 10000)
  local session = hljod.get_session(bufnr_a)
  helpers.wait_ready(player, session, { pause = true })

  -- User choices on A.
  local err = "pending"
  player.set_speed_percent(bufnr_a, 70, function(e)
    err = e
  end)
  wait_until(function()
    return err ~= "pending"
  end, "speed 70", 5000)
  MiniTest.expect.equality(err, nil)
  local follow = player.toggle_follow(bufnr_a)
  MiniTest.expect.equality(follow, true)
  MiniTest.expect.equality(session.speed_cache, 0.7)
  MiniTest.expect.equality(session.follow_cursor, true)

  -- Detach A, attach B to same audio: B gets defaults.
  player.detach_buffer(bufnr_a)
  local b = hljod.attach(bufnr_b, audio)
  MiniTest.expect.equality(b ~= nil, true)
  MiniTest.expect.equality(b.follow_cursor, false)
  MiniTest.expect.equality(b.speed_cache, 1.0)
  MiniTest.expect.equality(winbar_text(bufnr_b):find("100%%", 1, false) ~= nil, true)

  -- Attach A again: A keeps its choices.
  player.detach_buffer(bufnr_b)
  vim.api.nvim_set_current_buf(bufnr_a)
  local a2 = hljod.attach(bufnr_a, audio)
  MiniTest.expect.equality(a2 ~= nil, true)
  MiniTest.expect.equality(a2.follow_cursor, true)
  MiniTest.expect.equality(a2.speed_cache, 0.7)
  MiniTest.expect.equality(winbar_text(bufnr_a):find("70%%", 1, false) ~= nil, true)
end

return T

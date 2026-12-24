-- Session field ownership across stop/restart/detach.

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

local function has_loop_marks()
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, require("hljod.follow").loop_namespace(), 0, -1, {})
  return #marks > 0
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("restart_ownership")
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

T["speed choice survives stop/start and applies to mpv"] = function()
  local speed_err = "pending"
  player.set_speed_percent(bufnr, 70, function(err)
    speed_err = err
  end)
  wait_until(function()
    return speed_err ~= "pending"
  end, "speed 70 set", 5000)
  MiniTest.expect.equality(speed_err, nil)
  MiniTest.expect.equality(session.speed_cache, 0.7)
  MiniTest.expect.equality(winbar_text():find("70%%", 1, false) ~= nil, true)

  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  MiniTest.expect.equality(session.state, "stopped")
  MiniTest.expect.equality(session.speed_cache, 0.7)
  MiniTest.expect.equality(winbar_text():find("70%%", 1, false) ~= nil, true)

  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "restarted", 10000)
  helpers.wait_ready(player, session, { pause = true })
  MiniTest.expect.equality(winbar_text():find("70%%", 1, false) ~= nil, true)

  local got_speed = nil
  wait_until(function()
    player.get_property(session, "speed", function(err, value)
      if not err and type(value) == "number" then
        got_speed = value
      end
    end)
    return got_speed ~= nil
  end, "mpv speed 70", 5000)
  MiniTest.expect.equality(math.floor((got_speed * 100) + 0.5), 70)

  local step_err = "pending"
  player.speed_step(bufnr, 3, function(err)
    step_err = err
  end)
  wait_until(function()
    return step_err ~= "pending"
  end, "speed step", 5000)
  MiniTest.expect.equality(step_err, nil)

  local stepped = nil
  wait_until(function()
    player.get_property(session, "speed", function(err, value)
      if not err and type(value) == "number" then
        stepped = value
      end
    end)
    return stepped ~= nil and math.floor((stepped * 100) + 0.5) == 73
  end, "mpv speed 73", 5000)
  MiniTest.expect.equality(math.floor((stepped * 100) + 0.5), 73)
end

T["loop state is cleared on stop and reapplied cleanly on restart"] = function()
  helpers.seek_confirmed(player, session, 10)
  local toggled = "pending"
  player.toggle_loop(bufnr, function(err)
    toggled = err or false
  end)
  wait_until(function()
    return toggled ~= "pending"
  end, "loop toggled on", 5000)
  MiniTest.expect.equality(toggled, false)
  wait_until(function()
    return session.loop_on == true
  end, "loop on", 5000)
  MiniTest.expect.equality(winbar_text():find("LOOP", 1, true) ~= nil, true)
  MiniTest.expect.equality(has_loop_marks(), true)

  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(session.loop_a, nil)
  MiniTest.expect.equality(session.loop_b, nil)
  MiniTest.expect.equality(winbar_text():find("LOOP", 1, true) == nil, true)
  MiniTest.expect.equality(winbar_text():find("STOPPED", 1, true) ~= nil, true)
  MiniTest.expect.equality(has_loop_marks(), false)

  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "restarted", 10000)
  helpers.wait_ready(player, session, { pause = true })
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(winbar_text():find("LOOP", 1, true) == nil, true)
  MiniTest.expect.equality(has_loop_marks(), false)

  -- loop key toggles ON after restart (not OFF from stale state)
  local toggled2 = "pending"
  player.toggle_loop(bufnr, function(err)
    toggled2 = err or false
  end)
  wait_until(function()
    return toggled2 ~= "pending"
  end, "loop toggled after restart", 5000)
  wait_until(function()
    return session.loop_on == true
  end, "loop on after restart", 5000)
end

T["detach restores previous buffer-local mapping"] = function()
  -- Use a clean buffer with no hljod session.
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    pcall(player.detach_buffer, bufnr)
  end
  vim.cmd("silent! %bwipeout!")
  hljod.setup({
    window = false,
    waveform_editor = false,
    mpv_args_extra = { "--ao=null", "--vo=null" },
    keys = { seek_back_3 = "x" },
    files = {},
  })

  local plain = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(plain, fixture_dir .. "/plain.txt")
  vim.api.nvim_buf_set_lines(plain, 0, -1, false, { "[00:00.00] SPEAKER_00: hi" })
  vim.api.nvim_set_current_buf(plain)
  vim.keymap.set("n", "x", "<Cmd>let g:hljod_user_x = 1<CR>", { buffer = plain, desc = "user x" })

  local attached = hljod.attach(plain, fixture_dir .. "/tone.mp3")
  bufnr = plain
  MiniTest.expect.equality(attached ~= nil, true)
  local map_after = vim.fn.maparg("x", "n", false, true)
  MiniTest.expect.equality(map_after.desc, "hljod: seek back 3 s")

  player.detach_buffer(plain)
  local map_restored = vim.fn.maparg("x", "n", false, true)
  MiniTest.expect.equality(map_restored.desc, "user x")
  MiniTest.expect.equality(map_restored.buffer, 1)
end

return T

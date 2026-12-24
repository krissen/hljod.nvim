-- Configured seek lengths and speed amounts used by the key actions,
-- against a real mpv (headless).

local hljod = require("hljod")
local keys = require("hljod.keys")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil

local helpers = dofile("tests/helpers.lua")
local near = helpers.near

local function press(action)
  local map = vim.fn.maparg(keys.effective()[action], "n", false, true)
  MiniTest.expect.equality(type(map.callback), "function")
  map.callback()
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("steps")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      vim.fn.system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=330:duration=60' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed")
      end
      vim.fn.writefile({ "[00:00.00] SPEAKER_00: one", "[00:30.00] SPEAKER_00: two" }, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:10,000", "one", "" }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        seek_back_seconds = 2,
        seek_forward_seconds = 7,
        speed_presets = { 60, 90, 150 },
        speed_step_percent = 5,
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      MiniTest.expect.equality(hljod.start(bufnr), true)
      helpers.wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end, "mpv connected")
      helpers.wait_ready(player, session, { pause = true })
    end,
    post_case = function()
      if session then
        pcall(player.stop, session)
        helpers.wait_until(function()
          return session.proc_dead
        end, 5000)
      end
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.cmd --[[@as function]], "bwipeout! " .. bufnr)
      end
      hljod.setup({})
      session, bufnr = nil, nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["seek keys use the configured step in each direction"] = function()
  helpers.seek_confirmed(player, session, 20, "start")
  press("seek_back_3")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "time-pos", function(v)
      return near(v, 18, 0.2)
    end),
    true
  )
  press("seek_forward_3")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "time-pos", function(v)
      return near(v, 25, 0.2)
    end),
    true
  )
end

T["speed preset and step keys use the configured amounts"] = function()
  press("speed_70")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "speed", function(v)
      return near(v, 0.6, 0.001)
    end),
    true
  )
  press("speed_140")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "speed", function(v)
      return near(v, 1.5, 0.001)
    end),
    true
  )
  press("speed_step_down")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "speed", function(v)
      return near(v, 1.45, 0.001)
    end),
    true
  )
  press("speed_step_up")
  press("speed_step_up")
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "speed", function(v)
      return near(v, 1.55, 0.001)
    end),
    true
  )
end

T["a fractional speed step keeps advancing in both directions"] = function()
  local function speed_is(expected)
    return helpers.wait_property(player, session, "speed", function(v)
      return near(v, expected, 0.00005)
    end)
  end
  player.speed_step(session, 0.25)
  MiniTest.expect.equality(speed_is(1.0025), true)
  player.speed_step(session, 0.25)
  MiniTest.expect.equality(speed_is(1.005), true)
  player.speed_step(session, -0.25)
  player.speed_step(session, -0.25)
  player.speed_step(session, -0.25)
  MiniTest.expect.equality(speed_is(0.9975), true)
end

return T

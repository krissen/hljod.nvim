-- Actions issued right after start, before the socket probe has
-- produced a process (state connecting, session.process nil), queue
-- and must still run their whole chain after connecting: seek and
-- unpause for play_from_line/play_from_start, loop engage for
-- toggle_loop. The action generation lives on the session, so a
-- chain started before the process exists is not aborted by
-- action_live when its queued callbacks fire.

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

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("action-queued")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=60' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: one",
        "[00:10.00] SPEAKER_00: two",
        "[00:20.00] SPEAKER_00: three",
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
      session = hljod.attach(bufnr)
      MiniTest.expect.equality(session ~= nil, true)
    end,
    post_case = function()
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(player.detach_buffer, bufnr)
      end
      if session then
        pcall(wait_until, function()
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

local function start_probe_window()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session ~= nil, true)
  MiniTest.expect.equality(session.state, "connecting")
  MiniTest.expect.equality(session.process, nil)
end

local function wait_unpaused()
  return helpers.wait_property(player, session, "pause", function(v)
    return v == false
  end, "unpaused after queued action", 10000)
end

T["play_from_line issued during the start probe seeks and unpauses after connect"] = function()
  start_probe_window()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local rec = { called = false, err = "__pending__" }
  player.play_from_line(bufnr, function(err)
    rec.called = true
    rec.err = err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return rec.called
    end, "play_from_line callback", 10000),
    true
  )
  MiniTest.expect.equality(rec.err, nil)
  MiniTest.expect.equality(wait_unpaused(), true)
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "time-pos", function(v)
      return type(v) == "number" and math.abs(v - 10) < 0.5
    end, "seek to second segment", 10000),
    true
  )
end

T["play_from_start issued during the start probe seeks to zero and unpauses"] = function()
  start_probe_window()
  local rec = { called = false, err = "__pending__" }
  player.play_from_start(bufnr, function(err)
    rec.called = true
    rec.err = err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return rec.called
    end, "play_from_start callback", 10000),
    true
  )
  MiniTest.expect.equality(rec.err, nil)
  MiniTest.expect.equality(wait_unpaused(), true)
end

T["toggle_loop issued during the start probe engages the loop after connect"] = function()
  start_probe_window()
  local rec = { called = false, err = "__pending__" }
  player.toggle_loop(bufnr, function(err)
    rec.called = true
    rec.err = err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return rec.called
    end, "toggle_loop callback", 10000),
    true
  )
  MiniTest.expect.equality(rec.err, nil)
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(
    helpers.wait_property(player, session, "ab-loop-a", function(v)
      return type(v) == "number"
    end, "ab-loop-a set", 10000),
    true
  )
end

return T

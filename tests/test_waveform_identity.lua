-- Peaks belong to the audio (session identity), not to the buffer
-- that started the computation: detach A and attach B to the same
-- audio while ffmpeg peaks are still computing, and B must get the
-- peaks when the computation finishes. A failed computation clears
-- peaks_started so the next ensure_peaks recomputes.

local hljod = require("hljod")
local player = require("hljod.player")
local waveform = require("hljod.waveform")

---@type string?
local fixture_dir = nil
---@type integer?
local bufnr = nil
---@type hljod.Session?
local session = nil
local orig_compute = nil
local calls = nil

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function install_stub()
  local recorded = {}
  waveform.compute_peaks = function(audio_path, on_done)
    recorded[#recorded + 1] = { audio_path = audio_path, on_done = on_done }
    return nil
  end
  return recorded
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      orig_compute = waveform.compute_peaks
      fixture_dir = helpers.fixture_dir("waveform-identity")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      local lines = {
        "[00:00.00] SPEAKER_00: one",
        "[00:10.00] SPEAKER_00: two",
      }
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile(lines, fixture_dir .. "/other.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: one", "" }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      calls = install_stub()
      hljod.setup({
        window = false,
        waveform_editor = true,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
    end,
    post_case = function()
      waveform.compute_peaks = orig_compute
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

T["peaks computing during detach A land on B attached to the same audio"] = function()
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session ~= nil, true)
  MiniTest.expect.equality(#calls, 1)
  MiniTest.expect.equality(session.peaks_started, true)

  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    return session.ipc ~= nil and session.ipc.connected
  end, "connected", 10000)

  local buf_a = bufnr
  player.detach_buffer(buf_a)
  MiniTest.expect.equality(session.bufnr, nil)

  vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/other.txt"))
  bufnr = vim.api.nvim_get_current_buf()
  local session_b = hljod.attach(bufnr, fixture_dir .. "/tone.mp3")
  MiniTest.expect.equality(session_b == session, true)
  MiniTest.expect.equality(#calls, 1)

  local fake_peaks = { 111, 222, 333 }
  calls[1].on_done(fake_peaks, 12345, nil)
  MiniTest.expect.equality(session.peaks == fake_peaks, true)
  MiniTest.expect.equality(session.peak_max, 12345)
  MiniTest.expect.equality(session.peaks_started, true)

  waveform.ensure_peaks(session)
  MiniTest.expect.equality(#calls, 1)
end

T["failed peak computation clears peaks_started and the next ensure recomputes"] = function()
  session = hljod.get_session(bufnr)
  MiniTest.expect.equality(session ~= nil, true)
  MiniTest.expect.equality(#calls, 1)

  calls[1].on_done(nil, nil, "boom")
  MiniTest.expect.equality(session.peaks_started, false)
  MiniTest.expect.equality(session.peaks, nil)

  waveform.ensure_peaks(session)
  MiniTest.expect.equality(#calls, 2)

  local fake_peaks = { 7, 8, 9 }
  calls[2].on_done(fake_peaks, 999, nil)
  MiniTest.expect.equality(session.peaks == fake_peaks, true)
  MiniTest.expect.equality(session.peak_max, 999)
  MiniTest.expect.equality(session.peaks_started, true)
end

return T

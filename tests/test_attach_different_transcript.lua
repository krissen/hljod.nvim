-- Reattaching another proofreading buffer to the same audio must use that
-- buffer's transcript paths, even when the old mpv process is still exiting.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
local real_mpv = nil
---@type string?
local original_path = nil
---@type integer?
local bufnr_a = nil
---@type integer?
local bufnr_b = nil
---@type hljod.Session?
local session = nil

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function set_path_mode(mode)
  local wrapper_dir = fixture_dir .. "/bin-" .. mode
  vim.fn.mkdir(wrapper_dir, "p")
  local wrapper = wrapper_dir .. "/mpv"
  local lines
  if mode == "slow_exit" then
    lines = {
      "#!/bin/sh",
      'if [ "$1" = "--version" ]; then exec "' .. real_mpv .. '" "$@"; fi',
      '"' .. real_mpv .. '" "$@" &',
      "pid=$!",
      "trap 'sleep 2; kill -TERM $pid 2>/dev/null' TERM",
      "wait $pid",
    }
  else
    lines = { "#!/bin/sh", 'exec "' .. real_mpv .. '" "$@"' }
  end
  vim.fn.writefile(lines, wrapper)
  vim.fn.system({ "chmod", "+x", wrapper })
  vim.env.PATH = wrapper_dir .. ":" .. original_path
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      real_mpv = vim.fn.exepath("mpv")
      if real_mpv == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      original_path = vim.env.PATH
    end,
    pre_case = function()
      fixture_dir = helpers.fixture_dir("attach-different-transcript")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      os.execute(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: a one",
        "[00:05.00] SPEAKER_00: a two",
      }, fixture_dir .. "/a_proof.txt")
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: b one",
        "[00:05.00] SPEAKER_00: b two",
      }, fixture_dir .. "/b_proof.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: a one", "" }, fixture_dir .. "/a.srt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: b one", "" }, fixture_dir .. "/b.srt")
      vim.fn.writefile({ "old a revised" }, fixture_dir .. "/a_proof.srt")
      vim.cmd("silent! %bwipeout!")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        files = {},
      })
      set_path_mode("real")
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/a_proof.txt"))
      bufnr_a = vim.api.nvim_get_current_buf()
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/b_proof.txt"))
      bufnr_b = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
    end,
    post_case = function()
      vim.env.PATH = original_path
      if bufnr_b and vim.api.nvim_buf_is_valid(bufnr_b) then
        pcall(player.detach_buffer, bufnr_b)
      end
      if bufnr_a and vim.api.nvim_buf_is_valid(bufnr_a) then
        pcall(player.detach_buffer, bufnr_a)
      end
      if session then
        pcall(wait_until, function()
          return session.job == nil
        end, "stopped", 5000)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      bufnr_a = nil
      bufnr_b = nil
      session = nil --[[@as hljod.Session?]]
    end,
    post_once = function()
      vim.env.PATH = original_path
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["detach then attach different transcript keeps transcript paths"] = function()
  local audio = fixture_dir .. "/tone.mp3"
  local a = hljod.attach(bufnr_a, audio)
  MiniTest.expect.equality(a ~= nil, true)
  MiniTest.expect.equality(hljod.start(bufnr_a), true)
  wait_until(function()
    session = hljod.get_session(bufnr_a)
    return session ~= nil and session.ipc ~= nil and session.ipc.connected
  end, "a connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  local a_revised = session.revised_srt
  local a_before = table.concat(vim.fn.readfile(a_revised), "\n")
  local a_mtime = vim.loop.fs_stat(a_revised).mtime.sec

  -- Make old mpv exit slowly so attach B happens while old process is still exiting.
  set_path_mode("slow_exit")
  player.detach_buffer(bufnr_a)
  MiniTest.expect.equality(session.job ~= nil, true)

  -- Reuse same session by attaching B to same audio before old process exits.
  local b = hljod.attach(bufnr_b, audio)
  MiniTest.expect.equality(b ~= nil, true)
  session = b
  MiniTest.expect.equality(session.job ~= nil, true) -- old process still exiting

  MiniTest.expect.equality(session.revised_srt, vim.fn.fnamemodify(fixture_dir .. "/b_proof.srt", ":p"))
  MiniTest.expect.equality(session.original_srt, vim.fn.fnamemodify(fixture_dir .. "/b.srt", ":p"))

  vim.api.nvim_set_current_buf(bufnr_b)
  vim.cmd("silent write")

  local b_revised = table.concat(vim.fn.readfile(session.revised_srt), "\n")
  local a_after = table.concat(vim.fn.readfile(a_revised), "\n")
  local a_mtime_after = vim.loop.fs_stat(a_revised).mtime.sec

  MiniTest.expect.equality(b_revised:find("b one", 1, true) ~= nil, true)
  MiniTest.expect.equality(b_revised:find("a one", 1, true) == nil, true)
  MiniTest.expect.equality(a_after, a_before)
  MiniTest.expect.equality(a_mtime_after, a_mtime)
end

return T

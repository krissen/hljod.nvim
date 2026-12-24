-- Path normalization: paths are made absolute/canonical when they enter.

local hljod = require("hljod")
local player = require("hljod.player")

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil
local old_cwd = nil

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

local function write_proof(path)
  local lines = {}
  for i = 0, 5 do
    lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
  end
  vim.fn.writefile(lines, path)
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" then
        error("mpv not found on PATH")
      end
      if vim.fn.exepath("ffmpeg") == "" then
        error("ffmpeg not found on PATH")
      end
      fixture_dir = helpers.fixture_dir("paths")
      old_cwd = vim.fn.getcwd()
      local function make_mp3(name)
        local mp3 = fixture_dir .. "/" .. name
        helpers.ensure_socket_free(mp3)
        local cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
        run_system(cmd)
        if vim.fn.filereadable(mp3) ~= 1 then
          error("ffmpeg failed: " .. name)
        end
      end
      make_mp3("tone.mp3")
      make_mp3("other.mp3")
      write_proof(fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: other 1", "" }, fixture_dir .. "/other.srt")
    end,
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
      vim.cmd.cd(vim.fn.fnameescape(fixture_dir))
      vim.cmd("silent! %bwipeout!")
      write_proof(fixture_dir .. "/tone_proof.txt")
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
    end,
    post_case = function()
      local s = session or (bufnr and hljod.get_session(bufnr))
      if s then
        pcall(function()
          player.stop(s)
        end)
        pcall(wait_until, function()
          return s.proc_dead
        end, 5000)
      end
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
      session = nil --[[@as hljod.Session?]]
      bufnr = nil
      if old_cwd then
        pcall(vim.cmd.cd, vim.fn.fnameescape(old_cwd))
      end
    end,
    post_once = function()
      if old_cwd then
        pcall(vim.cmd.cd, vim.fn.fnameescape(old_cwd))
      end
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
    end,
  },
})

T["relative attach path survives cd and restart uses the same file"] = function()
  -- Attach with a relative path while cwd is fixture_dir.
  session = hljod.attach(bufnr, "other.mp3")
  MiniTest.expect.equality(session ~= nil, true)
  local expected_audio = vim.fn.fnamemodify(fixture_dir .. "/other.mp3", ":p")
  expected_audio = (vim.uv or vim.loop).fs_realpath(expected_audio) or expected_audio
  local expected_key = vim.b[bufnr].hljod_audio_key
  MiniTest.expect.equality(session.audio, expected_audio)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_override, expected_audio)

  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  wait_until(function()
    return session.ipc and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  -- Change cwd away from fixture dir; stored paths must remain usable.
  local other_dir = vim.fn.tempname()
  vim.fn.mkdir(other_dir, "p")
  vim.cmd.cd(vim.fn.fnameescape(other_dir))

  player.stop(session)
  wait_until(function()
    return session.proc_dead
  end, "stopped", 10000)

  local started2 = hljod.start(bufnr)
  MiniTest.expect.equality(started2, true)
  session = hljod.get_session(bufnr)
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session and session.ipc and session.ipc.connected
  end, "reconnected", 10000)
  helpers.wait_ready(player, session, { pause = true })

  MiniTest.expect.equality(session.audio, expected_audio)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_key, expected_key)
  MiniTest.expect.equality(vim.b[bufnr].hljod_audio_override, expected_audio)
  local _, _, mpv_path = helpers.wait_property(player, session, "path", function(v)
    return type(v) == "string" and v ~= ""
  end, 10000)
  local mpv_real = (vim.uv or vim.loop).fs_realpath(mpv_path) or mpv_path
  MiniTest.expect.equality(mpv_real, expected_audio)

  pcall(vim.cmd.cd, vim.fn.fnameescape(old_cwd))
  vim.fn.delete(other_dir, "rf")
end

T["symlinked and real audio path resolve to the same session key"] = function()
  local link_dir = fixture_dir .. "/linkdir"
  vim.uv.fs_symlink(fixture_dir, link_dir)
  session = hljod.attach(bufnr, fixture_dir .. "/other.mp3")
  MiniTest.expect.equality(session ~= nil, true)
  local key_real = vim.b[bufnr].hljod_audio_key

  -- Detach, then attach via symlinked path; must map to same session/key.
  player.detach_buffer(bufnr)
  session = nil --[[@as hljod.Session?]]
  local session2 = hljod.attach(bufnr, link_dir .. "/other.mp3")
  MiniTest.expect.equality(session2 ~= nil, true)
  local key_link = vim.b[bufnr].hljod_audio_key
  MiniTest.expect.equality(key_link, key_real)
  MiniTest.expect.equality(session2.audio, (vim.uv or vim.loop).fs_realpath(fixture_dir .. "/other.mp3"))

  session = session2
end

return T

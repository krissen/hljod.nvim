-- Session lifecycle invariant matrix.
-- Resources: autocommands (HljodBuffer group), waveform band, overlay,
-- loop/follow extmarks, winbar. Paths: start, stop, mpv dies,
-- stop+start directly (pending restart), start after completed cleanup,
-- stop in loop mode.

local hljod = require("hljod")
local player = require("hljod.player")
local follow = require("hljod.follow")
local parser = require("hljod.parser")

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(session_, name, predicate, what, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, what, timeout_ms)
end

local fixture_dir = nil
local session = nil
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

local function mini_diff_overlay()
  local ok, mini_diff = pcall(require, "mini.diff")
  if not ok then
    return nil
  end
  local ok2, data = pcall(mini_diff.get_buf_data, bufnr)
  if ok2 and data then
    return data.overlay
  end
  return nil
end

local function loop_mark_rows()
  local rows = {}
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, follow.loop_namespace(), 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    rows[#rows + 1] = mark[2]
  end
  table.sort(rows)
  return rows
end

local function follow_mark_rows()
  local rows = {}
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, follow.namespace(), 0, -1, {})
  for _, mark in ipairs(marks) do
    rows[#rows + 1] = mark[2]
  end
  table.sort(rows)
  return rows
end

local function has_autocommands()
  local ok, autocmds = pcall(vim.api.nvim_get_autocmds, { group = "HljodBuffer" .. bufnr })
  return ok and #autocmds > 0
end

local function waveform_open()
  return session ~= nil and session.wave_win ~= nil and vim.api.nvim_win_is_valid(session.wave_win)
end

local function winbar_text()
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.api.nvim_win_is_valid(win) then
      local value = vim.api.nvim_win_get_option(win, "winbar")
      if value ~= "" then
        return value
      end
    end
  end
  return ""
end

local function seek_paused(time)
  helpers.seek_paused(player, parser, session, time)
end

local function assert_resources_clean()
  MiniTest.expect.equality(has_autocommands(), false)
  MiniTest.expect.equality(waveform_open(), false)
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(#loop_mark_rows(), 0)
  MiniTest.expect.equality(#follow_mark_rows(), 0)
  MiniTest.expect.equality(winbar_text(), "")
end

local function assert_resources_attached()
  MiniTest.expect.equality(has_autocommands(), true)
  MiniTest.expect.equality(waveform_open(), true)
  MiniTest.expect.equality(winbar_text() ~= "", true)
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      pcall(function()
        local mini_diff = require("mini.diff")
        mini_diff.setup({ source = mini_diff.gen_source.none() })
      end)
      fixture_dir = vim.fn.getcwd()
        .. "/.tmp/tests/lifecycle-"
        .. tostring(os.time())
        .. "-"
        .. tostring(vim.fn.getpid())
      vim.fn.mkdir(fixture_dir, "p")
      local mp3 = fixture_dir .. "/tone.mp3"
      local output = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=330:duration=120' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
      local lines = {}
      for i = 0, 11 do
        lines[#lines + 1] =
          string.format("[%02d:%02d.00] SPEAKER_00: segment %d", math.floor(i * 10 / 60), (i * 10) % 60, i + 1)
      end
      vim.fn.writefile(lines, fixture_dir .. "/tone_korr.txt")
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:10,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = true,
        waveform_rows = 2,
        waveform_span_rows = 1,
        waveform_time_rows = 1,
        loop_back_seconds = 10,
        loop_seconds = 20,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      local korr = fixture_dir .. "/tone_korr.txt"
      local lines = {}
      for i = 0, 11 do
        lines[#lines + 1] =
          string.format("[%02d:%02d.00] SPEAKER_00: segment %d", math.floor(i * 10 / 60), (i * 10) % 60, i + 1)
      end
      vim.fn.writefile(lines, korr)
      vim.cmd.edit(vim.fn.fnameescape(korr))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil
      local started = hljod.start(bufnr)
      MiniTest.expect.equality(started, true)
      wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end, "mpv connected", 10000)
      wait_property(session, "duration", function(v)
        return type(v) == "number" and v > 100
      end, "duration")
    end,
    post_case = function()
      if session then
        pcall(player.stop, session)
        wait_until(function()
          return session.job == nil
        end, "session stopped", 10000)
      end
      session = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      local leftover = run_system("pgrep -f 'mpv.*hljod' || true")
      MiniTest.expect.equality(vim.trim(leftover), "")
    end,
  },
})

T["start attaches resources (autocommands, waveform, winbar)"] = function()
  assert_resources_attached()
  -- overlay and loop marks are not active on a normal start; a follow
  -- mark may exist once time-pos was observed.
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(#loop_mark_rows(), 0)
end

T["stop cleans up resources"] = function()
  assert_resources_attached()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  assert_resources_clean()
end

T["mpv death cleans up resources"] = function()
  assert_resources_attached()
  local job = session.job
  vim.fn.jobstop(job)
  wait_until(function()
    return session.job == nil
  end, "mpv died", 10000)
  assert_resources_clean()
end

T["stop in loop mode cleans overlay and loop marks"] = function()
  seek_paused(40)
  local toggled = false
  player.toggle_loop(bufnr, function()
    toggled = true
  end)
  wait_until(function()
    return toggled and session.loop_on
  end, "loop on", 5000)
  wait_until(function()
    return mini_diff_overlay() == true and #loop_mark_rows() > 0
  end, "loop resources visible", 5000)

  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  assert_resources_clean()
end

T["start after completed cleanup reattaches resources"] = function()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  assert_resources_clean()

  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  local new_session = nil
  wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session.ipc ~= nil and new_session.ipc.connected
  end, "restarted", 10000)
  session = new_session
  wait_property(session, "duration", function(v)
    return type(v) == "number" and v > 100
  end, "duration")
  assert_resources_attached()
  MiniTest.expect.equality(mini_diff_overlay(), false)
end

T["pending restart (stop then start immediately) goes through full lifecycle"] = function()
  local old = session
  local old_job = old.job
  player.stop(session)
  -- Start immediately while old mpv is still exiting: this is the
  -- pending-restart path.
  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)

  local new_session = nil
  wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session ~= old and new_session.ipc ~= nil and new_session.ipc.connected
  end, "pending restart connected", 15000)
  session = new_session
  wait_until(function()
    return old.job == nil
  end, "old session exited after pending restart", 10000)
  if old_job and old_job > 0 then
    local waited = vim.fn.jobwait({ old_job }, 0)[1]
    MiniTest.expect.equality(waited ~= -1, true)
  end
  wait_property(session, "duration", function(v)
    return type(v) == "number" and v > 100
  end, "duration")

  -- Full lifecycle: waveform/winbar/autocommands present (finding 4899091350).
  assert_resources_attached()
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(#loop_mark_rows(), 0)

  -- Autocommands are bound to the NEW session, not the old one.
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "[02:10.00] SPEAKER_00: after restart" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  MiniTest.expect.equality(#new_session.segments, 13)
  MiniTest.expect.equality(#old.segments, 12)
end

return T

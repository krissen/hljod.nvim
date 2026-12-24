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
      local value = vim.api.nvim_get_option_value("winbar", { win = win })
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
      fixture_dir = helpers.fixture_dir("lifecycle")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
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
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile(
        { "1", "00:00:00,000 --> 00:00:10,000", "SPEAKER_00: segment 1", "" },
        fixture_dir .. "/tone.srt"
      )
      local mp3b = fixture_dir .. "/toneb.mp3"
      local output2 = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3b)
      )
      if vim.fn.filereadable(mp3b) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output2)
      end
      local lines2 = {}
      for i = 0, 5 do
        lines2[#lines2 + 1] = string.format("[00:%02d.00] SPEAKER_00: toneb %d", i * 5, i + 1)
      end
      vim.fn.writefile(lines2, fixture_dir .. "/toneb_proof.txt")
      vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: toneb 1", "" }, fixture_dir .. "/toneb.srt")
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
      local proof = fixture_dir .. "/tone_proof.txt"
      local lines = {}
      for i = 0, 11 do
        lines[#lines + 1] =
          string.format("[%02d:%02d.00] SPEAKER_00: segment %d", math.floor(i * 10 / 60), (i * 10) % 60, i + 1)
      end
      vim.fn.writefile(lines, proof)
      vim.cmd("silent! bwipeout! " .. vim.fn.fnameescape(proof))
      vim.cmd.edit(vim.fn.fnameescape(proof))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
      local started = hljod.start(bufnr)
      MiniTest.expect.equality(started, true)
      wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end, "mpv connected", 10000)
      helpers.wait_ready(player, session)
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
        end, "session stopped", 10000)
      end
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

T["start attaches resources (autocommands, waveform, winbar)"] = function()
  assert_resources_attached()
  -- overlay and loop marks are not active on a normal start; a follow
  -- mark may exist once time-pos was observed.
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(#loop_mark_rows(), 0)
end

T["stop keeps binding; detach cleans up resources"] = function()
  assert_resources_attached()
  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  -- Stop stops process but keeps buffer binding.
  MiniTest.expect.equality(session.bufnr, bufnr)
  MiniTest.expect.equality(has_autocommands(), true)
  MiniTest.expect.equality(winbar_text() ~= "", true)
  player.detach_buffer(bufnr)
  assert_resources_clean()
end

T["mpv death keeps binding; detach cleans up resources"] = function()
  assert_resources_attached()
  local job = session.job
  vim.fn.jobstop(job)
  wait_until(function()
    return session.job == nil
  end, "mpv died", 10000)
  -- Unexpected death keeps the binding (like stop with an error).
  MiniTest.expect.equality(session.bufnr, bufnr)
  MiniTest.expect.equality(has_autocommands(), true)
  player.detach_buffer(bufnr)
  assert_resources_clean()
end

T["stop in loop mode keeps binding; detach cleans overlay and loop marks"] = function()
  seek_paused(40)
  local toggled = false
  player.toggle_loop(bufnr, function()
    toggled = true
  end)
  wait_until(function()
    return toggled and session.loop_on
  end, "loop on", 5000)
  player.toggle_compare(bufnr)
  wait_until(function()
    return mini_diff_overlay() == true and #loop_mark_rows() > 0
  end, "loop resources visible", 5000)

  player.stop(session)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  -- Stop keeps binding; detach cleans.
  MiniTest.expect.equality(session.bufnr, bufnr)
  player.detach_buffer(bufnr)
  assert_resources_clean()
end

T["start after completed cleanup reattaches resources"] = function()
  player.detach_buffer(bufnr)
  wait_until(function()
    return session.job == nil
  end, "stopped", 10000)
  assert_resources_clean()

  local started = hljod.start(bufnr)
  MiniTest.expect.equality(started, true)
  ---@type hljod.Session?
  local new_session = nil
  wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session.ipc ~= nil and new_session.ipc.connected
  end, "restarted", 10000)
  session = new_session
  helpers.wait_ready(player, session)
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

  ---@type hljod.Session?
  local new_session = nil
  wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session.ipc ~= nil and new_session.ipc.connected
  end, "pending restart connected", 15000)
  session = new_session
  wait_until(function()
    return old.job ~= old_job
  end, "old session exited after pending restart", 10000)
  helpers.wait_ready(player, new_session)
  if old_job and old_job > 0 then
    local waited = vim.fn.jobwait({ old_job }, 0)[1]
    MiniTest.expect.equality(waited ~= -1, true)
  end

  -- Full lifecycle: waveform/winbar/autocommands present (finding 4899091350).
  assert_resources_attached()
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(#loop_mark_rows(), 0)

  -- Autocommands are bound to the session after restart (same session reused).
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "[02:10.00] SPEAKER_00: after restart" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  MiniTest.expect.equality(#player.buf_state(session, bufnr).segments, 13)
  MiniTest.expect.equality(session.bufnr, bufnr)
end

T["attach to a different audio detaches old session and stops its mpv"] = function()
  local old = session
  local old_job = old.job
  local old_pid = nil
  if old_job and old_job > 0 then
    old_pid = vim.fn.jobpid(old_job)
  end

  local new_audio = fixture_dir .. "/toneb.mp3"
  local attached = hljod.attach(bufnr, new_audio)
  MiniTest.expect.equality(attached ~= nil, true)

  local new_session = hljod.get_session(bufnr)
  MiniTest.expect.equality(new_session ~= nil, true)
  MiniTest.expect.equality(new_session ~= old, true)
  session = new_session

  -- Old session no longer owns the buffer and is stopped.
  MiniTest.expect.equality(old.bufnr, nil)
  wait_until(function()
    return old.job == nil
  end, "old session stopped after audio switch", 10000)
  if old_job and old_job > 0 then
    MiniTest.expect.equality(vim.fn.jobwait({ old_job }, 0)[1] ~= -1, true)
  end
  if old_pid then
    wait_until(function()
      local pids = helpers.mpv_pids(fixture_dir)
      return not pids:match(tostring(old_pid))
    end, "old mpv pid gone after audio switch", 10000)
  end

  -- New session owns the buffer; buffer resources are attached.
  MiniTest.expect.equality(new_session.bufnr, bufnr)
  assert_resources_attached()
end

T["closed waveform window is redrawn on reattach"] = function()
  assert_resources_attached()
  -- Ensure waveform was rendered at least once.
  wait_until(function()
    return session.wave_buf ~= nil
      and vim.api.nvim_buf_is_valid(session.wave_buf)
      and vim.api.nvim_buf_line_count(session.wave_buf) == 4
  end, "waveform rendered", 10000)

  -- Simulate user closing the waveform window.
  local old_buf = session.wave_buf
  if session.wave_win and vim.api.nvim_win_is_valid(session.wave_win) then
    vim.api.nvim_win_close(session.wave_win, true)
  end
  session.wave_win = nil
  session.wave_buf = nil
  if old_buf and vim.api.nvim_buf_is_valid(old_buf) then
    vim.api.nvim_buf_delete(old_buf, { force = true })
  end

  -- Reattach same audio (idempotent path).
  local attached = hljod.attach(bufnr)
  MiniTest.expect.equality(attached ~= nil, true)
  session = hljod.get_session(bufnr)

  MiniTest.expect.equality(session.wave_win ~= nil and vim.api.nvim_win_is_valid(session.wave_win), true)
  local lines = vim.api.nvim_buf_get_lines(session.wave_buf, 0, -1, false)
  MiniTest.expect.equality(#lines, 4)
end

T["attach twice to same audio keeps resources healthy"] = function()
  assert_resources_attached()
  local first = hljod.get_session(bufnr)
  local attached = hljod.attach(bufnr)
  MiniTest.expect.equality(attached ~= nil, true)
  local second = hljod.get_session(bufnr)
  MiniTest.expect.equality(second, first)
  session = second
  assert_resources_attached()
  MiniTest.expect.equality(session.bufnr, bufnr)
end

return T

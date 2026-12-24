-- Loop mode, cursor follow and the editor waveform window against a
-- real mpv (headless). Fixtures are generated with ffmpeg in
-- ./.tmp/tests/; every case stops its mpv.

local hljod = require("hljod")
local player = require("hljod.player")
local waveform = require("hljod.waveform")
local follow = require("hljod.follow")
local parser = require("hljod.parser")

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

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function wait_property(session_, name, predicate, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, timeout_ms)
end

local near = helpers.near

local function seek_paused(time)
  helpers.seek_paused(player, parser, session, time)
end

local function mini_diff_overlay()
  local mini_diff = package.loaded["mini.diff"]
  if not mini_diff then
    pcall(function()
      mini_diff = require("mini.diff")
    end)
  end
  if not mini_diff then
    return nil
  end
  local ok, data = pcall(mini_diff.get_buf_data, bufnr)
  if ok and data then
    return data.overlay
  end
  return nil
end

local function loop_mark_rows()
  local rows = {}
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, follow.loop_namespace(), 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    MiniTest.expect.equality(mark[4].sign_text:gsub("%s", ""), "▸")
    rows[#rows + 1] = mark[2]
  end
  table.sort(rows)
  return rows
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
      fixture_dir = helpers.fixture_dir("loop")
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
      vim.fn.writefile({
        "1",
        "00:00:00,000 --> 00:00:10,000",
        "SPEAKER_00: segment 1 (machine)",
        "",
        "2",
        "00:00:40,000 --> 00:00:50,000",
        "SPEAKER_00: segment 5 (machine)",
        "",
      }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        loop_back_seconds = 20,
        loop_seconds = 30,
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
      MiniTest.expect.equality(hljod.start(bufnr), true)
      local connected = wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end)
      if not connected then
        error(
          "mpv session did not connect: " .. tostring(session and session.process and session.process.connect_error)
        )
      end
      helpers.wait_ready(player, session, { pause = true })
    end,
    post_case = function()
      if session then
        pcall(function()
          player.stop(session)
        end)
        wait_until(function()
          return session.proc_dead
        end, 5000)
      end
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.cmd --[[@as function]], "bwipeout! " .. bufnr)
      end
      session = nil --[[@as hljod.Session?]]
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
      MiniTest.expect.equality(vim.fn.getftype(player.socket_path_for(fixture_dir .. "/tone.mp3")), "")
    end,
  },
})

T["loop toggle sets ab bounds, seeks back N and lands cursor on heard line"] = function()
  seek_paused(47)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end),
    true
  )
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(near(session.loop_a, 27, 0.6), true)
  MiniTest.expect.equality(near(session.loop_b, 57, 0.6), true)
  MiniTest.expect.equality(
    wait_property(session, "ab-loop-a", function(data)
      return near(data, 27, 0.6)
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property(session, "ab-loop-b", function(data)
      return near(data, 57, 0.6)
    end),
    true
  )
  local cursor = vim.api.nvim_win_get_cursor(0)
  MiniTest.expect.equality(cursor[1], 5)
  local bstate = player.buf_state(session, bufnr)
  MiniTest.expect.equality(cursor[2], bstate.segments[5].text_col0)
  -- Loop mode no longer turns the compare overlay on.
  MiniTest.expect.equality(mini_diff_overlay() == true, false)
  MiniTest.expect.equality(loop_mark_rows(), { 2, 3, 4, 5 })
  local winbar = vim.api.nvim_get_option_value("winbar", { win = 0 })
  MiniTest.expect.equality(winbar:find("LOOP 00:27–00:57", 1, true) ~= nil, true)
  MiniTest.expect.equality(winbar:find("100%", 1, true) ~= nil, true)

  local off_done = false
  player.toggle_loop(bufnr, function()
    off_done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return off_done
    end),
    true
  )
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(loop_mark_rows(), {})
  MiniTest.expect.equality(vim.api.nvim_get_option_value("winbar", { win = 0 }):find("LISTEN", 1, true) ~= nil, true)
end

T["loop entry uses the fresh time-pos, not the last observed one"] = function()
  seek_paused(47)
  session.last_time_pos = 5 -- falsified observer value; must be ignored
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 27, 0.6), true)
  MiniTest.expect.equality(near(session.loop_b, 57, 0.6), true)
end

T["loop exit clears bounds and preserves position and pause"] = function()
  seek_paused(47)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return (session.last_time_pos or 0) >= 33
    end),
    true
  )
  player.set_pause(session, true)
  vim.wait(300, function()
    return false
  end, 25)
  local pos_before = session.last_time_pos
  local off_done = false
  player.toggle_loop(bufnr, function()
    off_done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return off_done
    end),
    true
  )
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(
    wait_property(session, "ab-loop-a", function(data)
      return data == "no"
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property(session, "ab-loop-b", function(data)
      return data == "no"
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property(session, "pause", function(data)
      return data == true
    end),
    true
  )
  local pos_after = nil
  local pos_done = false
  player.get_property(session, "time-pos", function(_, data)
    pos_after = data
    pos_done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return pos_done
    end),
    true
  )
  MiniTest.expect.equality(
    type(pos_after) == "number" and pos_after >= pos_before - 0.5 and pos_after < pos_before + 3,
    true
  )
end

T["cursor follow is suspended while looping"] = function()
  MiniTest.expect.equality(player.toggle_follow(bufnr), true)
  seek_paused(47)
  MiniTest.expect.equality(
    wait_until(function()
      return vim.api.nvim_win_get_cursor(0)[1] == 5
    end, 5000),
    true
  )
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  -- Entry seeked back to 27 and plays; park the cursor on line 1 and
  -- watch the heard line cross into line 4 (30 s) a few seconds later.
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  MiniTest.expect.equality(
    wait_until(function()
      return (player.buf_state(session, bufnr) or {}).current_lnum == 4
    end),
    true
  )
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 1)
  player.toggle_follow(bufnr)
end

T["loop entry and shift clamp at the end of the file"] = function()
  seek_paused(115)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  MiniTest.expect.equality(near(session.loop_a, 95, 0.6), true)
  MiniTest.expect.equality(session.loop_b, 120)
  local shifted = false
  player.shift_loop(bufnr, 1, function()
    shifted = true
  end)
  wait_until(function()
    return shifted
  end)
  MiniTest.expect.equality(near(session.loop_a, 95, 0.6), true)
  MiniTest.expect.equality(session.loop_b, 120)
end

T["loop toggle near start clamps the span at zero"] = function()
  seek_paused(5)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 0, 0.01), true)
  MiniTest.expect.equality(near(session.loop_b, 30, 0.01), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 1)
end

T["loop shift moves bounds and cursor; shift while off is a no-op"] = function()
  seek_paused(50)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  MiniTest.expect.equality(near(session.loop_a, 30, 0.6), true)

  local shifted = false
  player.shift_loop(bufnr, 1, function()
    shifted = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return shifted
    end),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 60, 0.6), true)
  MiniTest.expect.equality(near(session.loop_b, 90, 0.6), true)
  MiniTest.expect.equality(loop_mark_rows(), { 6, 7, 8 })
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 7)
  -- D9: turning the overlay off by hand must survive a shift.
  local mini_diff = package.loaded["mini.diff"]
  MiniTest.expect.equality(player.toggle_compare(bufnr), true)
  MiniTest.expect.equality(mini_diff_overlay(), true)
  mini_diff.toggle_overlay(bufnr)
  MiniTest.expect.equality(mini_diff_overlay(), false)

  shifted = false
  player.shift_loop(bufnr, -1, function()
    shifted = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return shifted
    end),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 30, 0.6), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 4)
  MiniTest.expect.equality(mini_diff_overlay(), false)

  local off_done = false
  player.toggle_loop(bufnr, function()
    off_done = true
  end)
  wait_until(function()
    return off_done
  end)
  local err_seen = nil
  player.shift_loop(bufnr, 1, function(err)
    err_seen = err
  end)
  -- Precondition failures report on a later tick, never synchronously.
  MiniTest.expect.equality(err_seen, nil)
  wait_until(function()
    return err_seen ~= nil
  end)
  MiniTest.expect.equality(err_seen, "loop off")
  MiniTest.expect.equality(session.loop_on, false)
end

T["follow marks the heard line and only moves the cursor when enabled"] = function()
  seek_paused(25)
  MiniTest.expect.equality((player.buf_state(session, bufnr) or {}).current_lnum, 3)
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, follow.namespace(), 0, -1, {})
  MiniTest.expect.equality(#marks, 1)
  MiniTest.expect.equality(marks[1][2], 2) -- 0-based row 2 == line 3

  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  seek_paused(35)
  MiniTest.expect.equality((player.buf_state(session, bufnr) or {}).current_lnum, 4)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 1)

  MiniTest.expect.equality(player.toggle_follow(bufnr), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 4)

  seek_paused(65)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 7)

  MiniTest.expect.equality(player.toggle_follow(bufnr), false)
  seek_paused(75)
  MiniTest.expect.equality((player.buf_state(session, bufnr) or {}).current_lnum, 8)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 7)
end

T["waveform window opens with configured band height and renders"] = function()
  hljod.setup({
    window = false,
    waveform_editor = true,
    waveform_rows = 1,
    waveform_span_rows = 1,
    waveform_time_rows = 0,
    mpv_args_extra = { "--ao=null", "--vo=null" },
  })
  waveform.ensure_peaks(session)
  MiniTest.expect.equality(
    wait_until(function()
      return session.peaks ~= nil
    end),
    true
  )
  MiniTest.expect.equality(#session.peaks, 1200)
  MiniTest.expect.equality(waveform.open(session), true)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(session.wave_win), true)
  MiniTest.expect.equality(vim.api.nvim_win_get_height(session.wave_win), 2)
  local lines = vim.api.nvim_buf_get_lines(session.wave_buf, 0, -1, false)
  MiniTest.expect.equality(#lines, 2)
  MiniTest.expect.equality(#lines[1] > 0, true)

  -- A2: extmark columns must be BYTE columns, not character columns.
  -- With loop on at 20-30 s and position at 30 s, read the marks back
  -- from the band buffer and compare against vim.str_byteindex (the
  -- independent C implementation) applied to the rendered lines.
  session.last_time_pos = 30
  session.loop_on = true
  session.loop_a = 20
  session.loop_b = 30
  session.wave_last_col = nil
  session.wave_last_loop_a = nil
  waveform.update(session)
  local width = vim.api.nvim_win_get_width(session.wave_win)
  local pos_char = waveform.column_for_time(30, session.wave_view_start, session.wave_view_seconds, width)
  local a_char = waveform.column_for_time(20, session.wave_view_start, session.wave_view_seconds, width)
  local b_char = waveform.column_for_time(30, session.wave_view_start, session.wave_view_seconds, width)
  local band_lines = vim.api.nvim_buf_get_lines(session.wave_buf, 0, -1, false)
  local marks = vim.api.nvim_buf_get_extmarks(session.wave_buf, waveform.namespace(), 0, -1, { details = true })
  local pos_marks, loop_marks = {}, {}
  for _, mark in ipairs(marks) do
    local details = mark[4]
    if
      details.end_col - mark[3]
      == vim.str_byteindex(band_lines[mark[2] + 1], "utf-32", pos_char + 1)
        - vim.str_byteindex(band_lines[mark[2] + 1], "utf-32", pos_char)
    then
      pos_marks[#pos_marks + 1] = mark
    end
    if
      mark[3] == vim.str_byteindex(band_lines[mark[2] + 1], "utf-32", a_char)
      and details.end_col == vim.str_byteindex(band_lines[mark[2] + 1], "utf-32", b_char)
    then
      loop_marks[#loop_marks + 1] = mark
    end
  end
  MiniTest.expect.equality(#pos_marks >= 1, true)
  MiniTest.expect.equality(pos_marks[1][3], vim.str_byteindex(band_lines[pos_marks[1][2] + 1], "utf-32", pos_char))
  MiniTest.expect.equality(#loop_marks >= 2, true)
  waveform.close(session)
  MiniTest.expect.equality(session.wave_win, nil)
end

T["continuation lines are marked together with their segment"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "SPEAKER_01: Ja." })
  player.rebuild_table(session, bufnr) -- as the TextChanged handler does
  seek_paused(5)
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, follow.namespace(), 0, -1, {})
  MiniTest.expect.equality(#marks, 2)
  MiniTest.expect.equality(marks[1][2], 0)
  MiniTest.expect.equality(marks[2][2], 1)
  -- Loop marks cover the continuation line too (loop namespace).
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end),
    true
  )
  MiniTest.expect.equality(loop_mark_rows(), { 0, 1, 2, 3 })
  local off = false
  player.toggle_loop(bufnr, function()
    off = true
  end)
  wait_until(function()
    return off
  end)
end

T["rebuilding the time table never moves the cursor"] = function()
  MiniTest.expect.equality(player.toggle_follow(bufnr), true)
  seek_paused(25)
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0)[1], 3)
  vim.api.nvim_win_set_cursor(0, { 6, 12 })
  local line2 = vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1]
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { (line2:gsub("segment 2", "segment two")) })
  player.rebuild_table(session, bufnr) -- the TextChanged handler body
  MiniTest.expect.equality(vim.api.nvim_win_get_cursor(0), { 6, 12 })
  MiniTest.expect.equality((player.buf_state(session, bufnr) or {}).current_lnum, 3)
  player.toggle_follow(bufnr)
end

T["loop marks from the first line when the span starts before it"] = function()
  local buf = vim.api.nvim_create_buf(false, true)
  local lines = {
    "[00:03.50] SPEAKER_00: late first",
    "[00:10.00] SPEAKER_00: second",
    "[00:20.00] SPEAKER_01: third",
    "[00:40.00] SPEAKER_01: fourth",
  }
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local segments = parser.parse_lines(lines)
  local fake_session = {
    bufnr = buf,
    segments = segments,
    time_table = parser.build_time_table(segments),
    lines = lines,
    loop_on = true,
    loop_a = 0,
    loop_b = 30,
  }
  follow.apply_loop_range(fake_session)
  local rows = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, follow.loop_namespace(), 0, -1, {})) do
    rows[#rows + 1] = mark[2]
  end
  MiniTest.expect.equality(rows, { 0, 1, 2 })
  vim.cmd("bwipeout! " .. buf)
end

T["loop exit from playing stays playing"] = function()
  seek_paused(47)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return (session.last_time_pos or 0) >= 33
    end),
    true
  )
  local off_done = false
  player.toggle_loop(bufnr, function()
    off_done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return off_done
    end),
    true
  )
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(
    wait_property(session, "pause", function(data)
      return data == false
    end),
    true
  )
  player.set_pause(session, true)
end

T["loop_mark modes sign/line/both/none"] = function()
  local config = require("hljod.config")
  local buf = vim.api.nvim_create_buf(false, true)
  local lines = {
    "[00:03.50] SPEAKER_00: late first",
    "[00:10.00] SPEAKER_00: second",
    "[00:20.00] SPEAKER_01: third",
    "[00:40.00] SPEAKER_01: fourth",
  }
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local segments = parser.parse_lines(lines)
  local fake_session = {
    bufnr = buf,
    segments = segments,
    time_table = parser.build_time_table(segments),
    lines = lines,
    loop_on = true,
    loop_a = 0,
    loop_b = 30,
  }
  local function marks()
    return vim.api.nvim_buf_get_extmarks(buf, follow.loop_namespace(), 0, -1, { details = true })
  end
  config.setup({ loop_mark = "sign" })
  follow.apply_loop_range(fake_session)
  local sign_marks = marks()
  MiniTest.expect.equality(#sign_marks, 3)
  for _, mark in ipairs(sign_marks) do
    MiniTest.expect.equality((mark[4].sign_text or ""):gsub("%s", ""), "▸")
    MiniTest.expect.equality(mark[4].hl_group, nil)
    MiniTest.expect.equality(mark[4].priority, 150)
  end
  config.setup({ loop_mark = "line" })
  follow.apply_loop_range(fake_session)
  local line_marks = marks()
  MiniTest.expect.equality(#line_marks, 3)
  for _, mark in ipairs(line_marks) do
    MiniTest.expect.equality(mark[4].hl_group, config.current.loop_range_hl)
    MiniTest.expect.equality(mark[4].sign_text, nil)
    MiniTest.expect.equality(mark[4].priority ~= 150, true)
  end
  config.setup({ loop_mark = "both" })
  follow.apply_loop_range(fake_session)
  MiniTest.expect.equality(#marks(), 3)
  MiniTest.expect.equality(marks()[1][4].hl_group, config.current.loop_range_hl)
  MiniTest.expect.equality(marks()[1][4].priority, 150)
  config.setup({ loop_mark = "none" })
  follow.apply_loop_range(fake_session)
  MiniTest.expect.equality(#marks(), 0)
  vim.cmd("bwipeout! " .. buf)
end

T["action notifications carry title and replaceable id, toggleable"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg, level, opts)
    messages[#messages + 1] = { msg = msg, level = level, opts = opts }
  end
  local done = false
  player.set_speed_percent(session, 70, function()
    done = true
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end),
    true
  )
  vim.notify = original_notify
  ---@type table?
  local found = nil
  for _, entry in ipairs(messages) do
    if entry.msg == "Speed 70%" then
      found = entry
    end
  end
  MiniTest.expect.equality(found ~= nil, true)
  MiniTest.expect.equality(found.opts.title, "hljod")
  MiniTest.expect.equality(found.opts.id, "hljod-speed")

  local config = require("hljod.config")
  config.current.notify = false
  messages = {}
  vim.notify = function(msg, level, opts)
    messages[#messages + 1] = { msg = msg, level = level, opts = opts }
  end
  local done2 = false
  player.set_speed_percent(session, 140, function()
    done2 = true
  end)
  wait_until(function()
    return done2
  end)
  vim.notify = original_notify
  config.current.notify = true
  MiniTest.expect.equality(#messages, 0)
end

return T

-- Visual-mode range actions (play once / loop over the selected lines) and
-- the compare toggle key, against a real mpv (headless). The proofreading
-- fixture has a segment every 2 s and one untimestamped continuation line,
-- so a selection can start or end on a line that belongs to the segment
-- above it.
--
-- Lines: 1 [00:00] s1, 2 [00:02] s2, 3 continuation of s2, 4 [00:04] s3,
-- ... line k+1 is segment k for k >= 3; segment 12 starts at 00:22 (line
-- 13). The tone lasts 60 s, so the last segment ends at the duration.

local hljod = require("hljod")
local keys = require("hljod.keys")
local player = require("hljod.player")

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
local near = helpers.near

local function wait_property(name, predicate, timeout_ms)
  return helpers.wait_property(player, session, name, predicate, timeout_ms)
end

--- Like wait_property, but pumps the loop with a plain vim.wait so the
--- scheduled time-pos observer callbacks run (they are what pauses a play
--- range; a vim.wait with a condition callback does not run them).
local function poll_property(name, predicate, timeout_ms)
  local deadline = vim.uv.now() + (timeout_ms or 10000)
  local last = nil
  while vim.uv.now() < deadline do
    local called = false
    player.get_property(session, name, function(_, data)
      called, last = true, data
    end)
    vim.wait(150)
    if called and predicate(last) then
      return true
    end
  end
  error("timed out polling " .. name .. ", last " .. vim.inspect(last), 2)
end

local function mini_diff_overlay()
  local mini_diff = package.loaded["mini.diff"]
  if not mini_diff then
    return nil
  end
  local ok, data = pcall(mini_diff.get_buf_data, bufnr)
  if ok and data then
    return data.overlay
  end
  return nil
end

--- Run an async action and wait for its callback; returns the error.
local function run(action)
  local done, result = false, nil
  action(function(err)
    done, result = true, err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return done
    end, "action callback"),
    true
  )
  return result
end

--- Start mpv through the plugin and wait until it is ready, paused.
local function start_ready()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.ipc ~= nil and session.ipc.connected
    end, "mpv connected"),
    true
  )
  helpers.wait_ready(player, session, { pause = true })
end

--- Wait until mpv (started by an action from idle) is connected.
local function wait_started()
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.last_time_pos ~= nil
    end, "mpv started by the action"),
    true
  )
end

--- Press a mapping in visual mode over lines first..last.
local function press_visual(lhs, first, last)
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "nx", false)
  vim.api.nvim_win_set_cursor(0, { first, 0 })
  local keystroke = "V" .. (last > first and (last - first) .. "j" or "") .. lhs
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keystroke, true, false, true), "x", false)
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
      fixture_dir = helpers.fixture_dir("visual-range")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local output = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=330:duration=60' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
      local lines = {}
      for i = 0, 11 do
        lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 2, i + 1)
        if i == 1 then
          lines[#lines + 1] = "continuation of segment 2"
        end
      end
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.writefile({
        "1",
        "00:00:00,000 --> 00:00:02,000",
        "SPEAKER_00: segment 1 (machine)",
        "",
      }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = hljod.attach(bufnr)
      MiniTest.expect.equality(session ~= nil, true)
      MiniTest.expect.equality(session.state, "idle")
    end,
    post_case = function()
      pcall(vim.api.nvim_feedkeys, vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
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

T["visual keys: only the visual actions are mapped in x mode"] = function()
  local expected = vim.tbl_keys(keys.visual_actions)
  table.sort(expected)
  MiniTest.expect.equality(expected, {
    "annotate_bookmark",
    "annotate_comment",
    "annotate_tag",
    "loop_toggle",
    "play_from_line",
  })
  local effective = keys.effective()
  for action in pairs(keys.suffixes) do
    local map = vim.fn.maparg(effective[action], "x", false, true)
    local mapped = type(map.callback) == "function"
    MiniTest.expect.equality(mapped, keys.visual_actions[action] == true, { fail_reason = action .. " in x mode" })
  end
end

T["visual loop key loops the selected span, from the first segment to the end of the last"] = function()
  start_ready()
  -- Lines 4..5 are segments 3 and 4: 4 s to 8 s (segment 5 starts at 8).
  press_visual(keys.effective().loop_toggle, 4, 5)
  MiniTest.expect.equality(
    wait_until(function()
      return session.loop_on
    end, "loop engaged"),
    true
  )
  MiniTest.expect.equality(
    wait_property("pause", function(v)
      return v == false
    end),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 4, 0.01), true)
  MiniTest.expect.equality(near(session.loop_b, 8, 0.01), true)
  MiniTest.expect.equality(
    wait_property("ab-loop-a", function(v)
      return near(v, 4, 0.01)
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property("ab-loop-b", function(v)
      return near(v, 8, 0.01)
    end),
    true
  )
  MiniTest.expect.equality(vim.fn.mode(), "n")
  local winbar = vim.api.nvim_get_option_value("winbar", { win = 0 })
  MiniTest.expect.equality(winbar:find("LOOP 00:04–00:08", 1, true) ~= nil, true)
end

T["a continuation line belongs to the segment above it"] = function()
  start_ready()
  -- Line 3 is the continuation of segment 2 (2 s to 4 s).
  MiniTest.expect.equality(
    run(function(cb)
      player.loop_range(bufnr, 3, 3, cb)
    end),
    nil
  )
  MiniTest.expect.equality(near(session.loop_a, 2, 0.01), true)
  MiniTest.expect.equality(near(session.loop_b, 4, 0.01), true)
end

T["the last segment ends at the duration"] = function()
  start_ready()
  MiniTest.expect.equality(
    run(function(cb)
      player.loop_range(bufnr, 13, 13, cb)
    end),
    nil
  )
  MiniTest.expect.equality(near(session.loop_a, 22, 0.01), true)
  MiniTest.expect.equality(near(session.loop_b, 60, 0.1), true)
end

T["a selection replaces the bounds of a loop that is already on"] = function()
  start_ready()
  player.set_pause(session, true)
  MiniTest.expect.equality(
    run(function(cb)
      player.toggle_loop(bufnr, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(
    run(function(cb)
      player.loop_range(bufnr, 6, 7, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(near(session.loop_a, 8, 0.01), true)
  MiniTest.expect.equality(near(session.loop_b, 12, 0.01), true)
  MiniTest.expect.equality(
    wait_property("ab-loop-a", function(v)
      return near(v, 8, 0.01)
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property("ab-loop-b", function(v)
      return near(v, 12, 0.01)
    end),
    true
  )
  -- The normal-mode key still turns the loop off.
  MiniTest.expect.equality(
    run(function(cb)
      player.toggle_loop(bufnr, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, false)
end

T["visual play key plays the span once and pauses at its end"] = function()
  start_ready()
  -- Lines 4..4 is segment 3: 4 s to 6 s.
  press_visual(keys.effective().play_from_line, 4, 4)
  MiniTest.expect.equality(vim.fn.mode(), "n")
  MiniTest.expect.equality(
    poll_property("pause", function(v)
      return v == false
    end),
    true
  )
  MiniTest.expect.equality(
    poll_property("pause", function(v)
      return v == true
    end, 8000),
    true
  )
  MiniTest.expect.equality(session.play_until, nil)
  MiniTest.expect.equality(
    poll_property("time-pos", function(v)
      return type(v) == "number" and v >= 5.95 and v < 6.6
    end),
    true
  )
end

T["any other position or pause action clears the play-once boundary"] = function()
  start_ready()
  MiniTest.expect.equality(
    run(function(cb)
      player.play_range(bufnr, 2, 2, cb)
    end),
    nil
  )
  MiniTest.expect.equality(type(session.play_until), "table")
  player.seek_relative(session, 1)
  MiniTest.expect.equality(session.play_until, nil)
  MiniTest.expect.equality(
    run(function(cb)
      player.play_range(bufnr, 2, 2, cb)
    end),
    nil
  )
  MiniTest.expect.equality(type(session.play_until), "table")
  player.toggle_pause(session)
  MiniTest.expect.equality(session.play_until, nil)
end

T["play range turns an active loop off"] = function()
  start_ready()
  MiniTest.expect.equality(
    run(function(cb)
      player.loop_range(bufnr, 4, 5, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(
    run(function(cb)
      player.play_range(bufnr, 4, 5, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, false)
  MiniTest.expect.equality(
    wait_property("ab-loop-a", function(v)
      return v == false or v == "no" or v == vim.NIL
    end),
    true
  )
end

T["idle: loop range starts mpv and loops the span"] = function()
  MiniTest.expect.equality(session.state, "idle")
  local err = run(function(cb)
    player.loop_range(bufnr, 6, 7, cb)
  end)
  MiniTest.expect.equality(err, nil)
  wait_started()
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(
    wait_property("ab-loop-a", function(v)
      return near(v, 8, 0.01)
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property("ab-loop-b", function(v)
      return near(v, 12, 0.01)
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property("pause", function(v)
      return v == false
    end),
    true
  )
end

T["idle: play range starts mpv, plays the span and pauses at its end"] = function()
  MiniTest.expect.equality(session.state, "idle")
  local err = run(function(cb)
    player.play_range(bufnr, 2, 3, cb)
  end)
  MiniTest.expect.equality(err, nil)
  wait_started()
  MiniTest.expect.equality(
    poll_property("pause", function(v)
      return v == true
    end, 8000),
    true
  )
  MiniTest.expect.equality(
    poll_property("time-pos", function(v)
      return type(v) == "number" and v >= 3.95 and v < 4.6
    end),
    true
  )
end

T["idle: a seek during the duration wait is not overwritten by the range"] = function()
  MiniTest.expect.equality(session.state, "idle")
  local result = { calls = 0 }
  -- The last segment needs the duration, which is fetched after connect.
  player.play_range(bufnr, 13, 13, function(err)
    result.calls = result.calls + 1
    result.err = err
  end)
  player.seek_absolute(session, 40)
  MiniTest.expect.equality(
    wait_until(function()
      return result.calls >= 1
    end, "range callback"),
    true
  )
  vim.wait(300)
  MiniTest.expect.equality(result.calls, 1)
  MiniTest.expect.equality(result.err, player.SUPERSEDED_ERR)
  MiniTest.expect.equality(
    wait_property("time-pos", function(v)
      return near(v, 40, 0.5)
    end),
    true
  )
  MiniTest.expect.equality(session.play_until, nil)
end

T["right after stop: a range keeps the span chosen when the key was pressed"] = function()
  start_ready()
  player.stop(session)
  local first, second = { calls = 0 }, { calls = 0 }
  player.play_range(bufnr, 2, 2, function(err)
    first.calls, first.err = first.calls + 1, err
  end)
  player.loop_range(bufnr, 4, 4, function(err)
    second.calls, second.err = second.calls + 1, err
  end)
  -- The text changes while the old mpv is still exiting.
  vim.api.nvim_buf_set_lines(bufnr, 3, 4, false, { "[00:40.00] SPEAKER_00: moved" })
  MiniTest.expect.equality(
    wait_until(function()
      session = hljod.get_session(bufnr)
      return session ~= nil and session.state == "connected" and session.loop_on == true
    end, "restarted with the loop"),
    true
  )
  MiniTest.expect.equality(near(session.loop_a, 4, 0.01), true)
  MiniTest.expect.equality(session.loop_b, 6)
  MiniTest.expect.equality(first.calls, 1)
  MiniTest.expect.equality(first.err, player.SUPERSEDED_ERR)
  wait_until(function()
    return second.calls >= 1
  end, "second callback")
  MiniTest.expect.equality(second.err, nil)
end

T["range without a segment reports no segment"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "orphan line before the first timestamp" })
  local original_notify = vim.notify
  vim.notify = function() end
  local err = run(function(cb)
    player.loop_range(bufnr, 1, 1, cb)
  end)
  vim.notify = original_notify
  MiniTest.expect.equality(err, "no segment")
  MiniTest.expect.equality(session.state, "idle")
end

T["compare key turns the overlay on and off, independent of loop"] = function()
  start_ready()
  MiniTest.expect.equality(mini_diff_overlay() == true, false)
  local map = vim.fn.maparg(keys.effective().compare_toggle, "n", false, true)
  MiniTest.expect.equality(type(map.callback), "function")
  map.callback()
  MiniTest.expect.equality(mini_diff_overlay(), true)
  MiniTest.expect.equality(session.compare_on, true)
  MiniTest.expect.equality(vim.api.nvim_get_option_value("winbar", { win = 0 }):find("COMPARE", 1, true) ~= nil, true)
  -- Loop on and off leaves the overlay alone.
  MiniTest.expect.equality(
    run(function(cb)
      player.toggle_loop(bufnr, cb)
    end),
    nil
  )
  MiniTest.expect.equality(mini_diff_overlay(), true)
  MiniTest.expect.equality(
    run(function(cb)
      player.toggle_loop(bufnr, cb)
    end),
    nil
  )
  MiniTest.expect.equality(mini_diff_overlay(), true)
  map.callback()
  MiniTest.expect.equality(mini_diff_overlay(), false)
  MiniTest.expect.equality(session.compare_on, false)
  MiniTest.expect.equality(vim.api.nvim_get_option_value("winbar", { win = 0 }):find("COMPARE", 1, true) == nil, true)
end

T["loop alone does not turn the compare overlay on"] = function()
  start_ready()
  MiniTest.expect.equality(
    run(function(cb)
      player.toggle_loop(bufnr, cb)
    end),
    nil
  )
  MiniTest.expect.equality(session.loop_on, true)
  MiniTest.expect.equality(mini_diff_overlay() == true, false)
  MiniTest.expect.equality(session.compare_on == true, false)
end

T["compare toggle works without mpv and the user command exists"] = function()
  MiniTest.expect.equality(session.state, "idle")
  vim.cmd("HljodCompareToggle")
  MiniTest.expect.equality(mini_diff_overlay(), true)
  vim.cmd("HljodCompareToggle")
  MiniTest.expect.equality(mini_diff_overlay(), false)
end

T["compare survives stop, restart through a play key and mpv death"] = function()
  start_ready()
  MiniTest.expect.equality(player.toggle_compare(bufnr), true)
  MiniTest.expect.equality(mini_diff_overlay(), true)
  player.stop(session)
  wait_until(function()
    return session.proc_dead
  end, "stopped")
  MiniTest.expect.equality(mini_diff_overlay(), true)
  MiniTest.expect.equality(session.compare_on, true)
  -- Restart through a play key.
  run(function(cb)
    player.play_from_start(bufnr, cb)
  end)
  wait_started()
  MiniTest.expect.equality(mini_diff_overlay(), true)
  -- Crash.
  local original_notify = vim.notify
  vim.notify = function() end
  os.execute("kill -9 " .. vim.fn.jobpid(session.job))
  wait_until(function()
    return session.state == "dead" and session.proc_dead
  end, "mpv died")
  vim.notify = original_notify
  MiniTest.expect.equality(mini_diff_overlay(), true)
  MiniTest.expect.equality(vim.api.nvim_get_option_value("winbar", { win = 0 }):find("COMPARE", 1, true) ~= nil, true)
  -- Detach still turns it off.
  player.detach_buffer(bufnr)
  MiniTest.expect.equality(mini_diff_overlay() == true, false)
end

T["compare refreshes the reference when an edit rebuilds the segment table"] = function()
  local mini_diff = require("mini.diff")
  local function line1_hunks()
    local data = mini_diff.get_buf_data(bufnr)
    local n = 0
    for _, hunk in ipairs(data.hunks) do
      if hunk.buf_start <= 1 and hunk.buf_start + math.max(hunk.buf_count, 1) > 1 then
        n = n + 1
      end
    end
    return n
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.00] SPEAKER_00: segment 1 (machine)" })
  player.rebuild_table(session, bufnr)
  MiniTest.expect.equality(player.toggle_compare(bufnr), true)
  vim.wait(400)
  MiniTest.expect.equality(line1_hunks(), 0)
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.01] SPEAKER_00: segment 1 (machine)" })
  player.rebuild_table(session, bufnr)
  vim.wait(500)
  MiniTest.expect.equality(line1_hunks(), 0)
end

--- Spans written to the coverage sidecar so far.
local function coverage_spans_written()
  local out = {}
  if vim.fn.filereadable(session.coverage_path) ~= 1 then
    return out
  end
  for _, line in ipairs(vim.fn.readfile(session.coverage_path)) do
    out[#out + 1] = vim.json.decode(line)
  end
  return out
end

T["a played range is logged as listened, mode play"] = function()
  start_ready()
  vim.fn.delete(session.coverage_path)
  MiniTest.expect.equality(
    run(function(cb)
      player.play_range(bufnr, 4, 4, cb)
    end),
    nil
  )
  poll_property("pause", function(v)
    return v == true
  end, 8000)
  vim.wait(300)
  local found = false
  for _, span in ipairs(coverage_spans_written()) do
    if near(span.start, 4, 0.3) and near(span["end"], 6, 0.5) and span.mode == "play" then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
end

T["a looped range is logged as listened, mode loop"] = function()
  start_ready()
  vim.fn.delete(session.coverage_path)
  MiniTest.expect.equality(
    run(function(cb)
      player.loop_range(bufnr, 4, 4, cb)
    end),
    nil
  )
  poll_property("time-pos", function(v)
    return type(v) == "number" and v > 5.2
  end, 8000)
  player.set_pause(session, true)
  vim.wait(500)
  local found = false
  for _, span in ipairs(coverage_spans_written()) do
    if span.mode == "loop" and span.start >= 3.7 and span["end"] <= 6.3 and span["end"] - span.start > 0.8 then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
end

T["diff_overlay = false keeps compare off"] = function()
  hljod.setup({
    window = false,
    waveform_editor = false,
    mpv_args_extra = { "--ao=null", "--vo=null" },
    diff_overlay = false,
  })
  local original_notify = vim.notify
  vim.notify = function() end
  local state = player.toggle_compare(bufnr)
  vim.notify = original_notify
  MiniTest.expect.equality(state, false)
  MiniTest.expect.equality(mini_diff_overlay() == true, false)
  MiniTest.expect.equality(session.compare_on == true, false)
end

return T

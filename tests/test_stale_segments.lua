-- User actions that map the cursor or a time to a segment must see the
-- buffer as it is NOW, not as of the last TextChanged: a macro or a Lua
-- callback can edit the buffer and call an action before TextChanged
-- fires. Every cell edits the buffer, with TextChanged ignored (what a
-- macro looks like to the plugin), then calls the action directly and
-- asserts the segment/line it picked and that nothing errored.
--
-- Callsite table (who reads session.segments / session.time_table, or
-- parses the buffer, on a user action):
--   goto_unreviewed    reads session.segments       fixed: refreshes first
--   toggle_follow      reads session.time_table     fixed: refreshes first
--   shift_loop         reads session.time_table     fixed: refreshes first
--   toggle_loop        reads session.time_table in  fixed: refreshes where
--                      the async time-pos callback  it reads the table
--   play_from_line     parses the buffer itself     refreshes already
--   play_range         plan_range parses the buffer refreshes already
--   loop_range         plan_range parses the buffer refreshes already
--   annotate capture   layout_of parses the buffer  refreshes already
--   annotate edit/del  layout_of parses the buffer  refreshes already
--   follow.lua         mpv time-pos events, not a user action; clamps the
--                      line, and a rebuild there is forbidden (D1: a text
--                      change must not move the cursor)

local hljod = require("hljod")
local player = require("hljod.player")
local parser = require("hljod.parser")

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil
local real_ei = vim.o.eventignore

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
local eq = MiniTest.expect.equality

local function seek_paused(time)
  helpers.seek_paused(player, parser, session, time)
end

--- Insert an unstamped line at the top, with no TextChanged. Every
--- segment moves down one line; the stale table still has the old lnums.
local function insert_header()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "header without a stamp" })
end

--- Same tick: assert the session still holds the pre-edit table, so the
--- cell really tests staleness.
local function assert_stale()
  eq(session.segments[1].lnum, 1)
end

local function call_ok(fn)
  local ok, err = pcall(fn)
  eq(ok, true, { fail_reason = "action raised: " .. tostring(err) })
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("stale")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local output = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=330:duration=120' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
    end,
    pre_case = function()
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        loop_back_seconds = 20,
        loop_seconds = 30,
      })
      local lines = {}
      for i = 0, 11 do
        lines[#lines + 1] =
          string.format("[%02d:%02d.00] SPEAKER_00: segment %d", math.floor(i * 10 / 60), (i * 10) % 60, i + 1)
      end
      vim.fn.writefile(lines, fixture_dir .. "/tone_proof.txt")
      vim.fn.delete(fixture_dir .. "/tone_annotations.jsonl")
      vim.fn.delete(fixture_dir .. "/tone_coverage.jsonl")
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil --[[@as hljod.Session?]]
      eq(hljod.start(bufnr), true)
      wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end)
      helpers.wait_ready(player, session, { pause = true })
      vim.o.eventignore = "TextChanged,TextChangedI"
    end,
    post_case = function()
      vim.o.eventignore = real_ei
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
    end,
  },
})

T["unreviewed jump, next: the last line is gone"] = function()
  -- Stale table has 12 segments; after deleting the last three the next
  -- jump from the last segment wraps to the first, and must not aim at a
  -- line that no longer exists.
  vim.api.nvim_buf_set_lines(bufnr, 9, 12, false, {})
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 9, 0 })
  call_ok(function()
    player.goto_unreviewed(bufnr, 1, 1)
  end)
  eq(vim.api.nvim_win_get_cursor(0)[1], 1)
end

T["unreviewed jump, next: segments moved down a line"] = function()
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  call_ok(function()
    player.goto_unreviewed(bufnr, 1, 1)
  end)
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
end

T["unreviewed jump, previous: segments moved down a line"] = function()
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  call_ok(function()
    player.goto_unreviewed(bufnr, -1, 1)
  end)
  -- Before the first segment, previous wraps to the last one: line 13.
  eq(vim.api.nvim_win_get_cursor(0)[1], 13)
end

T["unreviewed jump: the winbar share sees the current segments"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 9, 12, false, {})
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  player.goto_unreviewed(bufnr, 1, 1)
  eq(#session.segments, 9)
end

T["start after an edit and a reload: the jump and the winbar share agree"] = function()
  -- Edit with no TextChanged, then the save path (:HljodStart after :e!
  -- runs write_revised) rewrites the session's table. The share must be
  -- recomputed from the current buffer, as the jump's own derive is.
  local stem = fixture_dir .. "/tone"
  assert(require("hljod.coverage").append(stem .. "_coverage.jsonl", {
    start = 0,
    ["end"] = 10,
    speed = 1.0,
    mode = "play",
    created = "2026-12-15T00:00:00Z",
  }))
  session.coverage_spans = nil
  player.rebuild_table(session, bufnr)
  -- Deleting segment 2 stretches segment 1 to 20 s: no longer listened.
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, {})
  require("hljod.subs").write_revised(session, bufnr)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  player.goto_unreviewed(bufnr, 1, 1)
  local coverage = require("hljod.coverage")
  local fresh =
    coverage.derive(parser.parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)), session.coverage_spans, {
      max_speed = require("hljod.config").current.coverage_max_speed,
      duration = session.duration,
      last_seconds = require("hljod.config").current.srt_last_seconds,
    })
  eq(math.abs(session.coverage_percent - fresh.percent) < 1e-9, true)
end

T["follow toggle: the cursor goes to the line of the playing time"] = function()
  seek_paused(25)
  session.follow_cursor = false
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  call_ok(function()
    player.toggle_follow(bufnr)
  end)
  -- 25 s is in segment 3 (20 s), now on line 4.
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
end

T["loop toggle: the cursor goes to the heard line"] = function()
  seek_paused(47)
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local done = false
  call_ok(function()
    player.toggle_loop(bufnr, function()
      done = true
    end)
  end)
  wait_until(function()
    return done
  end)
  -- 47 s is in segment 5 (40 s), now on line 6.
  eq(vim.api.nvim_win_get_cursor(0)[1], 6)
end

T["loop shift: the cursor goes to the line of the new span start"] = function()
  seek_paused(47)
  local done = false
  player.toggle_loop(bufnr, function()
    done = true
  end)
  wait_until(function()
    return done
  end)
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local shifted = false
  call_ok(function()
    player.shift_loop(bufnr, 1, function()
      shifted = true
    end)
  end)
  wait_until(function()
    return shifted
  end)
  -- The span moved from 27 s to 57 s: segment 6 (50 s), now on line 7.
  eq(vim.api.nvim_win_get_cursor(0)[1], 7)
end

T["play from line: seeks to the segment under the cursor"] = function()
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 6, 0 }) -- segment 5 (40 s)
  local done = false
  call_ok(function()
    player.play_from_line(bufnr, function()
      done = true
    end)
  end)
  wait_until(function()
    return done
  end)
  eq(
    helpers.wait_property(player, session, "time-pos", function(data)
      return helpers.near(data, 40, 1.0)
    end),
    true
  )
end

T["play range and loop range: the segments of the selected lines"] = function()
  insert_header()
  assert_stale()
  local done = false
  call_ok(function()
    player.loop_range(bufnr, 6, 7, function()
      done = true
    end) -- segments 5 and 6: 40 s to 60 s
  end)
  wait_until(function()
    return done
  end)
  eq(helpers.near(session.loop_a, 40, 0.1), true)
  eq(helpers.near(session.loop_b, 60, 0.1), true)
end

T["annotation capture: the span of the segment under the cursor"] = function()
  insert_header()
  assert_stale()
  vim.api.nvim_win_set_cursor(0, { 6, 0 }) -- segment 5: 40 s to 50 s
  call_ok(function()
    hljod.annotate("commenting", { value = "x" }, bufnr)
  end)
  local lines = vim.fn.readfile(fixture_dir .. "/tone_annotations.jsonl")
  eq(#lines, 1)
  eq(lines[1]:find("t=40,50", 1, true) ~= nil, true)
end

return T

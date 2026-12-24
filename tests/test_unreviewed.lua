-- Jump to the next / previous unreviewed segment: the pure walk
-- (coverage.unreviewed_target) and the buffer wiring (player.goto_unreviewed,
-- keys, commands). No mpv is started: a session is enough to hold the
-- segments and the coverage sidecar.

local hljod = require("hljod")
local coverage = require("hljod.coverage")
local player = require("hljod.player")

local eq = MiniTest.expect.equality
local helpers = dofile("tests/helpers.lua")

-- Line 1 is an orphan line before the first stamp.
--   2 s1 (listened)   3 continuation of s1
--   4 s2 (unreviewed)
--   5 s3 (listened)   6 continuation of s3
--   7 s4 (unreviewed)
--   8 s5 (unreviewed, last: ends 10 s after its start)
local LINES = {
  "intro without a stamp",
  "[00:00.00] SPEAKER_00: s1",
  "continues s1",
  "[00:05.00] SPEAKER_00: s2",
  "[00:10.00] SPEAKER_00: s3",
  "continues s3",
  "[00:15.00] SPEAKER_00: s4",
  "[00:20.00] SPEAKER_00: s5",
}
local UNREVIEWED = { 4, 7, 8 }

---@type string?
local fixture_dir = nil
local counter = 0
local messages = nil
local real_notify = vim.notify

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      fixture_dir = helpers.fixture_dir("unreviewed")
    end,
    pre_case = function()
      hljod.setup({ window = false, waveform_editor = false, keys_prefix = "<localleader>" })
      messages = {}
      vim.notify = function(message, level)
        messages[#messages + 1] = { message = message, level = level }
      end
    end,
    post_case = function()
      vim.notify = real_notify
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

--- Open a fresh attached buffer. spans: list of { start, end }.
local function open_buffer(spans)
  counter = counter + 1
  local stem = string.format("%s/clip%d", fixture_dir, counter)
  vim.fn.writefile({ "not audio" }, stem .. ".mp3")
  vim.fn.writefile(LINES, stem .. "_proof.txt")
  for _, span in ipairs(spans or {}) do
    assert(coverage.append(stem .. "_coverage.jsonl", {
      start = span[1],
      ["end"] = span[2],
      speed = 1.0,
      mode = "play",
      created = coverage.timestamp(),
    }))
  end
  vim.cmd.edit(vim.fn.fnameescape(stem .. "_proof.txt"))
  local bufnr = vim.api.nvim_get_current_buf()
  local session = player.get_session_for_buffer(bufnr) or player.attach_buffer(bufnr)
  return bufnr, session
end

local DEFAULT_SPANS = { { 0, 5 }, { 10, 15 } }

--- Run one jump from `lnum`; returns the cursor line afterwards.
local function jump(bufnr, lnum, direction, count)
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  messages = {}
  player.goto_unreviewed(bufnr, direction, count or 1)
  return vim.api.nvim_win_get_cursor(0)[1]
end

local function wrapped_notice()
  for _, m in ipairs(messages) do
    if m.message:find("continuing at", 1, true) then
      return m.message
    end
  end
  return nil
end

T["the fixture has the statuses the matrix assumes"] = function()
  local _, session = open_buffer(DEFAULT_SPANS)
  local result = coverage.derive(session.segments, session.coverage_spans, { last_seconds = 10 })
  local lines = {}
  for _, segment in ipairs(result.segments) do
    if segment.status == "ogranskad" then
      lines[#lines + 1] = session.segments[segment.index].lnum
    end
  end
  eq(lines, UNREVIEWED)
end

-- cursor line -> expected line (and whether the walk wrapped)
local NEXT = {
  { from = 1, to = 4, wrap = false, what = "before the first segment" },
  { from = 2, to = 4, wrap = false, what = "on a listened segment's stamp" },
  { from = 3, to = 4, wrap = false, what = "on a continuation line of a listened segment" },
  { from = 4, to = 7, wrap = false, what = "on an unreviewed segment goes to the following one" },
  { from = 5, to = 7, wrap = false, what = "on a listened segment between unreviewed ones" },
  { from = 6, to = 7, wrap = false, what = "on a continuation line before an unreviewed one" },
  { from = 7, to = 8, wrap = false, what = "on the second to last unreviewed segment" },
  { from = 8, to = 4, wrap = true, what = "on the last (unreviewed) segment wraps to the top" },
}
local PREV = {
  { from = 1, to = 8, wrap = true, what = "before the first segment wraps to the bottom" },
  { from = 2, to = 8, wrap = true, what = "on the first (listened) segment wraps" },
  { from = 3, to = 8, wrap = true, what = "on its continuation line wraps" },
  { from = 4, to = 8, wrap = true, what = "on the first unreviewed segment wraps" },
  { from = 5, to = 4, wrap = false, what = "on a listened segment" },
  { from = 6, to = 4, wrap = false, what = "on a continuation line of a listened segment" },
  { from = 7, to = 4, wrap = false, what = "on an unreviewed segment goes to the one before" },
  { from = 8, to = 7, wrap = false, what = "on the last segment" },
}

T["next: cursor position matrix"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  for _, case in ipairs(NEXT) do
    eq(jump(bufnr, case.from, 1), case.to, { fail_reason = "next " .. case.what })
    eq(wrapped_notice() ~= nil, case.wrap, { fail_reason = "next wrap notice " .. case.what })
  end
end

T["previous: cursor position matrix"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  for _, case in ipairs(PREV) do
    eq(jump(bufnr, case.from, -1), case.to, { fail_reason = "previous " .. case.what })
    eq(wrapped_notice() ~= nil, case.wrap, { fail_reason = "previous wrap notice " .. case.what })
  end
end

T["the wrap notice names the direction"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  jump(bufnr, 8, 1)
  eq(wrapped_notice(), "hljod: search hit BOTTOM, continuing at TOP")
  jump(bufnr, 1, -1)
  eq(wrapped_notice(), "hljod: search hit TOP, continuing at BOTTOM")
end

T["a count repeats the step and wraps past the end"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  eq(jump(bufnr, 1, 1, 2), 7)
  eq(wrapped_notice(), nil)
  eq(jump(bufnr, 1, 1, 3), 8)
  eq(wrapped_notice(), nil)
  eq(jump(bufnr, 1, 1, 4), 4)
  eq(wrapped_notice() ~= nil, true)
  eq(jump(bufnr, 8, -1, 2), 4)
  eq(wrapped_notice(), nil)
  eq(jump(bufnr, 8, -1, 3), 8)
  eq(wrapped_notice() ~= nil, true)
end

T["one unreviewed segment: next and previous land on it, wrapping when on it"] = function()
  local bufnr = open_buffer({ { 0, 5 }, { 10, 30 } })
  eq(jump(bufnr, 2, 1), 4)
  eq(wrapped_notice(), nil)
  eq(jump(bufnr, 4, 1), 4)
  eq(wrapped_notice() ~= nil, true)
  eq(jump(bufnr, 4, -1), 4)
  eq(wrapped_notice() ~= nil, true)
  eq(jump(bufnr, 8, -1), 4)
  eq(wrapped_notice(), nil)
end

T["nothing unreviewed: the cursor stays and a notice says so"] = function()
  local bufnr = open_buffer({ { 0, 30 } })
  for _, direction in ipairs({ 1, -1 }) do
    for _, from in ipairs({ 1, 3, 5, 8 }) do
      eq(jump(bufnr, from, direction), from)
      eq(#messages, 1)
      eq(messages[1].message, "hljod: every segment is listened to")
      eq(wrapped_notice(), nil)
    end
  end
end

T["no coverage file: every segment is unreviewed"] = function()
  local bufnr = open_buffer({})
  eq(jump(bufnr, 1, 1), 2)
  eq(jump(bufnr, 2, 1), 4)
  eq(jump(bufnr, 2, -1), 8)
  eq(wrapped_notice() ~= nil, true)
end

T["no session: a notice, no movement, no error"] = function()
  vim.cmd.enew()
  local bufnr = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, LINES)
  eq(player.get_session_for_buffer(bufnr), nil)
  for _, direction in ipairs({ 1, -1 }) do
    eq(jump(bufnr, 5, direction), 5)
    eq(#messages, 1)
    eq(messages[1].level, vim.log.levels.WARN)
    eq(messages[1].message:find("no coverage", 1, true) ~= nil, true)
  end
  vim.cmd("HljodNextUnreviewed")
  vim.cmd("HljodPrevUnreviewed")
  eq(vim.api.nvim_win_get_cursor(0)[1], 5)
end

T["the jump and the winbar share use the same status"] = function()
  local bufnr, session = open_buffer(DEFAULT_SPANS)
  -- 10 s of the 30 s of speech (segments 5+5+5+5+10) are listened to.
  eq(math.abs(session.coverage_percent - 100 * 10 / 30) < 1e-9, true)
  -- An extra span that closes segment s2 changes both: the share rises and
  -- the jump skips s2.
  local stem = vim.api.nvim_buf_get_name(bufnr):gsub("_proof%.txt$", "")
  assert(coverage.append(stem .. "_coverage.jsonl", {
    start = 5,
    ["end"] = 10,
    speed = 1.0,
    mode = "play",
    created = coverage.timestamp(),
  }))
  session.coverage_spans = nil
  player.rebuild_table(session, bufnr)
  eq(math.abs(session.coverage_percent - 100 * 15 / 30) < 1e-9, true)
  eq(jump(bufnr, 1, 1), 7)
end

T["only the cursor moves: the player state is untouched"] = function()
  local bufnr, session = open_buffer(DEFAULT_SPANS)
  session.last_time_pos = 12.5
  session.paused = false
  session.loop_on = false
  session.speed_cache = 1.25
  local before = vim.deepcopy({
    pos = session.last_time_pos,
    paused = session.paused,
    loop = session.loop_on,
    speed = session.speed_cache,
    state = session.state,
    queue = #session.command_queue,
    spans = #session.coverage_spans,
    percent = session.coverage_percent,
    generation = session.property_generation,
  })
  jump(bufnr, 1, 1)
  jump(bufnr, 4, -1)
  jump(bufnr, 8, 1, 3)
  eq({
    pos = session.last_time_pos,
    paused = session.paused,
    loop = session.loop_on,
    speed = session.speed_cache,
    state = session.state,
    queue = #session.command_queue,
    spans = #session.coverage_spans,
    percent = session.coverage_percent,
    generation = session.property_generation,
  }, before)
end

T["the keys and commands are wired, and take a count"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  local n = vim.fn.maparg("<localleader>n", "n", false, true)
  local upper = vim.fn.maparg("<localleader>N", "n", false, true)
  eq(n.buffer, 1)
  eq(upper.buffer, 1)
  eq(n.desc, "hljod: next unreviewed segment")
  eq(upper.desc, "hljod: previous unreviewed segment")
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  n.callback()
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  upper.callback()
  eq(vim.api.nvim_win_get_cursor(0)[1], 8)
  vim.cmd("HljodNextUnreviewed")
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  vim.cmd("HljodNextUnreviewed 2")
  eq(vim.api.nvim_win_get_cursor(0)[1], 8)
  vim.cmd("HljodPrevUnreviewed 2")
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  messages = {}
  vim.cmd("HljodNextUnreviewed 0")
  vim.cmd("HljodNextUnreviewed x")
  vim.cmd("HljodNextUnreviewed 1.5")
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  eq(#messages, 3)
  eq(bufnr, vim.api.nvim_get_current_buf())
end

T["the jump is a jump: the start is on the jumplist and folds open"] = function()
  local bufnr = open_buffer(DEFAULT_SPANS)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  eq(jump(bufnr, 1, 1), 4)
  vim.cmd("normal! ``")
  eq(vim.api.nvim_win_get_cursor(0)[1], 1)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  jump(bufnr, 1, 1)
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  vim.cmd("normal! \15") -- <C-o>
  eq(vim.api.nvim_win_get_cursor(0)[1], 1)
  -- a closed fold around the target is opened
  vim.wo.foldmethod = "manual"
  vim.cmd("3,5fold")
  eq(vim.fn.foldclosed(4), 3)
  jump(bufnr, 1, 1)
  eq(vim.api.nvim_win_get_cursor(0)[1], 4)
  eq(vim.fn.foldclosed(4), -1)
end

T["the winbar never shows 100 % while a segment is unreviewed"] = function()
  local status = require("hljod.status")
  local function bar(percent)
    return status.format({ state = "idle", coverage_percent = percent, speed_cache = 1 } --[[@as any]])
  end
  eq(bar(99.4):find("listened 99 %", 1, true) ~= nil, true)
  eq(bar(99.5):find("listened 99 %", 1, true) ~= nil, true)
  eq(bar(99.99):find("listened 99 %", 1, true) ~= nil, true)
  eq(bar(100):find("listened 100 %", 1, true) ~= nil, true)
  eq(bar(42.6):find("listened 43 %", 1, true) ~= nil, true)
end

T["help lists both keys"] = function()
  local joined = table.concat(require("hljod.help").lines(), "\n")
  eq(joined:find("<localleader>n ", 1, true) ~= nil, true)
  eq(joined:find("<localleader>N ", 1, true) ~= nil, true)
end

T["walk: pure, from a derive result"] = function()
  local segments = {}
  for i = 1, 5 do
    segments[i] = { start = (i - 1) * 5, lnum = i }
  end
  local result = coverage.derive(segments, { { start = 0, ["end"] = 5, speed = 1 } }, { last_seconds = 5 })
  eq({ coverage.unreviewed_target(result, 0, 1, 1) }, { 2, false })
  eq({ coverage.unreviewed_target(result, 5, 1, 1) }, { 2, true })
  eq({ coverage.unreviewed_target(result, 1, -1, 1) }, { 5, true })
  eq({ coverage.unreviewed_target(result, 3, -1, 2) }, { 5, true })
  eq(coverage.unreviewed_target({ segments = {} }, 0, 1, 1), nil)
  eq(player.segment_index_at(segments, 0), nil)
  eq(player.segment_index_at(segments, 3), 3)
  eq(player.segment_index_at({ { lnum = 2 }, { lnum = 5 } }, 4), 1)
end

return T

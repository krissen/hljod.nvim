-- Times a key typed in insert mode in a long proofreading file, with the marks shown and not.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-typing.lua [lines=4000] [keys=60] [parts] [compare] [memory]
-- Run from the repository root; needs mini.nvim as the tests do (HLJOD_MINI_NVIM, deps/ or lazy).
-- Every line has five marks. A child Neovim without a user interface gets the keys one at a time, with
-- an asterisk in every twentieth. Per setting it prints the time per key as a whole (the call to the
-- child included) and the share of rebuild_table, which reads the whole file anew, and of the marks
-- (mark_display.refresh); then the time to show all marks, as when a file is opened.
-- With "compare" the compare reference is on (mini.diff). With "parts", rebuild_table is instead called
-- [keys] times, after a change of one line each time (marks on, and loop, a position, listened spans and
-- annotation signs on), and per function in it the median and the smallest time are printed, with how
-- often it is called, the lines read from the buffer and the lines parsed (not those parse_line had
-- kept), which the load of the machine cannot change. Times of a function include what it calls.
-- With "memory" only the Lua heap that parse_line keeps is measured: distinct lines of 60, 500 and
-- 10000 bytes are read until all are dropped, and the peak and the number of lines are printed, also for
-- "[ts] text:" lines, whose text is kept twice.
local count, keys = tonumber(arg[1]) or 4000, tonumber(arg[2]) or 60

local flags = {}
for index = 3, #arg do
  flags[arg[index]] = true
end

if flags.memory then
  package.path = "lua/?.lua;" .. package.path
  for _, case in ipairs({ { 60, "" }, { 500, "" }, { 10000, "" }, { 60, ":" }, { 500, ":" }, { 10000, ":" } }) do
    local length, tail = case[1], case[2]
    package.loaded["hljod.parser"] = nil
    local parser = require("hljod.parser")
    collectgarbage()
    collectgarbage()
    local base, peak, read = collectgarbage("count"), 0, 0
    local step = math.ceil(256 * 1024 / length)
    while true do
      for _ = 1, step do
        read = read + 1
        local head = string.format("[00:00.00] %s%d ", tail == "" and "SPEAKER_00: " or "", read)
        parser.parse_line(head .. string.rep("a", length - #head - #tail) .. tail)
      end
      collectgarbage()
      collectgarbage()
      local used = (collectgarbage("count") - base) / 1024
      if used < peak then
        break
      end
      peak = used
    end
    print(
      string.format(
        "lines of %5d bytes%s: at most %.0f MB, dropped after about %d lines",
        length,
        tail,
        peak,
        read - step
      )
    )
  end
  return
end

dofile("tests/minimal_init.lua")
require("mini.test").setup()
local clips = dofile("tests/child.lua")

local lines = {}
for index = 1, count do
  lines[index] = string.format(
    "[%02d:%02d.00] SPEAKER_0%d: och *så var det* ja alltså <skrattar> det.. var ju (2 s) en annan sak då",
    math.floor(index / 60),
    index % 60,
    index % 2
  )
end

local function parts()
  local child = clips.open_child(clips.make_clip(lines), { mini_diff = flags.compare })
  child.o.columns, child.o.lines = 120, 40
  child.api.nvim_win_set_cursor(0, { math.ceil(count / 2), 0 })
  child.lua(
    [==[
    local calls, compare = ...
    local buf = vim.api.nvim_get_current_buf()
    local player = require("hljod.player")
    local session = player.get_session_for_buffer(buf)
    session.compare_on = compare
    session.loop_on, session.loop_a, session.loop_b = true, 100, 110
    session.last_time_pos = 105
    session.coverage_spans = {}
    for i = 1, 200 do
      session.coverage_spans[i] = { start = i * 10, ["end"] = i * 10 + 5, speed = 1, mode = "play" }
    end
    require("hljod.annotate").set_display(buf, "sign")
    player.rebuild_table(session, buf)

    local order, seen, read, parsed = {}, {}, 0, 0
    local function watch(name, module, field)
      local call = module[field]
      seen[name] = { times = {} }
      order[#order + 1] = name
      module[field] = function(...)
        local start = vim.uv.hrtime()
        local results = { call(...) }
        table.insert(seen[name].times, (vim.uv.hrtime() - start) / 1e6)
        return unpack(results)
      end
    end
    local parser = require("hljod.parser")
    watch("rebuild_table", player, "rebuild_table")
    watch("nvim_buf_get_lines", vim.api, "nvim_buf_get_lines")
    watch("parse_lines", parser, "parse_lines")
    watch("build_time_table", parser, "build_time_table")
    watch("compare (set_overlay)", require("hljod.diff"), "set_overlay")
    watch("  ref_lines", require("hljod.diff"), "ref_lines")
    watch("apply_loop_range", require("hljod.follow"), "apply_loop_range")
    watch("on_time_pos", require("hljod.follow"), "on_time_pos")
    watch("coverage.derive", require("hljod.coverage"), "derive")
    watch("status.update", require("hljod.status"), "update")
    watch("annotate signature", vim.api, "nvim_exec_autocmds")
    local get_lines, split_timestamp = vim.api.nvim_buf_get_lines, parser.split_timestamp
    vim.api.nvim_buf_get_lines = function(...)
      local out = get_lines(...)
      read = read + #out
      return out
    end
    parser.split_timestamp = function(...)
      parsed = parsed + 1
      return split_timestamp(...)
    end
    local row = vim.api.nvim_win_get_cursor(0)[1] - 1
    for _ = 1, calls do
      vim.api.nvim_buf_set_text(buf, row, -1, row, -1, { "a" })
      player.rebuild_table(session, buf)
    end
    local out = {}
    for _, name in ipairs(order) do
      local times = seen[name].times
      if #times > 0 then
        table.sort(times)
        local each = #times / calls
        out[#out + 1] = string.format(
          "  %-22s median %6.2f ms, smallest %6.2f ms, %g a call",
          name, times[math.ceil(#times / 2)], times[1], each
        )
      end
    end
    out[#out + 1] = string.format("  lines read from the buffer %d a call, lines parsed %d a call", read / calls, parsed / calls)
    _G.out = out
  ]==],
    { keys, flags.compare == true }
  )
  print(string.format("rebuild_table by part, %d lines, %d calls", count, keys))
  print(table.concat(child.lua_get("_G.out"), "\n"))
  child.stop()
end

if flags.parts then
  parts()
  return
end

for _, shown in ipairs({ true, false }) do
  local child =
    clips.open_child(clips.make_clip(lines), { config = { marks_display = shown }, mini_diff = flags.compare })
  child.o.columns, child.o.lines = 120, 40
  child.lua([==[
    _G.times = {}
    local function watch(name, module, field)
      local call = module[field]
      _G.times[name] = {}
      module[field] = function(...)
        local start = vim.uv.hrtime()
        local result = call(...)
        table.insert(_G.times[name], (vim.uv.hrtime() - start) / 1e6)
        return result
      end
    end
    watch("rebuild_table", require("hljod.player"), "rebuild_table")
    watch("marks", require("hljod.mark_display"), "refresh")
  ]==])
  if flags.compare then
    child.lua('require("hljod.player").get_session_for_buffer(0).compare_on = true')
    child.lua(
      'require("hljod.player").rebuild_table(require("hljod.player").get_session_for_buffer(0), vim.api.nvim_get_current_buf())'
    )
  end
  child.api.nvim_win_set_cursor(0, { math.ceil(count / 2), 0 })
  child.type_keys("A", " ")
  child.lua(
    "for name in pairs(_G.times) do table.remove(_G.times[name]); for i = #_G.times[name], 1, -1 do _G.times[name][i] = nil end end"
  )
  local start = vim.uv.hrtime()
  for index = 1, keys do
    child.type_keys(index % 20 == 0 and "*" or "a")
  end
  print(string.format("marks_display = %s: %.1f ms a key", shown, (vim.uv.hrtime() - start) / 1e6 / keys))
  for name, times in pairs(child.lua_get("_G.times")) do
    table.sort(times)
    print(string.format("  %-14s median %.2f ms, longest %.2f ms", name, times[math.ceil(#times / 2)], times[#times]))
  end
  if shown then
    child.lua([==[
      local buf = vim.api.nvim_get_current_buf()
      local display = require("hljod.mark_display")
      display.clear(buf)
      local start = vim.uv.hrtime()
      display.refresh(require("hljod.player").get_session_for_buffer(buf), buf)
      _G.all = (vim.uv.hrtime() - start) / 1e6
    ]==])
    print(string.format("  all the marks  %.0f ms", child.lua_get("_G.all")))
  end
  child.stop()
end

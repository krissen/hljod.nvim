-- The working time: the file <clip>_worktime.jsonl, what is logged in it, and what is read from it.

local worktime = require("hljod.worktime")
local flow = dofile("tests/child.lua")
local helpers = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      for _, child in ipairs(flow.children) do
        pcall(child.stop)
      end
      flow.children = {}
    end,
  },
})

local MIN = 60
-- 2026-12-14 12:00:00 UTC.
local NOON = 1797249600

--- A record as the file has it, from times in seconds after `NOON`.
local function record(run, from, to, lists, focus_events)
  local out = { run = run, start = NOON + from, ["end"] = NOON + to, focus_events = focus_events ~= false }
  for _, name in ipairs({ "active", "play", "loop" }) do
    out[name] = lists and lists[name] or {}
  end
  return out
end

local function counted(records, minutes)
  local result = worktime.derive(records, { idle_seconds = (minutes or 5) * MIN })
  return { result.seconds, result.at_most }
end

-- Reading ---------------------------------------------------------------------------------------

T["a pause up to the limit counts, a longer one does not count at all"] = function()
  local one = record("a", 0, 3600, { active = { { 0, 60 }, { 60 + 5 * MIN, 400 }, { 701, 800 } } })
  eq(counted({ one }), { 400 + 99, 0 })
  eq(counted({ one }, 6), { 800, 0 })
  eq(counted({ one }, 1), { 60 + 40 + 99, 0 })
end

T["listening without a key is work, and a loop is a pause"] = function()
  eq(counted({ record("a", 0, 3600, { active = { { 0, 0 } }, play = { { 0, 1800 } } }) }), { 1800, 0 })
  -- Left running all night. A loop never ends by itself, so it says nothing about who is there.
  eq(counted({ record("a", 0, 30000, { active = { { 0, 60 } }, loop = { { 60, 30000 } } }) }), { 60, 0 })
  -- Listened to for four minutes, and then a key.
  eq(counted({ record("a", 0, 300, { active = { { 0, 0 }, { 240, 240 } }, loop = { { 0, 240 } } }) }), { 240, 0 })
end

T["time without focus does not count, however short"] = function()
  local before, after = record("a", 0, 60, { active = { { 0, 60 } } }), record("a", 90, 120, { active = { { 0, 30 } } })
  eq(counted({ before, after }), { 90, 0 })
end

T["the pieces of one stretch of focus are one"] = function()
  local pieces = {
    record("a", 0, 60, { active = { { 0, 10 } } }),
    record("a", 60, 120, { active = { { 50, 60 } } }),
    -- Another Neovim's line that begins where this one ends is not the same focus.
    record("b", 120, 180, { active = { { 50, 60 } } }),
  }
  eq(counted(pieces), { 120 + 10, 0 })
end

T["two Neovims with the same file never count the same time twice"] = function()
  local a = record("a", 0, 600, { active = { { 0, 600 } } })
  local b = record("b", 300, 900, { active = { { 0, 600 } } })
  eq(counted({ a, b }), { 900, 0 })
end

T["time without focus events is said to be at most, and only what is not known otherwise"] = function()
  local a = record("a", 0, 600, { active = { { 0, 600 } } })
  local b = record("b", 300, 900, { active = { { 0, 600 } } }, false)
  eq(counted({ a, b }), { 600, 300 })
  eq(counted({ b }), { 0, 600 })
  -- One event is enough for the whole run: the earlier lines were written before it came.
  eq(counted({ b, record("b", 900, 960, { active = { { 0, 60 } } }) }), { 660, 0 })
end

--- The days of a result in a time zone, which only a fresh process takes from the environment.
local function days_in(zone, records)
  local script = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({
    "vim.opt.runtimepath:prepend(_G.arg[1])",
    ("local records = vim.json.decode([==[%s]==])"):format(vim.json.encode(records)),
    'local result = require("hljod.worktime").derive(records, { idle_seconds = 300 })',
    "io.write(vim.json.encode(result.days))",
  }, script)
  local out = vim
    .system({ vim.v.progpath, "--headless", "-u", "NONE", "-l", script, vim.fn.getcwd() }, { env = { TZ = zone } })
    :wait(10000)
  local days = {}
  for _, day in ipairs(vim.json.decode(out.stdout)) do
    days[#days + 1] = { day.date, day.seconds }
  end
  return days
end

T["the days are the local ones, also over midnight and when the clocks change"] = function()
  local function work(start, seconds)
    return {
      run = "a",
      start = start,
      ["end"] = start + seconds,
      focus_events = true,
      active = { { 0, seconds } },
      play = {},
      loop = {},
    }
  end
  -- 23:30 to 00:30 in Stockholm on 14 December.
  local late = { work(NOON + 10.5 * 3600, 3600) }
  eq(days_in("Europe/Stockholm", late), { { "2026-12-14", 1800 }, { "2026-12-15", 1800 } })
  eq(days_in("UTC", late), { { "2026-12-14", 3600 } })
  -- 2026-03-29, 02:00 becomes 03:00: 01:30 to 03:30 is one hour. 2026-10-25 has 25 hours.
  eq(days_in("Europe/Stockholm", { work(1774744200, 3600) }), { { "2026-03-29", 3600 } })
  eq(days_in("Europe/Stockholm", { work(1792879200, 25 * 3600) }), { { "2026-10-25", 25 * 3600 } })
  -- A zone where the clocks change at midnight, so that the day begins at 01:00 (Beirut, 2026-03-29).
  eq(days_in("Asia/Beirut", { work(1774733400, 3600) }), { { "2026-03-28", 1800 }, { "2026-03-29", 1800 } })
end

T["a line is read back as written, and one that cannot be read is counted"] = function()
  local one = record("a", 0, 60, { active = { { 0, 12 }, { 40, 41 } }, play = { { 10, 30 } } })
  local line = worktime.encode(one)
  eq(
    line,
    '{"run":"a","start":"2026-12-14T12:00:00Z","end":"2026-12-14T12:01:00Z","focus_events":true,'
      .. '"active":[[0,12],[40,41]],"play":[[10,30]],"loop":[]}'
  )
  local records, skipped = worktime.parse_lines({
    line,
    "",
    '{"run":"a","start":"2026-12-14T12:0',
    "[1]",
    '{"run":"a","start":"2026-12-14T12:01:00Z","end":"2026-12-14T12:00:00Z","active":[]}',
    '{"run":"a","start":"2026-12-14T12:00:00Z","end":"2026-12-14T12:01:00Z","active":[[0,"x"]]}',
    '{"run":"a","start":"2026-12-14T12:00:00Z","end":"2026-12-14T12:01:00Z","active":[[0,600]]}',
  })
  eq(records, { one })
  eq(skipped, 5)
end

T["the report says the time, the days, the limit and what is not known"] = function()
  local a = record("a", 0, 3600, { active = { { 0, 3600 } } })
  local b = record("b", 7200, 8400, { active = { { 0, 1200 } } }, false)
  local function report(records, skipped)
    return table.concat(worktime.report(worktime.derive(records, { idle_seconds = 300 }), skipped or 0), "\n")
  end
  local text = report({ a })
  eq(text:find("working time 1 h 0 min", 1, true) ~= nil, true)
  eq(text:find("pauses up to 5 min", 1, true) ~= nil, true)
  eq(text:find("2026-12-14  1 h 0 min", 1, true) ~= nil, true)
  eq(text:find("at most", 1, true), nil)
  text = report({ a, b }, 2)
  eq(text:find("at most 20 min more", 1, true) ~= nil, true)
  eq(text:find("there were no focus events", 1, true) ~= nil, true)
  eq(text:find("2 lines", 1, true) ~= nil, true)
  text = report({ b })
  eq(text:find("working time not known", 1, true) ~= nil, true)
  eq(text:find("at most 20 min", 1, true) ~= nil, true)
end

-- Logging, in a child Neovim with a clock of its own -----------------------------------------------

local LINES = { "[00:00.00] SPEAKER_00: Hej alla.", "[00:05.00] SPEAKER_01: Okej." }

local function open(opts)
  opts = opts or {}
  local stem = opts.stem or flow.make_clip(LINES)
  local child = flow.open_child(stem, { config = opts.config })
  child.lua(
    [[
    local worktime = require("hljod.worktime")
    worktime.clock = function() return _G.now end
    _G.now = ...
    --- The time goes on as it does when Neovim runs: the heartbeat comes every ten seconds.
    _G.pass = function(seconds)
      for _ = 1, math.floor(seconds / 10) do
        _G.now = _G.now + 10
        worktime.tick()
      end
      _G.now = _G.now + seconds % 10
    end
  ]],
    { NOON }
  )
  if opts.tick then
    -- The real timer, fast enough to wait for, with its calls counted.
    child.lua(
      [[
      local worktime = require("hljod.worktime")
      worktime.TICK = ...
      local tick = worktime.tick
      _G.ticks = 0
      worktime.tick = function()
        _G.ticks = _G.ticks + 1
        tick()
      end
      -- The timer that runs since the file was opened has the old time: off and on again.
      local config = require("hljod.config").current
      config.worktime = false
      worktime.setup()
      config.worktime = true
      worktime.setup()
    ]],
      { opts.tick }
    )
  end
  child.cmd("enew") -- What was logged before the clock was set is not wanted.
  vim.fn.delete(stem .. "_worktime.jsonl")
  if opts.focus ~= false then
    child.cmd("doautocmd <nomodeline> FocusGained")
  end
  child.cmd("edit " .. vim.fn.fnameescape(stem .. "_proof.txt"))
  child.api.nvim_eval("1") -- what was scheduled has run
  return child, stem
end

--- The lines of the file, with the times as seconds after `NOON`.
local function logged(stem)
  local records = worktime.read(stem .. "_worktime.jsonl")
  local out = {}
  for _, r in ipairs(records) do
    out[#out + 1] = { r.start - NOON, r["end"] - NOON, r.active, r.play, r.loop }
  end
  return out, records
end

local function pass(child, seconds)
  child.lua("_G.pass(...)", { seconds })
end

T["keys are logged as times, and never what they were"] = function()
  local child, stem = open()
  pass(child, 20)
  child.type_keys("A", " hemligt", "<Esc>")
  pass(child, 5)
  child.cmd("doautocmd FocusLost")
  eq(logged(stem), { { 0, 25, { { 0, 0 }, { 20, 25 } }, {}, {} } })
  eq(table.concat(vim.fn.readfile(stem .. "_worktime.jsonl")):find("hemligt", 1, true), nil)
  -- Nothing is logged while the focus is elsewhere.
  pass(child, 600)
  child.cmd("doautocmd FocusGained")
  pass(child, 10)
  child.cmd("enew")
  eq(logged(stem)[2], { 625, 635, { { 0, 10 } }, {}, {} })
  pass(child, 100)
  eq(#logged(stem), 2)
end

T["a text that was pasted, with no key, is an edit"] = function()
  local child, stem = open()
  pass(child, 30)
  child.lua([[vim.paste({ "inklistrat" }, -1); vim.cmd("doautocmd TextChanged")]])
  pass(child, 20)
  child.cmd("doautocmd FocusLost")
  eq(logged(stem)[1][3], { { 0, 0 }, { 30, 30 }, { 50, 50 } })
end

T["keys that no one typed are no activity"] = function()
  local child, stem = open()
  pass(child, 30)
  child.lua([[vim.api.nvim_feedkeys("j", "nx", false)]])
  pass(child, 30)
  child.cmd("doautocmd FocusLost")
  eq(logged(stem)[1][3], { { 0, 0 }, { 60, 60 } })
end

T["the file is written once a minute at most, and not while nothing happens"] = function()
  local child, stem = open()
  for _ = 1, 18 do
    child.type_keys("j")
    pass(child, 10)
  end
  eq(#logged(stem), 3)
  pass(child, 3600)
  eq(#logged(stem), 3)
  -- The first key after a long pause is written at the next heartbeat.
  child.type_keys("j")
  pass(child, 10)
  eq(#logged(stem), 4)
  -- Killed, with no chance to write: what is there is there, and it is less than a minute that is gone.
  child.type_keys("j")
  pass(child, 50)
  local pid = child.fn.getpid()
  vim.uv.kill(pid, "sigkill")
  eq(#logged(stem), 4)
  local _, records = logged(stem)
  eq(worktime.derive(records, { idle_seconds = 300 }).seconds, 170)
end

T["quitting writes what is left"] = function()
  local child, stem = open()
  pass(child, 30)
  pcall(child.cmd, "qall!")
  helpers.wait_until(function()
    return #logged(stem) == 1
  end, "the last line")
  eq(logged(stem), { { 0, 30, { { 0, 0 }, { 30, 30 } }, {}, {} } })
end

T["the time the machine slept is not worked, though a key comes right after it"] = function()
  local child, stem = open()
  child.type_keys("j")
  pass(child, 20)
  child.lua("_G.now = _G.now + 200") -- less than the limit, and no heartbeat in it
  child.type_keys("j")
  pass(child, 10)
  child.cmd("doautocmd FocusLost")
  local lines, records = logged(stem)
  eq(lines, { { 0, 20, { { 0, 0 } }, {}, {} }, { 220, 230, { { 0, 10 } }, {}, {} } })
  eq(worktime.derive(records, { idle_seconds = 300 }).seconds, 10)
end

T["a clock that is set back does not make time"] = function()
  local child, stem = open()
  pass(child, 100)
  child.lua("_G.now = _G.now - 3600")
  child.type_keys("j")
  pass(child, 20)
  child.cmd("doautocmd FocusLost")
  eq(#vim.fn.readfile(stem .. "_worktime.jsonl"), 2)
  eq(logged(stem), { { 0, 100, { { 0, 0 } }, {}, {} }, { -3500, -3480, { { 0, 0 }, { 20, 20 } }, {}, {} } })
end

T["playback is logged while it moves, and a loop apart from it"] = function()
  local child, stem = open()
  child.lua([[
    local session = require("hljod.player").get_session_for_buffer(0)
    session.paused, session.last_time_pos = false, 0
    local tick = require("hljod.worktime").tick
    require("hljod.worktime").tick = function()
      session.last_time_pos = session.last_time_pos + (_G.rate or 10)
      tick()
    end
  ]])
  pass(child, 50)
  child.lua('require("hljod.player").get_session_for_buffer(0).loop_on = true')
  pass(child, 40)
  child.lua('_G.rate = 0; require("hljod.player").get_session_for_buffer(0).loop_on = false')
  pass(child, 20) -- Not paused, and nothing is heard.
  child.cmd("doautocmd FocusLost")
  local play, loop = 0, 0
  for _, line in ipairs(logged(stem)) do
    for _, span in ipairs(line[4]) do
      play = play + span[2] - span[1]
    end
    for _, span in ipairs(line[5]) do
      loop = loop + span[2] - span[1]
    end
  end
  eq({ play, loop }, { 40, 40 })
end

T["without focus events the lines say so"] = function()
  local child, stem = open({ focus = false })
  pass(child, 30)
  child.cmd("enew")
  local _, records = logged(stem)
  eq(records[1].focus_events, false)
  -- Opened behind another window: the first event says that the focus came only now.
  child, stem = open({ focus = false })
  pass(child, 50)
  child.cmd("doautocmd FocusGained")
  child.type_keys("j")
  pass(child, 20)
  child.cmd("doautocmd FocusLost")
  eq(logged(stem), { { 50, 70, { { 0, 0 }, { 20, 20 } }, {}, {} } })
end

T["a prompt in a float over the text is work on it, another buffer is not"] = function()
  local child, stem = open()
  pass(child, 20)
  child.lua([[vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true,
    { relative = "editor", row = 1, col = 1, width = 20, height = 1 })]])
  child.type_keys("i", "en kommentar", "<Esc>")
  pass(child, 20)
  child.cmd("close")
  pass(child, 10)
  eq(#logged(stem), 0)
  child.cmd("new")
  eq(logged(stem), { { 0, 50, { { 0, 0 }, { 20, 20 }, { 50, 50 } }, {}, {} } })
  child.type_keys("i", "annat", "<Esc>")
  pass(child, 100)
  eq(#logged(stem), 1)
end

T["detaching ends it, and attaching begins again"] = function()
  local child, stem = open()
  pass(child, 30)
  child.cmd("HljodDetach")
  eq(#logged(stem), 1)
  pass(child, 60)
  child.cmd("HljodAttach")
  child.api.nvim_eval("1") -- what was scheduled has run
  pass(child, 10)
  child.cmd("enew")
  eq(logged(stem)[2][1], 90)
end

--- How often the timer of the heartbeat comes in 300 ms.
local function beats(child)
  child.lua("vim.wait(100); _G.ticks = 0; vim.wait(300)")
  return child.lua_get("_G.ticks")
end

T["a return that fires no event is logged from the next heartbeat"] = function()
  local child, stem = open({ tick = 0.05 })
  pass(child, 10)
  child.cmd("new")
  eq(#logged(stem), 1)
  child.cmd("noautocmd close")
  child.lua("_G.now = _G.now + 10; vim.wait(300)")
  child.type_keys("j")
  child.cmd("doautocmd FocusLost")
  eq(#logged(stem), 2)
end

T["the heartbeat stops with the last detach and when the log is turned off"] = function()
  local child = open({ tick = 0.05 })
  child.cmd("enew")
  eq(beats(child) > 0, true)
  child.cmd("buffer #")
  child.cmd("HljodDetach")
  eq(beats(child), 0)
  child.cmd("HljodAttach")
  eq(beats(child) > 0, true)
  child.lua([[require("hljod.config").current.worktime = false; require("hljod.worktime").setup()]])
  eq(beats(child), 0)
end

T["turned on again, the log begins in the current buffer"] = function()
  local child, stem = open({ config = { worktime = false } })
  child.lua([[require("hljod.config").current.worktime = true; require("hljod.worktime").setup()]])
  child.type_keys("j")
  pass(child, 10)
  child.cmd("doautocmd FocusLost")
  eq(#logged(stem), 1)
end

T["worktime = false writes nothing, and the coverage file is left alone"] = function()
  local child, stem = open({ config = { worktime = false } })
  child.type_keys("j")
  pass(child, 120)
  child.cmd("doautocmd FocusLost")
  eq(vim.fn.filereadable(stem .. "_worktime.jsonl"), 0)
  eq(vim.fn.filereadable(stem .. "_coverage.jsonl"), 0)
  child.cmd("HljodWorktime")
  eq(child.lua_get("_G.notes[#_G.notes]"):find("turned off", 1, true) ~= nil, true)
end

T[":HljodWorktime counts what is not written yet, and takes another limit"] = function()
  local child = open()
  child.type_keys("j")
  pass(child, 240)
  child.type_keys("j")
  child.cmd("HljodWorktime")
  local function last()
    return child.lua_get("_G.notes[#_G.notes]")
  end
  eq(last():find("working time 4 min (pauses up to 5 min", 1, true) ~= nil, true)
  child.cmd("HljodWorktime 2")
  eq(last():find("working time 0 min (pauses up to 2 min", 1, true) ~= nil, true)
  for _, bad in ipairs({ "x", "0", "-1", "nan", "inf" }) do
    child.cmd("HljodWorktime " .. bad)
    eq(last():find("number of minutes", 1, true) ~= nil, true)
  end
  child.cmd("enew")
  child.cmd("HljodWorktime")
  eq(last():find("not attached", 1, true) ~= nil, true)
end

T["a file that cannot be written is told once"] = function()
  local child, stem = open()
  vim.fn.mkdir(stem .. "_worktime.jsonl")
  for _ = 1, 4 do
    child.type_keys("j")
    pass(child, 60)
  end
  local told = 0
  for _, note in ipairs(child.lua_get("_G.notes")) do
    told = told + (note:find("could not write the working time", 1, true) and 1 or 0)
  end
  child.cmd("HljodWorktime")
  eq(child.lua_get("_G.notes[#_G.notes]"):find("could not read the working time", 1, true) ~= nil, true)
  vim.fn.delete(stem .. "_worktime.jsonl", "d")
  eq(told, 1)
end

T["the settings are checked"] = function()
  local config = require("hljod.config")
  for _, bad in ipairs({ { worktime = "yes" }, { worktime_idle_minutes = 0 }, { worktime_idle_minutes = "5" } }) do
    MiniTest.expect.error(function()
      config.setup(bad)
    end, "worktime")
  end
  config.setup({})
  eq(config.current.worktime, true)
end

return T

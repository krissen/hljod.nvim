-- Times a key typed in insert mode in a long proofreading file, with the marks shown and not.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-typing.lua [lines=4000] [keys=60]
-- Run from the repository root; needs mini.nvim as the tests do (HLJOD_MINI_NVIM, deps/ or lazy).
-- Every line has five marks. A child Neovim without a user interface gets the keys one at a time, with
-- an asterisk in every twentieth. Per setting it prints the time per key as a whole (the call to the
-- child included) and the share of rebuild_table, which reads the whole file anew, and of the marks
-- (mark_display.refresh); then the time to show all marks, as when a file is opened.
local count, keys = tonumber(arg[1]) or 4000, tonumber(arg[2]) or 60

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

for _, shown in ipairs({ true, false }) do
  local child = clips.open_child(clips.make_clip(lines), { config = { marks_display = shown } })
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

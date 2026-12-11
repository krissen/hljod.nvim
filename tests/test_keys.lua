-- Key table data and waveform band defaults (ORDER 6).

local keys = require("hljod.keys")
local config = require("hljod.config")

local T = MiniTest.new_set()

T["neovide preset uses Cmd+Return for pause and Cmd+Shift+Return for play-from-line"] = function()
  local preset = keys.presets.neovide
  MiniTest.expect.equality(preset.play_pause, "<D-CR>")
  MiniTest.expect.equality(preset.play_from_line, "<D-S-CR>")
  MiniTest.expect.equality(preset.play_from_start, "<D-S-R>")
  MiniTest.expect.equality(preset.seek_back_3, "<D-S-Left>")
  MiniTest.expect.equality(preset.seek_forward_3, "<D-S-Right>")
  MiniTest.expect.equality(preset.speed_70, "<D-S-7>")
  MiniTest.expect.equality(preset.speed_100, "<D-S-0>")
  MiniTest.expect.equality(preset.speed_140, "<D-S-8>")
  MiniTest.expect.equality(preset.speed_step_up, "<D-S-+>")
  MiniTest.expect.equality(preset.speed_step_down, "<D-S-->")
  MiniTest.expect.equality(preset.loop_toggle, "<D-S-B>")
  MiniTest.expect.equality(preset.loop_shift_back, "<D-S-H>")
  MiniTest.expect.equality(preset.loop_shift_forward, "<D-S-L>")
  MiniTest.expect.equality(preset.follow_toggle, "<D-S-F>")
end

T["neovide preset has no Alt combos and no Cmd+Shift+Space"] = function()
  for _, lhs in pairs(keys.presets.neovide) do
    if type(lhs) == "string" then
      MiniTest.expect.equality(lhs:find("<A-", 1, true), nil)
      MiniTest.expect.equality(lhs:find("<M-", 1, true), nil)
      MiniTest.expect.equality(lhs:find("Space", 1, true), nil)
    end
  end
end

T["default waveform band height is 6+1+1 rows and stays configurable"] = function()
  config.setup({})
  MiniTest.expect.equality(config.current.waveform_rows, 6)
  MiniTest.expect.equality(config.waveform_height(), 8)
  config.setup({ waveform_rows = 2, waveform_span_rows = 0, waveform_time_rows = 1 })
  MiniTest.expect.equality(config.waveform_height(), 3)
  config.setup({})
end

return T

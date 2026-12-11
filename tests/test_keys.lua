-- Key table as data (single prefix scheme, ORDER 9) and waveform
-- band defaults.

local keys = require("hljod.keys")
local config = require("hljod.config")

local T = MiniTest.new_set()

T["default prefix scheme: apostrophe prefix, memorable suffixes"] = function()
  config.setup({})
  local effective = keys.effective()
  MiniTest.expect.equality(effective.play_pause, "'<Space>")
  MiniTest.expect.equality(effective.play_from_line, "'<CR>")
  MiniTest.expect.equality(effective.seek_back_3, "'h")
  MiniTest.expect.equality(effective.seek_forward_3, "'l")
  MiniTest.expect.equality(effective.loop_toggle, "'b")
  MiniTest.expect.equality(effective.loop_shift_back, "'k")
  MiniTest.expect.equality(effective.loop_shift_forward, "'j")
  MiniTest.expect.equality(effective.follow_toggle, "'f")
  MiniTest.expect.equality(effective.speed_70, "'7")
  MiniTest.expect.equality(effective.speed_100, "'0")
  MiniTest.expect.equality(effective.speed_140, "'8")
  MiniTest.expect.equality(effective.speed_step_up, "'+")
  MiniTest.expect.equality(effective.speed_step_down, "'-")
  MiniTest.expect.equality(effective.play_from_start, "'r")
  MiniTest.expect.equality(effective.stop, "'s")
  MiniTest.expect.equality(effective.help, "'.")
end

T["no Cmd or Alt combos in the default scheme"] = function()
  config.setup({})
  for _, lhs in pairs(keys.effective()) do
    MiniTest.expect.equality(lhs:find("<D-", 1, true), nil)
    MiniTest.expect.equality(lhs:find("<A-", 1, true), nil)
    MiniTest.expect.equality(lhs:find("<M-", 1, true), nil)
  end
end

T["every action has a description for which-key and help"] = function()
  for action in pairs(keys.suffixes) do
    MiniTest.expect.equality(type(keys.descriptions[action]), "string")
  end
end

T["prefix is configurable"] = function()
  config.setup({ keys_prefix = "<leader>j" })
  MiniTest.expect.equality(keys.effective().play_pause, "<leader>j<Space>")
  MiniTest.expect.equality(keys.effective().loop_toggle, "<leader>jb")
  config.setup({})
end

T["help window lists the whole table and closes with q"] = function()
  local hljod = require("hljod")
  hljod.setup({})
  local win = hljod.help()
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), true)
  local buf = vim.api.nvim_win_get_buf(win)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local joined = table.concat(lines, "\n")
  MiniTest.expect.equality(joined:find("play/pause", 1, true) ~= nil, true)
  MiniTest.expect.equality(joined:find("'<Space>", 1, true) ~= nil, true)
  local qmap = vim.fn.maparg("q", "n", false, true)
  MiniTest.expect.equality(pcall(qmap.callback), true)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["help window height accounts for wrapped lines in narrow windows (H6)"] = function()
  local hljod = require("hljod")
  local help = require("hljod.help")
  hljod.setup({})
  local saved_columns = vim.o.columns
  vim.o.columns = 40
  local win = hljod.help()
  local width = vim.api.nvim_win_get_width(win)
  local needed = 0
  for _, line in ipairs(help.lines()) do
    needed = needed + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
  end
  MiniTest.expect.equality(vim.api.nvim_win_get_height(win) >= math.min(needed, vim.o.lines - 4), true)
  local qmap = vim.fn.maparg("q", "n", false, true)
  pcall(qmap.callback)
  vim.o.columns = saved_columns
end

T["default waveform band height is 6+1+1 rows and stays configurable"] = function()
  config.setup({})
  MiniTest.expect.equality(config.current.waveform_rows, 6)
  MiniTest.expect.equality(config.waveform_height(), 8)
  config.setup({ waveform_rows = 2, waveform_span_rows = 0, waveform_time_rows = 1 })
  MiniTest.expect.equality(config.waveform_height(), 3)
  config.setup({})
end

T["every default suffix is reachable without Shift or Option (ORDER 10)"] = function()
  -- Allowed suffixes on a Swedish Mac keyboard: lowercase a-z, digits,
  -- <Space>, <CR>, and the unshifted punctuation . , - + ' (plus/minus
  -- are unshifted on Swedish layout; ? needs Shift and [ ] need Option,
  -- so they are not allowed here).
  local allowed_punct = { ["."] = true, [","] = true, ["-"] = true, ["+"] = true }
  config.setup({})
  local prefix = config.current.keys_prefix
  for action, lhs in pairs(keys.effective()) do
    MiniTest.expect.equality(lhs:sub(1, #prefix), prefix, { fail_reason = action .. " must start with the prefix" })
    local suffix = lhs:sub(#prefix + 1)
    local ok = suffix == "<Space>"
      or suffix == "<CR>"
      or allowed_punct[suffix] == true
      or (suffix:match("^[a-z]$") ~= nil)
      or (suffix:match("^[0-9]$") ~= nil)
    MiniTest.expect.equality(ok, true, { fail_reason = action .. " suffix " .. suffix .. " needs Shift/Option" })
  end
end

T["which-key group is registered buffer-locally (H2)"] = function()
  config.setup({})
  local recorded = nil
  local previous = package.loaded["which-key"]
  package.loaded["which-key"] = {
    add = function(specs)
      recorded = specs
    end,
  }
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, { play_pause = function() end })
  package.loaded["which-key"] = previous
  MiniTest.expect.equality(recorded ~= nil, true)
  MiniTest.expect.equality(recorded[1][1], config.current.keys_prefix)
  MiniTest.expect.equality(recorded[1].buffer, buf)
  MiniTest.expect.equality(recorded[1].group, "+hljod")
  vim.cmd("bwipeout! " .. buf)
end

return T

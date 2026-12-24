-- Key table as data (single prefix scheme) and waveform
-- band defaults.

local keys = require("hljod.keys")
local config = require("hljod.config")
local status = require("hljod.status")
local help = require("hljod.help")

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      vim.cmd("silent! %bwipeout!") -- an earlier file may leave buffers, one of them a *_proof.txt
    end,
  },
})

--- Actions that record which action fired (or are inert no-ops).
--- @param fired table? table for per-action recording
local function stub_actions(fired)
  local actions = {}
  for action in pairs(keys.suffixes) do
    actions[action] = function()
      if fired then
        fired[action] = true
      end
    end
  end
  return actions
end

T["default prefix scheme: localleader prefix, memorable suffixes"] = function()
  config.setup({})
  local effective = keys.effective()
  MiniTest.expect.equality(config.current.keys_prefix, "<localleader>")
  MiniTest.expect.equality(effective.play_pause, "<localleader><Space>")
  MiniTest.expect.equality(effective.play_from_line, "<localleader><CR>")
  MiniTest.expect.equality(effective.seek_back_3, "<localleader>h")
  MiniTest.expect.equality(effective.seek_forward_3, "<localleader>l")
  MiniTest.expect.equality(effective.loop_toggle, "<localleader>b")
  MiniTest.expect.equality(effective.loop_shift_back, "<localleader>k")
  MiniTest.expect.equality(effective.loop_shift_forward, "<localleader>j")
  MiniTest.expect.equality(effective.follow_toggle, "<localleader>f")
  MiniTest.expect.equality(effective.speed_70, "<localleader>7")
  MiniTest.expect.equality(effective.speed_100, "<localleader>0")
  MiniTest.expect.equality(effective.speed_140, "<localleader>8")
  MiniTest.expect.equality(effective.speed_step_up, "<localleader>+")
  MiniTest.expect.equality(effective.speed_step_down, "<localleader>-")
  MiniTest.expect.equality(effective.play_from_start, "<localleader>r")
  MiniTest.expect.equality(effective.stop, "<localleader>s")
  MiniTest.expect.equality(effective.help, "<localleader>.")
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

T["prefix is configurable (' and <leader>h)"] = function()
  config.setup({ keys_prefix = "<leader>j" })
  MiniTest.expect.equality(keys.effective().play_pause, "<leader>j<Space>")
  MiniTest.expect.equality(keys.effective().loop_toggle, "<leader>jb")
  config.setup({ keys_prefix = "'" })
  MiniTest.expect.equality(keys.effective().play_pause, "'<Space>")
  MiniTest.expect.equality(keys.effective().loop_toggle, "'b")
  config.setup({})
end

T["default prefix is <localleader> and no hljod mappings under '"] = function()
  config.setup({})
  MiniTest.expect.equality(config.current.keys_prefix, "<localleader>")
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  vim.api.nvim_set_current_buf(buf)
  for action, lhs in pairs(keys.effective()) do
    local m = vim.fn.maparg(lhs, "n", false, true)
    MiniTest.expect.equality(vim.tbl_isempty(m), false, { fail_reason = action .. " must be mapped at " .. lhs })
    MiniTest.expect.equality(m.buffer, 1, { fail_reason = action .. " must be buffer-local" })
  end
  local maps = vim.api.nvim_buf_get_keymap(buf, "n")
  for _, m in ipairs(maps) do
    MiniTest.expect.equality(
      m.lhs:find("^'") == nil,
      true,
      { fail_reason = "no hljod mapping under ' (lhs " .. m.lhs .. ")" }
    )
  end
  vim.cmd("bwipeout! " .. buf)
end

T["§ is multibyte: mappings, which-key group, winbar reminder and help text"] = function()
  config.setup({ keys_prefix = "§" })
  local prefix = config.current.keys_prefix
  MiniTest.expect.equality(#prefix, 2, "§ is two bytes in UTF-8")
  MiniTest.expect.equality(vim.fn.strdisplaywidth(prefix), 1, "§ displays one column")
  local effective = keys.effective()
  for action, lhs in pairs(effective) do
    MiniTest.expect.equality(lhs:sub(1, #prefix), prefix, { fail_reason = action .. " must start with the prefix" })
    MiniTest.expect.equality(lhs:sub(#prefix + 1), keys.suffixes[action], { fail_reason = action .. " suffix" })
  end
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  vim.api.nvim_set_current_buf(buf)
  for action, lhs in pairs(effective) do
    local m = vim.fn.maparg(lhs, "n", false, true)
    MiniTest.expect.equality(vim.tbl_isempty(m), false, { fail_reason = action .. " must be mapped at " .. lhs })
    MiniTest.expect.equality(m.buffer, 1, { fail_reason = action .. " must be buffer-local" })
  end
  -- which-key group under the multibyte prefix
  local recorded = nil
  local previous = package.loaded["which-key"]
  package.loaded["which-key"] = {
    add = function(specs)
      recorded = specs
    end,
  }
  local buf2 = vim.api.nvim_create_buf(false, true)
  keys.apply(buf2, stub_actions(nil))
  package.loaded["which-key"] = previous
  MiniTest.expect.equality(recorded ~= nil, true)
  MiniTest.expect.equality(recorded[1][1], prefix)
  MiniTest.expect.equality(recorded[1].buffer, buf2)
  MiniTest.expect.equality(recorded[1].group, "+hljod")
  -- winbar reminder uses the prefix
  local text = status.format({ loop_on = false, speed_cache = 1 } --[[@as any]])
  MiniTest.expect.equality(text:find(config.current.keys_prefix .. "b loop", 1, true) ~= nil, true)
  MiniTest.expect.equality(text:find(config.current.keys_prefix .. "h/l ±3s", 1, true) ~= nil, true)
  -- help text lists §-prefixed lhs
  local joined = table.concat(help.lines(), "\n")
  MiniTest.expect.equality(joined:find("Prefix: " .. config.current.keys_prefix, 1, true) ~= nil, true)
  MiniTest.expect.equality(joined:find(config.current.keys_prefix .. "<Space>", 1, true) ~= nil, true)
  vim.cmd("bwipeout! " .. buf)
  vim.cmd("bwipeout! " .. buf2)
end

T["mappings trigger in headless nvim via nvim_feedkeys with <localleader>"] = function()
  config.setup({ keys_prefix = "§" })
  local buf = vim.api.nvim_create_buf(false, true)
  local fired = {}
  keys.apply(buf, stub_actions(fired))
  vim.api.nvim_set_current_buf(buf)
  local lhs = keys.effective().seek_back_3
  MiniTest.expect.equality(lhs, "§h")
  vim.api.nvim_feedkeys(lhs, "mtx", false)
  local ok = vim.wait(1000, function()
    return fired.seek_back_3 ~= nil
  end, 20)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(fired.seek_back_3, true)
  vim.cmd("bwipeout! " .. buf)
end

T["prefix ' gives the same setup and the known cost applies"] = function()
  config.setup({ keys_prefix = "'" })
  local effective = keys.effective()
  MiniTest.expect.equality(effective.play_pause, "'<Space>")
  MiniTest.expect.equality(effective.seek_back_3, "'h")
  local recorded = nil
  local previous = package.loaded["which-key"]
  package.loaded["which-key"] = {
    add = function(specs)
      recorded = specs
    end,
  }
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  package.loaded["which-key"] = previous
  MiniTest.expect.equality(recorded[1][1], "'")
  local text = status.format({ loop_on = false, speed_cache = 1 } --[[@as any]])
  MiniTest.expect.equality(text:find("'b loop", 1, true) ~= nil, true)
  local joined = table.concat(help.lines(), "\n")
  MiniTest.expect.equality(joined:find("'<Space>", 1, true) ~= nil, true)
  vim.cmd("bwipeout! " .. buf)
  config.setup({})
end

T["prefix <leader>h gives the same setup"] = function()
  config.setup({ keys_prefix = "<leader>h" })
  local effective = keys.effective()
  MiniTest.expect.equality(effective.play_pause, "<leader>h<Space>")
  local recorded = nil
  local previous = package.loaded["which-key"]
  package.loaded["which-key"] = {
    add = function(specs)
      recorded = specs
    end,
  }
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  package.loaded["which-key"] = previous
  MiniTest.expect.equality(recorded[1][1], "<leader>h")
  local text = status.format({ loop_on = false, speed_cache = 1 } --[[@as any]])
  MiniTest.expect.equality(text:find("<leader>hb loop", 1, true) ~= nil, true)
  local joined = table.concat(help.lines(), "\n")
  MiniTest.expect.equality(joined:find("<leader>h<Space>", 1, true) ~= nil, true)
  vim.cmd("bwipeout! " .. buf)
  config.setup({})
end

T["an individual suffix can be changed in setup()"] = function()
  config.setup({ keys = { seek_back_3 = "x" } })
  MiniTest.expect.equality(keys.effective().seek_back_3, "x")
  config.setup({ keys = { help = false } })
  MiniTest.expect.equality(keys.effective().help, false)
  config.setup({ keys = { play_pause = "gg" } })
  MiniTest.expect.equality(keys.effective().play_pause, "gg")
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
  MiniTest.expect.equality(joined:find(config.current.keys_prefix .. "<Space>", 1, true) ~= nil, true)
  local qmap = vim.fn.maparg("q", "n", false, true)
  MiniTest.expect.equality(pcall(qmap.callback), true)
  MiniTest.expect.equality(vim.api.nvim_win_is_valid(win), false)
end

T["help window height accounts for wrapped lines in narrow windows"] = function()
  local hljod = require("hljod")
  local help_mod = require("hljod.help")
  hljod.setup({})
  local saved_columns = vim.o.columns
  vim.o.columns = 40
  local win = hljod.help()
  local width = vim.api.nvim_win_get_width(win)
  local needed = 0
  for _, line in ipairs(help_mod.lines()) do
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

T["every default suffix is reachable without Option on a Swedish Mac keyboard"] = function()
  -- Allowed suffixes on a Swedish Mac keyboard: letters, digits,
  -- <Space>, <CR>, and the punctuation . , - + '. Keys that need Option
  -- there ([ ] { } and the like) are out: they are awkward to type and
  -- differ between terminals and Neovide.
  local allowed_punct = { ["."] = true, [","] = true, ["-"] = true, ["+"] = true, ["'"] = true }
  config.setup({})
  local prefix = config.current.keys_prefix
  for action, lhs in pairs(keys.effective()) do
    MiniTest.expect.equality(lhs:sub(1, #prefix), prefix, { fail_reason = action .. " must start with the prefix" })
    local suffix = lhs:sub(#prefix + 1)
    local ok = suffix == "<Space>"
      or suffix == "<CR>"
      or allowed_punct[suffix] == true
      or (suffix:match("^[A-Za-z]$") ~= nil)
      or (suffix:match("^[0-9]$") ~= nil)
    MiniTest.expect.equality(ok, true, { fail_reason = action .. " suffix " .. suffix .. " needs Option" })
  end
end

T["which-key group is registered buffer-locally"] = function()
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

T["notify table warns on unknown keys"] = function()
  local warnings = {}
  local orig = vim.notify
  vim.notify = function(msg, level)
    if level == vim.log.levels.WARN then
      warnings[#warnings + 1] = msg
    end
  end
  config.setup({ notify = { loops = false } })
  vim.notify = orig
  MiniTest.expect.equality(#warnings, 1)
  MiniTest.expect.equality(warnings[1]:find("loops", 1, true) ~= nil, true)
  MiniTest.expect.equality(warnings[1]:find("speed, loop, seek, follow", 1, true) ~= nil, true)
  config.setup({})
end

T["seek and speed amounts are configurable and validated"] = function()
  for _, bad in ipairs({
    { seek_back_seconds = 0 },
    { seek_forward_seconds = -1 },
    { seek_back_seconds = "3" },
    { speed_step_percent = 0 },
    { speed_presets = { 70, 100 } },
    { speed_presets = { 70, 100, "x" } },
    { speed_presets = { 70, 100, 0 } },
  }) do
    MiniTest.expect.error(function()
      config.setup(bad)
    end)
  end
  MiniTest.expect.no_error(function()
    config.setup({ seek_back_seconds = 2.5, seek_forward_seconds = 5, speed_presets = { 60, 90, 150 } })
  end)
  config.setup({})
  MiniTest.expect.equality(config.current.seek_back_seconds, 3)
  MiniTest.expect.equality(config.current.seek_forward_seconds, 3)
  MiniTest.expect.equality(config.current.speed_presets, { 70, 100, 140 })
  MiniTest.expect.equality(config.current.speed_step_percent, 3)
end

T["descriptions, help and winbar show the configured amounts"] = function()
  config.setup({
    seek_back_seconds = 2.5,
    seek_forward_seconds = 5,
    speed_presets = { 60, 90, 150 },
    speed_step_percent = 5,
  })
  MiniTest.expect.equality(keys.describe("seek_back_3"), "seek back 2.5 s")
  MiniTest.expect.equality(keys.describe("seek_forward_3"), "seek forward 5 s")
  MiniTest.expect.equality(keys.describe("speed_70"), "speed 60%")
  MiniTest.expect.equality(keys.describe("speed_140"), "speed 150%")
  MiniTest.expect.equality(keys.describe("speed_step_up"), "speed +5 percentage points")
  local joined = table.concat(help.lines(), "\n")
  MiniTest.expect.equality(joined:find("seek back 2.5 s", 1, true) ~= nil, true)
  MiniTest.expect.equality(joined:find("speed 90%", 1, true) ~= nil, true)
  local text = status.format({ loop_on = false, speed_cache = 1 } --[[@as any]])
  MiniTest.expect.equality(text:find("h/l -2.5/+5s", 1, true) ~= nil, true)
  -- The mapping description carries the configured amount.
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  local map = vim.fn.maparg(keys.effective().seek_forward_3, "n", false, true)
  vim.api.nvim_set_current_buf(buf)
  map = vim.fn.maparg(keys.effective().seek_forward_3, "n", false, true)
  MiniTest.expect.equality(map.desc, "hljod: seek forward 5 s")
  vim.cmd("bwipeout! " .. buf)
  config.setup({})
end

T["the historical action names still take overrides"] = function()
  config.setup({ keys = { seek_back_3 = "x", seek_forward_3 = "y", speed_70 = false } })
  local effective = keys.effective()
  MiniTest.expect.equality(effective.seek_back_3, "x")
  MiniTest.expect.equality(effective.seek_forward_3, "y")
  MiniTest.expect.equality(effective.speed_70, false)
  config.setup({})
end

-- A mapping that is not ours when the plugin lets go of the buffer stays (restore takes away only
-- what it set), and what was there before comes back only when ours was still there.

local function map_of(buf, lhs)
  return vim.api.nvim_buf_call(buf, function()
    return vim.fn.maparg(lhs, "n", false, true)
  end)
end

T["restore takes away only its own mappings: one the user put on the key since stays"] = function()
  config.setup({})
  local buf = vim.api.nvim_create_buf(false, true)
  keys.apply(buf, stub_actions(nil))
  local lhs = keys.effective().play_pause
  local other = keys.effective().stop
  vim.keymap.set("n", lhs, "<Cmd>let g:mine = 1<CR>", { buffer = buf, desc = "theirs" })
  keys.restore(buf)
  MiniTest.expect.equality(map_of(buf, lhs).desc, "theirs")
  MiniTest.expect.equality(map_of(buf, other), {}, "the keys that are still ours are taken away")
  vim.cmd("bwipeout! " .. buf)
end

T["restore puts back what was on the key before, and a replacement of ours is not overwritten by it"] = function()
  config.setup({})
  local buf = vim.api.nvim_create_buf(false, true)
  local lhs, other = keys.effective().play_pause, keys.effective().stop
  vim.keymap.set("n", lhs, "<Cmd>let g:before = 1<CR>", { buffer = buf, desc = "before" })
  vim.keymap.set("n", other, "<Cmd>let g:before = 2<CR>", { buffer = buf, desc = "before2" })
  keys.apply(buf, stub_actions(nil))
  -- the user replaces ours on one key, and takes ours away on the other
  vim.keymap.set("n", lhs, "<Cmd>let g:mine = 1<CR>", { buffer = buf, desc = "theirs" })
  vim.keymap.del("n", other, { buffer = buf })
  keys.restore(buf)
  MiniTest.expect.equality(map_of(buf, lhs).desc, "theirs")
  MiniTest.expect.equality(map_of(buf, other).desc, "before2")
  vim.cmd("bwipeout! " .. buf)
end

T["restore after nothing was replaced: ours go, what was there before comes back"] = function()
  config.setup({})
  local buf = vim.api.nvim_create_buf(false, true)
  local lhs = keys.effective().play_pause
  vim.keymap.set("n", lhs, "<Cmd>let g:before = 1<CR>", { buffer = buf, desc = "before" })
  keys.apply(buf, stub_actions(nil))
  MiniTest.expect.equality(map_of(buf, lhs).desc:find("^hljod") ~= nil, true)
  keys.restore(buf)
  MiniTest.expect.equality(map_of(buf, lhs).desc, "before")
  vim.cmd("bwipeout! " .. buf)
end

return T

--# selene: allow(global_usage)
-- :checkhealth hljod: what is an error, what is a warning, and that a missing tool or plugin
-- the plugin works without is never an error.
local health = require("hljod.health")
local hljod = require("hljod")

local eq = MiniTest.expect.equality

local OPTIONAL = { "mini.diff", "which-key", "nvim-surround", "luasnip" }
local KINDS = { "start", "ok", "warn", "error", "info" }
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { health = {}, loaded = {}, exepath = vim.fn.exepath, diff = _G.MiniDiff }
      for _, kind in ipairs(KINDS) do
        saved.health[kind] = vim.health[kind]
      end
      for _, name in ipairs(OPTIONAL) do
        saved.loaded[name] = package.loaded[name]
      end
      hljod.setup({})
    end,
    post_case = function()
      for _, kind in ipairs(KINDS) do
        vim.health[kind] = saved.health[kind]
      end
      for _, name in ipairs(OPTIONAL) do
        package.loaded[name], package.preload[name] = saved.loaded[name], nil
      end
      vim.fn.exepath, _G.MiniDiff = saved.exepath, saved.diff
      hljod.setup({})
    end,
  },
})

--- What check() reports, as "kind: message" lines, with the tools and plugins present or not.
local function report(present)
  vim.fn.exepath = function(tool)
    return present and "/bin/" .. tool or ""
  end
  _G.MiniDiff = present and {} or nil
  for _, name in ipairs(OPTIONAL) do
    package.loaded[name], package.preload[name] = nil, nil
    if present then
      package.loaded[name] = {}
    else
      package.preload[name] = function()
        error("not installed")
      end
    end
  end
  local lines = {}
  for _, kind in ipairs(KINDS) do
    vim.health[kind] = function(message)
      lines[#lines + 1] = kind .. ": " .. message
    end
  end
  health.check()
  return lines
end

local function of(lines, kind)
  return vim.tbl_filter(function(line)
    return vim.startswith(line, kind .. ":")
  end, lines)
end

T["everything present: no warning and no error"] = function()
  local lines = report(true)
  eq(of(lines, "error"), {})
  eq(of(lines, "warn"), {})
end

T["nothing present: only mpv is an error"] = function()
  local lines = report(false)
  local errors = of(lines, "error")
  eq(#errors, 1)
  eq(errors[1]:find("mpv", 1, true) ~= nil, true)
  -- ffmpeg and mini.diff
  eq(#of(lines, "warn"), 2)
end

T["what is turned off is not warned about; a chosen LuaSnip that is missing is"] = function()
  hljod.setup({ waveform_editor = false, diff_overlay = false })
  eq(of(report(false), "warn"), {})
  hljod.setup({ snippet_engine = "luasnip", waveform_editor = false, diff_overlay = false })
  local warnings = of(report(false), "warn")
  eq(#warnings, 1)
  eq(warnings[1]:find("LuaSnip", 1, true) ~= nil, true)
end

T["unknown settings and actions are warnings"] = function()
  hljod.setup({ follow_curso = true, keys = { play_paus = "x" } })
  local warnings = of(report(true), "warn")
  eq(warnings, {
    'warn: Unknown setting "follow_curso" is ignored',
    'warn: Unknown action in keys "play_paus" is ignored',
  })
end

T["the settings with a nil default are known, and a command that cannot be run is a warning"] = function()
  hljod.setup({ loop_shift_seconds = 5, hljod_command = { "/no/such/program" }, annotation_codes = "/no/codes.txt" })
  local warnings = of(report(true), "warn")
  eq(#warnings, 2)
  eq(warnings[1]:find("hljod_command", 1, true) ~= nil, true)
  eq(warnings[2]:find("annotation_codes", 1, true) ~= nil, true)
end

T["a mini.diff that is installed but not set up is a warning"] = function()
  report(true)
  _G.MiniDiff = nil
  local lines = {}
  vim.health.warn = function(message)
    lines[#lines + 1] = message
  end
  health.check()
  eq(#lines, 1)
  eq(lines[1]:find("mini.diff is not set up", 1, true) ~= nil, true)
end

T["a setup() that stopped on a bad setting is an error, and nothing is called fine"] = function()
  eq(pcall(hljod.setup, { loop_seconds = -1 }), false)
  local lines = report(true)
  local errors = of(lines, "error")
  eq(#errors, 1)
  eq(errors[1]:find("loop_seconds", 1, true) ~= nil, true)
  eq(vim.tbl_contains(lines, "ok: No problems found"), false)
end

T["a positional item in setup is an unknown setting"] = function()
  hljod.setup({ "x" })
  eq(of(report(true), "warn"), { 'warn: Unknown setting "1" is ignored' })
end

T["a script of the command that is not there is a warning"] = function()
  hljod.setup({ hljod_command = { "nvim", "/no/such.py" } })
  eq(of(report(true), "warn"), { 'warn: hljod_command: "/no/such.py" cannot be read' })
end

return T

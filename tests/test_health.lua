-- :checkhealth hljod: what is an error, what is a warning, and that a missing tool or plugin
-- the plugin works without is never an error.
local config = require("hljod.config")
local health = require("hljod.health")
local hljod = require("hljod")

local eq = MiniTest.expect.equality

local OPTIONAL = { "mini.diff", "which-key", "nvim-surround", "luasnip" }
local KINDS = { "start", "ok", "warn", "error", "info" }
local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      saved = { health = {}, loaded = {}, exepath = vim.fn.exepath }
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
      vim.fn.exepath = saved.exepath
      hljod.setup({})
    end,
  },
})

--- What check() reports, as "kind: message" lines, with the tools and plugins present or not.
local function report(present)
  vim.fn.exepath = function(tool)
    return present and "/bin/" .. tool or ""
  end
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

return T

-- :checkhealth hljod. "error" is only for what the plugin does not work without.
local config = require("hljod.config")

local M = {}

local function has(module)
  return (pcall(require, module))
end

local function check_requirements()
  if vim.fn.has("nvim-0.12") == 1 then
    local v = vim.version()
    vim.health.ok(("Neovim %d.%d.%d"):format(v.major, v.minor, v.patch))
  else
    vim.health.error("hljod needs Neovim 0.12 or newer")
  end
  if config.failed then
    vim.health.error("setup() stopped on a bad setting: " .. config.failed, "Correct it and restart Neovim")
  elseif vim.fn.exists(":HljodStart") == 2 then
    vim.health.ok("setup() has been called")
  else
    vim.health.error("setup() has not been called", 'Add require("hljod").setup({}) to your configuration')
  end
  local mpv = vim.fn.exepath("mpv")
  if mpv ~= "" then
    vim.health.ok("mpv: " .. mpv)
  else
    vim.health.error("mpv is not on PATH: nothing can be played", "Install mpv")
  end
  local ffmpeg = vim.fn.exepath("ffmpeg")
  if ffmpeg ~= "" then
    vim.health.ok("ffmpeg: " .. ffmpeg)
  elseif config.waveform_height() > 0 then
    vim.health.warn("ffmpeg is not on PATH: the waveform in Neovim stays empty", "Install ffmpeg")
  else
    vim.health.info("ffmpeg is not on PATH (only the waveform needs it, and it is off)")
  end
end

local function check_optional()
  vim.health.start("hljod: optional plugins")
  local diff = has("mini.diff")
  -- The global is what mini.diff's setup() leaves behind.
  -- selene: allow(global_usage)
  local set_up = rawget(_G, "MiniDiff") ~= nil
  if diff and set_up then
    vim.health.ok("mini.diff: compare with the machine text")
  elseif diff and config.current.diff_overlay then
    vim.health.warn("mini.diff is not set up: no compare with the machine text", "See :help hljod-compare")
  elseif diff then
    vim.health.info("mini.diff is not set up (diff_overlay is off)")
  elseif config.current.diff_overlay then
    vim.health.warn("mini.diff is not installed: no compare with the machine text", {
      "Install mini.nvim, or set diff_overlay = false",
    })
  else
    vim.health.info("mini.diff is not installed (diff_overlay is off)")
  end
  for _, plugin in ipairs({
    { "which-key", "which-key.nvim: a menu of the keys as you type" },
    { "nvim-surround", "nvim-surround: the marks around a word" },
  }) do
    if has(plugin[1]) then
      vim.health.ok(plugin[2])
    else
      vim.health.info("Not installed, " .. plugin[2])
    end
  end
  if config.current.snippet_engine == "luasnip" then
    if has("luasnip") then
      vim.health.ok("LuaSnip: snippets for speaker lines")
    else
      vim.health.warn('snippet_engine is "luasnip" but LuaSnip is not installed: the built-in engine is used')
    end
  end
end

local function unknown(what, name, known)
  local near = vim.fn.matchfuzzy(known, name)[1]
  vim.health.warn(("Unknown %s %q is ignored"):format(what, name), near and ("Did you mean %q?"):format(near) or nil)
end

--- The keys of a table that may mix names and positions, in a fixed order.
local function names(t)
  local out = vim.tbl_keys(t)
  table.sort(out, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return out
end

-- Values are not checked here: setup() raises on a bad one.
local function check_configuration()
  vim.health.start("hljod: configuration")
  -- What is in config.current then is not what the user asked for.
  if config.failed then
    vim.health.info("Not checked: setup() stopped on a bad setting")
    return
  end
  local clean = true
  local settings = vim.list_extend(vim.tbl_keys(config.defaults), config.unset)
  for _, name in ipairs(names(config.current)) do
    if not vim.tbl_contains(settings, name) then
      clean = false
      unknown("setting", tostring(name), settings)
    end
  end
  local actions = vim.tbl_keys(require("hljod.keys").suffixes)
  for _, name in ipairs(names(config.current.keys)) do
    if not vim.tbl_contains(actions, name) then
      clean = false
      unknown("action in keys", tostring(name), actions)
    end
  end
  local command = config.current.hljod_command
  if command and vim.fn.executable(command[1]) ~= 1 then
    clean = false
    vim.health.warn(("hljod_command: %q cannot be run; :HljodInit! writes the file without it"):format(command[1]))
  end
  for index = 2, command and #command or 0 do
    ---@cast command -nil  (no rounds without one)
    if command[index]:match("%.py$") and vim.fn.filereadable(command[index]) ~= 1 then
      clean = false
      vim.health.warn(("hljod_command: %q cannot be read"):format(command[index]))
    end
  end
  local codes = config.current.annotation_codes
  if codes and vim.fn.filereadable(vim.fn.expand(codes)) ~= 1 then
    clean = false
    vim.health.warn(("annotation_codes: %q cannot be read; tags are free text"):format(codes))
  end
  if clean then
    vim.health.ok("No problems found")
  end
end

function M.check()
  vim.health.start("hljod")
  check_requirements()
  check_optional()
  check_configuration()
end

return M

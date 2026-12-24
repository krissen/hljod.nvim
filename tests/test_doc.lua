-- doc/hljod.txt is written by hand; this keeps it from drifting away from the code, both ways:
-- what the plugin has is tagged, what is tagged exists, and the help's own links resolve.
local config = require("hljod.config")
local hljod = require("hljod")

local eq = MiniTest.expect.equality
local root = vim.fn.getcwd()

--- The tags :helptags finds, from a copy of doc/ so that no doc/tags is left behind. The copy
--- lies in Neovim's own temporary directory.
local function read_tags()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  assert(vim.uv.fs_copyfile(root .. "/doc/hljod.txt", dir .. "/hljod.txt"))
  vim.cmd.helptags(dir)
  local tags = {}
  for _, line in ipairs(vim.fn.readfile(dir .. "/tags")) do
    tags[line:match("^[^\t]+")] = true
  end
  return tags
end

local function settings()
  return vim.list_extend(vim.tbl_keys(config.defaults), config.unset)
end

--- tag -> true for everything the plugin has that the help must tag.
local function wanted()
  hljod.setup({})
  local out = { HljodSegmentsChanged = true }
  for name in pairs(vim.api.nvim_get_commands({})) do
    if name:match("^Hljod") then
      out[":" .. name] = true
    end
  end
  for _, mode in ipairs({ "n", "x", "o" }) do
    for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
      if map.lhs:match("^<Plug>%(hljod%-") then
        out[map.lhs] = true
      end
    end
  end
  for _, name in ipairs(settings()) do
    out["hljod-config-" .. name] = true
  end
  for action in pairs(require("hljod.keys").suffixes) do
    out["hljod-action-" .. action] = true
  end
  for name, value in pairs(hljod) do
    if type(value) == "function" then
      out["hljod." .. name .. "()"] = true
    end
  end
  -- The loop group is defined when a loop is first shown; the others when their module loads.
  out["hl-" .. config.defaults.loop_range_hl] = true
  for name in pairs(vim.api.nvim_get_hl(0, {})) do
    if name:match("^Hljod") then
      out["hl-" .. name] = true
    end
  end
  return out
end

--- Whether a tag is of a kind that must name something in the code.
local function names_code(tag)
  for _, pattern in ipairs({
    "^:Hljod",
    "^<Plug>%(hljod%-",
    "^hljod%-config%-",
    "^hljod%-action%-",
    "^hljod%..*%(%)$",
    "^hl%-Hljod",
  }) do
    if tag:match(pattern) then
      return true
    end
  end
  return false
end

local function missing(from, in_)
  local out = {}
  for name in pairs(from) do
    if not in_[name] then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

local T = MiniTest.new_set()

T["everything the plugin has is tagged"] = function()
  eq(missing(wanted(), read_tags()), {})
end

T["every tag for a command, setting, action, function, mapping or group exists"] = function()
  local tags = {}
  for tag in pairs(read_tags()) do
    if names_code(tag) then
      tags[tag] = true
    end
  end
  eq(missing(tags, wanted()), {})
end

T["every link to the help's own tags resolves"] = function()
  local links = {}
  for _, line in ipairs(vim.fn.readfile(root .. "/doc/hljod.txt")) do
    for link in line:gmatch("|([^|%s]+)|") do
      if link:match("^:?[Hh]ljod") or link:match("^hl%-Hljod") or link:match("^<Plug>%(hljod%-") then
        links[link] = true
      end
    end
  end
  eq(next(links) ~= nil, true)
  eq(missing(links, read_tags()), {})
end

T["config.unset has every setting of the defaults table that is nil"] = function()
  local text = table.concat(vim.fn.readfile(root .. "/lua/hljod/config.lua"), "\n")
  local block = text:match("\nM%.defaults = {(.-)\n}")
  local written, known = {}, {}
  for name in block:gmatch("\n  ([%a_][%w_]*) =") do
    written[name] = true
  end
  for _, name in ipairs(settings()) do
    known[name] = true
  end
  eq(missing(written, known), {})
  eq(missing(known, written), {})
end

T["the defaults in the help are the defaults"] = function()
  local text = table.concat(vim.fn.readfile("doc/hljod.txt"), "\n")
  local defaults = require("hljod.config").defaults
  local seen = 0
  for name, value in text:gmatch("\n([%w_]+) = ([^\n]-) +%*hljod%-config%-") do
    -- A table too long for the line stands in a code block under it.
    if value == "{...}" then
      value = text:match("\n    " .. name .. " = (%b{})")
    end
    eq({ name, assert(loadstring("return " .. value))() }, { name, defaults[name] })
    seen = seen + 1
  end
  eq(seen, vim.tbl_count(defaults) + #require("hljod.config").unset)
end

return T

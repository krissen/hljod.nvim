-- The marks around a word, as surrounds of nvim-surround (lua/hljod/marks.lua, krissen/hljod.nvim#48).
-- Here nvim-surround is a stub of the interface that is relied on (the buffer options and the two
-- functions that read and write them, as nvim-surround 4.0.5 has them); test_marks_surround.lua
-- types the keys with the installed plugin.

local eq = MiniTest.expect.equality
local config = require("hljod.config")
local marks = require("hljod.marks")
local helpers = dofile("tests/helpers.lua")

local VAR = "nvim_surround_buffer_opts"

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      config.setup({})
      package.loaded["nvim-surround"] = nil
      package.loaded["nvim-surround.config"] = nil
      pcall(vim.api.nvim_del_augroup_by_name, "HljodMarks")
    end,
    post_case = function()
      for bufnr in pairs(vim.api.nvim_list_bufs()) do
        pcall(marks.detach, bufnr)
      end
      package.loaded["nvim-surround"] = nil
      package.loaded["nvim-surround.config"] = nil
      pcall(vim.api.nvim_del_augroup_by_name, "HljodMarks")
      config.setup({})
    end,
  },
})

--- nvim-surround as far as marks.lua uses it: `buffer_setup` merges into the options of the current
--- buffer (or a copy of the global ones), `get_opts` is what is in force. `user` is the global one.
local function stub(user)
  local plugin = { user = user or { surrounds = {}, aliases = {} }, calls = 0 }
  package.loaded["nvim-surround.config"] = {
    get_opts = function()
      return vim.b[0][VAR] or plugin.user
    end,
  }
  package.loaded["nvim-surround"] = {
    buffer_setup = function(opts)
      plugin.calls = plugin.calls + 1
      local base = vim.b[0][VAR] or plugin.user
      vim.b[0][VAR] = vim.tbl_deep_extend("force", base, opts)
    end,
  }
  return plugin
end

local function scratch()
  return vim.api.nvim_create_buf(false, true)
end

local function surrounds_of(bufnr)
  local opts = vim.b[bufnr][VAR]
  return opts and opts.surrounds or nil
end

-- ---------------------------------------------------------------------------
-- The setting

T["u and n are the defaults, with the arrows"] = function()
  local list = marks.effective()
  eq(#list, 2)
  eq({ list[1].key, list[1].before, list[1].after }, { "n", "↓", "↓" })
  eq({ list[2].key, list[2].before, list[2].after }, { "u", "↑", "↑" })
end

T["a user can add a mark, change a pair, or leave one out with false"] = function()
  config.setup({ marks = { x = { before = "«", after = "»", desc = "quote" }, n = false, u = { before = "⇑" } } })
  local by_key = {}
  for _, mark in ipairs(marks.effective()) do
    by_key[mark.key] = mark
  end
  eq(by_key.n, nil)
  eq(by_key.u.before, "⇑")
  eq(by_key.u.after, "↑")
  eq(by_key.x.after, "»")
end

T["the marks are validated like the other settings"] = function()
  local function bad(value, part)
    local ok, err = pcall(config.setup, { marks = value })
    eq(ok, false)
    eq(tostring(err):find(part, 1, true) ~= nil, true, { fail_reason = tostring(err) })
  end
  bad("u", "marks must be a table")
  bad({ uu = { before = "a", after = "a" } }, "must be one character")
  bad({ [1] = { before = "a", after = "a" } }, "must be one character")
  bad({ x = "↑" }, "marks.x must be a table")
  bad({ x = { before = "a" } }, "marks.x.after must be a non-empty string")
  bad({ x = { before = "", after = "a" } }, "marks.x.before must be a non-empty string")
  bad({ x = { before = "a\nb", after = "a" } }, "must be on one line")
  bad({ x = { before = "a", after = "a", desc = 3 } }, "marks.x.desc must be a string")
  eq(pcall(config.setup, { marks = { u = false, n = false } }), true)
  config.setup({})
end

T["the help lists the marks, and none that are left out"] = function()
  local text = table.concat(require("hljod.help").lines(), "\n")
  eq(text:find("ys{motion}u", 1, true) ~= nil, true)
  eq(text:find("↑word↑", 1, true) ~= nil, true)
  eq(text:find("↓word↓  lowered voice", 1, true) ~= nil, true)
  config.setup({ marks = { n = false } })
  text = table.concat(require("hljod.help").lines(), "\n")
  eq(text:find("↓word↓", 1, true), nil)
  config.setup({ marks = { n = false, u = false } })
  text = table.concat(require("hljod.help").lines(), "\n")
  eq(text:find("nvim-surround", 1, true), nil)
end

-- ---------------------------------------------------------------------------
-- With nvim-surround loaded

T["the marks are registered for the buffer, and for no other"] = function()
  local plugin = stub()
  local a, b = scratch(), scratch()
  marks.attach(a)
  eq(plugin.calls, 1)
  local surrounds = surrounds_of(a)
  eq(surrounds.u.add, { "↑", "↑" })
  eq(surrounds.n.add, { "↓", "↓" })
  eq(surrounds.u.find, "↑.-↑")
  eq(surrounds.u.delete, "^(↑)().-(↑)()$")
  eq(surrounds_of(b), nil)
  eq(vim.b[0][VAR], nil)
end

T["a pair is turned into patterns that are literal"] = function()
  stub()
  config.setup({ marks = { u = false, n = false, p = { before = "(*", after = "*)" } } })
  local a = scratch()
  marks.attach(a)
  eq(surrounds_of(a).p.find, "%(%*.-%*%)")
  eq(surrounds_of(a).p.delete, "^(%(%*)().-(%*%))()$")
end

T["a key the user has, in the global setup, is kept"] = function()
  local mine = { add = { "«", "»" } }
  local plugin = stub({ surrounds = { u = mine }, aliases = {} })
  local a = scratch()
  marks.attach(a)
  eq(surrounds_of(a).u, mine)
  eq(surrounds_of(a).n.add, { "↓", "↓" })
  eq(plugin.calls, 1)
end

T["a key the user has for the buffer is kept, and one the user switched off with false"] = function()
  local plugin = stub({ surrounds = { n = false }, aliases = {} })
  local a = scratch()
  vim.b[a][VAR] = { surrounds = { u = { add = { "<", ">" } }, n = false }, aliases = {} }
  local before = vim.b[a][VAR]
  marks.attach(a)
  eq(vim.b[a][VAR], before)
  eq(plugin.calls, 0)
end

T["an alias of nvim-surround is a key in force too"] = function()
  stub({ surrounds = {}, aliases = { u = "x" } })
  local a = scratch()
  marks.attach(a)
  eq(surrounds_of(a).u, nil)
  eq(surrounds_of(a).n.add, { "↓", "↓" })
end

T["with every mark left out nothing is registered"] = function()
  local plugin = stub()
  config.setup({ marks = { u = false, n = false } })
  local a = scratch()
  marks.attach(a)
  eq(plugin.calls, 0)
  eq(vim.b[a][VAR], nil)
end

T["a second attach does not take its own marks for the user's"] = function()
  local plugin = stub()
  local a = scratch()
  marks.attach(a)
  marks.attach(a)
  eq(plugin.calls, 2)
  eq(surrounds_of(a).u.add, { "↑", "↑" })
  eq(surrounds_of(a).n.add, { "↓", "↓" })
end

-- ---------------------------------------------------------------------------
-- Taking them away

T["detach puts the options of the buffer back as they were"] = function()
  stub()
  local a = scratch()
  marks.attach(a)
  marks.detach(a)
  eq(vim.b[a][VAR], nil)
  -- and the same when the buffer had options of its own
  local own = { surrounds = { c = { add = { "<c>", "</c>" } } }, aliases = {} }
  vim.b[a][VAR] = own
  marks.attach(a)
  eq(surrounds_of(a).u.add, { "↑", "↑" })
  eq(surrounds_of(a).c, own.surrounds.c)
  marks.detach(a)
  eq(vim.b[a][VAR], own)
end

T["detach takes away only what is still ours"] = function()
  stub()
  local a = scratch()
  marks.attach(a)
  -- the user (or another plugin) adds a surround for the buffer, and puts their own on the key n
  local opts = vim.b[a][VAR]
  opts.surrounds.c = { add = { "<c>", "</c>" } }
  opts.surrounds.n = { add = { "«", "»" } }
  vim.b[a][VAR] = opts
  marks.detach(a)
  local after = surrounds_of(a)
  eq(after.u, nil)
  eq(after.c.add, { "<c>", "</c>" })
  eq(after.n.add, { "«", "»" })
end

T["detach of a buffer that was never set up, or twice, changes nothing"] = function()
  stub()
  local a = scratch()
  vim.b[a][VAR] = { surrounds = { c = { add = { "<", ">" } } } }
  local before = vim.b[a][VAR]
  marks.detach(a)
  marks.detach(a)
  eq(vim.b[a][VAR], before)
end

T["detach of a buffer that has been wiped does not fail"] = function()
  stub()
  local a = scratch()
  marks.attach(a)
  vim.api.nvim_buf_delete(a, { force = true })
  marks.detach(a)
end

-- ---------------------------------------------------------------------------
-- nvim-surround loaded after the buffer

T["nothing is required, loaded or changed while nvim-surround is not loaded"] = function()
  local a = scratch()
  marks.attach(a)
  eq(package.loaded["nvim-surround"], nil)
  eq(package.loaded["nvim-surround.config"], nil)
  eq(vim.b[a][VAR], nil)
end

T["a manager that announces the load (User LazyLoad) gets the buffer set up at once"] = function()
  local a = scratch()
  marks.attach(a)
  local plugin = stub()
  vim.api.nvim_exec_autocmds("User", { pattern = "LazyLoad", data = "nvim-surround" })
  eq(plugin.calls, 1)
  eq(surrounds_of(a).u.add, { "↑", "↑" })
end

T["an event before the plugin is loaded does nothing, and the buffer is set up when it is"] = function()
  local a = scratch()
  marks.attach(a)
  vim.api.nvim_exec_autocmds("User", { pattern = "LazyLoad", data = "something-else" })
  eq(vim.b[a][VAR], nil)
  local plugin = stub()
  vim.api.nvim_exec_autocmds("SourcePost", { pattern = "x.lua" })
  eq(plugin.calls, 1)
end

T["a setup() that comes just after the plugin file is in the buffer too, without a timer"] = function()
  local a = scratch()
  marks.attach(a)
  -- the manager sources the plugin file first (nothing is loaded yet), and the configuration that
  -- calls setup() comes in the same tick
  vim.api.nvim_exec_autocmds("SourcePost", { pattern = "x.lua" })
  local plugin = stub()
  plugin.user.surrounds.c = { add = { "<c>", "</c>" } }
  helpers.wait_until(function()
    return surrounds_of(a) ~= nil
  end, "the buffer to be set up")
  eq(surrounds_of(a).u.add, { "↑", "↑" })
  eq(surrounds_of(a).c.add, { "<c>", "</c>" })
end

T["a buffer attached after the plugin has loaded is set up at once"] = function()
  local a = scratch()
  marks.attach(a)
  local plugin = stub()
  vim.api.nvim_exec_autocmds("User", { pattern = "LazyLoad", data = "nvim-surround" })
  local b = scratch()
  marks.attach(b)
  eq(plugin.calls, 2)
  eq(surrounds_of(b).n.add, { "↓", "↓" })
end

T["a buffer that is detached or wiped before the plugin loads is not set up"] = function()
  local a, b = scratch(), scratch()
  marks.attach(a)
  marks.attach(b)
  marks.detach(a)
  vim.api.nvim_buf_delete(b, { force = true })
  local plugin = stub()
  vim.api.nvim_exec_autocmds("User", { pattern = "LazyLoad", data = "nvim-surround" })
  eq(plugin.calls, 0)
  eq(vim.b[a][VAR], nil)
end

return T

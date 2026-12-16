-- The transcription marks that are put around a word, as surrounds of nvim-surround: `ysiwu` puts
-- `↑` around the word under the cursor, `viwSn` puts `↓`, `dsu` and `csun` take them away and change
-- them, all with dot repeat, as for any other surround. The marks are data: `config.marks`, a key
-- and the text before and after each. hljod has no operator of its own; without nvim-surround
-- nothing is registered and nothing is loaded.
--
-- What it relies on, read in nvim-surround 4.0.5 (lua/nvim-surround/config.lua):
--   * `require("nvim-surround").buffer_setup(opts)` merges `opts` into the options of the current
--     buffer, `vim.b.nvim_surround_buffer_opts`, and where there are none yet into a copy of the
--     global ones as they are at that moment (`merge_opts(get_opts(), opts)`, a deep extend that
--     lets `opts` win). So a later `setup()` is not seen by a buffer that has been set up, a
--     second `buffer_setup` adds to the first and replaces the same keys, and the plugin has no
--     way of taking a surround away again. The mappings (`ys`, `ds`, `cs`, ...) are global and read
--     the options of the buffer when the character after them is read, so nothing is mapped here.
--   * `require("nvim-surround.config").get_opts()` is what is in force in the current buffer: the
--     buffer's own options or else the global ones. A surround the user has on a key is in it, also
--     one that is `false`, and so is an alias.
-- A key that is in force is never replaced. Taking the marks away again puts the buffer's options
-- back as they were, or, when something was added to them since, takes away only the entries that
-- are still ours.
--
-- nvim-surround may be loaded after the buffer is attached (a plugin manager that loads it on its
-- keys, or on an event). `require` is not called for it until it is loaded: a waiting buffer is
-- set up when it has loaded, which is told by `User LazyLoad` (lazy.nvim, after the configuration
-- has run) and by `SourcePost` (any other manager; the configuration that comes after the plugin
-- file is waited for by one `vim.schedule`, which is not a timer), and then the buffer is set up
-- again once more so that a `setup()` that came just after is taken into it. Neither event is a
-- poll: when nvim-surround is never loaded the two autocommands stay and do nothing.

local config = require("hljod.config")

local M = {}

local GROUP = "HljodMarks"
local VAR = "nvim_surround_buffer_opts"

-- bufnr -> true for every buffer the marks are wanted in
local wanted = {}
-- bufnr -> { before = the options of the buffer before ours, after = and as they were right after,
-- keys = the keys that are ours }
local state = {}

--- The marks in force, sorted by key: { { key, before, after, desc }, ... }. A key set to false
--- is left out.
function M.effective()
  local out = {}
  for key, mark in pairs(config.current.marks or {}) do
    if type(mark) == "table" then
      out[#out + 1] = { key = key, before = mark.before, after = mark.after, desc = mark.desc or "" }
    end
  end
  table.sort(out, function(a, b)
    return a.key < b.key
  end)
  return out
end

--- The lines the key help shows for the marks.
function M.help_lines()
  local lines = {}
  for _, mark in ipairs(M.effective()) do
    local text = mark.before .. "word" .. mark.after
    lines[#lines + 1] =
      string.format("  %-18s %s%s", "ys{motion}" .. mark.key, text, mark.desc ~= "" and ("  " .. mark.desc) or "")
  end
  return lines
end

local function loaded()
  return package.loaded["nvim-surround"] ~= nil
end

--- The surround of nvim-surround for a mark: what it adds, and the patterns that find it again.
local function surround_of(mark)
  local before, after = vim.pesc(mark.before), vim.pesc(mark.after)
  return {
    add = { mark.before, mark.after },
    find = before .. ".-" .. after,
    delete = "^(" .. before .. ")().-(" .. after .. ")()$",
  }
end

--- Whether the key is in force in the current buffer: a surround of the user's, or an alias.
local function in_force(key)
  local ok, plugin_config = pcall(require, "nvim-surround.config")
  if not ok or type(plugin_config.get_opts) ~= "function" then
    return false
  end
  local ok_opts, opts = pcall(plugin_config.get_opts)
  if not ok_opts or type(opts) ~= "table" then
    return false
  end
  return (opts.surrounds ~= nil and opts.surrounds[key] ~= nil) or (opts.aliases ~= nil and opts.aliases[key] ~= nil)
end

--- Register the marks for the buffer with nvim-surround, which is loaded.
local function apply_now(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or state[bufnr] then
    return
  end
  vim.api.nvim_buf_call(bufnr, function()
    local before = vim.b[bufnr][VAR]
    local surrounds, keys = {}, {}
    for _, mark in ipairs(M.effective()) do
      if not in_force(mark.key) then
        surrounds[mark.key] = surround_of(mark)
        keys[#keys + 1] = mark.key
      end
    end
    if #keys == 0 then
      return
    end
    local ok = pcall(function()
      require("nvim-surround").buffer_setup({ surrounds = surrounds })
    end)
    if ok then
      state[bufnr] = { before = before, after = vim.b[bufnr][VAR], keys = keys }
    end
  end)
end

--- Take the marks of the buffer away again, and only what is still ours.
local function unapply(bufnr)
  local own = state[bufnr]
  state[bufnr] = nil
  if not own or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local current = vim.b[bufnr][VAR]
  if vim.deep_equal(current, own.after) then
    vim.b[bufnr][VAR] = own.before
    return
  end
  if type(current) ~= "table" or type(current.surrounds) ~= "table" then
    return
  end
  for _, key in ipairs(own.keys) do
    if vim.deep_equal(current.surrounds[key], own.after.surrounds[key]) then
      current.surrounds[key] = nil
    end
  end
  vim.b[bufnr][VAR] = current
end

--- Set up again the buffers that were set up, so that a global `setup()` that ran after the first
--- time is in them.
local function refresh()
  for bufnr in pairs(wanted) do
    if vim.api.nvim_buf_is_valid(bufnr) and state[bufnr] then
      unapply(bufnr)
      apply_now(bufnr)
    end
  end
end

--- nvim-surround has been loaded: set up the buffers that waited for it.
local function loaded_now()
  if not loaded() then
    return false
  end
  pcall(vim.api.nvim_del_augroup_by_name, GROUP)
  for bufnr in pairs(wanted) do
    apply_now(bufnr)
  end
  vim.schedule(refresh)
  return true
end

local function watch()
  if pcall(vim.api.nvim_get_autocmds, { group = GROUP }) and #vim.api.nvim_get_autocmds({ group = GROUP }) > 0 then
    return
  end
  local group = vim.api.nvim_create_augroup(GROUP, { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "LazyLoad",
    callback = loaded_now,
  })
  vim.api.nvim_create_autocmd("SourcePost", {
    group = group,
    callback = function()
      if not loaded_now() then
        -- the configuration of a manager that sources the plugin first comes after this event
        vim.schedule(function()
          if loaded() and next(wanted) ~= nil then
            loaded_now()
          end
        end)
      end
    end,
  })
end

--- Register the marks for a proofreading buffer: at once when nvim-surround is loaded, else when it
--- is.
function M.attach(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  M.detach(bufnr)
  if #M.effective() == 0 then
    return
  end
  wanted[bufnr] = true
  if loaded() then
    apply_now(bufnr)
  else
    watch()
  end
end

--- Take the marks away from the buffer, and only what is still ours.
function M.detach(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  wanted[bufnr] = nil
  unapply(bufnr)
end

return M

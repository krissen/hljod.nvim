-- Window-local UI state owned by a proofreading buffer. Keeps the user's value our line replaced, and puts
-- one back only where ours is still showing. Any other value is the user's, or the one Neovim gave the
-- window for the buffer in it, and stays.

local M = {}

-- saved[win][opt] = { own = <the user's value with that buffer>, bufnr = <owner bufnr> }
local saved = {}
-- active[win][opt] = bufnr while the buffer is actually shown in the window
local active = {}
-- users.win[win][opt] and users.buf[bufnr][opt] = the user's value our last one replaced there.
local users = { win = {}, buf = {} }

local function get_opt(win, opt)
  return vim.api.nvim_get_option_value(opt, { win = win, scope = "local" })
end

local function set_opt(win, opt, value)
  pcall(vim.api.nvim_set_option_value, opt, value, { win = win, scope = "local" })
end

--- True for a value of ours: status.format starts every line with this.
local function ours(value)
  return value:find("^ HLJOD ") ~= nil
end

--- `value` if it is the user's own. Neovim remembers window options per buffer and copies them to a split,
--- so ours turns up where nothing here set it: then what the user had with this buffer, else in this window.
local function users_value(win, bufnr, opt, value)
  if not ours(value) then
    return value
  end
  local kept = users.buf[bufnr] and users.buf[bufnr][opt]
  return kept or users.win[win] and users.win[win][opt] or ""
end

function M.activate(win, bufnr, opt)
  active[win] = active[win] or {}
  active[win][opt] = bufnr
end

function M.deactivate(win, bufnr, opt)
  local w = active[win]
  if not w then
    return
  end
  if bufnr ~= nil and w[opt] ~= bufnr then
    return
  end
  w[opt] = nil
  if next(w) == nil then
    active[win] = nil
  end
end

function M.is_active(win, bufnr, opt)
  return active[win] and active[win][opt] == bufnr
end

--- Keep the user's value (current, unless ours is there) and set a window-local option for bufnr.
function M.set(win, bufnr, opt, value)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  if not M.is_active(win, bufnr, opt) then
    return
  end
  saved[win] = saved[win] or {}
  local current = get_opt(win, opt)
  local entry = saved[win][opt]
  if entry == nil or entry.bufnr ~= bufnr then
    entry = { own = users_value(win, bufnr, opt, current), bufnr = bufnr }
    saved[win][opt] = entry
  elseif not ours(current) then
    -- The user set one over ours.
    entry.own = current
  end
  for kind, id in pairs({ win = win, buf = bufnr }) do
    users[kind][id] = users[kind][id] or {}
    users[kind][id][opt] = entry.own
  end
  if current ~= value then
    set_opt(win, opt, value)
  end
end

--- Forget what was saved for bufnr in a window, and take our value out of it.
function M.restore(win, bufnr, opt)
  local w = saved[win]
  if not w or not w[opt] then
    return
  end
  local entry = w[opt]
  if bufnr ~= nil and entry.bufnr ~= bufnr then
    return
  end
  w[opt] = nil
  if next(w) == nil then
    saved[win] = nil
  end
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  -- The window's own entry, not users.buf: two windows on one buffer may have had different values.
  if vim.api.nvim_win_get_buf(win) == entry.bufnr and ours(get_opt(win, opt)) then
    set_opt(win, opt, entry.own)
  else
    M.scrub(win, opt)
  end
end

--- Restore option in all windows where it was saved for bufnr, at detach.
function M.restore_all_for_buf(bufnr, opt)
  local wins = {}
  for win, opts in pairs(saved) do
    if opts[opt] and opts[opt].bufnr == bufnr then
      wins[#wins + 1] = win
    end
  end
  for _, win in ipairs(wins) do
    M.restore(win, bufnr, opt)
  end
end

--- Restore a window's saved option when it is showing a different buffer.
function M.restore_if_stale(win, current_bufnr, opt)
  local w = saved[win]
  if not w or not w[opt] then
    return
  end
  if w[opt].bufnr == current_bufnr then
    return
  end
  M.restore(win, w[opt].bufnr, opt)
end

--- Take our value out of a window that has nothing saved, so nothing else would.
function M.scrub(win, opt)
  if saved[win] and saved[win][opt] then
    return
  end
  local value = get_opt(win, opt)
  if ours(value) then
    set_opt(win, opt, users_value(win, vim.api.nvim_win_get_buf(win), opt, value))
  end
end

--- Apply opts(bufnr)->value for all windows currently showing bufnr.
function M.apply_for_buf(bufnr, opt, value)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.api.nvim_win_is_valid(win) then
      M.set(win, bufnr, opt, value)
    end
  end
end

return M

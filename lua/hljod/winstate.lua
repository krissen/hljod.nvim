-- Window-local UI state owned by a proofreading buffer.
-- Saves the previous value per window before setting, restores it when
-- the buffer leaves the window or on cleanup. Never leaves plugin state
-- in a window that is no longer showing the proofreading buffer.

local M = {}

-- saved[win][opt] = { prev = <value>, bufnr = <owner bufnr> }
local saved = {}
-- candidates[win][opt] = value seen at BufLeave (before buffer switch resets it)
local candidates = {}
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

--- Capture the current option value as the restore candidate for a window.
--- Call on BufLeave so we have the value before buffer-switch side effects.
function M.capture_candidate(win, opt)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local value = get_opt(win, opt)
  candidates[win] = candidates[win] or {}
  candidates[win][opt] = not ours(value) and value or nil
  -- It holds for this switch only: what the user sets afterwards is newer.
  vim.schedule(function()
    if candidates[win] then
      candidates[win][opt] = nil
    end
  end)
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

--- Save previous value (once) and set a window-local option for bufnr.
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
  if entry == nil then
    local cand = candidates[win] and candidates[win][opt]
    entry = { prev = users_value(win, bufnr, opt, cand or current), bufnr = bufnr }
    saved[win][opt] = entry
  elseif entry.bufnr == bufnr and not ours(current) then
    -- The user set one over ours: that is the one to put back.
    entry.prev = current
  end
  entry.bufnr = bufnr
  for kind, id in pairs({ win = win, buf = bufnr }) do
    users[kind][id] = users[kind][id] or {}
    users[kind][id][opt] = entry.prev
  end
  if current ~= value then
    set_opt(win, opt, value)
  end
end

--- Restore a window-local option if it was saved for bufnr. With `keep_users`, a value the user has set
--- over ours stays.
function M.restore(win, bufnr, opt, keep_users)
  local w = saved[win]
  if not w or not w[opt] then
    return
  end
  if bufnr ~= nil and w[opt].bufnr ~= bufnr then
    return
  end
  local prev = w[opt].prev
  w[opt] = nil
  if next(w) == nil then
    saved[win] = nil
  end
  if candidates[win] then
    candidates[win][opt] = nil
    if next(candidates[win]) == nil then
      candidates[win] = nil
    end
  end
  if vim.api.nvim_win_is_valid(win) and not (keep_users and not ours(get_opt(win, opt))) then
    set_opt(win, opt, prev)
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
    M.restore(win, bufnr, opt, true)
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

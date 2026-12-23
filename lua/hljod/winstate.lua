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
-- written[value] = the user's value that our `value` replaced.
local written = {}

local function get_opt(win, opt)
  return vim.api.nvim_get_option_value(opt, { win = win, scope = "local" })
end

local function set_opt(win, opt, value)
  pcall(vim.api.nvim_set_option_value, opt, value, { win = win, scope = "local" })
end

--- `value` if it is the user's own, else the one it replaced. Neovim remembers window options per buffer
--- and copies them to a split, so our value turns up where nothing here set it.
local function users_value(value)
  return written[value] or value
end

--- Capture the current option value as the restore candidate for a window.
--- Call on BufLeave so we have the value before buffer-switch side effects.
function M.capture_candidate(win, opt)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  candidates[win] = candidates[win] or {}
  local value = get_opt(win, opt)
  candidates[win][opt] = not written[value] and value or nil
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
  if saved[win][opt] == nil then
    local cand = candidates[win] and candidates[win][opt]
    local prev = cand ~= nil and cand or get_opt(win, opt)
    saved[win][opt] = { prev = users_value(prev), bufnr = bufnr }
  else
    saved[win][opt].bufnr = bufnr
  end
  written[value] = saved[win][opt].prev
  if get_opt(win, opt) ~= value then
    set_opt(win, opt, value)
  end
end

--- Restore a window-local option if it was saved for bufnr.
function M.restore(win, bufnr, opt)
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
  if vim.api.nvim_win_is_valid(win) then
    set_opt(win, opt, prev)
  end
end

--- Restore option in all windows where it was saved for bufnr.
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
  if written[value] then
    set_opt(win, opt, written[value])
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

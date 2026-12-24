-- Winbar status for proof windows: mode ("LISTEN" or
-- "LOOP mm:ss–mm:ss", plus "COMPARE" when the overlay is on), speed, and a short key reminder.
local config = require("hljod.config")
local winstate = require("hljod.winstate")

local M = {}

local function mmss(seconds)
  local total = math.floor((seconds or 0) + 0.5)
  return string.format("%02d:%02d", math.floor(total / 60), total % 60)
end
M.mmss = mmss

---@param session hljod.Session
function M.format(session)
  local prefix = config.current.keys_prefix
  local mode
  if session.state == "stopped" then
    mode = "STOPPED"
  elseif session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil then
    mode = "LOOP " .. mmss(session.loop_a) .. "–" .. mmss(session.loop_b)
  else
    mode = "LISTEN"
  end
  if session.compare_on then
    mode = mode .. " · COMPARE"
  end
  local speed = session.speed_cache or 1
  local percent = math.floor(speed * 100 + 0.5)
  local listened = ""
  if type(session.coverage_percent) == "number" then
    -- Rounded, but never 100 while something is left (99.5 % and above).
    local shown = math.floor(session.coverage_percent + 0.5)
    if shown >= 100 and session.coverage_percent < 100 then
      shown = 99
    end
    listened = string.format(" · listened %d %%", shown)
  end
  local back, forward = config.current.seek_back_seconds, config.current.seek_forward_seconds
  local seek = back == forward and string.format("±%gs", back) or string.format("-%g/+%gs", back, forward)
  return string.format(
    " HLJOD %s · %d%%%s · %s␣ pause · %sb loop · %sh/l %s · %s. help ",
    mode,
    percent,
    listened,
    prefix,
    prefix,
    prefix,
    seek,
    prefix
  )
end

--- Apply the winbar for a buffer in a window that is showing it.
---@param session hljod.Session
function M.apply_win(session, win)
  if not session or not session.bufnr or not vim.api.nvim_buf_is_valid(session.bufnr) then
    return
  end
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local text = M.format(session)
  local value = text:gsub("%%", "%%%%")
  winstate.activate(win, session.bufnr, "winbar")
  winstate.set(win, session.bufnr, "winbar", value)
end

--- Update the winbar of every window actively showing a session buffer.
---@param session hljod.Session
function M.update(session)
  if not session or not session.bufnr or not vim.api.nvim_buf_is_valid(session.bufnr) then
    return
  end
  local text = M.format(session)
  local value = text:gsub("%%", "%%%%")
  for _, win in ipairs(vim.fn.win_findbuf(session.bufnr)) do
    if vim.api.nvim_win_is_valid(win) and winstate.is_active(win, session.bufnr, "winbar") then
      winstate.set(win, session.bufnr, "winbar", value)
    end
  end
end

--- Clear the winbar for all windows where this buffer's status was set.
---@param session hljod.Session
function M.clear(session)
  if not session or not session.bufnr then
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(session.bufnr)) do
    winstate.deactivate(win, session.bufnr, "winbar")
  end
  winstate.restore_all_for_buf(session.bufnr, "winbar")
  -- A split of the buffer copied the line without saving anything.
  for _, win in ipairs(vim.fn.win_findbuf(session.bufnr)) do
    winstate.scrub(win, "winbar")
  end
end

--- Restore winbar for a buffer in one window (used on BufWinLeave).
function M.restore_win(win, bufnr)
  winstate.deactivate(win, bufnr, "winbar")
  winstate.restore(win, bufnr, "winbar")
end

return M

-- Winbar status for korr windows: mode ("LISTEN" or
-- "LOOP mm:ss–mm:ss"), speed, and a short key reminder.
local config = require("hljod.config")

local M = {}

local function mmss(seconds)
  local total = math.floor((seconds or 0) + 0.5)
  return string.format("%02d:%02d", math.floor(total / 60), total % 60)
end
M.mmss = mmss

function M.format(session)
  local prefix = config.current.keys_prefix
  local mode
  if session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil then
    mode = "LOOP " .. mmss(session.loop_a) .. "–" .. mmss(session.loop_b)
  else
    mode = "LISTEN"
  end
  local speed = session.speed_cache or 1
  local percent = math.floor(speed * 100 + 0.5)
  return string.format(
    " HLJOD %s · %d%% · %s␣ pause · %sb loop · %sh/l ±3s · %s. help ",
    mode,
    percent,
    prefix,
    prefix,
    prefix,
    prefix
  )
end

--- Update the winbar of every window showing a session buffer.
--- Cheap no-op when the rendered text is unchanged.
function M.update(session)
  if not session then
    return
  end
  local text = M.format(session)
  -- winbar is statusline syntax: a literal % must be written as %%.
  local value = text:gsub("%%", "%%%%")
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
        if vim.api.nvim_win_get_option(win, "winbar") ~= value then
          vim.api.nvim_win_set_option(win, "winbar", value)
        end
      end
    end
  end
end

--- Clear the winbar for every window showing a session buffer.
function M.clear(session)
  if not session then
    return
  end
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
        if vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_set_option, win, "winbar", "")
        end
      end
    end
  end
end

return M

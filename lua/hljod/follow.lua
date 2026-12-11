-- Current-line highlighting via extmark, and optional cursor following.
-- Highlight always tracks the heard line; the cursor only moves when the
-- follow toggle is on and loop mode is off (design points c and d).
local config = require("hljod.config")
local parser = require("hljod.parser")

local M = {}

local namespace_id = nil
function M.namespace()
  if not namespace_id then
    namespace_id = vim.api.nvim_create_namespace("hljod_current")
  end
  return namespace_id
end

function M.clear_buffer(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, M.namespace(), 0, -1)
  end
end

local function windows_for_buffer(bufnr)
  local windows = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      windows[#windows + 1] = win
    end
  end
  return windows
end
M.windows_for_buffer = windows_for_buffer

--- Set the cursor in every window showing bufnr. col0 is a byte column;
--- keep_column preserves each window's column (clamped to the line).
function M.set_cursor(bufnr, lnum, col0, keep_column)
  local lines = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)
  local line = lines[1] or ""
  for _, win in ipairs(windows_for_buffer(bufnr)) do
    local cursor = vim.api.nvim_win_get_cursor(win)
    local col = col0 or 0
    if keep_column then
      col = cursor[2]
    end
    if col > #line then
      col = #line
    end
    if col < 0 then
      col = 0
    end
    vim.api.nvim_win_set_cursor(win, { lnum, col })
  end
end

local function scroll_if_offscreen(win, lnum)
  vim.api.nvim_win_call(win, function()
    local top = vim.fn.line("w0")
    local bottom = vim.fn.line("w$")
    if lnum < top or lnum > bottom then
      vim.cmd("normal! zz")
    end
  end)
end

--- Called from the time-pos observer (already scheduled on the main loop).
--- Updates extmarks for every attached buffer and, when following, the cursor.
function M.on_time_pos(session)
  local entry = parser.line_for_time(session.time_table, session.last_time_pos or -1)
  local lnum = entry and entry.lnum or nil
  local changed = lnum ~= session.current_lnum
  session.current_lnum = lnum
  if not changed then
    return false
  end
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local ns = M.namespace()
      vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
      if lnum then
        vim.api.nvim_buf_set_extmark(bufnr, ns, lnum - 1, 0, {
          end_line = lnum - 1,
          end_col = #vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or 0,
          hl_group = config.current.hl_group,
        })
      end
      if changed and session.follow_cursor and not session.loop_on and lnum then
        M.set_cursor(bufnr, lnum, nil, true)
        for _, win in ipairs(windows_for_buffer(bufnr)) do
          scroll_if_offscreen(win, lnum)
        end
      end
    end
  end
  return changed
end

function M.clear_session(session)
  for bufnr in pairs(session.buffers) do
    M.clear_buffer(bufnr)
  end
  session.current_lnum = nil
end

-- Waveform redraw is driven from the same observer hook by player.lua,
-- which owns the session; follow only handles the korr buffers.

return M

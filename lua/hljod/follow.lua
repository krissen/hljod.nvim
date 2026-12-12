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

local loop_namespace_id = nil
function M.loop_namespace()
  if not loop_namespace_id then
    loop_namespace_id = vim.api.nvim_create_namespace("hljod_loop")
  end
  return loop_namespace_id
end

local function ensure_loop_hl()
  local name = config.current.loop_range_hl
  if name == "HljodLoopLine" then
    -- default=true: a user/colorscheme definition always wins.
    pcall(vim.api.nvim_set_hl, 0, name, { link = "Visual", default = true })
  end
end

--- Mark every korr line inside the loop span with its own highlight
--- group and a sign-column marker (ORDER 9 point 3). No-op when the
--- loop is off.
function M.apply_loop_range(session)
  ensure_loop_hl()
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, M.loop_namespace(), 0, -1)
      if session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil then
        local first = parser.line_for_time(session.time_table, session.loop_a) or session.time_table[1]
        local last = parser.line_for_time(session.time_table, session.loop_b - 1e-6) or first
        if last then
          for _, segment in ipairs(session.segments) do
            if segment.lnum == last.lnum and segment.parts then
              last = { lnum = segment.parts[#segment.parts].lnum }
            end
          end
        end
        local mode = config.current.loop_mark
        if first and last and mode ~= "none" then
          for lnum = first.lnum, last.lnum do
            local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
            local opts = {}
            if mode == "line" or mode == "both" then
              opts.end_line = lnum - 1
              opts.end_col = #line
              opts.hl_group = config.current.loop_range_hl
            end
            if mode == "sign" or mode == "both" then
              opts.sign_text = "▸"
              opts.sign_hl_group = config.current.loop_range_hl
              -- Below mini.diff's default sign priority (199) so the diff
              -- sign wins on the same row (N2).
              opts.priority = 150
            end
            vim.api.nvim_buf_set_extmark(bufnr, M.loop_namespace(), lnum - 1, 0, opts)
          end
        end
      end
    end
  end
end

function M.clear_loop_range(session)
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, M.loop_namespace(), 0, -1)
    end
  end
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
--- opts.move_cursor == false recomputes the marking only (used by
--- rebuild_table on text changes, which must never move the cursor, D1).
function M.on_time_pos(session, opts)
  local entry = parser.line_for_time(session.time_table, session.last_time_pos or -1)
  local lnum = entry and entry.lnum or nil
  local changed = lnum ~= session.current_lnum
  session.current_lnum = lnum
  if not changed then
    return false
  end
  local segment = nil
  if lnum then
    for _, candidate in ipairs(session.segments) do
      if candidate.lnum == lnum then
        segment = candidate
        break
      end
    end
  end
  local part_lnums = {}
  if segment and segment.parts then
    for _, part in ipairs(segment.parts) do
      part_lnums[#part_lnums + 1] = part.lnum
    end
  elseif lnum then
    part_lnums = { lnum }
  end
  for bufnr in pairs(session.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local ns = M.namespace()
      vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
      for _, part_lnum in ipairs(part_lnums) do
        vim.api.nvim_buf_set_extmark(bufnr, ns, part_lnum - 1, 0, {
          end_line = part_lnum - 1,
          end_col = #vim.api.nvim_buf_get_lines(bufnr, part_lnum - 1, part_lnum, false)[1] or 0,
          hl_group = config.current.hl_group,
        })
      end
      if
        changed
        and session.follow_cursor
        and not session.loop_on
        and lnum
        and not (opts and opts.move_cursor == false)
      then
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
  M.clear_loop_range(session)
  session.current_lnum = nil
end

-- Waveform redraw is driven from the same observer hook by player.lua,
-- which owns the session; follow only handles the korr buffers.

return M

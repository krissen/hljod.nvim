-- Current-line highlighting via extmark, and optional cursor following.
-- Highlight always tracks the heard line; the cursor only moves when the
-- follow toggle is on and loop mode is off (design points c and d).
local config = require("hljod.config")
local parser = require("hljod.parser")

local M = {}

--- Insert, replace or select mode is on, or the one-key normal mode of `<C-o>` from them
--- (`mode(1)` "niI", "niR", "niV").
function M.editing(mode)
  return mode:match("^[iRsS\19]") ~= nil or mode:match("^ni") ~= nil
end

--- Follow moves the cursor only when `mode(1)` is exactly "n": plain normal mode, a count or a
--- half-typed mapping included. Every other mode holds it, and the cursor goes to the heard line
--- by the first position event after the mode is left (`session.cursor_pending`). Why each:
---   i ic ix R Rv niI niR niV s S CTRL-S   text is being typed or a field is selected: it would
---                                         land on another line (the point of #38)
---   v V CTRL-V vs Vs CTRL-Vs              moving the cursor extends the selection, and the keys
---                                         that act on a visual range read it from the cursor
---   no nov noV noCTRL-V                   the motion of an operator would start from the other
---                                         line (`d` then `w`)
---   c cv                                  `:`, `/` and `?`: `.`, `+3` and the start of a search
---                                         mean the cursor line when Enter is pressed
---   r rm r?                               a prompt waits for a key; the keys that answer it are
---                                         not follow's to move under
---   t nt                                  a terminal buffer (never a proofreading buffer)
--- Unknown modes hold: moving the cursor under a mode nobody has thought about is the risk.
function M.moves_in(mode)
  return mode == "n"
end

--- The mode types text: insert or replace (select mode is a snippet's field or a selection
--- the user made, and is reached from insert mode or on purpose).
function M.typing(mode)
  return mode:match("^[iR]") ~= nil
end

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

--- Mark every proofreading line inside the loop span with its own highlight
--- group and a sign-column marker. No-op when the
--- loop is off.
---@param session hljod.Session
function M.apply_loop_range(session)
  ensure_loop_hl()
  local bufnr = session.bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, M.loop_namespace(), 0, -1)
  if not (session.loop_on and session.loop_a ~= nil and session.loop_b ~= nil) then
    return
  end
  local first = parser.line_for_time(session.time_table, session.loop_a) or session.time_table[1]
  ---@type { lnum: integer }?
  local last = parser.line_for_time(session.time_table, session.loop_b - 1e-6) or first
  if last then
    for _, segment in ipairs(session.segments) do
      if segment.lnum == last.lnum and segment.parts then
        last = { lnum = segment.parts[#segment.parts].lnum }
      end
    end
  end
  local mode = config.current.loop_mark
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if not (first and last and mode ~= "none") then
    return
  end
  local from_lnum = math.max(1, math.min(first.lnum, line_count))
  local to_lnum = math.max(1, math.min(last.lnum, line_count))
  for lnum = from_lnum, to_lnum do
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
      -- sign wins on the same row.
      opts.priority = 150
    end
    vim.api.nvim_buf_set_extmark(bufnr, M.loop_namespace(), lnum - 1, 0, opts)
  end
end

---@param session hljod.Session
function M.clear_loop_range(session)
  local bufnr = session and session.bufnr
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, M.loop_namespace(), 0, -1)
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
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if lnum < 1 or lnum > line_count then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)
  local line = lines[1] or ""
  for _, win in ipairs(windows_for_buffer(bufnr)) do
    if vim.api.nvim_win_is_valid(win) then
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
      pcall(vim.api.nvim_win_set_cursor, win, { lnum, col })
    end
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
--- Updates extmarks for the session buffer and, when following, the cursor.
--- opts.move_cursor == false recomputes the marking only (used by
--- rebuild_table on text changes, which must never move the cursor, D1).
---@param session hljod.Session
function M.on_time_pos(session, opts)
  local bufnr = session.bufnr
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local entry = parser.line_for_time(session.time_table, session.last_time_pos or -1)
  local lnum = entry and entry.lnum or nil
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if lnum and (lnum < 1 or lnum > line_count) then
    lnum = nil
  end
  local changed = lnum ~= session.current_lnum
  if not changed and not session.marks_dirty and not session.cursor_pending then
    return false
  end
  session.current_lnum = lnum
  session.marks_dirty = false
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
      if part.lnum >= 1 and part.lnum <= line_count then
        part_lnums[#part_lnums + 1] = part.lnum
      end
    end
  elseif lnum then
    part_lnums = { lnum }
  end
  local ns = M.namespace()
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, part_lnum in ipairs(part_lnums) do
    local line = vim.api.nvim_buf_get_lines(bufnr, part_lnum - 1, part_lnum, false)[1] or ""
    vim.api.nvim_buf_set_extmark(bufnr, ns, part_lnum - 1, 0, {
      end_line = part_lnum - 1,
      end_col = #line,
      hl_group = config.current.hl_group,
    })
  end
  local wants_move = session.follow_cursor and not session.loop_on and lnum and not (opts and opts.move_cursor == false)
  if wants_move then
    -- A mode that holds the cursor (see moves_in) in this buffer: the move waits for the first
    -- event after it is left, even if the heard line has not changed since.
    if vim.api.nvim_get_current_buf() == bufnr and not M.moves_in(vim.fn.mode(1)) then
      session.cursor_pending = true
    else
      session.cursor_pending = false
      M.set_cursor(bufnr, lnum, nil, true)
      for _, win in ipairs(windows_for_buffer(bufnr)) do
        scroll_if_offscreen(win, lnum)
      end
    end
  elseif not (opts and opts.move_cursor == false) then
    session.cursor_pending = false
  end
  return true
end

---@param session hljod.Session
function M.clear_session(session)
  local bufnr = session.bufnr
  if bufnr then
    M.clear_buffer(bufnr)
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, M.loop_namespace(), 0, -1)
    end
  end
  session.current_lnum = nil
  session.marks_dirty = false
  session.cursor_pending = false
end

-- Waveform redraw is driven from the same observer hook by player.lua,
-- which owns the session; follow only handles the proofreading buffers.

return M

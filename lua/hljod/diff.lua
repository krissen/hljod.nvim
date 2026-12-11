-- Optional mini.diff overlay: the machine transcript as reference text
-- while loop mode is on (design points c and e). Everything here is
-- pcall-guarded; without mini.diff the plugin works exactly as before.
local config = require("hljod.config")
local parser = require("hljod.parser")

local M = {}

local function warn_once(session, message)
  if not session.diff_warned then
    session.diff_warned = true
    vim.notify(message, vim.log.levels.WARN, { title = "hljod" })
  end
end

local function load_mini_diff(session)
  if not config.current.diff_overlay then
    return nil
  end
  local ok, mini_diff = pcall(require, "mini.diff")
  if not ok then
    warn_once(session, "hljod: mini.diff not available (overlay disabled); see README")
    return nil
  end
  return mini_diff
end

function M.ref_lines(session)
  if session.ref_lines then
    return session.ref_lines
  end
  local file = io.open(session.original_srt, "r")
  if not file then
    session.ref_lines = {}
    return session.ref_lines
  end
  local text = file:read("*a")
  file:close()
  local lines = parser.srt_to_korr_lines(text)
  -- Compare on text, not timestamps (ORDER 9 point 5): stamp each
  -- reference line with the korr buffer's own timestamp for the same
  -- segment, so centisecond rounding in the srt cannot fake a change.
  local prefixes = {}
  for _, line in ipairs(session.lines or {}) do
    if parser.parse_line(line) then
      prefixes[#prefixes + 1] = line:match("^%[[^%]]+%]")
    end
  end
  for i, ref_line in ipairs(lines) do
    local prefix = prefixes[i]
    if prefix then
      lines[i] = ref_line:gsub("^%[[^%]]+%]", prefix, 1)
    end
  end
  session.ref_lines = lines
  return session.ref_lines
end

local function ensure_overlay(mini_diff, bufnr, wanted)
  local ok, data = pcall(mini_diff.get_buf_data, bufnr)
  if ok and data and data.overlay ~= wanted then
    pcall(mini_diff.toggle_overlay, bufnr)
  end
end

--- Turn the overlay on (loop entered) or off (loop left) for a buffer.
function M.set_overlay(session, bufnr, enabled)
  local mini_diff = load_mini_diff(session)
  if not mini_diff then
    return false
  end
  if enabled then
    local ref_lines = M.ref_lines(session)
    if #ref_lines == 0 then
      warn_once(session, "hljod: no original srt found for diff reference")
      return false
    end
    local ok = pcall(mini_diff.set_ref_text, bufnr, ref_lines)
    if not ok then
      warn_once(session, "hljod: mini.diff not set up for overlay (see README)")
      return false
    end
    ensure_overlay(mini_diff, bufnr, true)
    return true
  else
    ensure_overlay(mini_diff, bufnr, false)
    return true
  end
end

return M

-- Optional mini.diff overlay: the machine transcript as reference text
-- while the compare toggle is on (design points c and e). Everything here is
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

function M.ref_lines(session, bufnr)
  bufnr = bufnr or session.bufnr
  local owns = session.bufnr == bufnr
  if owns and session.ref_lines then
    return session.ref_lines
  end
  -- The machine srt does not change during a session: parse it once.
  local base = owns and session.ref_base or nil
  if not base then
    local file = io.open(session.original_srt, "r")
    if not file then
      if owns then
        session.ref_lines = {}
      end
      return {}
    end
    local text = file:read("*a")
    file:close()
    base = parser.srt_to_proof_lines(text)
    if owns then
      session.ref_base = base
    end
  end
  local lines = vim.list_slice(base)
  -- Compare on text, not timestamps: the timestamp is the line's start
  -- and follows audio, not proofreading edits.
  -- pair each reference cue with a proofreading line by TIME (within 0.02 s),
  -- never by index, so merging/splitting/deleting segments cannot
  -- cascade false changes into every following line. Unpaired cues
  -- keep their srt-derived timestamp.
  local function prefix_cs(prefix)
    local m, sec, cs = prefix:match("^%[(%d+):(%d+)%.(%d+)%]")
    if not m then
      return nil
    end
    return (tonumber(m) * 60 + tonumber(sec)) * 100 + tonumber(cs)
  end
  local entries = {}
  local source_lines = (owns and session.lines) or {}
  for _, line in ipairs(source_lines) do
    local segment = parser.parse_line(line)
    if segment then
      entries[#entries + 1] = {
        cs = math.floor(segment.start * 100 + 0.5),
        prefix = line:match("^%[[^%]]+%]"),
      }
    end
  end
  -- Order-preserving pairing: both lists are in time order, so a
  -- two-pointer walk matches each ref cue to the closest proof entry
  -- within 2 cs without swapping neighbors.
  local j = 1
  for i, ref_line in ipairs(lines) do
    local ref_cs = prefix_cs(ref_line:match("^%[[^%]]+%]") or "")
    if ref_cs then
      while j <= #entries and entries[j].cs < ref_cs - 2 do
        j = j + 1
      end
      if j <= #entries and math.abs(entries[j].cs - ref_cs) <= 2 then
        lines[i] = ref_line:gsub("^%[[^%]]+%]", entries[j].prefix, 1)
        j = j + 1
      end
    end
  end
  if owns then
    session.ref_lines = lines
  end
  return lines
end

local function ensure_overlay(mini_diff, bufnr, wanted)
  local ok, data = pcall(mini_diff.get_buf_data, bufnr)
  if ok and data and data.overlay ~= wanted then
    pcall(mini_diff.toggle_overlay, bufnr)
  end
end

--- Turn the overlay on (compare toggled on, or refreshed after an edit)
--- or off (compare toggled off, or the buffer detached) for a buffer.
function M.set_overlay(session, bufnr, enabled)
  if not enabled then
    -- Disabling is a cleanup path: never warn when mini.diff is absent.
    local ok, mini_diff = pcall(require, "mini.diff")
    if not ok then
      return false
    end
    ensure_overlay(mini_diff, bufnr, false)
    return true
  end
  local mini_diff = load_mini_diff(session)
  if not mini_diff then
    return false
  end
  local ref_lines = M.ref_lines(session, bufnr)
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
end

return M

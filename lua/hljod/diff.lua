-- Optional mini.diff overlay: the machine transcript as reference text
-- while the compare toggle is on (design points c and e). Everything here is
-- pcall-guarded; without mini.diff the plugin works exactly as before.
local config = require("hljod.config")
local hljod_cmd = require("hljod.hljod_cmd")
local parser = require("hljod.parser")
local paths = require("hljod.paths")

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

local function stamp_cs(line)
  local minutes, seconds, fraction = line:match("^%[(%d+):(%d+)%.(%d+)%]")
  if not minutes then
    return nil
  end
  return (tonumber(minutes) * 60 + tonumber(seconds)) * 100 + tonumber(fraction)
end

--- Text after the stamp of each line, by the stamp's centisecond (the first line of a time wins).
local function texts_by_time(lines)
  local out = {}
  for _, line in ipairs(lines) do
    local cs = stamp_cs(line)
    if cs and out[cs] == nil then
      out[cs] = line:gsub("^%[[^%]]+%]%s*", "", 1)
    end
  end
  return out
end

local function text_near(texts, cs)
  for _, delta in ipairs({ 0, -1, 1, -2, 2 }) do
    if texts[cs + delta] ~= nil then
      return texts[cs + delta]
    end
  end
  return nil
end

--- True when the file's lines look as if pauses had been put in: a run of dots after a word, or "(n s)".
local function has_pauses(lines)
  for _, line in ipairs(lines or {}) do
    if line:find("%.%.") or line:find("%(%d+[%.,]?%d* s%)") then
      return true
    end
  end
  return false
end

--- Each fetch has its own number, so that an answer to one that was dropped cannot land in a later one.
local fetches = 0

--- Fetch hljod's lines with pauses for the compare reference, once per session and only for a file that has
--- pauses in it (a file without them is compared as it always was and the command is not run). The overlay
--- is redone when they arrive. A command that fails leaves the overlay as it is, without a message.
function M.request_pause_ref(session, bufnr)
  if session.pause_ref ~= nil or not hljod_cmd.configured() or not has_pauses(session.lines) then
    return
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return
  end
  local dir, stem = paths.clip_stem(name, config.current.proof_suffix, config.current.audio_exts)
  local json = paths.find_sources(dir, stem, config.current.proof_suffix).json
  if not json then
    return
  end
  fetches = fetches + 1
  local fetch = fetches
  session.pause_ref = fetch
  hljod_cmd.proof(json, function(_, lines)
    -- A session that is gone, or one whose buffer moved on, has nothing to redo.
    if session.pause_ref ~= fetch then
      return
    end
    session.pause_ref = lines or false
    if lines and session.compare_on and session.bufnr == bufnr and vim.api.nvim_buf_is_valid(bufnr) then
      session.ref_lines = nil
      M.set_overlay(session, bufnr, true)
    end
  end)
end

--- Of the pauses hljod wrote in `reference` that the srt's text does not have: how many there are, and how
--- many of them the file's line still has.
local function pauses_kept(reference, srt_text, file_text)
  local kept, all = 0, 0
  for pause in reference:gmatch("%S*%.%.+") do
    if not (srt_text and srt_text:find(pause, 1, true)) then
      all = all + 1
      kept = kept + (file_text:find(pause, 1, true) and 1 or 0)
    end
  end
  return kept, all
end

--- The reference base: the machine srt's lines, or hljod's lines with pauses when the file is the one that
--- has them. A row counts for the reference whose text the file's line at that time equals: where the two
--- differ, and where the srt has no cue at that time (an srt that is cut or shifted against the JSON), which
--- counts for hljod's. On a tie, as when every line with a pause has been edited, hljod's lines are taken if
--- the file still has more than a quarter of the pauses that only they have (scripts/measure-compare-ref.lua).
--- Otherwise the srt: a file without pauses, and every file when nothing was fetched, is compared as before.
local function choose_base(srt_base, pause_ref, file_lines)
  if type(pause_ref) ~= "table" or #srt_base == 0 then
    return srt_base
  end
  local srt_texts, file_texts = texts_by_time(srt_base), texts_by_time(file_lines)
  local for_pauses, for_srt, kept, all = 0, 0, 0, 0
  for _, line in ipairs(pause_ref) do
    local cs = stamp_cs(line)
    local srt_text = cs and text_near(srt_texts, cs)
    local file_text = cs and text_near(file_texts, cs)
    local text = line:gsub("^%[[^%]]+%]%s*", "", 1)
    if file_text and srt_text ~= text then
      for_pauses = for_pauses + (file_text == text and 1 or 0)
      for_srt = for_srt + (file_text == srt_text and 1 or 0)
      local line_kept, line_all = pauses_kept(text, srt_text, file_text)
      kept, all = kept + line_kept, all + line_all
    end
  end
  local tie = for_pauses == for_srt
  return (for_pauses > for_srt or tie and kept * 4 > all) and pause_ref or srt_base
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
  local lines = vim.list_slice(owns and choose_base(base, session.pause_ref, session.lines or {}) or base)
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
  M.request_pause_ref(session, bufnr)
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

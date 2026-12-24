-- The transcription marks shown in the text while it is typed (hljod.nvim#46). What a mark is, is the
-- reading of the save check (proof_rules.marks_in); here are only the highlight groups and the lines
-- to look at again after a change.
local config = require("hljod.config")
local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")

local M = {}

local namespace = vim.api.nvim_create_namespace("hljod_marks")

-- Under everything that says something of a line for the moment: diagnostics (150), mini.diff's
-- overlay (199), the loop span and the line that is heard (4096). What those do not set, a
-- background without a text colour, leaves the mark to be seen.
M.PRIORITY = 100

local EMPHASIS, NOTE = "HljodEmphasis", "HljodNote"

--- A definition of the user's or the colour scheme's own wins.
function M.define_groups()
  vim.api.nvim_set_hl(0, EMPHASIS, { underline = true, default = true })
  vim.api.nvim_set_hl(0, NOTE, { link = "Comment", default = true })
end

M.define_groups()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("HljodMarkGroups", { clear = true }),
  callback = M.define_groups,
})

-- Per buffer: { first, last } the lines changed since they were last shown (0-based, end-exclusive),
-- nil when there are none, and `labels`, the speakers of the timestamped lines then.
local state = {}

--- What is shown of the marks in the parts of a segment (parser.parse_lines) of `lines`: a list of
--- { lnum, first, last, group } with the bytes 0-based and end-exclusive, one for each line a mark
--- has a part on.
function M.spans(lines, parts)
  local out = {}
  local number = 1
  while number <= #parts do
    local reply = parser.reply_words(lines, parts, number)
    local places = reply.places
    -- From byte `from` of word `first` to byte `to` of word `last`, line by line.
    local function add(group, first, from, last, to)
      local span = nil
      for word = first, last do
        local place = places[word]
        if not span or span.lnum ~= place.lnum then
          span = { lnum = place.lnum, first = place.first - 1, group = group }
          out[#out + 1] = span
        end
        if word == first then
          span.first = place.first + from - 2
        end
        span.last = word == last and place.first + to - 1 or place.last
      end
    end
    for _, mark in ipairs(proof_rules.marks_in(reply.words)) do
      local first, last, from, to = mark.first, mark.last, mark.from, mark.to
      -- The signs round words that were said are a note, the words are not.
      local sign = mark.kind == "voice" and 3 or 1
      if mark.kind == "emphasis" or mark.kind == "voice" or mark.kind == "uncertain" then
        add(NOTE, first, from, first, from + sign - 1)
        add(NOTE, last, to - sign + 1, last, to)
        if mark.kind == "emphasis" then
          add(EMPHASIS, first, from + 1, last, to - 1)
        end
      else
        add(NOTE, first, from, last, to)
      end
    end
    number = reply.last + 1
  end
  return out
end

local function watch(bufnr)
  local entry = { first = 0, last = math.huge }
  state[bufnr] = entry
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function(_, _, _, first, last, new_last)
      if state[bufnr] ~= entry then
        return true
      end
      if entry.first then
        entry.last = math.max(entry.last > last and entry.last + new_last - last or 0, new_last)
        entry.first = math.min(entry.first, first)
      else
        entry.first, entry.last = first, new_last
      end
    end,
    on_reload = function()
      entry.first, entry.last = 0, math.huge
    end,
    on_detach = function()
      if state[bufnr] == entry then
        state[bufnr] = nil
      end
    end,
  })
  return entry
end

--- The number of the last segment that begins on line `lnum` or above it, at least 1.
local function segment_at(segments, lnum)
  local low, high = 1, #segments
  while low < high do
    local middle = math.ceil((low + high) / 2)
    if segments[middle].lnum <= lnum then
      low = middle
    else
      high = middle - 1
    end
  end
  return low
end

--- Show the marks of the lines that were changed since the last time, as session.segments has them
--- (the caller has rebuilt the table). Only the segments at the change are read: a mark can run on
--- within a reply, and a line that gets or loses a timestamp or a label changes the one above it and
--- the one below. A speaker the clip did not have can make a label of a line anywhere, so then all
--- are.
---@param session hljod.Session
function M.refresh(session, bufnr)
  if not config.current.marks_display or session.bufnr ~= bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local entry = state[bufnr] or watch(bufnr)
  local segments, lines = session.segments, session.lines
  local labels = vim.tbl_extend("force", {}, session.clip_labels or {})
  for _, segment in ipairs(segments) do
    labels[segment.speaker] = true
  end
  if not vim.deep_equal(labels, entry.labels) then
    entry.labels = labels
    entry.first, entry.last = 0, math.huge
  end
  if not entry.first then
    return
  end
  local from, to = segment_at(segments, entry.first), segment_at(segments, entry.last + 1)
  local top = math.min(entry.first, from > 1 and segments[from].lnum - 1 or 0)
  local bottom = segments[to + 1] and segments[to + 1].lnum - 1 or -1
  entry.first, entry.last = nil, nil
  vim.api.nvim_buf_clear_namespace(bufnr, namespace, top, bottom)
  for number = from, math.min(to, #segments) do
    for _, span in ipairs(M.spans(lines, segments[number].parts)) do
      vim.api.nvim_buf_set_extmark(bufnr, namespace, span.lnum - 1, span.first, {
        end_row = span.lnum - 1,
        end_col = span.last,
        hl_group = span.group,
        priority = M.PRIORITY,
        -- Undo would move a mark by its id, and an id is used again when all marks have been set
        -- anew; the lines an undo changes are read again anyway.
        undo_restore = false,
      })
    end
  end
end

function M.clear(bufnr)
  state[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, namespace, 0, -1)
  end
end

return M

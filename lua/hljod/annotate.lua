-- Annotations in a proofreading buffer: capture (bookmark, tag, comment),
-- edit, delete, and the per-line display. The file format and its
-- validation are in annotations.lua. Annotations never change the
-- proofreading file; the sidecar is read from disk before every change and
-- rewritten whole, so another tool's edits in between are not lost.
local annotations = require("hljod.annotations")
local config = require("hljod.config")
local coverage = require("hljod.coverage")
local parser = require("hljod.parser")
local player = require("hljod.player")

local M = {}

local ns = vim.api.nvim_create_namespace("hljod_annotations")

--- Slack, in seconds, when mapping an annotation start to a segment: starts
--- are rounded to milliseconds.
local TOLERANCE = 0.001

local MAX_COMMENT_SHOWN = 40

local CHANGED = "hljod: the annotation changed on disk; nothing was changed"

-- bufnr -> "sign" | "text" | "both" (absent: display off)
local display = {}
-- annotation file paths already warned about (one warning per load)
local warned = {}
-- buffer whose code list the tag prompt completes from
local completing = nil

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

vim.api.nvim_set_hl(0, "HljodAnnotationSign", { link = "DiagnosticInfo", default = true })
vim.api.nvim_set_hl(0, "HljodAnnotationText", { link = "Comment", default = true })

--- Session, sidecar path and audio name of an attached buffer, or nil
--- (with a warning when notify_missing).
local function context(bufnr, notify_missing)
  local session = player.get_session_for_buffer(bufnr)
  if not session then
    if notify_missing then
      notify("hljod: this buffer is not attached", vim.log.levels.WARN)
    end
    return nil
  end
  local layout = config.derive_paths(vim.api.nvim_buf_get_name(bufnr))
  return {
    bufnr = bufnr,
    session = session,
    path = layout.annotations,
    codes_dir = layout.dir,
    source = vim.fn.fnamemodify(session.audio or layout.audio or (layout.stem .. ".mp3"), ":t"),
  }
end

--- Segments of the buffer and their spans. The spans come from
--- coverage.segment_spans, the same rule coverage uses (sorted by start,
--- each ending where the next starts, the last at the recording's duration
--- or after srt_last_seconds), so an annotation and the coverage of a line
--- never disagree. Returns { segments (document order), spans (sorted;
--- index, start, end_, lnum), by_index }.
---@param session hljod.Session
local function layout_of(bufnr, session)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local segments = parser.parse_lines(lines, session.clip_labels)
  local spans = coverage.segment_spans(segments, {
    duration = session.duration,
    last_seconds = config.current.srt_last_seconds,
  })
  local by_index = {}
  for _, span in ipairs(spans) do
    span.lnum = segments[span.index].lnum
    by_index[span.index] = span
  end
  return { segments = segments, spans = spans, by_index = by_index }
end

--- The span of the segment a line belongs to (a continuation line belongs
--- to the segment above it), or nil before the first stamp.
local function span_at_line(layout, lnum)
  local index = player.segment_index_at(layout.segments, lnum)
  return index and layout.by_index[index] or nil
end

--- The span an annotation starting at time t belongs to: the one that
--- contains t; the first one when t is before it; the last one when t is at
--- or after its start, whatever its provisional end (the last segment's end
--- is only known once the duration is). The one mapping from a start time
--- to a line, used by display, edit and delete.
local function span_at_time(layout, t)
  local first = layout.spans[1]
  if not first then
    return nil
  end
  if t < first.start - TOLERANCE then
    return first
  end
  local count = #layout.spans
  for i, span in ipairs(layout.spans) do
    if t >= span.start - TOLERANCE and (i == count or t < span.end_ - TOLERANCE) then
      return span
    end
  end
  return nil
end

--- The span an action applies to, chosen when the key is pressed: the
--- selected lines (first..last), else the loop span while a loop is on,
--- else the segment under the cursor. Returns start, end_, kind (the
--- source of the span), or nil and a reason.
---@param session hljod.Session
local function loop_active(session)
  return session.loop_on and session.loop_a and session.loop_b and session.loop_b > session.loop_a
end

local function target_span(ctx, first, last)
  local layout = layout_of(ctx.bufnr, ctx.session)
  if first then
    local a = span_at_line(layout, math.min(first, last))
    local b = span_at_line(layout, math.max(first, last))
    if not a or not b then
      return nil, "no segment on the selected lines"
    end
    return math.min(a.start, b.start), math.max(a.end_, b.end_), "lines"
  end
  local session = ctx.session
  if loop_active(session) then
    return session.loop_a, session.loop_b, "loop"
  end
  local span = span_at_line(layout, vim.api.nvim_win_get_cursor(0)[1])
  if not span then
    return nil, "no segment on this line"
  end
  return span.start, span.end_, "segment", span
end

--- Read the sidecar, warning once per path about lines that are not
--- usable. Returns annotations, invalid, or nil when it cannot be read.
local function load(ctx, quiet)
  local list, invalid = annotations.read(ctx.path)
  if not list then
    if not quiet then
      notify("hljod: could not read annotations: " .. tostring(invalid), vim.log.levels.WARN)
    end
    return nil
  end
  if #invalid > 0 and not quiet and not warned[ctx.path] then
    warned[ctx.path] = true
    notify(
      string.format(
        "hljod: %d unusable line(s) in %s are kept as they are",
        #invalid,
        vim.fn.fnamemodify(ctx.path, ":t")
      ),
      vim.log.levels.WARN
    )
  end
  return list, invalid
end

--- Run fn(list) on a fresh read of the sidecar and write the result when
--- fn returns true. Returns true when the file was written.
local function change(ctx, fn)
  local list, invalid = load(ctx)
  if not list then
    return false
  end
  if not fn(list) then
    return false
  end
  local ok, err = annotations.write(ctx.path, list, invalid)
  if not ok then
    notify("hljod: could not write annotations: " .. tostring(err), vim.log.levels.WARN)
    return false
  end
  M.refresh(ctx.bufnr)
  return true
end

-- Code list

--- Codes for the buffer: the override from `annotation_codes`, else the
--- nearest `codes.txt` from the proofreading file's folder upward.
function M.codes(bufnr)
  local layout = config.derive_paths(vim.api.nvim_buf_get_name(bufnr))
  local path = annotations.find_codes(layout.dir, config.current.annotation_codes)
  return annotations.read_codes(path), path
end

--- Completion for the tag prompt (customlist): codes that contain the
--- typed text, case-insensitively, those that start with it first.
function M.complete(arglead)
  local codes = completing and M.codes(completing) or {}
  local needle = vim.fn.tolower(arglead or "")
  local starts, contains = {}, {}
  for _, code in ipairs(codes) do
    local lower = vim.fn.tolower(code)
    if needle == "" or lower:sub(1, #needle) == needle then
      starts[#starts + 1] = code
    elseif lower:find(needle, 1, true) then
      contains[#contains + 1] = code
    end
  end
  vim.list_extend(starts, contains)
  return starts
end

local function ask(bufnr, motivation, default, cb)
  local opts = { prompt = motivation == "tagging" and "hljod tag: " or "hljod comment: ", default = default }
  if motivation == "tagging" then
    completing = bufnr
    opts.completion = "customlist,v:lua.require'hljod.annotate'.complete"
  end
  vim.ui.input(opts, function(input)
    if input == nil then
      return
    end
    local value = vim.trim(input)
    if value == "" then
      return
    end
    cb(value)
  end)
end

-- Capture

local LABEL = { bookmarking = "bookmark", tagging = "tag", commenting = "comment" }

--- Add an annotation. motivation is "bookmarking", "tagging" or
--- "commenting". opts: first, last (selected lines), value (the tag or
--- comment text; the prompt is skipped when given). The span is chosen
--- now, before any prompt. A bookmark is a point at the playing position
--- (or the start of the cursor segment when there is none) unless there are
--- selected lines or a loop span; tags and comments always take a span.
--- Returns true when the action started.
function M.add(bufnr, motivation, opts)
  opts = opts or {}
  local ctx = context(bufnr, true)
  if not ctx then
    return false
  end
  local start, end_, kind
  local pos = ctx.session.last_time_pos
  if
    motivation == "bookmarking"
    and not opts.first
    and not loop_active(ctx.session)
    and type(pos) == "number"
    and pos >= 0
  then
    -- A bookmark is a point where the audio is; no cursor segment needed.
    start = pos
  else
    local segment
    start, end_, kind, segment = target_span(ctx, opts.first, opts.last)
    if not start then
      notify("hljod: " .. tostring(end_), vim.log.levels.WARN)
      return false
    end
    if motivation == "bookmarking" and kind == "segment" then
      -- No playback position: a point at the start of the cursor segment.
      ---@cast segment -nil  (kind "segment" comes with one)
      start, end_ = segment.start, nil
    end
  end
  local function commit(value)
    local created = annotations.new({
      motivation = motivation,
      start = start,
      end_ = end_,
      value = value,
      source = ctx.source,
      creator = config.current.annotation_creator,
    })
    if not created then
      notify("hljod: nothing to annotate here", vim.log.levels.WARN)
      return
    end
    if change(ctx, function(list)
      list[#list + 1] = created
      return true
    end) then
      notify(string.format("hljod: %s added (%s)", LABEL[motivation], annotations.format_selector(start, end_)))
    end
  end
  if motivation == "bookmarking" then
    commit(nil)
  elseif opts.value and vim.trim(opts.value) ~= "" then
    commit(vim.trim(opts.value))
  else
    ask(bufnr, motivation, nil, commit)
  end
  return true
end

--- Annotations that belong to the line of lnum (see span_at_time), in file
--- order, each with its position in the list as `pos`.
local function on_line(ctx, list, lnum)
  local layout = layout_of(ctx.bufnr, ctx.session)
  local span = span_at_line(layout, lnum)
  if not span then
    return {}
  end
  local found = {}
  for position, annotation in ipairs(list) do
    if span_at_time(layout, annotation.start) == span then
      annotation.pos = position
      found[#found + 1] = annotation
    end
  end
  return found
end

--- Position in a freshly read list of exactly the annotation that was
--- picked: the entry at its old position when it still has the same id,
--- motivation and selector, else the only entry that matches. nil when it
--- is gone or ambiguous, so nothing else is changed in its place.
local function find_picked(list, picked)
  local function same(annotation)
    return annotation.obj.id == picked.obj.id
      and annotation.obj.motivation == picked.obj.motivation
      and annotation.obj.target.selector.value == picked.obj.target.selector.value
  end
  local at = list[picked.pos]
  if at and same(at) then
    return picked.pos
  end
  local found
  for position, annotation in ipairs(list) do
    if same(annotation) then
      if found then
        return nil
      end
      found = position
    end
  end
  return found
end

local function describe(annotation)
  local obj = annotation.obj
  local span = annotations.format_selector(annotation.start, annotation.end_)
  if obj.motivation == "bookmarking" then
    return "bookmark " .. span
  elseif obj.motivation == "tagging" then
    return "tag " .. obj.body.value .. " " .. span
  end
  return "comment " .. obj.body.value .. " " .. span
end

--- Choose one of the annotations on the cursor line (the only one without a
--- question) and call cb(annotation). `usable` filters what can be chosen.
local function pick(bufnr, usable, verb, cb)
  local ctx = context(bufnr, true)
  if not ctx then
    return
  end
  local list = load(ctx)
  if not list then
    return
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local candidates = {}
  for _, annotation in ipairs(on_line(ctx, list, lnum)) do
    if usable(annotation) then
      candidates[#candidates + 1] = annotation
    end
  end
  if #candidates == 0 then
    notify("hljod: no annotation to " .. verb .. " on this line", vim.log.levels.WARN)
    return
  end
  if #candidates == 1 then
    cb(ctx, candidates[1])
    return
  end
  vim.ui.select(
    candidates,
    { prompt = "hljod: " .. verb .. " which annotation?", format_item = describe },
    function(choice)
      if choice then
        cb(ctx, choice)
      end
    end
  )
end

--- Delete an annotation on the cursor line; asks which when there are
--- several. Returns nothing; the work may finish in a prompt callback.
function M.delete(bufnr)
  pick(
    bufnr,
    function()
      return true
    end,
    "delete",
    function(ctx, chosen)
      local found = false
      local written = change(ctx, function(list)
        local position = find_picked(list, chosen)
        if not position then
          return false
        end
        found = true
        table.remove(list, position)
        return true
      end)
      if written then
        notify("hljod: deleted " .. describe(chosen))
      elseif not found then
        notify(CHANGED, vim.log.levels.WARN)
      end
    end
  )
end

--- Edit the text of a comment or the code of a tag on the cursor line
--- (sets `modified`); asks which when there are several. value skips the
--- prompt.
function M.edit(bufnr, value)
  pick(
    bufnr,
    function(annotation)
      return annotation.obj.motivation ~= "bookmarking"
    end,
    "edit",
    function(ctx, chosen)
      local function apply(text)
        if text == chosen.obj.body.value then
          return
        end
        local found = false
        local written = change(ctx, function(list)
          local position = find_picked(list, chosen)
          if not position then
            return false
          end
          found = true
          annotations.set_value(list[position], text)
          return true
        end)
        if written then
          notify("hljod: updated " .. (LABEL[chosen.obj.motivation] or "annotation"))
        elseif not found then
          notify(CHANGED, vim.log.levels.WARN)
        end
      end
      if value and vim.trim(value) ~= "" then
        apply(vim.trim(value))
      else
        ask(bufnr, chosen.obj.motivation, chosen.obj.body.value, apply)
      end
    end
  )
end

-- Display

local function shown_text(annotation)
  local obj = annotation.obj
  if obj.motivation == "bookmarking" then
    return "[bookmark]"
  elseif obj.motivation == "tagging" then
    return "#" .. obj.body.value
  end
  local text = obj.body.value:gsub("%s+", " ")
  if vim.fn.strchars(text) > MAX_COMMENT_SHOWN then
    text = vim.fn.strcharpart(text, 0, MAX_COMMENT_SHOWN - 1) .. "…"
  end
  return '"' .. text .. '"'
end

local SIGN = { bookmarking = "b", tagging = "t", commenting = "c" }

-- What the line mapping depends on, per buffer, as of the last redraw from
-- an event: the segment starts and the duration.
local signature = {}

---@param session hljod.Session
local function mapping_signature(session)
  local starts = {}
  for i, segment in ipairs(session.segments or {}) do
    starts[i] = segment.start
  end
  return tostring(session.duration) .. ":" .. table.concat(starts, ",")
end

--- Redraw the signs or virtual text of a buffer from the sidecar, or clear
--- them when the display is off.
function M.refresh(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local mode = display[bufnr]
  if not mode then
    return
  end
  local ctx = context(bufnr, false)
  if not ctx then
    return
  end
  local list = load(ctx, true)
  if not list then
    return
  end
  annotations.sort(list)
  signature[bufnr] = mapping_signature(ctx.session)
  local layout = layout_of(bufnr, ctx.session)
  local per_line = {}
  for _, annotation in ipairs(list) do
    local span = span_at_time(layout, annotation.start)
    if span then
      local entry = per_line[span.lnum] or { kinds = {}, texts = {} }
      per_line[span.lnum] = entry
      entry.kinds[annotation.obj.motivation] = true
      entry.texts[#entry.texts + 1] = shown_text(annotation)
    end
  end
  for lnum, entry in pairs(per_line) do
    local mark = {}
    if mode == "sign" or mode == "both" then
      local kinds = vim.tbl_keys(entry.kinds)
      mark.sign_text = #kinds == 1 and SIGN[kinds[1]] or "*"
      mark.sign_hl_group = "HljodAnnotationSign"
    end
    if mode == "text" or mode == "both" then
      mark.virt_text = { { table.concat(entry.texts, "  "), "HljodAnnotationText" } }
      mark.virt_text_pos = "eol"
    end
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, lnum - 1, 0, mark)
  end
end

local function watch(bufnr)
  local group = vim.api.nvim_create_augroup("HljodAnnotations" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "BufWritePost" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      M.refresh(bufnr)
    end,
  })
end

--- Set the display of a buffer: false, "sign", "text" or "both".
function M.set_display(bufnr, mode)
  if mode then
    display[bufnr] = mode
    watch(bufnr)
  else
    display[bufnr] = nil
    pcall(vim.api.nvim_del_augroup_by_name, "HljodAnnotations" .. bufnr)
  end
  M.refresh(bufnr)
end

--- Display on (the configured mode, "sign" when the setting is off) or off.
--- Returns the new mode, or nil when off.
function M.toggle_display(bufnr)
  if not context(bufnr, true) then
    return nil
  end
  if display[bufnr] then
    M.set_display(bufnr, false)
    notify("hljod: annotation display off")
    return nil
  end
  local mode = config.current.annotation_display or "sign"
  M.set_display(bufnr, mode)
  notify("hljod: annotation display " .. mode)
  return mode
end

--- Apply the configured display to a freshly attached buffer.
function M.on_attach(bufnr)
  local mode = config.current.annotation_display
  if mode and not display[bufnr] then
    M.set_display(bufnr, mode)
  end
end

--- Forget a buffer (detach, wipeout): clear its marks and autocmds.
function M.on_detach(bufnr)
  if display[bufnr] or vim.api.nvim_buf_is_valid(bufnr) then
    display[bufnr] = nil
    pcall(vim.api.nvim_del_augroup_by_name, "HljodAnnotations" .. bufnr)
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    end
  end
end

--- Redraw when the segment table or the duration changed. Typing fires this
--- on every change, so a redraw only happens when the signature differs.
local function on_segments_changed(bufnr)
  if not display[bufnr] then
    signature[bufnr] = nil
    return
  end
  local session = player.get_session_for_buffer(bufnr)
  if not session then
    return
  end
  local current = mapping_signature(session)
  if signature[bufnr] ~= current then
    signature[bufnr] = current
    M.refresh(bufnr)
  end
end

vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("HljodAnnotationsMapping", { clear = true }),
  pattern = "HljodSegmentsChanged",
  callback = function(args)
    local bufnr = args.data and args.data.bufnr
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
      on_segments_changed(bufnr)
    end
  end,
})

--- Current display mode of a buffer, nil when off.
function M.display_mode(bufnr)
  return display[bufnr]
end

--- Extmark namespace of the display.
function M.namespace()
  return ns
end

return M

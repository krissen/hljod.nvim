-- Annotations in a proofreading buffer: capture (bookmark, tag, comment),
-- edit, delete, and the per-line display. The file format and its
-- validation are in annotations.lua. Annotations never change the
-- proofreading file; the sidecar is read from disk before every change and
-- rewritten whole, so another tool's edits in between are not lost.
local annotations = require("hljod.annotations")
local config = require("hljod.config")
local parser = require("hljod.parser")
local player = require("hljod.player")

local M = {}

local ns = vim.api.nvim_create_namespace("hljod_annotations")

--- Slack, in seconds, when mapping an annotation start to a segment: starts
--- are rounded to milliseconds.
local TOLERANCE = 0.001

local MAX_COMMENT_SHOWN = 40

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

--- Segments of the buffer with their end times and line ranges. The last
--- segment ends at the recording's duration when known (as in coverage),
--- else after srt_last_seconds.
local function segments_of(bufnr, session)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local segments = parser.parse_lines(lines)
  for i, segment in ipairs(segments) do
    local following = segments[i + 1]
    if following then
      segment.end_ = following.start
      segment.last_lnum = following.lnum - 1
    else
      if session.duration and session.duration > segment.start then
        segment.end_ = session.duration
      else
        segment.end_ = segment.start + config.current.srt_last_seconds
      end
      segment.last_lnum = #lines
    end
    if segment.end_ <= segment.start then
      segment.end_ = segment.start + config.current.srt_last_seconds
    end
  end
  return segments
end

--- The span an action applies to, chosen when the key is pressed: the
--- selected lines (first..last), else the loop span while a loop is on,
--- else the segment under the cursor. Returns start, end_, kind (the
--- source of the span), or nil and a reason.
local function loop_active(session)
  return session.loop_on and session.loop_a and session.loop_b and session.loop_b > session.loop_a
end

local function target_span(ctx, first, last)
  local segments = segments_of(ctx.bufnr, ctx.session)
  if first then
    local a = player.segment_index_at(segments, math.min(first, last))
    local b = player.segment_index_at(segments, math.max(first, last))
    if not a or not b then
      return nil, "no segment on the selected lines"
    end
    return segments[a].start, segments[b].end_, "lines"
  end
  local session = ctx.session
  if loop_active(session) then
    return session.loop_a, session.loop_b, "loop"
  end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local index = player.segment_index_at(segments, lnum)
  if not index then
    return nil, "no segment on this line"
  end
  return segments[index].start, segments[index].end_, "segment", segments[index]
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
  local needle = (arglead or ""):lower()
  local starts, contains = {}, {}
  for _, code in ipairs(codes) do
    local lower = code:lower()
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

--- Annotations whose start lies in the segment of line lnum, in file
--- order. A start before the first segment belongs to no line.
local function on_line(ctx, list, lnum)
  local segments = segments_of(ctx.bufnr, ctx.session)
  local index = player.segment_index_at(segments, lnum)
  if not index then
    return {}
  end
  local segment = segments[index]
  local found = {}
  for _, annotation in ipairs(list) do
    if annotation.start >= segment.start - TOLERANCE and annotation.start < segment.end_ - TOLERANCE then
      found[#found + 1] = annotation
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
      local id = chosen.obj.id
      local removed = false
      local written = change(ctx, function(list)
        for i, annotation in ipairs(list) do
          if annotation.obj.id == id then
            table.remove(list, i)
            removed = true
            return true
          end
        end
        return false
      end)
      if written then
        notify("hljod: deleted " .. describe(chosen))
      elseif not removed then
        notify("hljod: that annotation is already gone", vim.log.levels.WARN)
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
      local id = chosen.obj.id
      local function apply(text)
        if text == chosen.obj.body.value then
          return
        end
        local missing = true
        local written = change(ctx, function(list)
          for _, annotation in ipairs(list) do
            if annotation.obj.id == id then
              missing = false
              annotations.set_value(annotation, text)
              return true
            end
          end
          return false
        end)
        if written then
          notify("hljod: updated " .. (LABEL[chosen.obj.motivation] or "annotation"))
        elseif missing then
          notify("hljod: that annotation is already gone", vim.log.levels.WARN)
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
  local segments = segments_of(bufnr, ctx.session)
  local per_line = {}
  for _, annotation in ipairs(list) do
    for _, segment in ipairs(segments) do
      if annotation.start >= segment.start - TOLERANCE and annotation.start < segment.end_ - TOLERANCE then
        local entry = per_line[segment.lnum] or { kinds = {}, texts = {} }
        per_line[segment.lnum] = entry
        entry.kinds[annotation.obj.motivation] = true
        entry.texts[#entry.texts + 1] = shown_text(annotation)
        break
      end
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

--- Current display mode of a buffer, nil when off.
function M.display_mode(bufnr)
  return display[bufnr]
end

--- Extmark namespace of the display.
function M.namespace()
  return ns
end

return M

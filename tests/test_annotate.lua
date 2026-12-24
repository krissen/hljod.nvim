-- Annotations in a proofreading buffer: capture, edit, delete, display,
-- keys and commands. The session is attached but mpv is never started, so
-- the playing position, the loop span and the duration are set directly.
--
-- Lines: 1 [00:00] first, 2 continuation of 1, 3 [00:05] second,
-- 4 [00:10] third, 5 [00:20] fourth (the last segment).

local hljod = require("hljod")
local annotate = require("hljod.annotate")
local annotations = require("hljod.annotations")
local config = require("hljod.config")
local keys = require("hljod.keys")
local player = require("hljod.player")

local eq = MiniTest.expect.equality
local helpers = dofile("tests/helpers.lua")

---@type string?, integer?, hljod.Session?, string?
local fixture_dir, bufnr, session, sidecar
local real_input, real_select, real_notify
local notices

local function setup(extra)
  hljod.setup(vim.tbl_extend("force", { waveform_editor = false, window = false }, extra or {}))
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fixture_dir = helpers.fixture_dir("annotate")
      vim.fn.writefile({ "" }, fixture_dir .. "/clip.mp3")
      vim.fn.writefile({
        "[00:00.00] SPEAKER_00: first",
        "SPEAKER_01: continued",
        "[00:05.00] SPEAKER_01: second",
        "[00:10.00] SPEAKER_00: third",
        "[00:20.00] SPEAKER_01: fourth",
      }, fixture_dir .. "/clip_proof.txt")
      sidecar = fixture_dir .. "/clip_annotations.jsonl"
      setup()
      vim.cmd("edit " .. vim.fn.fnameescape(fixture_dir .. "/clip_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = hljod.get_session(bufnr)
      assert(session, "buffer should be attached")
      real_input, real_select, real_notify = vim.ui.input, vim.ui.select, vim.notify
      notices = {}
      vim.notify = function(message, level)
        notices[#notices + 1] = { message = message, level = level }
      end
    end,
    post_case = function()
      vim.ui.input, vim.ui.select, vim.notify = real_input, real_select, real_notify
      annotate.on_detach(bufnr)
      vim.cmd("silent! %bwipeout!")
      vim.fn.delete(fixture_dir, "rf")
    end,
  },
})

local function stored()
  local list, invalid = annotations.read(sidecar)
  return list or {}, invalid
end

local function only()
  local list = stored()
  eq(#list, 1)
  return list[1]
end

local function cursor(lnum)
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
end

local function answer(text)
  vim.ui.input = function(_, cb)
    cb(text)
  end
end

local function notified(pattern)
  for _, notice in ipairs(notices) do
    if notice.message:find(pattern) then
      return true
    end
  end
  return false
end

T["bookmark"] = MiniTest.new_set()

T["bookmark"]["is a point at the playing position"] = function()
  session.last_time_pos = 12.3456
  cursor(3)
  eq(annotate.add(bufnr, "bookmarking"), true)
  local annotation = only()
  eq(annotation.obj.motivation, "bookmarking")
  eq(annotation.obj.target.selector.value, "t=12.346")
  eq(annotation.obj.target.source, "clip.mp3")
  eq(annotation.obj.body, nil)
  eq(annotation.end_, nil)
end

T["bookmark"]["without a position is a point at the cursor segment start"] = function()
  session.last_time_pos = nil
  cursor(4)
  annotate.add(bufnr, "bookmarking")
  eq(only().obj.target.selector.value, "t=10")
end

T["bookmark"]["on a loop span is a span"] = function()
  session.loop_on, session.loop_a, session.loop_b = true, 7, 19.5
  session.last_time_pos = 8
  cursor(1)
  annotate.add(bufnr, "bookmarking")
  eq(only().obj.target.selector.value, "t=7,19.5")
end

T["bookmark"]["on selected lines is the span of their segments"] = function()
  session.last_time_pos = 1
  annotate.add(bufnr, "bookmarking", { first = 2, last = 4 })
  eq(only().obj.target.selector.value, "t=0,20")
end

T["tag"] = MiniTest.new_set()

T["tag"]["takes the cursor line's segment span"] = function()
  answer("trygghet")
  cursor(3)
  annotate.add(bufnr, "tagging")
  local annotation = only()
  eq(annotation.obj.motivation, "tagging")
  eq(annotation.obj.body, { type = "TextualBody", purpose = "tagging", value = "trygghet" })
  eq(annotation.obj.target.selector.value, "t=5,10")
end

T["tag"]["a continuation line belongs to the segment above"] = function()
  answer("x")
  cursor(2)
  annotate.add(bufnr, "tagging")
  eq(only().obj.target.selector.value, "t=0,5")
end

T["tag"]["the last segment ends at the duration, else after srt_last_seconds"] = function()
  answer("x")
  cursor(5)
  annotate.add(bufnr, "tagging")
  eq(only().obj.target.selector.value, "t=20,30")
  vim.fn.delete(sidecar)
  session.duration = 64.5
  annotate.add(bufnr, "tagging")
  eq(only().obj.target.selector.value, "t=20,64.5")
end

T["tag"]["takes the loop span while a loop is on"] = function()
  answer("x")
  session.loop_on, session.loop_a, session.loop_b = true, 3, 8
  cursor(5)
  annotate.add(bufnr, "tagging")
  eq(only().obj.target.selector.value, "t=3,8")
end

T["tag"]["takes the selected lines"] = function()
  answer("x")
  cursor(1)
  annotate.add(bufnr, "tagging", { first = 3, last = 4 })
  eq(only().obj.target.selector.value, "t=5,20")
  annotate.add(bufnr, "tagging", { first = 4, last = 3 })
  eq(#stored(), 2)
end

T["tag"]["free text is allowed next to a code list, written trimmed"] = function()
  vim.fn.writefile({ "trygghet" }, fixture_dir .. "/codes.txt")
  answer("  something else  ")
  annotate.add(bufnr, "tagging")
  eq(only().obj.body.value, "something else")
end

T["tag"]["the prompt completes from the code list"] = function()
  vim.fn.writefile({ "\239\187\191trygghet", "# note", "otrygghet", "kontroll" }, fixture_dir .. "/codes.txt")
  local seen
  vim.ui.input = function(opts, cb)
    seen = opts
    cb("trygghet")
  end
  annotate.add(bufnr, "tagging")
  eq(seen.completion, "customlist,v:lua.require'hljod.annotate'.complete")
  eq(annotate.complete(""), { "trygghet", "otrygghet", "kontroll" })
  eq(annotate.complete("try"), { "trygghet", "otrygghet" })
  eq(annotate.complete("TRYG"), { "trygghet", "otrygghet" })
  eq(annotate.complete("zzz"), {})
  eq(only().obj.body.value, "trygghet")
  vim.fn.writefile({ "Övrigt", "Ärende" }, fixture_dir .. "/codes.txt")
  eq(annotate.complete("övr"), { "Övrigt" })
  eq(annotate.complete("ÄREN"), { "Ärende" })
end

T["tag"]["the code list override beats a codes.txt on the way up"] = function()
  vim.fn.writefile({ "nearby" }, fixture_dir .. "/codes.txt")
  vim.fn.writefile({ "chosen" }, fixture_dir .. "/mine.txt")
  setup({ annotation_codes = fixture_dir .. "/mine.txt" })
  eq((annotate.codes(bufnr)), { "chosen" })
end

T["tag"]["a cancelled or blank prompt writes nothing"] = function()
  answer(nil)
  annotate.add(bufnr, "tagging")
  answer("   ")
  annotate.add(bufnr, "tagging")
  eq(vim.fn.filereadable(sidecar), 0)
end

T["tag"]["a text given as an argument skips the prompt"] = function()
  vim.ui.input = function()
    error("must not prompt")
  end
  annotate.add(bufnr, "tagging", { value = "direkt" })
  eq(only().obj.body.value, "direkt")
end

T["comment"] = MiniTest.new_set()

T["comment"]["is stored with the comment purpose"] = function()
  answer("Ironiskt menat?")
  cursor(4)
  annotate.add(bufnr, "commenting")
  local annotation = only()
  eq(annotation.obj.motivation, "commenting")
  eq(annotation.obj.body.purpose, "commenting")
  eq(annotation.obj.body.value, "Ironiskt menat?")
  eq(annotation.obj.target.selector.value, "t=10,20")
end

T["creator"] = MiniTest.new_set()

T["creator"]["is written only when annotation_creator is set"] = function()
  answer("x")
  annotate.add(bufnr, "tagging")
  eq(only().obj.creator, nil)
  vim.fn.delete(sidecar)
  setup({ annotation_creator = "KN" })
  annotate.add(bufnr, "tagging")
  eq(only().obj.creator, { type = "Person", nickname = "KN" })
end

T["sidecar"] = MiniTest.new_set()

T["sidecar"]["lives next to the proofreading file and keeps unusable lines"] = function()
  vim.fn.writefile({ "garbage" }, sidecar)
  answer("x")
  annotate.add(bufnr, "tagging")
  annotate.add(bufnr, "bookmarking")
  local list, invalid = stored()
  eq(#list, 2)
  eq(invalid, { "garbage" })
  local lines = vim.fn.readfile(sidecar)
  eq(lines[#lines], "garbage")
  eq(notified("1 unusable line"), true)
end

T["sidecar"]["warns once per path about unusable lines"] = function()
  vim.fn.writefile({ "garbage" }, sidecar)
  answer("x")
  annotate.add(bufnr, "tagging")
  annotate.add(bufnr, "tagging")
  local count = 0
  for _, notice in ipairs(notices) do
    if notice.message:find("unusable") then
      count = count + 1
    end
  end
  eq(count, 1)
end

T["sidecar"]["other tools' additions between two actions are not lost"] = function()
  answer("x")
  annotate.add(bufnr, "tagging")
  local lines = vim.fn.readfile(sidecar)
  local foreign = vim.json.decode(lines[1])
  foreign.id = "urn:uuid:foreign"
  foreign.extra = { kept = true }
  lines[#lines + 1] = vim.json.encode(foreign)
  vim.fn.writefile(lines, sidecar)
  annotate.add(bufnr, "bookmarking")
  local list = stored()
  eq(#list, 3)
  local found
  for _, annotation in ipairs(list) do
    if annotation.obj.id == "urn:uuid:foreign" then
      found = annotation
    end
  end
  eq(found.obj.extra, { kept = true })
end

T["sidecar"]["is never touched by the proofreading file or an unattached buffer"] = function()
  vim.cmd("enew")
  local other = vim.api.nvim_get_current_buf()
  eq(annotate.add(other, "bookmarking"), false)
  eq(notified("not attached"), true)
  eq(vim.fn.filereadable(sidecar), 0)
end

T["delete"] = MiniTest.new_set()

T["delete"]["removes the only annotation on the cursor line"] = function()
  answer("a")
  cursor(3)
  annotate.add(bufnr, "tagging")
  cursor(4)
  annotate.add(bufnr, "tagging")
  cursor(3)
  annotate.delete(bufnr)
  local list = stored()
  eq(#list, 1)
  eq(list[1].start, 10)
end

T["delete"]["asks which when there are several"] = function()
  answer("kod")
  cursor(3)
  annotate.add(bufnr, "tagging")
  annotate.add(bufnr, "bookmarking", { first = 3, last = 3 })
  eq(#stored(), 2)
  local offered
  vim.ui.select = function(items, _, cb)
    offered = #items
    for i, item in ipairs(items) do
      if item.obj.motivation == "tagging" then
        cb(item, i)
      end
    end
  end
  annotate.delete(bufnr)
  eq(offered, 2)
  local list = stored()
  eq(#list, 1)
  eq(list[1].obj.motivation, "bookmarking")
end

T["delete"]["says so when the line has no annotation"] = function()
  cursor(1)
  annotate.delete(bufnr)
  eq(notified("no annotation to delete"), true)
end

T["delete"]["a span annotation belongs to the line where it starts"] = function()
  annotate.add(bufnr, "bookmarking", { first = 3, last = 5 })
  cursor(4)
  annotate.delete(bufnr)
  eq(#stored(), 1)
  cursor(3)
  annotate.delete(bufnr)
  eq(#stored(), 0)
end

T["edit"] = MiniTest.new_set()

T["edit"]["changes a comment's text and sets modified, not created"] = function()
  answer("first")
  cursor(3)
  annotate.add(bufnr, "commenting")
  local before = only()
  answer("second")
  annotate.edit(bufnr)
  local after = only()
  eq(after.obj.body.value, "second")
  eq(after.obj.id, before.obj.id)
  eq(after.obj.created, before.obj.created)
  eq(type(after.obj.modified), "string")
  eq(after.start, before.start)
end

T["edit"]["changes a tag's code, offering the old one as the default"] = function()
  answer("old")
  cursor(3)
  annotate.add(bufnr, "tagging")
  local default
  vim.ui.input = function(opts, cb)
    default = opts.default
    cb("new")
  end
  annotate.edit(bufnr)
  eq(default, "old")
  eq(only().obj.body.value, "new")
end

T["edit"]["an unchanged text is not a modification"] = function()
  answer("same")
  cursor(3)
  annotate.add(bufnr, "tagging")
  annotate.edit(bufnr)
  eq(only().obj.modified, nil)
end

T["edit"]["a bookmark has nothing to edit"] = function()
  cursor(3)
  annotate.add(bufnr, "bookmarking")
  annotate.edit(bufnr)
  eq(notified("no annotation to edit"), true)
  eq(only().obj.modified, nil)
end

T["edit"]["the text can be given as an argument"] = function()
  answer("a")
  cursor(3)
  annotate.add(bufnr, "tagging")
  vim.ui.input = function()
    error("must not prompt")
  end
  annotate.edit(bufnr, "b")
  eq(only().obj.body.value, "b")
end

T["display"] = MiniTest.new_set()

local function marks(details)
  return vim.api.nvim_buf_get_extmarks(bufnr, annotate.namespace(), 0, -1, { details = details })
end

T["display"]["is off by default and adds nothing to the buffer"] = function()
  answer("a")
  cursor(3)
  annotate.add(bufnr, "tagging")
  eq(annotate.display_mode(bufnr), nil)
  eq(#marks(), 0)
  eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)[3], "[00:05.00] SPEAKER_01: second")
end

T["display"]["the toggle shows a sign on the segment's first line"] = function()
  answer("a")
  cursor(3)
  annotate.add(bufnr, "tagging")
  cursor(1)
  annotate.add(bufnr, "commenting", { value = "c" })
  eq(annotate.toggle_display(bufnr), "sign")
  local found = marks(true)
  eq(#found, 2)
  eq({ found[1][2], found[2][2] }, { 0, 2 })
  eq(vim.trim(found[1][4].sign_text), "c")
  eq(vim.trim(found[2][4].sign_text), "t")
  eq(annotate.toggle_display(bufnr), nil)
  eq(#marks(), 0)
end

T["display"]["several kinds on one line share one sign"] = function()
  cursor(3)
  annotate.add(bufnr, "bookmarking")
  annotate.add(bufnr, "tagging", { value = "t" })
  annotate.toggle_display(bufnr)
  local found = marks(true)
  eq(#found, 1)
  eq(vim.trim(found[1][4].sign_text), "*")
end

T["display"]["the configured mode is used by the toggle and at attach"] = function()
  setup({ annotation_display = "text" })
  cursor(3)
  annotate.add(bufnr, "tagging", { value = "trygghet" })
  annotate.add(bufnr, "commenting", { value = "Ironiskt menat?" })
  eq(annotate.toggle_display(bufnr), "text")
  local found = marks(true)
  eq(#found, 1)
  eq(found[1][4].sign_text, nil)
  local shown = found[1][4].virt_text[1][1]
  eq(shown == '#trygghet  "Ironiskt menat?"' or shown == '"Ironiskt menat?"  #trygghet', true, shown)
  annotate.on_detach(bufnr)
  eq(#marks(), 0)
  annotate.on_attach(bufnr)
  eq(annotate.display_mode(bufnr), "text")
  eq(#marks(), 1)
end

T["display"]["follows a new annotation and an edit of the buffer"] = function()
  annotate.toggle_display(bufnr)
  eq(#marks(), 0)
  cursor(4)
  annotate.add(bufnr, "tagging", { value = "x" })
  eq(#marks(), 1)
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "[00:00.00] SPEAKER_00: new first" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
  eq(marks()[1][2], 4)
end

T["display"]["a deleted annotation disappears at once"] = function()
  cursor(3)
  annotate.add(bufnr, "tagging", { value = "x" })
  annotate.toggle_display(bufnr)
  eq(#marks(), 1)
  annotate.delete(bufnr)
  eq(#marks(), 0)
end

T["keys"] = MiniTest.new_set()

T["keys"]["annotation keys are mapped, three of them also in visual mode"] = function()
  local effective = keys.effective()
  for _, action in ipairs({
    "annotate_bookmark",
    "annotate_tag",
    "annotate_comment",
    "annotate_edit",
    "annotate_delete",
    "annotate_display",
  }) do
    local normal = vim.fn.maparg(effective[action], "n", false, true)
    eq(type(normal.callback), "function", action)
    local visual = vim.fn.maparg(effective[action], "x", false, true)
    eq(type(visual.callback) == "function", keys.visual_actions[action] == true, action)
  end
end

T["keys"]["the tag key tags the cursor segment"] = function()
  answer("viaKey")
  cursor(4)
  local map = vim.fn.maparg(keys.effective().annotate_tag, "n", false, true)
  map.callback()
  eq(only().obj.body.value, "viaKey")
  eq(only().obj.target.selector.value, "t=10,20")
end

T["keys"]["the tag key in visual mode tags the selected lines"] = function()
  answer("viaVisual")
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
  vim.cmd("normal! 3GVj")
  local map = vim.fn.maparg(keys.effective().annotate_tag, "x", false, true)
  map.callback()
  eq(only().obj.target.selector.value, "t=5,20")
end

T["keys"]["are in the help listing"] = function()
  local text = table.concat(require("hljod.help").lines(), "\n")
  for _, action in ipairs({
    "annotate_bookmark",
    "annotate_tag",
    "annotate_comment",
    "annotate_edit",
    "annotate_delete",
  }) do
    eq(text:find(keys.describe(action), 1, true) ~= nil, true, action)
  end
  eq(text:find(keys.effective().annotate_tag, 1, true) ~= nil, true)
end

T["commands"] = MiniTest.new_set()

T["commands"]["tag and comment take their text from the argument"] = function()
  cursor(3)
  vim.cmd("HljodTag trygghet")
  vim.cmd("HljodComment Ironiskt menat?")
  vim.cmd("HljodBookmark")
  local list = stored()
  eq(#list, 3)
  local values = {}
  for _, annotation in ipairs(list) do
    values[#values + 1] = annotation.obj.motivation
      .. ":"
      .. tostring(annotation.obj.body and annotation.obj.body.value)
  end
  table.sort(values)
  eq(values, { "bookmarking:nil", "commenting:Ironiskt menat?", "tagging:trygghet" })
end

T["commands"]["a range selects the lines"] = function()
  vim.cmd("3,4HljodTag over")
  eq(only().obj.target.selector.value, "t=5,20")
end

T["commands"]["a single address selects that line's segment, never the cursor or the playback point"] = function()
  session.last_time_pos = 12.5
  cursor(1)
  vim.cmd("3HljodTag x")
  eq(only().obj.target.selector.value, "t=5,10")
  vim.fn.delete(sidecar)
  vim.cmd(".HljodComment y")
  eq(only().obj.target.selector.value, "t=0,5")
  vim.fn.delete(sidecar)
  cursor(4)
  vim.cmd(".HljodBookmark")
  eq(only().obj.target.selector.value, "t=10,20")
  vim.fn.delete(sidecar)
  cursor(1)
  vim.cmd("4HljodBookmark")
  eq(only().obj.target.selector.value, "t=10,20")
end

T["commands"]["a single address beats an active loop"] = function()
  session.loop_on, session.loop_a, session.loop_b = true, 1, 2
  cursor(1)
  vim.cmd("5HljodTag x")
  eq(only().obj.target.selector.value, "t=20,30")
end

T["commands"]["a two-line range gives the span of both segments, for each command"] = function()
  session.last_time_pos = 1
  cursor(1)
  vim.cmd("3,4HljodTag x")
  vim.cmd("3,4HljodComment y")
  vim.cmd("3,4HljodBookmark")
  local list = stored()
  eq(#list, 3)
  for _, annotation in ipairs(list) do
    eq(annotation.obj.target.selector.value, "t=5,20", annotation.obj.motivation)
  end
end

T["commands"]["without a range the cursor, loop or position rules still apply"] = function()
  session.last_time_pos = 12.5
  cursor(3)
  vim.cmd("HljodBookmark")
  vim.cmd("HljodTag x")
  local values = {}
  for _, annotation in ipairs(stored()) do
    values[annotation.obj.motivation] = annotation.obj.target.selector.value
  end
  eq(values, { bookmarking = "t=12.5", tagging = "t=5,10" })
end

T["commands"]["a range on a line without a segment is refused with a message"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "" })
  session.last_time_pos = 12.5
  vim.cmd("1HljodTag x")
  vim.cmd("1HljodComment y")
  vim.cmd("1HljodBookmark")
  eq(vim.fn.filereadable(sidecar), 0)
  eq(notified("no segment on the selected lines"), true)
end

T["commands"]["only the capture commands take a range"] = function()
  for name, command in pairs(vim.api.nvim_get_commands({})) do
    if name:match("^Hljod") then
      local captures = name == "HljodTag" or name == "HljodComment" or name == "HljodBookmark"
      eq(command.range ~= nil, captures, name)
    end
  end
end

T["config"] = MiniTest.new_set()

T["config"]["rejects bad annotation settings"] = function()
  for _, bad in ipairs({ { annotation_creator = 5 }, { annotation_codes = "" }, { annotation_display = "banner" } }) do
    eq(pcall(config.setup, bad), false)
  end
  eq(
    pcall(config.setup, { annotation_display = "both", annotation_codes = "/x/codes.txt", annotation_creator = "KN" }),
    true
  )
end

T["config"]["the sidecar path follows the proofreading file"] = function()
  setup({ proof_suffix = "_korr" })
  local layout = config.derive_paths("/data/in/intervju03_korr.txt")
  eq(layout.annotations, "/data/in/intervju03_annotations.jsonl")
end

T["robust"] = MiniTest.new_set()

local function good_line(id)
  return annotations.encode(assert(annotations.new({
    motivation = "tagging",
    start = 5,
    end_ = 10,
    value = "kept",
    source = "clip.mp3",
    id = id or "urn:uuid:good",
    time = 1765789920,
  })))
end

--- Run every operation against a sidecar and fail on any Lua error.
local function exercise(label)
  local ok, err = pcall(function()
    annotate.set_display(bufnr, "both")
    cursor(3)
    annotate.add(bufnr, "tagging", { value = "new" })
    annotate.add(bufnr, "bookmarking", { first = 3, last = 3 })
    annotate.refresh(bufnr)
    vim.ui.select = function(items, _, cb)
      cb(items[1])
    end
    answer("edited")
    annotate.edit(bufnr)
    annotate.delete(bufnr)
    annotate.set_display(bufnr, false)
  end)
  eq(ok, true, { fail_reason = label .. ": " .. tostring(err) })
end

T["robust"]["a wrong-typed line never errors an operation and is kept unchanged"] = function()
  local valid = vim.json.decode(good_line("urn:uuid:wt"))
  valid.modified = "2025-12-15T09:13:00Z"
  valid.creator = { type = "Person", nickname = "KN" }
  valid.body.purpose = "tagging"
  for _, case in ipairs(helpers.wrong_type_cases(valid)) do
    vim.fn.writefile({ case.line, good_line() }, sidecar)
    exercise(case.name)
    local lines = vim.fn.readfile(sidecar)
    eq(lines[#lines], case.line, { fail_reason = case.name })
    local list, invalid = stored()
    eq(invalid, { case.line }, { fail_reason = case.name })
    eq(#list >= 2, true, { fail_reason = case.name })
  end
end

T["robust"]["a missing file is created by a capture"] = function()
  eq(vim.fn.filereadable(sidecar), 0)
  exercise("missing")
  eq(vim.fn.filereadable(sidecar), 1)
end

T["robust"]["an empty file is a valid empty list"] = function()
  vim.fn.writefile({}, sidecar)
  annotate.add(bufnr, "tagging", { value = "x" })
  eq(#stored(), 1)
end

T["robust"]["a partial last line is kept and the capture goes through"] = function()
  local handle = assert(io.open(sidecar, "wb"))
  handle:write(good_line() .. "\n" .. good_line("urn:uuid:cut"):sub(1, 50))
  handle:close()
  exercise("partial")
  local list, invalid = stored()
  eq(#invalid, 1)
  eq(#list >= 1, true)
end

T["robust"]["an unreadable file is never written over"] = function()
  vim.fn.writefile({ good_line() }, sidecar)
  vim.uv.fs_chmod(sidecar, tonumber("000", 8))
  local probe = io.open(sidecar, "rb")
  if probe then
    probe:close()
    vim.uv.fs_chmod(sidecar, tonumber("644", 8))
    MiniTest.skip("file stays readable (root)")
  end
  answer("x")
  cursor(3)
  eq(annotate.add(bufnr, "tagging"), true)
  annotate.add(bufnr, "bookmarking")
  annotate.delete(bufnr)
  annotate.edit(bufnr)
  annotate.set_display(bufnr, "sign")
  vim.uv.fs_chmod(sidecar, tonumber("644", 8))
  eq(vim.fn.readfile(sidecar), { good_line() })
  eq(notified("could not read annotations"), true)
  eq(#marks(), 0)
end

T["bookmark"]["uses the playing position when the cursor is before the first segment"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "" })
  session.last_time_pos = 12.5
  cursor(1)
  eq(annotate.add(bufnr, "bookmarking"), true)
  eq(only().obj.target.selector.value, "t=12.5")
end

T["bookmark"]["without a position falls back to the cursor segment"] = function()
  session.last_time_pos = nil
  cursor(3)
  annotate.add(bufnr, "bookmarking")
  eq(only().obj.target.selector.value, "t=5")
end

T["bookmark"]["without a position or a segment is refused with a message"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "" })
  session.last_time_pos = nil
  cursor(1)
  eq(annotate.add(bufnr, "bookmarking"), false)
  eq(notified("no segment on this line"), true)
  eq(vim.fn.filereadable(sidecar), 0)
end

T["bookmark"]["a selection or loop still wins over the position"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "" })
  session.last_time_pos = 12.5
  annotate.add(bufnr, "bookmarking", { first = 2, last = 2 })
  eq(only().obj.target.selector.value, "t=0,5")
end

T["permissions"] = MiniTest.new_set()

local function sidecar_mode()
  return vim.uv.fs_stat(sidecar).mode % 4096
end

T["permissions"]["a 0600 sidecar stays 0600 after capture, edit and delete"] = function()
  vim.fn.writefile({}, sidecar)
  vim.uv.fs_chmod(sidecar, 384)
  cursor(3)
  annotate.add(bufnr, "tagging", { value = "a" })
  eq(sidecar_mode(), 384)
  annotate.edit(bufnr, "b")
  eq(only().obj.body.value, "b")
  eq(sidecar_mode(), 384)
  annotate.delete(bufnr)
  eq(#stored(), 0)
  eq(sidecar_mode(), 384)
end

T["permissions"]["a new sidecar is created and leaves no temporary file"] = function()
  cursor(3)
  annotate.add(bufnr, "tagging", { value = "a" })
  eq(vim.fn.filereadable(sidecar), 1)
  for _, name in ipairs(vim.fn.readdir(fixture_dir)) do
    eq(name:find(".tmp", 1, true), nil, name)
  end
end

T["early start"] = MiniTest.new_set()

local function late_first_stamp()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "[00:03.20] SPEAKER_00: first speech",
    "[00:08.00] SPEAKER_01: second",
  })
end

T["early start"]["a bookmark before the first stamp shows on, and deletes from, the first line"] = function()
  late_first_stamp()
  session.last_time_pos = 1.5
  cursor(2)
  annotate.add(bufnr, "bookmarking")
  eq(only().obj.target.selector.value, "t=1.5")
  annotate.toggle_display(bufnr)
  local found = marks(true)
  eq(#found, 1)
  eq(found[1][2], 0)
  annotate.delete(bufnr) -- cursor is on line 2: nothing there
  eq(#stored(), 1)
  cursor(1)
  annotate.delete(bufnr)
  eq(#stored(), 0)
  eq(#marks(), 0)
end

T["early start"]["a comment before the first stamp can be edited from the first line"] = function()
  late_first_stamp()
  local line = annotations.encode(assert(annotations.new({
    motivation = "commenting",
    start = 1,
    end_ = 2,
    value = "intro",
    source = "clip.mp3",
  })))
  vim.fn.writefile({ line }, sidecar)
  cursor(1)
  annotate.edit(bufnr, "changed")
  eq(only().obj.body.value, "changed")
end

T["duplicate ids"] = MiniTest.new_set()

local function two_with_one_id()
  local function line(start, end_, text)
    return annotations.encode(assert(annotations.new({
      motivation = "tagging",
      start = start,
      end_ = end_,
      value = text,
      source = "clip.mp3",
      id = "urn:uuid:same",
    })))
  end
  vim.fn.writefile({ line(0, 5, "one"), line(5, 10, "two") }, sidecar)
end

T["duplicate ids"]["delete from the second line removes the second annotation"] = function()
  two_with_one_id()
  cursor(3)
  annotate.delete(bufnr)
  local list = stored()
  eq(#list, 1)
  eq(list[1].obj.body.value, "one")
end

T["duplicate ids"]["edit on the second line changes the second annotation"] = function()
  two_with_one_id()
  cursor(3)
  annotate.edit(bufnr, "changed")
  local values = {}
  for _, annotation in ipairs(stored()) do
    values[annotation.start] = annotation.obj.body.value
  end
  eq(values, { [0] = "one", [5] = "changed" })
end

T["duplicate ids"]["an entry that is gone from the fresh read is refused, nothing else changes"] = function()
  two_with_one_id()
  cursor(3)
  vim.ui.input = function(_, cb)
    vim.fn.writefile({ vim.fn.readfile(sidecar)[1] }, sidecar) -- another tool removed the second
    cb("changed")
  end
  annotate.edit(bufnr)
  eq(notified("changed on disk"), true)
  local list = stored()
  eq(#list, 1)
  eq(list[1].obj.body.value, "one")
end

T["duplicate ids"]["an entry that moved is still found when it is the only match"] = function()
  two_with_one_id()
  cursor(3)
  vim.ui.input = function(_, cb)
    local lines = vim.fn.readfile(sidecar)
    vim.fn.writefile({ lines[2], lines[1] }, sidecar) -- another tool reordered
    cb("changed")
  end
  annotate.edit(bufnr)
  local values = {}
  for _, annotation in ipairs(stored()) do
    values[annotation.start] = annotation.obj.body.value
  end
  eq(values, { [0] = "one", [5] = "changed" })
end

T["segment spans"] = MiniTest.new_set()

T["segment spans"]["follow the coverage rule with out-of-order and duplicate stamps"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "[00:10.00] SPEAKER_00: a",
    "[00:00.00] SPEAKER_00: b",
    "[00:05.00] SPEAKER_00: c",
  })
  session.duration = 40
  local derived = require("hljod.coverage").derive(
    require("hljod.parser").parse_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)),
    {},
    { duration = 40, last_seconds = config.current.srt_last_seconds }
  )
  local expected = {}
  for _, segment in ipairs(derived.segments) do
    expected[segment.index] = annotations.format_selector(segment.start, segment.end_)
  end
  for lnum = 1, 3 do
    vim.fn.delete(sidecar)
    cursor(lnum)
    annotate.add(bufnr, "tagging", { value = "x" })
    eq(only().obj.target.selector.value, expected[lnum], "line " .. lnum)
  end
  eq(expected, { "t=10,40", "t=0,5", "t=5,10" })
end

T["segment spans"]["a zero-length duplicate segment is refused, its twin works"] = function()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "[00:05.00] SPEAKER_00: a",
    "[00:05.00] SPEAKER_00: b",
  })
  session.duration = 9
  cursor(1)
  annotate.add(bufnr, "tagging", { value = "x" })
  eq(vim.fn.filereadable(sidecar), 0)
  eq(notified("nothing to annotate"), true)
  cursor(2)
  annotate.add(bufnr, "tagging", { value = "x" })
  eq(only().obj.target.selector.value, "t=5,9")
end

T["last segment"] = MiniTest.new_set()

local function last_stamp_at_50()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
    "[00:00.00] SPEAKER_00: first",
    "[00:50.00] SPEAKER_01: last",
  })
end

local function foreign(start, end_, text)
  return annotations.encode(assert(annotations.new({
    motivation = "commenting",
    start = start,
    end_ = end_,
    value = text,
    source = "clip.mp3",
  })))
end

T["last segment"]["an annotation past the provisional end belongs to the last line"] = function()
  last_stamp_at_50()
  eq(session.duration, nil)
  vim.fn.writefile({ foreign(60, 62, "later") }, sidecar)
  annotate.toggle_display(bufnr)
  local found = marks(true)
  eq(#found, 1)
  eq(found[1][2], 1)
end

T["last segment"]["can be edited and deleted from the last line"] = function()
  last_stamp_at_50()
  vim.fn.writefile({ foreign(60, 62, "late") }, sidecar)
  cursor(2)
  annotate.edit(bufnr, "changed")
  eq(only().obj.body.value, "changed")
  annotate.delete(bufnr)
  eq(#stored(), 0)
end

T["last segment"]["a new capture still takes the coverage span"] = function()
  last_stamp_at_50()
  cursor(2)
  annotate.add(bufnr, "tagging", { value = "x" })
  eq(only().obj.target.selector.value, "t=50,60")
end

T["last segment"]["setting the duration refreshes the display without a save"] = function()
  last_stamp_at_50()
  vim.fn.writefile({ foreign(55, 58, "a"), foreign(10, 12, "b") }, sidecar)
  annotate.toggle_display(bufnr)
  eq(#marks(), 2)
  vim.api.nvim_buf_clear_namespace(bufnr, annotate.namespace(), 0, -1)
  eq(#marks(), 0)
  session.duration = nil
  player.set_duration(session, 90)
  eq(#marks(), 2)
end

T["last segment"]["a rebuilt segment table refreshes the display, typing without a change does not"] = function()
  vim.fn.writefile({ foreign(1, 2, "a") }, sidecar)
  annotate.toggle_display(bufnr)
  eq(marks()[1][2], 0)
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "[00:00.00] SPEAKER_00: new" })
  player.rebuild_table(session, bufnr)
  eq(marks()[1][2], 1)
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "[00:00.50] SPEAKER_00: shifts" })
  player.rebuild_table(session, bufnr)
  eq(#marks(), 1)
  eq(marks()[1][2], 0)
  -- No change in the mapping: a redraw would clear this marker.
  local id = vim.api.nvim_buf_set_extmark(bufnr, annotate.namespace(), 0, 0, { virt_text = { { "probe" } } })
  player.rebuild_table(session, bufnr)
  eq(#vim.api.nvim_buf_get_extmark_by_id(bufnr, annotate.namespace(), id, {}) > 0, true)
end

return T

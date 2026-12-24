-- hljod.nvim: proofread a proofreading transcript while mpv plays the recording.
local annotate = require("hljod.annotate")
local config = require("hljod.config")
local diagnostics = require("hljod.diagnostics")
local keys = require("hljod.keys")
local mark_display = require("hljod.mark_display")
local marks = require("hljod.marks")
local player = require("hljod.player")
local help = require("hljod.help")
local hljod_cmd = require("hljod.hljod_cmd")
local status = require("hljod.status")
local subs = require("hljod.subs")
local waveform = require("hljod.waveform")
local winstate = require("hljod.winstate")
local worktime = require("hljod.worktime")
local paths = require("hljod.paths")
local parser = require("hljod.parser")
local speaker = require("hljod.speaker")

local M = {}

--- The selected line range when a visual-mode mapping runs, else nil.
--- Leaves visual mode, so the selection does not stay highlighted after
--- the action.
local function visual_lines()
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil
  end
  local a, b = vim.fn.line("v"), vim.fn.line(".")
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
  return math.min(a, b), math.max(a, b)
end

local function actions_for(bufnr)
  return {
    play_pause = function()
      player.toggle_pause(bufnr)
    end,
    play_from_start = function()
      player.play_from_start(bufnr)
    end,
    play_from_line = function()
      local first, last = visual_lines()
      if first then
        player.play_range(bufnr, first, last)
      else
        player.play_from_line(bufnr)
      end
    end,
    seek_back_3 = function()
      player.seek_relative(bufnr, -config.current.seek_back_seconds)
    end,
    seek_forward_3 = function()
      player.seek_relative(bufnr, config.current.seek_forward_seconds)
    end,
    speed_70 = function()
      player.set_speed_percent(bufnr, config.current.speed_presets[1])
    end,
    speed_100 = function()
      player.set_speed_percent(bufnr, config.current.speed_presets[2])
    end,
    speed_140 = function()
      player.set_speed_percent(bufnr, config.current.speed_presets[3])
    end,
    speed_step_up = function()
      player.speed_step(bufnr, config.current.speed_step_percent)
    end,
    speed_step_down = function()
      player.speed_step(bufnr, -config.current.speed_step_percent)
    end,
    loop_toggle = function()
      local first, last = visual_lines()
      if first then
        player.loop_range(bufnr, first, last)
      else
        player.toggle_loop(bufnr)
      end
    end,
    compare_toggle = function()
      player.toggle_compare(bufnr)
    end,
    loop_shift_back = function()
      player.shift_loop(bufnr, -1)
    end,
    loop_shift_forward = function()
      player.shift_loop(bufnr, 1)
    end,
    follow_toggle = function()
      player.toggle_follow(bufnr)
    end,
    annotate_bookmark = function()
      local first, last = visual_lines()
      annotate.add(bufnr, "bookmarking", { first = first, last = last })
    end,
    annotate_tag = function()
      local first, last = visual_lines()
      annotate.add(bufnr, "tagging", { first = first, last = last })
    end,
    annotate_comment = function()
      local first, last = visual_lines()
      annotate.add(bufnr, "commenting", { first = first, last = last })
    end,
    annotate_edit = function()
      annotate.edit(bufnr)
    end,
    annotate_delete = function()
      annotate.delete(bufnr)
    end,
    annotate_display = function()
      annotate.toggle_display(bufnr)
    end,
    next_unreviewed = function()
      player.goto_unreviewed(bufnr, 1, vim.v.count1)
    end,
    prev_unreviewed = function()
      player.goto_unreviewed(bufnr, -1, vim.v.count1)
    end,
    speaker_reply = function()
      speaker.new_reply(bufnr)
    end,
    speaker_interject = function()
      speaker.interject(bufnr)
    end,
    speaker_split = function()
      speaker.split(bufnr)
    end,
    speaker_switch = function()
      speaker.switch(bufnr)
    end,
    pause_put = function()
      require("hljod.pause").put(bufnr)
    end,
    help = function()
      help.open()
    end,
    stop = function()
      player.stop(bufnr)
    end,
    detach = function()
      annotate.on_detach(bufnr)
      player.detach_buffer(bufnr, true)
    end,
  }
end

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "hljod" })
end

local function clip_sources(path)
  local dir, stem = paths.clip_stem(path, config.current.proof_suffix, config.current.audio_exts)
  return paths.find_sources(dir, stem, config.current.proof_suffix), stem
end

local function read_file(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

--- Hint (never create) when a buffer belongs to a clip that has WhisperX
--- output but no proofreading file. Returns true when the hint applies.
--- Automatic attaches hint once per buffer; explicit ones every time.
local function hint_missing_proof(bufnr, explicit)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return false
  end
  local sources, stem = clip_sources(name)
  if (not sources.json and not sources.srt) or vim.fn.filereadable(sources.proof) == 1 then
    return false
  end
  -- Only the clip's own srt or JSON, or the missing proofreading file
  -- itself: any other buffer (e.g. a proofreading file named clip.txt
  -- under files = "*.txt") must not be told to create a second one.
  local normalized = paths.normalize(name) or name
  if normalized ~= sources.proof and normalized ~= sources.srt and normalized ~= sources.json then
    return false
  end
  if explicit or not vim.b[bufnr].hljod_init_hinted then
    vim.b[bufnr].hljod_init_hinted = true
    notify(
      string.format(
        "no proofreading file for %s yet; run :HljodInit to create %s from %s",
        stem,
        vim.fn.fnamemodify(sources.proof, ":t"),
        vim.fn.fnamemodify((sources.json or sources.srt) --[[@as string]], ":t")
      )
    )
  end
  return true
end

local pending_inits = {}

--- Write `payload` (the whole file, ending in a newline) to the new proofreading file without ever writing over
--- one, and reload an empty buffer that is open on it. `count` and `from` are for the message. Returns
--- (proof_path, status) as init does.
local function write_new_file(proof, tail, payload, count, from, via)
  local uv = vim.uv or vim.loop
  -- "wx" is O_EXCL: still no overwrite if the file appeared meanwhile.
  local fd = uv.fs_open(proof, "wx", 420)
  if not fd then
    notify(tail .. " already exists or cannot be written; not overwritten", vim.log.levels.WARN)
    return nil, "error"
  end
  local written = uv.fs_write(fd, payload)
  local closed = uv.fs_close(fd)
  if type(written) ~= "number" or written < #payload or not closed then
    -- Leave no partial file behind: it would block a retry.
    uv.fs_unlink(proof)
    notify(tail .. " could not be written completely; nothing was created", vim.log.levels.ERROR)
    return nil, "error"
  end
  -- An empty buffer already open on the new file is stale; reload it.
  local buf = vim.fn.bufnr(proof)
  if buf > 0 and vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].modified then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent! edit")
    end)
    -- The reload fires no TextChanged: an attached session would keep its
    -- empty segment table until the first edit or save.
    local session = player.get_session_for_buffer(buf)
    if session then
      player.rebuild_table(session, buf)
    end
  end
  notify(
    string.format(
      "created %s from %s (%d lines%s)",
      tail,
      vim.fn.fnamemodify(from, ":t"),
      count,
      via and ", with hljod's pauses" or ""
    )
  )
  return proof, "created"
end

--- Create <clip><proof_suffix>.txt next to the recording from the WhisperX
--- output: the JSON when present (its segment starts are the times the
--- downstream tools key on), else the srt. Never overwrites. `target` is
--- any clip-related path; default is the current buffer. Returns
--- (proof_path, status) with status "created", "exists", "no_source" or
--- "error"; proof_path is nil for "no_source" and "error".
---
--- With hljod_command set and a JSON the plugin can read, hljod writes the lines (with the pauses) and
--- init returns nil, "pending" at once: the editor does not wait for the command. The result then goes to
--- `opts.on_done(path, status)` and a notice. A failed command creates no file. `opts.plain` writes the file
--- the plugin's own way, without pauses, whatever hljod_command says.
---@return string? path
---@return "created"|"exists"|"pending"|"error"|"no_source" status
function M.init(target, opts)
  opts = opts or {}
  if target == nil or target == "" then
    target = vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf())
  end
  if target == "" then
    notify("HljodInit: no file name; give a clip path or open a clip file", vim.log.levels.WARN)
    return nil, "no_source"
  end
  local sources, stem = clip_sources(target)
  local tail = vim.fn.fnamemodify(sources.proof, ":t")
  local uv = vim.uv or vim.loop
  if uv.fs_stat(sources.proof) then
    notify(tail .. " already exists; not overwritten")
    return sources.proof, "exists"
  end
  -- A bang does not wait for the run: the file is opened exclusively, and the late answer leaves it alone.
  if pending_inits[sources.proof] and not opts.plain then
    notify(tail .. " is already being made by " .. hljod_cmd.name())
    return nil, "pending"
  end
  local lines, from = nil, nil
  if sources.json then
    local ok, data = pcall(vim.json.decode, read_file(sources.json) or "")
    lines = ok and parser.json_to_proof_lines(data) or {}
    if #lines > 0 then
      from = sources.json
    elseif sources.srt then
      notify(vim.fn.fnamemodify(sources.json, ":t") .. " has no usable segments; using the srt", vim.log.levels.WARN)
    end
  end
  if from and not opts.plain and hljod_cmd.configured() then
    pending_inits[sources.proof] = true
    hljod_cmd.proof(sources.json, function(payload, hljod_lines, reason)
      pending_inits[sources.proof] = nil
      local path, outcome
      if uv.fs_stat(sources.proof) then
        notify(tail .. " already exists; not overwritten")
        path, outcome = sources.proof, "exists"
      elseif not payload then
        notify(
          string.format(
            "HljodInit: %s; %s was not created. :HljodInit! writes it without the pauses, from %s",
            reason,
            tail,
            vim.fn.fnamemodify(sources.json, ":t")
          ),
          vim.log.levels.ERROR
        )
        path, outcome = nil, "error"
      else
        path, outcome = write_new_file(sources.proof, tail, payload, #hljod_lines, sources.json, true)
      end
      if opts.on_done then
        opts.on_done(path, outcome)
      end
    end)
    return nil, "pending"
  end
  if not from and sources.srt then
    lines = parser.srt_to_proof_lines(read_file(sources.srt) or "")
    if #lines > 0 then
      from = sources.srt
    end
  end
  if not from then
    notify(
      "HljodInit: no WhisperX output with segments found for "
        .. stem
        .. " (looked for "
        .. stem
        .. "_raw.json, "
        .. stem
        .. ".json, "
        .. stem
        .. ".srt)",
      vim.log.levels.ERROR
    )
    return nil, (sources.json or sources.srt) and "error" or "no_source"
  end
  ---@cast lines -nil  (set with `from`)
  return write_new_file(sources.proof, tail, table.concat(lines, "\n") .. "\n", #lines, from)
end

---@return hljod.Session?
local function attach_buffer(bufnr, audio_override, explicit)
  if hint_missing_proof(bufnr, explicit) and vim.api.nvim_buf_get_name(bufnr):lower():match("%.srt$") then
    -- An srt buffer is not a proofreading buffer; there is nothing to attach.
    return nil
  end
  -- An explicit attach (e.g. :HljodAttach) clears the detach flag.
  vim.b[bufnr].hljod_detached = nil
  local session = player.attach_buffer(bufnr, audio_override)
  if not session then
    return nil
  end
  -- Single lifecycle entry point: pending restart and future full
  -- restarts go through init.start (attach + player.start), not
  -- player.start alone.
  session.lifecycle_start = function(buf)
    M.start(buf)
  end
  keys.apply(bufnr, actions_for(bufnr))
  require("hljod.motions").attach(bufnr)
  marks.attach(bufnr)
  annotate.on_attach(bufnr)
  local group = vim.api.nvim_create_augroup("HljodBuffer" .. bufnr, { clear = true })
  mark_display.refresh(session, bufnr)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP", "BufWritePost" }, {
    group = group,
    buffer = bufnr,
    callback = function(args)
      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      local current = player.get_session_for_buffer(bufnr)
      if current then
        -- A save is when the clip's files may have changed (hljod writes them); a plain edit
        -- never reads a file.
        if args.event == "BufWritePost" then
          subs.refresh_labels(current, bufnr)
        end
        player.rebuild_table(current, bufnr)
        mark_display.refresh(current, bufnr)
      end
    end,
  })
  -- The problems that were found stay on their lines until the next save, also when lines come and go.
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      diagnostics.follow_text(bufnr)
    end,
  })
  -- `:edit` and a file changed outside Neovim: another text.
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    buffer = bufnr,
    callback = function()
      local current = player.get_session_for_buffer(bufnr)
      if current then
        player.refresh_table(current, bufnr)
        mark_display.refresh(current, bufnr)
        subs.check_soon(current, bufnr)
      end
    end,
  })
  subs.check_soon(session, bufnr)
  -- Scheduled: the buffer may be read in the background, and be current only for that.
  vim.schedule(worktime.sync)
  -- The clip's files can change while the buffer is not in use: look again when it is entered or
  -- Neovim gets focus, and rebuild only when the set of labels is not the same.
  vim.api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, {
    group = group,
    callback = function()
      if not vim.api.nvim_buf_is_valid(bufnr) or vim.api.nvim_get_current_buf() ~= bufnr then
        return
      end
      local current = player.get_session_for_buffer(bufnr)
      if current then
        local _, changed = subs.refresh_labels(current, bufnr)
        if changed then
          player.rebuild_table(current, bufnr)
          mark_display.refresh(current, bufnr)
        end
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    buffer = bufnr,
    callback = function()
      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      local current = player.get_session_for_buffer(bufnr)
      if current then
        subs.on_buf_write(current, bufnr)
      end
    end,
  })
  if config.current.waveform_editor and config.waveform_height() > 0 then
    waveform.open(session)
  end
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    status.apply_win(session, win)
  end
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    buffer = bufnr,
    callback = function()
      local current = player.get_session_for_buffer(bufnr)
      if current then
        status.apply_win(current, vim.api.nvim_get_current_win())
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      winstate.deactivate(vim.api.nvim_get_current_win(), bufnr, "winbar")
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(args)
      local win = tonumber(args.match)
      if win then
        status.restore_win(win, bufnr)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      annotate.on_detach(bufnr)
      player.detach_buffer(bufnr)
    end,
  })
  return session
end

---@return hljod.Session?
function M.attach(bufnr, audio_override)
  return attach_buffer(bufnr or vim.api.nvim_get_current_buf(), audio_override, true)
end

---@return hljod.Session?
function M.get_session(bufnr)
  return player.get_session_for_buffer(bufnr or vim.api.nvim_get_current_buf())
end

function M.start(bufnr)
  local buf = bufnr or vim.api.nvim_get_current_buf()
  if not M.get_session(buf) then
    attach_buffer(buf)
  end
  return player.start(buf)
end

function M.stop(bufnr)
  player.stop(bufnr or vim.api.nvim_get_current_buf())
end

function M.detach(bufnr)
  local buf = bufnr or vim.api.nvim_get_current_buf()
  annotate.on_detach(buf)
  player.detach_buffer(buf, true)
end

function M.toggle_pause(bufnr, cb)
  player.toggle_pause(bufnr or vim.api.nvim_get_current_buf(), cb)
end

function M.play_from_line(bufnr, cb)
  player.play_from_line(bufnr or vim.api.nvim_get_current_buf(), cb)
end

function M.play_from_start(bufnr, cb)
  player.play_from_start(bufnr or vim.api.nvim_get_current_buf(), cb)
end

function M.seek_relative(delta, bufnr, cb)
  player.seek_relative(bufnr or vim.api.nvim_get_current_buf(), delta, cb)
end

function M.set_speed_percent(percent, bufnr, cb)
  player.set_speed_percent(bufnr or vim.api.nvim_get_current_buf(), percent, cb)
end

function M.speed_step(delta_percent, bufnr, cb)
  player.speed_step(bufnr or vim.api.nvim_get_current_buf(), delta_percent, cb)
end

function M.toggle_loop(bufnr, cb)
  player.toggle_loop(bufnr or vim.api.nvim_get_current_buf(), cb)
end

function M.toggle_compare(bufnr)
  return player.toggle_compare(bufnr or vim.api.nvim_get_current_buf())
end

function M.play_range(first, last, bufnr, cb)
  player.play_range(bufnr or vim.api.nvim_get_current_buf(), first, last, cb)
end

function M.loop_range(first, last, bufnr, cb)
  player.loop_range(bufnr or vim.api.nvim_get_current_buf(), first, last, cb)
end

function M.shift_loop(direction, bufnr, cb)
  player.shift_loop(bufnr or vim.api.nvim_get_current_buf(), direction, cb)
end

function M.help()
  return help.open()
end

--- Annotate the current buffer: motivation is "bookmarking", "tagging" or
--- "commenting"; opts as in annotate.add (first, last, value).
function M.annotate(motivation, opts, bufnr)
  return annotate.add(bufnr or vim.api.nvim_get_current_buf(), motivation, opts)
end

function M.toggle_annotations(bufnr)
  return annotate.toggle_display(bufnr or vim.api.nvim_get_current_buf())
end

function M.toggle_follow(bufnr)
  return player.toggle_follow(bufnr or vim.api.nvim_get_current_buf())
end

--- Jump to the next (direction 1) or previous (-1) unreviewed segment.
function M.goto_unreviewed(direction, count)
  return player.goto_unreviewed(vim.api.nvim_get_current_buf(), direction, count or 1)
end

--- A new reply below the cursor line, for the speaker who is not the current one.
function M.speaker_reply()
  return speaker.new_reply(vim.api.nvim_get_current_buf())
end

--- Put a reply of the other speaker in at the cursor word; the rest of the line keeps its speaker.
function M.speaker_interject()
  return speaker.interject(vim.api.nvim_get_current_buf())
end

--- Split the cursor line between words; the rest goes to the other speaker.
function M.speaker_split()
  return speaker.split(vim.api.nvim_get_current_buf())
end

--- Change the speaker of the cursor line to the next one the reader knows.
function M.speaker_switch()
  return speaker.switch(vim.api.nvim_get_current_buf())
end

--- Put a measured pause in before the cursor word; `count` is half seconds given by hand (none:
--- measured from the machine's word times).
function M.pause_put(count)
  return require("hljod.pause").put(vim.api.nvim_get_current_buf(), count)
end

--- :HljodNextUnreviewed / :HljodPrevUnreviewed [count]. A count is a
--- positive whole number; anything else is refused with a message.
local function unreviewed_command(direction, arg)
  local count = 1 ---@type number?
  if arg ~= "" then
    count = tonumber(arg)
    if not count or count < 1 or count ~= math.floor(count) then
      vim.notify("hljod: count must be a positive whole number", vim.log.levels.WARN, { title = "hljod" })
      return
    end
  end
  M.goto_unreviewed(direction, count)
end

local function create_commands()
  vim.api.nvim_create_user_command("HljodWorktime", function(opts)
    worktime.show(opts.args)
  end, { nargs = "?", desc = "Show the working time of this recording (optional: longest pause counted, in minutes)" })
  vim.api.nvim_create_user_command("HljodStart", function()
    M.start()
  end, { desc = "Start mpv for this proofreading buffer" })
  vim.api.nvim_create_user_command("HljodStop", function()
    M.stop()
  end, { desc = "Stop mpv for this proofreading buffer" })
  vim.api.nvim_create_user_command("HljodDetach", function()
    M.detach()
  end, { desc = "Detach this buffer from hljod" })
  vim.api.nvim_create_user_command("HljodAttach", function(opts)
    local audio = opts.args ~= "" and opts.args or nil
    attach_buffer(vim.api.nvim_get_current_buf(), audio, true)
  end, { nargs = "?", desc = "Attach this buffer to its audio file" })
  vim.api.nvim_create_user_command("HljodInit", function(opts)
    M.init(opts.args, { plain = opts.bang })
  end, {
    nargs = "?",
    bang = true,
    complete = "file",
    desc = "Create the proofreading file from WhisperX output (never overwrites); ! without hljod's pauses",
  })
  vim.api.nvim_create_user_command("HljodPlayPause", function()
    M.toggle_pause()
  end, { desc = "Toggle play/pause" })
  vim.api.nvim_create_user_command("HljodPlayFromStart", function()
    M.play_from_start()
  end, { desc = "Play from the start" })
  vim.api.nvim_create_user_command("HljodPlayFromLine", function()
    M.play_from_line()
  end, { desc = "Play from the cursor line timestamp" })
  vim.api.nvim_create_user_command("HljodSeekBack", function()
    M.seek_relative(-config.current.seek_back_seconds)
  end, { desc = "Seek back (seek_back_seconds, exact)" })
  vim.api.nvim_create_user_command("HljodSeekForward", function()
    M.seek_relative(config.current.seek_forward_seconds)
  end, { desc = "Seek forward (seek_forward_seconds, exact)" })
  vim.api.nvim_create_user_command("HljodSpeedSet", function(opts)
    local percent = tonumber(opts.args)
    if percent then
      M.set_speed_percent(percent)
    end
  end, { nargs = 1, desc = "Set speed percent (any percent)" })
  vim.api.nvim_create_user_command("HljodSpeedStepUp", function()
    M.speed_step(config.current.speed_step_percent)
  end, { desc = "Speed up by speed_step_percent points" })
  vim.api.nvim_create_user_command("HljodSpeedStepDown", function()
    M.speed_step(-config.current.speed_step_percent)
  end, { desc = "Speed down by speed_step_percent points" })
  vim.api.nvim_create_user_command("HljodLoopToggle", function()
    M.toggle_loop()
  end, { desc = "Toggle loop mode (seek back N, loop M)" })
  vim.api.nvim_create_user_command("HljodCompareToggle", function()
    M.toggle_compare()
  end, { desc = "Toggle the machine-text compare overlay" })
  vim.api.nvim_create_user_command("HljodLoopShiftForward", function()
    M.shift_loop(1)
  end, { desc = "Shift loop span forward" })
  vim.api.nvim_create_user_command("HljodLoopShiftBack", function()
    M.shift_loop(-1)
  end, { desc = "Shift loop span back" })
  local function annotation_command(name, motivation, desc)
    vim.api.nvim_create_user_command(name, function(opts)
      local range = {}
      if opts.range > 0 then
        range = { first = opts.line1, last = opts.line2 }
      end
      range.value = opts.args ~= "" and opts.args or nil
      M.annotate(motivation, range)
    end, { nargs = "?", range = true, desc = desc })
  end
  annotation_command("HljodBookmark", "bookmarking", "Bookmark the playing position, loop span or selected lines")
  annotation_command("HljodTag", "tagging", "Tag the cursor segment, loop span or selected lines with a code")
  annotation_command("HljodComment", "commenting", "Comment on the cursor segment, loop span or selected lines")
  vim.api.nvim_create_user_command("HljodAnnotationEdit", function(opts)
    annotate.edit(vim.api.nvim_get_current_buf(), opts.args ~= "" and opts.args or nil)
  end, { nargs = "?", desc = "Edit the tag or comment on the cursor line" })
  vim.api.nvim_create_user_command("HljodAnnotationDelete", function()
    annotate.delete(vim.api.nvim_get_current_buf())
  end, { desc = "Delete an annotation on the cursor line" })
  vim.api.nvim_create_user_command("HljodAnnotationsToggle", function()
    M.toggle_annotations()
  end, { desc = "Show or hide annotation signs" })
  vim.api.nvim_create_user_command("HljodHelp", function()
    M.help()
  end, { desc = "Show hljod key help" })
  vim.api.nvim_create_user_command("HljodNextUnreviewed", function(opts)
    unreviewed_command(1, opts.args)
  end, { nargs = "?", desc = "Move to the next unreviewed segment (wraps; optional count)" })
  vim.api.nvim_create_user_command("HljodPrevUnreviewed", function(opts)
    unreviewed_command(-1, opts.args)
  end, { nargs = "?", desc = "Move to the previous unreviewed segment (wraps; optional count)" })
  vim.api.nvim_create_user_command("HljodSpeakerReply", function()
    M.speaker_reply()
  end, { desc = "New reply below the cursor line, for the other speaker" })
  vim.api.nvim_create_user_command("HljodSpeakerInterject", function()
    M.speaker_interject()
  end, { desc = "Put a reply of the other speaker in at the cursor word; the rest keeps its speaker" })
  vim.api.nvim_create_user_command("HljodSpeakerSwitch", function()
    M.speaker_switch()
  end, { desc = "Change the speaker of the cursor line to the next one the reader knows" })
  vim.api.nvim_create_user_command("HljodSpeakerSplit", function()
    M.speaker_split()
  end, { desc = "Split the cursor line here; the rest goes to the other speaker" })
  vim.api.nvim_create_user_command("HljodFollowToggle", function()
    M.toggle_follow()
  end, { desc = "Toggle cursor following the audio" })
end

function M.setup(user_config)
  config.setup(user_config)
  worktime.setup()
  local group = vim.api.nvim_create_augroup("Hljod", { clear = true })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local buf = vim.api.nvim_get_current_buf()
      winstate.restore_if_stale(win, buf, "winbar")
    end,
  })
  -- BufEnter and WinEnter too: a window can get our line without BufWinEnter (a split, :new).
  vim.api.nvim_create_autocmd({ "BufWinEnter", "BufEnter", "WinEnter" }, {
    group = group,
    callback = function()
      if not player.get_session_for_buffer(vim.api.nvim_get_current_buf()) then
        winstate.scrub(vim.api.nvim_get_current_win(), "winbar")
      end
    end,
  })
  local patterns = config.current.files
  if #patterns > 0 then
    vim.api.nvim_create_autocmd({ "BufReadPost", "BufEnter" }, {
      group = group,
      pattern = patterns,
      callback = function(args)
        -- BufEnter fires for every re-entry; attach is idempotent.
        -- An explicit detach (vim.b.hljod_detached) is durable.
        if not vim.b[args.buf].hljod_audio_key and not vim.b[args.buf].hljod_detached then
          attach_buffer(args.buf)
        end
      end,
    })
  end
  -- An srt is opened for many reasons: only one with its recording beside it gets the hint.
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    pattern = "*.srt",
    callback = function(args)
      local sources = clip_sources(vim.api.nvim_buf_get_name(args.buf))
      if config.derive_paths(sources.proof).audio then
        hint_missing_proof(args.buf)
      end
    end,
  })
  create_commands()
  require("hljod.motions").define_plugs()
end

return M

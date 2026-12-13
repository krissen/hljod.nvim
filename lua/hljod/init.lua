-- hljod.nvim: proofread a proofreading transcript while mpv plays the recording.
local config = require("hljod.config")
local keys = require("hljod.keys")
local player = require("hljod.player")
local help = require("hljod.help")
local status = require("hljod.status")
local subs = require("hljod.subs")
local waveform = require("hljod.waveform")
local winstate = require("hljod.winstate")

local M = {}

local function actions_for(bufnr)
  return {
    play_pause = function()
      player.toggle_pause(bufnr)
    end,
    play_from_start = function()
      player.play_from_start(bufnr)
    end,
    play_from_line = function()
      player.play_from_line(bufnr)
    end,
    seek_back_3 = function()
      player.seek_relative(bufnr, -3)
    end,
    seek_forward_3 = function()
      player.seek_relative(bufnr, 3)
    end,
    speed_70 = function()
      player.set_speed_percent(bufnr, 70)
    end,
    speed_100 = function()
      player.set_speed_percent(bufnr, 100)
    end,
    speed_140 = function()
      player.set_speed_percent(bufnr, 140)
    end,
    speed_step_up = function()
      player.speed_step(bufnr, 3)
    end,
    speed_step_down = function()
      player.speed_step(bufnr, -3)
    end,
    loop_toggle = function()
      player.toggle_loop(bufnr)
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
    help = function()
      help.open()
    end,
    stop = function()
      player.stop(bufnr)
    end,
    detach = function()
      player.detach_buffer(bufnr, true)
    end,
  }
end

local function attach_buffer(bufnr, audio_override)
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
    return M.start(buf)
  end
  keys.apply(bufnr, actions_for(bufnr))
  local group = vim.api.nvim_create_augroup("HljodBuffer" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      local current = player.get_session_for_buffer(bufnr)
      if current then
        player.rebuild_table(current, bufnr)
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
      player.detach_buffer(bufnr)
    end,
  })
  return session
end

function M.attach(bufnr, audio_override)
  return attach_buffer(bufnr or vim.api.nvim_get_current_buf(), audio_override)
end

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
  player.detach_buffer(bufnr or vim.api.nvim_get_current_buf(), true)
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

function M.shift_loop(direction, bufnr, cb)
  player.shift_loop(bufnr or vim.api.nvim_get_current_buf(), direction, cb)
end

function M.help()
  return help.open()
end

function M.toggle_follow(bufnr)
  return player.toggle_follow(bufnr or vim.api.nvim_get_current_buf())
end

local function create_commands()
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
    attach_buffer(vim.api.nvim_get_current_buf(), audio)
  end, { nargs = "?", desc = "Attach this buffer to its audio file" })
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
    M.seek_relative(-3)
  end, { desc = "Seek back 3 seconds (exact)" })
  vim.api.nvim_create_user_command("HljodSeekForward", function()
    M.seek_relative(3)
  end, { desc = "Seek forward 3 seconds (exact)" })
  vim.api.nvim_create_user_command("HljodSpeedSet", function(opts)
    local percent = tonumber(opts.args)
    if percent then
      M.set_speed_percent(percent)
    end
  end, { nargs = 1, desc = "Set speed percent (70, 100, 140, ...)" })
  vim.api.nvim_create_user_command("HljodSpeedStepUp", function()
    M.speed_step(3)
  end, { desc = "Speed +3 percentage points" })
  vim.api.nvim_create_user_command("HljodSpeedStepDown", function()
    M.speed_step(-3)
  end, { desc = "Speed -3 percentage points" })
  vim.api.nvim_create_user_command("HljodLoopToggle", function()
    M.toggle_loop()
  end, { desc = "Toggle loop mode (seek back N, loop M)" })
  vim.api.nvim_create_user_command("HljodLoopShiftForward", function()
    M.shift_loop(1)
  end, { desc = "Shift loop span forward" })
  vim.api.nvim_create_user_command("HljodLoopShiftBack", function()
    M.shift_loop(-1)
  end, { desc = "Shift loop span back" })
  vim.api.nvim_create_user_command("HljodHelp", function()
    M.help()
  end, { desc = "Show hljod key help" })
  vim.api.nvim_create_user_command("HljodFollowToggle", function()
    M.toggle_follow()
  end, { desc = "Toggle cursor following the audio" })
end

function M.setup(user_config)
  config.setup(user_config)
  local group = vim.api.nvim_create_augroup("Hljod", { clear = true })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function()
      winstate.capture_candidate(vim.api.nvim_get_current_win(), "winbar")
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local buf = vim.api.nvim_get_current_buf()
      winstate.restore_if_stale(win, buf, "winbar")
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
  create_commands()
end

return M

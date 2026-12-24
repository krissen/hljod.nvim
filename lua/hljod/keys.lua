-- Key table as data: action name -> suffix after the common prefix.
-- One scheme for Neovide and terminal alike: every action is
-- `<keys_prefix>` + suffix, normal mode only. The default prefix is
-- "<localleader>" (Vim's buffer-local mapping prefix); only a prefix
-- "'" shadows the mark jumps listed in README and design.md in
-- proofreading buffers.
local config = require("hljod.config")
local maps = require("hljod.maps")

local M = {}

-- Buffer-local mapping snapshots live in Lua memory (not vim.b): they may
-- contain Lua callbacks and are not serializable.
local snapshots = {}

-- Suffixes after the prefix, all reachable without Option
-- on a Swedish Mac keyboard (enforced by test_keys).
M.suffixes = {
  play_pause = "<Space>",
  play_from_line = "<CR>",
  seek_back_3 = "h",
  seek_forward_3 = "l",
  loop_toggle = "b",
  loop_shift_back = "k",
  loop_shift_forward = "j",
  follow_toggle = "f",
  compare_toggle = "v",
  annotate_bookmark = "m",
  annotate_tag = "t",
  annotate_comment = "c",
  annotate_edit = "e",
  annotate_delete = "x",
  annotate_display = "a",
  next_unreviewed = "n",
  prev_unreviewed = "N",
  speaker_reply = "o",
  speaker_interject = "i",
  speaker_split = "I",
  speaker_switch = "p",
  pause_put = "w",
  speed_70 = "7",
  speed_100 = "0",
  speed_140 = "8",
  speed_step_up = "+",
  speed_step_down = "-",
  play_from_start = "r",
  stop = "s",
  detach = "d",
  help = ".",
}

M.descriptions = {
  play_pause = "play/pause",
  play_from_line = "play from this line",
  seek_back_3 = "seek back 3 s",
  seek_forward_3 = "seek forward 3 s",
  loop_toggle = "loop on/off",
  loop_shift_back = "shift loop back",
  loop_shift_forward = "shift loop forward",
  follow_toggle = "cursor follow on/off",
  compare_toggle = "compare with machine text on/off",
  annotate_bookmark = "bookmark",
  annotate_tag = "tag",
  annotate_comment = "comment",
  annotate_edit = "edit annotation on this line",
  annotate_delete = "delete annotation on this line",
  annotate_display = "annotation signs on/off",
  next_unreviewed = "next unreviewed segment",
  prev_unreviewed = "previous unreviewed segment",
  speaker_reply = "new reply below this line (other speaker)",
  speaker_interject = "put a reply of the other speaker in at the cursor word (the rest keeps its speaker)",
  speaker_split = "split the line here; the rest is the other speaker's",
  speaker_switch = "change the speaker of this line",
  pause_put = "put a measured pause in before the cursor word (a count: half seconds by hand)",
  speed_70 = "speed 70%",
  speed_100 = "speed 100%",
  speed_140 = "speed 140%",
  speed_step_up = "speed +3 percentage points",
  speed_step_down = "speed -3 percentage points",
  play_from_start = "play from start",
  stop = "stop mpv",
  detach = "detach buffer",
  help = "show this help",
}

-- Actions that are also mapped in visual mode ("x"), where they act on
-- the selected lines.
M.visual_actions = {
  play_from_line = true,
  loop_toggle = true,
  annotate_bookmark = true,
  annotate_tag = true,
  annotate_comment = true,
}

--- Modes an action is mapped in: the configured keys_modes, plus "x" for
--- the visual-mode actions.
local function modes_for(action)
  local modes = vim.deepcopy(config.current.keys_modes)
  if M.visual_actions[action] and not vim.tbl_contains(modes, "x") then
    modes[#modes + 1] = "x"
  end
  return modes
end

--- Description of an action for mappings and help. The seek and speed
--- actions show the configured amounts (their names, such as seek_back_3,
--- are historical and stay valid for `keys` overrides).
function M.describe(action)
  local cfg = config.current
  if action == "seek_back_3" then
    return string.format("seek back %g s", cfg.seek_back_seconds)
  elseif action == "seek_forward_3" then
    return string.format("seek forward %g s", cfg.seek_forward_seconds)
  elseif action == "play_pause" and cfg.resume_rewind_seconds > 0 then
    return string.format("play/pause (a resume starts %g s earlier)", cfg.resume_rewind_seconds)
  elseif action == "speed_70" then
    return string.format("speed %g%%", cfg.speed_presets[1])
  elseif action == "speed_100" then
    return string.format("speed %g%%", cfg.speed_presets[2])
  elseif action == "speed_140" then
    return string.format("speed %g%%", cfg.speed_presets[3])
  elseif action == "speed_step_up" then
    return string.format("speed +%g percentage points", cfg.speed_step_percent)
  elseif action == "speed_step_down" then
    return string.format("speed -%g percentage points", cfg.speed_step_percent)
  end
  return M.descriptions[action] or action
end

--- Full lhs table: prefix + suffix, with user overrides from
--- config.keys (values there are complete lhs strings, or false to
--- disable an action).
function M.effective()
  local prefix = config.current.keys_prefix
  local effective = {}
  for action, suffix in pairs(M.suffixes) do
    effective[action] = prefix .. suffix
  end
  for action, lhs in pairs(config.current.keys) do
    effective[action] = lhs
  end
  return effective
end

local function register_which_key_group(bufnr)
  local ok, which_key = pcall(require, "which-key")
  if not ok then
    return
  end
  local spec = { mode = "n", group = "+hljod" }
  spec[1] = config.current.keys_prefix
  spec.buffer = bufnr
  pcall(which_key.add, { spec })
end

local find_buf_map = maps.find

local function restore_prev(bufnr, item)
  local prev = item.prev
  if type(prev) ~= "table" then
    return
  end
  local is_buflocal = prev.buffer == 1 or (type(prev.buffer) == "number" and prev.buffer > 0)
  if not is_buflocal then
    return
  end
  pcall(vim.api.nvim_buf_set_keymap, bufnr, prev.mode, item.lhs, prev.rhs or "", {
    noremap = prev.noremap == 1,
    silent = prev.silent == 1,
    expr = prev.expr == 1,
    nowait = prev.nowait == 1,
    desc = prev.desc,
    callback = prev.callback,
    replace_keycodes = prev.replace_keycodes ~= 0,
  })
end

--- Apply buffer-local mappings. actions maps action name ->
--- function(bufnr). Every mapping carries a desc, so which-key (when
--- the user has it) shows descriptions after the prefix; without
--- which-key everything works exactly the same.
--- Saves previous buffer-local mappings so detach can restore them.
function M.apply(bufnr, actions)
  if snapshots[bufnr] ~= nil then
    return true
  end
  local effective = M.effective()
  local plan = {}
  for action, lhs in pairs(effective) do
    if type(lhs) == "string" and lhs ~= "" and actions[action] then
      for _, mode in ipairs(modes_for(action)) do
        plan[#plan + 1] = { action = action, mode = mode, lhs = lhs }
      end
    end
  end

  -- check: snapshot existing mappings before any mutation
  local saved = {}
  for _, item in ipairs(plan) do
    saved[#saved + 1] = {
      mode = item.mode,
      lhs = item.lhs,
      prev = find_buf_map(bufnr, item.mode, item.lhs),
    }
  end

  -- do: install mappings; rollback on failure
  local installed = 0
  for i, item in ipairs(plan) do
    saved[i].callback = function()
      actions[item.action](bufnr)
    end
    local ok, err = pcall(vim.api.nvim_buf_set_keymap, bufnr, item.mode, item.lhs, "", {
      noremap = true,
      silent = true,
      desc = "hljod: " .. M.describe(item.action),
      callback = saved[i].callback,
    })
    if not ok then
      for j = installed, 1, -1 do
        local s = saved[j]
        if maps.delete_ours(bufnr, s.mode, s.lhs, maps.by_callback(s.callback)) ~= "theirs" then
          restore_prev(bufnr, s)
        end
      end
      vim.notify("hljod: could not apply keymaps: " .. tostring(err), vim.log.levels.ERROR)
      return false
    end
    installed = i
  end

  -- write state
  snapshots[bufnr] = saved
  register_which_key_group(bufnr)
  return true
end

--- Restore buffer-local mappings that existed before apply().
function M.restore(bufnr)
  local saved = snapshots[bufnr]
  if type(saved) ~= "table" then
    return
  end
  snapshots[bufnr] = nil
  -- Only a mapping that is still ours is taken away, and what was there before comes back only
  -- then: a mapping put on the key since is the user's (or another plugin's) and stays.
  local restore = {}
  for _, item in ipairs(saved) do
    if maps.delete_ours(bufnr, item.mode, item.lhs, maps.by_callback(item.callback)) ~= "theirs" then
      restore[#restore + 1] = item
    end
  end
  for _, item in ipairs(restore) do
    restore_prev(bufnr, item)
  end
end

return M

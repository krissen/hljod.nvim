-- Key table as data: action name -> suffix after the common prefix.
-- One scheme for Neovide and terminal alike: every action is
-- `<keys_prefix>` + suffix, normal mode only. The default prefix is
-- "§"; only a prefix "'" shadows the mark jumps listed in
-- README and design.md in korr buffers.
local config = require("hljod.config")

local M = {}

-- Suffixes after the prefix, all reachable without Shift or Option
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

--- Apply buffer-local mappings. actions maps action name ->
--- function(bufnr). Every mapping carries a desc, so which-key (when
--- the user has it) shows descriptions after the prefix; without
--- which-key everything works exactly the same.
function M.apply(bufnr, actions)
  local effective = M.effective()
  for action, lhs in pairs(effective) do
    if type(lhs) == "string" and lhs ~= "" and actions[action] then
      for _, mode in ipairs(config.current.keys_modes) do
        vim.api.nvim_buf_set_keymap(bufnr, mode, lhs, "", {
          noremap = true,
          silent = true,
          desc = "hljod: " .. (M.descriptions[action] or action),
          callback = function()
            actions[action](bufnr)
          end,
        })
      end
    end
  end
  register_which_key_group(bufnr)
end

return M

-- Key table as data: action name -> lhs. Neovide preset uses Cmd combos
-- exclusively (Option is not Alt in Neovide by default, see design (f));
-- play_pause is plain Cmd+Return because Cmd+Shift+Space is taken by
-- macOS before it ever reaches Neovide (ORDER 6).
local config = require("hljod.config")

local M = {}

M.presets = {
  neovide = {
    play_pause = "<D-CR>",
    play_from_start = "<D-S-R>",
    play_from_line = "<D-S-CR>",
    seek_back_3 = "<D-S-Left>",
    seek_forward_3 = "<D-S-Right>",
    speed_70 = "<D-S-7>",
    speed_100 = "<D-S-0>",
    speed_140 = "<D-S-8>",
    speed_step_up = "<D-S-+>",
    speed_step_down = "<D-S-->",
    loop_toggle = "<D-S-B>",
    loop_shift_back = "<D-S-H>",
    loop_shift_forward = "<D-S-L>",
    follow_toggle = "<D-S-F>",
    stop = false,
  },
  terminal = {
    play_pause = "<leader>a<Space>",
    play_from_start = "<leader>a<BS>",
    play_from_line = "<leader>a<CR>",
    seek_back_3 = "<leader>a<Left>",
    seek_forward_3 = "<leader>a<Right>",
    speed_70 = "<leader>a7",
    speed_100 = "<leader>a0",
    speed_140 = "<leader>a8",
    speed_step_up = "<leader>a+",
    speed_step_down = "<leader>a-",
    loop_toggle = "<leader>al",
    loop_shift_back = "<leader>a<lt>",
    loop_shift_forward = "<leader>a>",
    follow_toggle = "<leader>af",
    stop = false,
  },
}

-- Actions that are also safe to press while typing in insert mode under
-- the Neovide preset (Cmd+Shift combos never produce text characters).
local INSERT_ACTIONS = {
  play_pause = true,
  seek_back_3 = true,
  seek_forward_3 = true,
}

function M.effective()
  local preset_name = config.effective_keys_preset()
  local preset = vim.deepcopy(M.presets[preset_name])
  for action, lhs in pairs(config.current.keys) do
    preset[action] = lhs
  end
  return preset, preset_name
end

--- Apply buffer-local mappings. actions maps action name -> function(bufnr).
function M.apply(bufnr, actions)
  local effective, preset_name = M.effective()
  local modes = config.current.keys_modes
  for action, lhs in pairs(effective) do
    if type(lhs) == "string" and lhs ~= "" and actions[action] then
      local action_modes = {}
      for _, mode in ipairs(modes) do
        action_modes[#action_modes + 1] = mode
      end
      if preset_name == "neovide" and INSERT_ACTIONS[action] then
        local has_insert = false
        for _, mode in ipairs(action_modes) do
          if mode == "i" then
            has_insert = true
          end
        end
        if not has_insert then
          action_modes[#action_modes + 1] = "i"
        end
      end
      for _, mode in ipairs(action_modes) do
        vim.api.nvim_buf_set_keymap(bufnr, mode, lhs, "", {
          noremap = true,
          silent = true,
          callback = function()
            actions[action](bufnr)
          end,
        })
      end
    end
  end
end

return M

-- Floating key help (:HljodHelp and <prefix>?), ORDER 9 point 4.
local config = require("hljod.config")
local keys = require("hljod.keys")

local M = {}

local ORDER = {
  "play_pause",
  "play_from_line",
  "play_from_start",
  "seek_back_3",
  "seek_forward_3",
  "loop_toggle",
  "loop_shift_back",
  "loop_shift_forward",
  "speed_70",
  "speed_100",
  "speed_140",
  "speed_step_up",
  "speed_step_down",
  "follow_toggle",
  "stop",
  "help",
}

function M.lines()
  local effective = keys.effective()
  local lines = {
    "hljod — proofread with mpv",
    "",
    "Prefix: " .. config.current.keys_prefix .. "  (normal mode, korr buffers only)",
    "",
  }
  local width = 0
  for _, action in ipairs(ORDER) do
    local lhs = effective[action]
    if type(lhs) == "string" then
      local text = string.format("  %-18s %s", lhs, keys.descriptions[action] or action)
      lines[#lines + 1] = text
      width = math.max(width, #text)
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "A SPEAKER_xx: line inside a segment marks a speaker change; a plain line continues the segment."
  lines[#lines + 1] = "Close with q or Esc. Loop mode also shows the machine original (mini.diff overlay)."
  return lines
end

function M.open()
  local lines = M.lines()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local width = math.min(76, math.max(40, vim.o.columns - 4))
  local height = math.min(#lines + 2, vim.o.lines - 4)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " hljod keys ",
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.api.nvim_buf_set_keymap(buf, "n", "q", "", {
    noremap = true,
    silent = true,
    callback = close,
  })
  vim.api.nvim_buf_set_keymap(buf, "n", "<Esc>", "", {
    noremap = true,
    silent = true,
    callback = close,
  })
  return win
end

return M

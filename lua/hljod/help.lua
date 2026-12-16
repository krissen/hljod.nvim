-- Floating key help (:HljodHelp and <prefix>.).
local config = require("hljod.config")
local keys = require("hljod.keys")
local marks = require("hljod.marks")

local M = {}

local ACTIONS = {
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
  "compare_toggle",
  "annotate_bookmark",
  "annotate_tag",
  "annotate_comment",
  "annotate_edit",
  "annotate_delete",
  "annotate_display",
  "next_unreviewed",
  "prev_unreviewed",
  "speaker_reply",
  "speaker_interject",
  "speaker_split",
  "speaker_switch",
  "stop",
  "detach",
  "help",
}

function M.lines()
  local effective = keys.effective()
  local lines = {
    "hljod: proofread with mpv",
    "",
    "Prefix: " .. config.current.keys_prefix .. "  (normal mode, proofreading buffers only)",
    "",
  }
  for _, action in ipairs(ACTIONS) do
    local lhs = effective[action]
    if type(lhs) == "string" then
      lines[#lines + 1] = string.format("  %-18s %s", lhs, keys.describe(action))
    end
  end
  local mark_lines = marks.help_lines()
  if #mark_lines > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Marks around a word, with nvim-surround (normal mode; yss, visual S, ds and cs work too):"
    vim.list_extend(lines, mark_lines)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "A SPEAKER_xx: line inside a segment marks a speaker change; a plain line continues the segment."
  lines[#lines + 1] =
    "New reply, interjection and split put SPEAKER_nn: in as a snippet: type a number to change the speaker, Tab jumps to the text (for an interjection: the reply, then the moved text); not in a macro."
  lines[#lines + 1] =
    "w b e ge W B E gE, ) ( and is as skip the timestamp and the label: a count walks from text to text over the line ends, an operator stops at the end of the text of its line (db, d( at the first character take nothing)."
  lines[#lines + 1] = "In visual mode, play from line plays the selected lines' segments once and loop loops them."
  lines[#lines + 1] =
    "Bookmark, tag and comment take the cursor line's segment, the loop span or the selected lines (visual mode)."
  if config.current.save_warnings ~= "messages" then
    lines[#lines + 1] =
      "Problems in the file are diagnostics, checked when it is opened and saved: ]d and [d go to the next and the previous, Ctrl-W d shows the whole text."
  end
  if config.current.marks_display then
    lines[#lines + 1] =
      "Marks in the text (*emphasis*, <sound>, [comment], pauses, arrows, =) are shown as you type (highlight groups HljodEmphasis and HljodNote); a mark that does not show is not closed or not a mark."
  end
  lines[#lines + 1] = "Close with q or Esc. The compare key shows the machine original (mini.diff overlay)."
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
  local text_width = math.max(1, width - 2) -- minus the rounded border
  local needed = 0
  for _, line in ipairs(lines) do
    needed = needed + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / text_width))
  end
  local height = math.min(needed, math.max(1, vim.o.lines - 4))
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

-- Floating key help (:HljodHelp and <prefix>.).
--
-- The keys stand in groups by what one is doing, each with its explanation next to it. The help is
-- read while working, so the sentences are short. Whatever does not fit the window is reached by
-- scrolling, and the footer says so and where in the text one is.
local config = require("hljod.config")
local keys = require("hljod.keys")
local marks = require("hljod.marks")

local M = {}

--- Where to read more, in the one place that says it (the README for now).
M.MORE = "More: README.md of the plugin (github.com/krissen/hljod.nvim)"

--- The groups, in the order shown. `actions` are the actions of keys.lua; each is in exactly one
--- group (test_keys). `notes` come after the keys of the group: a string, or a function that
--- returns a string, a list of lines, or nil (what is added by something that may be absent).
--- A feature that has a line or lines to put in the help adds one entry to the notes of a group.
M.GROUPS = {
  {
    title = "Playback",
    actions = {
      "play_pause",
      "play_from_line",
      "play_from_start",
      "seek_back_3",
      "seek_forward_3",
      "speed_70",
      "speed_100",
      "speed_140",
      "speed_step_up",
      "speed_step_down",
    },
    notes = {},
  },
  {
    title = "Loop",
    actions = { "loop_toggle", "loop_shift_back", "loop_shift_forward" },
    notes = {},
  },
  {
    title = "Speaker lines",
    actions = { "speaker_reply", "speaker_interject", "speaker_split", "speaker_switch" },
    notes = {
      "A SPEAKER_nn: line inside a segment is a speaker change; a plain line goes on with the segment.",
      "The new label is a snippet: type a number, Tab jumps to the text. Not in a macro.",
    },
  },
  {
    title = "Moving and reading",
    actions = { "follow_toggle", "compare_toggle", "next_unreviewed", "prev_unreviewed" },
    notes = {
      "w b e ge, ) ( and is as skip the timestamp and the label; an operator stops at the end of its line.",
      function()
        if config.current.save_warnings ~= "messages" then
          return "Problems in the file are diagnostics: ]d and [d move between them, Ctrl-W d shows one."
        end
      end,
    },
  },
  {
    title = "Marks",
    actions = { "pause_put" },
    notes = {
      function()
        local lines = marks.help_lines()
        if #lines > 0 then
          table.insert(lines, 1, "Around a word, with nvim-surround (yss, visual S, ds and cs work too):")
        end
        return lines
      end,
      function()
        if config.current.marks_display then
          return "Marks show as you type them. One that does not show is not closed, or not a mark."
        end
      end,
    },
  },
  {
    title = "Annotations",
    actions = {
      "annotate_bookmark",
      "annotate_tag",
      "annotate_comment",
      "annotate_edit",
      "annotate_delete",
      "annotate_display",
    },
    notes = {
      "Bookmark, tag and comment take the segment of the cursor line, the loop span or the selected lines.",
    },
  },
  {
    title = "The rest",
    actions = { "stop", "detach", "help" },
    notes = {},
  },
}

--- A shorter sentence for the help than the one which-key shows (which-key has the room of one
--- line). The actions that show the configured amounts (seek, speed) are not here: keys.describe.
local TEXT = {
  play_from_line = "play from this line (visual: the selected lines)",
  loop_toggle = "loop what is heard, on/off (visual: the selection)",
  compare_toggle = "compare with the machine text (mini.diff)",
  speaker_reply = "new reply below, other speaker",
  speaker_interject = "reply of the other speaker at the cursor word",
  speaker_split = "split the line here, the rest is the other speaker's",
  speaker_switch = "change the speaker of this line",
  pause_put = "pause before this word (a count: half seconds)",
}

local function text_of(action)
  return TEXT[action] or keys.describe(action)
end

--- `text` broken at spaces into lines of at most `width` columns: the first starts after `first`,
--- the others after `hang`. A text that has room on one line is left as it is, columns and all.
local function wrap(text, width, first, hang)
  if vim.fn.strdisplaywidth(first .. text) <= width then
    return { first .. text }
  end
  local out = {}
  local line, prefix = nil, first
  for word in text:gmatch("%S+") do
    if line == nil then
      line = prefix .. word
    elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
      line = line .. " " .. word
    else
      out[#out + 1] = line
      prefix = hang
      line = prefix .. word
    end
  end
  out[#out + 1] = line or first
  return out
end

--- The width of the column of keys: the longest one that is shown, but not so wide that the
--- explanations have no room.
local function key_column(effective, width)
  local widest = 6
  for _, group in ipairs(M.GROUPS) do
    for _, action in ipairs(group.actions) do
      local lhs = effective[action]
      if type(lhs) == "string" then
        widest = math.max(widest, vim.fn.strdisplaywidth(lhs))
      end
    end
  end
  return math.min(widest, math.max(6, math.floor(width / 2) - 4))
end

--- The text of the help for a window `width` columns wide.
function M.lines(width)
  width = width or 76
  local effective = keys.effective()
  local column = key_column(effective, width)
  local lines = {
    "hljod: proofread with mpv",
    "Prefix: " .. config.current.keys_prefix .. "  (normal mode, proofreading buffers only)",
  }
  vim.list_extend(lines, wrap(M.MORE, width, "", "  "))
  for _, group in ipairs(M.GROUPS) do
    local rows = {}
    for _, action in ipairs(group.actions) do
      local lhs = effective[action]
      if type(lhs) == "string" then
        local pad = string.rep(" ", math.max(0, column - vim.fn.strdisplaywidth(lhs)))
        local first = "  " .. lhs .. pad .. "  "
        local hang = string.rep(" ", 4 + column)
        vim.list_extend(rows, wrap(text_of(action), width, first, hang))
      end
    end
    for _, note in ipairs(group.notes) do
      local value = note
      if type(note) == "function" then
        value = note()
      end
      if type(value) == "string" then
        value = { value }
      end
      for _, text in ipairs(value or {}) do
        -- A line that begins with spaces keeps its indent, also when it is wrapped.
        local indent = text:match("^(%s*)") or ""
        vim.list_extend(rows, wrap(vim.trim(text), width, indent, indent))
      end
    end
    if #rows > 0 then
      lines[#lines + 1] = ""
      lines[#lines + 1] = group.title
      vim.list_extend(lines, rows)
    end
  end
  return lines
end

local MAX_WIDTH = 76
local MIN_WIDTH = 40

--- The width of the float: the room there is, up to MAX_WIDTH, and no less than MIN_WIDTH unless
--- the editor has no room for that.
local function float_width()
  local room = vim.o.columns - 4
  return math.max(1, math.min(MAX_WIDTH, math.max(MIN_WIDTH, room), vim.o.columns - 2))
end

--- The first of `texts` that has room in the border of the window; Neovim cuts a longer one off at
--- the end, where it says how to close. The last one is the shortest.
local function fitting(win, texts)
  local width = vim.api.nvim_win_get_width(win)
  for _, text in ipairs(texts) do
    if vim.fn.strdisplaywidth(text) <= width then
      return text
    end
  end
  return texts[#texts]
end

--- The footer: how to scroll and close, and where in the text one is when not all of it fits.
local function footer_text(win)
  local info = vim.fn.getwininfo(win)[1]
  local total = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  local height = vim.api.nvim_win_get_height(win)
  local all = vim.api.nvim_win_text_height(win, {}).all
  if info and all > height then
    local place = string.format(" %d-%d/%d  ", info.topline, math.min(info.botline, total), total)
    return fitting(win, {
      place .. "j/k C-d/C-u scroll  q close ",
      place .. "j/k scroll  q close ",
      " j/k scroll  q close ",
      " j/k  q close ",
      " q close ",
    })
  end
  return fitting(win, { " q or Esc closes ", " q closes " })
end

local function refresh_footer(win)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_config(win, { footer = footer_text(win), footer_pos = "center" })
  end
end

--- Size and place the window from its text as the window wraps it (measured, since 'linebreak'
--- changes the count), and write the footer. Also after the editor is resized.
local function layout(win, buf)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local width = float_width()
  local max_height = math.max(1, vim.o.lines - 4)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, M.lines(width))
  vim.bo[buf].modifiable = false
  vim.api.nvim_win_set_config(win, { relative = "editor", row = 0, col = 0, width = width, height = max_height })
  local needed = vim.api.nvim_win_text_height(win, {}).all
  local height = math.max(1, math.min(needed, max_height))
  vim.api.nvim_win_set_config(win, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
  })
  -- The footer says which lines are shown, which Neovim knows only once the window is drawn.
  vim.cmd("redraw")
  refresh_footer(win)
end

function M.open()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, M.lines(float_width()))
  vim.bo[buf].modifiable = false
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = 0,
    col = 0,
    width = float_width(),
    height = 1,
    style = "minimal",
    border = "rounded",
    title = " hljod keys ",
    footer = " q or Esc closes ",
    footer_pos = "center",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  layout(win, buf)
  local group = vim.api.nvim_create_augroup("HljodHelp" .. win, { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      layout(win, buf)
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = group,
    pattern = tostring(win),
    callback = function()
      refresh_footer(win)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(win),
    once = true,
    callback = function()
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.api.nvim_buf_set_keymap(buf, "n", lhs, "", { noremap = true, silent = true, callback = close })
  end
  return win
end

--- The footer as it is now (for the tests).
function M.footer(win)
  return footer_text(win)
end

return M

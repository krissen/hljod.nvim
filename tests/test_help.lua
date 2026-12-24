-- The key help window (:HljodHelp): the keys in groups, what the window says about what is not in
-- view, its size from the text as the window wraps it, and the screen as it is drawn for a small
-- editor (80x24) and for a large one.

local help = require("hljod.help")
local keys = require("hljod.keys")
local config = require("hljod.config")
local hljod = require("hljod")

local eq = MiniTest.expect.equality

local saved = {}

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      vim.cmd("silent! %bwipeout!") -- an earlier file may leave buffers, one of them a *_proof.txt
    end,
    pre_case = function()
      saved = { lines = vim.o.lines, columns = vim.o.columns }
      -- Closing the help enters the buffer below it: a proofreading buffer an earlier file left would attach.
      vim.cmd("silent! %bwipeout!")
      config.setup({})
    end,
    post_case = function()
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end
      vim.o.lines, vim.o.columns = saved.lines, saved.columns
      config.setup({})
    end,
  },
})

local function size_editor(lines, columns)
  vim.o.lines, vim.o.columns = lines, columns
end

--- The window as it is drawn: the rows in view, framed with the title and the footer.
local function screen(win)
  local cfg = vim.api.nvim_win_get_config(win)
  local info = vim.fn.getwininfo(win)[1]
  local buf = vim.api.nvim_win_get_buf(win)
  local rows = vim.api.nvim_buf_get_lines(buf, info.topline - 1, info.topline - 1 + info.height, false)
  local function text_of(part)
    local out = {}
    for _, chunk in ipairs(part or {}) do
      out[#out + 1] = chunk[1]
    end
    return table.concat(out)
  end
  local function edge(text, left, fill, right)
    local pad = cfg.width - vim.fn.strchars(text)
    local before = math.floor(pad / 2)
    return left .. string.rep(fill, before) .. text .. string.rep(fill, pad - before) .. right
  end
  local out = { edge(text_of(cfg.title), "╭", "─", "╮") }
  for _, row in ipairs(rows) do
    out[#out + 1] = "│" .. row .. string.rep(" ", cfg.width - vim.fn.strchars(row)) .. "│"
  end
  out[#out + 1] = edge(text_of(cfg.footer), "╰", "─", "╯")
  return out
end

local function all_text(win)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
end

local function scroll(win, keys_)
  vim.api.nvim_win_call(win, function()
    vim.cmd("normal! " .. vim.keycode(keys_))
  end)
end

T["every action of keys.lua is in exactly one group"] = function()
  local seen = {}
  for _, group in ipairs(help.GROUPS) do
    for _, action in ipairs(group.actions) do
      seen[action] = (seen[action] or 0) + 1
    end
  end
  for action in pairs(keys.suffixes) do
    eq(seen[action], 1, { fail_reason = action .. " is in " .. tostring(seen[action]) .. " groups" })
  end
  for action in pairs(seen) do
    eq(keys.suffixes[action] ~= nil, true, { fail_reason = action .. " is no action" })
  end
end

T["every key is shown with its explanation on the same line, as the user has it"] = function()
  config.setup({ keys = { play_pause = "gg", detach = false } })
  local effective = keys.effective()
  local lines = help.lines()
  for action, lhs in pairs(effective) do
    if type(lhs) == "string" then
      local found
      for _, line in ipairs(lines) do
        if line:find(lhs, 1, true) == 3 and line:find(keys.describe(action):sub(1, 6), 1, true) then
          found = true
        end
        if line:sub(1, 2 + #lhs) == "  " .. lhs and line:sub(3 + #lhs, 3 + #lhs) == " " then
          found = true
        end
      end
      eq(found, true, { fail_reason = action .. " " .. lhs })
    end
  end
  local joined = table.concat(lines, "\n")
  eq(joined:find("detach buffer", 1, true), nil)
end

T["the one place to read more is named once"] = function()
  local count = 0
  for _, line in ipairs(help.lines()) do
    if line:find(":help hljod", 1, true) then
      count = count + 1
    end
  end
  eq(count, 1)
  eq(help.MORE:find(":help hljod", 1, true) ~= nil, true)
end

T["80x24: the text does not fit, the footer says so and where one is, and closing is always in it"] = function()
  size_editor(24, 80)
  local win = hljod.help()
  local height = vim.api.nvim_win_get_height(win)
  eq(height, 20)
  eq(vim.api.nvim_win_get_width(win), 76)
  local drawn = screen(win)
  local total = #all_text(win)
  eq(total > height, true)
  eq(drawn[1]:find("hljod keys", 1, true) ~= nil, true)
  local footer = drawn[#drawn]
  eq(footer:find("1-20/" .. total, 1, true) ~= nil, true, { fail_reason = footer })
  eq(footer:find("j/k C-d/C-u scroll", 1, true) ~= nil, true)
  eq(footer:find("q close", 1, true) ~= nil, true)
  for _, row in ipairs(drawn) do
    eq(vim.fn.strchars(row), 78, { fail_reason = row })
  end
  -- Down to the end: the position moves with it and the closing hint stays.
  scroll(win, "<C-d>")
  vim.wait(500, function()
    return help.footer(win):find(" 1-", 1, true) == nil
  end, 10)
  local moved = help.footer(win)
  eq(moved:find(" 1-", 1, true), nil, { fail_reason = moved })
  eq(moved:find("q close", 1, true) ~= nil, true)
  scroll(win, "G")
  vim.wait(500, function()
    return help.footer(win):find("-" .. total .. "/" .. total, 1, true) ~= nil
  end, 10)
  eq(help.footer(win):find("-" .. total .. "/" .. total, 1, true) ~= nil, true, { fail_reason = help.footer(win) })
  scroll(win, "<C-u>")
  scroll(win, "k")
  scroll(win, "j")
  vim.api.nvim_win_close(win, true)
end

T["a large window shows everything and the footer only says how to close"] = function()
  size_editor(90, 140)
  local win = hljod.help()
  eq(vim.api.nvim_win_get_height(win), #all_text(win))
  local drawn = screen(win)
  eq(drawn[#drawn]:find("q or Esc closes", 1, true) ~= nil, true)
  eq(drawn[#drawn]:find("/", 1, true), nil)
  eq(vim.fn.getwininfo(win)[1].topline, 1)
  eq(vim.fn.getwininfo(win)[1].botline, #all_text(win))
end

T["q and Esc close the window"] = function()
  for _, key in ipairs({ "q", "<Esc>" }) do
    local win = hljod.help()
    local map = vim.fn.maparg(vim.keycode(key) == vim.keycode("<Esc>") and "<Esc>" or key, "n", false, true)
    eq(pcall(map.callback), true)
    eq(vim.api.nvim_win_is_valid(win), false)
  end
end

T["the height is what the window makes of the text, in a narrow editor too"] = function()
  for _, columns in ipairs({ 30, 44, 60, 80 }) do
    size_editor(40, columns)
    local win = hljod.help()
    local needed = vim.api.nvim_win_text_height(win, {}).all
    eq(vim.api.nvim_win_get_height(win), math.min(needed, 36), { fail_reason = "columns " .. columns })
    eq(vim.api.nvim_win_get_width(win) + 2 <= columns, true, { fail_reason = "columns " .. columns })
    vim.api.nvim_win_close(win, true)
  end
end

T["the footer has room in the border, and always says how to close"] = function()
  for _, lines in ipairs({ 24, 90 }) do
    for columns = 12, 80 do
      size_editor(lines, columns)
      local win = hljod.help()
      local footer = help.footer(win)
      local reason = { fail_reason = columns .. " columns, " .. lines .. " lines: " .. footer }
      eq(vim.fn.strdisplaywidth(footer) <= vim.api.nvim_win_get_width(win), true, reason)
      eq(footer:find("q close", 1, true) ~= nil or footer:find("Esc closes", 1, true) ~= nil, true, reason)
      local drawn = screen(win)
      eq(drawn[#drawn]:find("close", 1, true) ~= nil, true, reason)
      if vim.api.nvim_win_text_height(win, {}).all > vim.api.nvim_win_get_height(win) and columns >= 24 then
        eq(footer:find("j/k scroll", 1, true) ~= nil or footer:find("C-u scroll", 1, true) ~= nil, true, reason)
      end
      vim.api.nvim_win_close(win, true)
    end
  end
end

T["VimResized lays the window out again"] = function()
  size_editor(90, 140)
  local win = hljod.help()
  local tall = vim.api.nvim_win_get_height(win)
  eq(tall > 20, true)
  size_editor(24, 80)
  vim.api.nvim_exec_autocmds("VimResized", {})
  eq(vim.api.nvim_win_get_height(win), 20)
  eq(vim.api.nvim_win_get_width(win), 76)
  eq(help.footer(win):find("1-20/", 1, true) ~= nil, true, { fail_reason = help.footer(win) })
  size_editor(90, 140)
  vim.api.nvim_exec_autocmds("VimResized", {})
  eq(vim.api.nvim_win_get_height(win), tall)
  eq(help.footer(win), " q or Esc closes ")
end

T["a group is left out when all its keys are turned off, and its notes stay with the others"] = function()
  config.setup({ keys = { loop_toggle = false, loop_shift_back = false, loop_shift_forward = false } })
  eq(table.concat(help.lines(), "\n"):find("\nLoop\n", 1, true), nil)
end

T["a note can be added to a group, as a line or lines that may be absent"] = function()
  local group = help.GROUPS[6]
  table.insert(group.notes, function()
    return { "  one", "  two" }
  end)
  table.insert(group.notes, function() end)
  local lines = help.lines()
  table.remove(group.notes)
  table.remove(group.notes)
  eq(vim.tbl_contains(lines, "  one") and vim.tbl_contains(lines, "  two"), true)
end

return T

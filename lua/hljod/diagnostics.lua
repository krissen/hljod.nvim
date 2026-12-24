-- The problems of the proofreading file as Neovim diagnostics: the display, and the one message at
-- save. What is a problem, how severe it is and where on the line it stands is in proof_rules.lua;
-- when the check runs is in subs.lua and init.lua.
local proof_rules = require("hljod.proof_rules")

local M = {}

local namespace = vim.api.nvim_create_namespace("hljod")
local marks = vim.api.nvim_create_namespace("hljod_diagnostic_lines")

-- Above annotation signs (Neovim's default for an extmark, 4096), mini.diff's (199) and the loop
-- sign (150): a sign column is often one sign wide, and the sign is all that is seen of a problem
-- by default. Neovim's own default for diagnostics is 10.
local SIGN_PRIORITY = 4100

-- Per buffer, what was last set: { { diagnostic, lnum = the line's mark, range = the range's } }.
local shown = {}
local configured = false

--- The namespace takes the user's own settings, as they are when a sign is drawn; only a sign
--- priority that the user has not set is ours. Settings the user has made for the namespace stay.
local function configure()
  if configured then
    return
  end
  configured = true
  if vim.diagnostic.config(nil, namespace).signs ~= nil then
    return
  end
  vim.diagnostic.config({
    signs = function(ns, bufnr)
      local signs = vim.diagnostic.config().signs
      if type(signs) == "function" then
        signs = signs(ns, bufnr)
      end
      if not signs then
        ---@diagnostic disable-next-line: return-type-mismatch -- false turns the signs off
        return false
      end
      return vim.tbl_extend("keep", type(signs) == "table" and signs or {}, { priority = SIGN_PRIORITY })
    end,
  }, namespace)
end

local function set(bufnr, items)
  local list = {}
  for _, item in ipairs(items) do
    if not item.gone then
      list[#list + 1] = item.diagnostic
    end
  end
  vim.diagnostic.set(namespace, bufnr, list)
end

--- Show `entries` (as proof_rules.save_problems returns them) in the buffer, in place of those
--- shown before.
function M.show(bufnr, entries)
  configure()
  vim.api.nvim_buf_clear_namespace(bufnr, marks, 0, -1)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local items = {}
  for index, entry in ipairs(entries) do
    local lnum = entry.lnum and math.min(entry.lnum, #lines)
    local first, last = 0, 0
    if lnum then
      first, last = proof_rules.problem_range(entry, lines[lnum])
    end
    local item = {
      diagnostic = {
        lnum = (lnum or 1) - 1,
        col = first,
        end_lnum = (lnum or 1) - 1,
        end_col = last,
        severity = vim.diagnostic.severity[proof_rules.severity(entry.rule)],
        message = proof_rules.save_problem_text(entry),
        source = "hljod",
        code = entry.rule,
      },
    }
    if lnum then
      -- The whole line with its end, so that the mark is gone when the line is, and not when the
      -- text of it is rewritten.
      item.lnum = vim.api.nvim_buf_set_extmark(bufnr, marks, lnum - 1, 0, {
        end_row = lnum,
        end_col = 0,
        invalidate = true,
        undo_restore = true,
      })
    end
    -- For what is about the whole file: the beginning of the first line.
    item.range = vim.api.nvim_buf_set_extmark(bufnr, marks, (lnum or 1) - 1, first, { end_col = last })
    items[index] = item
  end
  shown[bufnr] = #items > 0 and items or nil
  set(bufnr, items)
end

--- Put the diagnostics on the lines they were found on, after an edit. Neovim moves the sign, the
--- underline and `]d` itself, but not the line number of vim.diagnostic.get(), which the lists, the
--- status lines and other plugins read, and it leaves the sign of a deleted line on the next one.
function M.follow_text(bufnr)
  local items = shown[bufnr]
  if not items or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local at = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, marks, 0, -1, { details = true })) do
    at[mark[1]] = mark
  end
  local moved = false
  for _, item in ipairs(items) do
    local line, range = at[item.lnum], at[item.range]
    if not item.lnum then
      if range and range[2] > 0 then
        -- What is about the whole file stays on the first line; Neovim's sign followed the text.
        moved = true
        vim.api.nvim_buf_set_extmark(bufnr, marks, 0, 0, { id = item.range, end_col = 0 })
      end
    elseif line and range then
      local gone = line[4].invalid == true
      local diagnostic = item.diagnostic
      local row = line[2]
      -- (A range that has been pulled to another line, by a join or a split, is not used.)
      local same = range[2] == row and range[4].end_row == row
      local first = same and range[3] or diagnostic.col
      local last = same and range[4].end_col or diagnostic.end_col
      if
        gone ~= (item.gone == true)
        or not gone and (row ~= diagnostic.lnum or first ~= diagnostic.col or last ~= diagnostic.end_col)
      then
        moved = true
        item.gone = gone
        diagnostic.lnum, diagnostic.end_lnum = row, row
        diagnostic.col, diagnostic.end_col = first, last
      end
    end
  end
  if moved then
    set(bufnr, items)
  end
end

--- Take the buffer's diagnostics away (detach, wipeout).
function M.clear(bufnr)
  shown[bufnr] = nil
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, marks, 0, -1)
    vim.diagnostic.reset(namespace, bufnr)
  end
end

--- The one message of a save, or nil when there is nothing to say. It names the first line, and it
--- is all there is to see when diagnostics are turned off for the buffer or the namespace.
function M.summary(bufnr, entries)
  local problems, first, first_left = 0, nil, nil
  for _, entry in ipairs(entries) do
    if proof_rules.severity(entry.rule) == "INFO" then
      first_left = math.min(first_left or math.huge, entry.lnum or math.huge)
    else
      problems = problems + 1
      first = math.min(first or math.huge, entry.lnum or math.huge)
    end
  end
  if problems == 0 and not first_left then
    return nil
  end
  local text
  if problems == 0 then
    text = "no problems found, but not everything could be checked"
      .. (first_left < math.huge and " (line " .. first_left .. ")" or "")
  elseif first == math.huge then
    text = (problems == 1 and "1 problem" or problems .. " problems") .. " with the file as a whole"
  elseif problems == 1 then
    text = "1 problem, on line " .. first
  else
    text = problems .. " problems, the first on line " .. first
  end
  if problems > 0 and first_left then
    text = text .. ", and not everything could be checked"
  end
  if not vim.diagnostic.is_enabled({ bufnr = bufnr, ns_id = namespace }) then
    text = text .. "; diagnostics are turned off here"
  elseif vim.fn.maparg("]d", "n") ~= "" then
    text = text .. (problems + (problems == 0 and 1 or 0) == 1 and "; ]d goes to it" or "; ]d goes to the next")
  end
  return "hljod: " .. text
end

function M.namespace()
  return namespace
end

return M

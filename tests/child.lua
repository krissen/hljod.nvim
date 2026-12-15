-- Helpers for the tests that type keys into a child Neovim (test_speaker_flow.lua,
-- test_speaker_labels.lua): a clip on disk, a child with it open and attached, and the waits.

local parser = require("hljod.parser")
local helpers = dofile("tests/helpers.lua")

local M = {}

local fixture_dir = nil
local counter = 0
M.children = {}

--- Words of a text as the machine transcript has them.
function M.words(text)
  local out = {}
  for word in text:gmatch("%S+") do
    out[#out + 1] = { word = word }
  end
  return out
end

--- A clip on disk: proof file, placeholder audio, the machine srt (the proof file's own lines),
--- the machine JSON from opts.machine = { { start, text, speaker }, ... }, and opts.corrections (a
--- table) as the corrections file.
function M.make_clip(lines, opts)
  opts = opts or {}
  counter = counter + 1
  fixture_dir = fixture_dir or helpers.fixture_dir("speaker-flow")
  local stem = string.format("%s/clip%d", fixture_dir, counter)
  -- The directory is shared by the test files of a run, so a sidecar left by an earlier clip of the
  -- same number must not be read as this clip's.
  for _, suffix in ipairs({ ".json", "_corrections.json" }) do
    vim.fn.delete(stem .. suffix)
  end
  vim.fn.writefile({ "not audio" }, stem .. ".mp3")
  vim.fn.writefile(lines, stem .. "_proof.txt")
  vim.fn.writefile(vim.split(parser.to_srt(lines, 20), "\n"), stem .. ".srt")
  if opts.machine then
    local segments = {}
    for _, segment in ipairs(opts.machine) do
      segments[#segments + 1] = {
        start = segment[1],
        ["end"] = segment[1] + 4,
        text = segment[2],
        speaker = segment[3] == nil and "SPEAKER_00" or segment[3] or nil,
        words = M.words(segment[2]),
      }
    end
    vim.fn.writefile({ vim.json.encode({ segments = segments }) }, stem .. ".json")
  end
  if opts.corrections then
    vim.fn.writefile({ vim.json.encode(opts.corrections) }, stem .. "_corrections.json")
  end
  return stem
end

--- A child Neovim with the clip's proof file open and attached. opts.config is the setup table,
--- opts.mini_diff turns mini.diff on, opts.runtimepath adds a directory.
function M.open_child(stem, opts)
  opts = opts or {}
  local child = MiniTest.new_child_neovim()
  M.children[#M.children + 1] = child
  child.start({ "--headless", "--noplugin", "-u", "tests/minimal_init.lua" })
  child.lua("vim.g.maplocalleader = ','")
  if opts.runtimepath then
    child.lua("vim.opt.runtimepath:append(...)", { opts.runtimepath })
  end
  if opts.mini_diff then
    child.lua([[local mini_diff = require("mini.diff"); mini_diff.setup({ source = mini_diff.gen_source.none() })]])
  end
  local cfg = vim.tbl_extend("force", { window = false, waveform_editor = false }, opts.config or {})
  child.lua('require("hljod").setup(...)', { cfg })
  child.lua([[
    _G.notes = {}
    vim.notify = function(message) table.insert(_G.notes, message) end
  ]])
  child.cmd("edit " .. vim.fn.fnameescape(stem .. "_proof.txt"))
  return child
end

function M.lines_of(child)
  return child.api.nvim_buf_get_lines(0, 0, -1, false)
end

function M.wait_mode(child, mode)
  helpers.wait_until(function()
    return child.fn.mode() == mode
  end, "mode " .. mode)
end

--- The cursor as { line, column }.
function M.cursor_of(child)
  return child.api.nvim_win_get_cursor(0)
end

--- Put the cursor on a line and a byte column (0-based), as the key sees it.
function M.put_cursor(child, line, col)
  child.api.nvim_win_set_cursor(0, { line, col })
end

--- Leave insert mode and wait until the speaker line is no longer being written.
function M.finish(child)
  child.type_keys("<Esc>")
  M.wait_mode(child, "n")
  helpers.wait_until(function()
    return not child.lua_get('require("hljod.speaker").active(vim.api.nvim_get_current_buf())')
  end, "the speaker line to be finished")
end

--- Stop every child that was started.
function M.stop_all()
  for _, child in ipairs(M.children) do
    pcall(child.stop)
  end
  M.children = {}
end

return M

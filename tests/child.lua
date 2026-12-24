-- Helpers for the tests that type keys into a child Neovim (test_speaker_flow.lua,
-- test_speaker_labels.lua): a clip on disk, a child with it open and attached, and the waits.

local parser = require("hljod.parser")
local helpers = dofile("tests/helpers.lua")

local M = {}

---@type string?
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
  for _, suffix in ipairs({ ".json", "_corrections.json", "_worktime.jsonl" }) do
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

--- What the reader makes of every line of the buffer, for the invariant of the speaker keys:
--- { [lnum] = { raw, speaker, source, text, timestamped } } with the speaker `sequence` gives
--- (a label, the transcript's, or a carried guess) and `text`, the text of the line without its
--- label, as the reader has it.
function M.reader_state(child)
  return child.lua_get([[(function()
    local session = require("hljod.player").get_session_for_buffer(0)
    local ctx = require("hljod.subs").clip_context(session, 0)
    local parser = require("hljod.parser")
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local out = {}
    for _, entry in ipairs(require("hljod.speaker").sequence(lines, ctx.segments, session.clip_labels)) do
      out[tostring(entry.lnum)] = {
        raw = lines[entry.lnum],
        speaker = entry.speaker,
        source = entry.source,
        timestamped = parser.parse_line(lines[entry.lnum]) ~= nil,
      }
    end
    for _, segment in ipairs(parser.parse_lines(lines, session.clip_labels)) do
      for _, part in ipairs(segment.parts) do
        if out[tostring(part.lnum)] then
          out[tostring(part.lnum)].text = part.text
        end
      end
    end
    return out
  end)()]])
end

--- The invariant of every key that puts in or changes a speaker, with the reader as the oracle:
--- each line but the ones in `skip` has the same speaker AND the same text as before, or it had no
--- label of its own and the notice names it, whatever the key was. `before` and `after` are
--- `reader_state`s, `map` gives the line number after the key for a line number before it, `named`
--- is the text of the notices. A line that was only a guess is not written on (its text is what it
--- was); a timestamped line without a label that follows is not named (the file does not say
--- whose it is, before or after). A plain line that kept its speaker by a label written in front
--- of it has the same speaker and the same text. Returns nil, or what is wrong, as text.
function M.others_differ(before, after, map, skip, named)
  local lnums = {}
  for key in pairs(before) do
    lnums[#lnums + 1] = tonumber(key)
  end
  table.sort(lnums)
  local following = false
  for _, lnum in ipairs(lnums) do
    local was, now = before[tostring(lnum)], after[tostring(map(lnum))]
    local changed = false
    if not skip[lnum] then
      if not now then
        return string.format("line %d is not a line of the transcript any more", lnum)
      elseif now.speaker ~= was.speaker or now.text ~= was.text then
        changed = true
        local own_label = not was.timestamped and was.text ~= was.raw
        if own_label then
          return string.format(
            "line %d had a label of its own and is now %s: %s (was %s: %s)",
            lnum,
            now.speaker,
            now.text,
            was.speaker,
            was.text
          )
        elseif now.text ~= was.text or now.raw ~= was.raw then
          return string.format("line %d was written on: %s (was %s)", lnum, now.raw, was.raw)
        elseif not was.timestamped then
          local stretch = named:find("line " .. map(lnum) .. " has no speaker label", 1, true) ~= nil
          if not (stretch or following) then
            return string.format("line %d follows %s without a notice: %s", lnum, now.speaker, named)
          end
        elseif was.source ~= "carried" then
          return string.format("line %d is now %s, was %s", lnum, now.speaker, was.speaker)
        end
      end
    end
    following = changed and not was.timestamped
  end
  return nil
end

--- Stop every child that was started.
function M.stop_all()
  for _, child in ipairs(M.children) do
    pcall(child.stop)
  end
  M.children = {}
end

return M

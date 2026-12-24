-- The transcription marks shown in the text (hljod.nvim#46): what is marked and with which group, that
-- it is the reading of the save check, that it follows the typing and reads no more than it needs,
-- and that the other highlights stay readable with it.

local mark_display = require("hljod.mark_display")
local parser = require("hljod.parser")
local proof_rules = require("hljod.proof_rules")
local clips = dofile("tests/child.lua")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      for _, child in ipairs(clips.children) do
        pcall(child.stop)
      end
      clips.children = {}
    end,
  },
})

local STAMP = "[00:00.00] SPEAKER_00: "

--- The marked texts of the lines, as "group:text" in the order of the lines, "E" for the emphasis
--- and "n" for a note.
local function shown(lines)
  local out = {}
  for _, segment in ipairs(parser.parse_lines(lines)) do
    for _, span in ipairs(mark_display.spans(lines, segment.parts)) do
      out[#out + 1] = span
    end
  end
  table.sort(out, function(a, b)
    if a.lnum ~= b.lnum then
      return a.lnum < b.lnum
    end
    if a.first ~= b.first then
      return a.first < b.first
    end
    return a.last > b.last
  end)
  for index, span in ipairs(out) do
    local letter = span.group == "HljodEmphasis" and "E" or "n"
    out[index] = letter .. ":" .. lines[span.lnum]:sub(span.first + 1, span.last)
  end
  return out
end

local CASES = {
  { "Hej *so* da", { "n:*", "E:so", "n:*" } },
  { "Hej *so då* da", { "n:*", "E:so då", "n:*" } },
  { "Hej ↑so då↑ da", { "n:↑", "n:↑" } },
  { "Hej ↓so↓ da", { "n:↓", "n:↓" } },
  { "Hej <laughs loudly> da", { "n:<laughs loudly>" } },
  { "Hej [hesitantly:] da", { "n:[hesitantly:]" } },
  { "Hej [refers to: the headmaster] da", { "n:[refers to: the headmaster]" } },
  { "Hej temple.. but ja...", { "n:..", "n:..." } },
  { "Hej (..) da", { "n:(..)" } },
  { "Hej (2 s) da (1,5s)", { "n:(2 s)", "n:(1,5s)" } },
  { "Hej houses= So", { "n:=" } },
  { "Hej ja..= So", { "n:..", "n:=" } },
  { "Hej ( ) da (ohörbart) [ohörbart]", { "n:( )", "n:(ohörbart)", "n:[ohörbart]" } },
  { "Hej (so so) da", { "n:(", "n:)" } },
  -- inside and across one another
  { "Hej (so *so* ja) da", { "n:(", "n:*", "E:so", "n:*", "n:)" } },
  { "Hej [see *a b*] da", { "n:[see *a b*]", "n:*", "E:a b", "n:*" } },
  { "Hej *a ↑b c* d↑ da", { "n:*", "E:a ↑b c", "n:↑", "n:*", "n:↑" } },
  { "Hej (<laughs>) da", { "n:(<laughs>)", "n:<laughs>" } },
  { "Hej *ja.. nej* da", { "n:*", "E:ja.. nej", "n:..", "n:*" } },
  -- not marks: an unclosed sign, two asterisks, a full stop, signs in running text
  { "Hej *so da", {} },
  { "Hej **so** da", {} },
  { "Hej (so da", {} },
  { "Hej <so da", {} },
  { "Hej [so da", {} },
  { "Hej ↑so da", {} },
  { "Hej so. Da, ja! 3 * 4 = 12 a=b", { "n:=" } },
  -- the words as they stand, with more than one space between them
  { "Hej  *so   då*  da  (2  s)", { "n:*", "E:so   då", "n:*", "n:(2  s)" } },
}

for _, case in ipairs(CASES) do
  T["shown: " .. case[1]] = function()
    for _, prefix in ipairs({ STAMP, "[00:00.00] ", "[00:00.00]   SPEAKER_00:  " }) do
      eq(shown({ prefix .. case[1] }), case[2], prefix)
    end
    for _, line in ipairs({ "SPEAKER_01: " .. case[1], case[1] }) do
      eq(shown({ STAMP .. "Nu.", line }), case[2], line)
    end
  end
end

T["only the text: signs in the timestamp and the label are not marked"] = function()
  eq(shown({ "[00:00.00] SPEAKER_00: *a* b", "[00:01.00] ↑Eva*: ja*" }), { "n:*", "E:a", "n:*" })
end

T["a mark over two lines of a reply: each line shows its part"] = function()
  eq(shown({ STAMP .. "Hej *so då", "  ja nu* da" }), { "n:*", "E:so då", "E:ja nu", "n:*" })
  eq(shown({ STAMP .. "Hej <laughs", "loudly> da" }), { "n:<laughs", "n:loudly>" })
  eq(shown({ STAMP .. "Hej ↑so", "då↑ da" }), { "n:↑", "n:↑" })
  -- the next speaker's line is another reply, and so is the next timestamp
  eq(shown({ STAMP .. "Hej *so då", "SPEAKER_01: ja nu* da" }), {})
  eq(shown({ STAMP .. "Hej *so då", "[00:01.00] SPEAKER_00: ja nu* da" }), {})
end

T["it is the reading of the check: what is not marked is read as words, and nothing else is"] = function()
  local seed = 46
  local function pick(n)
    seed = (seed * 16807) % 2147483647
    return seed % n + 1
  end
  local pieces =
    { "*", "*", "↑", "↓", "(", ")", "<", ">", "[", "]", "..", ".", "=", "2 s", " ", " ", " ", "a", "b:", "å" }
  local signs = 0
  for _ = 1, 3000 do
    local chosen = {}
    for index = 1, 3 + pick(12) do
      chosen[index] = pieces[pick(#pieces)]
    end
    local text = table.concat(chosen):gsub("^%s+", ""):gsub("%s+$", "")
    local line = "[00:00.00] " .. text
    local parts = { { lnum = 1, speaker = "", text = text, text_col0 = 11 } }
    -- The text with everything that is marked as a note taken away: what is left is words to the
    -- reader, so it reads them as the whole text, less the signs that join nothing.
    local gone = {}
    for _, span in ipairs(mark_display.spans({ line }, parts)) do
      eq(span.first >= 11 and span.last <= #line and span.first < span.last, true, text)
      if span.group == "HljodNote" then
        for byte = span.first + 1, span.last do
          gone[byte] = true
        end
      end
    end
    local left = {}
    for byte = 12, #line do
      left[#left + 1] = gone[byte] and (line:byte(byte) == 0x20 and " " or "") or line:sub(byte, byte)
    end
    signs = signs + vim.tbl_count(gone)
    local function squeezed(words)
      -- An inaudible passage is a word to the reader, and an arrow without a partner is no mark here.
      return (table.concat(words):gsub("%(%)", ""):gsub("\226\134[\145\147]", ""))
    end
    eq(squeezed(vim.split(table.concat(left), "%s+")), squeezed((proof_rules.read_marks(text))), text)
  end
  eq(signs > 3000, true)
end

-- In an editor ---------------------------------------------------------------------------------

--- What the buffer has, as { "lnum:group:text" }.
local function marked(child)
  return child.lua_get([[(function()
    local ns = vim.api.nvim_get_namespaces().hljod_marks
    local out = {}
    for _, mark in ipairs(ns and vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true }) or {}) do
      local text = vim.api.nvim_buf_get_text(0, mark[2], mark[3], mark[4].end_row, mark[4].end_col, {})[1]
      out[#out + 1] = (mark[2] + 1) .. ":" .. mark[4].hl_group:gsub("Hljod", "") .. ":" .. text
    end
    return out
  end)()]])
end

local LINES = {
  "[00:00.00] SPEAKER_00: Hej *so* da.",
  "[00:04.00] SPEAKER_01: Nej.",
  "[00:08.00] SPEAKER_00: Ja <laughs> ja.",
}

local function open(lines, opts)
  return clips.open_child(clips.make_clip(lines or LINES), opts)
end

T["shown when the file is opened, taken away on detach, and off with marks_display = false"] = function()
  local child = open()
  local all = { "1:Note:*", "1:Emphasis:so", "1:Note:*", "3:Note:<laughs>" }
  eq(marked(child), all)
  child.lua('require("hljod").detach()')
  eq(marked(child), {})
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), LINES)
  eq(marked(open(nil, { config = { marks_display = false } })), {})
end

T["marks_display must be a boolean"] = function()
  local config = require("hljod.config")
  local before = config.current
  local ok, err = pcall(config.setup, { marks_display = "yes" })
  config.current = before
  eq(ok, false)
  eq(tostring(err):find("marks_display must be a boolean", 1, true) ~= nil, true)
end

T["typed: shown when the mark is closed, before insert mode is left, and gone when it is opened"] = function()
  local child = open()
  child.api.nvim_win_set_cursor(0, { 2, 0 })
  child.type_keys("A", " Jo *men")
  eq(marked(child)[4], "3:Note:<laughs>")
  child.type_keys("*")
  eq(child.fn.mode(), "i")
  eq({ unpack(marked(child), 4, 6) }, { "2:Note:*", "2:Emphasis:men", "2:Note:*" })
  child.type_keys("<BS>")
  eq(#marked(child), 4)
  child.type_keys("*", "<Esc>", "u")
  eq(#marked(child), 4)
  child.type_keys("<C-r>")
  eq(#marked(child), 7)
end

T["typed: a mark that is closed on the line below shows on both lines"] = function()
  local child = open({ LINES[1], LINES[2] .. " Jo *men", "nu", LINES[3] })
  eq(#marked(child), 4)
  child.api.nvim_win_set_cursor(0, { 3, 0 })
  child.type_keys("A", "*")
  eq({ unpack(marked(child), 4, 7) }, { "2:Note:*", "2:Emphasis:men", "3:Emphasis:nu", "3:Note:*" })
  -- a label makes the second line a reply of its own, and a timestamp does too
  child.type_keys("<Esc>", "I", "SPEAKER_00: ")
  eq(#marked(child), 4)
  child.type_keys("<Esc>", "u")
  eq(#marked(child), 8)
  child.type_keys("I", "[00:06.00] ")
  eq(#marked(child), 4)
  child.type_keys("<Esc>", "u")
  eq(#marked(child), 8)
  -- in one change, by a speaker there is already
  child.fn.setreg("a", "[00:06.00] SPEAKER_01: ")
  child.type_keys("0", '"aP')
  eq(#marked(child), 4)
  child.type_keys("u")
  eq(#marked(child), 8)
end

T["lines that come and go, :edit and a new label: the marks are those of the text"] = function()
  local child = open()
  local function same_as_fresh()
    local now = marked(child)
    child.lua([[local session = require("hljod.player").get_session_for_buffer(0)
      require("hljod.mark_display").clear(vim.api.nvim_get_current_buf())
      require("hljod.mark_display").refresh(session, vim.api.nvim_get_current_buf())]])
    eq(now, marked(child))
    return now
  end
  child.type_keys("gg", "dd")
  eq(same_as_fresh(), { "2:Note:<laughs>" })
  child.type_keys("u")
  eq(#same_as_fresh(), 4)
  child.type_keys("yyp", "3p", "ggdj", "G", "ddP")
  same_as_fresh()
  child.type_keys(":%s/so/si/", "<CR>")
  same_as_fresh()
  child.cmd("edit!")
  eq(#same_as_fresh(), 4)
  -- "Eva" is a label on the untimed line from the moment a timestamped line has it
  child.api.nvim_buf_set_lines(0, 0, -1, false, {
    "[00:00.00] SPEAKER_00: Hej *so",
    "Eva: men* ja",
    "[00:04.00] SPEAKER_01: Nej",
    "[00:08.00] SPEAKER_01: Nej",
    "[00:12.00] Ev: Nej",
  })
  child.type_keys("G", "x", "u")
  eq(#same_as_fresh(), 4)
  child.type_keys("$F:", "i", "a", "<Esc>")
  eq(same_as_fresh(), {})
end

T["a key reads the replies at the change and not the whole file"] = function()
  local lines = {}
  for index = 1, 400 do
    lines[index] = string.format("[%02d:%02d.00] SPEAKER_00: Hej *so* da.", math.floor(index / 60), index % 60)
  end
  local child = open(lines)
  child.lua([[_G.read = 0
    local display = require("hljod.mark_display")
    local spans = display.spans
    display.spans = function(...) _G.read = _G.read + 1 return spans(...) end]])
  child.api.nvim_win_set_cursor(0, { 200, 0 })
  child.type_keys("A", "x")
  eq(child.lua_get("_G.read") <= 3, true)
  eq(child.lua_get("_G.read") > 0, true)
  eq(#marked(child), 1200)
end

-- The screen -----------------------------------------------------------------------------------

--- The attributes of the cell where `text` is on the screen.
local function attributes(child, text)
  return child.lua(
    [[
    local text = ...
    vim.cmd("redraw")
    for row = 1, vim.o.lines do
      local line = {}
      for col = 1, vim.o.columns do line[col] = vim.fn.screenstring(row, col) end
      local at = table.concat(line):find(text, 1, true)
      if at then
        local cell = vim.api.nvim__inspect_cell(1, row - 1, vim.fn.strchars(table.concat(line):sub(1, at - 1)))
        return cell[2] or {}
      end
    end
    return { missing = text }
  ]],
    { text }
  )
end

local function colour(child, group, field)
  return child.lua("return vim.api.nvim_get_hl(0, { name = ..., link = false })." .. field, { group })
end

T["the screen: alone, on the line that is heard, under a problem and in the compare overlay"] = function()
  local child = open({
    "[00:00.00] SPEAKER_00: Hej *bra* da.",
    "[00:04.00] SPEAKER_01: Nej **nu** *fel* <laughs> ja.",
    "[00:08.00] SPEAKER_00: Ja.",
  }, { mini_diff = true })
  child.o.columns, child.o.lines = 100, 20
  child.o.termguicolors = true
  child.api.nvim_win_set_cursor(0, { 3, 0 })
  local comment = colour(child, "Comment", "fg")

  eq(attributes(child, "bra").underline, true)
  eq(attributes(child, "*bra").underline, nil)
  eq(attributes(child, "*bra").foreground, comment)
  eq(attributes(child, "laughs").foreground, comment)

  -- The line that is heard: its background over the whole line, the marks in it as before.
  child.lua([[local session = require("hljod.player").get_session_for_buffer(0)
    session.last_time_pos = 1
    require("hljod.follow").on_time_pos(session)]])
  local heard = colour(child, "CursorLine", "bg")
  if attributes(child, "Hej").background == heard then
    eq(attributes(child, "bra").background, heard)
    eq(attributes(child, "bra").underline, true)
    eq(attributes(child, "*bra").foreground, comment)
  else
    error("the line that is heard is not marked")
  end

  -- A problem over the same words: its own colour under them, so it is seen beside the emphasis.
  child.lua([[vim.diagnostic.set(vim.api.nvim_create_namespace("hljod"), 0, {
    { lnum = 1, col = 23, end_col = 60, message = "x", severity = vim.diagnostic.severity.ERROR } })]])
  eq(attributes(child, "fel").special, colour(child, "DiagnosticUnderlineError", "sp"))
  eq(attributes(child, "fel").underline, true)
  eq(attributes(child, "laughs").foreground, comment)
  eq(attributes(child, "bra").special, nil)

  -- The compare overlay is drawn on top: what it says of a word is what is seen.
  child.lua([[local diff = require("mini.diff")
    diff.enable(0)
    diff.set_ref_text(0, {
      "[00:00.00] SPEAKER_00: Hej *bra* da.",
      "[00:04.00] SPEAKER_01: Nej **nu** *ute* <sneezes> ja.",
      "[00:08.00] SPEAKER_00: Ja.",
    })
    diff.toggle_overlay(0)
    vim.wait(500, function() return #(diff.get_buf_data(0).hunks or {}) > 0 end, 20)]])
  local changed = colour(child, "MiniDiffOverChangeBuf", "bg")
  local word = attributes(child, "fel")
  eq({ word.background, word.foreground }, { changed, colour(child, "MiniDiffOverChangeBuf", "fg") })
  eq({ word.underline, word.special }, { true, colour(child, "DiagnosticUnderlineError", "sp") })
  eq(attributes(child, "laughs").foreground, colour(child, "MiniDiffOverChangeBuf", "fg"))
  -- the machine's words on the line above have no marks, and those that did not change keep theirs
  eq(attributes(child, "ute").underline, nil)
  eq(attributes(child, "ute").background, colour(child, "MiniDiffOverChange", "bg"))
  eq(attributes(child, "bra").underline, true)
  eq(attributes(child, "*bra").foreground, comment)
end

T["a colour scheme's own groups win, also when it is chosen later"] = function()
  local child = open()
  child.cmd("highlight HljodNote guifg=#112233")
  child.lua('require("hljod.mark_display").define_groups()')
  eq(colour(child, "HljodNote", "fg"), 0x112233)
  child.cmd("colorscheme habamax")
  eq(colour(child, "HljodEmphasis", "underline"), true)
  eq(child.lua_get('vim.api.nvim_get_hl(0, { name = "HljodNote" }).link'), "Comment")
end

T["the help window has a line on the marks, unless they are turned off"] = function()
  local help, config = require("hljod.help"), require("hljod.config")
  local before = config.current
  local function says()
    return table.concat(help.lines(), "\n"):find("Marks show as you type", 1, true) ~= nil
  end
  config.current = vim.tbl_extend("force", config.defaults, {})
  local on = says()
  config.current = vim.tbl_extend("force", config.defaults, { marks_display = false })
  local off = says()
  config.current = before
  eq({ on, off }, { true, false })
end

return T

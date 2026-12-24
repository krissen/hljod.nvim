-- The problems of the proofreading file as diagnostics (hljod.nvim#51): every rule with its line,
-- range, severity and code, when the check runs, what the one message says, and how the diagnostics
-- keep to their lines. What is a problem at all is in test_save_warnings.lua.

local config = require("hljod.config")
local diagnostics = require("hljod.diagnostics")
local proof_rules = require("hljod.proof_rules")
local subs = require("hljod.subs")
local ch = dofile("tests/child.lua")
local helpers = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      config.setup({})
    end,
    post_case = function()
      ch.stop_all()
      -- A proofreading buffer left here would attach, without its audio, in a later file that enters it.
      vim.cmd("silent! %bwipeout!")
    end,
  },
})

local function seg(start, text, speaker)
  return { start = start, ["end"] = start + 4, text = text, speaker = speaker or "SPEAKER_00" }
end

local HEJ, OKEJ = "[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "[00:05.00] SPEAKER_00: Okej då."
local HEARD = { seg(0, "Hej alla. Vad sa du?"), seg(5, "Okej då.") }
local CLOSE = { seg(0, "Hej."), seg(5, "Ja visst."), seg(5.04, "Det stämmer.") }
local SAME = { seg(0, "Hej."), seg(5, "Ja visst."), seg(5, "Det stämmer.") }
local CLOSE_LINES =
  { "[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Ja visst.", "[00:05.04] SPEAKER_00: Det stämmer." }
local FIRST = { speaker = "SPEAKER_00", words = { 0, 2 }, old = "Hej alla.", text = "Hej alla." }
local LAST = { speaker = "SPEAKER_00", words = { 2, 5 }, old = "Vad sa du?", text = "Vad sa du?", note = "n" }

-- Every rule: the lines, the transcript (HEARD when not given), the corrections file, the line that
-- the problem is on (none: about the whole file, shown first in the file) and the text it covers.
local CASES = {
  inline_timestamp = { lines = { HEJ .. " " .. OKEJ }, at = 1, text = "[00:05.00]" },
  inline_label = {
    lines = { "[00:00.00] SPEAKER_00: Hé, å SPEAKER_01: Vad sa du?", OKEJ },
    at = 1,
    text = "SPEAKER_01:",
  },
  strong_emphasis = {
    lines = { "[00:00.00] SPEAKER_00: Héj **alla nu**. Vad sa du?", OKEJ },
    at = 1,
    text = "**alla nu**",
  },
  unknown_label = { lines = { HEJ, "[00:05.00] Åsa: Okej då." }, at = 2, text = "Åsa:" },
  malformed_timestamp = { lines = { HEJ, "[00:05,00] SPEAKER_00: Okej då." }, at = 2, text = "[00:05,00]" },
  orphan_line = { lines = { "Före allt ", HEJ, OKEJ }, at = 1, text = "Före allt" },
  empty_label = { lines = { HEJ, "SPEAKER_01: ", OKEJ }, at = 2, text = "SPEAKER_01:" },
  unmatched_timestamp = { lines = { HEJ, "[00:06.00] SPEAKER_00: Okej då." }, at = 2, text = "[00:06.00]" },
  leading_segment_missing = { lines = { OKEJ }, at = 1, text = "[00:05.00]" },
  empty_file = { lines = { "" } },
  merged_segment_without_words = { lines = { HEJ }, at = 1, text = HEJ },
  text_added_to_empty = {
    lines = { "[00:00.00] SPEAKER_00: Åh, hm." },
    heard = { seg(0, "") },
    at = 1,
    text = "Åh, hm.",
  },
  segments_start_together = {
    lines = { CLOSE_LINES[1], "[00:05.00] SPEAKER_00: Ja visst. Det stämmer." },
    heard = SAME,
    at = 2,
    text = "[00:05.00]",
  },
  ambiguous_key = {
    lines = { CLOSE_LINES[1], "[00:05.00] SPEAKER_00: Ja nej.", "[00:05.00] SPEAKER_00: Det stämmer." },
    heard = SAME,
    at = 2,
    text = "[00:05.00]",
  },
  damaged_label = { lines = { HEJ, "SPEAKER_: Ja, precis.", OKEJ }, at = 2, text = "SPEAKER_:" },
  corrections_invalid_parts = {
    lines = { HEJ, OKEJ },
    corrections = { segments = { ["00:00"] = { parts = { { speaker = "SPEAKER_00", words = { 0, 2 } } } } } },
  },
  corrections_global_insert = { lines = { HEJ, OKEJ }, corrections = { global = { a = "b" } } },
  corrections_ambiguous_key = {
    lines = CLOSE_LINES,
    heard = CLOSE,
    corrections = { segments = { ["00:05"] = { note = "x" } } },
  },
  corrections_merge_without_start = {
    lines = { "[00:00.00] SPEAKER_00: Hej. Ja.", "[00:05.00] SPEAKER_00: Nej." },
    heard = { seg(0, "Hej."), { ["end"] = 9, text = "Ja.", speaker = "SPEAKER_00" }, seg(5, "Nej.") },
    corrections = { segments = { ["00:09"] = { merge = "previous" } } },
  },
  corrections_stale_parts = {
    lines = { HEJ, OKEJ },
    heard = { seg(0, "Hej alla. Vad sa ni då?"), seg(5, "Okej då.") },
    corrections = { segments = { ["00:00"] = { parts = { FIRST, LAST } } } },
  },
  corrections_orphan_note = { lines = { HEJ, OKEJ }, corrections = { segments = { ["09:59"] = { note = "n" } } } },
  corrections_orphan_insert_note = {
    lines = { HEJ, OKEJ },
    corrections = {
      insert = { { after = "00:00", untimed = true, speaker = "SPEAKER_01", text = "Mm.", note = "n" } },
    },
  },
  corrections_orphan_part_note = {
    lines = { "[00:00.00] SPEAKER_00: Hej alla.", OKEJ },
    corrections = { segments = { ["00:00"] = { parts = { FIRST, LAST } } } },
  },
  corrections_unknown_speaker = { lines = { HEJ, OKEJ }, corrections = { speakers = { SPEAKER_09 = "Eva" } } },
  skipped_label = {
    lines = { HEJ, "[00:05.00] Anna: Okej då.", "Anna:" },
    at = 3,
    text = "Anna:",
    beside = { "unknown_label" },
  },
  corrections_unreadable = { lines = { HEJ, OKEJ }, corrections = "{ not json" },
  check_failed = {
    lines = { HEJ, OKEJ },
    with = function(run)
      local real = proof_rules.save_problems
      proof_rules.save_problems = function()
        error("made to fail", 0)
      end
      local ok, err = pcall(run)
      proof_rules.save_problems = real
      assert(ok, err)
    end,
  },
  row_not_checked = {
    lines = { "[00:00.00] SPEAKER_00: Hej alla. Vad sa du? Okej då nu." },
    at = 1,
    text = "[00:00.00] SPEAKER_00: Hej alla. Vad sa du? Okej då nu.",
    work = 1,
  },
}
CASES.notes_not_checked = {
  lines = CASES.corrections_orphan_part_note.lines,
  corrections = CASES.corrections_orphan_part_note.corrections,
  work = "all but one",
}

--- A clip with the case's files, and its proofreading buffer.
local function open_case(case)
  local dir = helpers.fixture_dir("diagnostics")
  vim.fn.writefile({ vim.json.encode({ segments = case.heard or HEARD }) }, dir .. "/a.json")
  vim.fn.delete(dir .. "/a_corrections.json")
  if case.corrections then
    local text = type(case.corrections) == "string" and case.corrections or vim.json.encode(case.corrections)
    vim.fn.writefile({ text }, dir .. "/a_corrections.json")
  end
  vim.fn.writefile(case.lines, dir .. "/a_proof.txt")
  vim.cmd("silent noautocmd edit! " .. vim.fn.fnameescape(dir .. "/a_proof.txt"))
  return vim.api.nvim_get_current_buf()
end

local function quietly(run)
  local messages, real = {}, vim.notify
  vim.notify = function(message)
    messages[#messages + 1] = message
  end
  local ok, err = pcall(run)
  vim.notify = real
  assert(ok, err)
  return messages
end

local function check_case(case)
  local bufnr = open_case(case)
  local limit = proof_rules.work_limit
  local function run()
    subs.warn_proof_problems({} --[[@as any]], bufnr)
  end
  local messages = quietly(function()
    if case.work == "all but one" then
      run()
      proof_rules.work_limit = proof_rules.last_run.work - 1
    elseif case.work then
      proof_rules.work_limit = case.work
    end
    if case.with then
      case.with(run)
    else
      run()
    end
  end)
  proof_rules.work_limit = limit
  local got = vim.diagnostic.get(bufnr, { namespace = diagnostics.namespace() })
  return got, bufnr, messages
end

-- WARN: hljod accepts the file. INFO: nobody knows.
local MILDER = {
  skipped_label = "WARN",
  corrections_unreadable = "WARN",
  check_failed = "WARN",
  row_not_checked = "INFO",
  notes_not_checked = "INFO",
}

for rule, case in vim.spairs(CASES) do
  T["rule: " .. rule] = function()
    local got, bufnr = check_case(case)
    local codes, found = {}, nil
    for _, entry in ipairs(got) do
      codes[#codes + 1] = entry.code
      found = entry.code == rule and entry or found
    end
    table.sort(codes)
    local want = vim.list_extend({ rule }, case.beside or {})
    table.sort(want)
    eq(codes, want)
    assert(found, "no diagnostic with the code " .. rule)
    eq(found.source, "hljod")
    eq(vim.diagnostic.severity[found.severity], MILDER[rule] or "ERROR")
    eq({ found.lnum, found.end_lnum }, { (case.at or 1) - 1, (case.at or 1) - 1 })
    local line = vim.api.nvim_buf_get_lines(bufnr, found.lnum, found.lnum + 1, false)[1]
    eq(line:sub(found.col + 1, found.end_col), case.text or "")
    -- It has a wording of its own, not the rule's name.
    eq(#found.message > #rule + 10 and not found.message:find("nil", 1, true), true)
  end
end

T["every rule in the code has a severity and a case above"] = function()
  local missing = {}
  for _, name in ipairs({ "proof_rules", "subs" }) do
    for line in io.lines("lua/hljod/" .. name .. ".lua") do
      local rule = line:match('rule = "([%w_]+)"')
      if rule and not (proof_rules.SEVERITY[rule] and CASES[rule]) then
        missing[#missing + 1] = rule
      end
    end
  end
  eq(missing, {})
  local without_case = vim.tbl_filter(function(rule)
    return not CASES[rule]
  end, vim.tbl_keys(proof_rules.SEVERITY))
  eq(without_case, {})
end

-- What the machine wrote is no damage on its own segment's line, and on another line it is (#63): the
-- range and the severity are those of the line that is warned about.
T["a damaged label the machine wrote is shown only where it was not the machine's"] = function()
  local case = {
    lines = { "[00:00.00] SPEAKER_00: SPEAKER_O1: ja", "[00:05.00] SPEAKER_00:  SPEAKER_O1: Okej då." },
    heard = { seg(0, "SPEAKER_O1: ja"), seg(5, "Okej då.") },
  }
  local got, bufnr = check_case(case)
  eq(#got, 1)
  eq({ got[1].code, got[1].lnum, got[1].severity }, { "damaged_label", 1, vim.diagnostic.severity.ERROR })
  local line = vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1]
  eq(line:sub(got[1].col + 1, got[1].end_col), "SPEAKER_O1:")
end

T["the messages say that --proof refuses the problems, and leave out what it accepts"] = function()
  config.current.save_warnings = "messages"
  local ok, err = pcall(function()
    local _, _, refused = check_case(CASES.unknown_label)
    eq(refused[1]:find("hljod: --proof refuses line 2: ", 1, true), 1)
    local got, _, beside = check_case(CASES.skipped_label)
    eq(#beside, 1)
    eq(beside[1]:find("hljod: --proof refuses line 2: 'Anna'", 1, true), 1)
    eq(got, {})
  end)
  config.current.save_warnings = "diagnostics"
  assert(ok, err)
end

-- The rest in a child Neovim, with the buffer attached as a user has it. ---------------------------

local LINES = {
  HEJ,
  "SPEAKER_: Ja.",
  "[00:05.00] Åsa: Okej då.",
}
local MACHINE = { { 0, "Hej alla. Vad sa du?" }, { 5, "Okej då." } }

local function open(lines, opts)
  opts = vim.tbl_extend("keep", opts or {}, { machine = MACHINE })
  local child = ch.open_child(ch.make_clip(lines, opts), opts)
  child.lua([[
    _G.checks = 0
    local rules = require("hljod.proof_rules")
    local real = rules.save_problems
    rules.save_problems = function(...) _G.checks = _G.checks + 1; return real(...) end
    -- "line code", from what every other plugin reads.
    _G.seen = function(buf)
      local out = {}
      for _, d in ipairs(vim.diagnostic.get(buf or 0)) do out[#out + 1] = (d.lnum + 1) .. " " .. d.code end
      table.sort(out)
      return out
    end
    -- The lines that show a sign of a diagnostic.
    _G.signs = function()
      local out = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true, type = "sign" })) do
        if (mark[4].sign_hl_group or ""):find("^DiagnosticSign") and not mark[4].invalid then out[#out + 1] = mark[2] + 1 end
      end
      table.sort(out)
      return out
    end
  ]])
  return child
end

local function seen(child)
  return child.lua_get("_G.seen()")
end

local function wait_seen(child, want)
  helpers.wait_until(function()
    return vim.deep_equal(seen(child), want)
  end, "diagnostics " .. vim.inspect(want))
end

local BOTH = { "2 damaged_label", "3 unknown_label" }

T["opened, saved, fixed and saved, detached"] = function()
  local child = open(LINES)
  wait_seen(child, BOTH)
  eq(child.lua_get("_G.notes"), {}) -- opening a file says nothing
  child.cmd("write")
  eq(seen(child), BOTH)
  eq(child.lua_get("_G.notes"), { "hljod: 2 problems, the first on line 2; ]d goes to the next" })
  eq(child.lua_get("_G.checks"), 1) -- once at the save (the one at opening came before the count)
  -- ]d goes where it says.
  child.type_keys("gg", "]d")
  eq(ch.cursor_of(child), { 2, 0 })
  child.type_keys("]d")
  eq(ch.cursor_of(child), { 3, 11 })
  -- A problem that is put right stays until the save.
  child.api.nvim_buf_set_text(0, 2, 11, 2, 15, { "SPEAKER_00" })
  child.type_keys("<Esc>")
  eq(seen(child), BOTH)
  child.lua("_G.notes = {}")
  child.cmd("write")
  eq(seen(child), { "2 damaged_label" })
  eq(child.lua_get("_G.notes"), { "hljod: 1 problem, on line 2; ]d goes to it" })
  child.lua("_G.notes = {}")
  child.cmd("2delete")
  child.cmd("write")
  eq(seen(child), {})
  eq(child.lua_get("_G.notes"), {}) -- nothing wrong, nothing said
  child.cmd("undo")
  child.cmd("write")
  eq(seen(child), { "2 damaged_label" })
  child.lua('require("hljod").detach()')
  eq(seen(child), {})
  child.cmd("write")
  eq(seen(child), {})
end

T["a save right after the opening checks once"] = function()
  local child = open(LINES)
  child.lua([[
    require("hljod").detach()
    _G.checks = 0
    require("hljod").attach()
    vim.cmd("silent write")
  ]])
  wait_seen(child, BOTH)
  eq(child.lua_get("_G.checks"), 1)
end

-- Neovim moves the signs and ]d with the text, but not the line numbers that the lists and other
-- plugins read, and it leaves the sign of a deleted line on the line after it.
T["a diagnostic keeps to its line when lines come and go above it"] = function()
  local child = open(LINES)
  wait_seen(child, BOTH)
  local function both(want_seen, want_signs)
    eq(seen(child), want_seen)
    eq(child.lua_get("_G.signs()"), want_signs)
    child.lua("vim.diagnostic.setloclist({ open = false })")
    local list = child.lua_get("vim.tbl_map(function(item) return item.lnum end, vim.fn.getloclist(0))")
    eq(list, want_signs)
  end
  both(BOTH, { 2, 3 })
  child.type_keys("gg", "O", "Ny rad", "<CR>", "till", "<Esc>")
  both({ "4 damaged_label", "5 unknown_label" }, { 4, 5 })
  child.type_keys("gg", "dd")
  both({ "3 damaged_label", "4 unknown_label" }, { 3, 4 })
  -- The line itself goes, and comes back.
  child.type_keys("3G", "dd")
  both({ "3 unknown_label" }, { 3 })
  child.type_keys("u")
  both({ "3 damaged_label", "4 unknown_label" }, { 3, 4 })
  child.type_keys("u", "u")
  both(BOTH, { 2, 3 })
  -- Text put in before the range moves the range.
  child.api.nvim_buf_set_text(0, 2, 11, 2, 11, { "åå " })
  child.type_keys("<Esc>")
  eq(child.lua_get("vim.diagnostic.get(0, { lnum = 2 })[1].col"), 16)
  -- A line that is rewritten is still the line.
  child.type_keys("2G", "cc", "Annat", "<Esc>")
  both(BOTH, { 2, 3 })
end

T["what is about the whole file stays on the first line"] = function()
  local child = open({ HEJ, OKEJ }, { corrections = { speakers = { SPEAKER_09 = "Eva" } } })
  wait_seen(child, { "1 corrections_unknown_speaker" })
  child.type_keys("gg", "O", "Ny rad", "<Esc>")
  eq(seen(child), { "1 corrections_unknown_speaker" })
  eq(child.lua_get("_G.signs()"), { 1 })
  child.type_keys("u")
  child.cmd("write")
  eq(child.lua_get("_G.notes"), { "hljod: 1 problem with the file as a whole; ]d goes to it" })
end

T[":edit! and an undo past a save"] = function()
  local child = open(LINES)
  wait_seen(child, BOTH)
  child.type_keys("gg", "O", "Ny rad", "<Esc>")
  eq(seen(child), { "3 damaged_label", "4 unknown_label" })
  child.cmd("edit!")
  wait_seen(child, BOTH)
  eq(child.lua_get("_G.signs()"), { 2, 3 })
  -- The file changed outside Neovim is another text.
  local path = child.api.nvim_buf_get_name(0)
  vim.fn.writefile({ HEJ, OKEJ, "SPEAKER_01;" }, path)
  child.cmd("edit")
  wait_seen(child, { "3 damaged_label" })
  -- Undone past the save: what the save found stays on its line, and nothing is checked.
  child.cmd("write")
  child.type_keys("gg", "O", "Ny rad", "<Esc>")
  child.cmd("silent write")
  eq(seen(child), { "1 orphan_line", "4 damaged_label" })
  local checks = child.lua_get("_G.checks")
  child.type_keys("u")
  eq(seen(child), { "3 damaged_label" })
  eq(child.lua_get("_G.checks"), checks)
end

T["several problems on one line, and as many as there are"] = function()
  local lines, machine = { HEJ }, { MACHINE[1] }
  for index = 1, 30 do
    lines[#lines + 1] = string.format("[00:%02d.00] Åsa: Ja.", index + 5)
    machine[#machine + 1] = { index + 5, "Ja." }
  end
  local child = open(lines, { machine = machine })
  child.cmd("write")
  eq(#seen(child), 30)
  eq(child.lua_get("_G.notes"), { "hljod: 30 problems, the first on line 2; ]d goes to the next" })
  -- A first line that has lost what is before it, twice.
  local first = open(
    { "[00:09.00] SPEAKER_00: Okej då." },
    { machine = { MACHINE[1], MACHINE[2], { 9, "Okej då." } } }
  )
  first.cmd("write")
  eq(seen(first), { "1 leading_segment_missing", "1 leading_segment_missing" })
end

T["two proofreading buffers keep their own"] = function()
  local child = open(LINES)
  wait_seen(child, BOTH)
  local first = child.api.nvim_get_current_buf()
  local other = ch.make_clip({ HEJ, OKEJ, "SPEAKER_O1: Ja." }, { machine = MACHINE })
  child.cmd("split " .. vim.fn.fnameescape(other .. "_proof.txt"))
  wait_seen(child, { "3 damaged_label" })
  eq(child.lua_get("_G.seen(...)", { first }), BOTH)
  child.type_keys("gg", "O", "Ny rad", "<Esc>")
  eq(seen(child), { "4 damaged_label" })
  child.lua('require("hljod").detach()')
  eq(seen(child), {})
  eq(child.lua_get("_G.seen(...)", { first }), BOTH)
  child.cmd("bwipeout! " .. first)
  eq(child.lua_get("#vim.diagnostic.get()"), 0)
end

T["diagnostics turned off: the message still says how many there are"] = function()
  for _, off in ipairs({
    "vim.diagnostic.enable(false, { bufnr = 0 })",
    'vim.diagnostic.enable(false, { ns_id = require("hljod.diagnostics").namespace() })',
    "vim.diagnostic.enable(false)",
  }) do
    local child = open(LINES)
    wait_seen(child, BOTH)
    child.lua(off)
    child.cmd("write")
    eq(child.lua_get("_G.notes"), { "hljod: 2 problems, the first on line 2; diagnostics are turned off here" })
    eq(child.lua_get("_G.signs()"), {})
  end
  -- Without the key, the key is not named.
  local child = open(LINES)
  child.cmd("unmap ]d")
  child.cmd("write")
  eq(child.lua_get("_G.notes"), { "hljod: 2 problems, the first on line 2" })
end

T["what could not be checked is said, with and without problems"] = function()
  local machine = { MACHINE[1], MACHINE[2], { 9, "Nej." } }
  local child = open({ "[00:00.00] SPEAKER_00: Hej alla. Vad sa du? Okej då nu." }, { machine = machine })
  child.lua('require("hljod.proof_rules").work_limit = 1')
  child.cmd("write")
  eq(seen(child), { "1 row_not_checked" })
  eq(
    child.lua_get("_G.notes"),
    { "hljod: no problems found, but not everything could be checked (line 1); ]d goes to it" }
  )
  child.lua("_G.notes = {}")
  child.type_keys("gg", "O", "Före", "<Esc>")
  child.cmd("write")
  eq(seen(child), { "1 orphan_line" }) -- (hljod judges nothing below an unreadable first line)
  child.type_keys("u", "G", "o", "[00:09.00] SPEAKER_01 Nej.", "<Esc>")
  child.lua("_G.notes = {}")
  child.cmd("write")
  eq(seen(child), { "1 row_not_checked", "2 damaged_label" })
  eq(child.lua_get("_G.notes"), {
    "hljod: 1 problem, on line 2, and not everything could be checked; ]d goes to it",
  })
end

T["save_warnings: messages, and both"] = function()
  local child = open(LINES, { config = { save_warnings = "messages" } })
  child.cmd("write")
  eq(seen(child), {})
  local messages = child.lua_get("_G.notes")
  eq(#messages, 2)
  local both = open(LINES, { config = { save_warnings = "both" } })
  both.cmd("write")
  eq(seen(both), BOTH)
  eq(both.lua_get("_G.notes"), messages)
  eq(both.lua_get("_G.checks") <= 2, true) -- the opening, if it was not over, and the save
  MiniTest.expect.error(function()
    config.setup({ save_warnings = "signs" })
  end, "save_warnings")
  config.setup({})
end

-- One sign wide, which is what Neovim has by default: the problem is what is seen. With room for
-- more, the others are there too.
T["the sign column: a problem is seen beside the loop, annotation and diff signs"] = function()
  local child = open(LINES)
  wait_seen(child, BOTH)
  child.o.columns, child.o.lines = 60, 12
  child.lua([[
    local ns = vim.api.nvim_create_namespace("others")
    vim.api.nvim_buf_set_extmark(0, ns, 2, 0, { sign_text = "L", priority = 150 })
    vim.api.nvim_buf_set_extmark(0, ns, 2, 0, { sign_text = "D", priority = 199 })
    vim.api.nvim_buf_set_extmark(0, ns, 2, 0, { sign_text = "A" })
    vim.o.signcolumn = "auto"
    vim.wo.winbar = ""
  ]])
  local function column(width)
    child.cmd("redraw")
    local text = child.get_screenshot().text[3]
    return table.concat(vim.list_slice(text, 1, width))
  end
  eq(vim.trim(column(2)), "E")
  child.lua('vim.o.signcolumn = "auto:4"')
  eq(column(8), "E A D L ")
end

T["the user's own settings hold, for signs too"] = function()
  local lines, rules = CASES.skipped_label.lines, { "2 unknown_label", "3 skipped_label" }
  local child = open(lines)
  wait_seen(child, rules)
  local function signs(set)
    child.lua(set)
    child.cmd("silent write")
    return child.lua_get([[(function()
      local out = {}
      for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true, type = "sign" })) do
        out[#out + 1] = vim.trim(mark[4].sign_text) .. mark[4].priority
      end
      return out
    end)()]])
  end
  eq(signs(""), { "E4100", "W4100" })
  eq(signs('vim.diagnostic.config({ signs = { text = { "X", "Y" } } })'), { "X4100", "Y4100" })
  eq(signs("vim.diagnostic.config({ signs = { priority = 7 } })"), { "E7", "W7" })
  eq(signs("vim.diagnostic.config({ signs = false })"), {})
  -- For the namespace alone.
  eq(
    signs('vim.diagnostic.config({ signs = { priority = 3 } }, require("hljod.diagnostics").namespace())'),
    { "E3", "W3" }
  )
  -- Nothing of ours is set for everybody else.
  local fresh = open(lines)
  wait_seen(fresh, rules)
  eq(fresh.lua_get("type(vim.diagnostic.config().signs)") ~= "function", true)
end

return T

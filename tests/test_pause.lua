-- The key that puts a measured pause in (hljod.nvim#50): the plan for a line, the forms a pause
-- takes (those hljod writes for the same gap, transcript2pandoc.py text_with_pauses), where the
-- gap is found (the compare's pairing of the line with the machine's words), and what is left
-- alone. Pure: no editor beyond a scratch buffer for the edit, the undo step and `.`.

local pause = require("hljod.pause")
local proof_rules = require("hljod.proof_rules")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

--- A machine segment as hljod's tests make it: every word lasts 0.3 s and is followed by the gap
--- with its number (0.1 s when there is none).
local function segment(text, gaps, start, speaker)
  local words, at = {}, start or 0.0
  local n = 0
  for word in text:gmatch("%S+") do
    n = n + 1
    words[n] = { word = word, start = at, ["end"] = at + 0.3, speaker = speaker or "SPEAKER_00" }
    at = at + 0.3 + ((gaps or {})[n] or 0.1)
  end
  return { start = start or 0.0, ["end"] = at, text = text, speaker = speaker or "SPEAKER_00", words = words }
end

local function ctx_of(...)
  return { segments = proof_rules.machine_segments({ segments = { ... } }) }
end

--- The line as the plan leaves it, or nil and the reason.
local function apply(line, plan)
  if plan.reason then
    return nil, plan.reason
  end
  return line:sub(1, plan.first) .. plan.text .. line:sub(plan.last + 1)
end

--- Plan for the cursor on the first byte of `word` (the n-th time it is in the line, 1 by default).
local function plan_at(lines, word, ctx, count, which)
  local lnum, col
  for index, line in ipairs(lines) do
    local at = 0
    for _ = 1, which or 1 do
      col = line:find(word, at + 1, true)
      at = col or at
      if not col then
        break
      end
    end
    if col and index > 0 and line:find("^%[") or col then
      lnum = index
      break
    end
  end
  assert(lnum, word)
  return pause.plan(lines, lnum, col - 1, count, ctx), lnum
end

local TEXT = "Det var en dag, men huset. Alltså"
local STAMP = "[00:00.00] SPEAKER_00: "
-- The word after the gap is "men": the gap of the fourth word, "dag,".
local function gap_after_dag(gap)
  return ctx_of(segment(TEXT, { 0.1, 0.1, 0.1, gap, 0.1, 0.1 }))
end

-- The pauses as hljod writes them (the same table is a case of scripts/crosscheck-proof.py).
local FORMS = {
  { 0.5, "dag.. men" },
  { 0.99, "dag.. men" },
  { 1.0, "dag... men" },
  { 1.2, "dag... men" },
  { 1.5, "dag.... men" },
  { 2.0, "dag..... men" },
  { 4.2, "dag......... men" },
  { 14.9, "dag" .. string.rep(".", 30) .. " men" },
  { 15.0, "dag, [ingen transkription, 15 s] men" },
  { 20.4, "dag, [ingen transkription, 20 s] men" },
  { 22.5, "dag, [ingen transkription, 22 s] men" },
}

for _, form in ipairs(FORMS) do
  T["the pause for a gap of " .. form[1] .. " s is written as hljod writes it"] = function()
    local lines = { STAMP .. TEXT }
    local plan = plan_at(lines, "men", gap_after_dag(form[1]))
    local got, reason = apply(lines[1], plan)
    eq(got, STAMP .. TEXT:gsub("dag, men", form[2]), { fail_reason = tostring(reason) })
    eq(plan.warn, false)
  end
end

T["it replaces a comma or a full stop, and a question mark or exclamation mark stays"] = function()
  local ctx = ctx_of(segment("Hur då? Nej, så. Ja!", { 0.1, 1.0, 1.0, 1.0 }))
  local line = "[00:00.00] SPEAKER_00: Hur då? Nej, så. Ja!"
  eq(apply(line, plan_at({ line }, "Nej", ctx)), "[00:00.00] SPEAKER_00: Hur då?... Nej, så. Ja!")
  eq(apply(line, plan_at({ line }, "så", ctx)), "[00:00.00] SPEAKER_00: Hur då? Nej... så. Ja!")
  eq(apply(line, plan_at({ line }, "Ja", ctx)), "[00:00.00] SPEAKER_00: Hur då? Nej, så... Ja!")
end

T["a pause that is already there is replaced, not added to"] = function()
  for _, there in ipairs({
    "dag..",
    "dag......",
    "dag, ..",
    "dag (2 s)",
    "dag (1,5s)",
    "dag, [ingen transkription, 17 s]",
  }) do
    local lines = { STAMP .. TEXT:gsub("dag,", there) }
    local plan = plan_at(lines, "men", gap_after_dag(1.0))
    eq(apply(lines[1], plan), STAMP .. TEXT:gsub("dag,", "dag..."), { fail_reason = there })
  end
  -- The marker for a long gap replaces dots; before a word in lower case the stop of a pause is
  -- nothing, and before a capital it is a full stop (hljod's text_with_pauses).
  local lines = { STAMP .. TEXT:gsub("dag,", "dag...") }
  eq(
    apply(lines[1], plan_at(lines, "men", gap_after_dag(16))),
    STAMP .. TEXT:gsub("dag,", "dag [ingen transkription, 16 s]")
  )
  local capital = { STAMP .. "Det var en dag... Men huset." }
  local ctx = ctx_of(segment("Det var en dag... Men huset.", { 0.1, 0.1, 0.1, 16, 0.1 }))
  eq(apply(capital[1], plan_at(capital, "Men", ctx)), STAMP .. "Det var en dag. [ingen transkription, 16 s] Men huset.")
end

T["the case of the next word is that of its whole first character"] = function()
  for _, case in ipairs({
    { "att", "" },
    { "Att", "." },
    { "är", "" },
    { "Är", "." },
    { "åt", "" },
    { "Åt", "." },
    { "öga", "" },
    { "Öga", "." },
  }) do
    local word, stop = case[1], case[2]
    local text = "Det var en dag... " .. word .. " huset."
    local ctx = ctx_of(segment(text, { 0.1, 0.1, 0.1, 16, 0.1 }))
    eq(
      apply(STAMP .. text, plan_at({ STAMP .. text }, word, ctx)),
      STAMP .. text:gsub("dag%.%.%.", "dag" .. stop .. " [ingen transkription, 16 s]")
    )
  end
end

T["the cursor decides where: before the word it is on, on a space before the next word"] = function()
  local lines = { STAMP .. TEXT }
  local ctx = gap_after_dag(1.0)
  local on_word = apply(lines[1], plan_at(lines, "men", ctx))
  eq(on_word, STAMP .. TEXT:gsub("dag, men", "dag... men"))
  local col = lines[1]:find("dag, men", 1, true) - 1 + #"dag,"
  eq(apply(lines[1], pause.plan(lines, 1, col, nil, ctx)), on_word)
  -- In the middle of a word it is the same word.
  eq(apply(lines[1], pause.plan(lines, 1, col + 2, nil, ctx)), on_word)
end

T["nothing is put in the timestamp, the label, before the first word or after the last"] = function()
  local lines = { STAMP .. TEXT }
  local ctx = gap_after_dag(1.0)
  for _, col in ipairs({ 0, 3, #"[00:00.00] SPEAKER_00" }) do
    local plan = pause.plan(lines, 1, col, nil, ctx)
    eq(type(plan.reason), "string", { fail_reason = "col " .. col })
  end
  eq(type(pause.plan(lines, 1, #STAMP, nil, ctx).reason), "string")
  eq(type(pause.plan(lines, 1, #lines[1] + 5, nil, ctx).reason), "string")
  eq(type(pause.plan({ "" }, 1, 0, nil, ctx).reason), "string")
end

T["the cursor in a mark gets a message and no edit"] = function()
  local text = "Det var *en riktigt bra* dag, men huset"
  local ctx = ctx_of(segment("Det var en riktigt bra dag, men huset", { 0.1, 0.1, 0.1, 0.1, 0.1, 1.0, 0.1 }))
  local lines = { STAMP .. text }
  for _, word in ipairs({ "riktigt", "bra*" }) do
    local plan = plan_at(lines, word, ctx)
    eq(type(plan.reason), "string", { fail_reason = word })
    eq(plan.reason:find("mark", 1, true) ~= nil, true)
  end
  -- Before and after the mark it is a pause between two words.
  eq(plan_at(lines, "*en", ctx).reason ~= nil, false)
  eq(plan_at(lines, "dag,", ctx).reason ~= nil, false)
  local comment = "Det var [skrattar: lite] en dag"
  local sound = { STAMP .. comment }
  eq(type(plan_at(sound, "lite]", ctx).reason), "string")
end

T["without a certain match the length is not measured: .. and a message"] = function()
  local ctx = gap_after_dag(2.0)
  local function not_measured(lines, why)
    local plan
    if why == "no ctx" then
      plan = plan_at(lines, "men", nil)
    else
      plan = plan_at(lines, "men", ctx)
    end
    eq(plan.text, "..", { fail_reason = why })
    eq(plan.warn, true, { fail_reason = why })
    eq(plan.note:find("not measured", 1, true) ~= nil, true, { fail_reason = why })
  end
  not_measured({ STAMP .. TEXT }, "no ctx")
  -- The word before was changed, so the words around the place are not one stretch of the machine's.
  not_measured({ STAMP .. TEXT:gsub("dag,", "dagg,") }, "a changed word")
  not_measured({ STAMP .. TEXT:gsub("dag, men", "dag, ny men") }, "a word put in between")
  -- No word times, and a transcript without words.
  local plain = { start = 0.0, ["end"] = 5.0, text = TEXT, speaker = "SPEAKER_00" }
  eq(plan_at({ STAMP .. TEXT }, "men", ctx_of(plain)).text, "..")
  local timeless = segment(TEXT)
  for _, word in ipairs(timeless.words) do
    word.start, word["end"] = nil, nil
  end
  eq(plan_at({ STAMP .. TEXT }, "men", ctx_of(timeless)).text, "..")
  -- Words that are not the words of the text.
  local odd = segment(TEXT, { 0.1, 0.1, 0.1, 2.0 })
  odd.words[2].word = "VAR"
  eq(plan_at({ STAMP .. TEXT }, "men", ctx_of(odd)).text, "..")
  -- A gap of under half a second.
  local short = plan_at({ STAMP .. TEXT }, "men", gap_after_dag(0.3))
  eq(short.text, "..")
  eq(short.note:find("under half a second", 1, true) ~= nil, true)
end

T["a pause that is there stays as it is when it cannot be measured"] = function()
  local lines = { STAMP .. TEXT:gsub("dag,", "dag...") }
  local plan = plan_at(lines, "men", nil)
  eq(type(plan.reason), "string")
  eq(plan.reason:find("left as it is", 1, true) ~= nil, true)
  eq(plan.text, nil)
end

T["a pause that is as long as it is measured is not added again"] = function()
  local lines = { STAMP .. TEXT:gsub("dag,", "dag...") }
  eq(type(plan_at(lines, "men", gap_after_dag(1.0)).reason), "string")
end

T["a count is the half seconds, by hand, and nothing is measured"] = function()
  local lines = { STAMP .. TEXT }
  local ctx = gap_after_dag(9.0)
  eq(apply(lines[1], plan_at(lines, "men", ctx, 1)), STAMP .. TEXT:gsub("dag, men", "dag.. men"))
  eq(apply(lines[1], plan_at(lines, "men", ctx, 3)), STAMP .. TEXT:gsub("dag, men", "dag.... men"))
  eq(apply(lines[1], plan_at(lines, "men", nil, 4)), STAMP .. TEXT:gsub("dag, men", "dag..... men"))
  eq(
    apply(lines[1], plan_at(lines, "men", ctx, 20)),
    STAMP .. TEXT:gsub("dag, men", "dag" .. string.rep(".", 21) .. " men")
  )
  eq(apply(lines[1], plan_at(lines, "men", ctx, 21)), STAMP .. TEXT:gsub("dag, men", "dag (10.5 s) men"))
  local plan = plan_at(lines, "men", ctx, 3)
  eq(plan.note, nil)
end

T["a clip file counted from its first segment is matched at its offset"] = function()
  local ctx = ctx_of(segment(TEXT, { 0.1, 0.1, 0.1, 2.5, 0.1, 0.1 }, 100.0))
  local lines = { "[00:00.00] SPEAKER_00: " .. TEXT }
  local got = apply(lines[1], plan_at(lines, "men", ctx))
  eq(got, "[00:00.00] SPEAKER_00: " .. TEXT:gsub("dag, men", "dag...... men"))
end

T["the line is one of several of the segment, with another speaker between"] = function()
  local machine = segment("Hej alla. Det var en dag, men huset. Alltså", { 0.1, 0.1, 0.1, 0.1, 0.1, 3.0, 0.1, 0.1 })
  local ctx = ctx_of(machine)
  local lines = {
    "[00:00.00] SPEAKER_00: Hej alla.",
    "SPEAKER_01: Mm.",
    "SPEAKER_00: Det var en dag, men huset.",
    "Alltså",
  }
  local plan, lnum = plan_at(lines, "men", ctx)
  eq(lnum, 3)
  eq(apply(lines[3], plan), "SPEAKER_00: Det var en dag....... men huset.")
  -- The word after is the first of a line below: the same stretch of the same speaker.
  local below = plan_at(lines, "Alltså", ctx)
  eq(below.reason ~= nil or below.text ~= nil, true)
end

T["two words in two segments of a row are no pause of either"] = function()
  local one = segment("Det var en dag", {}, 0.0)
  local two = segment("men huset", {}, 6.0)
  local ctx = ctx_of(one, two)
  -- The file has them as one line (the second segment's line deleted): hljod merges them.
  local lines = { STAMP .. "Det var en dag men huset" }
  local plan = plan_at(lines, "men", ctx)
  eq(plan.text, "..")
  eq(plan.warn, true)
end

T["the gap is the machine's even when the words around are changed"] = function()
  local lines = { STAMP .. "Det var verkligen en dag, men sedan huset. Alltså" }
  local plan = plan_at(lines, "men", gap_after_dag(2.0))
  eq(plan.text, ".....")
end

T["the gap between different speakers' words is none"] = function()
  local machine = segment(TEXT, { 0.1, 0.1, 0.1, 2.0, 0.1, 0.1 })
  machine.words[5].speaker = "SPEAKER_01"
  local plan = plan_at({ STAMP .. TEXT }, "men", ctx_of(machine))
  eq(plan.text, "..")
  eq(plan.warn, true)
end

-- A pause or stop that is there already, in every form hljod reads, with the cursor on every byte of
-- what stands between the two words and of the word after: one pause is left, the marks and words
-- are as they were. { as typed, what stays of it, the stop that stays in front of a marker }
local THERE = {
  { "dag ", "dag", "" },
  { "dag, ", "dag", "," },
  { "dag. ", "dag", "." },
  { "dag? ", "dag?", "" },
  { "dag,\194\160", "dag", ",", "\194\160" },
  { "dag , ", "dag", "," },
  { "dag= ", "dag", "" },
  { "dag = ", "dag", "" },
  { "dag (..) ", "dag", "" },
  { "dag.. ", "dag", "*" },
  { "dag... ", "dag", "*" },
  { "dag ... ", "dag", "*" },
  { "dag ...", "dag", "*" },
  { "dag (2 s) ", "dag", "" },
  { "dag (2s) ", "dag", "" },
  { "dag (2,5 s). ", "dag", "" },
  { "dag. (2 s) ", "dag", "." },
  { "dag, [ingen transkription, 9 s] ", "dag", "," },
  { "dag [ingen transkription, 16 s] ", "dag", "" },
  { "*dag,* ", "*dag*", "," },
  { "*dag..* ", "*dag*", "*" },
  { "*dag.* (2 s) ", "*dag*", "." },
  { "\226\134\145dag,\226\134\145 ", "\226\134\145dag\226\134\145", "," },
  { "\226\134\147dag.\226\134\147 ", "\226\134\147dag\226\134\147", "." },
  { "(dag,) ", "(dag)", "," },
}

T["a pause or stop that is there is replaced wherever the cursor is on it"] = function()
  local cells, wrong = 0, {}
  local lead = STAMP .. "Det var en "
  for _, form in ipairs(THERE) do
    for _, next_word in ipairs({ "men", "Men" }) do
      local typed, core, stop, space = form[1], form[2], form[3], form[4]
      local line = lead .. typed .. next_word .. " huset"
      if stop == "*" then -- the stop of a pause
        stop = next_word == "Men" and "." or ""
      end
      space = space or " "
      -- { gap, count, what stands between the two words afterwards }
      for _, case in ipairs({
        { 1.2, nil, "..." .. space },
        { 20, nil, stop .. " [ingen transkription, 20 s]" .. space },
        { 1.2, 3, "...." .. space },
        { 1.2, 21, " (10.5 s)" .. space },
      }) do
        local ctx = ctx_of(segment("Det var en dag " .. next_word .. " huset", { 0.1, 0.1, 0.1, case[1], 0.1 }))
        local want = lead .. core .. case[3] .. next_word .. " huset"
        -- From the first byte after the word (with its own stops) to the last of the word after it.
        local from = #lead + typed:find("[ \194]")
        for col1 = from, line:find(" huset", 1, true) - 1 do
          cells = cells + 1
          local plan = pause.plan({ line }, 1, col1 - 1, case[2], ctx)
          local got = apply(line, plan) or (line == want and want) or plan.reason
          if got ~= want then
            wrong[#wrong + 1] = ("%q col %d gap %s count %s: %q"):format(line, col1, case[1], tostring(case[2]), got)
          end
        end
      end
    end
  end
  eq({ #wrong, wrong[1], wrong[2], wrong[3] }, { 0 }, { fail_reason = cells .. " cells" })
  eq(cells > 1000, true, { fail_reason = cells .. " cells" })
end

T["the marks and words that are read are the same before and after"] = function()
  for _, form in ipairs(THERE) do
    local line = STAMP .. "Det var en " .. form[1] .. "men huset"
    local plan = pause.plan({ line }, 1, line:find("men", 1, true) - 1, 3, nil)
    local text = apply(line, plan):sub(#STAMP + 1)
    local words = proof_rules.bare_words(table.concat(proof_rules.read_marks(text), " "))
    eq(words, { "det", "var", "en", "dag", "men", "huset" }, { fail_reason = text })
  end
end

T["a repeated word taken away leaves the place uncertain: not measured"] = function()
  for _, case in ipairs({
    { "Ja, ja, ja, det var s\195\165", { 0.1, 3, 0.1, 0.1 }, "Ja, ja, det var s\195\165", "ja, det" },
    { "och och och det var s\195\165", { 3, 0.1, 0.1, 0.1 }, "och och det var s\195\165", "och det" },
  }) do
    local ctx = ctx_of(segment(case[1], case[2]))
    local lines = { STAMP .. case[3] }
    local col = #STAMP + case[3]:find(case[4], 1, true) - 1
    local plan = pause.plan(lines, 1, col, nil, ctx)
    eq(plan.text, "..", { fail_reason = case[3] .. " " .. vim.inspect(plan) })
    eq(plan.warn, true)
  end
  -- Nothing taken away: the repeated words are certain.
  local said = "Ja, ja, ja, det var s\195\165"
  local ctx = ctx_of(segment(said, { 0.1, 3, 0.1, 0.1 }))
  local plan = pause.plan({ STAMP .. said }, 1, #STAMP + #"Ja, ja, ", nil, ctx)
  eq(plan.note, "a pause of 3.0 s")
end

T["15 s is compared as hljod compares it, without a tolerance"] = function()
  local machine = segment("dag men")
  machine.words[1].start, machine.words[1]["end"] = 30.0, 30.3
  machine.words[2].start, machine.words[2]["end"] = 45.3, 45.6
  machine.start, machine["end"] = 30.0, 45.6
  local line = "[00:30.00] SPEAKER_00: dag men"
  local plan = pause.plan({ line }, 1, #line - 1, nil, ctx_of(machine))
  eq(plan.text, string.rep(".", 31))
end

-- In a buffer: one undo step, the cursor, and `.`.

local function scratch(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = vim.go.undolevels
  return buf
end

T["the key makes one undo step and goes on with `.` at the cursor, with the count"] = function()
  local buf = scratch({
    STAMP .. "Det var en dag, men huset. Alltså",
    "[00:10.00] SPEAKER_00: Ja visst, men nej.",
  })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  vim.cmd("normal! gg")
  vim.api.nvim_win_set_cursor(0, { 1, #STAMP + #"Det var en dag, " })
  local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  require("hljod.pause").put(buf, 2)
  local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  eq(after[1], STAMP .. "Det var en dag... men huset. Alltså")
  vim.cmd("undo")
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), before)
  vim.cmd("redo")
  vim.api.nvim_win_set_cursor(0, { 2, #"[00:10.00] SPEAKER_00: Ja visst, " })
  vim.cmd("normal! .")
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[2], "[00:10.00] SPEAKER_00: Ja visst... men nej.")
  vim.cmd("undo")
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[2], before[2])
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1], after[1])
  vim.cmd("bwipeout! " .. buf)
end

T["with the motions on, `.` belongs to the last change, the key's or a motion operator's"] = function()
  local first, second = "[00:00.00] SPEAKER_00: ", "[00:10.00] SPEAKER_00: "
  local buf = scratch({ first .. TEXT, second .. "Ja visst, men nej då." })
  require("hljod.motions").attach(buf)
  local function typed(keys)
    vim.api.nvim_feedkeys(vim.keycode(keys), "tx", false)
  end
  local function line(row)
    return vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  end
  vim.api.nvim_win_set_cursor(0, { 1, #first + #"Det var en dag, " })
  require("hljod.pause").put(buf, 2)
  eq(line(1), first .. "Det var en dag... men huset. Alltså")
  -- a motion is no change: `.` is still the key, at the new cursor
  vim.api.nvim_win_set_cursor(0, { 2, #second })
  typed("www") -- visst , men
  typed(".")
  eq(line(2), second .. "Ja visst... men nej då.")
  -- an operator that is cancelled (nothing before the first word) is no change either
  vim.api.nvim_win_set_cursor(0, { 2, #second })
  typed("db")
  typed("$b.")
  eq(line(2), second .. "Ja visst... men nej... då.")
  -- a motion operator takes `.` over
  vim.api.nvim_win_set_cursor(0, { 1, #first })
  typed("dw")
  typed(".")
  eq(line(1), first .. "en dag... men huset. Alltså")
  -- and the key takes it back
  vim.api.nvim_win_set_cursor(0, { 1, #first + #"en dag... men " })
  require("hljod.pause").put(buf, 1)
  typed("ww.") -- . Alltså
  eq(line(1), first .. "en dag... men.. huset.. Alltså")
  vim.cmd("bwipeout! " .. buf)
end

T["a buffer that is not modifiable gets a message and no edit"] = function()
  local buf = scratch({ STAMP .. TEXT })
  vim.bo[buf].modifiable = false
  vim.api.nvim_win_set_cursor(0, { 1, #STAMP + #"Det var en dag, " })
  eq(require("hljod.pause").put(buf, 2), nil)
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { STAMP .. TEXT })
  vim.cmd("bwipeout! " .. buf)
end

return T

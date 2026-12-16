-- `i` and `I` never cut a mark in two (hljod.nvim#66): when the cursor word is inside a mark, the new
-- line begins with the mark (the word the mark begins in), so the mark is whole on it. The marks are
-- those read_marks takes away (proof_rules.marks_in), the same for every kind, and no other mark is
-- cut either. The plans are pure; no editor is needed.

local speaker = require("hljod.speaker")
local proof_rules = require("hljod.proof_rules")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local PREFIXES = { "[00:00.00] SPEAKER_00: ", "[00:00.00] ", "SPEAKER_00: " }

-- { name, the mark }
local MARKS = {
  { "a comment", "[refers to: the headmaster]" },
  { "a comment with a digit", "[2 people laugh]" },
  { "a sound", "<laughs loudly>" },
  { "a timed pause", "(2 s)" },
  { "emphasis", "*two words*" },
  { "raised voice", "↑two words↑" },
  { "lowered voice", "↓two words↓" },
  { "an uncertain hearing", "(two words)" },
  { "an inaudible passage", "( )" },
}

local function lines_for(prefix, text)
  local lines = { "[00:00.00] SPEAKER_00: Hej." }
  lines[#lines + 1] = prefix .. text
  return lines
end

--- The two halves of line 2 a plan gives, or the reason for none.
local function cut(prefix, text, needle, plus, plan_of)
  local lines = lines_for(prefix, text)
  local col = lines[2]:find(needle, #prefix + 1, true) - 1 + (plus or 0)
  local plan = (plan_of or speaker.plan_split)(lines, 2, col)
  if plan.reason then
    return plan.reason
  end
  return { lines[2]:sub(1, plan.cut), lines[2]:sub(plan.first + 1) }
end

local PLANS = { { "I", speaker.plan_split }, { "i", speaker.plan_interject } }

for _, prefix in ipairs(PREFIXES) do
  for _, mark in ipairs(MARKS) do
    for _, plan in ipairs(PLANS) do
      local title = plan[1] .. ", " .. mark[1] .. ", " .. prefix .. ": "
      local text = "Hej och " .. mark[2] .. " sen"
      local before = prefix .. "Hej och"
      local whole = mark[2] .. " sen"
      local words = {}
      for word in mark[2]:gmatch("%S+") do
        words[#words + 1] = word
      end

      T[title .. "the cursor on the first word, inside and on the last word: the mark moves whole"] = function()
        for _, at in ipairs({ words[1], words[1] .. " ", words[#words] }) do
          for plus = 0, math.min(1, #at - 1) do
            eq(cut(prefix, text, at, plus, plan[2]), { before, whole }, at .. " +" .. plus)
          end
        end
        if #words > 2 then
          eq(cut(prefix, text, words[2], 0, plan[2]), { before, whole })
        end
      end

      T[title .. "the cursor right after the mark: the word after it moves, the mark stays"] = function()
        eq(cut(prefix, text, " sen", 0, plan[2]), { prefix .. "Hej och " .. mark[2], "sen" })
        eq(cut(prefix, text, "sen", 0, plan[2]), { prefix .. "Hej och " .. mark[2], "sen" })
      end

      T[title .. "a mark that begins the text is not cut: nothing is left to keep, a refusal"] = function()
        local reason = cut(prefix, mark[2] .. " sen", words[#words], 0, plan[2])
        eq(type(reason), "string")
        eq(reason:find("first word", 1, true) ~= nil, true, reason)
      end
    end
  end
end

T["a mark attached to a word: the cut is before that word"] = function()
  eq(cut("[00:00.00] SPEAKER_00: ", "Hej foo*bar baz* x", "baz", 0), { "[00:00.00] SPEAKER_00: Hej", "foo*bar baz* x" })
  eq(cut("[00:00.00] SPEAKER_00: ", "Hej foo(bar baz) x", "baz", 0), { "[00:00.00] SPEAKER_00: Hej", "foo(bar baz) x" })
end

T["a sign that is not closed is no mark"] = function()
  for _, text in ipairs({
    "Hej *open words here",
    "Hej (open words here",
    "Hej <open words here",
    "Hej [open words here",
  }) do
    local word = text:match("(%a+) here")
    eq(cut("[00:00.00] SPEAKER_00: ", text, word, 0), {
      "[00:00.00] SPEAKER_00: " .. text:sub(1, text:find(word, 1, true) - 2),
      (text:sub((text:find(word, 1, true)))),
    }, text)
  end
  for _, text in ipairs({ "a *b c", "a (b c", "a ↑b c" }) do
    eq(proof_rules.marks_in(vim.split(text, " ")), {}, text)
  end
end

T["a mark inside another: the outermost is the one that is not cut"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  for _, inner in ipairs({ "c)", "b", "d*" }) do
    eq(cut(prefix, "Hej *a (b c) d* sen", inner, 0), { prefix .. "Hej", "*a (b c) d* sen" }, inner)
  end
  eq(cut(prefix, "Hej (a [refers to: x] b) sen", "x]", 0), { prefix .. "Hej", "(a [refers to: x] b) sen" })
  -- the reader takes the emphasis away first, and what is left is a comment
  eq(cut(prefix, "Hej [see: *a b*] sen", "b*", 0), { prefix .. "Hej", "[see: *a b*] sen" })
end

T["marks that overlap or touch: none of them is cut"] = function()
  local prefix = "SPEAKER_00: "
  for _, plan in ipairs(PLANS) do
    -- the word the last mark begins in holds the end of the one before it
    eq(cut(prefix, "Hej *one two*and(three four) end", "four", 0, plan[2]), {
      prefix .. "Hej",
      "*one two*and(three four) end",
    })
    -- two marks, neither of them inside the other
    eq(cut(prefix, "Hej ↑one *two↑ three four* end", "four", 0, plan[2]), {
      prefix .. "Hej",
      "↑one *two↑ three four* end",
    })
    -- a sound that ends inside an emphasis
    eq(cut(prefix, "Hej <door *slams shut> again loudly* end", "loudly", 0, plan[2]), {
      prefix .. "Hej",
      "<door *slams shut> again loudly* end",
    })
  end
end

T["the marks are those of the reply as it is read: one space between words, its lines joined"] = function()
  local prefix = "SPEAKER_00: "
  eq(cut(prefix, "Hej (2  s) sen", "s)", 0), { prefix .. "Hej", "(2  s) sen" })
  eq(cut(prefix, "Hej (2\226\128\131s) sen", "s)", 0), { prefix .. "Hej", "(2\226\128\131s) sen" })

  local lines = { "[00:00.00] SPEAKER_00: Hej *one", "two three* four five" }
  eq(speaker.plan_split(lines, 2, lines[2]:find("three") - 1).reason ~= nil, true)
  eq(speaker.plan_split(lines, 2, lines[2]:find("five") - 1).cut, #"two three* four")
  eq(speaker.plan_split(lines, 1, lines[1]:find("one") - 1).cut, #"[00:00.00] SPEAKER_00: Hej")
  lines = { "[00:00.00] SPEAKER_00: Hej *one two", "three* four" }
  eq(speaker.plan_split(lines, 1, lines[1]:find("two") - 1).cut, #"[00:00.00] SPEAKER_00: Hej")
  lines = { "[00:00.00] SPEAKER_00: Hej *one", "two three* four five" }
  -- another speaker's line is another reply
  lines[2] = "SPEAKER_01: two three* four five"
  eq(speaker.plan_split(lines, 2, lines[2]:find("three") - 1).cut, #"SPEAKER_01: two")
end

-- The invariant, over generated texts. The check knows nothing of how the marks are found: a cut
-- leaves the marks whole when the two halves are read as the same words as the whole text, and when
-- no arrow before it is closed by one after it (the reader only takes the arrows away).

local function count(text, sign)
  return select(2, text:gsub(sign, ""))
end

local function keeps_the_marks(words, number)
  local left, right = table.concat(words, " ", 1, number - 1), table.concat(words, " ", number)
  for _, arrow in ipairs({ "↑", "↓" }) do
    if count(left, arrow) % 2 == 1 and count(right, arrow) > 0 then
      return false
    end
  end
  local read = proof_rules.read_marks(left)
  vim.list_extend(read, (proof_rules.read_marks(right)))
  return vim.deep_equal(read, (proof_rules.read_marks(left .. " " .. right)))
end

--- A generator of numbers of its own, so that the texts are the same everywhere.
local function numbers(seed)
  return function(n)
    seed = (seed * 16807) % 2147483647
    return seed % n + 1
  end
end

local PAIRS = {
  { "[c: ", "]" },
  { "[2 c ", "]" },
  { "<", ">" },
  { "*", "*" },
  { "↑", "↑" },
  { "↓", "↓" },
  { "(", ")" },
}
local WHOLE = { "(2 s)", "( )", "[ohörbart]", "(1,5 s)" }

local function generated(pick)
  local text = {}
  local function add(piece)
    text[#text + 1] = piece
  end
  local open = {}
  for _ = 1, 4 + pick(9) do
    local what = pick(10)
    if what <= 3 then
      open[#open + 1] = PAIRS[pick(#PAIRS)]
      add(open[#open][1])
      add(("abcdefgh"):sub(pick(8)):sub(1, 1))
    elseif what <= 6 and #open > 0 then
      -- any of the open ones, so that marks overlap as well as nest; some are never closed
      add(table.remove(open, pick(#open))[2])
    elseif what == 7 then
      add(WHOLE[pick(#WHOLE)])
    else
      add(("ijklmnop"):sub(pick(8)):sub(1, 1))
    end
    if pick(5) <= 3 then
      add(" ")
    end
  end
  for _, pair in ipairs(open) do
    if pick(4) > 1 then
      add(pair[2])
    end
  end
  return "w " .. vim.trim(table.concat(text)) .. " z"
end

T["the cut is the last place between words, not after the cursor's word, that cuts no mark"] = function()
  local pick = numbers(66)
  local prefix = "SPEAKER_00: "
  local moved, refused = 0, 0
  for _ = 1, 300 do
    local text = generated(pick)
    local words = vim.split(text, "%s+")
    local lines = lines_for(prefix, text)
    local allowed = {}
    for number = 2, #words do
      allowed[number] = keeps_the_marks(words, number)
      if allowed[number] then
        local left, right = vim.list_slice(words, 1, number - 1), vim.list_slice(words, number)
        eq(#proof_rules.marks_in(left) + #proof_rules.marks_in(right), #proof_rules.marks_in(words), text)
      end
    end
    -- the word each column is in, or the next one
    local number, col = 1, #prefix
    for at = 1, #text do
      if text:sub(at, at) == " " and text:sub(at + 1, at + 1) ~= " " then
        number = number + 1
      end
      local want = number
      while want > 1 and not allowed[want] do
        want = want - 1
      end
      for _, plan_of in ipairs({ speaker.plan_split, speaker.plan_interject }) do
        local plan = plan_of(lines, 2, col)
        local got = plan.reason or lines[2]:sub(plan.first + 1)
        if want == 1 then
          eq(got:find("first word", 1, true) ~= nil, true, text .. " at " .. at)
          refused = refused + 1
        else
          eq(got:gsub("%s+", " "), (table.concat(words, " ", want)), text .. " at " .. at)
          eq(lines[2]:sub(plan.cut + 1, plan.first):find("%S"), nil, text)
          moved = moved + (want < number and 1 or 0)
        end
      end
      col = col + 1
    end
  end
  -- the texts are worth the while: many cuts had to move, and some lines had nothing left to keep
  eq({ moved > 1000, refused > 200 }, { true, true })
end

T["marks_in: the words each kind begins and ends in"] = function()
  local words = vim.split("a [c: d] <s> (2 s) *e f* ↑g h↑ (i j) ( ) z", " ")
  local found = {}
  for _, mark in ipairs(proof_rules.marks_in(words)) do
    found[table.concat(words, " ", mark.first, mark.last)] = true
  end
  eq(found, {
    ["[c: d]"] = true,
    ["<s>"] = true,
    ["(2 s)"] = true,
    ["*e f*"] = true,
    ["↑g h↑"] = true,
    ["(i j)"] = true,
    ["( )"] = true,
  })
end

T["marks_in: marks inside and across one another, each with its own words"] = function()
  local function sorted(text)
    local marks = vim.tbl_map(function(mark)
      return { mark.first, mark.last }
    end, proof_rules.marks_in(vim.split(text, " ")))
    table.sort(marks, function(a, b)
      return a[1] < b[1]
    end)
    return marks
  end
  eq(sorted("a *b (c d* e) f"), { { 2, 4 }, { 3, 5 } })
  eq(sorted("a (b *c d) e* f"), { { 2, 4 }, { 3, 5 } })
  eq(sorted("a *b (c d) e* f"), { { 2, 5 }, { 3, 4 } })
  eq(sorted("a ↑b ↓c d↑ e↓ f"), { { 2, 4 }, { 3, 5 } })
end

T["the plain cuts are as they were: no mark, nothing changes"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  eq(cut(prefix, "Hej och sen", "och", 0), { prefix .. "Hej", "och sen" })
  eq(cut(prefix, "Hej och sen", "sen", 0), { prefix .. "Hej och", "sen" })
  eq(cut(prefix, "Hej 3 * 4 och (a", "och", 0), { prefix .. "Hej 3 * 4", "och (a" })
end

return T

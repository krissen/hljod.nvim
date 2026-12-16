-- `i` and `I` never cut a mark in two (hljod.nvim#66): when the cursor word is inside a mark, the new
-- line begins with the mark (the word the mark begins in), so the mark is whole on it. The marks are
-- read where read_marks reads them (proof_rules.marks_in), the same for every kind. The plans are
-- pure; no editor is needed.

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
  eq(proof_rules.marks_in("a *b c"), {})
  eq(proof_rules.marks_in("a (b c"), {})
  eq(proof_rules.marks_in("a ↑b c"), {})
end

T["a mark inside another: the outermost is the one that is not cut"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  for _, inner in ipairs({ "c)", "b", "d*" }) do
    eq(cut(prefix, "Hej *a (b c) d* sen", inner, 0), { prefix .. "Hej", "*a (b c) d* sen" }, inner)
  end
  eq(cut(prefix, "Hej (a [refers to: x] b) sen", "x]", 0), { prefix .. "Hej", "(a [refers to: x] b) sen" })
  -- a "[ ]" with another sign inside is no comment, so the emphasis is the mark there
  eq(cut(prefix, "Hej [see: *a b*] sen", "b*", 0), { prefix .. "Hej [see:", "*a b*] sen" })
end

T["marks_in: where each kind begins and ends, left to right"] = function()
  local text = "a [c: d] <s> (2 s) *e f* ↑g h↑ (i j) ( ) z"
  local found = {}
  for _, mark in ipairs(proof_rules.marks_in(text)) do
    found[#found + 1] = text:sub(mark[1], mark[2])
  end
  eq(found, { "[c: d]", "<s>", "(2 s)", "*e f*", "↑g h↑", "(i j)", "( )" })
end

T["the plain cuts are as they were: no mark, nothing changes"] = function()
  local prefix = "[00:00.00] SPEAKER_00: "
  eq(cut(prefix, "Hej och sen", "och", 0), { prefix .. "Hej", "och sen" })
  eq(cut(prefix, "Hej och sen", "sen", 0), { prefix .. "Hej och", "sen" })
  eq(cut(prefix, "Hej 3 * 4 och (a", "och", 0), { prefix .. "Hej 3 * 4", "och (a" })
end

return T

-- Measures which reference the compare overlay should use for a proofreading file that may carry pauses.
--
--   nvim --headless --noplugin -u NONE -l scripts/measure-compare-ref.lua <transcript2pandoc.py> [seeds]
--
-- Synthetic clips only: segments with word times and a share of pauses are made from a seed. For each clip hljod
-- writes the lines with pauses (A) and with --pause-threshold 0 (B). A "file" is A or B, edited in a share of its
-- lines (words changed, dropped or added) and, optionally, with pauses taken away from or put in by hand. Two ways
-- of choosing the reference are compared:
--   vote  fetch A and B, and take the one that more lines of the file equal, counting only the rows where A and B
--         differ (the rest cannot tell them apart). A tie, or no such row, takes B, the reference without pauses.
--   note  the plugin notes at init how the file was made. Intact, the note is right. Lost, or a file made outside the
--         plugin, the reference is B.
--   plugin  hljod.diff.ref_lines as built: the vote against the machine srt (the reference today), on a session.
-- The plugin does not vote: it takes the reference with pauses when the file has kept enough of them. The rows
-- "pauses only" are a nearly finished file where a few lines lost their pauses and nothing else.
-- The figure per cell is the share of the file's lines the chosen reference is identical to (a line that is not is
-- shown as changed in the overlay), next to the share the right reference would give.
local harness = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/harness.lua")
local diff = harness.load("diff")

local script = arg[1]
local seeds = tonumber(arg[2]) or 5
if not script then
  vim.api.nvim_err_writeln(
    "usage: nvim --headless --noplugin -u NONE -l scripts/measure-compare-ref.lua <transcript2pandoc.py> [seeds]"
  )
  os.exit(2)
end

local WORDS =
  { "dag", "arbete", "skola", "elever", "ämne", "lärare", "kurs", "tid", "fråga", "svar", "bok", "vecka" }

local function make_clip(seed, segments)
  math.randomseed(seed)
  local out, t = {}, 0.5
  for i = 1, segments do
    local words, texts = {}, {}
    local count = math.random(4, 12)
    local start = t
    for w = 1, count do
      local word = WORDS[math.random(#WORDS)]
      if w == count then
        word = word .. "."
      elseif math.random() < 0.12 then
        word = word .. ","
      end
      local dur = 0.2 + math.random() * 0.3
      words[#words + 1] = { word = word, start = t, ["end"] = t + dur, score = 0.9, speaker = "SPEAKER_0" .. (i % 2) }
      texts[#texts + 1] = word
      local gap = math.random() < 0.15 and (0.5 + math.random() * 2.5) or (0.02 + math.random() * 0.2)
      t = t + dur + gap
    end
    out[#out + 1] = {
      start = start,
      ["end"] = t,
      text = " " .. table.concat(texts, " "),
      words = words,
      speaker = "SPEAKER_0" .. (i % 2),
    }
    t = t + 0.3
  end
  return { segments = out, word_segments = {}, language = "sv" }
end

local function run(args)
  local result = vim.system(args, { text = false, stdin = "" }):wait()
  assert(result.code == 0, table.concat(args, " ") .. ": " .. tostring(result.stderr))
  return vim.split(result.stdout:gsub("\n$", ""), "\n", { plain = true })
end

local function tokens(line)
  local head, text = line:match("^(%[[^%]]+%] [^:]*: )(.*)$")
  if not head then
    head, text = line:match("^(%[[^%]]+%] )(.*)$")
  end
  return head, vim.split(text, " ", { plain = true })
end

local function edit(lines, share, mutate)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = line
    if math.random() < share then
      local head, words = tokens(line)
      if head and #words > 0 then
        mutate(words)
        out[i] = head .. table.concat(words, " ")
      end
    end
  end
  return out
end

local function edit_words(lines, share)
  return edit(lines, share, function(words)
    local pick = math.random(3)
    local at = math.random(#words)
    if pick == 1 then
      words[at] = "ändrat"
    elseif pick == 2 and #words > 1 then
      table.remove(words, at)
    else
      table.insert(words, at, "tillagt")
    end
  end)
end

local function remove_pauses(lines, share)
  return edit(lines, share, function(words)
    for k, word in ipairs(words) do
      words[k] = word:gsub("%.%.+", ".")
    end
  end)
end

local function add_pauses(lines, share)
  return edit(lines, share, function(words)
    local at = math.random(#words)
    words[at] = words[at]:gsub("[.,]*$", "") .. ".."
  end)
end

local function same_share(file, ref)
  local same = 0
  for i, line in ipairs(file) do
    if ref[i] == line then
      same = same + 1
    end
  end
  return same / #file
end

--- An srt of the clip's segments, as WhisperX writes it (the text of each segment, no pauses).
local function write_srt(path, clip)
  local function stamp(seconds)
    local ms = math.floor(seconds * 1000 + 0.5)
    return string.format(
      "%02d:%02d:%02d,%03d",
      math.floor(ms / 3600000),
      math.floor(ms / 60000) % 60,
      math.floor(ms / 1000) % 60,
      ms % 1000
    )
  end
  local out = {}
  for i, segment in ipairs(clip.segments) do
    vim.list_extend(out, {
      tostring(i),
      stamp(segment.start) .. " --> " .. stamp(segment["end"]),
      "[" .. segment.speaker .. "]:" .. segment.text,
      "",
    })
  end
  vim.fn.writefile(out, path)
end

local function vote(file, a, b)
  local for_a, for_b = 0, 0
  for i, line in ipairs(file) do
    if a[i] ~= b[i] then
      for_a = for_a + (a[i] == line and 1 or 0)
      for_b = for_b + (b[i] == line and 1 or 0)
    end
  end
  return for_a > for_b and a or b, for_a, for_b
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local cells = {}
local function add(key, field, value)
  cells[key] = cells[key] or { n = 0, vote = 0, note = 0, lost = 0, right = 0, picked = 0, plugin = 0, plugin_ok = 0 }
  cells[key][field] = cells[key][field] + value
end

local function measure(seed, key, file, right, a, b)
  local picked = vote(file, a, b)
  add(key, "n", 1)
  add(key, "right", same_share(file, right))
  add(key, "vote", same_share(file, picked))
  add(key, "picked", picked == right and 1 or 0)
  add(key, "note", same_share(file, right))
  add(key, "lost", same_share(file, b))
  local session = { original_srt = dir .. "/c" .. seed .. ".srt", bufnr = 1, lines = file, pause_ref = a }
  local ref = diff.ref_lines(session, 1)
  add(key, "plugin", same_share(file, ref))
  -- The share of identical lines says nothing when every line is edited; which reference was taken does.
  add(key, "plugin_ok", vim.deep_equal(ref, right) and 1 or 0)
end

for seed = 1, seeds do
  local clip = make_clip(seed, 60)
  local path = dir .. "/c" .. seed .. "_raw.json"
  vim.fn.writefile({ vim.json.encode(clip) }, path)
  write_srt(dir .. "/c" .. seed .. ".srt", clip)
  local a = run({ "python3", script, path, "--write-proof", "-" })
  local b = run({ "python3", script, path, "--write-proof", "-", "--pause-threshold", "0" })
  local kinds = {
    { name = "pauses", base = a, right = a },
    { name = "none", base = b, right = b },
  }
  for _, kind in ipairs(kinds) do
    for _, share in ipairs({ 0, 0.1, 0.5, 0.9, 1 }) do
      local variants = { { "as made", kind.base } }
      if kind.name == "pauses" then
        variants[#variants + 1] = { "pauses taken away (50%)", remove_pauses(kind.base, 0.5) }
      else
        variants[#variants + 1] = { "pauses put in (50%)", add_pauses(kind.base, 0.5) }
      end
      for _, variant in ipairs(variants) do
        -- The edit of words comes after the hand-made pause changes, as a proofreader works through the file.
        local file = edit_words(variant[2], share)
        measure(
          seed,
          string.format("%-7s edited %3d%%  %s", kind.name, share * 100, variant[1]),
          file,
          kind.right,
          a,
          b
        )
      end
    end
  end
  -- Nearly every line edited, and a few lines where only the pauses were taken away: each of those equals the
  -- reference without pauses, so it is a vote for it.
  for _, share in ipairs({ 0.9, 1 }) do
    for _, count in ipairs({ 1, 2, 5 }) do
      local file, left = edit_words(a, share), count
      for i = 1, #file do
        if left > 0 and a[i] ~= b[i] then
          file[i], left = b[i], left - 1
        end
      end
      measure(
        seed,
        string.format("pauses  edited %3d%%  pauses only, from %d lines", share * 100, count),
        file,
        a,
        a,
        b
      )
    end
  end
end

local keys = vim.tbl_keys(cells)
table.sort(keys)
print(
  string.format(
    "%-46s %8s %8s %8s %8s %8s %8s %8s",
    "file (seeds=" .. seeds .. ")",
    "right",
    "vote",
    "voteOK",
    "note",
    "lost",
    "plugin",
    "pluginOK"
  )
)
for _, key in ipairs(keys) do
  local c = cells[key]
  print(
    string.format(
      "%-46s %7.0f%% %7.0f%% %7.0f%% %7.0f%% %7.0f%% %7.0f%% %7.0f%%",
      key,
      100 * c.right / c.n,
      100 * c.vote / c.n,
      100 * c.picked / c.n,
      100 * c.note / c.n,
      100 * c.lost / c.n,
      100 * c.plugin / c.n,
      100 * c.plugin_ok / c.n
    )
  )
end
print(
  "right: share of lines the right reference equals. vote: same for the reference the vote picked; voteOK: how often the vote picked the right one."
)
print("plugin: same for what hljod.diff.ref_lines gives (the srt is the reference it votes against).")
print("pluginOK: how often it took the right one.")
print(
  "note: intact note (always the right one). lost: the note lost, or the file made outside the plugin (reference without pauses)."
)
vim.fn.delete(dir, "rf")

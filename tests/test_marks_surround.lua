-- The marks around a word with the installed nvim-surround, typed into a child Neovim:
-- `ysiwu`, `yss`, visual `S`, `ds`, `cs`, dot repeat and undo, around å, ä and ö. The plugin is
-- found in HLJOD_NVIM_SURROUND or lazy.nvim's directory; without it every case is skipped. The
-- rules of the stub in test_marks.lua are the ones nvim-surround 4.0.5 has (read in
-- lua/nvim-surround/config.lua); this file is what shows that they are the plugin's.
-- The last cases are about the save check: a word with arrows is accepted, and so is every
-- reply the keys are used on; what the keys do in the timestamp or the label is what the table says.

local eq = MiniTest.expect.equality
local proof_rules = require("hljod.proof_rules")

local child_helpers = dofile("tests/child.lua")
local make_clip = child_helpers.make_clip
local lines_of, put_cursor = child_helpers.lines_of, child_helpers.put_cursor

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      child_helpers.stop_all()
    end,
  },
})

local function plugin_dir()
  local candidates = { vim.fn.stdpath("data") .. "/lazy/nvim-surround" }
  if vim.env.HLJOD_NVIM_SURROUND and vim.env.HLJOD_NVIM_SURROUND ~= "" then
    table.insert(candidates, 1, vim.env.HLJOD_NVIM_SURROUND)
  end
  for _, candidate in ipairs(candidates) do
    if vim.fn.filereadable(candidate .. "/lua/nvim-surround/init.lua") == 1 then
      return candidate
    end
  end
  return nil
end

local LINES = {
  "[00:00.00] SPEAKER_00: Så åäö bra. Ja visst.",
  "[00:05.00] SPEAKER_01: Jag tycker det är rätt",
  "och slätt, öppet.",
}

--- The byte column (0-based) of the first letter of `word` on line `row` of LINES.
local function col(row, word)
  return assert(LINES[row]:find(word, 1, true)) - 1
end
local COL_SA, COL_AAO = col(1, "Så"), col(1, "åäö")

--- A child with the plugin on its runtimepath. `when` is "before" (the plugin is loaded and
--- configured before the file is opened) or "after" (the file is opened first and the plugin comes
--- later, as a lazy loading manager does it). `user` is the table given to setup().
local function child_with(when, user)
  local dir = plugin_dir()
  if not dir then
    MiniTest.skip("nvim-surround not found (set HLJOD_NVIM_SURROUND to its checkout)")
  end
  local stem = make_clip(LINES)
  local child = MiniTest.new_child_neovim()
  child_helpers.children[#child_helpers.children + 1] = child
  child.start({ "--headless", "--noplugin", "-u", "tests/minimal_init.lua" })
  child.lua("vim.g.maplocalleader = ','")
  child.lua('require("hljod").setup(...)', { { window = false, waveform_editor = false } })
  local function load()
    -- one call, as a manager does it: the plugin file is sourced and the configuration runs
    child.lua(
      [[
      local dir, user = ...
      vim.opt.runtimepath:append(dir)
      vim.cmd("runtime plugin/nvim-surround.lua")
      require("nvim-surround").setup(user)
    ]],
      { dir, user or {} }
    )
  end
  if when == "before" then
    load()
  end
  child.cmd("edit " .. vim.fn.fnameescape(stem .. "_proof.txt"))
  if when == "after" then
    load()
    -- what is scheduled has run: the buffer is set up again with the configuration that came after
    -- the plugin file
    child.lua(
      "local done = false; vim.schedule(function() done = true end); vim.wait(2000, function() return done end)"
    )
  end
  return child
end

local function keys_at(child, line, at, keys)
  put_cursor(child, line, at)
  child.type_keys(keys)
  return lines_of(child)
end

for _, when in ipairs({ "before", "after" }) do
  local function title(text)
    return "plugin loaded " .. when .. " the file: " .. text
  end

  T[title("ysiwu and ysiwn put the arrows around å, ä and ö words")] = function()
    local child = child_with(when)
    eq(keys_at(child, 1, COL_AAO, "ysiwu")[1], "[00:00.00] SPEAKER_00: Så ↑åäö↑ bra. Ja visst.")
    eq(keys_at(child, 1, COL_SA, "ysiwn")[1], "[00:00.00] SPEAKER_00: ↓Så↓ ↑åäö↑ bra. Ja visst.")
    eq(keys_at(child, 3, col(3, "öppet"), "ysiwu")[3], "och slätt, ↑öppet↑.")
    eq(keys_at(child, 2, col(2, "rätt"), "ysiwu")[2], "[00:05.00] SPEAKER_01: Jag tycker det är ↑rätt↑")
  end

  T[title("ds and cs take them away and change them, around å, ä and ö")] = function()
    local child = child_with(when)
    keys_at(child, 1, COL_AAO, "ysiwu")
    eq(keys_at(child, 1, COL_AAO + 3, "csun")[1], "[00:00.00] SPEAKER_00: Så ↓åäö↓ bra. Ja visst.")
    eq(keys_at(child, 1, COL_AAO + 3, "dsn")[1], "[00:00.00] SPEAKER_00: Så åäö bra. Ja visst.")
  end

  T[title("yss, visual S and a visual line")] = function()
    local child = child_with(when)
    eq(keys_at(child, 3, 3, "yssu")[3], "↑och slätt, öppet.↑")
    eq(keys_at(child, 2, col(2, "Jag"), "viwSn")[2], "[00:05.00] SPEAKER_01: ↓Jag↓ tycker det är rätt")
    eq(keys_at(child, 1, COL_AAO, "veSu")[1], "[00:00.00] SPEAKER_00: Så ↑åäö↑ bra. Ja visst.")
  end

  T[title("the dot repeats it, in one undo step")] = function()
    local child = child_with(when)
    keys_at(child, 1, COL_SA, "ysiwu")
    eq(keys_at(child, 1, COL_AAO + 6, ".")[1], "[00:00.00] SPEAKER_00: ↑Så↑ ↑åäö↑ bra. Ja visst.")
    -- each is one step: undo takes the last one away, and the next the first
    eq(keys_at(child, 1, COL_SA, "u")[1], "[00:00.00] SPEAKER_00: ↑Så↑ åäö bra. Ja visst.")
    eq(keys_at(child, 1, COL_SA, "u")[1], "[00:00.00] SPEAKER_00: Så åäö bra. Ja visst.")
    -- a change and a delete, too
    keys_at(child, 1, COL_AAO, "ysiwu")
    keys_at(child, 1, COL_AAO + 3, "csun")
    eq(keys_at(child, 1, COL_AAO, "u")[1], "[00:00.00] SPEAKER_00: Så ↑åäö↑ bra. Ja visst.")
    keys_at(child, 1, COL_AAO + 3, "dsu")
    eq(keys_at(child, 1, COL_AAO, "u")[1], "[00:00.00] SPEAKER_00: Så ↑åäö↑ bra. Ja visst.")
  end

  T[title("another buffer is not touched")] = function()
    local child = child_with(when)
    child.cmd("enew")
    child.api.nvim_buf_set_lines(0, 0, -1, false, { "Så åäö bra." })
    eq(child.lua_get("vim.b.nvim_surround_buffer_opts == nil"), true)
    -- there u is not a surround: nvim-surround's own behaviour for an unknown key
    eq(keys_at(child, 1, 4, "ysiwu")[1], "Så uåäöu bra.")
  end

  T[title("a surround of the user's on the key is kept, globally and for the buffer")] = function()
    local child = child_with(when, { surrounds = { u = { add = { "«", "»" } } } })
    eq(keys_at(child, 1, COL_AAO, "ysiwu")[1], "[00:00.00] SPEAKER_00: Så «åäö» bra. Ja visst.")
    eq(keys_at(child, 1, COL_SA, "ysiwn")[1], "[00:00.00] SPEAKER_00: ↓Så↓ «åäö» bra. Ja visst.")
  end

  T[title("detach takes away only what is ours")] = function()
    local child = child_with(when)
    child.lua([[require("nvim-surround").buffer_setup({ surrounds = { c = { add = { "<c>", "</c>" } } } })]])
    child.lua([[require("hljod").detach(vim.api.nvim_get_current_buf())]])
    eq(keys_at(child, 1, COL_AAO, "ysiwc")[1], "[00:00.00] SPEAKER_00: Så <c>åäö</c> bra. Ja visst.")
    eq(keys_at(child, 1, COL_SA, "ysiwu")[1], "[00:00.00] SPEAKER_00: uSåu <c>åäö</c> bra. Ja visst.")
  end
end

-- ---------------------------------------------------------------------------
-- What the save check says

local DATA = proof_rules.machine_segments({
  segments = {
    { start = 0.0, ["end"] = 4.0, text = "Så åäö bra.", speaker = "SPEAKER_00" },
    { start = 5.0, ["end"] = 9.0, text = "Ja visst.", speaker = "SPEAKER_01" },
  },
})

local function rules(lines)
  local out = {}
  for _, problem in ipairs(proof_rules.save_problems(lines, { segments = DATA })) do
    out[#out + 1] = problem.rule .. "@" .. tostring(problem.lnum)
  end
  return out
end

local SECOND = "[00:05.00] SPEAKER_01: Ja visst."

T["a word with arrows is accepted, around å, ä and ö, at the start, the end and with a full stop"] = function()
  for _, text in ipairs({
    "Så ↑åäö↑ bra.",
    "↑Så↑ åäö bra.",
    "Så åäö ↑bra.↑",
    "Så åäö ↑bra↑.",
    "Så ↓åäö↓ ↑bra↑.",
    "↑Så åäö↑ bra.",
  }) do
    eq(rules({ "[00:00.00] SPEAKER_00: " .. text, SECOND }), {})
  end
end

T["what the keys do in the timestamp or the label is found by the save check, except one case"] = function()
  -- ysiw with the cursor on a part of the prefix, and yss, which takes the whole line
  local function second(line)
    return rules({ "[00:00.00] SPEAKER_00: Så åäö bra.", line })
  end
  eq(second("[00:05.00] SPEAKER_01: ↑Ja↑ visst."), {})
  eq(second("[↑00↑:05.00] SPEAKER_01: Ja visst."), { "inline_label@2" })
  eq(second("↑[00:05.00]↑ SPEAKER_01: Ja visst."), { "inline_timestamp@2" })
  eq(second("[00:05.00] ↑SPEAKER_01↑: Ja visst."), { "unknown_label@2" })
  eq(second("[00:05.00] SPEAKER_↑01↑: Ja visst."), { "unknown_label@2" })
  eq(second("[00:05.00] SPEAKER_01↑:↑ Ja visst."), { "damaged_label@2" })
  eq(second("↑[00:05.00] SPEAKER_01: Ja visst.↑"), { "inline_timestamp@2" })
  -- the digits of the timestamp: the line has lost its timestamp and keeps its words, which hljod's
  -- own conversion accepts (a removed timestamp that keeps its words; hljod@abd5ee7)
  eq(second("[00:↑05↑.00] SPEAKER_01: Ja visst."), {})
  eq(second("[00:05.↑00↑] SPEAKER_01: Ja visst."), {})
end

return T

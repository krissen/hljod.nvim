-- Neovim remembers window options per buffer and copies them to a split, so the plugin's status line can
-- come back in a window it was never set in. The oracle is Neovim without a session: after every step of a
-- way, a window showing a buffer without a session has the winbar the same steps give there. winbar is the
-- one window option winstate.lua saves.
local hljod = require("hljod")
local player = require("hljod.player")
local status = require("hljod.status")
local helpers = dofile("tests/helpers.lua")

---@type string?
local dir

local function winbar(win)
  return vim.api.nvim_get_option_value("winbar", { win = win or 0, scope = "local" })
end

local function path(name)
  return vim.fn.fnameescape(dir .. "/" .. name)
end

--- One run of a way: its steps, and what every window shows after each of them.
--- `cell`: plain (no session is ever made), auto (attached on edit), before and over (the user's winbar in
--- the proofreading buffer before it is attached, and set over the status line), update (the line written
--- again after that).
local function run(way, cell)
  vim.cmd("silent! %bwipeout!")
  vim.cmd("silent! tabonly")
  vim.cmd("new")
  vim.cmd("silent! only")
  vim.wo.winbar = ""
  hljod.setup({ window = false, waveform_editor = false, files = (not cell.auto or cell.plain) and {} or nil })
  local snapshots, bufs, first = {}, {}, nil
  local function snap()
    local out = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
      local live = player.get_session_for_buffer(buf) ~= nil
      out[#out + 1] = { name = name, live = live, bar = winbar(win) }
    end
    snapshots[#snapshots + 1] = out
  end
  local op = {}
  local function step(name, fn)
    op[name] = function(...)
      fn(...)
      snap()
    end
  end
  -- No extension on the other files: a filetype would bring in the ftplugins of whoever runs the tests.
  step("other", function(name)
    vim.cmd.edit(path(name or "notes"))
  end)
  step("proof", function(name)
    vim.cmd.edit(path(name .. "_proof.txt"))
    local buf = vim.api.nvim_get_current_buf()
    if bufs[name] then
      return
    end
    bufs[name] = buf
    if cell.before then
      vim.wo.winbar = cell.before
    end
    if not cell.plain then
      if cell.auto then
        assert(hljod.get_session(buf), "not attached by the edit")
      end
      hljod.attach(buf)
    end
    if cell.over and not first then
      first = buf
      vim.wo.winbar = cell.over
      if cell.update and not cell.plain then
        status.update(hljod.get_session(buf))
      end
    end
  end)
  step("attach", function()
    if not cell.plain then
      vim.cmd("HljodAttach")
    end
  end)
  step("back", function(name)
    vim.cmd("buffer " .. bufs[name])
  end)
  step("detach", function(name)
    if not cell.plain then
      hljod.detach(bufs[name])
    end
  end)
  step("wipe", function(name)
    vim.cmd("bwipeout! " .. bufs[name])
  end)
  step("cmd", function(command)
    vim.cmd(command)
  end)
  step("show", function(name)
    vim.cmd("sbuffer " .. bufs[name])
  end)
  -- The other files have a winbar of their own.
  op.other("notes")
  vim.wo.winbar = "NB"
  op.other("more")
  vim.wo.winbar = "XB"
  op.other("notes")
  way(op)
  return snapshots
end

local WAYS = {
  ["switch"] = function(op)
    op.proof("a")
    op.other()
    op.back("a")
  end,
  ["switch from another file"] = function(op)
    op.other("more")
    op.proof("a")
    op.other()
  end,
  ["detach"] = function(op)
    op.proof("a")
    op.detach("a")
    op.other()
    op.back("a")
  end,
  ["attach twice"] = function(op)
    op.proof("a")
    op.attach()
    op.detach("a")
  end,
  ["switch, back, detach"] = function(op)
    op.proof("a")
    op.other()
    op.back("a")
    op.detach("a")
  end,
  ["detach while hidden"] = function(op)
    op.proof("a")
    op.other()
    op.detach("a")
    op.back("a")
  end,
  ["a split"] = function(op)
    op.proof("a")
    op.cmd("split")
    op.detach("a")
  end,
  ["another file in a split"] = function(op)
    op.proof("a")
    op.cmd("split")
    op.other()
    op.detach("a")
  end,
  [":new"] = function(op)
    op.proof("a")
    op.cmd("new")
    op.detach("a")
  end,
  [":tabnew"] = function(op)
    op.proof("a")
    op.cmd("tabnew")
    op.detach("a")
  end,
  ["two sessions in one window"] = function(op)
    op.proof("a")
    op.proof("b")
    op.back("a")
    op.detach("a")
    op.back("b")
    op.detach("b")
    op.other()
  end,
  ["two sessions in two windows"] = function(op)
    op.proof("a")
    op.cmd("split")
    op.proof("b")
    op.detach("a")
    op.detach("b")
  end,
  ["a window closed and the buffer shown again"] = function(op)
    op.proof("a")
    op.cmd("split")
    op.cmd("close")
    op.other()
    op.detach("a")
    op.show("a")
  end,
  ["a second window onto a detached buffer"] = function(op)
    op.proof("a")
    op.other()
    op.detach("a")
    op.back("a")
    op.cmd("new")
    op.show("a")
  end,
  ["two windows, detached while hidden in both"] = function(op)
    op.proof("a")
    op.cmd("vsplit")
    op.cmd("setlocal winbar=TWO")
    op.other("more")
    op.cmd("wincmd p")
    op.other()
    op.detach("a")
    op.back("a")
    op.cmd("wincmd p")
    op.back("a")
  end,
  ["a wiped second file"] = function(op)
    op.proof("a")
    op.proof("b")
    op.wipe("b")
    op.detach("a")
  end,
  ["a wiped proofreading buffer"] = function(op)
    op.proof("a")
    op.wipe("a")
  end,
  ["a reload"] = function(op)
    op.proof("a")
    op.cmd("edit!")
    op.detach("a")
  end,
}

local CELLS = {}
for _, auto in ipairs({ false, true }) do
  for _, before in ipairs({ false, "OLD" }) do
    for _, over in ipairs({ "", "over", "over and written again" }) do
      -- A file attached on edit has no time before its status line.
      if not (auto and before) then
        CELLS[#CELLS + 1] = {
          label = string.format(
            "%s, %s%s",
            auto and "attached on edit" or "attached after",
            before and "set before" or "nothing before",
            over ~= "" and ", set " .. over or ""
          ),
          auto = auto,
          before = before or nil,
          over = over ~= "" and "THEIRS" or nil,
          update = over == "over and written again",
        }
      end
    end
  end
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      dir = helpers.fixture_dir("winbar-leftover")
      for _, name in ipairs({ "a", "b" }) do
        vim.fn.writefile({ "[00:00.00] SPEAKER_00: one" }, dir .. "/" .. name .. "_proof.txt")
        vim.fn.writefile({ "" }, dir .. "/" .. name .. ".mp3")
      end
      vim.fn.writefile({ "notes" }, dir .. "/notes")
      vim.fn.writefile({ "more" }, dir .. "/more")
    end,
    post_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.cmd("silent! tabonly")
      vim.cmd("silent! only")
      vim.wo.winbar = ""
      hljod.setup({ window = false, waveform_editor = false })
    end,
  },
})

for way, steps in pairs(WAYS) do
  for _, cell in ipairs(CELLS) do
    T[way .. ": " .. cell.label] = function()
      local plain = run(steps, vim.tbl_extend("force", cell, { plain = true }))
      local got = run(steps, cell)
      local wrong = {}
      for i, windows in ipairs(got) do
        for w, shown in ipairs(windows) do
          local want = plain[i][w]
          -- A window showing a buffer with a session has the status line, or what was set over it.
          if not shown.live and shown.bar ~= want.bar then
            wrong[#wrong + 1] = string.format("step %d window %d %s: %q, not %q", i, w, shown.name, shown.bar, want.bar)
          end
        end
      end
      MiniTest.expect.equality(wrong, {})
    end
  end
end

local function other()
  vim.cmd.edit(path("notes"))
end

local function proof(name)
  vim.cmd.edit(path(name .. "_proof.txt"))
  return vim.api.nvim_get_current_buf()
end

--- The entries of every table winstate.lua keeps.
local function kept()
  local seen, count = {}, 0
  local function walk(value)
    if type(value) == "table" and not seen[value] then
      seen[value] = true
      for _, inner in pairs(value) do
        count = count + 1
        walk(inner)
      end
    end
  end
  for _, fn in pairs(require("hljod.winstate")) do
    local i = 1
    while true do
      local name, value = debug.getupvalue(fn, i)
      if not name then
        break
      end
      if name ~= "M" then
        walk(value)
      end
      i = i + 1
    end
  end
  return count
end

T["what is kept does not grow with the status lines written"] = function()
  local session = hljod.get_session(proof("a"))
  local before = kept()
  for percent = 50, 250 do
    session.speed_cache = percent / 100
    status.update(session)
  end
  MiniTest.expect.equality(kept(), before)
end

T["two windows with the same status line keep their own winbar"] = function()
  hljod.setup({ window = false, waveform_editor = false, files = {} })
  local a = proof("a")
  vim.wo.winbar = "ONE"
  hljod.attach(a)
  local first = vim.api.nvim_get_current_win()
  vim.cmd("vsplit")
  local b = proof("b")
  vim.wo.winbar = "TWO"
  hljod.attach(b)
  vim.api.nvim_set_current_win(first)
  other()
  hljod.detach(a)
  vim.cmd("buffer " .. a)
  MiniTest.expect.equality(winbar(), "ONE")
end

for label, update in pairs({ [""] = false, [", and the status line written again"] = true }) do
  T["a winbar set over the status line stays at detach" .. label] = function()
    local a = proof("a")
    vim.wo.winbar = "THEIRS"
    if update then
      status.update(hljod.get_session(a))
    end
    hljod.detach(a)
    MiniTest.expect.equality(winbar(), "THEIRS")
  end
end

return T

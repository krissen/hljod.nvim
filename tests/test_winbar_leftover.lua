-- Neovim remembers window options per buffer and copies them to a split, so the plugin's status line can
-- come back in a window it was never set in. No window without a session may keep it, and it is never taken
-- for the user's own winbar. winbar is the one window option winstate.lua saves.
local hljod = require("hljod")
local player = require("hljod.player")
local status = require("hljod.status")
local helpers = dofile("tests/helpers.lua")

local dir

local function winbar(win)
  return vim.api.nvim_get_option_value("winbar", { win = win or 0, scope = "local" })
end

local function path(name)
  return vim.fn.fnameescape(dir .. "/" .. name)
end

--- Edit a clip's proofreading file, which attaches it (no mpv is started).
local function proof(name)
  vim.cmd.edit(path(name .. "_proof.txt"))
  return vim.api.nvim_get_current_buf()
end

-- No extension: a filetype would bring in the ftplugins of whoever runs the tests.
local function other()
  vim.cmd.edit(path("notes"))
end

local function back(buf)
  vim.cmd("buffer " .. buf)
end

--- No window showing a buffer without a session has the plugin's status line.
local function expect_no_leftover()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if not player.get_session_for_buffer(buf) then
      local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
      MiniTest.expect.equality({ name, winbar(win):find("HLJOD", 1, true) }, { name })
    end
  end
end

--- Each way names the window that must have the user's winbar again ("own" for the current one), or "new"
--- for a window the user never set one in.
local WAYS = {
  ["attach twice"] = function()
    local a = proof("a")
    hljod.attach(a)
    hljod.detach(a)
    return "own"
  end,
  ["another buffer in the window while attached"] = function()
    proof("a")
    other()
    return "own"
  end,
  ["back to the buffer and detach"] = function()
    local a = proof("a")
    other()
    back(a)
    hljod.detach(a)
    return "own"
  end,
  ["a split, then detach"] = function()
    local a = proof("a")
    vim.cmd("split")
    hljod.detach(a)
    return "own"
  end,
  ["another buffer in a split"] = function()
    proof("a")
    vim.cmd("split")
    other()
    return "new"
  end,
  [":new from a proofreading window"] = function()
    proof("a")
    vim.cmd("new")
    return "new"
  end,
  [":tabnew from a proofreading window"] = function()
    proof("a")
    vim.cmd("tabnew")
    return "new"
  end,
  ["detach of a hidden buffer, then back to it"] = function()
    local a = proof("a")
    other()
    hljod.detach(a)
    back(a)
    return "own"
  end,
  ["a detached hidden buffer attached and detached again"] = function()
    local a = proof("a")
    other()
    hljod.detach(a)
    back(a)
    vim.api.nvim_exec_autocmds("BufLeave", { buffer = a })
    hljod.attach(a)
    hljod.detach(a)
    return "own"
  end,
  ["two sessions in one window"] = function()
    local a = proof("a")
    local b = proof("b")
    back(a)
    hljod.detach(a)
    back(b)
    hljod.detach(b)
    return "own"
  end,
  ["two sessions in two windows"] = function()
    local a = proof("a")
    local first = vim.api.nvim_get_current_win()
    vim.cmd("split")
    local b = proof("b")
    hljod.detach(a)
    hljod.detach(b)
    return first
  end,
  ["a window closed and the buffer opened again"] = function()
    local a = proof("a")
    vim.cmd("split")
    vim.cmd("close")
    other()
    hljod.detach(a)
    vim.cmd("sbuffer " .. a)
    return "new"
  end,
  ["a second window onto a detached buffer that is shown already"] = function()
    local a = proof("a")
    other()
    hljod.detach(a)
    back(a)
    vim.cmd("new")
    vim.cmd("sbuffer " .. a)
    return "new"
  end,
  ["a wiped second file, back to the first"] = function()
    local a = proof("a")
    local b = proof("b")
    vim.cmd("bwipeout! " .. b)
    hljod.detach(a)
    return "own"
  end,
  ["a reload of the proofreading buffer"] = function()
    local a = proof("a")
    vim.cmd("edit!")
    status.update(hljod.get_session(a))
    hljod.detach(a)
    return "own"
  end,
  ["a wiped proofreading buffer"] = function()
    other()
    local a = proof("a")
    vim.cmd("bwipeout! " .. a)
    return "own"
  end,
}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.cmd("silent! %bwipeout!")
      -- A window of its own: nothing an earlier case left is remembered for it.
      vim.cmd("new")
      vim.cmd("silent! only")
      dir = helpers.fixture_dir("winbar-leftover")
      for _, name in ipairs({ "a", "b" }) do
        vim.fn.writefile({ "[00:00.00] SPEAKER_00: one" }, dir .. "/" .. name .. "_proof.txt")
        vim.fn.writefile({ "" }, dir .. "/" .. name .. ".mp3")
      end
      vim.fn.writefile({ "notes" }, dir .. "/notes")
      hljod.setup({ window = false, waveform_editor = false })
    end,
    post_case = function()
      vim.cmd("silent! %bwipeout!")
      vim.cmd("silent! tabonly")
      vim.cmd("silent! only")
      vim.wo.winbar = ""
    end,
  },
})

for way, run in pairs(WAYS) do
  for label, own in pairs({ ["no winbar"] = "", ["a winbar of one's own"] = "MYBAR" }) do
    T[way .. ", with " .. label] = function()
      -- Set in another file, and the proofreading buffer then opened from it: what winstate puts back.
      other()
      vim.wo.winbar = own
      local window = run()
      expect_no_leftover()
      if window ~= "new" then
        MiniTest.expect.equality(winbar(window ~= "own" and window or nil), own)
      end
    end
  end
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
  other()
  vim.wo.winbar = "ONE"
  local a = proof("a")
  local first = vim.api.nvim_get_current_win()
  vim.cmd("vsplit")
  other()
  vim.wo.winbar = "TWO"
  proof("b")
  vim.api.nvim_set_current_win(first)
  other()
  hljod.detach(a)
  back(a)
  MiniTest.expect.equality(winbar(), "ONE")
end

T["a winbar taken at a switch is not used after it"] = function()
  other()
  vim.wo.winbar = "OLD"
  vim.cmd("enew")
  -- The switch is over once the event loop has run.
  vim.wait(20)
  vim.wo.winbar = "NEW"
  vim.api.nvim_buf_set_name(0, dir .. "/a_proof.txt")
  hljod.attach()
  hljod.detach()
  MiniTest.expect.equality(winbar(), "NEW")
end

for label, update in pairs({ [""] = false, [", and the status line written again"] = true }) do
  T["a winbar set over the status line stays at detach" .. label] = function()
    other()
    vim.wo.winbar = "OLD"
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

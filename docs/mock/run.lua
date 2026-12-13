-- Runnable Neovide layout mock for hljod.nvim.
-- Copies the bundled speech fixture to a temp dir, opens the editor
-- waveform layout on the korr file, plays from the start and, after a
-- short pause, switches to loop mode so the cursor lands on the heard
-- line and the diff overlay shows the machine original (mini.diff).
-- No real recordings are used.
--
-- Start it from the repository root, inside Neovide:
--   :luafile docs/mock/run.lua
-- or from a terminal:
--   nvim -l docs/mock/run.lua
--
-- It copies the committed speech fixture from tests/fixtures/samtal/
-- (synthetic macOS `say` speech with two voices plus its real machine
-- transcript; see that directory's meta.yaml -- no real recordings)
-- into ./.tmp/mock/, opens the editor waveform layout on the
-- plugin's own code with the machine transcript as the korr file,
-- starts playback, and engages loop mode (with the mini.diff overlay)
-- a few seconds in so the whole layout can be seen at work. Correct
-- the machine errors yourself in the mock; each run resets the copy.
--
-- Smoke check (headless, exits by itself, prints MOCK_CHECK_OK):
--   HLJOD_MOCK_CHECK=1 nvim --headless -u NONE -c "luafile docs/mock/run.lua"

local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(source, ":p:h:h:h")
vim.opt.runtimepath:prepend(root)

local mini_candidates = {}
if vim.env.HLJOD_MINI_NVIM and vim.env.HLJOD_MINI_NVIM ~= "" then
  mini_candidates[#mini_candidates + 1] = vim.env.HLJOD_MINI_NVIM
end
mini_candidates[#mini_candidates + 1] = root .. "/deps/mini.nvim"
mini_candidates[#mini_candidates + 1] = vim.fn.stdpath("data") .. "/lazy/mini.nvim"
for _, candidate in ipairs(mini_candidates) do
  if vim.fn.isdirectory(candidate) == 1 then
    vim.opt.runtimepath:append(candidate)
    break
  end
end
pcall(function()
  local mini_diff = require("mini.diff")
  mini_diff.setup({ source = mini_diff.gen_source.none() })
end)

local fixture_dir = root .. "/.tmp/mock"
vim.fn.mkdir(fixture_dir, "p")
local fixture_src = root .. "/tests/fixtures/samtal"
local korr_path = fixture_dir .. "/samtal_korr.txt"
for _, name in ipairs({ "samtal.mp3", "samtal_korr.txt", "samtal.srt" }) do
  local ok = os.execute(
    "cp " .. vim.fn.shellescape(fixture_src .. "/" .. name) .. " " .. vim.fn.shellescape(fixture_dir .. "/" .. name)
  )
  if not ok or vim.fn.filereadable(fixture_dir .. "/" .. name) ~= 1 then
    error("hljod mock: could not copy fixture file " .. name .. " from " .. fixture_src)
  end
end

local check_mode = vim.env.HLJOD_MOCK_CHECK == "1"
local silent = check_mode or vim.env.HLJOD_MOCK_SILENT == "1"

if check_mode then
  -- Delayed-mpv wrapper: sleep 2 s before exec'ing the real mpv, so the
  -- check exercises the connecting state (and would have caught the
  -- nil-ipc crash in play_from_start that headless runs hid).
  local real_mpv = vim.fn.exepath("mpv")
  if real_mpv ~= "" then
    local bin_dir = fixture_dir .. "/bin-delay"
    vim.fn.mkdir(bin_dir, "p")
    vim.fn.writefile({ "#!/bin/sh", "sleep 2", "exec " .. real_mpv .. ' "$@"' }, bin_dir .. "/mpv")
    os.execute("chmod +x " .. vim.fn.shellescape(bin_dir .. "/mpv"))
    vim.env.PATH = bin_dir .. ":" .. vim.env.PATH
  end
end

local hljod = require("hljod")
hljod.setup({
  window = false,
  waveform_editor = true,
  mpv_args_extra = silent and { "--ao=null", "--vo=null" } or {},
})

vim.cmd.edit(vim.fn.fnameescape(korr_path))
local bufnr = vim.api.nvim_get_current_buf()

local prefix = require("hljod.config").current.keys_prefix
local help = {
  "hljod mock: playing now; loop mode (with mini.diff overlay) starts in a few seconds.",
  "Then try the keys: pause/play, seek ±3 s, loop toggle, shift loop, follow toggle.",
  string.format("Keys: prefix %s then <Space> pause, h/l ±3 s, b loop, j/k shift, f follow, . help.", prefix),
  string.format("The winbar shows mode, speed and a short reminder; %s. opens the full key help.", prefix),
  "Exit with :HljodDetach (or :HljodStop) then :qa!",
}

local function notify_help()
  for _, line in ipairs(help) do
    vim.notify(line, vim.log.levels.INFO, { title = "hljod mock" })
  end
end

if check_mode then
  local session = nil
  local started = hljod.start(bufnr)
  -- Issue play_from_start immediately, while still connecting (the
  -- delayed wrapper guarantees this window): on the pre-fix code this
  -- raised "attempt to index field 'ipc'"; now it queues.
  local early = { called = false, err = "__pending__" }
  local early_ok, early_err = pcall(function()
    hljod.play_from_start(bufnr, function(err)
      early.called = true
      early.err = err
    end)
  end)
  if not early_ok then
    print("MOCK_CHECK_FAIL play_from_start while connecting raised: " .. tostring(early_err))
    vim.cmd("cquit 1")
    return
  end
  local connected = vim.wait(10000, function()
    session = hljod.get_session(bufnr)
    return started and session ~= nil and session.ipc ~= nil and session.ipc.connected and session.peaks ~= nil
  end, 50)
  if not connected then
    print("MOCK_CHECK_FAIL did not connect/compute peaks")
    vim.cmd("cquit 1")
    return
  end
  local early_done = vim.wait(8000, function()
    return early.called
  end, 50)
  if not early_done or early.err ~= nil then
    print("MOCK_CHECK_FAIL queued play_from_start err=" .. tostring(early.err))
    vim.cmd("cquit 1")
    return
  end
  local playing = vim.wait(8000, function()
    return session.last_time_pos ~= nil and session.last_time_pos >= 2
  end, 50)
  local loop_done = false
  hljod.toggle_loop(bufnr, function()
    loop_done = true
  end)
  local loop_ok = vim.wait(8000, function()
    return loop_done and session.loop_on
  end, 50)
  local overlay = false
  local mini_diff = package.loaded["mini.diff"]
  if mini_diff then
    local ok, data = pcall(mini_diff.get_buf_data, bufnr)
    overlay = ok and data ~= nil and data.overlay == true
  end
  local wave_first = ""
  if session.wave_buf and vim.api.nvim_buf_is_valid(session.wave_buf) then
    wave_first = vim.api.nvim_buf_get_lines(session.wave_buf, 0, 1, false)[1] or ""
  end
  local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
  print(
    string.format(
      "MOCK_CHECK playing=%s loop=%s overlay=%s cursor_line=%d peaks=%d wave_len=%d wave_head=%s",
      tostring(playing),
      tostring(loop_ok),
      tostring(overlay),
      cursor_line,
      session.peaks and #session.peaks or 0,
      #wave_first,
      wave_first:sub(1, 40)
    )
  )
  hljod.detach(bufnr)
  vim.wait(5000, function()
    return session.proc_dead
  end, 50)
  if playing and loop_ok and overlay and #session.peaks > 0 then
    print("MOCK_CHECK_OK")
    vim.cmd("qa!")
  else
    print("MOCK_CHECK_FAIL")
    vim.cmd("cquit 1")
  end
  return
end

hljod.start(bufnr)
hljod.play_from_start(bufnr)
vim.defer_fn(notify_help, 800)
vim.defer_fn(function()
  hljod.toggle_loop(bufnr)
end, 4000)

local argv = vim.v.argv or {}
local launched_with_dash_l = false
for _, value in ipairs(argv) do
  if value == "-l" then
    launched_with_dash_l = true
  end
end
if launched_with_dash_l then
  vim.wait(10 * 60 * 1000, function()
    return false
  end, 1000)
end

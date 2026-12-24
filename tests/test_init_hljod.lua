-- :HljodInit with hljod_command set: the new file comes from hljod (with its pauses), a failed command
-- creates nothing and says why, and the compare overlay takes the reference that matches the file.
local config = require("hljod.config")
local diff = require("hljod.diff")
local hljod = require("hljod")
local parser = require("hljod.parser")
local player = require("hljod.player")
local helpers = dofile("tests/helpers.lua")

local FIXTURE = "tests/fixtures/samtal/"
-- What hljod (fe53bd7) prints for samtal_raw.json: the JSON's times, which samtal.srt is 0.09 s ahead of.
--   transcript2pandoc.py samtal_raw.json --write-proof - > samtal_hljod.txt
local HLJOD = vim.fn.readfile(FIXTURE .. "samtal_hljod.txt")

local captured
local orig_notify = vim.notify

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      captured = {}
      vim.notify = function(msg, level)
        captured[#captured + 1] = { msg = msg, level = level }
      end
      config.setup({ waveform_editor = false })
    end,
    post_case = function()
      vim.notify = orig_notify
      config.setup({ waveform_editor = false })
    end,
  },
})

local function messages()
  local out = {}
  for _, entry in ipairs(captured) do
    out[#out + 1] = entry.msg
  end
  return table.concat(out, "\n")
end

local function copy_fixture(dir, names)
  for _, name in ipairs(names) do
    vim.fn.writefile(vim.fn.readfile(FIXTURE .. name, "b"), dir .. "/" .. name, "b")
  end
end

--- The fixture's proofreading lines with a pause (two dots) after the first word of every other line.
local function with_pauses(lines)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = i % 2 == 0 and (line:gsub("^(%[[^%]]+%] [^:]*: %S+) ", "%1.. ", 1)) or line
  end
  return out
end

--- A command that records the arguments it got in <canned>.args and prints the canned file.
local function printing(canned)
  return { "sh", "-c", 'printf "%s\\n" "$@" > "$0.args"; cat "$0"', canned }
end

local function init_and_wait(target, opts)
  local result
  opts = opts or {}
  opts.on_done = function(path, status)
    result = { path = path, status = status }
  end
  local path, status = hljod.init(target, opts)
  if status ~= "pending" then
    return path, status
  end
  helpers.wait_until(function()
    return result ~= nil
  end, "HljodInit to finish")
  return result.path, result.status
end

local function setup_clip(name, canned_lines)
  local dir = helpers.fixture_dir(name)
  copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
  local canned = dir .. "/canned.txt"
  vim.fn.writefile(canned_lines or HLJOD, canned)
  return dir, canned
end

T["init writes what hljod printed, with its pauses, and gives it the JSON and --write-proof -"] = function()
  local dir, canned = setup_clip("hc-ok")
  config.setup({ waveform_editor = false, hljod_command = printing(canned) })
  local path, status = init_and_wait(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.fn.fnamemodify(path, ":t"), "samtal_proof.txt")
  MiniTest.expect.equality(vim.fn.readfile(path, "b"), vim.fn.readfile(canned, "b"))
  MiniTest.expect.equality(
    vim.fn.readfile(canned .. ".args"),
    { vim.fn.resolve(dir .. "/samtal_raw.json"), "--write-proof", "-" }
  )
  MiniTest.expect.equality(messages():find("with hljod's pauses", 1, true) ~= nil, true)
end

T["init does not wait for the command"] = function()
  local dir, canned = setup_clip("hc-slow")
  config.setup({
    waveform_editor = false,
    hljod_command = { "sh", "-c", 'sleep 1; cat "$0"', canned },
  })
  local started = vim.uv.hrtime()
  local path, status = hljod.init(dir .. "/samtal.srt")
  local took_ms = (vim.uv.hrtime() - started) / 1e6
  MiniTest.expect.equality(status, "pending")
  MiniTest.expect.equality(path, nil)
  MiniTest.expect.equality(took_ms < 300, true)
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
  helpers.wait_until(function()
    return vim.fn.filereadable(dir .. "/samtal_proof.txt") == 1
  end, "the file")
end

T["a second init for the same file while one runs does not start another"] = function()
  local dir, canned = setup_clip("hc-twice")
  config.setup({
    waveform_editor = false,
    hljod_command = { "sh", "-c", 'echo run >> "$0.runs"; sleep 1; cat "$0"', canned },
  })
  local _, first = hljod.init(dir .. "/samtal.srt")
  local _, second = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(first, "pending")
  MiniTest.expect.equality(second, "pending")
  helpers.wait_until(function()
    return vim.fn.filereadable(dir .. "/samtal_proof.txt") == 1
  end, "the file")
  MiniTest.expect.equality(vim.fn.readfile(canned .. ".runs"), { "run" })
  MiniTest.expect.equality(messages():find("already being made", 1, true) ~= nil, true)
end

T["without hljod_command the file is the plugin's own, as before"] = function()
  local dir = helpers.fixture_dir("hc-none")
  copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
  local path, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  local expected =
    parser.json_to_proof_lines(vim.json.decode(table.concat(vim.fn.readfile(FIXTURE .. "samtal_raw.json"), "\n")))
  MiniTest.expect.equality(vim.fn.readfile(path), expected)
end

T["a clip with only an srt does not run the command"] = function()
  local dir, canned = setup_clip("hc-srt")
  vim.fn.delete(dir .. "/samtal_raw.json")
  config.setup({ waveform_editor = false, hljod_command = printing(canned) })
  local path, status = init_and_wait(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(
    vim.fn.readfile(path),
    parser.srt_to_proof_lines(table.concat(vim.fn.readfile(FIXTURE .. "samtal.srt"), "\n"))
  )
  MiniTest.expect.equality(vim.fn.filereadable(canned .. ".args"), 0)
end

T["a JSON the plugin cannot read does not run the command"] = function()
  local dir, canned = setup_clip("hc-badjson")
  vim.fn.writefile({ "not json" }, dir .. "/samtal_raw.json")
  config.setup({ waveform_editor = false, hljod_command = printing(canned) })
  local _, status = init_and_wait(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.fn.filereadable(canned .. ".args"), 0)
  MiniTest.expect.equality(#vim.fn.readfile(dir .. "/samtal_proof.txt"), 19)
end

T["a bang writes the file without pauses and does not run the command"] = function()
  local dir, canned = setup_clip("hc-plain")
  config.setup({ waveform_editor = false, hljod_command = printing(canned) })
  local path, status = hljod.init(dir .. "/samtal.srt", { plain = true })
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.fn.readfile(path)[1], "[00:00.09] SPEAKER_01: Välkommen hit!")
  MiniTest.expect.equality(vim.fn.filereadable(canned .. ".args"), 0)
end

T["an existing file is left alone and the command is not run"] = function()
  local dir, canned = setup_clip("hc-exists")
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: mine" }, dir .. "/samtal_proof.txt")
  config.setup({ waveform_editor = false, hljod_command = printing(canned) })
  local _, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "exists")
  MiniTest.expect.equality(vim.fn.readfile(dir .. "/samtal_proof.txt"), { "[00:00.00] SPEAKER_00: mine" })
  MiniTest.expect.equality(vim.fn.filereadable(canned .. ".args"), 0)
end

T["a file that appears while the command runs is not overwritten"] = function()
  local dir, canned = setup_clip("hc-race")
  config.setup({
    waveform_editor = false,
    hljod_command = { "sh", "-c", 'sleep 1; cat "$0"', canned },
  })
  local _, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "pending")
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: mine" }, dir .. "/samtal_proof.txt")
  helpers.wait_until(function()
    return messages():find("not overwritten", 1, true) ~= nil
  end, "the notice")
  MiniTest.expect.equality(vim.fn.readfile(dir .. "/samtal_proof.txt"), { "[00:00.00] SPEAKER_00: mine" })
end

-- One limit and one message on every Neovim, whatever the command does with its pipes and signals.
local HANGS = {
  { name = "a child that holds the pipes", script = "sleep 5; true" },
  { name = "SIGTERM ignored", script = "trap '' TERM; sleep 5; true" },
  { name = "SIGTERM answered with exit 0", script = "trap 'exit 0' TERM; while :; do sleep 0.1; done" },
}

for _, case in ipairs(HANGS) do
  T["the limit holds for a command with " .. case.name] = function()
    local dir = helpers.fixture_dir("hc-hang")
    copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
    local pidfile = dir .. "/pid"
    config.setup({
      waveform_editor = false,
      hljod_command = { "sh", "-c", 'echo $$ > "$0"; ' .. case.script, pidfile },
      hljod_timeout = 1,
    })
    local started = vim.uv.hrtime()
    local path, status = init_and_wait(dir .. "/samtal.srt")
    MiniTest.expect.equality((vim.uv.hrtime() - started) / 1e9 < 2.5, true)
    MiniTest.expect.equality(path, nil)
    MiniTest.expect.equality(status, "error")
    MiniTest.expect.equality(messages():find("gave no answer within 1 s", 1, true) ~= nil, true)
    local pid = tonumber(vim.fn.readfile(pidfile)[1])
    helpers.wait_until(function()
      return vim.uv.kill(pid, 0) ~= 0
    end, "the command to be killed", 1000)
    MiniTest.expect.equality(#captured, 1)
  end
end

for _, case in ipairs({ { name = "output", script = 'cat "$0"' }, { name = "a failure", script = "exit 3" } }) do
  T["a bang passes a pending run, whose late " .. case.name .. " leaves the file alone"] = function()
    local dir, canned = setup_clip("hc-bang")
    config.setup({ waveform_editor = false, hljod_command = { "sh", "-c", "sleep 1; " .. case.script, canned } })
    local done
    local _, first = hljod.init(dir .. "/samtal.srt", {
      on_done = function(_, status)
        done = status
      end,
    })
    MiniTest.expect.equality(first, "pending")
    local _, status = hljod.init(dir .. "/samtal.srt", { plain = true })
    MiniTest.expect.equality(status, "created")
    local plain = vim.fn.readfile(dir .. "/samtal_proof.txt")
    helpers.wait_until(function()
      return done ~= nil
    end, "the late answer")
    MiniTest.expect.equality(done, "exists")
    MiniTest.expect.equality(vim.fn.readfile(dir .. "/samtal_proof.txt"), plain)
    MiniTest.expect.equality(captured[#captured].msg:find("not overwritten", 1, true) ~= nil, true)
  end
end

local FAILS = {
  {
    name = "command not found",
    command = { "hljod-no-such-command-here" },
    reason = "hljod-no-such-command-here",
  },
  {
    name = "exit code",
    command = { "sh", "-c", "echo first >&2; echo Korrfilsfel: boom >&2; exit 3" },
    reason = "Korrfilsfel: boom",
    code = "3",
  },
  { name = "nothing on stdout", command = { "sh", "-c", "exit 0" }, reason = "nothing" },
  {
    name = "killed by a signal after some output",
    command = { "sh", "-c", "echo '[00:01.00] SPEAKER_00: one.. two'; kill -9 $$" },
    reason = "was killed by signal 9",
  },
  {
    name = "output that is not a proofreading file",
    command = { "sh", "-c", "echo '{\"segments\": []}'" },
    reason = "not a proofreading file",
  },
  {
    name = "a limit in time",
    command = { "sh", "-c", "sleep 5" },
    timeout = 0.3,
    reason = "within 0.3 s",
  },
}

for _, case in ipairs(FAILS) do
  T["a failing command (" .. case.name .. ") creates nothing and says why"] = function()
    local dir = helpers.fixture_dir("hc-fail")
    copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
    config.setup({ waveform_editor = false, hljod_command = case.command, hljod_timeout = case.timeout })
    local path, status = init_and_wait(dir .. "/samtal.srt")
    MiniTest.expect.equality(path, nil)
    MiniTest.expect.equality(status, "error")
    MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
    local text = messages()
    MiniTest.expect.equality(text:find(case.reason, 1, true) ~= nil, true)
    if case.code then
      MiniTest.expect.equality(text:find("code " .. case.code, 1, true) ~= nil, true)
      MiniTest.expect.equality(text:find("first", 1, true), nil)
    end
    MiniTest.expect.equality(text:find(":HljodInit!", 1, true) ~= nil, true)
    MiniTest.expect.equality(captured[#captured].level, vim.log.levels.ERROR)
    -- Nothing half-made stays to block a retry.
    MiniTest.expect.equality(vim.fn.glob(dir .. "/*_proof*"), "")
  end
end

T["hljod_command must be a list of strings"] = function()
  for _, bad in ipairs({ "python3 x.py", {}, { "ok", 3 }, { "" } }) do
    local ok = pcall(config.setup, { hljod_command = bad })
    MiniTest.expect.equality(ok, false)
  end
  MiniTest.expect.equality(pcall(config.setup, { hljod_command = { "python3", "x.py" } }), true)
  MiniTest.expect.equality(pcall(config.setup, { hljod_timeout = 0 }), false)
end

-- The compare overlay.

local function edit_words(lines, share)
  local out = {}
  for i, line in ipairs(lines) do
    out[i] = (i / #lines) <= share and (line:gsub("(%S+)$", "ändrat")) or line
  end
  return out
end

local function changed_lines(lines, ref)
  local hunks =
    ---@diagnostic disable-next-line: deprecated -- vim.text.diff is newer than what runs the tests
    vim.diff(table.concat(ref, "\n") .. "\n", table.concat(lines, "\n") .. "\n", { result_type = "indices" }) --[[@as integer[][] ]]
  local changed = 0
  for _, h in ipairs(hunks) do
    changed = changed + math.max(h[2], h[4])
  end
  return changed
end

local function session_for(lines, pause_ref, srt)
  return {
    original_srt = srt or FIXTURE .. "samtal.srt",
    bufnr = 1,
    lines = lines,
    pause_ref = pause_ref,
  }
end

local PLAIN = vim.fn.readfile(FIXTURE .. "samtal_proof.txt")
local PAUSES = with_pauses(HLJOD)

--- An srt with the JSON's own times, as diarisera writes it beside the JSON.
local function aligned_srt()
  local data = vim.json.decode(table.concat(vim.fn.readfile(FIXTURE .. "samtal_raw.json"), "\n"))
  local function stamp(t)
    local ms = math.floor(t * 1000 + 0.5)
    return string.format("00:%02d:%02d,%03d", math.floor(ms / 60000), math.floor(ms / 1000) % 60, ms % 1000)
  end
  local out = {}
  for i, segment in ipairs(data.segments) do
    local text = "[" .. segment.speaker .. "]: " .. vim.trim(segment.text)
    vim.list_extend(out, { tostring(i), stamp(segment.start) .. " --> " .. stamp(segment["end"]), text, "" })
  end
  local path = helpers.fixture_dir("hc-aligned") .. "/samtal.srt"
  vim.fn.writefile(out, path)
  return path
end

for _, alignment in ipairs({ "srt 0.09 s earlier", "srt with the JSON's times" }) do
  local srt = alignment == "srt 0.09 s earlier" and FIXTURE .. "samtal.srt" or nil
  T["an unedited file from hljod shows no change (" .. alignment .. ")"] = function()
    srt = srt or aligned_srt()
    local ref = diff.ref_lines(session_for(HLJOD, HLJOD, srt), 1)
    MiniTest.expect.equality(#HLJOD, 19)
    MiniTest.expect.equality(changed_lines(HLJOD, ref), 0)
  end

  T["a file made from the srt is compared with the srt (" .. alignment .. ")"] = function()
    srt = srt or aligned_srt()
    local made = parser.srt_to_proof_lines(table.concat(vim.fn.readfile(srt), "\n"))
    for _, lines in ipairs({ made, edit_words(made, 0.5), edit_words(made, 1) }) do
      local now = diff.ref_lines(session_for(lines, nil, srt), 1)
      MiniTest.expect.equality(diff.ref_lines(session_for(lines, HLJOD, srt), 1), now)
    end
  end
end

T["a file with pauses is compared with the lines with pauses"] = function()
  local ref = diff.ref_lines(session_for(PAUSES, PAUSES), 1)
  MiniTest.expect.equality(changed_lines(PAUSES, ref), 0)
end

T["a file without pauses gets the overlay it has now, with the pauses fetched"] = function()
  local now = diff.ref_lines(session_for(PLAIN), 1)
  MiniTest.expect.equality(diff.ref_lines(session_for(PLAIN, PAUSES), 1), now)
  MiniTest.expect.equality(changed_lines(PLAIN, now), 0)
end

T["the reference is chosen by the lines that can tell the two apart"] = function()
  local cells = {}
  for _, kind in ipairs({ { "pauses", PAUSES }, { "plain", PLAIN } }) do
    for _, share in ipairs({ 0, 0.1, 0.5, 0.9 }) do
      cells[#cells + 1] = { kind = kind[1], share = share, lines = edit_words(kind[2], share) }
    end
  end
  for _, cell in ipairs(cells) do
    local now = diff.ref_lines(session_for(cell.lines), 1)
    local got = diff.ref_lines(session_for(cell.lines, PAUSES), 1)
    if cell.kind == "plain" then
      MiniTest.expect.equality(got, now)
    elseif cell.share <= 0.5 then
      -- A file with pauses is compared with the pauses: fewer lines show as changed than against the srt.
      MiniTest.expect.equality(changed_lines(cell.lines, got) < changed_lines(cell.lines, now), true)
    end
  end
end

T["with every line edited, the pauses the file still has choose the reference"] = function()
  local lines = edit_words(PAUSES, 1)
  local ref = diff.ref_lines(session_for(lines, PAUSES), 1)
  -- Only the edited word of each line differs: no pause shows as a change.
  for i, line in ipairs(ref) do
    MiniTest.expect.equality(line:gsub("%S+$", ""), (lines[i]:gsub("%S+$", "")))
  end
end

T["a line that only lost its pauses does not outvote the pauses that are left"] = function()
  local srt = aligned_srt()
  local lines = edit_words(PAUSES, 1)
  lines[2] = parser.srt_to_proof_lines(table.concat(vim.fn.readfile(srt), "\n"))[2]
  local ref = diff.ref_lines(session_for(lines, PAUSES, srt), 1)
  MiniTest.expect.equality(ref[4]:find("..", 1, true) ~= nil, true)
end

T["one pause typed where hljod has one does not take a file from the srt"] = function()
  local srt = aligned_srt()
  local lines = parser.srt_to_proof_lines(table.concat(vim.fn.readfile(srt), "\n"))
  lines[2] = PAUSES[2]
  lines = edit_words(lines, 1)
  local now = diff.ref_lines(session_for(lines, nil, srt), 1)
  MiniTest.expect.equality(diff.ref_lines(session_for(lines, PAUSES, srt), 1), now)
end

T["a tie takes the reference the overlay has now"] = function()
  local now = diff.ref_lines(session_for(PLAIN), 1)
  -- A file whose differing lines match neither reference.
  local lines = edit_words(PLAIN, 1)
  MiniTest.expect.equality(diff.ref_lines(session_for(lines, PAUSES), 1), diff.ref_lines(session_for(lines), 1))
  MiniTest.expect.equality(#now > 0, true)
end

T["a failed fetch leaves the overlay as it is"] = function()
  local now = diff.ref_lines(session_for(PAUSES), 1)
  MiniTest.expect.equality(diff.ref_lines(session_for(PAUSES, false), 1), now)
end

T["the lines with pauses are fetched only for a file that has pauses, and once"] = function()
  local dir, canned = setup_clip("hc-ref")
  config.setup({
    waveform_editor = false,
    hljod_command = { "sh", "-c", 'echo run >> "$0.runs"; cat "$0"', canned },
  })
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, dir .. "/samtal_proof.txt")
  local plain = session_for(PLAIN)
  plain.bufnr = buf
  diff.request_pause_ref(plain, buf)
  MiniTest.expect.equality(plain.pause_ref, nil)
  MiniTest.expect.equality(vim.fn.filereadable(canned .. ".runs"), 0)
  local session = session_for(PAUSES)
  session.bufnr = buf
  diff.request_pause_ref(session, buf)
  diff.request_pause_ref(session, buf)
  helpers.wait_until(function()
    return type(session.pause_ref) == "table"
  end, "the lines with pauses")
  MiniTest.expect.equality(session.pause_ref, vim.fn.readfile(canned))
  MiniTest.expect.equality(vim.fn.readfile(canned .. ".runs"), { "run" })
  vim.api.nvim_buf_delete(buf, { force = true })
end

T["a command that is gone leaves the overlay as it is, without a message"] = function()
  local dir = helpers.fixture_dir("hc-gone")
  copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
  config.setup({ waveform_editor = false, hljod_command = { "hljod-no-such-command-here" } })
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, dir .. "/samtal_proof.txt")
  local session = session_for(PAUSES)
  session.bufnr = buf
  diff.request_pause_ref(session, buf)
  helpers.wait_until(function()
    return session.pause_ref == false
  end, "the fetch to give up")
  MiniTest.expect.equality(diff.ref_lines(session, buf), diff.ref_lines(session_for(PAUSES), 1))
  MiniTest.expect.equality(#captured, 0)
  vim.api.nvim_buf_delete(buf, { force = true })
end

T["detach drops the fetched lines, so the next buffer of the session asks again"] = function()
  local dir = setup_clip("hc-detach")
  vim.fn.writefile(PLAIN, dir .. "/samtal_proof.txt")
  vim.fn.writefile({ "" }, dir .. "/samtal.mp3")
  vim.cmd.edit(dir .. "/samtal_proof.txt")
  local buf = vim.api.nvim_get_current_buf()
  local session = hljod.attach(buf, dir .. "/samtal.mp3")
  session.pause_ref = PAUSES
  player.detach_buffer(buf)
  MiniTest.expect.equality(session.pause_ref, nil)
  vim.api.nvim_buf_delete(buf, { force = true })
end

T["the answer of an earlier fetch does not land in a new one"] = function()
  local dir, canned = setup_clip("hc-token")
  -- The first run answers first, with other lines than the second.
  vim.fn.writefile(PLAIN, canned .. ".1")
  config.setup({
    waveform_editor = false,
    hljod_command = {
      "sh",
      "-c",
      'if mkdir "$0.first" 2>/dev/null; then sleep 0.3; cat "$0.1"; else sleep 1; cat "$0"; fi',
      canned,
    },
  })
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, dir .. "/samtal_proof.txt")
  local session = session_for(PAUSES)
  session.bufnr = buf
  diff.request_pause_ref(session, buf)
  helpers.wait_until(function()
    return vim.fn.isdirectory(canned .. ".first") == 1
  end, "the first run")
  -- What detach does.
  session.pause_ref = nil
  diff.request_pause_ref(session, buf)
  helpers.wait_until(function()
    return type(session.pause_ref) == "table"
  end, "the lines with pauses")
  MiniTest.expect.equality(session.pause_ref, HLJOD)
  vim.api.nvim_buf_delete(buf, { force = true })
end

return T

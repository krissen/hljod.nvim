-- :HljodInit: proofreading file from WhisperX JSON / srt, never overwriting.
local parser = require("hljod.parser")
local hljod = require("hljod")
local helpers = dofile("tests/helpers.lua")

local FIXTURE = "tests/fixtures/samtal/"

local function read_json(path)
  local file = assert(io.open(path, "r"))
  local data = vim.json.decode(file:read("*a"))
  file:close()
  return data
end

local function copy_fixture(dir, names)
  for _, name in ipairs(names) do
    vim.fn.writefile(vim.fn.readfile(FIXTURE .. name, "b"), dir .. "/" .. name, "b")
  end
end

local captured
local orig_notify = vim.notify

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      captured = {}
      vim.notify = function(msg, level)
        captured[#captured + 1] = { msg = msg, level = level }
      end
      require("hljod.config").setup({ waveform_editor = false })
    end,
    post_case = function()
      vim.notify = orig_notify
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

T["json_to_proof_lines uses the JSON starts rounded to centiseconds"] = function()
  local data = read_json(FIXTURE .. "samtal_raw.json")
  local lines = parser.json_to_proof_lines(data)
  MiniTest.expect.equality(#lines, #data.segments)
  MiniTest.expect.equality(lines[1], "[00:00.09] SPEAKER_01: Välkommen hit!")
  for i, segment in ipairs(data.segments) do
    local parsed = parser.parse_line(lines[i])
    MiniTest.expect.equality(math.abs(parsed.start - segment.start) <= 0.005 + 1e-9, true)
    MiniTest.expect.equality(parsed.speaker, segment.speaker)
    MiniTest.expect.equality(parsed.text, vim.trim(segment.text))
  end
  MiniTest.expect.equality(#parser.unparsed_lines(lines), 0)
  MiniTest.expect.equality(#parser.parse_lines(lines), #data.segments)
end

T["json_to_proof_lines rounds like the srt path without minute overflow"] = function()
  local lines = parser.json_to_proof_lines({
    segments = { { start = 59.996, text = " hello ", speaker = "SPEAKER_00" } },
  })
  MiniTest.expect.equality(lines, { "[01:00.00] SPEAKER_00: hello" })
end

T["json_to_proof_lines rounds sub-millisecond starts once, to centiseconds"] = function()
  local lines = parser.json_to_proof_lines({
    segments = {
      { start = 1.2346, text = "a", speaker = "SPEAKER_00" },
      { start = 2.0049, text = "b", speaker = "SPEAKER_00" },
      { start = 3.0051, text = "c", speaker = "SPEAKER_00" },
    },
  })
  MiniTest.expect.equality(lines, {
    "[00:01.23] SPEAKER_00: a",
    "[00:02.00] SPEAKER_00: b",
    "[00:03.01] SPEAKER_00: c",
  })
end

T["json_to_proof_lines takes a missing speaker from agreeing words"] = function()
  local lines = parser.json_to_proof_lines({
    segments = {
      { start = 1, text = "one", words = { { speaker = "SPEAKER_02" }, { speaker = "SPEAKER_02" } } },
    },
  })
  MiniTest.expect.equality(lines, { "[00:01.00] SPEAKER_02: one" })
end

T["json_to_proof_lines leaves the label off when the speaker is unknown or mixed"] = function()
  local lines = parser.json_to_proof_lines({
    segments = {
      { start = 1, text = "mixed", words = { { speaker = "SPEAKER_00" }, { speaker = "SPEAKER_01" } } },
      { start = 2, text = "none", words = { { word = "none" } } },
      { start = 3, text = "bare" },
    },
  })
  MiniTest.expect.equality(lines, { "[00:01.00] mixed", "[00:02.00] none", "[00:03.00] bare" })
  MiniTest.expect.equality(#parser.unparsed_lines(lines), 0)
  MiniTest.expect.equality(parser.parse_line(lines[1]).speaker, "")
end

T["json_to_proof_lines skips unusable segments and flattens newlines"] = function()
  local lines = parser.json_to_proof_lines({
    segments = {
      { start = 1, text = "   ", speaker = "SPEAKER_00" },
      { text = "no start", speaker = "SPEAKER_00" },
      { start = 2, text = "two\nlines", speaker = "SPEAKER_00" },
      { start = -1, text = "negative", speaker = "SPEAKER_00" },
      { start = 0 / 0, text = "nan", speaker = "SPEAKER_00" },
    },
  })
  MiniTest.expect.equality(lines, { "[00:02.00] SPEAKER_00: two lines" })
  MiniTest.expect.equality(parser.json_to_proof_lines({}), {})
  MiniTest.expect.equality(parser.json_to_proof_lines("junk"), {})
end

T["init creates the proofreading file from the JSON next to the clip"] = function()
  local dir = helpers.fixture_dir("init-json")
  copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
  local path, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.fn.fnamemodify(path, ":t"), "samtal_proof.txt")
  local lines = vim.fn.readfile(path)
  MiniTest.expect.equality(#lines, 19)
  -- JSON is preferred over the srt: its starts, not the srt's.
  MiniTest.expect.equality(lines[1], "[00:00.09] SPEAKER_01: Välkommen hit!")
  MiniTest.expect.equality(#parser.unparsed_lines(lines), 0)
  MiniTest.expect.equality(messages():find("samtal_raw.json", 1, true) ~= nil, true)
end

T["init accepts <clip>.json as WhisperX writes it"] = function()
  local dir = helpers.fixture_dir("init-plainjson")
  vim.fn.writefile(vim.fn.readfile(FIXTURE .. "samtal_raw.json", "b"), dir .. "/samtal.json", "b")
  local path, status = hljod.init(dir .. "/samtal.json")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.fn.readfile(path)[1], "[00:00.09] SPEAKER_01: Välkommen hit!")
end

T["init prefers <clip>_raw.json over <clip>.json"] = function()
  local dir = helpers.fixture_dir("init-order")
  vim.fn.writefile({ '{"segments":[{"start":1,"text":"plain","speaker":"SPEAKER_00"}]}' }, dir .. "/c.json")
  vim.fn.writefile({ '{"segments":[{"start":2,"text":"raw","speaker":"SPEAKER_00"}]}' }, dir .. "/c_raw.json")
  local path = hljod.init(dir .. "/c.json")
  MiniTest.expect.equality(vim.fn.readfile(path), { "[00:02.00] SPEAKER_00: raw" })
end

T["init falls back to the srt when there is no JSON"] = function()
  local dir = helpers.fixture_dir("init-srt")
  copy_fixture(dir, { "samtal.srt" })
  local path, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  local expected = parser.srt_to_proof_lines(table.concat(vim.fn.readfile(FIXTURE .. "samtal.srt"), "\n"))
  MiniTest.expect.equality(vim.fn.readfile(path), expected)
  MiniTest.expect.equality(vim.fn.readfile(path)[1], "[00:00.00] SPEAKER_01: Välkommen hit!")
end

T["init falls back to the srt when the JSON is unusable"] = function()
  local dir = helpers.fixture_dir("init-badjson")
  copy_fixture(dir, { "samtal.srt" })
  vim.fn.writefile({ "not json" }, dir .. "/samtal_raw.json")
  local path, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(#vim.fn.readfile(path), 19)
  MiniTest.expect.equality(captured[1].level, vim.log.levels.WARN)
end

T["init never overwrites an existing proofreading file"] = function()
  local dir = helpers.fixture_dir("init-exists")
  copy_fixture(dir, { "samtal_raw.json", "samtal.srt" })
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: mine" }, dir .. "/samtal_proof.txt")
  local path, status = hljod.init(dir .. "/samtal.srt")
  MiniTest.expect.equality(status, "exists")
  MiniTest.expect.equality(vim.fn.fnamemodify(path, ":t"), "samtal_proof.txt")
  MiniTest.expect.equality(vim.fn.readfile(dir .. "/samtal_proof.txt"), { "[00:00.00] SPEAKER_00: mine" })
  MiniTest.expect.equality(messages():find("already exists", 1, true) ~= nil, true)
end

T["init reports missing sources and creates nothing"] = function()
  local dir = helpers.fixture_dir("init-none")
  local path, status = hljod.init(dir .. "/ghost.srt")
  MiniTest.expect.equality(path, nil)
  MiniTest.expect.equality(status, "no_source")
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/ghost_proof.txt"), 0)
  MiniTest.expect.equality(captured[1].level, vim.log.levels.ERROR)
end

T["init honours proof_suffix"] = function()
  require("hljod.config").setup({ waveform_editor = false, proof_suffix = "_korr" })
  local dir = helpers.fixture_dir("init-suffix")
  copy_fixture(dir, { "samtal_raw.json" })
  local path = hljod.init(dir .. "/samtal_raw.json")
  MiniTest.expect.equality(vim.fn.fnamemodify(path, ":t"), "samtal_korr.txt")
end

T["init without argument uses the current buffer and reloads an empty one"] = function()
  local dir = helpers.fixture_dir("init-buffer")
  copy_fixture(dir, { "samtal_raw.json" })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  local bufnr = vim.api.nvim_get_current_buf()
  MiniTest.expect.equality(vim.api.nvim_buf_line_count(bufnr), 1)
  local _, status = hljod.init()
  MiniTest.expect.equality(status, "created")
  MiniTest.expect.equality(vim.api.nvim_buf_line_count(bufnr) >= 19, true)
  MiniTest.expect.equality(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1], "[00:00.09] SPEAKER_01: Välkommen hit!")
  vim.cmd("bwipeout!")
end

T["attach on an srt without a proofreading file hints at :HljodInit"] = function()
  local dir = helpers.fixture_dir("init-hint-srt")
  copy_fixture(dir, { "samtal.srt", "samtal_raw.json" })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal.srt"))
  local session = hljod.attach()
  MiniTest.expect.equality(session, nil)
  MiniTest.expect.equality(messages():find(":HljodInit", 1, true) ~= nil, true)
  MiniTest.expect.equality(messages():find("samtal_proof.txt", 1, true) ~= nil, true)
  -- A hint is not a creation.
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
  vim.cmd("bwipeout!")
end

T["attach hints for a missing proofreading buffer file but does not create it"] = function()
  local dir = helpers.fixture_dir("init-hint-proof")
  copy_fixture(dir, { "samtal.srt" })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  hljod.attach()
  MiniTest.expect.equality(messages():find(":HljodInit", 1, true) ~= nil, true)
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
  vim.cmd("bwipeout!")
end

T["no hint when the proofreading file exists"] = function()
  local dir = helpers.fixture_dir("init-nohint")
  copy_fixture(dir, { "samtal.srt", "samtal_proof.txt" })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  hljod.attach()
  MiniTest.expect.equality(messages():find(":HljodInit", 1, true), nil)
  vim.cmd("bwipeout!")
end

T["no hint for a proofreading buffer that is not named after the clip suffix"] = function()
  local dir = helpers.fixture_dir("init-nohint-txt")
  copy_fixture(dir, { "samtal.srt" })
  vim.fn.writefile({ "[00:00.00] SPEAKER_00: mine" }, dir .. "/samtal.txt")
  require("hljod.config").setup({ waveform_editor = false, files = { "*.txt" } })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal.txt"))
  hljod.attach()
  MiniTest.expect.equality(messages():find(":HljodInit", 1, true), nil)
  vim.cmd("bwipeout!")
end

T["init rebuilds the segment table of an attached buffer it reloads"] = function()
  local dir = helpers.fixture_dir("init-rebuild")
  copy_fixture(dir, { "samtal_raw.json", "samtal.mp3" })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  local bufnr = vim.api.nvim_get_current_buf()
  local session = hljod.attach(bufnr)
  MiniTest.expect.equality(session ~= nil, true)
  MiniTest.expect.equality(#session.segments, 0)
  local _, status = hljod.init()
  MiniTest.expect.equality(status, "created")
  local lines = vim.api.nvim_buf_line_count(bufnr)
  MiniTest.expect.equality(lines, 19)
  MiniTest.expect.equality(#session.segments, lines)
  local entry = parser.line_for_time(session.time_table, 6)
  MiniTest.expect.equality(entry ~= nil and entry.lnum >= 1, true)
  vim.cmd("bwipeout!")
end

T["automatic attach hints once per buffer, explicit attach every time"] = function()
  local dir = helpers.fixture_dir("init-hint-once")
  copy_fixture(dir, { "samtal.srt" })
  require("hljod").setup({ waveform_editor = false })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  local count = function()
    local n = 0
    for _, entry in ipairs(captured) do
      if entry.msg:find(":HljodInit", 1, true) then
        n = n + 1
      end
    end
    return n
  end
  vim.cmd("doautocmd BufEnter")
  vim.cmd("doautocmd BufEnter")
  MiniTest.expect.equality(count(), 1)
  vim.cmd("HljodAttach")
  MiniTest.expect.equality(count(), 2)
  vim.cmd("bwipeout!")
end

--- How often the hint comes when `name` of a clip with `files` is opened, twice.
local function hints(files, name)
  local dir = helpers.fixture_dir("init-hint-open")
  copy_fixture(dir, files)
  if name == "samtal_proof.srt" then
    vim.fn.writefile(vim.fn.readfile(FIXTURE .. "samtal.srt", "b"), dir .. "/" .. name, "b")
  end
  require("hljod").setup({ waveform_editor = false })
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/" .. name))
  vim.cmd("enew")
  vim.cmd("edit " .. vim.fn.fnameescape(dir .. "/" .. name))
  local found = select(2, messages():gsub(":HljodInit", ""))
  MiniTest.expect.equality(vim.b.hljod_audio_key, nil)
  vim.cmd("bwipeout!")
  return found
end

T["opening an srt with its recording hints once, without attaching"] = function()
  MiniTest.expect.equality(hints({ "samtal.srt", "samtal.mp3" }, "samtal.srt"), 1)
end

T["opening an srt without a recording gives no hint"] = function()
  MiniTest.expect.equality(hints({ "samtal.srt" }, "samtal.srt"), 0)
end

T["opening an srt whose proofreading file exists gives no hint"] = function()
  MiniTest.expect.equality(hints({ "samtal.srt", "samtal.mp3", "samtal_proof.txt" }, "samtal.srt"), 0)
end

T["opening the revised srt gives no hint"] = function()
  MiniTest.expect.equality(hints({ "samtal.srt", "samtal.mp3" }, "samtal_proof.srt"), 0)
end

T["init reports a failed write, leaves no file and a retry succeeds"] = function()
  local dir = helpers.fixture_dir("init-writefail")
  copy_fixture(dir, { "samtal_raw.json" })
  local uv = vim.uv or vim.loop
  local orig_write = uv.fs_write
  uv.fs_write = function()
    ---@diagnostic disable-next-line: redundant-return-value -- Neovim 0.12 types one value, libuv returns the error too
    return nil, "ENOSPC: no space left on device"
  end
  local ok, path, status = pcall(hljod.init, dir .. "/samtal_raw.json")
  uv.fs_write = orig_write
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(path, nil)
  MiniTest.expect.equality(status, "error")
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
  MiniTest.expect.equality(captured[#captured].level, vim.log.levels.ERROR)
  local _, retry = hljod.init(dir .. "/samtal_raw.json")
  MiniTest.expect.equality(retry, "created")
  MiniTest.expect.equality(#vim.fn.readfile(dir .. "/samtal_proof.txt"), 19)
end

T["init reports a failed close as failure too"] = function()
  local dir = helpers.fixture_dir("init-closefail")
  copy_fixture(dir, { "samtal_raw.json" })
  local uv = vim.uv or vim.loop
  local orig_close = uv.fs_close
  uv.fs_close = function(fd)
    orig_close(fd)
    ---@diagnostic disable-next-line: redundant-return-value -- Neovim 0.12 types one value, libuv returns the error too
    return nil, "EIO: i/o error"
  end
  local ok, path, status = pcall(hljod.init, dir .. "/samtal_raw.json")
  uv.fs_close = orig_close
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(path, nil)
  MiniTest.expect.equality(status, "error")
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
end

T["init reports a short write as failure too"] = function()
  local dir = helpers.fixture_dir("init-shortwrite")
  copy_fixture(dir, { "samtal_raw.json" })
  local uv = vim.uv or vim.loop
  local orig_write = uv.fs_write
  uv.fs_write = function(fd, data)
    return orig_write(fd, (data --[[@as string]]):sub(1, 5)) --[[@as any]]
  end
  local _, status = hljod.init(dir .. "/samtal_raw.json")
  uv.fs_write = orig_write
  MiniTest.expect.equality(status, "error")
  MiniTest.expect.equality(vim.fn.filereadable(dir .. "/samtal_proof.txt"), 0)
end

-- Round trip matrix: source (json, srt) x (labeled, unlabeled) x (text with ": ", without).
local TEXTS = { plain = "She went home", colon = "She said: yes, really" }

local function line_from(source, speaker, text)
  if source == "json" then
    return parser.json_to_proof_lines({ segments = { { start = 12.34, text = text, speaker = speaker } } })[1]
  end
  local label = speaker and ("[" .. speaker .. "]: ") or ""
  return parser.srt_to_proof_lines("1\n00:00:12,340 --> 00:00:14,000\n" .. label .. text .. "\n")[1]
end

for _, source in ipairs({ "json", "srt" }) do
  for _, labeled in ipairs({ true, false }) do
    for name, text in pairs(TEXTS) do
      -- srt cue text is taken as written: an unlabeled "She said: yes" is a named speaker there.
      local skip = source == "srt" and not labeled and name == "colon"
      if not skip then
        T[string.format("proof line round trips: %s, %s, %s text", source, labeled and "labeled" or "unlabeled", name)] = function()
          local speaker = labeled and "SPEAKER_03" or nil
          local line = line_from(source, speaker, text)
          local parsed = parser.parse_line(line)
          MiniTest.expect.equality(parsed.speaker, speaker or "")
          MiniTest.expect.equality(parsed.text, text)
          MiniTest.expect.equality(parsed.start, 12.34)
          MiniTest.expect.equality(#parser.unparsed_lines({ line }), 0)
          if not labeled then
            local segment = parser.parse_lines({ line })[1]
            MiniTest.expect.equality(parser.cue_text(segment), text)
          end
        end
      end
    end
  end
end

T["srt cues are taken as written (no explicit empty label)"] = function()
  MiniTest.expect.equality(line_from("srt", nil, "Anna: hi"), "[00:12.34] Anna: hi")
  MiniTest.expect.equality(line_from("srt", nil, "SPEAKER_01: x"), "[00:12.34] SPEAKER_01: x")
  MiniTest.expect.equality(line_from("srt", "SPEAKER_01", "x"), "[00:12.34] SPEAKER_01: x")
end

T["unlabeled JSON text with a colon gets an explicit empty label, plain text does not"] = function()
  MiniTest.expect.equality(line_from("json", nil, TEXTS.colon), "[00:12.34] : She said: yes, really")
  MiniTest.expect.equality(line_from("json", nil, TEXTS.plain), "[00:12.34] She went home")
end

return T

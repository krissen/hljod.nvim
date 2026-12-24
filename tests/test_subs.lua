-- Subtitle generation against a real mpv: the revised srt comes from
-- the proofreading buffer at save time; a saved correction must become visible
-- in mpv's sub-text after sub-reload, with the machine original as the
-- secondary track.

local hljod = require("hljod")
local player = require("hljod.player")
local parser = require("hljod.parser")

local PRISTINE = {
  "[00:00.00] SPEAKER_00: revised segment one",
  "[00:05.00] SPEAKER_01: revised segment two",
  "[00:10.00] SPEAKER_00: revised segment three",
  "[00:15.00] SPEAKER_01: revised segment four",
  "[00:20.00] SPEAKER_00: revised segment five",
  "[00:25.00] SPEAKER_01: revised segment six",
}

---@type string?
local fixture_dir = nil
---@type hljod.Session?
local session = nil
---@type integer?
local bufnr = nil

local function run_system(command)
  local handle = io.popen(command .. " 2>/dev/null")
  if not handle then
    return ""
  end
  local output = handle:read("*a") or ""
  handle:close()
  return output
end

local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until

local function wait_property(session_, name, predicate, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, timeout_ms)
end

local function read_file(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      pcall(function()
        local mini_diff = require("mini.diff")
        mini_diff.setup({ source = mini_diff.gen_source.none() })
      end)
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = helpers.fixture_dir("subs")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local output = run_system(
        "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
          .. vim.fn.shellescape(mp3)
      )
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed: " .. output)
      end
      vim.fn.writefile({
        "1",
        "00:00:00,000 --> 00:00:05,000",
        "SPEAKER_00: ORIGINAL segment one",
        "",
        "2",
        "00:00:05,000 --> 00:00:10,000",
        "SPEAKER_01: ORIGINAL segment two",
        "",
      }, fixture_dir .. "/tone.srt")
    end,
    pre_case = function()
      vim.fn.writefile(PRISTINE, fixture_dir .. "/tone_proof.txt")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        save_warnings = "messages",
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_proof.txt"))
      bufnr = vim.api.nvim_get_current_buf()
      session = nil
      MiniTest.expect.equality(hljod.start(bufnr), true)
      local connected = wait_until(function()
        session = hljod.get_session(bufnr)
        return session ~= nil and session.ipc ~= nil and session.ipc.connected
      end)
      if not connected then
        error("mpv session did not connect")
      end
      helpers.wait_ready(player, session, { pause = true })
      ---@cast session hljod.Session  (the wait above set it)
      wait_until(function()
        return session.sub_ids ~= nil and session.sub_ids.original ~= nil
      end, "original subtitle track selected")
    end,
    post_case = function()
      if session then
        pcall(function()
          player.stop(session)
        end)
        wait_until(function()
          return session.proc_dead
        end, 5000)
      end
      if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.cmd --[[@as function]], "bwipeout! " .. bufnr)
      end
      session = nil
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      helpers.expect_no_mpv(fixture_dir)
      MiniTest.expect.equality(vim.fn.getftype(player.socket_path_for(fixture_dir .. "/tone.mp3")), "")
    end,
  },
})

T["to_srt builds the expected fixture text and rejects non-monotonic times"] = function()
  local text, ok = parser.to_srt(PRISTINE, 30)
  MiniTest.expect.equality(ok, true)
  MiniTest.expect.equality(
    text,
    table.concat({
      "1",
      "00:00:00,000 --> 00:00:05,000",
      "[SPEAKER_00]: revised segment one",
      "",
      "2",
      "00:00:05,000 --> 00:00:10,000",
      "[SPEAKER_01]: revised segment two",
      "",
      "3",
      "00:00:10,000 --> 00:00:15,000",
      "[SPEAKER_00]: revised segment three",
      "",
      "4",
      "00:00:15,000 --> 00:00:20,000",
      "[SPEAKER_01]: revised segment four",
      "",
      "5",
      "00:00:20,000 --> 00:00:25,000",
      "[SPEAKER_00]: revised segment five",
      "",
      "6",
      "00:00:25,000 --> 00:00:30,000",
      "[SPEAKER_01]: revised segment six",
      "",
    }, "\n")
  )
  local change_text, change_ok = parser.to_srt({
    "[00:00.00] SPEAKER_00: Oskar says the budget part.",
    "SPEAKER_01: Ja.",
    "[00:05.00] SPEAKER_01: next segment",
  }, 10)
  MiniTest.expect.equality(change_ok, true)
  MiniTest.expect.equality(
    change_text,
    "1\n00:00:00,000 --> 00:00:05,000\n[SPEAKER_00]: Oskar says the budget part.\n[SPEAKER_01]: Ja.\n\n2\n00:00:05,000 --> 00:00:10,000\n[SPEAKER_01]: next segment\n"
  )
  local bad_lines = {
    "[00:10.00] SPEAKER_00: later first",
    "[00:05.00] SPEAKER_00: earlier second",
  }
  local bad_text, bad_ok = parser.to_srt(bad_lines, 30)
  MiniTest.expect.equality(bad_ok, false)
  MiniTest.expect.equality(bad_text, nil)
end

T["revised srt is generated from the buffer and both tracks are selected"] = function()
  local generated = read_file(fixture_dir .. "/tone_proof.srt")
  MiniTest.expect.equality(generated ~= nil, true)
  MiniTest.expect.equality(generated:find("[SPEAKER_00]: revised segment one", 1, true) ~= nil, true)
  MiniTest.expect.equality(generated:find("00:00:25,000 --> 00:00:30,000", 1, true) ~= nil, true)
  MiniTest.expect.equality(session.sub_ids.revised ~= nil, true)
  MiniTest.expect.equality(session.sub_ids.original ~= nil, true)

  helpers.seek_confirmed(player, session, 2, "seek to first cue")
  MiniTest.expect.equality(
    wait_property(session, "sub-text", function(data)
      return data == "[SPEAKER_00]: revised segment one"
    end),
    true
  )
  MiniTest.expect.equality(
    wait_property(session, "secondary-sub-text", function(data)
      return data == "SPEAKER_00: ORIGINAL segment one"
    end),
    true
  )
end

T["what mpv would take for markup is drawn as it is typed"] = function()
  -- sub-text leaves out every `{...}`, also an escaped one that is drawn (scripts/mpv-subtitles.py
  -- draws them), so it tells the truth of the angle brackets and the backslash only.
  local typed = "Hej <laughs> <b>ja</b> *so* ↑so↑ ja.. \\N nu"
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.00] SPEAKER_00: " .. typed })
  vim.cmd.write()
  helpers.seek_confirmed(player, session, 2, "seek to first cue with signs")
  local shown = wait_property(session, "sub-text", function(data)
    return type(data) == "string" and data:gsub("\226\129\160", "") == "[SPEAKER_00]: " .. typed
  end)
  MiniTest.expect.equality(shown, true)
  MiniTest.expect.equality(
    parser.srt_as_typed("a {soft} {\\b1}b"),
    "a \\{\226\129\160soft} \\{\226\129\160\\\226\129\160b1}b"
  )
  MiniTest.expect.equality(parser.srt_as_typed("a (b) [c] 2 > 1"), "a (b) [c] 2 > 1")
end

T["a saved correction appears in sub-text after sub-reload"] = function()
  helpers.seek_confirmed(player, session, 2, "seek to first cue before edit")
  wait_property(session, "sub-text", function(data)
    return data == "[SPEAKER_00]: revised segment one"
  end)
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.00] SPEAKER_00: revised EDITED word" })
  vim.cmd.write()
  helpers.seek_confirmed(player, session, 2, "seek to first cue after edit")
  MiniTest.expect.equality(
    wait_property(session, "sub-text", function(data)
      return data == "[SPEAKER_00]: revised EDITED word"
    end),
    true
  )
end

T["non-monotonic edit at save leaves the previous revised srt untouched"] = function()
  local before = read_file(fixture_dir .. "/tone_proof.srt")
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "[00:11.00] SPEAKER_01: revised segment two" })
  vim.cmd.write()
  local after = read_file(fixture_dir .. "/tone_proof.srt")
  MiniTest.expect.equality(after, before)
end

T["orphan lines before the first segment warn; continuations are kept (D4+12)"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, {
    "SPEAKER_01: Ja.",
    "orphan continuation",
  })
  vim.api.nvim_buf_set_lines(bufnr, 3, 3, false, { "still the first segment" })
  vim.cmd.write()
  vim.notify = original_notify
  local found = false
  for _, message in ipairs(messages) do
    if message:find("lines 1, 2", 1, true) then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
  local generated = read_file(fixture_dir .. "/tone_proof.srt")
  MiniTest.expect.equality(generated:find("orphan continuation", 1, true), nil)
  MiniTest.expect.equality(generated:find("still the first segment", 1, true) ~= nil, true)
end

T["overlay marks exactly the speaker-change edit on the speech fixture"] = function()
  local diff = require("hljod.diff")
  local dir = fixture_dir .. "/overlay"
  vim.fn.mkdir(dir, "p")
  for _, name in ipairs({ "samtal.mp3", "samtal_proof.txt", "samtal.srt" }) do
    local ok = os.execute(
      "cp " .. vim.fn.shellescape("tests/fixtures/samtal/" .. name) .. " " .. vim.fn.shellescape(dir .. "/" .. name)
    )
    MiniTest.expect.equality(ok == 0 or ok == true, true)
  end
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/samtal_proof.txt"))
  local samtal_buf = vim.api.nvim_get_current_buf()
  local samtal_session = hljod.attach(samtal_buf)
  MiniTest.expect.equality(samtal_session ~= nil, true)
  -- Move the machine's trailing "Ja," (in Oskar's segment) onto its
  -- own speaker-change continuation line for SPEAKER_01.
  local line16 = vim.api.nvim_buf_get_lines(samtal_buf, 15, 16, false)[1]
  local trimmed = line16:gsub(" Ja,$", "")
  MiniTest.expect.equality(trimmed ~= line16, true)
  vim.api.nvim_buf_set_lines(samtal_buf, 15, 16, false, { trimmed })
  vim.api.nvim_buf_set_lines(samtal_buf, 16, 16, false, { "SPEAKER_01: Ja." })
  MiniTest.expect.equality(diff.set_overlay(samtal_session, samtal_buf, true), true)
  local mini_diff = package.loaded["mini.diff"]
  local touched = nil
  local ready = wait_until(function()
    local ok, data = pcall(mini_diff.get_buf_data, samtal_buf)
    if ok and data and data.hunks and #data.hunks > 0 then
      touched = {}
      for _, hunk in ipairs(data.hunks) do
        for i = 0, hunk.buf_count - 1 do
          touched[#touched + 1] = hunk.buf_start + i
        end
      end
      table.sort(touched)
      return true
    end
    return false
  end, "overlay hunks computed")
  MiniTest.expect.equality(ready, true)
  MiniTest.expect.equality(touched, { 16, 17 })
  diff.set_overlay(samtal_session, samtal_buf, false)
  vim.cmd("bwipeout! " .. samtal_buf)
end

T["malformed timestamp-like lines warn at save but stay as text"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, {
    "[1:02.5]SPEAKER_01: b",
    "[00:03,00] SPEAKER_01: c",
  })
  vim.cmd.write()
  vim.notify = original_notify
  local found = false
  for _, message in ipairs(messages) do
    if message:find("lines 2, 3", 1, true) then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
  local generated = read_file(fixture_dir .. "/tone_proof.srt")
  MiniTest.expect.equality(generated:find("[1:02.5]SPEAKER_01: b", 1, true) ~= nil, true)
end

T["unparsed lines are warned per category at save"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "orphan line" })
  vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "SPEAKER_01: " })
  vim.api.nvim_buf_set_lines(bufnr, 2, 2, false, { "[00:05,10] SPEAKER_01: typo" })
  vim.cmd.write()
  vim.notify = original_notify
  local found = false
  for _, message in ipairs(messages) do
    if
      message:find("line 1 is an orphan", 1, true)
      and message:find("line 2 has an empty speaker label", 1, true)
      and message:find("line 3 looks like a timestamp but does not parse", 1, true)
    then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
end

T["a comment first on a line is no damaged timestamp and no speaker at save"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "[2 people laugh] b", "[refers to: the headmaster] c" })
  vim.cmd.write()
  vim.notify = original_notify
  for _, message in ipairs(messages) do
    MiniTest.expect.equality(message:find("not parsed as segments", 1, true), nil)
  end
  local generated = read_file(fixture_dir .. "/tone_proof.srt")
  local cue = "[SPEAKER_00]: revised segment one [2 people laugh] b [refers to: the headmaster] c\n"
  MiniTest.expect.equality(generated:find(cue, 1, true) ~= nil, true)
end

T["a damaged speaker label is refused at save, and is text in the revised subtitle"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 1, 1, false, { "SPEAKER_: Yes, exactly." })
  vim.cmd.write()
  vim.notify = original_notify
  MiniTest.expect.equality(messages, {
    "hljod: --proof refuses line 2: 'SPEAKER_:' looks like a damaged speaker label; write SPEAKER_nn: with the"
      .. " number, the colon and a space, or remove it",
  })
  local generated = read_file(fixture_dir .. "/tone_proof.srt")
  MiniTest.expect.equality(generated:find("segment one SPEAKER_: Yes, exactly.", 1, true) ~= nil, true)
end

return T

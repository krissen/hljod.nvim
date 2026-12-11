-- Subtitle generation against a real mpv: the revised srt comes from
-- the korr buffer at save time; a saved correction must become visible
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

local fixture_dir = nil
local session = nil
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

local function wait_until(condition, timeout_ms)
  return vim.wait(timeout_ms or 8000, condition, 50)
end

local function wait_property(session_, name, predicate, timeout_ms)
  local found = false
  local issued = false
  return wait_until(function()
    if not issued then
      issued = true
      player.get_property(session_, name, function(_, data)
        issued = false
        if predicate(data) then
          found = true
        end
      end)
    end
    return found
  end, timeout_ms)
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
      if vim.fn.exepath("mpv") == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      fixture_dir = vim.fn.getcwd()
        .. "/.grunt-tmp/tests/subs-"
        .. tostring(os.time())
        .. "-"
        .. tostring(vim.fn.getpid())
      vim.fn.mkdir(fixture_dir, "p")
      local mp3 = fixture_dir .. "/tone.mp3"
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
      vim.fn.writefile(PRISTINE, fixture_dir .. "/tone_korr.txt")
      hljod.setup({
        window = false,
        waveform_editor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
        keys_preset = "terminal",
      })
      vim.cmd.edit(vim.fn.fnameescape(fixture_dir .. "/tone_korr.txt"))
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
      wait_until(function()
        return session.sub_ids ~= nil and session.sub_ids.revised ~= nil
      end)
      player.set_pause(session, true)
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
        pcall(vim.cmd, "bwipeout! " .. bufnr)
      end
      session = nil
      bufnr = nil
    end,
    post_once = function()
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      local leftovers = run_system("pgrep -f '[m]pv.*hljod-.*tests/subs-' || true")
      MiniTest.expect.equality(vim.trim(leftovers), "")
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
      "SPEAKER_00: revised segment one",
      "",
      "2",
      "00:00:05,000 --> 00:00:10,000",
      "SPEAKER_01: revised segment two",
      "",
      "3",
      "00:00:10,000 --> 00:00:15,000",
      "SPEAKER_00: revised segment three",
      "",
      "4",
      "00:00:15,000 --> 00:00:20,000",
      "SPEAKER_01: revised segment four",
      "",
      "5",
      "00:00:20,000 --> 00:00:25,000",
      "SPEAKER_00: revised segment five",
      "",
      "6",
      "00:00:25,000 --> 00:00:30,000",
      "SPEAKER_01: revised segment six",
      "",
    }, "\n")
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
  local generated = read_file(fixture_dir .. "/tone_korr.srt")
  MiniTest.expect.equality(generated ~= nil, true)
  MiniTest.expect.equality(generated:find("SPEAKER_00: revised segment one", 1, true) ~= nil, true)
  MiniTest.expect.equality(generated:find("00:00:25,000 --> 00:00:30,000", 1, true) ~= nil, true)
  MiniTest.expect.equality(session.sub_ids.revised ~= nil, true)
  MiniTest.expect.equality(session.sub_ids.original ~= nil, true)

  player.seek_absolute(session, 2)
  MiniTest.expect.equality(
    wait_property(session, "sub-text", function(data)
      return data == "SPEAKER_00: revised segment one"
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

T["a saved correction appears in sub-text after sub-reload"] = function()
  player.seek_absolute(session, 2)
  wait_property(session, "sub-text", function(data)
    return data == "SPEAKER_00: revised segment one"
  end)
  vim.api.nvim_buf_set_lines(bufnr, 0, 1, false, { "[00:00.00] SPEAKER_00: revised EDITED word" })
  vim.cmd.write()
  player.seek_absolute(session, 2)
  MiniTest.expect.equality(
    wait_property(session, "sub-text", function(data)
      return data == "SPEAKER_00: revised EDITED word"
    end),
    true
  )
end

T["non-monotonic edit at save leaves the previous revised srt untouched"] = function()
  local before = read_file(fixture_dir .. "/tone_korr.srt")
  vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "[00:11.00] SPEAKER_01: revised segment two" })
  vim.cmd.write()
  local after = read_file(fixture_dir .. "/tone_korr.srt")
  MiniTest.expect.equality(after, before)
end

T["unparseable lines warn once per save with line numbers (D4)"] = function()
  local messages = {}
  local original_notify = vim.notify
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.api.nvim_buf_set_lines(bufnr, 6, -1, false, {
    "a continuation line without a timestamp",
    "[1:02.5]SPEAKER_00: no space after the bracket",
  })
  vim.cmd.write()
  vim.notify = original_notify
  local found = false
  for _, message in ipairs(messages) do
    if message:find("lines 7, 8", 1, true) then
      found = true
    end
  end
  MiniTest.expect.equality(found, true)
  local generated = read_file(fixture_dir .. "/tone_korr.srt")
  MiniTest.expect.equality(generated:find("continuation line", 1, true), nil)
end

return T

-- Reproduce: after sub-reload in paused mode, mpv may not decode subtitles
-- until a seek forces it. Usage:
--   HLJOD_MINI_NVIM=... nvim --headless --noplugin -u tests/minimal_init.lua -l scripts/repro_sub_reload_pause.lua
local hljod = require("hljod")
local player = require("hljod.player")
local subs = require("hljod.subs")
local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(s, name, pred, timeout_ms)
  return helpers.wait_property(player, s, name, pred, timeout_ms)
end

local function run(cmd)
  local h = io.popen(cmd .. " 2>/dev/null")
  if not h then
    return ""
  end
  local out = h:read("*a") or ""
  h:close()
  return out
end

local dir = vim.fn.getcwd() .. "/.tmp/repro-sub-reload-pause"
vim.fn.mkdir(dir, "p")
local mp3 = dir .. "/tone.mp3"
run(
  "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
    .. vim.fn.shellescape(mp3)
)
local proof = dir .. "/tone_proof.txt"
local function write_proof(extra)
  local lines = {}
  for i = 0, 5 do
    lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
  end
  if extra then
    lines[#lines + 1] = extra
  end
  vim.fn.writefile(lines, proof)
end
write_proof(nil)
vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" }, dir .. "/tone.srt")

hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
vim.cmd.edit(vim.fn.fnameescape(proof))
local bufnr = vim.api.nvim_get_current_buf()
assert(hljod.start(bufnr))
local session
wait_until(function()
  session = hljod.get_session(bufnr)
  return session and session.ipc and session.ipc.connected
end, "connected", 10000)
helpers.wait_ready(player, session, { pause = true })
helpers.seek_confirmed(player, session, 29, "seek 29")

local results = { ok_direct = 0, unavailable_direct = 0, ok_after_seek = 0, unavailable_after_seek = 0 }
for i = 1, 20 do
  write_proof(string.format("[00:28.00] SPEAKER_00: added-%d", i))
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, vim.fn.readfile(proof))
  -- regenerate and reload like on_buf_write
  subs.write_revised(session, bufnr)
  local gen = session.subs_generation or 0
  session.send_command({ "sub-reload" }, function(err)
    if err then
      return
    end
    subs.select_tracks(session, function()
      -- generation bump happens in select_tracks/drain
    end)
  end)
  wait_until(function()
    return (session.subs_generation or 0) > gen
  end, "reload done " .. i, 5000)
  -- read sub-text directly (no seek)
  local got = false
  local direct_err, direct_val = nil, nil
  player.get_property(session, "sub-text", function(err, val)
    got, direct_err, direct_val = true, err, val
  end)
  vim.wait(1000, function()
    return got
  end, 20)
  local direct_ok = type(direct_val) == "string" and direct_val:find("added%-" .. i) ~= nil
  if direct_ok then
    results.ok_direct = results.ok_direct + 1
  else
    results.unavailable_direct = results.unavailable_direct + 1
    io.stderr:write(string.format("iter %d DIRECT err=%s val=%s\n", i, tostring(direct_err), tostring(direct_val)))
  end
  -- nudge seek
  player.seek_absolute(session, 29)
  vim.wait(200, function()
    return false
  end, 20)
  got = false
  local after_err, after_val = nil, nil
  player.get_property(session, "sub-text", function(err, val)
    got, after_err, after_val = true, err, val
  end)
  vim.wait(1000, function()
    return got
  end, 20)
  local after_ok = type(after_val) == "string" and after_val:find("added%-" .. i) ~= nil
  if after_ok then
    results.ok_after_seek = results.ok_after_seek + 1
  else
    results.unavailable_after_seek = results.unavailable_after_seek + 1
    io.stderr:write(string.format("iter %d AFTER err=%s val=%s\n", i, tostring(after_err), tostring(after_val)))
  end
end

print(vim.inspect(results))
player.stop(session)
vim.cmd("qall!")

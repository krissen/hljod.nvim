-- Compare subtitle reload strategies after atomic SRT replacement.
-- Reproduces D1 sequence: start session (revised+original tracks), stop, restart,
-- select tracks, write new SRT atomically, reload by variant, seek to 29s paused,
-- read sub-text. Reports pass/fail per variant.
-- Usage:
--   HLJOD_MINI_NVIM=~/.local/share/nvim/lazy/mini.nvim \
--   nvim --headless --noplugin -u tests/minimal_init.lua -l scripts/repro_reload_variants.lua
local hljod = require("hljod")
local player = require("hljod.player")
local subs = require("hljod.subs")
local config = require("hljod.config")
local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(s, name, pred, timeout_ms)
  return helpers.wait_property(player, s, name, pred, timeout_ms)
end

local function run(cmd)
  local h = io.popen(cmd .. " 2>/dev/null")
  if not h then return "" end
  local out = h:read("*a") or ""
  h:close()
  return out
end

local N = tonumber(vim.env.HLJOD_REPRO_N) or 30
local MODE = vim.env.HLJOD_REPRO_MODE or "variants" -- "variants" | "refresh"
local dir = vim.fn.getcwd() .. "/.tmp/repro-reload-variants"
vim.fn.mkdir(dir, "p")
local mp3 = dir .. "/tone.mp3"
run("ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k " .. vim.fn.shellescape(mp3))
local proof = dir .. "/tone_proof.txt"
local srt_original = dir .. "/tone.srt"

local function write_proof(extra)
  local lines = {}
  for i = 0, 5 do
    lines[#lines + 1] = string.format("[00:%02d.00] SPEAKER_00: segment %d", i * 5, i + 1)
  end
  if extra then lines[#lines + 1] = extra end
  vim.fn.writefile(lines, proof)
end

local function atomic_write_srt(path, extra)
  local lines = {}
  for i = 0, 5 do
    local start_s = i * 5
    local end_s = start_s + 5
    if i == 5 then end_s = 28 end
    lines[#lines + 1] = tostring(i + 1)
    lines[#lines + 1] = string.format("00:00:%02d,000 --> 00:00:%02d,000", start_s, end_s)
    lines[#lines + 1] = string.format("[SPEAKER_00]: segment %d", i + 1)
    lines[#lines + 1] = ""
  end
  -- added cue
  local n = 7
  lines[#lines + 1] = tostring(n)
  lines[#lines + 1] = "00:00:28,000 --> 00:00:30,000"
  lines[#lines + 1] = extra
  lines[#lines + 1] = ""
  local tmp = path .. ".tmp-" .. tostring(vim.fn.getpid())
  local f = assert(io.open(tmp, "w"))
  f:write(table.concat(lines, "\n") .. "\n")
  f:close()
  assert(os.rename(tmp, path))
end

local function canonical(path)
  return vim.fn.fnamemodify(path, ":p")
end

local function select_by_filename(session, cb)
  subs.select_tracks(session, cb)
end

local function get_tracks(session)
  local done, err, tracks = false, nil, nil
  session.send_command({ "get_property", "track-list" }, function(e, t)
    done, err, tracks = true, e, t
  end)
  vim.wait(2000, function() return done end, 20)
  if err or type(tracks) ~= "table" then return {} end
  local out = {}
  for _, t in ipairs(tracks) do
    if t.type == "sub" then
      out[#out + 1] = { id = t.id, selected = t.selected, external = t["external-filename"] }
    end
  end
  return out
end

local function find_by_file(session, path)
  local want = canonical(path)
  for _, t in ipairs(get_tracks(session)) do
    if t.external and canonical(t.external) == want then
      return t
    end
  end
  return nil
end

local function send_sync(session, cmd, timeout)
  local done, err, data = false, nil, nil
  session.send_command(cmd, function(e, d)
    done, err, data = true, e, d
  end)
  vim.wait(timeout or 2000, function() return done end, 20)
  return err, data
end

local function setup_session()
  write_proof(nil)
  vim.fn.writefile({ "1", "00:00:00,000 --> 00:00:05,000", "SPEAKER_00: segment 1", "" }, srt_original)
  hljod.setup({ window = false, waveform_editor = false, mpv_args_extra = { "--ao=null", "--vo=null" } })
  vim.cmd("silent! %bwipeout!")
  vim.cmd.edit(vim.fn.fnameescape(proof))
  local bufnr = vim.api.nvim_get_current_buf()
  assert(hljod.start(bufnr))
  local session
  wait_until(function()
    session = hljod.get_session(bufnr)
    return session and session.ipc and session.ipc.connected
  end, "connected", 10000)
  helpers.wait_ready(player, session, { pause = true })
  return session, bufnr
end

local function restart_like_d1(session, bufnr)
  local old = session
  player.stop(session)
  assert(hljod.start(bufnr))
  local new_session
  wait_until(function()
    new_session = hljod.get_session(bufnr)
    return new_session ~= nil and new_session ~= old and new_session.ipc and new_session.ipc.connected
  end, "restarted connected", 10000)
  wait_until(function() return old.job == nil end, "old exited", 10000)
  helpers.wait_ready(player, new_session)
  -- pause like D1 pre_case effect / ensure paused
  player.set_pause(new_session, true)
  wait_property(new_session, "pause", function(v) return v == true end, 5000)
  return new_session
end

local function apply_variant(session, variant, revised_srt, original_srt)
  if variant == "A" then
    -- current: sub-reload (no id) + reselect by filename
    local err = send_sync(session, { "sub-reload" })
    if err then return "reload_err:" .. tostring(err) end
    local done = false
    subs.select_tracks(session, function() done = true end)
    vim.wait(3000, function() return done end, 20)
    return nil
  elseif variant == "B" then
    -- sub-reload <id>
    local tr = find_by_file(session, revised_srt)
    if not tr then return "no_track" end
    local err = send_sync(session, { "sub-reload", tr.id })
    if err then return "reload_err:" .. tostring(err) end
    local done = false
    subs.select_tracks(session, function() done = true end)
    vim.wait(3000, function() return done end, 20)
    return nil
  elseif variant == "C" then
    -- sub-remove <id> + sub-add + select by filename (no reload)
    local tr = find_by_file(session, revised_srt)
    if tr then
      send_sync(session, { "sub-remove", tr.id })
    end
    send_sync(session, { "sub-add", revised_srt, "select" })
    local done = false
    subs.select_tracks(session, function() done = true end)
    vim.wait(3000, function() return done end, 20)
    return nil
  elseif variant == "D" then
    -- variant C + exact seek to current position
    local tr = find_by_file(session, revised_srt)
    if tr then
      send_sync(session, { "sub-remove", tr.id })
    end
    send_sync(session, { "sub-add", revised_srt, "select" })
    local done = false
    subs.select_tracks(session, function() done = true end)
    vim.wait(3000, function() return done end, 20)
    local pos = session.last_time_pos or 29
    send_sync(session, { "seek", tostring(pos), "absolute+exact" })
    return nil
  end
  return "unknown_variant"
end

local function read_sub_text(session)
  local err, data = send_sync(session, { "get_property", "sub-text" }, 2000)
  return err, data
end


local function do_reload_A(session)
  local err = send_sync(session, { "sub-reload" })
  if err then return "reload_err:" .. tostring(err) end
  local done = false
  subs.select_tracks(session, function() done = true end)
  vim.wait(3000, function() return done end, 20)
  return nil
end

local function apply_refresh(session, strategy, pos)
  if strategy == "i_relative0" then
    send_sync(session, { "seek", "0", "relative+exact" })
  elseif strategy == "ii_absolute_same" then
    send_sync(session, { "seek", tostring(pos), "absolute+exact" })
  elseif strategy == "iii_nudge_back" then
    send_sync(session, { "seek", tostring(pos - 0.05), "absolute+exact" })
    vim.wait(100, function() return false end, 20)
    send_sync(session, { "seek", tostring(pos), "absolute+exact" })
  elseif strategy == "iv_none" then
    -- no update
  elseif strategy == "v_relative0_then_same" then
    send_sync(session, { "seek", "0", "relative+exact" })
    vim.wait(100, function() return false end, 20)
    send_sync(session, { "seek", tostring(pos), "absolute+exact" })
  end
end

if MODE == "refresh" then
  local strategies = { "i_relative0", "ii_absolute_same", "iii_nudge_back", "iv_none" }
  local results = {}
  for _, st in ipairs(strategies) do results[st] = { pass = 0, fail = 0, fails = {} } end

  for _, st in ipairs(strategies) do
    for i = 1, N do
      local session, bufnr = setup_session()
      session = restart_like_d1(session, bufnr)
      helpers.seek_confirmed(player, session, 29, "seek 29")
      atomic_write_srt(session.revised_srt, "[SPEAKER_00]: added-" .. i)
      local verr = do_reload_A(session)
      -- confirm still at 29 (no test seek) before refresh
      vim.wait(100, function() return false end, 20)
      apply_refresh(session, st, 29)
      -- give mpv a moment to decode after refresh
      vim.wait(300, function() return false end, 20)
      local terr, text = read_sub_text(session)
      local ok = type(text) == "string" and text:find("added%-" .. i, 1, false) ~= nil
      if ok then
        results[st].pass = results[st].pass + 1
      else
        results[st].fail = results[st].fail + 1
        results[st].fails[#results[st].fails + 1] = string.format("iter=%d verr=%s terr=%s text=%s", i, tostring(verr), tostring(terr), tostring(text))
      end
      pcall(function() player.stop(session) end)
      wait_until(function() return session.job == nil end, "stopped", 10000)
    end
  end

  -- playback (iv_none) measurement
  local pb = { pass = 0, fail = 0, fails = {} }
  for i = 1, N do
    local session, bufnr = setup_session()
    session = restart_like_d1(session, bufnr)
    helpers.seek_confirmed(player, session, 28, "seek 28")
    -- start playback
    player.set_pause(session, false)
    wait_property(session, "pause", function(v) return v == false end, 5000)
    -- wait until near 29
    wait_until(function() return type(session.last_time_pos) == "number" and session.last_time_pos >= 28.8 end, "time reached 28.8", 10000)
    atomic_write_srt(session.revised_srt, "[SPEAKER_00]: added-" .. i)
    local verr = do_reload_A(session)
    -- no refresh, keep playing; wait a bit then read
    vim.wait(500, function() return false end, 20)
    local terr, text = read_sub_text(session)
    local ok = type(text) == "string" and text:find("added%-" .. i, 1, false) ~= nil
    if ok then
      pb.pass = pb.pass + 1
    else
      pb.fail = pb.fail + 1
      pb.fails[#pb.fails + 1] = string.format("iter=%d verr=%s terr=%s text=%s pos=%s", i, tostring(verr), tostring(terr), tostring(text), tostring(session.last_time_pos))
    end
    pcall(function() player.stop(session) end)
    wait_until(function() return session.job == nil end, "stopped", 10000)
  end
  results.playback_iv_none = pb

  local out = { mpv_version = run("mpv --version | head -1"), mode = "refresh" }
  for k, v in pairs(results) do out[k] = v end
  local outpath = dir .. "/results-refresh.txt"
  local f = assert(io.open(outpath, "w"))
  f:write(vim.inspect(out))
  f:close()
  print("RESULTS " .. outpath)
  print(vim.inspect(out))
  pcall(vim.cmd, "qall!")
  return
end

-- default: variants mode (variant comparison)
local variants = { "A", "B", "C", "D" }
local results = {}
for _, v in ipairs(variants) do results[v] = { pass = 0, fail = 0, fails = {} } end

for _, variant in ipairs(variants) do
  for i = 1, N do
    local session, bufnr = setup_session()
    session = restart_like_d1(session, bufnr)
    -- ensure at 29 and paused
    helpers.seek_confirmed(player, session, 29, "seek 29")
    -- write new srt atomically
    atomic_write_srt(session.revised_srt, "[SPEAKER_00]: added-" .. i)
    local verr = apply_variant(session, variant, session.revised_srt, session.original_srt)
    -- force a real seek (not a no-op) to refresh subtitle decode
    send_sync(session, { "seek", "25", "absolute+exact" })
    vim.wait(200, function() return false end, 20)
    send_sync(session, { "seek", "29", "absolute+exact" })
    vim.wait(300, function() return false end, 20)
    local terr, text = read_sub_text(session)
    local ok = type(text) == "string" and text:find("added%-" .. i, 1, false) ~= nil
    if ok then
      results[variant].pass = results[variant].pass + 1
    else
      results[variant].fail = results[variant].fail + 1
      local tracks = get_tracks(session)
      local track_info = {}
      for _, t in ipairs(tracks) do
        track_info[#track_info + 1] = string.format("id=%s sel=%s ext=%s", tostring(t.id), tostring(t.selected), tostring(t.external))
      end
      results[variant].fails[#results[variant].fails + 1] = string.format("iter=%d verr=%s terr=%s text=%s tracks=%s", i, tostring(verr), tostring(terr), tostring(text), table.concat(track_info, ";"))
    end
    pcall(function() player.stop(session) end)
    wait_until(function() return session.job == nil end, "stopped", 10000)
  end
end

local out = { mpv_version = run("mpv --version | head -1") }
for _, v in ipairs(variants) do
  out[v] = { pass = results[v].pass, fail = results[v].fail, fails = results[v].fails }
end
local outpath = dir .. "/results.txt"
local f = assert(io.open(outpath, "w"))
f:write(vim.inspect(out))
f:close()
print("RESULTS " .. outpath)
print(vim.inspect(out))
pcall(vim.cmd, "qall!")

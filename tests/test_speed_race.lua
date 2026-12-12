local hljod = require("hljod")
local player = require("hljod.player")
local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(session_, name, predicate, what, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, what, timeout_ms)
end

local fixture_dir = nil
local real_mpv = nil
local original_path = nil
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

local function set_path_mode(mode)
  local wrapper_dir = fixture_dir .. "/bin-" .. mode
  vim.fn.mkdir(wrapper_dir, "p")
  local wrapper = wrapper_dir .. "/mpv"
  local lines
  if mode == "delay" then
    lines = { "#!/bin/sh", "sleep 2", 'exec "' .. real_mpv .. '" "$@"' }
  else
    lines = { "#!/bin/sh", 'exec "' .. real_mpv .. '" "$@"' }
  end
  vim.fn.writefile(lines, wrapper)
  vim.fn.system({ "chmod", "+x", wrapper })
  vim.env.PATH = wrapper_dir .. ":" .. original_path
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      real_mpv = vim.fn.exepath("mpv")
      if real_mpv == "" or vim.fn.exepath("ffmpeg") == "" then
        error("integration tests require mpv and ffmpeg on PATH")
      end
      original_path = vim.env.PATH
    end,
    pre_case = function()
      fixture_dir = vim.fn.getcwd()
        .. "/.tmp/tests/speed-race-"
        .. tostring(os.time())
        .. "-"
        .. tostring(vim.fn.getpid())
      vim.fn.mkdir(fixture_dir, "p")
      local mp3 = fixture_dir .. "/tone.mp3"
      local ffmpeg_cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      run_system(ffmpeg_cmd)
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed")
      end
      local korr = fixture_dir .. "/tone_korr.txt"
      local lines = {
        "[00:00.00] SPEAKER_00: segment one",
        "[00:10.00] SPEAKER_00: segment two",
        "[00:20.00] SPEAKER_00: segment three",
      }
      vim.fn.writefile(lines, korr)
      hljod.setup({
        window = false,
        waveform_editor = false,
        follow_cursor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd("edit " .. vim.fn.fnameescape(korr))
      bufnr = vim.api.nvim_get_current_buf()
      set_path_mode("real")
      hljod.attach(bufnr)
      session = hljod.get_session(bufnr)
      MiniTest.expect.equality(type(session) == "table", true)
    end,
    post_case = function()
      if session and (session.job or session.state == "connecting") then
        player.stop(session)
        wait_until(function()
          return session.job == nil
        end, "session stopped", 10000)
      end
      vim.env.PATH = original_path
      if fixture_dir then
        vim.fn.delete(fixture_dir, "rf")
      end
      pcall(vim.cmd, "silent! %bwipeout!")
    end,
    post_once = function()
      vim.env.PATH = original_path
    end,
  },
})

T["five speed steps without waiting give 115 percent"] = function()
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    return session.state == "connected"
  end, "connected")
  helpers.wait_ready(player, session)
  player.set_speed_percent(session, 100)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 100
    end, "speed 100"),
    true
  )
  for _ = 1, 5 do
    player.speed_step(session, 3)
  end
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 115
    end, "speed 115"),
    true
  )
end

T["five queued speed steps during connect give 115 percent"] = function()
  set_path_mode("delay")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(session.state, "connecting")
  for _ = 1, 5 do
    player.speed_step(session, 3)
  end
  wait_until(function()
    return session.state == "connected"
  end, "connected after delay", 10000)
  helpers.wait_ready(player, session)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 115
    end, "speed 115 queued"),
    true
  )
end

T["local speed target survives initial mpv speed read"] = function()
  set_path_mode("delay")
  MiniTest.expect.equality(hljod.start(bufnr), true)
  MiniTest.expect.equality(session.state, "connecting")
  for _ = 1, 5 do
    player.speed_step(session, 3)
  end
  -- Hold finish_connect's initial speed read so we can deliver it late.
  local pending_speed_cb = nil
  local orig_get = player.get_property
  player.get_property = function(s, name, cb)
    if name == "speed" and pending_speed_cb == nil then
      pending_speed_cb = cb
      return
    end
    return orig_get(s, name, cb)
  end
  wait_until(function()
    return session.state == "connected"
  end, "connected after delay", 10000)
  wait_until(function()
    return pending_speed_cb ~= nil
  end, "initial speed read captured")
  player.get_property = orig_get
  -- Late mpv response reports default 1.0; local target must win.
  pending_speed_cb(nil, 1.0)
  player.speed_step(session, 3)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 118
    end, "speed 118"),
    true
  )
end

T["speed preset before start does not mutate local state"] = function()
  MiniTest.expect.equality(session.state, "idle")
  local before_cache = session.speed_cache
  local before_touched = session.speed_target_touched
  player.set_speed_percent(session, 70)
  player.speed_step(session, 3)
  MiniTest.expect.equality(session.speed_cache, before_cache)
  MiniTest.expect.equality(session.speed_target_touched, before_touched)
  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    return session.state == "connected"
  end, "connected")
  helpers.wait_ready(player, session)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 100
    end, "speed 100 after start"),
    true
  )
  MiniTest.expect.equality(math.floor(((session.speed_cache or 1.0) * 100) + 0.5), 100)
  player.speed_step(session, 3)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 103
    end, "speed 103"),
    true
  )
end

return T

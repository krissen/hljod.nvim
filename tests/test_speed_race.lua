local hljod = require("hljod")
local player = require("hljod.player")
local helpers = dofile("tests/helpers.lua")
local wait_until = helpers.wait_until
local wait_property = function(session_, name, predicate, what, timeout_ms)
  return helpers.wait_property(player, session_, name, predicate, what, timeout_ms)
end

---@type string?
local fixture_dir = nil
local real_mpv = nil
---@type string?
local original_path = nil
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
      fixture_dir = helpers.fixture_dir("speed-race")
      local mp3 = fixture_dir .. "/tone.mp3"
      helpers.ensure_socket_free(mp3)
      local ffmpeg_cmd = "ffmpeg -y -v error -f lavfi -i 'sine=frequency=440:duration=30' -c:a libmp3lame -b:a 128k "
        .. vim.fn.shellescape(mp3)
      run_system(ffmpeg_cmd)
      if vim.fn.filereadable(mp3) ~= 1 then
        error("ffmpeg fixture generation failed")
      end
      local proof = fixture_dir .. "/tone_proof.txt"
      local lines = {
        "[00:00.00] SPEAKER_00: segment one",
        "[00:10.00] SPEAKER_00: segment two",
        "[00:20.00] SPEAKER_00: segment three",
      }
      vim.fn.writefile(lines, proof)
      hljod.setup({
        window = false,
        waveform_editor = false,
        follow_cursor = false,
        mpv_args_extra = { "--ao=null", "--vo=null" },
      })
      vim.cmd("edit " .. vim.fn.fnameescape(proof))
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
      pcall(vim.cmd --[[@as function]], "silent! %bwipeout!")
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
  wait_until(function()
    return session.state == "connected"
  end, "connected after delay", 10000)
  helpers.wait_ready(player, session)
  -- Speed choice is applied on connect (not read from mpv), so the
  -- queued steps survive connect without a late-read race.
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 115
    end, "speed 115 applied on connect"),
    true
  )
  player.speed_step(session, 3)
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 118
    end, "speed 118"),
    true
  )
end

T["connect speed confirmation does not overwrite a newer user choice"] = function()
  set_path_mode("delay")
  local pending_speed_cb = nil
  local orig_set = player.set_property
  player.set_property = function(s, name, value, cb)
    if name == "speed" and pending_speed_cb == nil and value == 1.0 then
      pending_speed_cb = cb
      return true
    end
    return orig_set(s, name, value, cb)
  end

  MiniTest.expect.equality(hljod.start(bufnr), true)
  wait_until(function()
    return session.state == "connected"
  end, "connected after delay", 10000)
  wait_until(function()
    return pending_speed_cb ~= nil
  end, "connect speed confirmation captured", 5000)

  -- User chooses 70% while the connect-time confirmation is still pending.
  local err = "pending"
  player.set_speed_percent(bufnr, 70, function(e)
    err = e
  end)
  wait_until(function()
    return err ~= "pending"
  end, "user speed 70 set", 5000)
  MiniTest.expect.equality(err, nil)

  -- Late confirmation for the old default must not overwrite the choice.
  pending_speed_cb(nil, 1.0)
  player.set_property = orig_set

  MiniTest.expect.equality(session.speed_choice, 0.7)
  MiniTest.expect.equality(session.speed_cache, 0.7)
  local win = nil
  for _, w in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.api.nvim_win_is_valid(w) then
      win = w
      break
    end
  end
  if win then
    local bar = vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
    MiniTest.expect.equality(bar:find("70%%", 1, false) ~= nil, true)
  end
  MiniTest.expect.equality(
    wait_property(session, "speed", function(v)
      return math.floor(v * 100 + 0.5) == 70
    end, "mpv speed 70"),
    true
  )
end

T["speed preset before start does not mutate local state"] = function()
  MiniTest.expect.equality(session.state, "idle")
  local before_cache = session.speed_cache
  local before_touched = session.process and session.process.speed_target_touched
  player.set_speed_percent(session, 70)
  player.speed_step(session, 3)
  MiniTest.expect.equality(session.speed_cache, before_cache)
  MiniTest.expect.equality(session.process and session.process.speed_target_touched, before_touched)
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

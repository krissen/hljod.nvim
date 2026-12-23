-- Shared test helpers: waits are confirmation-based, never
-- time-based. wait_until errors with what it waited for instead of
-- returning false into a bare equality assert, and its generous
-- default timeout absorbs machine load. wait_property issues ONE
-- request per attempt and waits on the callback flag (issuing inside
-- the vim.wait condition can keep vim.wait alive forever through a
-- stream of response events -- the livelock behind several flakes).

local M = {}

local DEFAULT_TIMEOUT_MS = 30000

local fixture_counter = 0

--- Unique per-case fixture directory inside the worktree.
function M.fixture_dir(prefix)
  fixture_counter = fixture_counter + 1
  local base = vim.fn.getcwd() .. "/.tmp/tests"
  vim.fn.mkdir(base, "p")
  local dir = string.format("%s/%s-%d-%d", base, prefix or "case", vim.fn.getpid(), fixture_counter)
  vim.fn.mkdir(dir, "p")
  return dir
end

--- Fail fast if a stale socket exists for this audio path.
function M.ensure_socket_free(audio_path)
  local player = require("hljod.player")
  local sock = player.socket_path_for(audio_path)
  if vim.fn.filereadable(sock) == 1 then
    error("test socket already exists for " .. tostring(audio_path) .. ": " .. sock)
  end
  return sock
end

--- Wait until condition() is truthy. condition must be a pure flag
--- check (no requests issued inside it).
--- Signature: wait_until(cond, what_or_timeout, timeout_ms?)
function M.wait_until(condition, what_or_timeout, timeout_ms)
  local what = "condition"
  local timeout = DEFAULT_TIMEOUT_MS
  if type(what_or_timeout) == "number" then
    timeout = what_or_timeout
  elseif type(what_or_timeout) == "string" then
    what = what_or_timeout
  end
  if timeout_ms then
    timeout = timeout_ms
  end
  local ok = vim.wait(timeout, condition, 50)
  if not ok then
    error("timed out waiting for: " .. what, 2)
  end
  return true
end

function M.near(value, target, tolerance)
  return type(value) == "number" and math.abs(value - target) <= tolerance
end

function M.session_diag(player, session)
  if not session then
    return "session=nil"
  end
  local parts = {
    "state=" .. tostring(session.state),
    "generation=" .. tostring(session.generation),
    "subs_ready=" .. tostring(session.subs_ready),
    "pending_sub_reload=" .. tostring(session.pending_sub_reload),
    "sub_ids=" .. vim.inspect(session.sub_ids),
  }
  if not player or type(player.get_property) ~= "function" then
    return table.concat(parts, " ")
  end
  local function get(name)
    local done, val, err = false, nil, nil
    local ok = pcall(player.get_property, session, name, function(e, d)
      done, err, val = true, e, d
    end)
    if not ok then
      return "call_err"
    end
    vim.wait(1000, function()
      return done
    end, 20)
    if not done then
      return "timeout"
    end
    if err then
      return "err=" .. tostring(err)
    end
    return vim.inspect(val)
  end
  parts[#parts + 1] = "sid=" .. get("sid")
  parts[#parts + 1] = "secondary-sid=" .. get("secondary-sid")
  local done, tracks, terr = false, nil, nil
  local ok = pcall(player.get_property, session, "track-list", function(e, d)
    done, terr, tracks = true, e, d
  end)
  if ok then
    vim.wait(1000, function()
      return done
    end, 20)
  end
  if done and not terr and type(tracks) == "table" then
    local subs = {}
    for _, t in ipairs(tracks) do
      if t.type == "sub" then
        subs[#subs + 1] =
          string.format("{id=%s sel=%s ext=%s}", tostring(t.id), tostring(t.selected), tostring(t["external-filename"]))
      end
    end
    parts[#parts + 1] = "sub_tracks=" .. table.concat(subs, ",")
  else
    parts[#parts + 1] = "track-list=" .. tostring(terr or "timeout")
  end
  -- include revised srt tail for debugging
  if session.revised_srt and vim.fn.filereadable(session.revised_srt) == 1 then
    local lines = vim.fn.readfile(session.revised_srt)
    local tail = {}
    for i = math.max(1, #lines - 8), #lines do
      tail[#tail + 1] = lines[i]
    end
    parts[#parts + 1] = "srt_tail=" .. table.concat(tail, "|")
  end
  return table.concat(parts, " ")
end

--- Poll a property with single-shot requests (one outstanding at a
--- time, callback-flag waits between attempts). Errors with context
--- on timeout. Signature: wait_property(player, session, name,
--- predicate, what_or_timeout, timeout_ms?)
function M.wait_property(player, session, name, predicate, what_or_timeout, timeout_ms)
  local what = "property " .. name
  local timeout = DEFAULT_TIMEOUT_MS
  if type(what_or_timeout) == "number" then
    timeout = what_or_timeout
  elseif type(what_or_timeout) == "string" then
    what = what_or_timeout
  end
  if timeout_ms then
    timeout = timeout_ms
  end
  local attempts = math.max(1, math.ceil(timeout / 250))
  local last_err, last_data = nil, nil
  for _ = 1, attempts do
    local called = false
    player.get_property(session, name, function(err, data)
      called = true
      last_err, last_data = err, data
    end)
    vim.wait(250, function()
      return called
    end, 10)
    if called and predicate(last_data) then
      return true, last_err, last_data
    end
  end
  local diag = ""
  local ok, d = pcall(M.session_diag, player, session)
  if ok then
    diag = " | " .. d
  end
  error(
    "timed out waiting for "
      .. what
      .. " (property "
      .. name
      .. ", last err="
      .. tostring(last_err)
      .. " data="
      .. vim.inspect(last_data)
      .. diag
      .. ")",
    2
  )
end

--- Pause and seek, then confirm the landing position by reading
--- time-pos from mpv (not the observer cache). The observer may lag
--- or miss a no-op seek; get_property confirms what mpv actually reports.
--- Retries the seek when mpv rejects it while the file is still
--- loading ("error running command" in a narrow window after duration
--- first becomes known). Never waits on wall-clock alone.
function M.seek_confirmed(player, session, time, what)
  local last_err = nil
  local last_pos = nil
  for _ = 1, 30 do
    local called = false
    local seek_err = nil
    player.seek_absolute(session, time, function(err)
      called = true
      seek_err = err
    end)
    vim.wait(1000, function()
      return called
    end, 25)
    -- mpv answers time-pos with the old position until the seek has finished, and a seek sent
    -- again meanwhile restarts it: under load, re-sending every few milliseconds meant no seek
    -- ever finished. The position is therefore read again, without a new seek, for up to two
    -- seconds before the seek is sent anew.
    local pos_err, pos = nil, nil
    local deadline = vim.uv.hrtime() + 2e9
    while true do
      local got = false
      pos_err, pos = nil, nil
      local ok_get = pcall(player.get_property, session, "time-pos", function(e, d)
        got = true
        pos_err, pos = e, d
      end)
      if ok_get then
        vim.wait(1000, function()
          return got
        end, 25)
      end
      if got and pos_err == nil then
        last_pos = pos
        if M.near(pos, time, 0.05) then
          session.last_time_pos = pos
          return true
        end
      end
      if not (ok_get and got) or pos_err ~= nil or vim.uv.hrtime() > deadline then
        break
      end
      vim.wait(50)
    end
    last_err = seek_err or pos_err or last_err
  end
  local diag = ""
  local ok, d = pcall(M.session_diag, player, session)
  if ok then
    diag = " | " .. d
  end
  error(
    "timed out seeking to "
      .. tostring(time)
      .. " ("
      .. tostring(what or "seek_confirmed")
      .. ", last seek err="
      .. tostring(last_err)
      .. " last time-pos="
      .. tostring(last_pos)
      .. diag
      .. ")",
    2
  )
end

--- Wait until a newly started session is ready for seeks/reads:
--- duration known, first time-pos observed, pause state known,
--- and revised/original subtitle tracks selected.
--- opts.pause = true/false to also enforce and confirm pause state.
function M.wait_ready(player, session, opts)
  opts = opts or {}
  local timeout = opts.timeout or 10000
  M.wait_property(player, session, "duration", function(v)
    return type(v) == "number" and v > 0
  end, "duration", timeout)
  M.wait_until(function()
    return type(session.last_time_pos) == "number"
  end, "initial time-pos observed", timeout)
  M.wait_property(player, session, "pause", function(v)
    return type(v) == "boolean"
  end, "pause state", timeout)
  M.wait_until(function()
    return session.subs_ready == true and session.sub_ids ~= nil and session.sub_ids.revised ~= nil
  end, "subtitle tracks selected", timeout)
  if opts.pause ~= nil then
    player.set_pause(session, opts.pause)
    M.wait_property(player, session, "pause", function(v)
      return v == opts.pause
    end, "pause " .. tostring(opts.pause), timeout)
  end
  return true
end

function M.seek_paused(player, parser, session, time)
  player.set_pause(session, true)
  M.seek_confirmed(player, session, time, "seek_paused")
  local time_table = session.time_table or {}
  local expected = parser.line_for_time(time_table, time)
  M.wait_until(function()
    local cur = session.current_lnum
    return M.near(session.last_time_pos, time, 0.05) and (expected == nil or cur == expected.lnum)
  end, "seek_paused observer confirmation for t=" .. tostring(time))
end

--- Stdout of a command run without a shell (vim.system), or nil.
local function run_quiet(cmd)
  local ok, obj = pcall(vim.system, cmd, { text = true })
  if not ok or not obj then
    return nil
  end
  local ok2, result = pcall(function()
    return obj:wait()
  end)
  if not ok2 or type(result) ~= "table" then
    return nil
  end
  return result.stdout or ""
end

--- PIDs (one per line) of processes named mpv whose arguments contain
--- dir. Matching the name (pgrep -x) rather than the full command line
--- keeps out other processes that merely mention mpv and the path (a
--- shell or an editor), and dir is matched literally.
function M.mpv_pids(dir)
  local out = run_quiet({ "pgrep", "-x", "mpv" })
  if not out then
    return ""
  end
  local pids = {}
  for pid in out:gmatch("%d+") do
    local args = run_quiet({ "ps", "-o", "args=", "-p", pid })
    if args and args:find(dir, 1, true) then
      pids[#pids + 1] = pid
    end
  end
  return table.concat(pids, "\n")
end

--- Assert that no mpv process whose command line contains dir is left.
--- Teardown stops mpv asynchronously (quit, then jobstop after 100 ms),
--- so this checks again every 50 ms for up to timeout_ms (default 5000)
--- before failing with the PIDs still alive: a process that never exits
--- still fails, a process that is exiting does not.
function M.expect_no_mpv(dir, timeout_ms)
  local attempts = math.max(1, math.ceil((timeout_ms or 5000) / 50))
  local pids = M.mpv_pids(dir)
  for _ = 1, attempts do
    if pids == "" then
      break
    end
    vim.wait(50)
    pids = M.mpv_pids(dir)
  end
  MiniTest.expect.equality(pids, "")
end

--- Detach bufnr and wait until its session's mpv has exited (the
--- session's job is cleared by the exit path). session is used when the
--- buffer no longer leads to it (a case that detached already). Errors
--- when mpv is still running after timeout_ms (default 5000).
function M.detach_and_wait(player, bufnr, session, timeout_ms)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    session = player.get_session_for_buffer(bufnr) or session
    pcall(player.detach_buffer, bufnr)
  end
  if session then
    M.wait_until(function()
      return session.job == nil
    end, "mpv exit after detach", timeout_ms or 5000)
  end
end

--- Fields an annotation line is read through, with the Lua type each must
--- have (the invariant matrix of the annotation sidecar).
local ANNOTATION_FIELDS = {
  { path = { "id" }, kind = "string" },
  { path = { "type" }, kind = "string" },
  { path = { "motivation" }, kind = "string", strict = true },
  { path = { "created" }, kind = "string" },
  { path = { "modified" }, kind = "string" },
  { path = { "creator" }, kind = "object" },
  { path = { "body" }, kind = "object", strict = true },
  { path = { "body", "value" }, kind = "string" },
  { path = { "body", "purpose" }, kind = "string" },
  { path = { "target" }, kind = "object", strict = true },
  { path = { "target", "source" }, kind = "string" },
  { path = { "target", "selector" }, kind = "object", strict = true },
  { path = { "target", "selector", "value" }, kind = "string", strict = true },
}

local WRONG_VALUES = {
  { name = "null", value = vim.NIL },
  { name = "number", value = 5 },
  { name = "string", value = "str", kind = "string" },
  { name = "array", value = { 1, 2 } },
  { name = "boolean", value = true },
  { name = "object", value = { a = 1 }, kind = "object" },
}

--- Every (field, wrong JSON type) pair that must make an annotation line
--- unusable, as { name, path, line }: the line is the complete decoded
--- annotation `valid` with that field replaced. A value of the field's own
--- type is skipped, except for fields where it must also be well formed
--- (strict).
function M.wrong_type_cases(valid)
  local cases = {}
  for _, field in ipairs(ANNOTATION_FIELDS) do
    local name = table.concat(field.path, ".")
    for _, wrong in ipairs(WRONG_VALUES) do
      if wrong.kind ~= field.kind or field.strict then
        local obj = vim.deepcopy(valid)
        local node = obj
        for i = 1, #field.path - 1 do
          node = node[field.path[i]]
        end
        node[field.path[#field.path]] = wrong.value
        cases[#cases + 1] = { name = name .. " = " .. wrong.name, path = field.path, line = vim.json.encode(obj) }
      end
    end
  end
  return cases
end

--- A mini.test `filter_cases` for part `i` of `n` (spec "i/n"), so that the n parts together are
--- every case exactly once. The motion files are split case by case; every other file goes whole
--- into one part, since its cases may build on each other. nil (no filter) without a spec.
function M.shard(spec)
  if spec == nil or spec == "" then
    return nil
  end
  local i, n = spec:match("^(%d+)/(%d+)$")
  i, n = tonumber(i), tonumber(n)
  assert(i and i >= 1 and i <= n, "HLJOD_TEST_SHARD must be i/n with 1 <= i <= n, got " .. spec)
  local seen, last = 0, nil
  return function(case)
    local file = case.desc[1]
    if file:find("test_motions", 1, true) or file ~= last then
      seen, last = seen + 1, file
    end
    return (seen - 1) % n == i - 1
  end
end

return M

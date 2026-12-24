-- IPC unit tests against a local vim.uv pipe server: responses
-- split mid-line, events arriving before the response, commands queued
-- before connect, and pending callbacks failing on EOF.

local ipc = require("hljod.ipc")

local socket_path = vim.fn.getcwd() .. "/.tmp/tests/ipc-" .. tostring(vim.fn.getpid()) .. ".sock"

local server = nil
local connections = {}
---@type hljod.Ipc?
local client = nil

local function wait_until(condition, timeout_ms)
  return vim.wait(timeout_ms or 8000, condition, 50)
end

local function close_all()
  if client then
    pcall(function()
      client:close()
    end)
    client = nil
  end
  for _, conn in ipairs(connections) do
    pcall(function()
      conn:close()
    end)
  end
  connections = {}
  if server then
    pcall(function()
      server:close()
    end)
    server = nil
  end
  vim.wait(300, function()
    return false
  end, 25)
  if vim.fn.getftype(socket_path) ~= "" then
    vim.uv.fs_unlink(socket_path)
  end
end

--- Start a scripted server. handler(conn, send) is called per connection;
--- send(line) writes one JSON line. Requests are parsed and handed to
--- on_request(request_table, conn_send).
local function start_server(on_request)
  if vim.fn.getftype(socket_path) ~= "" then
    vim.uv.fs_unlink(socket_path)
  end
  server = vim.uv.new_pipe(false)
  MiniTest.expect.equality(server:bind(socket_path), 0)
  MiniTest.expect.equality(
    server:listen(128, function()
      local conn = vim.uv.new_pipe(false)
      server:accept(conn)
      connections[#connections + 1] = conn
      local send = function(line)
        conn:write(line .. "\n")
      end
      local buffer = ""
      conn:read_start(function(_, data)
        if not data then
          return
        end
        buffer = buffer .. data
        while true do
          local newline = buffer:find("\n", 1, true)
          if not newline then
            break
          end
          local line = buffer:sub(1, newline - 1)
          buffer = buffer:sub(newline + 1)
          local request = vim.json.decode(line)
          on_request(request, send, conn)
        end
      end)
    end),
    0
  )
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      vim.fn.mkdir(vim.fn.fnamemodify(socket_path, ":h"), "p")
    end,
    post_case = close_all,
    post_once = function()
      MiniTest.expect.equality(vim.fn.getftype(socket_path), "")
    end,
  },
})

T["split response and event-before-response are matched correctly"] = function()
  start_server(function(request, send, conn)
    local id = request.request_id
    if request.command[1] == "observe_property" then
      send(vim.json.encode({ error = "success", request_id = id }))
    elseif request.command[1] == "get_property" then
      send(vim.json.encode({ event = "property-change", id = 7, name = "time-pos", data = 42 }))
      local first = '{"error":"success","data":99,"request_id":' .. tostring(id)
      conn:write(first)
      vim.defer_fn(function()
        conn:write("}\n")
      end, 80)
    end
  end)
  client = ipc.new()
  local connected = false
  client:connect(socket_path, {
    on_connect = function()
      connected = true
    end,
  })
  MiniTest.expect.equality(
    wait_until(function()
      return connected
    end),
    true
  )

  local event_data = "__pending__"
  client:observe(7, "time-pos", function(data)
    event_data = data
  end)
  local get_err, get_data = "__pending__", nil
  client:send({ "get_property", "time-pos" }, function(err, data)
    get_err = err
    get_data = data
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return event_data == 42 and get_data == 99
    end),
    true
  )
  MiniTest.expect.equality(get_err, nil)
end

T["commands sent before connect are queued and flushed in order"] = function()
  local order = {}
  start_server(function(request, send)
    order[#order + 1] = request.command[1]
    send(vim.json.encode({ error = "success", data = request.command[2], request_id = request.request_id }))
  end)
  client = ipc.new()
  local results = {}
  client:send({ "get_property", "first" }, function(_, data)
    results[#results + 1] = data
  end)
  client:send({ "get_property", "second" }, function(_, data)
    results[#results + 1] = data
  end)
  client:connect(socket_path)
  MiniTest.expect.equality(
    wait_until(function()
      return #results == 2
    end),
    true
  )
  MiniTest.expect.equality(results, { "first", "second" })
  MiniTest.expect.equality(order, { "get_property", "get_property" })
end

T["pending callbacks fail with an error when the connection drops"] = function()
  start_server(function(request, _, conn)
    if request.command[1] == "get_property" then
      vim.defer_fn(function()
        conn:close()
      end, 80)
    end
  end)
  client = ipc.new()
  local connected = false
  client:connect(socket_path, {
    on_connect = function()
      connected = true
    end,
  })
  MiniTest.expect.equality(
    wait_until(function()
      return connected
    end),
    true
  )
  local pending = { called = false, err = nil }
  client:send({ "get_property", "never-answered" }, function(err)
    pending.called = true
    pending.err = err
  end)
  MiniTest.expect.equality(
    wait_until(function()
      return pending.called
    end),
    true
  )
  MiniTest.expect.equality(type(pending.err), "string")
  MiniTest.expect.equality(pending.err:find("closed", 1, true) ~= nil, true)
end

return T

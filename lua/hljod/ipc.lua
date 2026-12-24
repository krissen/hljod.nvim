-- Persistent mpv JSON IPC over a vim.uv pipe.
-- One connection per session: observe_property registrations survive
-- across commands only while the connection stays open.
---@class hljod.Ipc
---@field pipe? uv.uv_pipe_t
---@field connected boolean
---@field connecting boolean
---@field closed boolean
---@field buffer string
---@field pending table<integer, function>
---@field observers table
---@field queue { command: any[], cb?: function }[]
---@field next_id integer
---@field timer? uv.uv_timer_t
---@field on_close? function
---@field on_event? function
---@field connect_attempt integer
---@field socket_path? string
local Ipc = {}
Ipc.__index = Ipc

local DEFAULT_DELAYS = { 0, 50, 100, 200, 400, 800, 800, 800, 1000, 1000, 1500, 1500 }

---@return hljod.Ipc
function Ipc.new()
  return setmetatable({
    pipe = nil,
    connected = false,
    connecting = false,
    closed = false,
    buffer = "",
    pending = {},
    observers = {},
    queue = {},
    next_id = 1,
    timer = nil,
    on_close = nil,
    on_event = nil,
    connect_attempt = 0,
    socket_path = nil,
  }, Ipc)
end

local function invoke(cb, ...)
  if cb then
    local args = { ... }
    local count = select("#", ...)
    vim.schedule(function()
      cb(unpack(args, 1, count))
    end)
  end
end

function Ipc:_fail_pending(message)
  local pending = self.pending
  self.pending = {}
  for _, cb in pairs(pending) do
    invoke(cb, message)
  end
end

function Ipc:_handle_close()
  if self.closed then
    return
  end
  self.closed = true
  self.connected = false
  self.connecting = false
  if self.timer then
    self.timer:stop()
    self.timer:close()
    self.timer = nil
  end
  if self.pipe then
    pcall(function()
      self.pipe:read_stop()
    end)
    pcall(function()
      self.pipe:close()
    end)
    self.pipe = nil
  end
  local queue = self.queue
  self.queue = {}
  for _, item in ipairs(queue) do
    invoke(item.cb, "connection closed")
  end
  self:_fail_pending("connection closed")
  if self.on_close then
    local on_close = self.on_close ---@cast on_close -nil
    vim.schedule(on_close)
  end
end

function Ipc:_process_line(line)
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= "table" then
    return
  end
  if message.request_id and self.pending[message.request_id] then
    local cb = self.pending[message.request_id]
    self.pending[message.request_id] = nil
    if message.error == "success" then
      invoke(cb, nil, message.data)
    else
      invoke(cb, message.error or "mpv error", nil)
    end
  end
  if message.event == "property-change" and message.id and self.observers[message.id] then
    local observer = self.observers[message.id]
    vim.schedule(function()
      observer(message.data, message.name)
    end)
  elseif message.event and message.event ~= "property-change" and self.on_event then
    local on_event = self.on_event ---@cast on_event -nil
    vim.schedule(function()
      on_event(message.event, message)
    end)
  end
end

function Ipc:_start_reading()
  self.pipe:read_start(function(err, data)
    if err then
      vim.schedule(function()
        self:_handle_close()
      end)
      return
    end
    if data == nil then
      vim.schedule(function()
        self:_handle_close()
      end)
      return
    end
    self.buffer = self.buffer .. data
    while true do
      local newline = self.buffer:find("\n", 1, true)
      if not newline then
        break
      end
      local line = self.buffer:sub(1, newline - 1)
      self.buffer = self.buffer:sub(newline + 1)
      if line ~= "" then
        local captured = line
        vim.schedule(function()
          self:_process_line(captured)
        end)
      end
    end
  end)
end

function Ipc:_write_next()
  local item = table.remove(self.queue, 1)
  if not item then
    return
  end
  local request_id = self.next_id
  self.next_id = self.next_id + 1
  if item.cb then
    self.pending[request_id] = item.cb
  end
  local payload
  local ok, encoded = pcall(vim.json.encode, { command = item.command, request_id = request_id })
  if not ok then
    if item.cb then
      self.pending[request_id] = nil
      invoke(item.cb, "json encode failed: " .. tostring(encoded))
    end
    self:_write_next()
    return
  end
  payload = encoded .. "\n"
  self.pipe:write(payload, function(err)
    if err then
      vim.schedule(function()
        if self.pending[request_id] then
          local cb = self.pending[request_id]
          self.pending[request_id] = nil
          invoke(cb, "write failed: " .. tostring(err))
        end
      end)
    end
  end)
  self:_write_next()
end

--- Send a command array. cb(err, data) is optional. Commands sent before
--- the connection is up are queued FIFO and flushed on connect.
function Ipc:send(command, cb)
  if self.closed then
    invoke(cb, "connection closed")
    return
  end
  self.queue[#self.queue + 1] = { command = command, cb = cb }
  if self.connected then
    self:_write_next()
  end
end

function Ipc:_try_connect(path, callbacks, delays)
  if self.closed then
    return
  end
  self.connect_attempt = self.connect_attempt + 1
  local pipe = assert(vim.uv.new_pipe(false))
  pipe:connect(path, function(err)
    if self.closed then
      pcall(function()
        pipe:close()
      end)
      return
    end
    if err then
      pcall(function()
        pipe:close()
      end)
      local attempt = self.connect_attempt
      if attempt > #delays then
        self.connecting = false
        if callbacks.on_error then
          invoke(callbacks.on_error, "could not connect to mpv socket " .. path .. ": " .. tostring(err))
        end
        self:_handle_close()
        return
      end
      local timer = assert(vim.uv.new_timer())
      self.timer = timer
      timer:start(delays[attempt], 0, function()
        timer:close()
        if self.timer == timer then
          self.timer = nil
        end
        self:_try_connect(path, callbacks, delays)
      end)
      return
    end
    self.pipe = pipe
    self.connected = true
    self.connecting = false
    self:_start_reading()
    if callbacks.on_connect then
      invoke(callbacks.on_connect)
    end
    self:_write_next()
  end)
end

--- Connect with retry. callbacks: { on_connect, on_error, delays }.
function Ipc:connect(path, callbacks)
  callbacks = callbacks or {}
  self.socket_path = path
  self.connecting = true
  self.connect_attempt = 0
  self:_try_connect(path, callbacks, callbacks.delays or DEFAULT_DELAYS)
end

--- Register an observer and ask mpv to observe a property under id.
function Ipc:observe(id, name, cb)
  self.observers[id] = cb
  self:send({ "observe_property", id, name })
end

function Ipc:unobserve(id)
  self.observers[id] = nil
  self:send({ "unobserve_property", id })
end

function Ipc:close()
  self:_handle_close()
end

-- Probe whether something accepts connections on path (stale-socket check).
-- cb(true) when connectable, cb(false) otherwise. Runs via libuv only.
function Ipc.probe(path, cb)
  if vim.fn.getftype(path) == "" then
    vim.schedule(function()
      cb(false)
    end)
    return
  end
  local pipe = assert(vim.uv.new_pipe(false))
  local done = false
  local timer = assert(vim.uv.new_timer())
  local function finish(result)
    if done then
      return
    end
    done = true
    timer:stop()
    timer:close()
    pcall(function()
      pipe:close()
    end)
    vim.schedule(function()
      cb(result)
    end)
  end
  timer:start(1000, 0, function()
    finish(true)
  end)
  pipe:connect(path, function(err)
    finish(err == nil)
  end)
end

return Ipc

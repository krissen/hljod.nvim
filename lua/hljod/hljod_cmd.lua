-- The configured hljod command (hljod_command): the proofreading lines of a clip's JSON as hljod writes
-- them, with the pauses put in. Runs without a shell and never blocks the editor. Nothing here is needed
-- without the setting; the plugin works as it does without hljod.
local config = require("hljod.config")
local parser = require("hljod.parser")

local M = {}

--- True when a command is configured.
function M.configured()
  return config.current.hljod_command ~= nil
end

--- The program of the configured command, for messages.
function M.name()
  return config.current.hljod_command and config.current.hljod_command[1] or "hljod"
end

local function last_line(text)
  local last
  for line in (text or ""):gmatch("[^\r\n]+") do
    if line:match("%S") then
      last = line
    end
  end
  return last
end

--- Why `lines` are not a proofreading file the plugin reads, or nil when they are.
local function unreadable(lines)
  if #parser.parse_lines(lines) == 0 then
    return "its output is not a proofreading file (no timestamped lines)"
  end
  local unparsed = parser.unparsed_lines(lines)
  if #unparsed > 0 then
    return string.format("its output is not a proofreading file (line %d: %s)", unparsed[1].lnum, unparsed[1].category)
  end
  return nil
end

--- Run the command on a clip's JSON with `--write-proof -` (and `extra` arguments) and hand the result to
--- `on_done(payload, reason)` on the main loop: the output as it came (a string that ends in a newline) and
--- its lines, or nil and why not. `payload` is the bytes hljod wrote, so a file made of it is the file
--- `--write-proof FILE` would have written.
function M.proof(json_path, extra, on_done)
  local command = vim.deepcopy(config.current.hljod_command)
  local timeout = config.current.hljod_timeout
  vim.list_extend(command, { json_path, "--write-proof", "-" })
  vim.list_extend(command, extra or {})
  local function finish(payload, lines, reason)
    vim.schedule(function()
      on_done(payload, lines, reason)
    end)
  end
  local ok, err = pcall(vim.system, command, { stdin = "", timeout = math.floor(timeout * 1000) }, function(result)
    if result.code == 124 and result.signal == 15 then
      return finish(nil, nil, string.format("%s gave no answer within %s s", command[1], timeout))
    end
    -- A killed process has code 0, so the code alone would take its cut-off output.
    if result.signal ~= 0 then
      return finish(nil, nil, string.format("%s was killed by signal %d", command[1], result.signal))
    end
    local detail = last_line(result.stderr)
    if result.code ~= 0 then
      return finish(
        nil,
        nil,
        string.format("%s exited with code %d%s", command[1], result.code, detail and (": " .. detail) or "")
      )
    end
    local text = result.stdout or ""
    if not text:find("%S") then
      return finish(nil, nil, string.format("%s wrote nothing%s", command[1], detail and (": " .. detail) or ""))
    end
    if text:sub(-1) ~= "\n" then
      text = text .. "\n"
    end
    local lines = vim.split(text:sub(1, -2), "\n", { plain = true })
    local reason = unreadable(lines)
    if reason then
      return finish(nil, nil, string.format("%s: %s", command[1], reason))
    end
    finish(text, lines, nil)
  end)
  if not ok then
    -- A missing program is thrown by vim.system, not reported in a result.
    local message = tostring(err):gsub("^.-:%s*", "")
    finish(nil, nil, string.format("cannot run %s (%s)", command[1], message))
  end
end

return M

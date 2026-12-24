-- Atomic whole-file write: a temporary file next to the target, then a
-- rename. The temporary name is unique per writer (process id and random
-- suffix, created exclusively), the target's permission bits are carried
-- over so a restricted file stays restricted, and the temporary file is
-- removed on every error path.
local M = {}

local function suffix()
  local bytes = assert(vim.uv.random(4))
  local hex = bytes:gsub(".", function(char)
    return string.format("%02x", char:byte())
  end)
  return vim.uv.os_getpid() .. "." .. hex
end

--- Write text to path. A symlink is followed, so the link survives. An
--- existing file keeps its permission bits; a new one gets the default for
--- a new file. Returns true, or nil and a message.
function M.write(path, text)
  local target = vim.uv.fs_realpath(path) or path
  local stat = vim.uv.fs_stat(target)
  local tmp = target .. ".tmp." .. suffix()
  -- Owner-only until the final mode is set, when the file already exists.
  local fd, open_err = vim.uv.fs_open(tmp, "wx", stat and 384 or 438)
  if not fd then
    return nil, tostring(open_err)
  end
  local function fail(message)
    vim.uv.fs_close(fd)
    vim.uv.fs_unlink(tmp)
    return nil, tostring(message)
  end
  local written, write_err = vim.uv.fs_write(fd, text, 0)
  if not written or written < #text then
    return fail(write_err or "short write")
  end
  if stat then
    local ok, chmod_err = vim.uv.fs_fchmod(fd, stat.mode % 4096)
    if not ok then
      return fail(chmod_err)
    end
  end
  local closed, close_err = vim.uv.fs_close(fd)
  if not closed then
    vim.uv.fs_unlink(tmp)
    return nil, tostring(close_err)
  end
  local renamed, rename_err = vim.uv.fs_rename(tmp, target)
  if not renamed then
    vim.uv.fs_unlink(tmp)
    return nil, tostring(rename_err)
  end
  return true
end

return M

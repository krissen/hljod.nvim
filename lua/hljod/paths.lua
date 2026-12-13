-- Path normalization at plugin entry points.
local M = {}

--- Normalize a path: absolute, and realpath-resolved when the target exists.
--- Returns nil for nil/empty input.
function M.normalize(path)
  if path == nil or path == "" then
    return nil
  end
  local abs = vim.fn.fnamemodify(path, ":p")
  -- fnamemodify(":p") may keep a trailing slash for dirs; strip for files.
  if #abs > 1 and abs:sub(-1) == "/" then
    abs = abs:sub(1, -2)
  end
  local uv = vim.uv or vim.loop
  local real = uv.fs_realpath(abs)
  if real and real ~= "" then
    return real
  end
  -- If the file does not exist (yet), resolve the parent directory so
  -- symlinked dirs (e.g. /tmp -> /private/tmp on macOS) still yield the
  -- same canonical path.
  local parent = vim.fn.fnamemodify(abs, ":h")
  local base = vim.fn.fnamemodify(abs, ":t")
  local real_parent = uv.fs_realpath(parent)
  if real_parent and real_parent ~= "" and base ~= "" then
    return real_parent .. "/" .. base
  end
  return abs
end

return M

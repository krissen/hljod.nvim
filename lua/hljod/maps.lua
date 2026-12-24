-- Buffer-local mappings the plugin sets and takes away again. A mapping that the user or another
-- plugin has put on the same key after ours is theirs: taking ours away must never take theirs.
local M = {}

local function key_lhs(lhs)
  return vim.api.nvim_replace_termcodes(lhs, true, true, true)
end

--- The buffer-local mapping of `bufnr` on `lhs` in `mode` (a nvim_buf_get_keymap entry), or nil.
function M.find(bufnr, mode, lhs)
  local wanted = key_lhs(lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    local mlhs = m.lhsraw or m.lhs or ""
    if key_lhs(mlhs) == wanted or key_lhs(m.lhs or "") == wanted then
      return m
    end
  end
  return nil
end

--- Take away the buffer-local mapping on `lhs` when `is_ours(mapping)` says it is the one the plugin
--- set. Returns "ours" when it was taken away, "gone" when there is no mapping on the key (the
--- user has deleted ours), and "theirs" when another mapping stands there and was left alone.
function M.delete_ours(bufnr, mode, lhs, is_ours)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return "gone"
  end
  local found = M.find(bufnr, mode, lhs)
  if not found then
    return "gone"
  end
  if not is_ours(found) then
    return "theirs"
  end
  pcall(vim.api.nvim_buf_del_keymap, bufnr, mode, lhs)
  return "ours"
end

--- `is_ours` for a mapping set with a Lua callback: the callback is the very function.
function M.by_callback(callback)
  return function(found)
    return found.callback == callback
  end
end

return M

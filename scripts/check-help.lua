-- `make check-help`: :helptags over a copy of doc/, so that no doc/tags is written in the tree.
-- A duplicate tag fails. The copy lies in Neovim's own temporary directory, gone when it exits.
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
for _, file in ipairs(vim.fn.glob("doc/*.txt", false, true)) do
  assert(vim.uv.fs_copyfile(file, dir .. "/" .. vim.fs.basename(file)))
end
vim.cmd.helptags(dir)

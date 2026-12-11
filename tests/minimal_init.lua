-- Minimal init for headless tests: repo root on runtimepath, plus
-- mini.nvim (for mini.test) located from env, deps/, or the lazy path.
vim.opt.runtimepath:prepend(vim.fn.getcwd())

local candidates = {}
if vim.env.HLJOD_MINI_NVIM and vim.env.HLJOD_MINI_NVIM ~= "" then
  candidates[#candidates + 1] = vim.env.HLJOD_MINI_NVIM
end
candidates[#candidates + 1] = vim.fn.getcwd() .. "/deps/mini.nvim"
candidates[#candidates + 1] = vim.fn.stdpath("data") .. "/lazy/mini.nvim"

local found = false
for _, candidate in ipairs(candidates) do
  if vim.fn.isdirectory(candidate) == 1 then
    vim.opt.runtimepath:append(candidate)
    found = true
    break
  end
end

if not found then
  error("hljod: mini.nvim (mini.test) not found; set HLJOD_MINI_NVIM or run `make deps/mini.nvim`")
end

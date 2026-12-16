-- Times the word and sentence keys (hljod.motions) on a long transcript, so a slow key shows up
-- before it makes holding `w` down feel slow.
-- Usage: nvim --headless --noplugin -u NONE -l scripts/bench-motions.lua [lines=4000] [presses=2000] [max_ms]
-- Prints one line per scenario: the milliseconds of the first key after the buffer was changed (the
-- buffer is read again), and the mean and the slowest key when it is held down (`presses` of them,
-- the buffer not changed). With max_ms the exit status is 1 when a mean is above it.
-- Scenarios: w, e, b, ), ( and the operators dw and d). An operator changes the buffer, so every
-- press of it reads the buffer again: its figure is the cost of a key after a change.
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local motions = require("hljod.motions")

local lines = tonumber(arg[1]) or 4000
local presses = tonumber(arg[2]) or 2000
local limit = tonumber(arg[3])

local text = {
  "Ja, den första var jag med på. Ja, precis. Det tyckte jag var kul.",
  "Och sen två besök, eller tre stycken (2 s) kanske. Nej... vet inte",
  "Åke sa att det blev bra, men jag vet inte riktigt vad han menade med det.",
}
local buffer = {}
for index = 1, lines do
  buffer[index] = ("[%02d:%02d.00] SPEAKER_%02d: %s"):format(
    math.floor(index / 60) % 100,
    index % 60,
    index % 2,
    text[index % #text + 1]
  )
end

vim.cmd("enew!")
vim.bo.swapfile = false
vim.api.nvim_buf_set_lines(0, 0, -1, false, buffer)
motions.attach(0)

local function typed(keys)
  return vim.api.nvim_replace_termcodes(keys, true, false, true)
end

local function ms(from)
  return (vim.uv.hrtime() - from) / 1e6
end

local slow = false
for _, keys in ipairs({ "w", "e", "b", ")", "(", "dw", "d)" }) do
  vim.api.nvim_buf_set_lines(0, 0, -1, false, buffer)
  local back = keys == "b" or keys == "("
  vim.api.nvim_win_set_cursor(0, back and { lines, 40 } or { 1, 30 })
  vim.api.nvim_buf_set_lines(0, 0, 1, false, { buffer[1] }) -- a change: the first key reads the buffer
  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(typed(keys), "tx", false)
  local first = ms(start)
  local total, worst = 0, 0
  for _ = 1, presses do
    if keys:sub(1, 1) == "d" then
      vim.api.nvim_win_set_cursor(0, { 1 + math.random(lines - 1), 30 })
    end
    start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(typed(keys), "tx", false)
    local took = ms(start)
    total = total + took
    worst = math.max(worst, took)
  end
  local mean = total / presses
  print(
    ("%-3s %5d lines  first after a change %7.2f ms   held down: mean %6.3f ms, slowest %6.2f ms"):format(
      keys,
      lines,
      first,
      mean,
      worst
    )
  )
  if limit and mean > limit then
    slow = true
  end
end
vim.cmd(slow and "cquit" or "qa!")

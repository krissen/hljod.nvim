local waveform = require("hljod.waveform")
local config = require("hljod.config")

local T = MiniTest.new_set()

local function s16(...)
  local bytes = {}
  for _, value in ipairs({ ... }) do
    local unsigned = value
    if unsigned < 0 then
      unsigned = unsigned + 65536
    end
    bytes[#bytes + 1] = string.char(unsigned % 256, math.floor(unsigned / 256))
  end
  return table.concat(bytes)
end

T["peaks_from_raw takes max absolute per bucket"] = function()
  local data = s16(0, 1000, -2000, 500, 30000, -100, 0, 0)
  local peaks, peak_max = waveform.peaks_from_raw(data, 1000, 0.002)
  MiniTest.expect.equality(peaks, { 1000, 2000, 30000, 0 })
  MiniTest.expect.equality(peak_max, 30000)
end

T["bucketizer carries an odd byte across chunk boundaries"] = function()
  local bucketizer = waveform.new_bucketizer(1000, 0.002)
  local data = s16(100, -5000, 42)
  bucketizer:feed(data:sub(1, 3))
  bucketizer:feed(data:sub(4))
  local peaks, peak_max = bucketizer:finish()
  MiniTest.expect.equality(peaks, { 5000, 42 })
  MiniTest.expect.equality(peak_max, 5000)
end

T["column_for_time and time_for_column are inverses inside the view"] = function()
  MiniTest.expect.equality(waveform.column_for_time(10, 10, 120, 160), 0)
  MiniTest.expect.equality(waveform.column_for_time(70, 10, 120, 160), 80)
  MiniTest.expect.equality(waveform.time_for_column(80, 10, 120, 160), 70)
  MiniTest.expect.equality(waveform.column_for_time(9.9, 10, 120, 160), nil)
  MiniTest.expect.equality(waveform.column_for_time(130, 10, 120, 160), nil)
end

T["render stacks two rows into sixteen levels"] = function()
  local peaks = {}
  for i = 1, 1200 do
    peaks[i] = 32768
  end
  local rendered = waveform.render(peaks, 32768, {
    width = 16,
    rows = 2,
    span_rows = 1,
    time_rows = 1,
    view_start = 0,
    view_seconds = 8,
    bucket_seconds = 0.1,
    pos = 4,
    loop_a = 2,
    loop_b = 6,
  })
  MiniTest.expect.equality(rendered.waveform[1], "████████████████")
  MiniTest.expect.equality(rendered.waveform[2], "████████████████")
  MiniTest.expect.equality(rendered.span, "    ━━━━━━━━    ")
  MiniTest.expect.equality(rendered.time:find("▲00:04", 1, true) ~= nil, true)
end

T["char_to_byte_col converts character columns to byte columns"] = function()
  -- ▁ and █ are 3 bytes, space is 1 byte: char col 3 in "▁ █x" is byte 7.
  MiniTest.expect.equality(waveform.char_to_byte_col("▁ █x", 0), 0)
  MiniTest.expect.equality(waveform.char_to_byte_col("▁ █x", 1), 3)
  MiniTest.expect.equality(waveform.char_to_byte_col("▁ █x", 3), 7)
  MiniTest.expect.equality(waveform.char_to_byte_col("▁ █x", 4), 8)
  MiniTest.expect.equality(waveform.char_to_byte_col("▁ █x", 99), 8)
end

T["render one row maps silence to the lowest block"] = function()
  local rendered = waveform.render({ 0, 0, 0, 0 }, 0, {
    width = 4,
    rows = 1,
    span_rows = 0,
    time_rows = 0,
    view_start = 0,
    view_seconds = 4,
    bucket_seconds = 1,
  })
  MiniTest.expect.equality(rendered.waveform[1], "▁▁▁▁")
  MiniTest.expect.equality(rendered.span, nil)
  MiniTest.expect.equality(rendered.time, nil)
end

T["render does not leak the next column's bucket (D10)"] = function()
  local rendered = waveform.render({ 0, 100, 0, 100 }, 100, {
    width = 4,
    rows = 1,
    span_rows = 0,
    time_rows = 0,
    view_start = 0,
    view_seconds = 4,
    bucket_seconds = 1,
  })
  MiniTest.expect.equality(rendered.waveform[1], "▁█▁█")
end

T["compute_peaks finishes after stdout EOF with all buckets (D6)"] = function()
  config.setup({})
  local done = false
  local peaks, peak_max, err = nil, nil, "pending"
  waveform.compute_peaks("tests/fixtures/samtal/samtal.mp3", function(p, m, e)
    peaks, peak_max, err = p, m, e
    done = true
  end)
  MiniTest.expect.equality(
    vim.wait(15000, function()
      return done
    end, 50),
    true
  )
  MiniTest.expect.equality(err, nil)
  MiniTest.expect.equality(#peaks >= 625 and #peaks <= 635, true)
  MiniTest.expect.equality(peak_max > 0, true)
end

return T

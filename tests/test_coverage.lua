-- Coverage sidecar, pure parts: span file, union, status derivation,
-- tolerance, speed threshold, malformed lines, span tracker.

local coverage = require("hljod.coverage")
local config = require("hljod.config")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function span(start, end_, speed)
  return { start = start, ["end"] = end_, speed = speed or 1 }
end

local function statuses(result)
  local out = {}
  for _, entry in ipairs(result.segments) do
    out[#out + 1] = entry.status
  end
  return out
end

T["merge"] = MiniTest.new_set()

T["merge"]["joins overlapping and touching intervals"] = function()
  eq(coverage.merge({ { 5, 8 }, { 0, 3 }, { 2, 4 }, { 4, 5 } }), { { 0, 8 } })
end

T["merge"]["keeps separate intervals apart"] = function()
  eq(coverage.merge({ { 10, 12 }, { 0, 3 } }), { { 0, 3 }, { 10, 12 } })
end

T["merge"]["gap joins intervals closer than the gap only"] = function()
  eq(coverage.merge({ { 0, 3 }, { 3.04, 5 } }, 0.05), { { 0, 5 } })
  eq(coverage.merge({ { 0, 3 }, { 3.2, 5 } }, 0.05), { { 0, 3 }, { 3.2, 5 } })
end

T["merge"]["does not change its input"] = function()
  local input = { { 5, 6 }, { 0, 7 } }
  coverage.merge(input)
  eq(input, { { 5, 6 }, { 0, 7 } })
end

T["segment_spans"] = MiniTest.new_set()

T["segment_spans"]["are sorted and end where the next starts"] = function()
  local out = coverage.segment_spans({ { start = 10 }, { start = 0 }, { start = 5 } }, { duration = 30 })
  eq(out, {
    { index = 2, start = 0, end_ = 5 },
    { index = 3, start = 5, end_ = 10 },
    { index = 1, start = 10, end_ = 30 },
  })
end

T["segment_spans"]["the last ends after last_seconds without a usable duration"] = function()
  eq(coverage.segment_spans({ { start = 4 } }, { last_seconds = 7 })[1].end_, 11)
  eq(coverage.segment_spans({ { start = 4 } }, { duration = 3 })[1].end_, 14)
end

T["segment_spans"]["equal starts keep file order, the first one is empty"] = function()
  local out = coverage.segment_spans({ { start = 5 }, { start = 5 } }, { duration = 9 })
  eq({ out[1].index, out[1].end_, out[2].index, out[2].end_ }, { 1, 5, 2, 9 })
end

T["derive"] = MiniTest.new_set()

local segments = { { start = 0 }, { start = 5 }, { start = 10 } }

T["derive"]["marks covered segments avlyssnad and the rest ogranskad"] = function()
  local result = coverage.derive(segments, { span(0, 10) }, { duration = 15 })
  eq(statuses(result), { "avlyssnad", "avlyssnad", "ogranskad" })
  eq(result.listened_seconds, 10)
  eq(result.total_seconds, 15)
  eq(math.floor(result.percent + 0.5), 67)
end

T["derive"]["a partly covered segment is ogranskad"] = function()
  local result = coverage.derive(segments, { span(0, 7) }, { duration = 15 })
  eq(statuses(result), { "avlyssnad", "ogranskad", "ogranskad" })
end

T["derive"]["spans that together cover a segment count"] = function()
  local result = coverage.derive(segments, { span(5, 7), span(6.5, 10) }, { duration = 15 })
  eq(statuses(result), { "ogranskad", "avlyssnad", "ogranskad" })
end

T["derive"]["tolerance at each edge"] = function()
  local inside = coverage.derive(segments, { span(0.04, 4.96) }, { duration = 15 })
  eq(statuses(inside)[1], "avlyssnad")
  local outside = coverage.derive(segments, { span(0.06, 5) }, { duration = 15 })
  eq(statuses(outside)[1], "ogranskad")
  local outside_end = coverage.derive(segments, { span(0, 4.94) }, { duration = 15 })
  eq(statuses(outside_end)[1], "ogranskad")
end

T["derive"]["a gap inside the tolerance does not break coverage"] = function()
  local result = coverage.derive(segments, { span(0, 2.5), span(2.53, 5) }, { duration = 15 })
  eq(statuses(result)[1], "avlyssnad")
  local wide = coverage.derive(segments, { span(0, 2.5), span(2.7, 5) }, { duration = 15 })
  eq(statuses(wide)[1], "ogranskad")
end

T["derive"]["spans above the speed threshold do not count"] = function()
  local fast = { span(0, 15, 1.5) }
  eq(statuses(coverage.derive(segments, fast, { duration = 15, max_speed = 1.25 })), {
    "ogranskad",
    "ogranskad",
    "ogranskad",
  })
  eq(statuses(coverage.derive(segments, fast, { duration = 15, max_speed = 1.5 })), {
    "avlyssnad",
    "avlyssnad",
    "avlyssnad",
  })
  eq(coverage.derive(segments, { span(0, 15, 1.25) }, { duration = 15, max_speed = 1.25 }).percent, 100)
  -- false is no limit; nil falls back to the default 1.5
  eq(coverage.derive(segments, { span(0, 15, 4) }, { duration = 15, max_speed = false }).percent, 100)
  eq(coverage.derive(segments, { span(0, 15, 1.5) }, { duration = 15 }).percent, 100)
  eq(coverage.derive(segments, { span(0, 15, 1.6) }, { duration = 15 }).percent, 0)
end

T["derive"]["last segment ends at the fallback without a duration"] = function()
  local result = coverage.derive(segments, { span(0, 15) }, { last_seconds = 10 })
  eq(result.total_seconds, 20)
  eq(statuses(result)[3], "ogranskad")
  local covered = coverage.derive(segments, { span(0, 20) }, { last_seconds = 10 })
  eq(statuses(covered)[3], "avlyssnad")
end

T["derive"]["a duration not past the last start falls back"] = function()
  local result = coverage.derive(segments, {}, { duration = 4, last_seconds = 10 })
  eq(result.total_seconds, 20)
end

T["derive"]["unsorted segments and results keep the original index"] = function()
  local result = coverage.derive({ { start = 10 }, { start = 0 }, { start = 5 } }, { span(0, 5) }, { duration = 15 })
  eq(result.segments[1].index, 2)
  eq(result.segments[1].status, "avlyssnad")
  eq(result.segments[3].index, 1)
end

T["derive"]["no segments gives no percent"] = function()
  local result = coverage.derive({}, { span(0, 5) }, {})
  eq(result.percent, nil)
  eq(result.total_seconds, 0)
end

T["derive"]["no spans means nothing is listened"] = function()
  local result = coverage.derive(segments, {}, { duration = 15 })
  eq(result.percent, 0)
end

T["file"] = MiniTest.new_set()

local function temp_file()
  return vim.fn.tempname() .. "_coverage.jsonl"
end

T["file"]["append writes one line per span and keeps earlier lines"] = function()
  local path = temp_file()
  local created = "2026-12-14T10:00:00Z"
  eq(coverage.append(path, { start = 1.5, ["end"] = 3, speed = 1, mode = "play", created = created }), true)
  eq(coverage.append(path, { start = 10, ["end"] = 12.25, speed = 1.5, mode = "loop", created = created }), true)
  local lines = vim.fn.readfile(path)
  eq(#lines, 2)
  eq(lines[1], '{"start":1.5,"end":3,"speed":1,"mode":"play","created":"2026-12-14T10:00:00Z"}')
  local spans, skipped = coverage.read(path)
  eq(skipped, 0)
  eq(#spans, 2)
  eq(spans[2]["end"], 12.25)
  eq(spans[2].speed, 1.5)
  eq(spans[2].mode, "loop")
  vim.fn.delete(path)
end

T["file"]["append after a partial last line starts a new line"] = function()
  local path = temp_file()
  local handle = assert(io.open(path, "w"))
  handle:write('{"start":0,"end":5,"speed":1,"mode":"play","created":"x"}\n{"start":5,"end":')
  handle:close()
  eq(coverage.append(path, { start = 10, ["end"] = 12, speed = 1, mode = "play", created = "x" }), true)
  local spans, skipped = coverage.read(path)
  eq(skipped, 1)
  eq(#spans, 2)
  eq(spans[2].start, 10)
  vim.fn.delete(path)
end

T["file"]["a missing file reads as empty"] = function()
  local spans, skipped = coverage.read(temp_file())
  eq(spans, {})
  eq(skipped, 0)
end

T["file"]["append reports an unwritable path"] = function()
  local ok, err = coverage.append("/nonexistent-dir-hljod/coverage.jsonl", { start = 0, ["end"] = 1, speed = 1 })
  eq(ok, nil)
  eq(type(err), "string")
end

T["file"]["append reports a failure at close"] = function()
  local path = temp_file()
  local orig_open = io.open
  rawset(io, "open", function(p, mode)
    local handle = orig_open(p, mode)
    return {
      write = function(_, data)
        return handle:write(data)
      end,
      close = function()
        handle:close()
        return nil, "ENOSPC: no space left on device"
      end,
    }
  end)
  local ok, err = coverage.append(path, { start = 0, ["end"] = 1, speed = 1, mode = "play", created = "x" })
  rawset(io, "open", orig_open)
  eq(ok, nil)
  eq(err, "ENOSPC: no space left on device")
end

T["file"]["malformed lines are skipped and counted"] = function()
  local path = temp_file()
  vim.fn.writefile({
    '{"start":0,"end":5,"speed":1,"mode":"play","created":"x"}',
    "not json at all",
    '{"start":5,"end":',
    "[1,2,3]",
    '{"start":9,"end":8,"speed":1}',
    '{"start":1,"end":2}',
    "",
    '{"start":10,"end":15,"speed":1,"mode":"play","created":"x"}',
  }, path)
  local spans, skipped = coverage.read(path)
  eq(#spans, 2)
  eq(skipped, 5)
  eq(spans[2].start, 10)
  vim.fn.delete(path)
end

T["tracker"] = MiniTest.new_set()

local function feed(tracker, positions, speed, mode)
  local closed = {}
  for _, pos in ipairs(positions) do
    for _, span_ in ipairs(coverage.track(tracker, pos, speed or 1, mode or "play")) do
      closed[#closed + 1] = span_
    end
  end
  return closed
end

local function sp(start, end_, speed, mode)
  return { start = start, ["end"] = end_, speed = speed or 1, mode = mode or "play" }
end

T["tracker"]["extends while positions advance within the limit"] = function()
  local tracker = coverage.new_tracker()
  eq(feed(tracker, { 10, 10.4, 10.9, 11.5 }), {})
  eq(coverage.close(tracker), sp(10, 11.5))
  eq(coverage.close(tracker), nil)
end

T["tracker"]["a forward jump beyond the limit closes the span"] = function()
  local tracker = coverage.new_tracker()
  eq(feed(tracker, { 10, 11, 14, 15 }), { sp(10, 11) })
  eq(coverage.close(tracker), sp(14, 15))
end

T["tracker"]["a backward step of any size closes the span"] = function()
  for _, back in ipairs({ 0.2, 0.05, 6 }) do
    local tracker = coverage.new_tracker()
    local closed = feed(tracker, { 10, 11, 11 - back, 12 - back })
    eq(closed, { sp(10, 11) })
    eq(coverage.close(tracker), sp(11 - back, 12 - back))
  end
end

T["tracker"]["a backward step within the epsilon is jitter"] = function()
  local tracker = coverage.new_tracker()
  eq(feed(tracker, { 10, 11, 10.998, 12 }), {})
  eq(coverage.close(tracker), sp(10, 12))
end

T["tracker"]["a seek event closes at the last position and ignores positions until restart"] = function()
  local tracker = coverage.new_tracker()
  feed(tracker, { 10, 10.05, 10.1 })
  eq(coverage.on_seek(tracker), sp(10, 10.1))
  -- A position in flight across the seek, then the landing and the restart.
  eq(feed(tracker, { 10.12, 10.7 }), {})
  coverage.on_restart(tracker)
  eq(feed(tracker, { 10.7, 10.75 }), {})
  eq(coverage.close(tracker), sp(10.7, 10.75))
end

T["tracker"]["a seek event with no open span closes nothing"] = function()
  local tracker = coverage.new_tracker()
  eq(coverage.on_seek(tracker), nil)
end

T["tracker"]["resume opens only from a position seen after the seek"] = function()
  local tracker = coverage.new_tracker()
  coverage.observe(tracker)
  coverage.on_seek(tracker)
  -- pause=false before the post-seek position: the old one is stale.
  coverage.resume(tracker, 4.2, 1, "play")
  eq(coverage.close(tracker), nil)
  eq(tracker.span, nil)
  coverage.observe(tracker)
  coverage.resume(tracker, 5, 1, "play")
  eq(tracker.span ~= nil, true)
  eq(tracker.span.start, 5)
end

T["tracker"]["the limit scales with the speed"] = function()
  local tracker = coverage.new_tracker()
  eq(feed(tracker, { 10, 11.9, 13.8 }, 2), {})
  eq(#feed(tracker, { 16 }, 2), 1)
end

T["tracker"]["loop off without a seek shares one boundary"] = function()
  local tracker = coverage.new_tracker()
  feed(tracker, { 10, 10.5, 11 }, 1, "loop")
  eq(feed(tracker, { 11.4 }, 1, "play"), { sp(10, 11.4, 1, "loop") })
  feed(tracker, { 11.8 }, 1, "play")
  eq(coverage.close(tracker), sp(11.4, 11.8))
end

T["tracker"]["speed up bridges the interval with the faster speed"] = function()
  local tracker = coverage.new_tracker()
  feed(tracker, { 10, 10.5, 11 }, 1)
  eq(feed(tracker, { 11.5 }, 1.5), { sp(10, 11) })
  feed(tracker, { 12 }, 1.5)
  eq(coverage.close(tracker), sp(11, 12, 1.5))
end

T["tracker"]["speed down bridges the interval with the faster speed"] = function()
  local tracker = coverage.new_tracker()
  feed(tracker, { 10, 11, 12 }, 1.5)
  eq(feed(tracker, { 12.5 }, 1), { sp(10, 12.5, 1.5) })
  feed(tracker, { 13 }, 1)
  eq(coverage.close(tracker), sp(12.5, 13))
end

T["tracker"]["zero-length spans are not written"] = function()
  local tracker = coverage.new_tracker()
  coverage.track(tracker, 10, 1, "play")
  eq(coverage.close(tracker), nil)
  coverage.track(tracker, 10, 1, "play")
  coverage.track(tracker, 10, 1, "play")
  eq(coverage.close(tracker), nil)
end

T["tracker"]["times are rounded to milliseconds"] = function()
  local tracker = coverage.new_tracker()
  coverage.track(tracker, 1.23456, 1, "play")
  coverage.track(tracker, 2.00049, 1, "play")
  local closed = coverage.close(tracker)
  eq(closed.start, 1.235)
  eq(closed["end"], 2)
end

T["config"] = MiniTest.new_set()

T["config"]["coverage_max_speed defaults to 1.5, accepts false and is validated"] = function()
  eq(config.defaults.coverage_max_speed, 1.5)
  eq(config.setup({}).coverage_max_speed, 1.5)
  eq(config.setup({ coverage_max_speed = false }).coverage_max_speed, false)
  eq(pcall(config.setup, { coverage_max_speed = true }), false)
  eq(config.setup({ coverage_max_speed = 1.5 }).coverage_max_speed, 1.5)
  eq(pcall(config.setup, { coverage_max_speed = 0 }), false)
  eq(pcall(config.setup, { coverage_max_speed = "fast" }), false)
  config.setup({})
end

T["config"]["derive_paths names the coverage file next to the proofreading file"] = function()
  config.setup({})
  local derived = config.derive_paths("/tmp/hljod-cov-dir/clip_proof.txt")
  eq(vim.fn.fnamemodify(derived.coverage, ":t"), "clip_coverage.jsonl")
end

return T

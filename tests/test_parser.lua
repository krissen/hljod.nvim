local parser = require("hljod.parser")

local T = MiniTest.new_set()

T["parse_line parses timestamp, speaker and text"] = function()
  local segment = parser.parse_line("[01:23.45] SPEAKER_00: hello: world")
  MiniTest.expect.equality(segment.start, 83.45)
  MiniTest.expect.equality(segment.speaker, "SPEAKER_00")
  MiniTest.expect.equality(segment.text, "hello: world")
  MiniTest.expect.equality(segment.text_col0, #"[01:23.45] SPEAKER_00: ")
end

T["parse_line accepts minutes over 59 and three fraction digits"] = function()
  local segment = parser.parse_line("[75:10.500] SPEAKER_01: late")
  MiniTest.expect.equality(segment.start, 4510.5)
  MiniTest.expect.equality(segment.speaker, "SPEAKER_01")
end

T["parse_line without speaker keeps the whole rest as text"] = function()
  local segment = parser.parse_line("[00:05.00] just text here")
  MiniTest.expect.equality(segment.speaker, "")
  MiniTest.expect.equality(segment.text, "just text here")
end

T["parse_line rejects non-segment lines"] = function()
  MiniTest.expect.equality(parser.parse_line(""), nil)
  MiniTest.expect.equality(parser.parse_line("plain text"), nil)
  MiniTest.expect.equality(parser.parse_line("[00:05] no fraction"), nil)
end

T["parse_lines keeps line numbers and skips blanks"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] A: one",
    "",
    "not a segment",
    "[00:10.00] B: two",
  })
  MiniTest.expect.equality(#segments, 2)
  MiniTest.expect.equality(segments[1].lnum, 1)
  MiniTest.expect.equality(segments[2].lnum, 4)
end

T["line_for_time covers first, last, between and before-first"] = function()
  local segments = parser.parse_lines({
    "[00:00.00] A: one",
    "[00:10.00] B: two",
    "[00:20.00] A: three",
  })
  local table_ = parser.build_time_table(segments)
  MiniTest.expect.equality(parser.line_for_time(table_, 0).lnum, 1)
  MiniTest.expect.equality(parser.line_for_time(table_, 9.99).lnum, 1)
  MiniTest.expect.equality(parser.line_for_time(table_, 10).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 19.5).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 999).lnum, 3)
  MiniTest.expect.equality(parser.line_for_time(table_, -1), nil)
end

T["build_time_table sorts by start but keeps buffer line numbers"] = function()
  local segments = parser.parse_lines({
    "[00:20.00] A: three",
    "[00:00.00] A: one",
    "[00:10.00] B: two",
  })
  local table_ = parser.build_time_table(segments)
  MiniTest.expect.equality(parser.line_for_time(table_, 5).lnum, 2)
  MiniTest.expect.equality(parser.line_for_time(table_, 15).lnum, 3)
  MiniTest.expect.equality(parser.line_for_time(table_, 25).lnum, 1)
end

return T

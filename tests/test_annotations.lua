-- Annotation sidecar, pure parts: selector, encode/decode, validation,
-- whole-file rewrite, code list.

local annotations = require("hljod.annotations")

local eq = MiniTest.expect.equality
local helpers = dofile("tests/helpers.lua")

local T = MiniTest.new_set()

local BASE = 1765789920 -- 2025-12-15T09:12:00Z

local function make(opts)
  local base =
    { motivation = "tagging", start = 12.5, end_ = 47.25, value = "trygghet", source = "clip.wav", time = BASE }
  local merged = vim.tbl_extend("force", base, opts or {})
  if merged.point then
    merged.end_ = nil
  end
  return assert(annotations.new(merged))
end

T["selector"] = MiniTest.new_set()

T["selector"]["accepts a point and a span in plain seconds"] = function()
  local start, end_ = annotations.parse_selector("t=61.2")
  eq({ start, end_ }, { 61.2 })
  start, end_ = annotations.parse_selector("t=12.5,47.25")
  eq({ start, end_ }, { 12.5, 47.25 })
  start, end_ = annotations.parse_selector("t=0,3")
  eq({ start, end_ }, { 0, 3 })
end

T["selector"]["rejects every other form"] = function()
  for _, value in ipairs({
    "t=npt:5",
    "t=npt:5,10",
    "t=00:00:05",
    "t=1:05",
    "t=5.1234",
    "t=5.",
    "t=.5",
    "t=-1",
    "t=5,5",
    "t=5,3",
    "t=5,",
    "t=,5",
    "t=5,6,7",
    "t=",
    "t=1e3",
    "xywh=1,2,3,4",
    "",
    "5,6",
  }) do
    eq(annotations.parse_selector(value), nil, { fail_reason = value })
  end
  eq(annotations.parse_selector(nil), nil)
  eq(annotations.parse_selector(5), nil)
end

T["selector"]["format rounds to milliseconds and trims zeros"] = function()
  eq(annotations.format_selector(12.5, 47.25), "t=12.5,47.25")
  eq(annotations.format_selector(61.2), "t=61.2")
  eq(annotations.format_selector(3, 4), "t=3,4")
  eq(annotations.format_selector(1.23456, 2.0004), "t=1.235,2")
end

T["new"] = MiniTest.new_set()

T["new"]["a bookmark is a point without body"] = function()
  local annotation = make({ motivation = "bookmarking", point = true, value = nil })
  eq(annotation.end_, nil)
  eq(annotation.obj.body, nil)
  eq(annotation.obj.target.selector.value, "t=12.5")
end

T["new"]["a bookmark may be a span"] = function()
  local annotation = make({ motivation = "bookmarking", value = nil })
  eq(annotation.obj.target.selector.value, "t=12.5,47.25")
end

T["new"]["tags and comments carry the text with their purpose"] = function()
  local tag = make()
  eq(tag.obj.body, { type = "TextualBody", purpose = "tagging", value = "trygghet" })
  local comment = make({ motivation = "commenting", value = "Ironiskt menat?" })
  eq(comment.obj.body, { type = "TextualBody", purpose = "commenting", value = "Ironiskt menat?" })
end

T["new"]["a tag or comment needs a span"] = function()
  local annotation, why = annotations.new({ motivation = "tagging", start = 5, value = "x", source = "c.wav" })
  eq(annotation, nil)
  eq(why, "a tag or comment needs a span")
  eq((annotations.new({ motivation = "commenting", start = 5, source = "c.wav" })), nil)
end

T["new"]["an empty or reversed span is refused"] = function()
  eq((annotations.new({ motivation = "tagging", start = 5, end_ = 5, value = "x", source = "c.wav" })), nil)
  eq((annotations.new({ motivation = "tagging", start = 5, end_ = 4.9999, value = "x", source = "c.wav" })), nil)
end

T["new"]["id is a random urn:uuid v4, created is UTC to the second"] = function()
  local a, b = make(), make()
  eq(
    a.obj.id:match("^urn:uuid:%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil,
    true
  )
  eq(a.obj.id ~= b.obj.id, true)
  eq(a.obj.created, "2025-12-15T09:12:00Z")
  eq(a.obj.modified, nil)
end

T["new"]["creator only when set"] = function()
  eq(make({ creator = "" }).obj.creator, nil)
  eq(make({ creator = nil }).obj.creator, nil)
  eq(make({ creator = "KN" }).obj.creator, { type = "Person", nickname = "KN" })
end

T["encode"] = MiniTest.new_set()

T["encode"]["writes the documented key order"] = function()
  local annotation = make({ id = "urn:uuid:3f1c0000-0000-4000-8000-000000000000", creator = "KN" })
  eq(
    annotations.encode(annotation),
    '{"@context":"http://www.w3.org/ns/anno.jsonld","id":"urn:uuid:3f1c0000-0000-4000-8000-000000000000",'
      .. '"type":"Annotation","motivation":"tagging","created":"2025-12-15T09:12:00Z",'
      .. '"creator":{"type":"Person","nickname":"KN"},'
      .. '"body":{"type":"TextualBody","purpose":"tagging","value":"trygghet"},'
      .. '"target":{"source":"clip.wav","selector":{"type":"FragmentSelector",'
      .. '"conformsTo":"http://www.w3.org/TR/media-frags/","value":"t=12.5,47.25"}}}'
  )
end

T["encode"]["a bookmark has no body"] = function()
  local line = annotations.encode(make({ motivation = "bookmarking", point = true, value = nil }))
  eq(line:find('"body"', 1, true), nil)
  eq(line:find('"value":"t=12.5"', 1, true) ~= nil, true)
end

T["encode"]["round trip keeps text byte for byte"] = function()
  local text = 'Ironiskt "menat"? \\ / åäö é\204\129 jfr 03:10.'
  local line = annotations.encode(make({ motivation = "commenting", value = text }))
  local decoded = assert(annotations.decode_line(line))
  eq(decoded.obj.body.value, text)
  eq(line:find("\n", 1, true), nil)
end

T["decode"] = MiniTest.new_set()

local function line_with(mutate)
  local obj = vim.json.decode(annotations.encode(make({ id = "urn:uuid:aaaaaaaa-0000-4000-8000-000000000000" })))
  mutate(obj)
  return vim.json.encode(obj)
end

T["decode"]["a valid line decodes with its span"] = function()
  local annotation = assert(annotations.decode_line(line_with(function() end)))
  eq({ annotation.start, annotation.end_ }, { 12.5, 47.25 })
end

T["decode"]["rejects what a reader cannot use"] = function()
  local cases = {
    ["not json"] = "{nope",
    ["an array"] = "[1,2]",
    ["a string"] = '"x"',
    ["no id"] = line_with(function(o)
      o.id = nil
    end),
    ["empty id"] = line_with(function(o)
      o.id = ""
    end),
    ["no motivation"] = line_with(function(o)
      o.motivation = nil
    end),
    ["other motivation"] = line_with(function(o)
      o.motivation = "highlighting"
    end),
    ["no target"] = line_with(function(o)
      o.target = nil
    end),
    ["no selector"] = line_with(function(o)
      o.target.selector = nil
    end),
    ["npt selector"] = line_with(function(o)
      o.target.selector.value = "t=npt:5,10"
    end),
    ["point tag"] = line_with(function(o)
      o.target.selector.value = "t=5"
    end),
    ["tag without body"] = line_with(function(o)
      o.body = nil
    end),
    ["tag with non-text body"] = line_with(function(o)
      o.body.value = 5
    end),
  }
  for name, line in pairs(cases) do
    local annotation, why = annotations.decode_line(line)
    eq(annotation, nil, { fail_reason = name })
    eq(type(why), "string", { fail_reason = name })
  end
end

T["decode"]["a point bookmark and a span bookmark are valid"] = function()
  local point = line_with(function(o)
    o.motivation = "bookmarking"
    o.body = nil
    o.target.selector.value = "t=61.2"
  end)
  eq(annotations.decode_line(point).end_, nil)
  local span = line_with(function(o)
    o.motivation = "bookmarking"
    o.body = nil
  end)
  eq(annotations.decode_line(span).end_, 47.25)
end

T["rewrite"] = MiniTest.new_set()

local function lines_of(path)
  return vim.fn.readfile(path)
end

T["rewrite"]["unknown fields survive an edit, at any depth"] = function()
  local line = line_with(function(o)
    o.extra = { a = 1, list = { 1, 2 } }
    o.body.lang = "sv"
    o.target.selector.refinedBy = "x"
    o.creator = { type = "Person", nickname = "KN", name = "Someone" }
  end)
  local annotation = assert(annotations.decode_line(line))
  annotations.set_value(annotation, "ny kod", BASE + 60)
  local out = vim.json.decode(annotations.encode(annotation))
  eq(out.extra, { a = 1, list = { 1, 2 } })
  eq(out.body.lang, "sv")
  eq(out.body.value, "ny kod")
  eq(out.target.selector.refinedBy, "x")
  eq(out.creator.name, "Someone")
end

T["rewrite"]["an annotation that was not edited is written as it was read"] = function()
  local line = '{"id":"urn:uuid:1","motivation":"bookmarking","zzz":1.0,"target":{"selector":{"value":"t=3"}}}'
  local annotation = assert(annotations.decode_line(line))
  eq(annotations.encode(annotation), line)
end

T["rewrite"]["modified is set on a body edit and on a span edit"] = function()
  local a = make()
  eq(a.obj.modified, nil)
  annotations.set_value(a, "annan", BASE + 60)
  eq(a.obj.modified, "2025-12-15T09:13:00Z")
  eq(a.obj.created, "2025-12-15T09:12:00Z")
  eq(a.obj.body.value, "annan")

  local b = make()
  annotations.set_span(b, 1, 2.5, BASE + 120)
  eq(b.obj.modified, "2025-12-15T09:14:00Z")
  eq(b.obj.target.selector.value, "t=1,2.5")
  eq({ b.start, b.end_ }, { 1, 2.5 })
  eq(b.obj.body.value, "trygghet")
end

T["rewrite"]["the id is stable over edits"] = function()
  local a = make()
  local id = a.obj.id
  annotations.set_value(a, "x", BASE + 1)
  annotations.set_span(a, 1, 2, BASE + 2)
  eq(a.obj.id, id)
end

T["rewrite"]["sorts by start, then created, then id"] = function()
  local list = {
    make({ start = 20, end_ = 30, id = "urn:uuid:a" }),
    make({ start = 5, end_ = 6, time = BASE + 10, id = "urn:uuid:c" }),
    make({ start = 5, end_ = 6, time = BASE, id = "urn:uuid:z" }),
    make({ start = 5, end_ = 6, time = BASE + 10, id = "urn:uuid:b" }),
  }
  annotations.sort(list)
  local ids = {}
  for _, annotation in ipairs(list) do
    ids[#ids + 1] = annotation.obj.id
  end
  eq(ids, { "urn:uuid:z", "urn:uuid:b", "urn:uuid:c", "urn:uuid:a" })
end

T["rewrite"]["invalid lines follow the valid ones in their original order"] = function()
  local dir = helpers.fixture_dir("annotations-rewrite")
  local path = dir .. "/clip_annotations.jsonl"
  local good_late = annotations.encode(make({ start = 90, end_ = 91, id = "urn:uuid:late" }))
  local good_early = annotations.encode(make({ start = 1, end_ = 2, id = "urn:uuid:early" }))
  vim.fn.writefile(
    { "garbage one", good_late, '{"id":"urn:uuid:x","motivation":"tagging"}', "", good_early, "[1]" },
    path
  )
  local list, invalid = annotations.read(path)
  eq(#list, 2)
  eq(invalid, { "garbage one", '{"id":"urn:uuid:x","motivation":"tagging"}', "[1]" })
  list[#list + 1] = make({ start = 50, end_ = 51, id = "urn:uuid:mid" })
  eq(annotations.write(path, list, invalid), true)
  local out = lines_of(path)
  eq(#out, 6)
  eq(vim.json.decode(out[1]).id, "urn:uuid:early")
  eq(vim.json.decode(out[2]).id, "urn:uuid:mid")
  eq(vim.json.decode(out[3]).id, "urn:uuid:late")
  eq({ out[4], out[5], out[6] }, invalid)
  eq(vim.fn.filereadable(path .. ".tmp"), 0)
  vim.fn.delete(dir, "rf")
end

T["rewrite"]["the file is LF terminated with no BOM"] = function()
  local dir = helpers.fixture_dir("annotations-lf")
  local path = dir .. "/clip_annotations.jsonl"
  eq(annotations.write(path, { make() }, {}), true)
  local handle = assert(io.open(path, "rb"))
  local text = handle:read("*a")
  handle:close()
  eq(text:sub(1, 1), "{")
  eq(text:sub(-1), "\n")
  eq(text:find("\r", 1, true), nil)
  vim.fn.delete(dir, "rf")
end

local function leftovers(dir)
  local found = {}
  for _, name in ipairs(vim.fn.readdir(dir)) do
    if name:find(".tmp", 1, true) then
      found[#found + 1] = name
    end
  end
  return found
end

local function mode_of(path)
  return vim.uv.fs_stat(path).mode % 4096
end

T["rewrite"]["a failed write leaves the old content and no temporary file"] = function()
  local dir = helpers.fixture_dir("annotations-fail")
  -- The target is a directory, so the final rename fails after the
  -- temporary file was written.
  local path = dir .. "/clip_annotations.jsonl"
  vim.fn.mkdir(path .. "/inner", "p")
  local ok, err = annotations.write(path, { make({ id = "urn:uuid:other" }) }, {})
  eq(ok, nil)
  eq(type(err), "string")
  eq(leftovers(dir), {})
  eq(vim.fn.isdirectory(path .. "/inner"), 1)
  vim.fn.delete(dir, "rf")
end

T["rewrite"]["a stale fixed-name temporary file does not block or get published"] = function()
  local dir = helpers.fixture_dir("annotations-stale-tmp")
  local path = dir .. "/clip_annotations.jsonl"
  vim.fn.mkdir(path .. ".tmp")
  eq(annotations.write(path, { make({ id = "urn:uuid:one" }) }, {}), true)
  eq(#vim.fn.readfile(path), 1)
  vim.fn.delete(dir, "rf")
end

T["rewrite"]["an existing file keeps its permission bits"] = function()
  local dir = helpers.fixture_dir("annotations-mode")
  local path = dir .. "/clip_annotations.jsonl"
  vim.fn.writefile({}, path)
  for _, mode in ipairs({ 384, 416 }) do -- 0600, 0640
    vim.uv.fs_chmod(path, mode)
    eq(annotations.write(path, { make({ id = "urn:uuid:one" }) }, {}), true)
    eq(mode_of(path), mode)
  end
  eq(leftovers(dir), {})
  vim.fn.delete(dir, "rf")
end

T["rewrite"]["a new file is created normally"] = function()
  local dir = helpers.fixture_dir("annotations-newfile")
  local path = dir .. "/clip_annotations.jsonl"
  eq(annotations.write(path, { make() }, {}), true)
  eq(mode_of(path) % 256 >= 128, true) -- owner can read and write
  eq(mode_of(path) >= 384, true)
  eq(leftovers(dir), {})
  vim.fn.delete(dir, "rf")
end

T["rewrite"]["a missing file reads as empty"] = function()
  local list, invalid = annotations.read("/nonexistent/clip_annotations.jsonl")
  eq({ #list, #invalid }, { 0, 0 })
end

T["codes"] = MiniTest.new_set()

T["codes"]["parse: BOM, comments, blank lines, trimming"] = function()
  local codes = annotations.parse_codes({
    "\239\187\191trygghet",
    "# a comment",
    "",
    "   ",
    "  otrygghet  \t",
    "\tkontroll\r",
    "  # indented comment is a comment too",
    "trygghet",
  })
  eq(codes, { "trygghet", "otrygghet", "kontroll" })
end

T["codes"]["parse does not normalize Unicode"] = function()
  local nfd = "e\204\129" -- e + combining acute
  local nfc = "\195\169" -- precomposed
  local codes = annotations.parse_codes({ nfd, nfc })
  eq(codes, { nfd, nfc })
  eq(#codes[1], 3)
end

T["codes"]["a BOM only counts on the first line"] = function()
  eq(annotations.parse_codes({ "a", "\239\187\191b" }), { "a", "\239\187\191b" })
end

T["codes"]["found by searching upward from the proofreading folder"] = function()
  local root = helpers.fixture_dir("annotations-codes")
  vim.fn.mkdir(root .. "/a/b/c", "p")
  vim.fn.writefile({ "outer" }, root .. "/codes.txt")
  eq(annotations.find_codes(root .. "/a/b/c"), root .. "/codes.txt")
  vim.fn.writefile({ "inner" }, root .. "/a/codes.txt")
  eq(annotations.find_codes(root .. "/a/b/c"), root .. "/a/codes.txt")
  eq(annotations.find_codes(root .. "/a"), root .. "/a/codes.txt")
  vim.fn.delete(root, "rf")
end

T["codes"]["the override wins, even over a nearer codes.txt"] = function()
  local root = helpers.fixture_dir("annotations-codes-override")
  vim.fn.writefile({ "near" }, root .. "/codes.txt")
  vim.fn.writefile({ "chosen" }, root .. "/mine.txt")
  local path = annotations.find_codes(root, root .. "/mine.txt")
  eq(path, root .. "/mine.txt")
  eq(annotations.read_codes(path), { "chosen" })
  vim.fn.delete(root, "rf")
end

T["codes"]["a missing list is empty"] = function()
  eq(annotations.read_codes(nil), {})
  eq(annotations.read_codes("/nonexistent/codes.txt"), {})
end

-- Invariant matrix: for every field the code relies on and every wrong JSON
-- type, the line is unusable (never a runtime error later), is kept
-- unchanged by a rewrite, and sorting stays total.

--- Valid tag line with every optional field present.
local function full_tag_obj()
  local obj = vim.json.decode(annotations.encode(make({ id = "urn:uuid:m", creator = "KN" })))
  obj.modified = "2025-12-15T09:13:00Z"
  return obj
end

local function wrong_cases()
  return helpers.wrong_type_cases(full_tag_obj())
end

local function mutated(path, value)
  local obj = full_tag_obj()
  local node = obj
  for k = 1, #path - 1 do
    node = node[path[k]]
  end
  node[path[#path]] = value
  return vim.json.encode(obj)
end

T["matrix"] = MiniTest.new_set()

T["matrix"]["a wrong type in any relied-on field makes the line unusable"] = function()
  local cases = wrong_cases()
  eq(#cases > 60, true)
  for _, case in ipairs(cases) do
    local line = case.line
    local annotation, why = annotations.decode_line(line)
    eq(annotation, nil, { fail_reason = case.name })
    eq(type(why), "string", { fail_reason = case.name })
  end
end

T["matrix"]["the unmutated line is usable"] = function()
  eq(annotations.decode_line(mutated({ "type" }, "Annotation")) ~= nil, true)
end

T["matrix"]["wrong-typed lines are kept unchanged and in order by a rewrite"] = function()
  local dir = helpers.fixture_dir("annotations-matrix")
  local path = dir .. "/clip_annotations.jsonl"
  for _, case in ipairs(wrong_cases()) do
    local bad = case.line
    vim.fn.writefile({ bad, annotations.encode(make({ id = "urn:uuid:ok" })) }, path)
    local list, invalid = annotations.read(path)
    eq({ #list, invalid }, { 1, { bad } }, { fail_reason = case.name })
    list[#list + 1] = make({ start = 1, end_ = 2, id = "urn:uuid:new" })
    eq(annotations.write(path, list, invalid), true, { fail_reason = case.name })
    local out = vim.fn.readfile(path)
    eq(#out, 3, { fail_reason = case.name })
    eq(out[3], bad, { fail_reason = case.name })
  end
  vim.fn.delete(dir, "rf")
end

T["matrix"]["created and modified of any usable line sort without error"] = function()
  local list = {
    make({ id = "urn:uuid:a" }),
    assert(
      annotations.decode_line('{"id":"urn:uuid:b","motivation":"bookmarking","target":{"selector":{"value":"t=12.5"}}}')
    ),
    assert(
      annotations.decode_line(
        '{"id":"urn:uuid:c","motivation":"bookmarking","created":"2020-01-01T00:00:00Z","target":{"selector":{"value":"t=12.5"}}}'
      )
    ),
  }
  eq(pcall(annotations.sort, list), true)
end

T["files"] = MiniTest.new_set()

T["files"]["missing reads as empty, empty file reads as empty"] = function()
  local dir = helpers.fixture_dir("annotations-states")
  local path = dir .. "/clip_annotations.jsonl"
  local list, invalid = annotations.read(path)
  eq({ #list, #invalid }, { 0, 0 })
  vim.fn.writefile({}, path)
  list, invalid = annotations.read(path)
  eq({ #list, #invalid }, { 0, 0 })
  vim.fn.delete(dir, "rf")
end

T["files"]["an existing file that cannot be read is an error, not an empty list"] = function()
  local dir = helpers.fixture_dir("annotations-unreadable")
  local path = dir .. "/clip_annotations.jsonl"
  local line = annotations.encode(make({ id = "urn:uuid:keep" }))
  vim.fn.writefile({ line }, path)
  vim.uv.fs_chmod(path, tonumber("000", 8))
  local probe = io.open(path, "rb")
  if probe then
    probe:close() -- running as root: the mode does not stop us
    vim.uv.fs_chmod(path, tonumber("644", 8))
    vim.fn.delete(dir, "rf")
    MiniTest.skip("file stays readable (root)")
  end
  local list, err = annotations.read(path)
  eq(list, nil)
  eq(type(err), "string")
  vim.uv.fs_chmod(path, tonumber("644", 8))
  eq(vim.fn.readfile(path), { line })
  vim.fn.delete(dir, "rf")
end

T["files"]["a directory in the file's place is an error"] = function()
  local dir = helpers.fixture_dir("annotations-isdir")
  local path = dir .. "/clip_annotations.jsonl"
  vim.fn.mkdir(path)
  local list = annotations.read(path)
  eq(list, nil)
  vim.fn.delete(dir, "rf")
end

T["files"]["a partial last line is kept unusable, a complete one without newline is read"] = function()
  local dir = helpers.fixture_dir("annotations-partial")
  local path = dir .. "/clip_annotations.jsonl"
  local good = annotations.encode(make({ id = "urn:uuid:g" }))
  local cut = annotations.encode(make({ id = "urn:uuid:p" })):sub(1, 60)
  local handle = assert(io.open(path, "wb"))
  handle:write(good .. "\n" .. cut)
  handle:close()
  local list, invalid = annotations.read(path)
  eq({ #list, invalid }, { 1, { cut } })
  handle = assert(io.open(path, "wb"))
  handle:write(good)
  handle:close()
  list, invalid = annotations.read(path)
  eq({ #list, #invalid }, { 1, 0 })
  eq(annotations.write(path, list, invalid), true)
  eq(vim.fn.readfile(path), { good })
  vim.fn.delete(dir, "rf")
end

return T

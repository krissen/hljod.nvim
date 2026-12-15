-- Annotation sidecar: bookmarks, tags and comments on spans of the
-- recording, stored as W3C Web Annotations, one per line, in
-- `<clip>_annotations.jsonl` next to the proofreading file. Pure Lua apart
-- from the file functions (read, write); nothing here touches a buffer or a
-- session. The wiring is in annotate.lua. The format is documented in
-- docs/design.md and is read by other tools, so it does not change here.
--
-- An annotation in memory is { obj = <decoded table>, raw = <line or nil>,
-- start = seconds, end_ = seconds or nil (a point) }. The decoded table is
-- kept whole, so fields this module does not know survive a rewrite. `raw`
-- is the original line of an annotation that has not been edited since it
-- was read: such a line is written back byte for byte.
local coverage = require("hljod.coverage")

local M = {}

M.CONTEXT = "http://www.w3.org/ns/anno.jsonld"
M.MEDIA_FRAGMENTS = "http://www.w3.org/TR/media-frags/"

M.MOTIVATIONS = { bookmarking = true, tagging = true, commenting = true }

local BOM = "\239\187\191"

-- Key order of the objects this module writes. Keys not listed follow in
-- alphabetical order, so a rewrite is deterministic.
local ORDER = {
  annotation = { "@context", "id", "type", "motivation", "created", "modified", "creator", "body", "target" },
  creator = { "type", "nickname" },
  body = { "type", "purpose", "value" },
  target = { "source", "selector" },
  selector = { "type", "conformsTo", "value" },
}

local CHILD = { creator = "creator", body = "body", target = "target", selector = "selector" }

local function number_text(value)
  local text = string.format("%.3f", value)
  text = text:gsub("0+$", ""):gsub("%.$", "")
  return text
end

--- Selector value for a span, `t=start,end`, or for a point, `t=start`.
--- Seconds are rounded to milliseconds.
function M.format_selector(start, end_)
  if end_ == nil then
    return "t=" .. number_text(coverage.round_ms(start))
  end
  return "t=" .. number_text(coverage.round_ms(start)) .. "," .. number_text(coverage.round_ms(end_))
end

local function parse_seconds(text)
  local whole, dot, decimals = text:match("^(%d+)(%.?)(%d*)$")
  if not whole then
    return nil
  end
  if (dot == "." and decimals == "") or #decimals > 3 then
    return nil
  end
  return tonumber(text)
end

--- Parse a Media Fragments selector value. Only `t=<start>` and
--- `t=<start>,<end>` in plain seconds (at most three decimals) are
--- accepted, with end > start. Returns start, end (nil for a point), or nil
--- when the value is not of that form.
function M.parse_selector(value)
  if type(value) ~= "string" then
    return nil
  end
  local body = value:match("^t=(.+)$")
  if not body then
    return nil
  end
  local first, second = body:match("^([^,]+),([^,]+)$")
  if first then
    local start, end_ = parse_seconds(first), parse_seconds(second)
    if start and end_ and end_ > start then
      return start, end_
    end
    return nil
  end
  if body:find(",", 1, true) then
    return nil
  end
  local start = parse_seconds(body)
  if start then
    return start, nil
  end
  return nil
end

local function is_object(value)
  return type(value) == "table" and (next(value) == nil or not vim.islist(value))
end

--- True when value is nil or has the given Lua type.
local function optional(value, kind)
  return value == nil or type(value) == kind
end

--- Why an annotation table is not usable, or nil when it is. Every field
--- the code reads is type-checked here, so a decoded annotation can be
--- indexed and compared without further checks: a wrong type makes the line
--- unusable, never a runtime error later. A bookmark may be a point or a
--- span; tags and comments need a span and a text.
local function problem(obj)
  if not is_object(obj) then
    return "not an object"
  end
  if type(obj.id) ~= "string" or obj.id == "" then
    return "no id"
  end
  if type(obj.motivation) ~= "string" or not M.MOTIVATIONS[obj.motivation] then
    return "no usable motivation"
  end
  if not optional(obj.type, "string") then
    return "type is not a string"
  end
  if not optional(obj.created, "string") or not optional(obj.modified, "string") then
    return "created or modified is not a string"
  end
  if obj.creator ~= nil and not is_object(obj.creator) then
    return "creator is not an object"
  end
  local body = obj.body
  if body ~= nil then
    if not is_object(body) then
      return "body is not an object"
    end
    if not optional(body.value, "string") or not optional(body.purpose, "string") then
      return "body text or purpose is not a string"
    end
  end
  local target = obj.target
  if not is_object(target) or not is_object(target.selector) then
    return "no target selector"
  end
  if not optional(target.source, "string") then
    return "source is not a string"
  end
  local start, end_ = M.parse_selector(target.selector.value)
  if not start then
    return "no valid t= selector"
  end
  if obj.motivation ~= "bookmarking" then
    if end_ == nil then
      return "a tag or comment needs a span"
    end
    if body == nil or body.value == nil then
      return "no body text"
    end
  end
  return nil
end

--- Annotation from a decoded table, or nil and the reason.
function M.from_object(obj, raw)
  local why = problem(obj)
  if why then
    return nil, why
  end
  local start, end_ = M.parse_selector(obj.target.selector.value)
  return { obj = obj, raw = raw, start = start, end_ = end_ }
end

--- Annotation from one line, or nil and the reason.
function M.decode_line(line)
  local ok, obj = pcall(vim.json.decode, line)
  if not ok then
    return nil, "not JSON"
  end
  return M.from_object(obj, line)
end

local function encode_object(obj, kind)
  local order = ORDER[kind]
  local parts, seen = {}, {}
  local function add(key)
    local value = obj[key]
    if value == nil or seen[key] then
      return
    end
    seen[key] = true
    local child = CHILD[key]
    local text
    if child and type(value) == "table" and not vim.islist(value) then
      text = encode_object(value, child)
    else
      text = vim.json.encode(value)
    end
    parts[#parts + 1] = vim.json.encode(key) .. ":" .. text
  end
  for _, key in ipairs(order) do
    add(key)
  end
  local rest = {}
  for key in pairs(obj) do
    if not seen[key] then
      rest[#rest + 1] = key
    end
  end
  table.sort(rest)
  for _, key in ipairs(rest) do
    add(key)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

--- One JSON line (without the newline). An annotation that has not been
--- edited since it was read is written as it was read.
function M.encode(annotation)
  if annotation.raw then
    return annotation.raw
  end
  return encode_object(annotation.obj, "annotation")
end

--- UUID version 4 as a `urn:uuid:` id.
function M.new_id()
  local bytes = vim.uv.random(16)
  local hex = {}
  for i = 1, 16 do
    local byte = bytes:byte(i)
    if i == 7 then
      byte = byte % 16 + 0x40
    elseif i == 9 then
      byte = byte % 64 + 0x80
    end
    hex[i] = string.format("%02x", byte)
  end
  local h = table.concat(hex)
  return string.format(
    "urn:uuid:%s-%s-%s-%s-%s",
    h:sub(1, 8),
    h:sub(9, 12),
    h:sub(13, 16),
    h:sub(17, 20),
    h:sub(21, 32)
  )
end

--- A new annotation. opts: motivation, start, end_ (nil for a point
--- bookmark), value (text of a tag or comment), source (audio base name),
--- creator (omitted when empty), time (epoch seconds, default now), id.
--- Returns the annotation, or nil and the reason.
function M.new(opts)
  local motivation = opts.motivation
  if not M.MOTIVATIONS[motivation] then
    return nil, "unknown motivation"
  end
  local start = coverage.round_ms(opts.start)
  local end_ = opts.end_ and coverage.round_ms(opts.end_) or nil
  if end_ and end_ <= start then
    return nil, "empty span"
  end
  local obj = {
    ["@context"] = M.CONTEXT,
    id = opts.id or M.new_id(),
    type = "Annotation",
    motivation = motivation,
    created = coverage.timestamp(opts.time),
    target = {
      source = opts.source,
      selector = {
        type = "FragmentSelector",
        conformsTo = M.MEDIA_FRAGMENTS,
        value = M.format_selector(start, end_),
      },
    },
  }
  if type(opts.creator) == "string" and opts.creator ~= "" then
    obj.creator = { type = "Person", nickname = opts.creator }
  end
  if motivation ~= "bookmarking" then
    obj.body =
      { type = "TextualBody", purpose = motivation == "tagging" and "tagging" or "commenting", value = opts.value }
  end
  local annotation, why = M.from_object(obj)
  if not annotation then
    return nil, why
  end
  return annotation
end

--- Replace the text of a tag or comment. Sets `modified`.
function M.set_value(annotation, value, time)
  annotation.obj.body = annotation.obj.body or { type = "TextualBody", purpose = annotation.obj.motivation }
  annotation.obj.body.value = value
  annotation.obj.modified = coverage.timestamp(time)
  annotation.raw = nil
end

--- Move an annotation to another span (or point). Sets `modified`.
function M.set_span(annotation, start, end_, time)
  start = coverage.round_ms(start)
  end_ = end_ and coverage.round_ms(end_) or nil
  annotation.obj.target.selector.value = M.format_selector(start, end_)
  annotation.start, annotation.end_ = start, end_
  annotation.obj.modified = coverage.timestamp(time)
  annotation.raw = nil
end

--- Sort in place by start, then created, then id.
function M.sort(list)
  table.sort(list, function(a, b)
    if a.start ~= b.start then
      return a.start < b.start
    end
    local ca = type(a.obj.created) == "string" and a.obj.created or ""
    local cb = type(b.obj.created) == "string" and b.obj.created or ""
    if ca ~= cb then
      return ca < cb
    end
    return a.obj.id < b.obj.id
  end)
  return list
end

--- Annotations from file lines. A line that is not usable is kept, in
--- order, as a raw string. Blank lines are dropped.
--- Returns annotations, invalid (list of raw lines).
function M.parse_lines(lines)
  local list, invalid = {}, {}
  for _, line in ipairs(lines) do
    if line:match("%S") then
      local annotation = M.decode_line(line)
      if annotation then
        list[#list + 1] = annotation
      else
        invalid[#invalid + 1] = line
      end
    end
  end
  return list, invalid
end

--- Read a sidecar. Only a file that does not exist reads as an empty list;
--- one that exists but cannot be read is an error, so that nothing is
--- written over it. Returns annotations, invalid lines, or nil and a
--- message.
function M.read(path)
  local stat, _, code = vim.uv.fs_stat(path)
  if not stat then
    if code == "ENOENT" or code == "ENOTDIR" then
      return {}, {}
    end
    return nil, "cannot stat " .. path
  end
  local handle, err = io.open(path, "rb")
  if not handle then
    return nil, tostring(err)
  end
  local text, read_err = handle:read("*a")
  handle:close()
  if not text then
    return nil, tostring(read_err)
  end
  local lines = vim.split(text, "\n", { plain = true })
  return M.parse_lines(lines)
end

--- Write the whole file atomically (a temporary file next to it, then a
--- rename). The valid annotations come first, sorted; the invalid lines
--- follow in their original order, unchanged. Returns true, or nil and a
--- message.
function M.write(path, list, invalid)
  local sorted = {}
  for i, annotation in ipairs(list) do
    sorted[i] = annotation
  end
  M.sort(sorted)
  local lines = {}
  for _, annotation in ipairs(sorted) do
    lines[#lines + 1] = M.encode(annotation)
  end
  for _, line in ipairs(invalid or {}) do
    lines[#lines + 1] = line
  end
  local target = vim.uv.fs_realpath(path) or path
  local tmp = target .. ".tmp"
  local handle, err = io.open(tmp, "wb")
  if not handle then
    return nil, err
  end
  local text = #lines > 0 and (table.concat(lines, "\n") .. "\n") or ""
  local ok, write_err = handle:write(text)
  local closed, close_err = handle:close()
  if not ok or not closed then
    os.remove(tmp)
    return nil, tostring(write_err or close_err)
  end
  local renamed, rename_err = vim.uv.fs_rename(tmp, target)
  if not renamed then
    os.remove(tmp)
    return nil, tostring(rename_err)
  end
  return true
end

-- Code list

--- Codes from the lines of a code list: a BOM on the first line is
--- stripped, lines are trimmed, blank lines and lines starting with `#` are
--- ignored. Codes are kept byte for byte (no Unicode normalization) and
--- listed once, in order.
function M.parse_codes(lines)
  local codes, seen = {}, {}
  for i, line in ipairs(lines) do
    if i == 1 and line:sub(1, #BOM) == BOM then
      line = line:sub(#BOM + 1)
    end
    local code = vim.trim(line)
    if code ~= "" and code:sub(1, 1) ~= "#" and not seen[code] then
      seen[code] = true
      codes[#codes + 1] = code
    end
  end
  return codes
end

--- Path of the code list: the override when set (even when it does not
--- exist), else the first `codes.txt` found from dir upward, else nil.
function M.find_codes(dir, override)
  if type(override) == "string" and override ~= "" then
    return vim.fn.fnamemodify(vim.fn.expand(override), ":p")
  end
  local current = vim.fn.fnamemodify(dir, ":p"):gsub("/+$", "")
  if current == "" then
    current = "/"
  end
  for _ = 1, 64 do
    local candidate = (current == "/" and "" or current) .. "/codes.txt"
    if vim.fn.filereadable(candidate) == 1 then
      return candidate
    end
    local parent = vim.fn.fnamemodify(current, ":h")
    if parent == current then
      return nil
    end
    current = parent
  end
  return nil
end

--- Codes from a code list file. A missing or unreadable file is an empty
--- list.
function M.read_codes(path)
  if not path or vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return {}
  end
  return M.parse_codes(lines)
end

return M

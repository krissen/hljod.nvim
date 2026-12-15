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

local function strip_suffix(name, suffix)
  if #name > #suffix and name:sub(-#suffix):lower() == suffix:lower() then
    return name:sub(1, #name - #suffix), true
  end
  return name, false
end

--- Split a clip-related path (the proofreading file, the WhisperX srt or
--- JSON, the revised srt, or the audio file) into its directory and the
--- clip stem. Paths with no recognised extension are taken as the stem.
function M.clip_stem(path, proof_suffix, audio_exts)
  local normalized = M.normalize(path) or path
  local dir = vim.fn.fnamemodify(normalized, ":h")
  local name = vim.fn.fnamemodify(normalized, ":t")
  local stripped, done = strip_suffix(name, "_raw.json")
  if not done then
    stripped, done = strip_suffix(name, ".json")
  end
  if not done then
    for _, ext in ipairs({ ".srt", ".txt" }) do
      stripped, done = strip_suffix(name, ext)
      if done then
        stripped = strip_suffix(stripped, proof_suffix)
        break
      end
    end
  end
  if not done then
    for _, ext in ipairs(audio_exts or {}) do
      stripped, done = strip_suffix(name, ext)
      if done then
        break
      end
    end
  end
  return dir, stripped
end

--- Proofreading file and WhisperX sources for a clip. The source JSON is
--- looked up as <stem>_raw.json first, then <stem>.json; the srt is
--- <stem>.srt. Missing sources are nil; proof is always the target path.
function M.find_sources(dir, stem, proof_suffix)
  local function existing(name)
    local path = dir .. "/" .. name
    if vim.fn.filereadable(path) == 1 then
      return M.normalize(path) or path
    end
    return nil
  end
  return {
    proof = M.normalize(dir .. "/" .. stem .. proof_suffix .. ".txt") or (dir .. "/" .. stem .. proof_suffix .. ".txt"),
    json = existing(stem .. "_raw.json") or existing(stem .. ".json"),
    srt = existing(stem .. ".srt"),
  }
end

--- The corrections file next to a clip: `<stem>_corrections.json`, or
--- `corrections.json` in the same directory. Nil when neither exists, and nil
--- when both do (which one hljod reads is up to its command line).
function M.find_corrections(dir, stem)
  local found = {}
  for _, name in ipairs({ stem .. "_corrections.json", "corrections.json" }) do
    local path = dir .. "/" .. name
    if vim.fn.filereadable(path) == 1 then
      found[#found + 1] = M.normalize(path) or path
    end
  end
  if #found == 1 then
    return found[1]
  end
  return nil
end

return M

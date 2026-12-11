local M = {}

M.defaults = {
  files = { "*_korr.txt" },
  audio_exts = { ".mp3", ".wav", ".m4a", ".flac" },
  window = true,
  mpv_args_extra = {},
  hl_group = "CursorLine",
  loop_back_seconds = 20,
  loop_seconds = 30,
  loop_shift_seconds = nil,
  follow_cursor = false,
  srt_last_seconds = 10,
  speed_min = 0.1,
  speed_max = 4.0,
  diff_overlay = true,
  subs_original = true,
  keys_preset = nil,
  keys = {},
  keys_modes = { "n" },
}

M.current = vim.deepcopy(M.defaults)

local function validate(config)
  local function fail(message)
    error("hljod: " .. message, 3)
  end
  if type(config.files) ~= "table" then
    fail("files must be a table")
  end
  if type(config.audio_exts) ~= "table" then
    fail("audio_exts must be a table")
  end
  if type(config.window) ~= "boolean" then
    fail("window must be a boolean")
  end
  if type(config.loop_back_seconds) ~= "number" or config.loop_back_seconds < 0 then
    fail("loop_back_seconds must be a non-negative number")
  end
  if type(config.loop_seconds) ~= "number" or config.loop_seconds <= 0 then
    fail("loop_seconds must be a positive number")
  end
  if config.loop_shift_seconds ~= nil then
    if type(config.loop_shift_seconds) ~= "number" or config.loop_shift_seconds <= 0 then
      fail("loop_shift_seconds must be a positive number")
    end
  end
  if type(config.srt_last_seconds) ~= "number" or config.srt_last_seconds <= 0 then
    fail("srt_last_seconds must be a positive number")
  end
  if type(config.speed_min) ~= "number" or config.speed_min <= 0 then
    fail("speed_min must be a positive number")
  end
  if type(config.speed_max) ~= "number" or config.speed_max < config.speed_min then
    fail("speed_max must be >= speed_min")
  end
  if config.keys_preset ~= nil and config.keys_preset ~= "neovide" and config.keys_preset ~= "terminal" then
    fail('keys_preset must be "neovide", "terminal" or nil')
  end
  if type(config.keys) ~= "table" then
    fail("keys must be a table")
  end
  if type(config.keys_modes) ~= "table" then
    fail("keys_modes must be a table")
  end
end

function M.setup(user)
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user or {})
  validate(merged)
  M.current = merged
  return merged
end

function M.effective_keys_preset()
  if M.current.keys_preset then
    return M.current.keys_preset
  end
  if vim.g.neovide then
    return "neovide"
  end
  return "terminal"
end

--- Resolve the full file layout for a korr buffer path.
--- The audio file is the first existing file among audio_exts (or nil).
function M.derive_paths(korr_path)
  local dir = vim.fn.fnamemodify(korr_path, ":h")
  local name = vim.fn.fnamemodify(korr_path, ":t")
  local stem = name:gsub("_korr%.txt$", "")
  local paths = {
    dir = dir,
    stem = stem,
    original_srt = dir .. "/" .. stem .. ".srt",
    revised_srt = dir .. "/" .. stem .. "_korr.srt",
    audio = nil,
  }
  for _, ext in ipairs(M.current.audio_exts) do
    local candidate = dir .. "/" .. stem .. ext
    if vim.fn.filereadable(candidate) == 1 then
      paths.audio = candidate
      break
    end
  end
  return paths
end

return M

local paths = require("hljod.paths")

local M = {}

M.defaults = {
  proof_suffix = "_proof",
  files = { "*_proof.txt" },
  audio_exts = { ".mp3", ".wav", ".m4a", ".flac" },
  window = false,
  waveform_editor = true,
  waveform_rows = 6,
  waveform_span_rows = 1,
  waveform_time_rows = 1,
  waveform_view_seconds = 120,
  waveform_bucket_seconds = 0.1,
  waveform_pos_hl = "CursorLine",
  waveform_loop_hl = "Visual",
  mpv_args_extra = {},
  hl_group = "CursorLine",
  loop_range_hl = "HljodLoopLine",
  loop_mark = "sign",
  loop_back_seconds = 20,
  loop_seconds = 30,
  loop_shift_seconds = nil,
  follow_cursor = false,
  srt_last_seconds = 10,
  coverage_max_speed = 1.5,
  worktime = true,
  worktime_idle_minutes = 5,
  annotation_creator = "",
  annotation_codes = nil,
  annotation_display = false,
  seek_back_seconds = 3,
  seek_forward_seconds = 3,
  resume_rewind_seconds = 5,
  speed_presets = { 70, 100, 140 },
  speed_step_percent = 3,
  speed_min = 0.1,
  speed_max = 4.0,
  diff_overlay = true,
  hljod_command = nil,
  hljod_timeout = 60,
  notify = true,
  save_warnings = "diagnostics",
  marks_display = true,
  subs_original = true,
  keys_prefix = "<localleader>",
  keys = {},
  keys_modes = { "n" },
  snippet_engine = "builtin",
  motions = { words = true, sentences = true },
  marks = {
    u = { before = "↑", after = "↑", desc = "raised voice" },
    n = { before = "↓", after = "↓", desc = "lowered voice" },
  },
}

-- The settings whose default is nil, which the table above cannot hold.
M.unset = { "annotation_codes", "hljod_command", "loop_shift_seconds" }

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
  if
    config.loop_mark ~= "sign"
    and config.loop_mark ~= "line"
    and config.loop_mark ~= "both"
    and config.loop_mark ~= "none"
  then
    fail('loop_mark must be "sign", "line", "both" or "none"')
  end
  if type(config.waveform_editor) ~= "boolean" then
    fail("waveform_editor must be a boolean")
  end
  for _, field in ipairs({ "waveform_rows", "waveform_span_rows", "waveform_time_rows" }) do
    if type(config[field]) ~= "number" or config[field] < 0 or math.floor(config[field]) ~= config[field] then
      fail(field .. " must be a non-negative integer")
    end
  end
  if type(config.waveform_view_seconds) ~= "number" or config.waveform_view_seconds <= 0 then
    fail("waveform_view_seconds must be a positive number")
  end
  if type(config.waveform_bucket_seconds) ~= "number" or config.waveform_bucket_seconds <= 0 then
    fail("waveform_bucket_seconds must be a positive number")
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
  local max_speed = config.coverage_max_speed
  if max_speed ~= false and (type(max_speed) ~= "number" or max_speed <= 0) then
    fail("coverage_max_speed must be a positive number, or false for no limit")
  end
  if type(config.worktime) ~= "boolean" then
    fail("worktime must be a boolean")
  end
  local idle = config.worktime_idle_minutes
  if type(idle) ~= "number" or not (idle > 0 and idle < math.huge) then
    fail("worktime_idle_minutes must be a positive number")
  end
  if type(config.annotation_creator) ~= "string" then
    fail("annotation_creator must be a string")
  end
  if
    config.annotation_codes ~= nil and (type(config.annotation_codes) ~= "string" or config.annotation_codes == "")
  then
    fail("annotation_codes must be a non-empty path string")
  end
  local display = config.annotation_display
  if display ~= false and display ~= "sign" and display ~= "text" and display ~= "both" then
    fail('annotation_display must be false, "sign", "text" or "both"')
  end
  for _, key in ipairs({ "seek_back_seconds", "seek_forward_seconds", "speed_step_percent" }) do
    if type(config[key]) ~= "number" or config[key] <= 0 then
      fail(key .. " must be a positive number")
    end
  end
  if type(config.resume_rewind_seconds) ~= "number" or config.resume_rewind_seconds < 0 then
    fail("resume_rewind_seconds must be a non-negative number (0 turns it off)")
  end
  if type(config.speed_presets) ~= "table" or #config.speed_presets ~= 3 then
    fail("speed_presets must be a list of three positive numbers (percent)")
  end
  for _, percent in ipairs(config.speed_presets) do
    if type(percent) ~= "number" or percent <= 0 then
      fail("speed_presets must be a list of three positive numbers (percent)")
    end
  end
  if type(config.speed_min) ~= "number" or config.speed_min <= 0 then
    fail("speed_min must be a positive number")
  end
  if type(config.speed_max) ~= "number" or config.speed_max < config.speed_min then
    fail("speed_max must be >= speed_min")
  end
  if type(config.notify) ~= "boolean" and type(config.notify) ~= "table" then
    fail("notify must be a boolean or a table of per-action booleans")
  end
  if type(config.notify) == "table" then
    local known = { speed = true, loop = true, seek = true, follow = true, compare = true }
    for key in pairs(config.notify) do
      if not known[key] then
        vim.notify(
          "hljod: unknown notify key '" .. tostring(key) .. "' (known: speed, loop, seek, follow, compare)",
          vim.log.levels.WARN
        )
      end
    end
  end
  local warnings = config.save_warnings
  if warnings ~= "diagnostics" and warnings ~= "messages" and warnings ~= "both" then
    fail('save_warnings must be "diagnostics", "messages" or "both"')
  end
  if type(config.marks_display) ~= "boolean" then
    fail("marks_display must be a boolean")
  end
  if type(config.keys_prefix) ~= "string" or config.keys_prefix == "" then
    fail("keys_prefix must be a non-empty string")
  end
  if type(config.keys) ~= "table" then
    fail("keys must be a table")
  end
  if type(config.keys_modes) ~= "table" then
    fail("keys_modes must be a table")
  end
  if type(config.motions) ~= "table" then
    fail("motions must be a table: { words = true, sentences = true }")
  end
  for key, value in pairs(config.motions) do
    if (key ~= "words" and key ~= "sentences") or type(value) ~= "boolean" then
      fail("motions has only words and sentences, each true or false")
    end
  end
  if config.snippet_engine ~= "builtin" and config.snippet_engine ~= "luasnip" then
    fail('snippet_engine must be "builtin" or "luasnip"')
  end
  if type(config.proof_suffix) ~= "string" or config.proof_suffix == "" then
    fail("proof_suffix must be a non-empty string")
  end
  if config.hljod_command ~= nil then
    local command = config.hljod_command
    local ok = type(command) == "table" and #command > 0 and vim.islist(command)
    for _, argument in ipairs(ok and command or {}) do
      ok = ok and type(argument) == "string" and argument ~= ""
    end
    if not ok then
      fail('hljod_command must be a list of arguments, such as { "python3", "/path/to/transcript2pandoc.py" }')
    end
  end
  if type(config.hljod_timeout) ~= "number" or config.hljod_timeout <= 0 then
    fail("hljod_timeout must be a positive number of seconds")
  end
  if type(config.marks) ~= "table" then
    fail("marks must be a table of keys, each a table or false")
  end
  for key, mark in pairs(config.marks) do
    if type(key) ~= "string" or vim.fn.strchars(key) ~= 1 then
      fail("marks: the key " .. vim.inspect(key) .. " must be one character")
    end
    if mark ~= false then
      if type(mark) ~= "table" then
        fail("marks." .. key .. " must be a table { before, after, desc } or false")
      end
      for _, side in ipairs({ "before", "after" }) do
        if type(mark[side]) ~= "string" or mark[side] == "" then
          fail("marks." .. key .. "." .. side .. " must be a non-empty string")
        end
        if mark[side]:find("[\r\n]") then
          fail("marks." .. key .. "." .. side .. " must be on one line")
        end
      end
      if mark.desc ~= nil and type(mark.desc) ~= "string" then
        fail("marks." .. key .. ".desc must be a string")
      end
    end
  end
end

function M.setup(user)
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user or {})
  if user == nil or user.files == nil then
    merged.files = { "*" .. merged.proof_suffix .. ".txt" }
  end
  -- Kept for :checkhealth: a setup() that stops here has made no commands.
  local ok, err = pcall(validate, merged)
  M.failed = nil
  if not ok then
    M.failed = tostring(err)
    error(err, 0)
  end
  M.current = merged
  return merged
end

--- Total editor-waveform band height in rows (0 disables the band).
function M.waveform_height()
  if not M.current.waveform_editor then
    return 0
  end
  return M.current.waveform_rows + M.current.waveform_span_rows + M.current.waveform_time_rows
end

---@class hljod.Layout
---@field dir string
---@field stem string
---@field original_srt string
---@field revised_srt string
---@field coverage string
---@field worktime string
---@field annotations string
---@field audio? string

--- Resolve the full file layout for a proofreading buffer path.
--- The audio file is the first existing file among audio_exts (or nil).
---@return hljod.Layout
function M.derive_paths(proof_path)
  local normalized = paths.normalize(proof_path) or proof_path
  local dir = vim.fn.fnamemodify(normalized, ":h")
  local name = vim.fn.fnamemodify(normalized, ":t")
  local suffix = M.current.proof_suffix or "_proof"
  local txt_suffix = suffix .. ".txt"
  local stem
  if #name > #txt_suffix and name:sub(-#txt_suffix) == txt_suffix then
    stem = name:sub(1, #name - #txt_suffix)
  else
    stem = name:gsub("%.txt$", "")
  end
  local result = {
    dir = paths.normalize(dir) or dir,
    stem = stem,
    original_srt = paths.normalize(dir .. "/" .. stem .. ".srt") or (dir .. "/" .. stem .. ".srt"),
    revised_srt = paths.normalize(dir .. "/" .. stem .. suffix .. ".srt") or (dir .. "/" .. stem .. suffix .. ".srt"),
    coverage = paths.normalize(dir .. "/" .. stem .. "_coverage.jsonl") or (dir .. "/" .. stem .. "_coverage.jsonl"),
    worktime = paths.normalize(dir .. "/" .. stem .. "_worktime.jsonl") or (dir .. "/" .. stem .. "_worktime.jsonl"),
    annotations = paths.normalize(dir .. "/" .. stem .. "_annotations.jsonl")
      or (dir .. "/" .. stem .. "_annotations.jsonl"),
    audio = nil,
  }
  for _, ext in ipairs(M.current.audio_exts) do
    local candidate = dir .. "/" .. stem .. ext
    if vim.fn.filereadable(candidate) == 1 then
      result.audio = paths.normalize(candidate) or candidate
      break
    end
  end
  return result
end

return M

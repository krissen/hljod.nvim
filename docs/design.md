# hljod.nvim: design

hljod.nvim is a thin Lua plugin over mpv's JSON IPC. The plugin owns only what mpv does not: line parsing and a time table for the proofreading file, one session per audio file, loop mode as its own toggle logic on top of `ab-loop-a`/`ab-loop-b`, cursor/extmark that follows the audio, generation of the revised srt from the buffer on save, and the key table as data.

The goal is a transcript proofreading workflow in Neovim (or Neovide) while listening: mpv plays the recording, the editor controls playback, the current segment is marked, and the revised subtitle is regenerated from the buffer on every save.

## Modules

Small modules under `lua/hljod/`, each with one testable job outside the Neovim API where possible:

- `init.lua` owns `setup()`, user commands and per-buffer autocommands.
- `config.lua` owns defaults, merging with the user table and validation with clear messages.
- `ipc.lua` owns a persistent `vim.uv` connection (send, line buffering, `request_id`, `observe_property` subscriptions, connect retries).
- `player.lua` owns the mpv process per audio file (argument building, socket path, start/stop, commands queued before connect) and all playback commands (play/pause, seek, speed, loop, subtitles).
- `parser.lua` is pure Lua with no Neovim API and owns line parsing, the time table, the binary-search line-for-time lookup, and srt generation as pure functions.
- `proof_rules.lua` is pure Lua and owns the save-warning rule set (`save_problems`, `machine_segments`, `save_problem_text`): the mirror of what hljod's `transcript2pandoc.py --proof` refuses. It changes in step with hljod, not with the line grammar, so it is apart from `parser.lua`.
- `follow.lua` owns the extmark namespace, current-line marking and optional cursor movement from `time-pos` events.
- `diff.lua` owns the optional mini.diff integration (reference text from the original srt, overlay toggle on its own compare key) isolated so that a missing mini.diff never breaks the rest.
- `keys.lua` owns the key table as data and applies it buffer-locally.
- `waveform.lua` computes and renders the editor waveform band.
- `coverage.lua` is pure Lua (apart from reading and appending the sidecar file) and owns the span file format, the span tracker, the union of spans and the per-segment status.
- `annotations.lua` is pure Lua (apart from reading and rewriting the sidecar file) and owns the annotation file format, validation, the atomic whole-file rewrite and the code list; `annotate.lua` owns capture (bookmark, tag, comment, edit, delete) and the per-line display in a buffer.
- `status.lua` renders the winbar status.
- `help.lua` shows the floating key help.
- `subs.lua` writes the revised srt, reloads it in mpv and runs the save warnings.

Session state (mpv process, IPC connection, time table, loop toggle, follow toggle, duration cache) lives in one table object per audio file, keyed by canonical audio path. Invariant: one session owns exactly one buffer, and one buffer has at most one session (`vim.b.hljod_audio_key` points to the session key). A second proofreading buffer for the same audio is refused with a notice naming the buffer that already owns that audio; the reason is simple lifecycle (one transcript file per recording, so one owner, one cleanup path). The same proofreading file shown in two windows is the same buffer and is unaffected. Two different audio clips can still have two mpv instances at the same time.

### Session field ownership

Every session field and buffer-local `vim.b.hljod_*` field has one owner. Transitions reset only their own fields: `on_process_exit` (process ends, binding kept), `on_process_connect` (new process connected), `on_detach` (binding removed). Ending a process (the terminal stopped/dead state, the failed queue and the cleared process fields) goes through the one `end_process` helper in every teardown path (process exit, session cleanup, stop); process-owned fields live on the proc object (`session.process`), not as session mirrors. Supersession follows the mpv property, not the action name: the latest user action per property wins (pause, position, abloop and speed each carry a generation; a pending chain step checks the generation of the property it is about to write). A chain that stops early never reports success to its caller: `chain_abort` gives the callback mpv's error, `"stale"` when the process or buffer changed, or `"superseded"` when a newer user action wrote the property. A command mpv does not accept reports `mpv is not running` through dispatch, so the chain reports it once. A chain can stop after earlier steps took effect (a loop whose bounds are set when a newer pause supersedes its unpause), so `"superseded"` and `"stale"` mean that the rest of the action did not run, not that nothing happened; a caller must not undo or retry on them. Preconditions that fail before any command is sent (no session, no segment on the line, loop off) report `"no session"`, `"no segment"` or `"loop off"`, and every callback runs on a later tick and exactly once.

| Field | Owner | Created/applied | Cleared |
|---|---|---|---|
| `key`, `audio`, `socket_path` | session identity (derived from audio) | `new_session` | session removed |
| `bufnr`, `proof_path`, `original_srt`, `revised_srt`, `segments`, `time_table`, `lines`, `ref_lines` | binding (derived from attached buffer) | `attach_buffer` / rebuild | `on_detach` |
| `vim.b[buf].hljod_audio_key` | binding | `attach_buffer` | `on_detach` |
| `vim.b[buf].hljod_audio_override` | buffer choice | explicit `attach_buffer` | `on_detach` (explicit detach/wipe) |
| `vim.b[buf].hljod_speed` | buffer choice | `set_speed`/`speed_step` (default 1.0 when unset) | buffer owns it; cleared with buffer |
| `vim.b[buf].hljod_follow` | buffer choice | `toggle_follow` (default `config.follow_cursor` when unset) | buffer owns it; cleared with buffer |
| `vim.b[buf].hljod_keymaps` | binding | `keys.apply` | `keys.restore` in `on_detach` |
| `speed_choice`, `speed_cache` | session mirror/display of buffer choice | loaded from buffer on attach/connect | `on_detach` clears session mirror; buffer value persists |
| `follow_cursor` | session mirror of buffer choice | loaded from buffer on attach | `on_detach` clears session mirror; buffer value persists |
| `loop_on`, `loop_a`, `loop_b` | process state | `toggle_loop`, `loop_range`, `shift_loop` (through `engage_loop`) | `on_process_exit` (and loop marks cleared) |
| `play_until` (`from`, `to`) | process state | `play_range` once the unpause is confirmed | the time-pos observer when it fires; `begin_writes` for any other writer of position or pause; `on_process_exit`, `on_detach` |
| `compare_on`, `ref_base` | buffer/session intent (text feature) | `toggle_compare`; `rebuild_table` refreshes the reference while it is on | `toggle_compare`, `on_detach` (and the overlay turned off); not cleared by mpv stop, restart or death |
| `last_time_pos`, `duration`, `paused`, `mpv_speed` | process state | mpv events/property (`paused` and `mpv_speed` from the observed `pause` and `speed` properties) | `on_process_exit` |
| `coverage_path`, `coverage_spans`, `coverage_percent` | binding (derived from the attached proofreading file) | `attach_buffer` / first `rebuild_table` (spans loaded once per binding), span close | `on_detach` (the file stays) |
| `coverage_tracker` | process state (the open span) and seek state | `time-pos`, `pause`, `seek` and `playback-restart` events | closed (written) at pause, jump, speed or mode change, stop, detach, process exit and `VimLeavePre` |
| `sub_ids`, `subs_ready`, `pending_sub_reload` | process state | `subs.load_tracks/select_tracks` | `on_process_exit` |
| `process`, `job`, `ipc`, `proc_dead`, `state`, `command_queue`, `start_generation`, `generation`, `stop_requested`, `restart_pending`, `finish_connect` | process/lifecycle | `launch` / state transitions | `end_process` (the one process-ending transition: terminal state stopped/dead, queue failed, process fields cleared when the process is gone) |
| `property_generation` (pause, position, abloop, speed) | session (mpv property order) | `begin_writes` in every user action (toggle_pause, set_pause, seek, play, toggle/shift loop, set_speed; also before a process exists, during the start probe) | never cleared (monotonic per session; survives process changes and detach, so a stale token can never collide) |
| proc object (`session.process`): `job`, `ipc`, `owns_socket`, `log_tail`, `stop_requested`, `load_failed`, `load_error_notified`, `connect_error`, `speed_target_touched`, `subs_generation` | process object | `new_process` in `launch` | dropped with the process at cleanup; `speed_target_touched` also reset on connect |
| `peaks`, `peak_max`, `peaks_started`, `peaks_warned` | session identity (derived from the audio file) | `waveform.ensure_peaks` / `compute_peaks` | session removed; `peaks_started` also cleared when a computation is rejected (session no longer registered) or fails |
| winbar, autocommands, waveform band/window, keymaps | binding resources | attach (`init.attach_buffer`, `status.apply_win`, `waveform.open`, `keys.apply`) | `on_detach` |
| current-line mark, loop range marks, waveform position marker | process-state display | time-pos/loop toggles | `on_process_exit` (and `on_detach`)

Attachment happens in `setup()` via `BufReadPost` (and `BufEnter` as a safety net) for buffers matching `config.files` (default `*_proof.txt`), plus the explicit command `:HljodAttach [audio]` for files that break the pattern. Proofreading files are plain `.txt` that the plugin must not steal globally.

Filename derivation, in the same directory as the proofreading file: `<clip>_proof.txt` gives the stem `<clip>`; the audio file is searched in order among `config.audio_exts` (default `{ ".mp3", ".wav", ".m4a", ".flac" }`) and the first existing file wins; the original subtitle is `<clip>.srt` and the revised one is `<clip>_proof.srt` next to the proofreading file. If no audio file is found the plugin reports it with `vim.notify` and does not start mpv.

The line parser matches `^%[(%d+):(%d+)%.(%d+)%]%s+(.-):%s+(.*)$` and converts the time as `minutes*60 + seconds + fraction`, where the fraction is read generically (`0.<digits>`) so `cc` with two digits works but three digits do not break parsing. A segment without a `SPEAKER:` part is read with an empty speaker. Lines that belong to no segment (orphans before the first timestamp, malformed timestamp-like lines, empty-label lines) are warned about with line numbers at save instead of being dropped silently.

The proofreading file is created by the explicit command `:HljodInit [path]` (Lua: `require("hljod").init(path)`), never implicitly: attaching a buffer whose clip has WhisperX output but no proofreading file only shows a notification that names the command (automatic attach once per buffer, `:HljodAttach` every time). The command never overwrites an existing file (the file is opened exclusively). Source order: `<clip>_raw.json`, `<clip>.json`, then `<clip>.srt`. The JSON is preferred because its segment starts are the times the downstream tool (`transcript2pandoc.py --proof`) matches on, by start rounded to centiseconds; an srt can sit a fraction of a second earlier. The conversion is the pure `parser.json_to_proof_lines` next to `srt_to_proof_lines` and shares its `[mm:ss.cc]` formatting; a JSON start is rounded once, straight to centiseconds, while an srt time is already whole milliseconds and is rounded with `(ms + 5) // 10`. A segment without a speaker label takes its words' speaker when they all agree and is otherwise written without a label, as an srt cue without one is. File discovery and creation live in `paths.lua` (`clip_stem`, `find_sources`) and `init.lua`.

The proofreading file is the only source of the transcript text; everything else lives in sidecar files anchored in the recording time, and the display layer is to be switchable on and off (`docs/research.md` section 5). Coverage is the first sidecar (`<clip>_coverage.jsonl`, see Coverage below); annotations have their own file (`<clip>_annotations.jsonl`, see Annotations below), kept apart because coverage is measurement and annotations are interpretation.

The time table is rebuilt on `TextChanged`, `BufWritePost` and attach, and `line_for_time(t)` is a binary search that returns the index of the last line with start `<= t`, `nil` before the first line and the last line after the last start. `time-pos` events can arrive many times per second and only line changes may cost work.

## IPC

One persistent `vim.uv` pipe per session, never one connection per command. mpv forgets `observe_property` on disconnect and observations keep flowing over several commands on the same connection.

Sending: each command is sent as a JSON line `{"command": [...], "request_id": <n>}` with a rising id per session starting at 1. Callers get `on_ok(data)` / `on_err(message)`, and replies are matched to `request_id` in a `pending` table while events without a matching id go to subscribers.

Receiving: the libuv read callback buffers raw bytes in a string, splits on `\n`, keeps an incomplete tail and decodes each complete line, and everything that touches buffers, the cursor or messages runs in `vim.schedule` wrapped from the reader. Bytes arrive in arbitrary chunks and Neovim's API must not be touched in a libuv callback.

Connection at start: `player.lua` starts the mpv process and `ipc.lua` tries to connect with backoff (delays 0, 50, 100, 200, 400, 800, 800, 800, 1000, 1000, 1500, 1500 ms, about 8 s in total) while commands issued in the meantime are queued FIFO and flushed on connect.

Errors and a dead connection: an mpv reply with `error != "success"` goes to the callback's error branch (for example `get_property time-pos` before file start is `nil`, not fatal); on EOF/error on the pipe, queued and pending commands fail with "connection closed", the pipe is closed and the session is marked dead: the close handler only sets the state (no message, no socket removal). The socket file is removed in process cleanup (`cleanup_process`, once the owning process has exited and is still current) or as a leftover at the next start probe; the "mpv exited" message comes from the process exit handler. No automatic reconnect; restart happens with `:HljodStart`. Until the dead process has exited, `start` is refused: it returns false with a notice that mpv is still shutting down, play actions report not running, and no restart is deferred (a stopped mpv that is still exiting, by contrast, restarts once it has gone).

Socket path: `/tmp/hljod-<8 hex of sha256 of canonical audio path>.sock`, short enough that macOS `sun_path` (104 bytes) is never a problem.

Socket cleanup: before mpv start, if the socket path exists, a short connect is attempted: if it succeeds the socket belongs to a live mpv and start is aborted with a message (never kill someone else's session); if it fails (ECONNREFUSED/ENOENT) the file is removed as leftover after a crash. On stop or detach `quit` is sent, the pipe is closed, process exit is awaited and the socket file is removed if it is still ours. Stop keeps the buffer attached (stopped state, bindings remain); detach releases the buffer completely.

## Player and window

The default is the editor waveform band inside Neovim (`config.waveform_editor = true`) with mpv running without a window (`--no-video`). mpv's own window with `showwaves` is opt-in via `config.window = true`; both can be enabled at the same time.

Window arguments are `mpv --idle=yes --pause --keep-open=yes --force-window=yes --input-ipc-server=<sock> --lavfi-complex="[aid1] asplit [t1] [ao] ; [t1] showwaves=s=900x160:mode=cline [vo]" --audio-pitch-correction=yes <audio>`. `asplit` lets the same audio be heard and drawn, `--pause` gives a controlled start, `--idle`/`--keep-open` keep the process alive for IPC between plays, and pitch correction keeps speech tone at higher speeds.

Without a window (`config.window = false`) mpv is started with `--no-video --force-window=no` plus the other flags. Consequence: the secondary subtitle is not rendered by mpv without video, but it is still readable as the `secondary-sub-text` property; the editor shows the original with the compare key via the mini.diff overlay.

Extra flags can be added without code changes via `config.mpv_args_extra`. Tests use the same hook to replace window flags with `--ao=null --vo=null --no-video`.

## Editor waveform

A thin waveform window above the proofreading buffer shows the audio as text (block characters). Peaks are computed once from the audio file; playback position and loop span are marked with extmarks. mpv runs without a window by default when the editor waveform is used.

Peaks are computed asynchronously at attach by spawning ffmpeg to decode to raw s16le mono and taking the max absolute value per 0.1 s bucket in Lua (full-rate path, about 0.7 s for a 10 minute clip). The band redraws only when the position column, span or window width actually changes, never on every `time-pos` event.

The view is a 120 s window (configurable) that pans to keep the position about one third in; in loop mode the view locks to the span with a small margin. The waveform band height is configurable per part (`waveform_rows`, `waveform_span_rows`, `waveform_time_rows`).

## Loop mode

`config.loop_back_seconds = 20` (N) and `config.loop_seconds = 30` (M) by default. The values are working values, not evidence-based; context around a span helps (`docs/research.md` section 3). The loop is always set with explicit `set_property ab-loop-a`/`ab-loop-b` (the value `"no"` turns it off), never with mpv's stateful `ab-loop` command.

Loop mode has two states with the same toggle key: continuous listening and loop-and-correct. Each transition defines what happens to playback, the loop and the cursor.

Transition continuous → loop (key press at playback position P): current `time-pos` is fetched fresh with `get_property` at the key press, the heard line H is `line_for_time(P)`, span start S is `max(0, P - N)` and end `S + M` clamped to duration, bounds are set with `set_property ab-loop-a/b`, playback seeks absolute+exact to S and plays (even if paused), and the cursor moves to line H at the start of its text so correction can begin. The mini.diff overlay is not part of loop mode: it has its own key (see Compare overlay below). The extmark for the current line keeps following the audio and therefore jumps to the line heard at S, and cursor follow is suspended while the loop is on so the cursor stays on H.

Transition loop → continuous (same key, the spot is corrected): both loop bounds are set to `"no"`, playback continues from wherever it is inside the span with no seek and with pause state unchanged, and the cursor is left where correction left it if follow was off: if follow was on it resumes and the cursor syncs to `line_for_time(current position)`.

The compare overlay: the reference text is the machine original reshaped to proof format, one line per cue from the original srt with the same `[mm:ss.cc] SPEAKER: text` form as the proofreading file (built by the parser, cached per session, and each cue paired with the proofreading line by time: not by index, so merges, splits and removed lines only mark the affected lines). The compare key (`compare_toggle`, `:HljodCompareToggle`, default off, independent of loop mode and of whether mpv runs) sets it with `MiniDiff.set_ref_text(buffer, reference lines)` and turns the overlay on if not already on (state read with `MiniDiff.get_buf_data(buffer).overlay` because `toggle_overlay` only toggles); pressing it again turns the overlay off. The intent is kept in `session.compare_on`, which the winbar shows as `COMPARE`. Loop entry, exit and shift do not touch the overlay. `config.diff_overlay = false` disables it entirely (the key then only gives a notice). Compare is a text feature, not process state: it survives `:HljodStop`, a restart through a play key and an mpv crash, and is turned off only by the key or when the buffer is detached. While it is on, every rebuild of the segment table (TextChanged) sets a new reference, because the pairing of cues with lines depends on the line timestamps; the parsed machine srt is cached per session (`ref_base`) so this stays cheap.

Loop-span line marking is controlled by `config.loop_mark` (`"sign" | "line" | "both" | "none"`, default `"sign"`). In sign mode the extmark priority is 150, lower than mini.diff's default (199), so the diff sign wins when both sit on the same row in a one-column signcolumn. README recommends `signcolumn=yes` (or `yes:2`) so the gutter does not shift on loop toggle.

Visual mode (charwise, linewise or blockwise selection, mode `x`): `play_from_line` and `loop_toggle` are also mapped in `x` and then act on the selected lines instead of the cursor line (the key callback reads `line("v")` and `line(".")` and leaves visual mode). A line belongs to the last timestamped line at or above it (`segment_index_at`, shared with play from line, so untimestamped lines belong to the segment above). The span runs from the start of the first selected line's segment to the start of the segment after the last selected line's segment; for the last segment of the file the end is the duration, else start + 10 (as `to_srt`). Both actions start mpv when it is not running (`start_for_play`, with its `pending` restart handling) and bind their chain to the process that comes up. `loop_range` sets the bounds through the same `engage_loop` chain as `toggle_loop` and `shift_loop` (set `ab-loop-a`/`ab-loop-b`, seek to the span start, unpause); with a loop already on it replaces the bounds, and the cursor stays where the selection was. `play_range` turns an active loop off first (otherwise mpv would loop instead of reaching the end), seeks to the span start, unpauses and, once the unpause is confirmed, sets `session.play_until = { from, to }`. The time-pos observer pauses (`set_property pause true`) when the position reaches `to`, ignoring reports earlier than `from - 0.5 s` that were already in flight when the seek was sent. `begin_writes` clears `play_until` for every action that writes position or pause, so any later seek, play, pause or loop action ends the play-once boundary. Pause lands within one observer tick after the end (tens of milliseconds), not at the exact sample.

Shift span forward/backward: only in loop mode. The start is moved by `config.loop_shift_seconds` (default M, so forward lands in the next M-second block), clamped to `[0, max(0, duration - M)]`, bounds are reset, playback seeks absolute+exact to the new start and plays, and the cursor moves to `line_for_time(new start)`. If the loop is off a shift key does nothing to playback or cursor and gives a message.

Action notifications (speed, loop, seek, follow, compare) use `vim.notify` with title "hljod" and a stable `opts.id` per action kind (`hljod-speed`, `hljod-loop`, `hljod-seek`, `hljod-follow`, `hljod-compare`) so a notifier that supports replacement (e.g. snacks.nvim) replaces the previous notice of the same kind instead of stacking; plain `vim.notify` ignores the id. `config.notify` can be `true`/`false` or a table per action with keys `speed`, `loop`, `seek`, `follow`, `compare` (unknown keys warn). Play/pause is intentionally silent.

mini.diff is an optional dependency: the integration does `pcall(require, "mini.diff")` and wraps calls in `pcall`; if it fails (module missing or not set up) one notice is given per session and everything else works exactly as without mini.diff. The user is instructed in README to set up mini.diff with `gen_source.none()` because the plugin must never override a global mini.diff configuration (for example the git source for other buffers), and `config.diff_overlay = true` (default) can disable the feature even when mini.diff is present.

## Follow (cursor follows audio)

`observe_property time-pos` on the persistent connection feeds a handler that does a binary search in the time table and acts only on line change.

The current line is always marked (when observation is active) with an extmark in the `hljod_current` namespace over the whole line and highlight group `config.hl_group` (default `"CursorLine"`). The extmark is set in `vim.schedule` and only when the line actually changes, and it is cleared before the first line and on buffer wipe.

The cursor is moved by follow only when `follow_cursor` is on (default off, own toggle and command `:HljodFollowToggle`, state per buffer/session) and the loop is off; then the cursor is set to the line with the column preserved and clamped to line length, and the view is centered (`zz`) only if the line is outside the visible window.

Explicit cursor moves that are not follow: entering loop mode places the cursor on the heard line regardless of follow state, and shifting the loop span places it on the new span's first line. While the loop is on follow movement is fully suspended (the extmark keeps showing what is heard). On exit back to continuous mode follow resumes per the loop rules above.

Rebuilding the table on `TextChanged` does not move the cursor; the next `time-pos` event recomputes line-for-time against the new table. Detach or buffer wipe removes the observation and the extmark; stop keeps the binding but stops playback.

## Subtitles from the buffer

The revised srt is written to `<clip>_proof.srt` next to the proofreading file, atomically via a temporary file in the same directory plus `os.rename`, on every `BufWritePost` on an attached buffer and once at mpv start (from the buffer's current content). mpv must never read a half-written file on `sub-reload`.

Generation is a pure function `parser.to_srt(lines, last_end)` that builds one block per parseable line with start from the line, end from the next line's start, and for the last line `last_end` (the session's known duration, otherwise `start + config.srt_last_seconds`, default 10). Timestamps are written as `HH:MM:SS,mmm` and the subtitle is written as speaker runs `[SPEAKER]: text` per cue (empty speaker gives only the text; a speaker change inside the segment becomes its own line in the same cue, timestamp inherited). Non-monotonic times in the file produce a warning instead of an invalid srt.

In mpv both files are loaded at start with `sub-add <file> auto`, then `track-list` is read, tracks are matched on `external-filename` and `sid` is set to the revised one and `secondary-sid` to the original (`auto` alone does not select a track in mpv 0.42.0 headless).

On save `sub-reload` with no argument is sent to mpv when the session is alive; that reloads the primary (revised) track so a saved changed word appears in `sub-text`. The original normally never changes during a session and needs no reload. If `config.subs_original = false` only the revised track is loaded.

The secondary subtitle is rendered in mpv's window above the primary one (only when video exists, that is the waveform window). With the compare key the editor's own "original and revised together" is the mini.diff overlay: the machine version's lines as reference against the buffer.

## Save warnings

`BufWritePost` warns about edits that hljod's `transcript2pandoc.py --proof` refuses (krissen/hljod@c61bc26, krissen/hljod@abd5ee7), through `subs.warn_proof_problems`, after the revised srt is written. It warns and never blocks. The rule set is one pure function, `proof_rules.save_problems(lines, ctx)`, with `ctx = { segments, corrections }`: `segments` from `proof_rules.machine_segments(decoded JSON)` (hljod's `load_segments_from_json`), `corrections` the decoded `corrections.json`. `subs.lua` reads the files and caches the parsed JSON per file version; a failure anywhere in the check is caught and reported once, so a bug in it cannot stop a save.

The check mirrors hljod's code (the refusal list on #12 for abd5ee7 agrees with it), not its documentation, and each rule's comment in `proof_rules.lua` names the hljod function it follows. The stages run in hljod's order. Gating, as the code does it: parsing problems stop the matching; matching problems stop the row checks and the key check; within a row the first failing check stops that row; the word-timestamp stage (6) runs only when nothing at all was found. The checks of the existing `corrections.json` (stage 1 and the key and orphan-note checks) are reported whatever else is found. Each gate is where hljod stops, so a problem past it would be a guess about a file hljod never gets to read:

1. An existing `corrections.json` with `global` or `insert` (`corrections_from_proof`).
2. Parsing (`parse_proof_lines`): unknown speaker label on a timestamped line, timestamp or speaker label inside a line, and the orphan, malformed and empty-label lines that `unparsed_lines` already reports (not repeated). The label set is the transcript's speakers, the keys of `speakers` in `corrections.json` and `SPEAKER_\d+`; without the JSON only `SPEAKER_\d+` and the keys of `speakers` count, since a word before a colon in the file may be text that hljod reads another way; that can only miss a problem.
3. Matching (`_match_with_offset`, `_match_proof_segments`): every timestamped line must match a machine segment at its start within 0.0101 s, at its own time or at the one constant offset that puts the first line on the first segment (a file made from a clip's srt counts time from the clip's start). hljod stops at the plain match when the first line names a segment at its own time; hljod#18 (open) points out that this also refuses a clip file whose first time happens to coincide with a segment, so the shifted match is tried in that case too and, when it holds with a positive offset, nothing is warned about (the one place where this check is deliberately more lenient than hljod's current code). Only a positive offset counts: a clip file's times lie before the transcript's, while a file whose first line was deleted starts at a later segment and gives a negative one, which stays refused. A machine segment the file leaves out is merged into the line above; one before the first line, or all of them in an empty file, are refused.
4. Per row (`_split_rule`, `_deleted_members`, `_diff_pieces`): a speaker change must follow a sentence end; a merged segment must keep at least one word in the word diff against the row's text (a port of `difflib.SequenceMatcher` with `autojunk=False`, as hljod calls it in `_diff_pieces`; a change there in hljod must be mirrored, and a 200+ word line with a word that is more than 1% of it, where `autojunk=True` would refuse, is a unit test and a cross-check case so that a switch in either program shows up; hljod's list calls the rule exact only when none of the segment's words occurs in the line, but a word that difflib aligns elsewhere is refused too, and the port agrees with hljod on such a case and on the random edits of `scripts/crosscheck-proof.py --fuzz`); with a speaker change the edited text must have the machine text's number of sentences. The first failing check of a row stops that row, as in hljod.
5. Keys (`_segment_key`): a segment that gets a rule (speaker, words or split changed, or a merged member) must be nameable by `MM:SS` or `MM:SS.s`. The existing `corrections.json` is checked for keys that name several segments and for notes under keys that name none.

6. Word timestamps (`apply_corrections`, `split_segment_by_sentences`), only when nothing above was found: a row with a speaker change needs word timestamps (joined as `_merge_into` joins them, so one merged half without words empties the lot), the same number of sentences in the edited text as in the word tokens, and no sentence that occurs twice in the text.

Also in stage 4: text added to a segment with no text (`_text_replacements`).

Python's `str.split()` and `str.strip()` are mirrored (no-break and other Unicode spaces split words), as is `round()` (halves to even) for the time column.

Not checked, because they need hljod's replacement search or its round trip and cannot be decided exactly here: a replacement that cannot be located uniquely because its words recur inside one speaker's part (`_text_replacements`, hljod's "går inte att peka ut entydigt"), a result that does not rebuild the file (`_check_proof_round_trip`, which hljod itself counts as a bug), notes in `corrections.json` that cannot follow their change or sentence, and invalid `corrections.json` content beyond what is listed (`normalize_corrections`). Rules carried over from the existing `corrections.json` (notes, replacement notes) are not counted for the key check, so that check can miss a collision but never invents one; a note on a segment that cannot be named is not reachable, since any key that names exactly that segment is also one of its two generated keys.

hljod@abd5ee7 made a removed timestamp acceptable, so there is no warning for it; the case that replaced it is a merged segment that keeps no word. Edited timestamp values (retiming) stay refused and are the unmatched-timestamp rule.

Keeping in step: `scripts/crosscheck-proof.py --hljod <hljod checkout>` runs about thirty built-in cases (the `samtal` fixture with one edit each, a synthetic transcript with close segments, `corrections.json` variants) and, with `--fuzz N`, N random edits (`--fuzz-source samtal`, the fixture, or `synthetic`: short transcripts with close starts, empty texts, full, partial or no word timestamps, and random `corrections.json` files) through both hljod's conversion and `proof_rules.save_problems` (via `scripts/proof_verdict.lua`). It fails when a warning is not a refusal or when a refusal that is checked is not warned about; refusals that are not checked are listed as such. Together the two sources reach every rule the check has. `scripts/bench-proof-rules.lua [segments] [max_seconds]` times `save_problems` on long synthetic files (a clean one, every other line relabelled, all but one timestamp removed, nothing matching); the key check parses each decimal key once, so 3000 relabelled lines take about 0.15 s. Run the cross-check after a change in hljod's `--proof` rules, and change the rule here and in this section together.

## Coverage

Coverage answers one question: which parts of the recording were played, at what speed. It is derived from playback and never from whether a line was changed, because an unchanged line may be a checked and correct one or an unread one (`docs/research/method.md`). It lives in its own file, `<clip>_coverage.jsonl` next to the proofreading file: measurement and interpretation are kept apart, so the annotations (a separate file, later) can be rebuilt or dropped without touching the measurement.

The file is JSON Lines with one object per closed span: `{"start", "end", "speed", "mode", "created"}`, times in seconds of the recording rounded to milliseconds, `mode` either `play` or `loop`, `created` an ISO 8601 UTC time. It is append-only: one write per span, opened with `a`, earlier lines never rewritten. A line that does not decode, or decodes to something that is not a span, is skipped with one warning per load and is never fatal. The functions for the format, the union and the status are pure in `coverage.lua`; `player.lua` holds the wiring.

Spans are tracked from the existing `time-pos` observer, with no polling, and their boundaries come from what mpv reports, not from guessing from the size of a position step or from what the plugin requested. A span is open while playing. It is closed and appended on pause, on stop, detach and process exit, and on `VimLeavePre`. A span with no length is not written.

A seek closes a span. mpv emits a `seek` event when any seek starts (a user seek, play from line, a loop toggle, and the A-B loop wrap, which is a seek too) and `playback-restart` when playback resumes after it; `client.on_event` already receives both. On `seek` the open span is closed at the last position seen before the event, which is a position from before the seek because events are in order on the socket. From then until `playback-restart` positions open or extend nothing; the last one seen is where playback lands, and once the seek is done the next position opens a span there. This is why a position event that was in flight across the seek cannot start a span at the old position, and why a small forward seek never bridges the skipped audio.

The position write generation that `begin_writes` keeps was considered for this and not used. It is bumped when the action is sent, not when mpv applies the seek, so an event in flight across the seek carries the new generation with the old position; and it misses the loop wrap, which no user action writes. The seek events cover both cases, so the generation would only be a second, weaker mechanism, and it is not kept in the tracker.

Resuming after a pause opens a span at the last position seen only when that position came after the latest seek (the tracker's `fresh` flag, set by any numeric position after a `seek` event). When `pause=false` arrives before the post-seek position, as in play from line, nothing opens at the stale position and the position that follows opens the span.

Two rules remain for what mpv does not announce. A backward step (more than `coverage.BACKWARD_EPSILON`, 5 ms, to allow jitter) always closes the span whatever its size, because playing never moves backwards. A forward step beyond the jump limit closes it, as a safety net for a stall.

A speed or mode change (loop on or off, a new speed) without a seek is a continuous step, and the two spans share one boundary so that no played audio is dropped. The interval between the last event of the old span and the first event of the new one is played audio, and it goes to the span with the faster speed, which is the conservative choice for the listened threshold: if the old speed is at least the new one, the old span is extended to the current position and the new span opens there; otherwise the new span opens at the old span's last position. The speed of a span is the speed mpv reports: the plugin observes mpv's `speed` property (observer id 3) and uses that value, not `speed_cache`, which is set when the request is sent and is not reverted when mpv refuses it. A refused speed change therefore never changes what a span is labelled with, and an accepted one is picked up by the next position event. The mode comes from `loop_on`.

Pause was not observed before; the plugin now observes mpv's `pause` property (observer id 2, next to `time-pos`). While paused, position events do not open or extend a span, so seeking in a paused player never counts as played. Resuming opens a span at the last known position when it is fresh (see above), so the first fraction of a second after a resume or a play-from-line is not lost to the first event arriving late.

The jump limit is `coverage.JUMP_LIMIT` = 1.0 s of recording per unit of speed (so 1.0 s at normal speed, 2.0 s at double speed). It is only a safety net now, because seeks are caught by mpv's seek events. Position events normally arrive every few tens of milliseconds, so a real step is far below the limit at any speed the plugin sets. The failure it risks is the safe one: when the editor stalls for more than about a second the span is split, and the stalled stretch is not counted as heard.

A span counts as listened when its speed is at most `coverage_max_speed` (default 1.5; `false` means no limit). The limit is a method choice for the user, not a property of the tool, so the default is permissive and every span keeps its speed. Faster spans are written with their speed and kept out of the status, so the threshold can be changed later without losing data. The status of a segment `[start, next start)` is `avlyssnad` when the union of the counting spans covers it completely and `ogranskad` otherwise. The last segment ends at the recording's duration, or at its start plus `srt_last_seconds` while the duration is unknown. A tolerance of 0.05 s applies at each edge of a segment and between two spans, because position events are discrete and a span never starts exactly on a segment start. The status is a pure function, `coverage.derive(segments, spans, opts)`.

The status line shows the share of the spoken time (the sum of the segment durations) that is `avlyssnad`. It is recomputed when a span is closed, when the table is rebuilt and when a process connects (the duration is then known), not on every `time-pos` event.

Jump to the next or previous unreviewed segment (`next_unreviewed` `n`, `prev_unreviewed` `N`, `:HljodNextUnreviewed` / `:HljodPrevUnreviewed`, both with a count): `player.goto_unreviewed` takes the status from the same `coverage_derive` call as the winbar share (`coverage_recompute` uses it too), so the jump and the percentage cannot disagree, and the span still open is not counted by either. The walk is in file order (`coverage.unreviewed_target`, pure): the current segment is the last one starting at or before the cursor line (`player.segment_index_at`, so continuation and blank lines count with the segment above; 0 when the cursor is before the first one), "next" is the first unreviewed segment after it and "previous" the last one before it, a count repeats the step, and past either end the walk wraps with a notice (Vim's search wrap; on the only unreviewed segment "next" wraps to itself). The cursor lands on the segment's timestamp line, column 0, with a jumplist entry at the start (`m'`, as Vim's `n` sets one) and folds opened at the target (`zv`). The player is not touched: no seek, no state change. With no session for the buffer (not attached) or no coverage loaded there is a warning notice and nothing moves; with nothing unreviewed an informational notice and the cursor stays.

## Annotations

Annotations are bookmarks, tags and comments on spans of the recording, interpretation kept apart from the coverage measurement and from the transcript: they never change the proofreading file. The file is `<clip>_annotations.jsonl` next to the proofreading file, one W3C Web Annotation per line. Unlike coverage it is not append-only: annotations can be edited and deleted, so the file is rewritten whole on every change, atomically (a temporary file next to it, then a rename), sorted by start time, then `created`, then `id`. The file is read from disk before every change, so what another tool added in between survives. hljod (`transcript2pandoc`) reads the same file, so the format below is a contract.

One annotation per action: a bookmark, a tag (one code) and a comment are separate lines, even on the same span. One tag maps to one REFI `Coding`.

```json
{"@context":"http://www.w3.org/ns/anno.jsonld","id":"urn:uuid:3f1c0000-0000-4000-8000-000000000000","type":"Annotation","motivation":"tagging","created":"2026-12-15T09:12:00Z","body":{"type":"TextualBody","purpose":"tagging","value":"trygghet"},"target":{"source":"intervju03.wav","selector":{"type":"FragmentSelector","conformsTo":"http://www.w3.org/TR/media-frags/","value":"t=12.5,47.25"}}}
{"@context":"http://www.w3.org/ns/anno.jsonld","id":"urn:uuid:9a020000-0000-4000-8000-000000000000","type":"Annotation","motivation":"bookmarking","created":"2026-12-15T09:13:00Z","target":{"source":"intervju03.wav","selector":{"type":"FragmentSelector","conformsTo":"http://www.w3.org/TR/media-frags/","value":"t=61.2"}}}
{"@context":"http://www.w3.org/ns/anno.jsonld","id":"urn:uuid:c47e0000-0000-4000-8000-000000000000","type":"Annotation","motivation":"commenting","created":"2026-12-15T09:14:00Z","modified":"2026-12-15T09:20:00Z","creator":{"type":"Person","nickname":"KN"},"body":{"type":"TextualBody","purpose":"commenting","value":"Ironiskt menat? Jfr 03:10."},"target":{"source":"intervju03.wav","selector":{"type":"FragmentSelector","conformsTo":"http://www.w3.org/TR/media-frags/","value":"t=95,101.5"}}}
```

Fields:

- `id`: `urn:uuid:` with a random (version 4) UUID, stable over edits. REFI GUIDs can be derived from it as UUIDv5.
- `motivation`: `bookmarking`, `tagging` or `commenting`. A bookmark has no body.
- `target.source`: the audio file's base name, so the folder can be moved.
- `target.selector.value`: Media Fragments `t=start,end` in seconds, rounded to milliseconds, or `t=start` for a point. Only plain seconds are valid (at most three decimals, `start` >= 0, `end` > `start`); no `npt:` prefix and no `hh:mm:ss`.
- `created` always; `modified` after every edit, of the body or of the span. UTC, ISO 8601, seconds.
- `creator`: only when `annotation_creator` is set (empty by default, so no personal data is written by default), written as `{"type":"Person","nickname":<value>}`.
- No segment key and no text offsets: the anchor is time only. A reader that needs the line derives it from the proofreading file.

Timeline: the `t=` seconds are on the timeline of the proofreading file's `[mm:ss.cc]` stamps, which is also the timeline of the audio hljod.nvim plays and of `<clip>_coverage.jsonl`. The sidecar carries no offset.

Points: tags and comments always have a span; only bookmarks may be points. A tag or comment made with the cursor on a line takes that line's segment span (its start to the next stamp; the last segment ends at the recording's duration, or after `srt_last_seconds` while it is unknown, as in coverage). With a loop on it takes the loop span, and with selected lines (visual mode) the span from the start of the first line's segment to the end of the last line's segment. A bookmark is a point at the playing position (the start of the cursor segment only when nothing plays), or a span for a loop or a selection.

Text: UTF-8 without a BOM, LF line endings, one object per line. hljod.nvim does not normalize Unicode (Neovim has no NFC function): a tag's `body.value` is written byte for byte as the trimmed line it was picked from in the code list, and a free-text tag as typed, trimmed. Matching is exact and case-sensitive.

Reading: only a file that does not exist reads as empty; one that exists but cannot be read stops every capture, edit and delete with a message, and is never written over. A line that does not decode, has a field of the wrong JSON type (`id`, `type`, `motivation`, `created`, `modified`, `creator`, `body`, `body.value`, `body.purpose`, `target`, `target.source`, `target.selector` or its `value`; null counts as wrong), lacks `id` or `motivation`, has a motivation other than the three, has no valid `t=` selector, or is a tag or comment without a span or without body text, is skipped with one warning per file and path, and is kept. A rewrite writes the valid annotations first, sorted, then the kept lines in their original relative order, unchanged. Blank lines are dropped. An annotation that was read and not edited is written back byte for byte; an edited one is written with the key order above and with every field it had, including fields this plugin does not know, so another tool's additions survive. An edited annotation is re-encoded with `vim.json`, so a number in a field this plugin does not know that is not exactly representable as a double (an integer beyond 2^53) loses precision; lines that were not edited are never re-encoded.

Code list: `codes.txt`, found by searching upward from the proofreading file's folder, overridable with `annotation_codes = <path>`. One code per line; the BOM on the first line is stripped, lines are trimmed, and blank lines and lines starting with `#` are ignored. Without a code list, tags are free text; with one, the prompt completes from it and still takes free text. Parent, color and description (the 1:1 mapping to REFI `.qdc`) are a later extension of the line format; v1 reads the code name only.

Capture and display: the span is chosen when the key is pressed and kept across the prompt. An annotation belongs to the line of the segment its start falls in, and one that starts before the first stamp belongs to the first line, one that starts at or after the last stamp to the last line (the last segment's end is provisional until the duration is known). The display is redrawn when the segment table or the duration changes (user event `HljodSegmentsChanged`, fired by `player.lua`), when that changes what the mapping depends on. Segment spans come from `coverage.segment_spans` (sorted by start, each ending where the next starts), the rule coverage uses, so with out-of-order or repeated stamps an annotation and the coverage of a line still agree; a segment that a repeated stamp leaves empty cannot be annotated. Edit and delete act on exactly the annotation that was picked: it is found again by its position and its id, motivation and selector, and when it is gone or ambiguous nothing is changed. The sidecar is written through `atomic.lua`: a temporary file per writer in the same folder, the existing file's permission bits kept, removed on every error. Delete and edit act on the annotations of the cursor line and ask which one when there are several; edit changes a comment's text or a tag's code and sets `modified`. The display is signs (`b`, `t`, `c`, or `*` when a line has several kinds) or virtual text per line, off by default, toggled with `annotate_display`.

## Keys

One common prefix for everything, default `<localleader>` (Vim's prefix for buffer-local mappings, kept free from global `<leader>` mappings such as gitsigns `<leader>h...`), as its own setting `config.keys_prefix`, and the keys after the prefix as data. `§` is a convenient alternative on a Swedish keyboard. Same scheme in Neovide and terminal, normal mode only in v1. Apostrophe `'` remains a documented alternative.

Suffixes after the prefix: `play_pause` `<Space>`, `play_from_line` `<CR>`, `seek_back_3` `h`, `seek_forward_3` `l` (the names are historical: the amounts are `seek_back_seconds` and `seek_forward_seconds`, default 3, and likewise `speed_70`/`speed_100`/`speed_140` follow `speed_presets` and the step keys `speed_step_percent`; `keys.describe` and the winbar show the configured values), `loop_toggle` `b`, `loop_shift_back` `k`, `loop_shift_forward` `j`, `follow_toggle` `f`, `compare_toggle` `v`, `annotate_bookmark` `m`, `annotate_tag` `t`, `annotate_comment` `c`, `annotate_edit` `e`, `annotate_delete` `x`, `annotate_display` `a`, `next_unreviewed` `n`, `prev_unreviewed` `N`, `speed_70` `7`, `speed_100` `0`, `speed_140` `8`, `speed_step_up` `+`, `speed_step_down` `-`, `play_from_start` `r`, `stop` `s`, `detach` `d`, `help` `.`. Every suffix is reachable without Option on a Swedish Mac keyboard (enforced by `test_keys.lua`); keys that need Option there, such as `[`, `]`, `{` and `}`, are out. The allowed suffixes are letters a–z and A–Z, digits, `<Space>`, `<CR>` and the characters `.`, `,`, `-`, `+`, `'`. Speed steps are additive percentage points (100 → 103 → 106). `play_from_line`, `loop_toggle` and the three capture keys (`annotate_bookmark`, `annotate_tag`, `annotate_comment`) are mapped in visual mode as well as in the modes of `config.keys_modes`. All actions are also exposed as user commands (`:HljodPlayPause`, `:HljodLoopToggle`, `:HljodCompareToggle`, `:HljodDetach`, `:HljodHelp` and more), so key bindings are never the only way in. A user's `config.keys` contains complete lhs strings (or `false` to disable an action) and replaces prefix+suffix per action.

Each mapping is set buffer-locally with a `desc`, and if which-key.nvim is present the plugin registers a `+hljod` group under the prefix. No dependency is forced.

Known cost of the `'` prefix (documented in README): it shadows the mark jumps `'b`, `'f`, `'h`, `'j`, `'k`, `'l`, `'r`, `'s` (named marks), `'.` (last change) and `'0`, `'7`, `'8` (jump-list positions) in proofreading buffers; backtick variants keep working and `''` (jump back) is not shadowed. The default `<localleader>` shadows none of these.

## Tests

mini.test with `tests/minimal_init.lua` and `make test` running `nvim --headless --noplugin -u tests/minimal_init.lua -c "lua require('mini.test').setup()" -c "lua MiniTest.run()"`. mini.test runs sequentially by construction.

`tests/minimal_init.lua` looks for mini.nvim in order: `$HLJOD_MINI_NVIM`, `./deps/mini.nvim`, `stdpath("data") .. "/lazy/mini.nvim"`.

Real-mpv tests: each mpv test file generates a CBR sine tone with ffmpeg in a unique directory under `./.tmp/tests/` in the worktree, opens a proofreading fixture, calls `setup({ window = false, mpv_args_extra = { "--ao=null", "--vo=null" } })` and starts the session. Waits use `vim.wait(timeout, condition, interval)` which pumps libuv events, and assertions read the property back over the same persistent connection (`time-pos` after seek with tolerance 0.15 s on CBR, `speed` after speed change, `ab-loop-a`/`ab-loop-b` after loop toggle/shift, `sub-text` after save and `sub-reload`).

Cleanup is proven, not assumed: `post_case` stops the session in `pcall` even on failure, and each mpv test file has a `post_once` hook that asserts that `pgrep -f "mpv.*hljod-"` is empty after the file and that the socket file under `/tmp` is gone.

Pure unit tests without mpv cover the parser (time expressions including minutes over 59, speaker with colon in text, lines before the first segment), binary search (first/last line, times between lines, time before the first line) and srt generation (small fixture, string for string, last-segment fallback). If mpv or ffmpeg is missing the mpv tests fail loudly instead of being skipped silently.

Test files: `test_parser.lua` (pure parser, time table, srt, speech fixture), `test_player.lua` (real mpv: start, exact seek, speed, play-from-line, observation over several commands), `test_loop_follow.lua` (real mpv: loop bounds after toggle/shift, cursor on heard line at loop entry, suspended follow in loop, line-for-time via extmark and cursor toggle, waveform window), `test_subs.lua` (srt fixture and saved word in `sub-text` against real mpv), `test_save_warnings.lua` (pure: one case per refusal that `proof_rules.save_problems` reports, a clean file, and the file reading and caps in `subs.warn_proof_problems`; the expectations are what `scripts/crosscheck-proof.py` records for hljod's own conversion), `test_waveform.lua` (pure peak calculation, column mapping and rendering plus ffmpeg peaks against the speech fixture), `test_keys.lua` (key table as data), `test_visual_range.lua` (real mpv: visual play-once and loop over selected lines, also from idle, and the compare key), `test_ipc.lua` (unit probes against a local `vim.uv` pipe server) and `test_session_states.lua` (invariant matrix: every public playback action × session state against delayed/broken/late mpv).

## Why mpv

hljod.nvim drives a persistent mpv process over one JSON IPC connection (`ipc.lua`, one `vim.uv` pipe per session). This section records the requirements that choice rests on and why other common players do not meet them. A pluggable player backend is out of scope; if one is ever proposed, this list is what it has to meet.

Requirements, as the plugin uses them (all over the one connection):

1. Pushed position updates: `observe_property` on `time-pos` (`Ipc:observe` in `ipc.lua`, subscribed in the `on_connect` handler of `launch` in `player.lua`), so highlighting and cursor follow react to events instead of polling.
2. Exact seek to a segment start: `seek <t> absolute+exact` (`seek_absolute` in `player.lua`).
3. Runtime speed changes with pitch preserved: `set_property speed` at any time (`set_speed` in `player.lua`) with `--audio-pitch-correction=yes` (`mpv_args` in `player.lua`). The `--audio-pitch-correction` entry in the mpv manual says that a speed different from normal then inserts the scaletempo2 filter, which covers the slower presets as well.
4. A-B looping: `ab-loop-a` and `ab-loop-b` set as properties (`set_loop_bounds` in `player.lua`), cleared with `no` (`toggle_loop` in `player.lua`).
5. Subtitles that follow the buffer: `sub-add` when the tracks are first loaded (and again from `select_tracks` when a track has gone missing), then `sub-reload` after each save so the revised srt shows (`on_buf_write`, `select_tracks` and `load_tracks` in `subs.lua`), plus the machine original as a secondary subtitle through `secondary-sid` (`select_tracks` in `subs.lua`).
6. Optionally a window with a waveform: `--lavfi-complex` with `showwaves` (`mpv_args` in `player.lua`).

mpv documents all of these: the JSON IPC over a unix domain socket with `observe_property` and `request_id`, the seek flags (`exact` is the default for absolute seeks), `--speed` with `--audio-pitch-correction`, `--ab-loop-a`/`--ab-loop-b`, `sub-add`/`sub-reload`, `--secondary-sid` and `--lavfi-complex`.

### ffplay

ffmpeg itself does not play audio; its player is `ffplay`. The ffplay documentation lists run-time control only as key and mouse bindings in its own window, such as pause, seek by 10 seconds or 1 minute, and volume. It documents no socket, pipe, stdin or other IPC interface (the page was searched for these terms and has none). The command-line options `-ss`, `-af`, `-loop`, `-sst` and `-autoexit` apply at start, so changing speed or a subtitle after launch is not possible from outside. The `-ss` option is documented as seeking to the nearest seek point, because in most formats an exact seek is not possible, which does not meet requirement 2. It has no position push (requirement 1) and no A-B loop option (`-loop` repeats the whole input).

### VLC

VLC has three remote-control routes in the documentation read. The rc interface (`-I rc`, with `--rc-unix` or `--rc-host` for a socket) is a text command interface; the command list of the installed VLC 3.0.23 (`longhelp`) has `seek X` in whole seconds, `rate`, `get_time`, `strack` and `add XYZ` (add to playlist), but no A-B loop command, no secondary subtitle, no subtitle reload and no property subscription. The HTTP interface answers `requests/status.xml` or `status.json` and takes commands as GET parameters (`seek`, `rate`, `addsubtitle`, `subtitle_track`, `pl_loop` for the playlist); its README lists no event push, so position has to be polled, and no A-B loop or secondary subtitle command. The seek value is documented as seconds or a percentage, with no exact/keyframe distinction. Pitch is kept at other speeds: the help of the installed VLC 3.0.23 (`vlc -H --advanced`) lists `--audio-time-stretch` as on by default and describes it as playing at a lower or higher speed without changing pitch, so requirement 3 is met; requirements 1, 2, 4 and 5 are not.

Not verified: whether VLC 4 has a JSON or property-observing IPC. The documentation found covers the 3.0 series (the installed build is 3.0.23; the VLC download page shows 3.0.24), and no VLC 4 control documentation was found at the time of reading. Treat VLC 4 as unknown, not as lacking.

### SoX play

`play` is SoX invoked under another name. Its man page documents a `tempo` effect that changes speed but not pitch (WSOLA), so requirement 3 is available, but as an effect in a chain fixed when playback starts. The only run-time control the man page describes is the interrupt key (Ctrl-C skips to the next file, twice in quick succession exits). The man page mentions no IPC, no socket, no subtitle handling, no position events and no A-B loop as a run-time control (`trim` and `repeat` are effects fixed at start). SoX therefore fails requirements 1, 2, 4 and 5 and offers no way to change speed while playing.

### ffmpeg stays optional

mpv is the only required player. ffmpeg is used in two places and neither is playback:

- Waveform peaks for the editor band: `compute_peaks` in `waveform.lua` checks for `ffmpeg` on `PATH` and spawns it to decode to raw s16le mono. Without ffmpeg the waveform band stays empty and everything else keeps working.
- Test fixtures: the integration tests generate sine-tone mp3 files with `ffmpeg -f lavfi` (for example `tests/test_loop_follow.lua`), so the test suite needs ffmpeg but a user of the plugin does not.

### Sources

All read on 2026-12-14. The claims were also checked against the installed builds, mpv 0.42.0 and VLC 3.0.23.

- https://mpv.io/manual/stable/ (JSON IPC, `--input-ipc-server`, `observe_property`, `seek` flags, `--speed`, `--audio-pitch-correction`, `--ab-loop-a`, `sub-add`, `sub-reload`, `--secondary-sid`, `--lavfi-complex`)
- https://ffmpeg.org/ffplay.html (options and key bindings)
- https://wiki.videolan.org/Documentation:Modules/rc/ (rc interface and its options)
- https://wiki.videolan.org/Documentation:Modules/http_intf/ (HTTP interface)
- https://wiki.videolan.org/VLC_HTTP_requests/ (HTTP request commands)
- `vlc -H --advanced` of VLC 3.0.23 (the `--audio-time-stretch` entry)
- The README of the HTTP interface and the `longhelp` output shipped with VLC 3.0.23 (`share/lua/http/requests/README.txt` and `vlc -I cli`, then `longhelp`)
- https://www.videolan.org/vlc/ (current release number)
- https://sourceforge.net/p/sox/code/ci/master/tree/sox.1 (SoX man page source, effects `tempo` and `trim`, interrupt behaviour)
- https://sox.sourceforge.net/ (SoX project page, which links the 14.4.2 release; the old `sox.html` manual page URL returned 404)

## Not built (v1)

Not built: waveform or other audio visualization in Lua beyond the editor text band (mpv does it with showwaves), decoding/buffering/audio output (mpv), the A–B loop mechanism itself (mpv `ab-loop-a`/`ab-loop-b`), speed change or pitch correction (mpv `speed`), subtitle rendering/two-track display/reload (mpv `sid`, `secondary-sid`, `sub-add`, `sub-reload`), mp3 seek accuracy workarounds beyond measured CBR behavior.

Conscious deferrals: the embedded tiling layout from the requirements (waveform band above, right-hand rolling text or other-buffer diff in Neovim's own windows). v1 shows both subtitles in mpv's window, the current line as an extmark in the proofreading file, and the original with the compare key (mini.diff overlay) in the same buffer. Auto-pause on typing and rewind on resume; continuous cursor-to-player sync beyond play-from-line; insert-mode key chords; a key to switch primary/secondary subtitle track; `corrections.json` and the pandoc build; global shortcuts outside the editor (Hammerspoon/skhd); a TUI or web variant; and editing timestamps as a different operation than normal text editing. In the generated right-hand view the speaker side alternates at a turn change and color carries speaker identity; in the proofreading window only color per speaker is possible (neovim/neovim#35341, `docs/research.md` section 5). A retype segment command (retyping beats post-editing above about 20–30 % word errors per segment; `docs/research.md` section 3). Other review state than annotations, annotation export to REFI-QDA, editing an annotation's span from the editor, and a switchable speaker display layer.

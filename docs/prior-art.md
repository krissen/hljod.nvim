# Prior art: transcript proofreading with sound in mpv

There is no existing tool for the described workflow (segment-per-line proofreading files, mpv steered from Neovim, percent speeds, auto-pause, a marker that follows playback in that combination). The nearest are `tsv_edl.vim` (Vim, active, mpv-IPC via socat) and `subed` (Emacs, mature, best designed). The Neovim plugins that are explicitly built for transcription are either abandoned (`transcribe.nvim`) or new, unlicensed and of limited use (`transcript-audio-controller`; cueline follows and edits an SRT against IINA, with no status and no loop). Recommendation: build a thin Lua plugin over mpv's JSON IPC, with `subed` as design forerunner, and keep the IPC core general enough that a TUI and a web UI can reuse the protocol and the key table. No TUI equivalent exists to reuse.

## 1. Neovim and Vim plugins that steer mpv

| Name | URL | Stars | License | Comment |
|---|---|---|---|---|
| tsv_edl.vim (rCut) | https://github.com/scateu/tsv_edl.vim | 105 | GPL-3.0 | Vim (not Neovim-specific). Most relevant. |
| transcribe.nvim | https://github.com/gaalcaras/transcribe.nvim | 12 | GPL-3.0 | Built for transcription, but abandoned. |
| transcript-audio-controller (`transcript-audio.nvim`) | https://github.com/PatJRobinson/transcript-audio-controller | 0 | no license given in the API | New, plain Lua, simple. |
| ass-mpv.nvim | https://github.com/liraymond04/ass-mpv.nvim | 1 | GPL-3.0 | Only .ass; README basically empty. |
| ass.nvim | https://github.com/arch1t3cht/ass.nvim | 8 | MIT | Generic for .ass editing; mpv-IPC not verified. |
| vimpv.nvim | https://github.com/rsuu/vimpv.nvim | 3 | MIT | "edit ass subtitle"; not read further. |
| neovim-shownoter | https://github.com/SteamLUG/neovim-shownoter | 4 | GPL-3.0 | Timestamp per line, search to the line; old mpv-slave technique. |
| nvim-yt-player | https://github.com/sanjay-np/nvim-yt-player | 20 | MIT | Music player via mpv + `vim.uv` pipe. Shows the technique, not the workflow. |

`tsv_edl.vim` (README read). Can: start mpv with `--input-ipc-server=... --pause`; play and pause; move the marker and seek to it (`h/l/j/k` redefined); play a line and stop at its end (via ffplay or mpv); `S` syncs the vim marker to mpv's position, and `gS` does it periodically every second (timer) with a space; `gi/go` and `-` write mpv's current time into the line ("useful when working in a plain text transcript"); reuses a running mpv with the same socket. Cannot: speed key bindings, auto-pause or rewind at pause, percent control. Technique: `system('echo {json} | socat - <socket>)` per command, so a new connection every time (slow and blocking; and mpv forgets observed properties when the connection is closed,).

`transcribe.nvim` (README read, and the author's motivation). Can: load a file or URL, pause, speed in steps, seek ±15 s, insert current time, jump to a timestamp on a line or under the marker, and a "sync mode" that keeps playback in step with the marker's line via timestamps. Cannot: percent, auto-pause, a marker that follows playback (sync goes the other way). Technique: Neovim Python-remote-plugin plus python-mpv; requires `:UpdateRemotePlugins`.

`transcript-audio-controller` (README read). Can: a `:Audio` command (load, play, pause, toggle, speed 0–200 %, seek absolute, forward/back in exact 5/10/30 s, time), normal-mode keys under `<leader>a`, notation shortcuts for analysis in insert mode, socket path via `TRANSCRIPT_MPV_SOCKET`. Cannot (explicitly according to README): start mpv, timestamps, marker status updated while playing. Technique: one-shot commands over a Unix socket with `vim.uv`. No license, so the code may not be reused directly; the ideas (one command, socket path via environment variable, notation) are fine to borrow.

cueline (https://github.com/Bajortski/cueline, no license line in the API): Neovim plugin that follows and edits an SRT against IINA and pauses following for 2.5 s on edit; no status and no loop (`docs/research.md` section 2).

GitHub searches on combinations of mpv, vim, neovim, transcribe and subtitle gave no more relevant hits. `AndrewRadev/subtitles.vim`, which `transcribe.nvim` links to, no longer exists (404). Awesome-neovim and dotfyle were not searched in a structured way; the hits above come from GitHub search and web search, so a plugin listed there without GitHub hits on these words can have been missed.

## 2. subed (Emacs) and Emacs grand strategy

subed: https://github.com/sachac/subed (mirror on Codeberg), 223 stars, GPL-3.0-or-later (SPDX identifier in the files), NonGNU ELPA. Format: SRT, VTT, ASS, TSV. README and `subed-mpv.el`, `subed-common.el`, `subed-config.el` read.

How it syncs:
- One mpv process per buffer with `--input-ipc-server=<socket-dir>/<buffer>` and `--idle`; standard arguments `--osd-level=2 --osd-fractions --keep-open=yes`. The socket directory lies under the temporary file directory.
- Emacs connects over the Unix socket with a list of retries (mpv is not up immediately). The connection is held open, and Emacs sends `observe_property` for `time-pos`, `speed` and `audio-delay`; it is this that feeds "the marker follows playback".
- Two independent directions: `C-c ,` (play seeks to the marker's subtitle when the marker moves) and `C-c .` (the marker follows the subtitle that is played).
- `M-SPC` plays/pauses; `M-j` jumps to the current subtitle; `C-c C-l` loops the current subtitle, with `subed-loop-seconds-before/after` for margins.
- Pause-while-typing (`C-c C-p`): a `post-command-hook` pauses (or slows to the configured speed; `subed-playback-speed-while-typing`, default 0 = pause) at the first keypress, and a timer resumes after `subed-unpause-after-typing-delay` (default 1.0 s) without writing. The variable `subed--player-is-auto-paused` distinguishes automatic pause from the user's own pause, so a manually paused player is not started by the timer. There is no rewind on resume; I found no "rewind" in the code.

Worth borrowing: (a) a persistent connection with `observe_property time-pos`; (b) the difference between auto-pause and user pause; (c) the two sync directions as separate toggles; (d) loop margins before/after; (e) a timer with delay for resume; (f) one socket per buffer. What subed lacks for our needs: rewind (at pause) and percent speed with key bindings.

Nearby Emacs packages: `mpv.el` (https://github.com/kljohann/mpv.el, 157 stars, GPL-3.0, push 2024-11-21, "control mpv for easy note taking") and `org-media-note` (https://github.com/yuchen-lea/org-media-note, 283 stars, GPL-3.0, push 2026-11-06). Both are note-taking tools with timestamps in org mode, not transcript proofreading; not studied closer.

## 3. TUI for subtitles or transcripts with sound

Nothing. GitHub searches on combinations of mpv, vim, neovim, transcribe and subtitle gave only TUI tools that run Whisper (for example `daniianto/whisperx-TUI`, `shamika-tissera/transcriber-tui`, `anoted`), none that let one proofread a transcript against sound. Web search mentioned `stttui` and `cli-whisperer` (Textual), but they concern live transcription. Conclusion: a minimal TUI has no forerunner. It can be built on the same mpv-IPC core (Python/Textual or Lua), but it is a separate track and should wait until the Neovim version works.

## 4. Web and desktop tools

oTranscribe (https://github.com/oTranscribe/oTranscribe, MIT, 1230 stars, push 2026-08-10). README: Esc = pause, F1 = back, F2 = forward, F3/F4 = speed, Ctrl+J (Cmd on Mac) = insert timestamp. In `player.js`: `skipTime = 1.5`, `speedIncrement = 0.125`, speed limited to 0.5–2. `play()` calls `skip('backwards')` before playback, so oTranscribe also backs up 1.5 s at every restart. That is the only open tool I found with documented rewind-on-resume. MAXQDA rewinds 2 s on restart (0–10, settable) and Express Scribe has "Auto Backstep on Stop" in ms; both are proprietary (`docs/research.md` section 2). The player is HTML5 audio, so no mpv.

Transcribe! (Seventh String), the user's previous tool. FAQ read: shortcuts configurable via "press"/"release"-shortcuts; global shortcuts while another program is in focus; fixed restart from a position via LoopRecall; Enter resumes pause (since version 9.20). The FAQ mentions no automatic rewind. What the user lacks in a Neovim version is "global" shortcuts: in Neovim they exist only in normal/insert mode in a terminal, so mappings with Ctrl/Alt in insert mode correspond best.

noScribe (https://github.com/kaixxx/noScribe, GPL-3.0, 2290 stars, push 2026-12-08, latest version v0.8 per `gh`; separate repo `kaixxx/noScribeEditor`, GPL-3.0, 29 stars). The editor repo's README only says "work in progress". I found no documented shortcut list; noscribe.de renders without text for the fetch tool. No off-line documentation of the editor's shortcuts or playback behavior (the site and wiki are overviews; the NORDUnet page gave 403). Users with login can see the service.

Subtitle Edit (https://github.com/SubtitleEdit/subtitleedit, MIT, 15 289 stars, push 2026-12-11). Shortcuts are set in Options → Shortcuts; waveform shortcuts apply only when the waveform has focus. An older shortcut list (4.0.7) contains "Play from just before text", "500 ms back/forward" and "Three seconds back"; "Play next" and "Play selection (repeat)" exist in the grid. These come from search hits, not from the source.

Aegisub (https://github.com/TypesettingTools/Aegisub, fork arch1t3cht/Aegisub). Per the manual one can play 500 ms before the marker's start, 500 ms after its end, first/last 500 ms; older documentation binds them to Q, W, E, D (other lists T instead of D). The waveform can follow the playback marker (auto-scroll). Shortcut bindings are undocumented between sources.

From `docs/research.md` section 2, plus the user tests in section 1:
- FlowScribe (Apache-2.0, web app): segment-wise confirmation and a low-confidence filter as a to-do list; in the user test 2026-12-12 confirmation is set by hand and the tool moves on to the next segment after an edit.
- CLAN Walker Controller: walk length, loop number, backspace per loop, pause and speed; almost a finished specification for loop mode.
- ELAN Transcription Mode: Enter saves and auto-plays the next segment; loop per annotation off by default.
- OCTRA: validation overview with click-through and a log of user actions.
- Potato: speakers left- and right-aligned; an annotation tool, not a transcript editor.

## 5. Recommendation

Build it yourself, in small scale, as a Neovim plugin in Lua (Neovide uses the same Neovim, so it is the same code). Reasons:
1. No existing plugin covers percent speed, ±3 s with exact seek, auto-pause/rewind, and marker sync.
2. `tsv_edl.vim` is active but GPL-3.0, Vim script, and builds on socat and one-shot connections; forking it would mean inheriting another data format (EDL/TSV) for small gains.
3. The core is small: a persistent `vim.uv` connection, a line parser for `[mm:ss.cc]`, a few key bindings and a timer. It is better to write it than to adapt a foreign plugin.

Borrow (ideas, not code, with thought for GPL/no license):
- From subed: persistent connection with `observe_property time-pos`; two separate sync directions (player to marker, marker to player); auto-pause at writing with delayed resume and the difference between automatic and manual pause; loop margins before/after; one socket per buffer/file; retries at connection.
- From oTranscribe: how it does the rewind at restart, which the owner had asked for (1.5 s there; make it configurable, for example 1–3 s), speed steps and limits (0.5–2 there).
- From tsv_edl.vim: write mpv's current time into the line as a timestamp; "play the line and stop at its end"; reuse a running mpv.
- From Aegisub/Subtitle Edit: "play a window around the line" (before/after).
- From the owner's own key bindings in Transcribe! (not its defaults): the key scheme (Alt/Shift chords, 70/100/140 % and ±3 %) should be data, a table in `setup()`, so the same table can be reused in a web UI.

The proposed order (weighed against "measure before decide"): (1) install mpv and measure seek error on your mp3 files, with and without `usetoc`, with `relative+exact`; (2) build the IPC layer and the line parser; (3) add auto-pause/rewind; (4) marker that follows playback; (5) then the TUI or web UI, which share the IPC protocol and the key table. For the web UI, oTranscribe (MIT) and Audapolis/transcribee (AGPL-3.0, which sets requirements on code reuse) are the nearest forerunners, but the web cannot drive a local mpv without a small bridge; a small HTML5 player with the same key table is simpler.

Open points that need decisions or more study: how the Sunet Scribe editor behaves (needs login), whether the noScribe editor has usable shortcuts (needs running it), and whether global shortcuts outside the editor (Hammerspoon/skhd) are desirable.

Why mpv and not ffplay, VLC or SoX: see "Why mpv" in `docs/design.md`.

## 6. Word and sentence motions that skip the timestamp (hljod.nvim#55)

Survey before building, GitHub repository search and the sources of the candidates read (nothing run), 2026-12. nvim-spider (MIT), vim-wordmotion and its Lua port (MIT), cjk-motion.nvim (no licence file) and sentence-jp.nvim (MIT) move, but match over the whole line; mini.ai (MIT) and vim-textobj-user (MIT) take a definition of an object, but a regex for "the text after the prefix" would be a second description of the line format; nvim-various-textobjs and nvim-treesitter-textobjects have fixed sets, and a grammar would again be a second description of the format. None can be told where the text of a line begins, so the keys are built on the parser. From vim-wordmotion and nvim-spider the mechanics are taken (word classes, counts, the `cw` rule), not code. Word classes come from `vim.fn.charclass`, which follows `iskeyword`. Not checked: Codeberg (its search refused the request), GitLab, sourcehut, LuaRocks, vim.org scripts; Neovim 0.12 was not part of the survey (the keys are tested on 0.12.7 and 0.13.0).

## 7. Vim help: generators and hand-written files

For issue #43, looked up 2026-12-23. Release and commit dates come from the GitHub API, the rest from each repository's README, scripts and workflows. panvimdoc and mini.doc were also run on a part of this repository; lemmy-help and vimcats were not.

| Tool | URL | Last release, last commit | Source | Needs | License |
|---|---|---|---|---|---|
| panvimdoc | https://github.com/kdheepak/panvimdoc | v6.2.0 (2026-11-29), 2026-12-12 | pandoc Markdown, for example the README | pandoc (shell script, Docker image or GitHub Action) | MIT |
| mini.doc | https://github.com/nvim-mini/mini.doc (developed in mini.nvim) | no GitHub release, 2026-11-20 | `---` annotation comments in Lua | Neovim | MIT |
| lemmy-help | https://github.com/numToStr/lemmy-help | v0.11.0 (2022-12-30), 2022-12-30 | EmmyLua annotations | a Rust binary | MIT |
| vimcats (fork of lemmy-help) | https://github.com/lumen-oss/vimcats | v1.2.0 (2026-05-22), pushed 2026-12-20 | LuaCATS annotations | a Rust binary | GPL-2.0 |

panvimdoc (tried with pandoc 3.15 on the README from "Keys" to "How it works"). `:helptags` accepts the output. Tags come from headings only, so the trial gave `hljod-keys` and `hljod-settings` and nothing per setting or action; a tag each needs a heading each in the source (its `docmapping` option turns level 4 headings into mapping docs). The two tables became grid tables up to 146 columns wide, against the 78 that `:help help-writing` asks for. The date in the first line changes from day to day unless `nodate` is set, which matters for a check that compares the generated file with the committed one. Such a check also needs pandoc in `make lint` and CI.

mini.doc (tried on a small annotated sample). Neovim is enough, and mini.nvim is already a test dependency. It keeps a table's source as a code block next to its comments and infers tags and parameter lists from annotations. The source is Lua comments: the task-oriented part would be written inside them, and the commands, which are registered with `nvim_create_user_command`, have nothing to extract without annotations written for the purpose. Without `---@tag` the function tag in the sample was `M.toggle_pause()`.

The latest commit of lemmy-help on its default branch is from 2022-12-30. vimcats carries it on; it has the same premise as mini.doc (the source is annotations) and adds a binary to install.

What some plugins do:

- lazy.nvim and snacks.nvim share a workflow (https://github.com/folke/github/blob/main/.github/workflows/ci.yml) that runs `scripts/docs` and panvimdoc on main and commits the result. lazy.nvim turns it off (`docs: false`); snacks.nvim builds Markdown from its own Lua with `scripts/docs`.
- gitsigns.nvim generates with its own Lua script and `emmylua_doc_cli`, and `make doc-check` fails on a diff (https://github.com/lewis6991/gitsigns.nvim/blob/main/Makefile).
- conform.nvim generates with its own scripts and a separate clone of `stevearc/nvim_doc_tools` (https://github.com/stevearc/conform.nvim/blob/master/Makefile).
- nvim-surround has a help file and no generator was found in its workflows, so it appears to be written by hand (https://github.com/kylechui/nvim-surround).

Recommendation: write `doc/hljod.txt` by hand and guard it with a test. The help is mostly task prose, the README is to become short (so it is no longer the source of the reference), and no generator gives a tag per command, setting and key action from the code as it is. A test reads those lists from the running plugin and looks for each tag, needs only Neovim, and also catches a tag whose command or setting is gone. What it does not catch is a description or default that has become wrong.

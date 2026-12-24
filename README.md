# hljod.nvim

Proofread transcripts in Neovim while listening: mpv plays the recording, the editor controls playback, the current segment is highlighted, and the revised subtitle is regenerated from your buffer every time you save.

The expected input is a [WhisperX](https://github.com/m-bain/whisperX) diarized subtitle (`<clip>.srt`), the matching audio file, and a proofreading file in the format `[mm:ss.cc] SPEAKER_00: text` (one line per segment). `:HljodInit` creates the proofreading file from the WhisperX output (see `:help hljod-init`), or you can write it yourself from the transcript.

Design notes: `docs/design.md`. Prior art survey: `docs/prior-art.md`. Requirements: `docs/requirements.md`.

Research survey on proofreading ASR transcripts by listening (tools, interface research, method, data formats): `docs/research.md`.

## Requirements

- Neovim 0.12 or newer.
- `mpv` on `PATH` (the plugin is a thin Lua layer over mpv's JSON IPC). mpv is the only required runtime dependency besides Neovim.
- `ffmpeg` on `PATH` for the editor waveform peaks and for the test suite; without it the waveform band stays empty and everything else keeps working.
- Optional: `mini.nvim` (only `mini.diff`) for the machine-original compare overlay: see the setup below. Without it, everything else works.

The recorded audio is assumed to seek exactly, as measured for CBR mp3 files; variable-bitrate files may seek less precisely.

## Installation

With lazy.nvim:

```lua
{
  "krissen/hljod.nvim",
  config = function()
    require("hljod").setup({})
  end,
}
```

With Neovim's built-in package manager (`vim.pack`):

```lua
vim.pack.add({ "https://github.com/krissen/hljod.nvim" })
require("hljod").setup({})
```

Optional but recommended for the compare overlay: set up mini.diff with the "do nothing" source, because hljod sets the reference text itself (the machine transcript):

```lua
{
  "nvim-mini/mini.nvim",
  config = function()
    local diff = require("mini.diff")
    diff.setup({ source = diff.gen_source.none() })
  end,
}
```

## Quick start

You have a recording and its WhisperX output in the same folder, say `interview.mp3` and `interview.srt` (or `interview.json`). The keys below start with `<localleader>`, which is a backslash unless you have set `maplocalleader`.

1. Open the srt and run `:HljodInit`. It writes `interview_proof.txt`, one line per segment.
2. Open `interview_proof.txt`. The plugin attaches to the recording.
3. Press `<localleader><Space>` to listen, and again to pause. `<localleader><CR>` plays from the cursor line.
4. When something sounds wrong, press `<localleader>b` to loop the passage, correct the text, and press it again to go on.
5. Save with `:w`. The revised subtitles are written to `interview_proof.srt`, and problems in your file are shown as diagnostics (`]d` moves between them).

`:HljodHelp` shows all keys.

## Documentation

`:help hljod` has the rest: speaker changes, pauses and marks, annotations, listening coverage and working time, every command, setting and key, and the file formats. `:checkhealth hljod` checks your installation.

## Tests

`make test` runs the mini.test suite (parser units plus real-mpv integration with generated sine fixtures; every case stops its mpv). The suite needs `mpv`, `ffmpeg`, and mini.nvim for mini.test, found via `$HLJOD_MINI_NVIM`, `./deps/mini.nvim` (`make deps/mini.nvim`), or the lazy.nvim path. Lint: `make lint` (stylua, selene, check-public, check-help, check-callback-guards, and check-em-dash).

## Prior art

Closest neighbours are `subed` (Emacs; persistent mpv connection with `observe_property`, separate sync directions, and a socket per buffer with connection retries), `tsv_edl.vim` (Vim, GPL; play-from-line territory), `transcribe.nvim` (abandoned), and `transcript-audio-controller` (unlicensed). Transcribe! contributed the key scheme as data. The full survey is in `docs/prior-art.md`.

Ideas borrowed (no code copied; subed, tsv_edl.vim and transcribe.nvim are GPL and transcript-audio-controller has no license): the persistent connection with a single `time-pos` observation, loop margins before/after (back N, loop M), a socket per audio file with connect retries and stale-socket cleanup, percent-based speed keys with ±3 steps as a data table, and play-from-line as the manual sync primitive. The word and sentence keys take the mechanics of vim-wordmotion and nvim-spider (counts and the `cw` rule), not their code; the survey is in `docs/prior-art.md`. Everything mpv already does (ab-loop, speed with pitch correction, showwaves, two subtitle tracks, `sub-reload`) is left to mpv; the plugin writes only what mpv does not do.

## License

MIT. See `LICENSE`.

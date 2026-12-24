# hljod.nvim

Proofread transcripts in Neovim while you listen. mpv plays the recording, and you control it from the editor. The line you hear is highlighted, and each time you save, new subtitles are written from your text.

You start with a recording and the subtitles that [WhisperX](https://github.com/m-bain/whisperX) made from it, with a speaker on each line. From these, `:HljodInit` creates a proofreading file, and that is the file you edit. It has one line for each segment of the recording:

```text
[mm:ss.cc] SPEAKER_00: text
```

You can also write the proofreading file yourself.

## Requirements

- Neovim 0.12 or newer.
- `mpv`, which plays the recording.
- `ffmpeg`, which is used to draw the waveform in the editor. Without it you see no waveform, but everything else works.
- `mini.diff` (part of `mini.nvim`), if you want to compare your text with the machine's.

`mpv` and `ffmpeg` must be on your `PATH`.

The plugin has been tested with mp3 files of constant bitrate, where playback starts exactly at the line you choose. With a variable bitrate it may start slightly before or after.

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

If you want to compare your text with the machine's, set up mini.diff as well. The source should be `none`, because hljod gives mini.diff the text to compare with:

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

Say that you have a recording, `interview.mp3`, and the subtitles from WhisperX, `interview.srt` or `interview.json`, in the same folder.

The keys below start with `<localleader>`. That is the backslash key, unless you have set `maplocalleader` to something else.

1. Open the srt (or the JSON) and run `:HljodInit`. This creates `interview_proof.txt`.
2. Open `interview_proof.txt`. The plugin finds the recording by its name.
3. Press `<localleader><Space>` to start listening, and press it again to pause. If you want to listen from a certain line, put the cursor there and press `<localleader><CR>`.
4. When something sounds wrong, press `<localleader>b`. Playback goes back a little and repeats that passage while you correct the text. Press the same key again to go on listening.
5. Save with `:w`. Your corrected subtitles are written to `interview_proof.srt`. If the plugin finds a problem in your file, such as a damaged timestamp, the line is marked, and `]d` takes you to the next one.

`:HljodHelp` shows all the keys.

## Documentation

`:help hljod` is the manual. It explains how to change speakers, write pauses, make notes and see which parts you have not yet listened to, and it lists every key, command and setting.

`:checkhealth hljod` tells you whether something is missing from your installation.

If you want to know how the plugin was made, see the [design](docs/design.md), the [requirements](docs/requirements.md) and a [survey of research on proofreading transcripts by listening](docs/research.md).

## Tests

`make test` runs the tests, and `make lint` checks the code. The tests play generated tones in a real mpv, so you need both `mpv` and `ffmpeg`. You also need mini.nvim. If you do not have it through lazy.nvim, `make deps/mini.nvim` downloads it, or you can give its path in `$HLJOD_MINI_NVIM`.

## Similar tools

We found no tool that did all of this, but several that do parts of it. The closest are [subed](https://github.com/sachac/subed) for Emacs, [tsv_edl.vim](https://github.com/scateu/tsv_edl.vim) for Vim, and transcribe.nvim and [transcript-audio-controller](https://github.com/PatJRobinson/transcript-audio-controller) for Neovim.

The way of working comes from the author's own prior setup, combining ViM with the program Transcribe!, which this plugin replaces. That is where the keys come from, and the habit of going back a few seconds each time you resume after a pause.

Some of the technical solutions were inspired by the projects above, mainly the way subed keeps one connection to mpv open. The word and sentence keys work much like vim-wordmotion and nvim-spider. No code has been copied. [The full survey](docs/prior-art.md) describes each tool.

## License

MIT. See `LICENSE`.

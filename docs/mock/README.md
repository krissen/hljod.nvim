# Runnable mock: the hljod layout in Neovide

This is a runnable layout mock. It opens the editor waveform, current-line marking, loop mode and the mini.diff overlay, built on the plugin's own code and with made-up test data. No real recordings are used.

## Start in Neovide (main path)

Open Neovide in the repository root and run `:luafile docs/mock/run.lua` in Neovide; from a terminal in the repository root the equivalent is `neovide .` followed by the same `:luafile`.

## Start in terminal nvim

Run `nvim -l docs/mock/run.lua` from the repository root; the layout opens in the terminal window with the same key prefix scheme (`§` as in Neovide).

## What happens

The script copies the speech fixture from `tests/fixtures/samtal/` (synthetic macOS `say` speech with voices Klara and Oskar, 63 seconds, never a real recording — provenance in the fixture's `meta.yaml`) to `./.tmp/mock/samtal.mp3` with `samtal.srt` as the machine original and `samtal_korr.txt` as the korr file, sets up mini.diff (if installed) and hljod.nvim, opens the korr file, starts playback from the beginning and triggers autoplay: after about 4 seconds it switches to loop mode so the cursor lands on the heard line, the audio rewinds 20 seconds and loops 30 seconds, and the mini.diff overlay shows the machine text against the buffer. Edits are not preserved (the mock copies the fixture again on each run).

Try the keys after the prefix `§` (same scheme in Neovide and terminal, normal mode only): `§<Space>` pause/play, `§h`/`§l` ±3 s, `§b` toggle loop, `§k`/`§j` shift the span, `§f` cursor follow, `§r` from start, `§s` stop, `§d` detach, `§.` help with the full table; quit with `:HljodDetach` (or `:HljodStop`) and `:qa!`. If you changed the prefix in setup (for example to `'` or `<leader>h`), that prefix applies instead — the mock's help text always shows the active prefix.

## Silent check run

The environment variable `HLJOD_MOCK_CHECK=1` runs the same sequence silently (`--ao=null --vo=null`) and exits by itself with the line `MOCK_CHECK_OK` when playback, loop switch and overlay have been verified; command from the repository root: `HLJOD_MOCK_CHECK=1 nvim --headless -u NONE -c "luafile docs/mock/run.lua"`. The variable `HLJOD_MOCK_SILENT=1` gives silent playback even in interactive mode.

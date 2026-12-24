# hljod.nvim

Proofread transcripts in Neovim while listening: mpv plays the recording, the editor controls playback, the current segment is highlighted, and the revised subtitle is regenerated from your buffer every time you save.

The expected input is a [WhisperX](https://github.com/m-bain/whisperX) diarized subtitle (`<clip>.srt`), the matching audio file, and a proofreading file in the format `[mm:ss.cc] SPEAKER_00: text` (one line per segment). `:HljodInit` creates the proofreading file from the WhisperX output (see [Creating the proofreading file](#creating-the-proofreading-file)), or you can write it yourself from the transcript.

Design notes: `docs/design.md`. Prior art survey: `docs/prior-art.md`. Requirements: `docs/requirements.md`.

Research survey on proofreading ASR transcripts by listening (tools, interface research, method, data formats): `docs/research.md`.

## Requirements

- Neovim 0.12 or newer.
- `mpv` on `PATH` (the plugin is a thin Lua layer over mpv's JSON IPC). mpv is the only required runtime dependency besides Neovim.
- `ffmpeg` on `PATH` for the editor waveform peaks and for the test suite; without it the waveform band stays empty and everything else keeps working.
- Optional: `mini.nvim` (only `mini.diff`) for the machine-original compare overlay: see the setup snippet below. Without it, everything else works and the compare key gives one notice per session.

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

## Usage

Open a proofreading file named `<clip>_proof.txt`. The plugin attaches automatically to buffers matching `*_proof.txt` (configurable via `proof_suffix`), looks for the matching audio file (`.mp3`, `.wav`, `.m4a`, `.flac`) and machine transcript `<clip>.srt` next to it, and writes the revised transcript to `<clip>_proof.srt`. One audio file can be attached to one proofreading buffer at a time. See [Proofreading file format](#proofreading-file-format) for the line format.

### Creating the proofreading file

`:HljodInit [path]` creates `<clip>_proof.txt` (the suffix follows `proof_suffix`) next to the recording from the WhisperX output. The path can be any file of the clip (the srt, the JSON, the audio file or the proofreading file itself); without an argument the current buffer is used. The command never overwrites: if the file exists it says so and does nothing. Nothing is created without the command, and no prompt appears.

The source is chosen in this order: `<clip>_raw.json`, then `<clip>.json` (as WhisperX writes it), then `<clip>.srt`. The JSON wins when both exist because its segment starts are the times the downstream tools match on (`transcript2pandoc.py --proof` matches against the JSON by start rounded to centiseconds); an srt can differ from the JSON by a fraction of a second. A JSON without usable segments falls back to the srt with a warning. Each segment becomes one line `[mm:ss.cc] SPEAKER_00: text`. A segment without a speaker takes the speaker of its words when they all agree; otherwise the line has no label, as an srt cue without one does.

#### With the pauses, from hljod

[hljod](https://github.com/krissen/hljod) can write the new file with the pauses put in from the word times (`transcript2pandoc.py <clip>_raw.json --write-proof -`). Set `hljod_command` to the command as a list of arguments, run without a shell, and `:HljodInit` takes the lines from it when the clip has a JSON:

```lua
require("hljod").setup({
  hljod_command = { "python3", "/path/to/hljod/transcript2pandoc.py" },
  -- hljod_timeout = 60, -- seconds before the command is given up
})
```

The plugin adds `<clip>_raw.json --write-proof -` to the command. The editor does not wait for it: `:HljodInit` returns at once, and a notice tells when the file is there. A file hljod wrote is the file `--write-proof FILE` writes, byte for byte.

If the command fails (not found, killed by a signal, an exit code other than 0, nothing on stdout, output the plugin does not read as a proofreading file, no answer within `hljod_timeout`), no file is created. The message gives the reason, with the last line the command wrote on stderr, and names `:HljodInit!`, which writes the file without pauses, the plugin's own way, from the same JSON. `:HljodInit!` does not wait for a run that is under way, and a file that appears while the command runs is never written over.

Without `hljod_command`, for a clip with only an srt, and for a JSON the plugin cannot read, everything is as without hljod. Existing files are not changed.

The compare overlay (`:HljodCompareToggle`) shows a pause that you left as it was as unchanged. When the file has pauses in it and `hljod_command` is set, the plugin fetches hljod's lines with pauses once and compares the file with them instead of with the srt, if the file still has more than a sixth of the pauses that hljod wrote. A file without pauses is compared with the srt as before (a file made before this setting may have pauses typed by hand, and is then compared with hljod's lines if the pauses match enough of them), and so is every file when the command is gone or fails (the pauses then show as changes, and no message is given).

When a buffer is attached (automatically or with `:HljodAttach`) and its clip has WhisperX output but no proofreading file, a notification names `:HljodInit`. Automatic attach mentions it once per buffer; `:HljodAttach` always does. Attaching from the srt itself only shows this hint, since an srt is not a proofreading buffer.

### Proofreading file format

Each timestamped line starts a segment: `[mm:ss.cc] SPEAKER_00: text`, with the timestamp as the segment start and the next timestamped line as its end. Two kinds of untimestamped lines belong to the segment above them: a line starting with a recognised speaker label marks a speaker change inside the segment; the text belongs to the new speaker. Recognised means `SPEAKER_00`-style labels, a speaker of the clip (of the WhisperX JSON, or a name in `speakers` of `corrections.json`), or a label that also appears on a timestamped line in the file, always followed by a space after the colon ("She said: yes" stays plain continuation text). A colon in a comment in square brackets never ends a label: `[refers to: the headmaster] yes` is text. A line without a timestamp may begin with a comment that begins with a digit (`[2 people laugh]`), as long as the comment has a word in it; `[00:o1.00]`, `[12]` and everything that begins as a time (`[12:30 ...`) is taken for a damaged timestamp, and saving warns about it. An empty label (`SPEAKER_01:` with no text) is warned about and skipped. A plain line without a label simply continues the segment with the same speaker. A timestamped line without a speaker is written `[mm:ss.cc] text`; when a JSON segment without a speaker has text that itself contains `: ` ("She said: yes"), `:HljodInit` writes an explicit empty label, `[mm:ss.cc] : She said: yes`, so the line reads back as no speaker and the full text. srt cues are taken as written, so an unbracketed `Anna: hi` stays a line for the speaker Anna. Blank lines are ignored. A continuation line before the first timestamped line belongs to no segment: saving warns with its line numbers and leaves it out of the revised subtitle. In the generated srt, a speaker change appears as its own `[SPEAKER_01]: Yes.` line inside the same cue.

Start playback with the play key (play/pause, play from line or play from start start mpv when it is not running) or `:HljodStart`, which opens it paused; then proofread by ear: the heard line is highlighted, `play_pause` toggles playback, and pressing the loop key while something sounds wrong seeks back N seconds (default 20), loops M seconds (default 30) and puts your cursor on the heard line; press it again to return to continuous listening. Shift the loop span when a passage is checked. The compare key turns the mini.diff overlay against the machine transcript on and off, so corrections compare word by word; it is off by default and independent of loop mode. In visual mode (charwise or linewise) the play-from-line key plays the selected lines once, from the start of the first line's segment to the end of the last line's segment, and pauses there; the loop key loops that span instead and plays (a loop that is already on gets the new bounds, and the shift keys move it as usual). The end of a segment is the start of the next timestamped line, or the end of the audio for the last segment. Both start mpv when it is not running, and both leave visual mode. Saving the buffer regenerates the revised subtitle and reloads it in mpv. `:HljodStop` stops mpv but keeps the buffer attached (the winbar shows STOPPED and the key bindings remain; `:HljodStart` or play/pause starts playback again). `:HljodDetach` releases the buffer from hljod completely; the release sticks when you re-enter the buffer, and `:HljodAttach` (like `:HljodStart`) re-attaches it.

The editor waveform is a thin band (default 8 rows: 6 waveform rows with 48 stacked levels, 1 loop-span row, 1 time row) opened above the proofreading buffer; peaks are computed once per file with ffmpeg and played position plus loop span are extmarks. Set `window = true` in setup if you additionally (or instead) want mpv's own window with its showwaves waveform and both subtitle tracks rendered by mpv.

Commands: `:HljodStart`, `:HljodStop`, `:HljodDetach`, `:HljodAttach [audio]`, `:HljodInit[!] [path]`, `:HljodPlayPause`, `:HljodPlayFromStart`, `:HljodPlayFromLine`, `:HljodSeekBack`, `:HljodSeekForward` (exact, by `seek_back_seconds` / `seek_forward_seconds`), `:HljodSpeedSet <percent>`, `:HljodSpeedStepUp`, `:HljodSpeedStepDown`, `:HljodLoopToggle`, `:HljodLoopShiftForward`, `:HljodLoopShiftBack`, `:HljodCompareToggle`, `:HljodFollowToggle`, `:HljodBookmark`, `:HljodTag [code]`, `:HljodComment [text]`, `:HljodAnnotationEdit [text]`, `:HljodAnnotationDelete`, `:HljodAnnotationsToggle`, `:HljodNextUnreviewed [count]`, `:HljodPrevUnreviewed [count]`, `:HljodSpeakerReply`, `:HljodSpeakerInterject`, `:HljodSpeakerSplit`, `:HljodSpeakerSwitch`, `:HljodWorktime [minutes]` (see [Working time](#working-time)), `:HljodHelp` (floating key table).

### Save warnings

Saving the proofreading file warns about edits that `transcript2pandoc.py --proof` (hljod) refuses when it turns the file into `corrections.json`, so you learn it at the edit and not when the document is built. The warning never blocks the save and does not change the revised subtitle.

The problems are Neovim diagnostics: a sign on the line, with what is wrong underlined. `]d` and `[d` go to the next and the previous one, `<C-w>d` shows what to write instead, `:lua vim.diagnostic.setloclist()` lists them all, and status lines and plugins such as trouble.nvim find them (source `hljod`, the rule's name as code). An error is what `--proof` refuses, a warning is what it accepts but reads in another way than was meant, and an info is a line that could not be checked. What is about the whole file, or about `corrections.json`, stands on the first line. The check runs when the file is opened and at each save, not while you type, so a problem you have put right goes away at the next save; until then it keeps to its line when lines come and go above it.

A save that finds something gives one short message, `hljod: 3 problems, the first on line 12; ]d goes to the next`, also when diagnostics are turned off in Neovim; a save that finds nothing says nothing. `save_warnings = "messages"` gives a message per problem instead (eight at most, and the number of the rest), and `"both"` gives the diagnostics and those messages. Your own `vim.diagnostic.config()` applies, for instance `virtual_text = true` to have the text on the line; hljod.nvim only places its sign before the loop, annotation and diff signs where the sign column has room for one, unless you have set a sign priority yourself.

What is warned about, as hljod's conversion refuses it:

- a timestamp that was edited, so that no segment of the machine transcript starts there (a file whose times fit the transcript only with a shift is refused too when its first line names a segment at its own time, as in `--proof`);
- a segment whose timestamp was removed and whose words are all gone from the line above (`--proof` cannot tell it from a deleted line; a removed timestamp that keeps its words is fine);
- a segment missing at the start of the file, or an empty file when some segment of the transcript has text;
- text added to a segment that has none in the transcript;
- an unknown speaker label on a timestamped line (a label counts only if it is a speaker of the transcript JSON, a speaker named in `corrections.json`, or `SPEAKER_00`-style; write `[00:01.00] : text` for text without a speaker);
- a line that begins with a damaged `SPEAKER_nn` label, with or without a timestamp, see below;
- a timestamp or a speaker label inside a line, which two lines joined with `J` leave behind;
- two or more asterisks in a row anywhere in a line (`**so**`): emphasis is written with one, `*so*`;
- two segments that start at the same time, when one of them is changed or a new reply follows it, since no key names it then; a difference of 0.001 s is enough to tell them apart;
- one line for two segments that start within about 0.02 s of each other, also when you joined their lines: the timestamp fits both, so `--proof` cannot tell which line is gone (put the line back, with only its timestamp if the text should go);
- in the `corrections.json` next to the clip: `global` rules and `insert` rules with times (an `insert` with `"untimed": true` is replaced by the file and may stay), a key that names several segments, a note under a key that names no segment, a note on an untimed insert whose reply is no longer in the file, and a name in `speakers` for a speaker label that no segment has any more (restore a line with that label, or remove the name), a `parts` rule that no longer fits the machine's words of its segment or is not valid, a merge by hand of a segment that has no start time, and a note on a part, a missed reply or an untimed insert whose place is gone from the file.

A damaged label is, for example, `SPEAKER_: Yes`, `SPEAKER 01: Yes`, `SPEAKER_O1: Yes`, `SPEAKR_01: Yes`, `speaker_01: Yes`, `SPEAKER_01 Yes` or `SPEAKER_01:Yes`. Only what no sentence can begin with counts: `Speaker: Anna` and `Speaker 1 said` may be speech, and a speaker of the transcript or a name in `speakers` is a label. If the words really are text, write `[00:01.00] : SPEAKER_01 yes`; what the machine itself wrote first in a segment is text on the line of that segment. The revised subtitle has the whole line as text until you have mended it. A damaged label inside a line is not looked for, nor one with a colon and a space on a timestamped line when there is no transcript JSON, since it may then be a name.

Not warned about, because `--proof` accepts it: a speaker change anywhere between two words (also several in one segment, down to word by word, and a missed reply in the middle of a segment), in a segment with or without word timestamps, and a first line with a speaker label and no text (`[00:01.00] SPEAKER_00:`), whose words go to the speaker of the next line. In a segment where the transcript has no text, the lines below the timestamped one are missed replies and are accepted too; text on the timestamped line itself is not.

The save check knows the transcription marks as hljod reads them (the rules are those of krissen/hljod@9fd4e64), so a mark is never taken for a changed or a missing word: `*so*` emphasis, `<laughs>` something that is heard or happens, `[hesitant:]` how the following is said and `[refers to the headmaster]` the transcriber's own comment, `..` and more dots a pause, `(2s)` or `(2 s)` a pause in seconds, `=` after a word the speaker goes straight on, `↑so↑` and `↓so↓` raised and lowered voice, `(so)` an uncertain hearing, and `( )` or `[ohörbart]` an inaudible passage, which stands for words that were said. A line whose timestamp was removed is still recognised by a word with a mark on it, a reply that is only a sound takes no words from the lines beside it, and a note in `corrections.json` stays on a word that gets a mark. Any text with a letter in it may stand in square brackets, except the signs of the other marks. A pause or `=` may take the place of the comma or full stop before it. The dots the machine wrote itself may become another pause, a comma, a full stop or nothing; its other signs count as the words they are.

A file that `transcript2pandoc.py --write-proof` wrote, with the pauses between the words as dots, is read like any other. A segment without text needs no line. When a line was deleted, the place of a word decides whose it is: with `Ja...` on the line above, a deleted `Ja.` is warned about, and a `Ja.` joined to that line is not.

Everything found is listed in one run, as `--proof` does it. What `--proof` does not judge is not judged here: a row with a line that cannot be read, the row right above a timestamp that matched nothing, and everything but the unreadable lines when the file starts with one. What needs the whole file (the `parts` and notes carried over from `corrections.json`, the names in `speakers`) is checked only when nothing else was found. The work of a save is counted, not timed: a row of machine segments joined by removed timestamps (with the speaker labels kept) costs about the number of machine words times the words of the file's row, and the words that are alike are looked for once per pair. When the count of a save passes its limit (about a second of work), the row being judged is left out, and so are later rows that need more than what is left; a row that is left out is not judged, so a problem in it is not warned about. The same file always gives the same warnings.

Malformed timestamps, lines before the first timestamp and empty speaker labels are reported too, and so is a label without text that the revised subtitle leaves out although `--proof` accepts it.

The checks that need the machine transcript use `<clip>_raw.json` or `<clip>.json` next to the file, the one `--proof` reads. Without it only the rules that the file decides on its own run (a damaged speaker label, or a timestamp, a speaker label or `**` inside a line); a speaker change is not judged, since the line may be a new reply. The `corrections.json` is read when exactly one of `<clip>_corrections.json` and `corrections.json` sits next to the clip; a missing file skips the rules that need it, and an unreadable one gives a message once and a warning on the first line until it can be read. An edit that `--proof` cannot pin down because the same words recur in one speaker's part of a segment is not checked; `docs/design.md` lists them. `scripts/crosscheck-proof.py` runs the same files through hljod's own conversion (krissen/hljod@9fd4e64 or later) and compares the verdicts.

### Marks in the text

The transcription marks are shown as you type them: emphasis is underlined, and the asterisks round it, the arrows of a raised or lowered voice, sounds, comments, pauses, the `=` of a speaker who goes straight on, inaudible passages and the brackets round an uncertain hearing are toned down, so that what was said stands out from what you wrote about it. The reading is that of the save check, so what is not shown is not a mark: an asterisk or a bracket that is not closed shows nothing, and neither does `**so**`. A mark that runs over two lines of one reply is shown on both. Only the text of a line is looked at, never the timestamp or the label, and nothing is hidden or changed.

The colours are the highlight groups `HljodEmphasis` (underlined) and `HljodNote` (linked to `Comment`); a colour scheme or your own `:highlight` goes before them. The marks lie under the other highlights, so the line that is heard, the problems of the save check and the compare overlay are seen as before. `marks_display = false` turns them off.

In mpv's window (`window = true`) the revised subtitles have the marks as you typed them. mpv would take `<laughs>` and `{...}` for markup and leave them out, so in `<clip>_proof.srt`, which is written for mpv, such a sign is followed by a character that cannot be seen. The proofreading file is not touched. The machine's own transcript, the other subtitle, is loaded as it is.

## Coverage

While you listen, hljod.nvim logs which parts of the recording were played, so that a long transcript can show how much of it has actually been heard. The log is a sidecar file next to the proofreading file, `<clip>_coverage.jsonl` (JSON Lines, one object per played span, appended and never rewritten):

```json
{"start":12.5,"end":47.25,"speed":1,"mode":"play","created":"2026-12-14T21:00:00Z"}
```

`start` and `end` are seconds of the recording, rounded to milliseconds. `mode` is `"play"` or `"loop"`. A span is closed and written when you pause, seek, wrap a loop, change speed, toggle loop mode, stop or detach, when mpv exits and when Neovim quits. A line that cannot be read is skipped with one warning per load.

A segment (a timestamped line up to the next one) counts as listened when played spans at or below `coverage_max_speed` (default `1.5`, that is 150 %; `false` counts every speed) cover it completely, with 0.05 s of slack at each edge; otherwise it is unreviewed. Faster spans are still written with their speed, so the threshold can be changed later without losing data. How fast a passage may be played and still count as checked against the recording is a question of method, not of the tool: set the limit your method calls for, or none. The winbar shows the share of the spoken time that has been listened to, for example `listened 42 %`; the total is the sum of the segment durations. The coverage report in hljod (`transcript2pandoc`) counts the same way, except that it ends the last segment at its own end time rather than at the recording's duration, so the two shares can differ slightly on the last line.

To find what is left, `<localleader>n` and `<localleader>N` (or `:HljodNextUnreviewed` and `:HljodPrevUnreviewed`, which take an optional count argument, and `<localleader>n` a count prefix, as `n` and `N` do in Vim) move the cursor to the timestamp line of the next or previous unreviewed segment, counted from the segment the cursor is in (continuation lines belong to their segment). Past the last (first) one the search continues from the top (bottom) with a notice, as Vim's search does; when every segment is listened to, the cursor stays and a notice says so. Only the cursor moves: playback is not touched. The status is the one behind the winbar share, so the jump and the percentage agree; the span being played counts once it is closed, as it does for the share. In a buffer that is not attached to a recording there is no coverage: a notice, no movement.

The seconds heard again after a resume rewind count like any other playback: they are logged as a span of their own, and the jump back is not logged as listened time.

Coverage is measured from playback only. An unchanged line is not a reviewed line (a correct line needs no edit), and an edited line is not necessarily heard, so the text of the proofreading file plays no part in it.

## Working time

The coverage log says what was played, not how long the proofreading took. `:HljodWorktime` says that for the recording of the buffer, in all and per day:

```
hljod: working time 1 h 12 min (pauses up to 5 min counted)
  2026-12-14  47 min
  2026-12-15  25 min
```

Time counts while the proofreading buffer is the current one, Neovim has the focus and something happens: a key, an edit, or playback that moves, so listening without touching a key is work. A pause between two of these, when you think or look at the text, counts in full if it is at most five minutes and not at all if it is longer, since nobody knows when in a long pause the work stopped. Five minutes is a choice and not a measurement: long enough to think over a difficult passage, short enough to leave out a coffee break. Set your own with `worktime_idle_minutes`, or try one with `:HljodWorktime 2`; what is logged is the same whatever the limit. A loop goes on by itself when you have left, so a loop without a key is counted as a pause.

What it cannot know:

- Whether you were in another program, if the terminal does not tell Neovim about the focus. In tmux, `set -g focus-events on` is needed. A session in which no focus event came is therefore not counted as known time, but given as "at most" so much. That is also what you see if you never left Neovim during a session.
- Work outside the buffer: in mpv's own window, in another buffer, on paper. It is not counted.

The log is `<clip>_worktime.jsonl`, next to the proofreading file. It holds times only: when the buffer had the focus, and when in that time there were keys or edits, playback and loops. What you typed, where, and which keys are never written. A line is written when you leave the buffer or Neovim, and otherwise at most once a minute and only when something has happened, so a crash loses about a minute. Two Neovims with the same file do not count the same time twice, and time when the machine slept is not counted. `worktime = false` turns the log off; what is already logged can still be read.

## Annotations

Bookmarks, tags and comments on the recording, kept in a sidecar next to the proofreading file, `<clip>_annotations.jsonl`: one [W3C Web Annotation](https://www.w3.org/TR/annotation-model/) per line, anchored in the recording's time only. The proofreading file is never changed. A bookmark, a tag (one code) and a comment are separate lines even on the same span, so a tag maps to one coding in a QDA tool. The full format is in `docs/design.md`.

A tag or comment applies to the segment on the cursor line, to the loop span while a loop is on, or in visual mode to the selected lines (from the start of the first line's segment to the end of the last line's). A bookmark is a point at the playing position, or a span for a loop or a selection. The tag key asks for a code with completion from the code list and also takes free text; the comment key asks for the text. An annotation belongs to the line of the segment where it starts. The edit key changes the text of a comment or the code of a tag on the cursor line, and the delete key removes an annotation on it; both ask which one when the line has several.

```json
{"@context":"http://www.w3.org/ns/anno.jsonld","id":"urn:uuid:3f1c0000-0000-4000-8000-000000000000","type":"Annotation","motivation":"tagging","created":"2026-12-15T09:12:00Z","body":{"type":"TextualBody","purpose":"tagging","value":"trygghet"},"target":{"source":"intervju03.wav","selector":{"type":"FragmentSelector","conformsTo":"http://www.w3.org/TR/media-frags/","value":"t=12.5,47.25"}}}
```

`t=` is seconds on the timeline of the proofreading file's stamps, `t=start,end` for a span and `t=start` for a point bookmark. The file is rewritten whole and atomically on every change, sorted by start time; a line this plugin cannot use is kept as it is after the others, and fields it does not know are kept. `creator` is written only when `annotation_creator` is set, so no personal data is stored by default.

The code list is a plain text file, `codes.txt`: one code per line, blank lines and lines starting with `#` ignored. It is found by searching upward from the proofreading file's folder; `annotation_codes` points to another file. Without one, tags are free text. Codes are used exactly as written (no Unicode normalization, matching is case-sensitive).

Signs or virtual text per line show where the annotations are: off by default; `annotation_display` chooses `"sign"`, `"text"` or `"both"` for when it is on, and the display key toggles it at runtime (`"sign"` when the setting is `false`).

## Speaker lines

Four keys write or change the label of a speaker for you. `<localleader>o` opens an empty reply below the cursor line, wherever the cursor is in it, as Vim's `o` opens a line. `<localleader>i` puts a reply of the other speaker inside a turn: the cursor line is cut between two words, an empty line for the other speaker comes between, and the rest of the line keeps its speaker, with its label written out. `<localleader>I` splits the cursor line between two words: the word under the cursor and everything after it go to a new line for the other speaker (on a space, the next word moves; the spaces at the cut are dropped and every other character is kept as it is; a mark is never cut in two, so with the cursor inside a comment, a sound, emphasis or another mark the new line begins with the whole mark). `<localleader>p` (person) changes the speaker of the cursor line without a split. Note that `i` has changed meaning: the split is `I` now, and `i` is the interjection.

The keys that write a new line (`o`, `i` and `I`) put the label in as a snippet: `SPEAKER_` and the number, with the number selected, so typing a digit changes the speaker, and `<Tab>` jumps to the place after `: ` (before the moved text, for a split), where you type the reply or just leave. A speaker whose name is not `SPEAKER_nn` is selected as a whole. When insert mode is left (or the buffer is), a number you typed is written with the width the clip's labels have, so that it names a speaker that exists: `1` becomes `SPEAKER_01` when that speaker is known, a new `3` becomes `SPEAKER_03` (padded to the width of the suggested label), and what you typed is never shortened. A label that is a speaker of the buffer (on any line, timestamped or not, an empty label included, but not the line you are writing) or of the clip as typed is kept. This is done in the undo step of the line. A save while the line is still being written writes the number the same way, so the file and the revised srt have it: after an `<Esc>` in a mapping (`inoremap <C-s> <Esc>:w<CR>`) and in a command run through `<C-o>` (`<C-o>:w`, `<C-o>:wq`, `<C-o>ZZ`) the number cannot get another digit and is written out first. Only a save that fires while insert mode really is on (an autosave, `<Cmd>write<CR>`) with the cursor still in the number writes it as typed, since it may get another digit; it is settled when insert mode is left, and the buffer is then modified again. After `<C-o>:w` from inside the number, typing goes on after the normalised label: `1`, `<C-o>:w`, `2` gives `SPEAKER_012`, not `SPEAKER_12`, which is visible in the line. There is no empty placeholder to forget: a label that was never filled in would be text of the speaker above.

An interjection turns `[00:10.00] SPEAKER_01: bla bla bla`, with the cursor on the second `bla`, into `[00:10.00] SPEAKER_01: bla`, `SPEAKER_00: ` and `SPEAKER_01: bla bla`. The snippet has three stops: the number of the middle label (selected), the reply text after its colon, and the place after the colon of the third line. You can type the reply and leave insert mode at the second stop: the result is complete then. The label of the third line is plain text, so changing the number of the middle label does not touch it. It is the speaker of the cursor line when that is a fact (a label in its segment, or the transcript's speaker for it), and never a guess: when the speaker of the cursor line is only carried over from the segment before, the third line is left without a label, so it follows the speaker of the reply, a notice says so, and the last stop is at the start of that line, where you can write its label. The lines below keep their speaker without a label of their own, as they follow the third line. An interjection left empty is an empty label, and the save says so.

`<localleader>p` takes the next speaker the reader knows: with two speakers it is the other one, with more each press takes the next one, in a fixed order (`SPEAKER_nn` by number, then other names alphabetically, the speakers of the buffer and of the clip's files, `UNKNOWN` never). With only one speaker known it is the next free `SPEAKER_nn`. It changes the label only: the label of a timestamped or untimed line is replaced (an empty one too, as in `[00:12.34] : She said: yes`, which the transcript conversion writes; the separator it has is kept), and a line without a label gets one in front of its text (a timestamped line without a label has the transcript's speaker, or a guess; a plain untimed line is text of the speaker above, and gets a line of its own with the new speaker). Every other line keeps the speaker it had before the first press of a run of presses: a plain line below that followed the cursor line gets its own speaker as a label when that speaker was a fact (a label or the transcript's), and one that was only a guess is not written, however many presses, but a notice names the line that now follows the new speaker. A line that is only an empty label (`Eva:`) counts as a label of that name too. When the switch would take the only timestamped line of a name away and an untimed line `Name:` would then be read as text of the speaker above, nothing is changed and a notice names the lines (give the name a timestamped line, or add it to `speakers` in `corrections.json`). A plain line below the last `UNKNOWN` turn (the transcript's name for a voice it could not place) is the same voice, so it follows the new speaker and a notice names it; a line with an `UNKNOWN:` label of its own does not follow, and the switch is refused as for any other name, with the advice to give the line a speaker first. A line the reader cannot read (a timestamp that does not parse), and what follows it up to the next timestamp, is never written on, so its save warning stays (a labelled line there that would lose its label still stops the switch). With the cursor itself on such a line, on the broken one or on what follows it, `o`, `i`, `I` and `p` all refuse and the notice names the broken line: the reader gives that stretch the speaker of the line above, which is not the speaker it has once the timestamp is mended, so a label chosen from it, or written on it, would be a guess from the wrong reading. A run goes on while the buffer is one of the texts the run has left it in (before the first press, and after each), so a write between presses, an undo and a redo do not end it; any other edit does. A blank line, a line before the first timestamp, an empty label (the reader skips it) and a line whose timestamp does not parse are not changed, and a notice says so. It is an edit in normal mode, so it works in a macro and is one undo step; it is not repeated with `.`.

The suggested speaker is the one who spoke most recently before the new line and is not the current one (the speaker of the cursor line, also on a line without a label). With two speakers that is always the other one. If nobody before qualifies, the nearest other speaker below is taken, then another speaker that the clip's WhisperX JSON or `corrections.json` knows. With a single speaker it is the next free `SPEAKER_nn`, with as many digits as the current label; with none, `SPEAKER_00`.

Only the text the key moves changes speaker. A plain line below without a label follows the speaker above it, so the new line would take it over: the first line below whose speaker the new line would change (blank lines, empty labels and anything else the reader skips are looked past, since the reader itself decides) gets its own speaker as a label, in the same undo step, for the keys that put in a new line (`o`, `I`, and `i` when the moved text has no label) and for `p`. That is a label of its segment or the transcript's speaker for it, also when the speaker is only in the transcript. A speaker that is only carried over from the segment before (a timestamped line without a label that the transcript has no speaker for, `UNKNOWN`, no `speaker` in the JSON or no JSON) is a guess and is never written: the line is left as it is and a notice says that it now follows the new speaker. The suggestion for the new line may use such a guess. A line whose timestamp does not parse is never changed either (a label in front of it would hide the save warning for it), and nothing below it is.

The keys that write a new line (`o`, `i`, `I`) do not work in a macro (`@q`): the key writes in insert mode after the keys already typed ahead, so what the macro types would land in the cursor line. In a macro the key stops with an error and the rest of the macro does not run; other keys typed ahead are said to have gone into the current line, and `u` removes them.

A label typed on the third line of an interjection (the last stop, when the moved text has no known speaker) is settled and judged like the label of the reply: the number is written with the width of the clip's labels, and a name the reader does not know gets the notice. A line left as it is gets no second notice. The snippet session of the key ends when the line is finished, so a `<Tab>` of your own mapping that jumps in snippets does not jump into the stops of the finished line, with either engine; a snippet of your own is not ended. With the built-in engine a snippet of your own that was expanded inside the reply, before the line was finished, lies on top of ours, and ours stays active beneath it: `vim.snippet` can only end the topmost session, so ours is left as it is.

A split and an interjection do nothing, and a notice says why, when the cursor is in the timestamp or the label, on the first word of the text (nothing would be left for the first speaker) or when nothing follows it. None of the keys does anything in a buffer that is not modifiable, and a count is ignored. One `u` after finishing restores the line and the buffer exactly as it was before the key. While the label is written, cursor following does not move the cursor.

The `--proof` conversion of hljod accepts a speaker change anywhere between two words (krissen/hljod#25), and so do the save warnings: a split in the middle of a sentence gives none.

A label that is left on the new line and that the reader does not know (a name typed over the field that is on no timestamped line, in neither the transcript nor `speakers` of `corrections.json`, as in `SPEAKER_Zed:` or `Eva:` for a speaker nobody has, or a label whose colon or space was removed) makes the line text of the speaker above, for hljod's conversion too. When insert mode is left, or the buffer is left in insert mode, a notice says so once, with the line number: write `SPEAKER_nn` or a speaker of the clip, or add the name to `speakers` in `corrections.json`, which the plugin reads again when the file is saved or the window is entered. The notice is for the line the key wrote only: not for the suggestion kept as it is, a label the reader knows, a line that was undone or deleted, or any other line. An empty reply, `SPEAKER_01: ` with nothing after it, is not a label problem; the save reports it as an empty speaker label.

`snippet_engine` chooses the engine: `"builtin"` (the default) is Neovim's `vim.snippet`, `"luasnip"` is LuaSnip. LuaSnip is never loaded unless chosen; chosen but not installed, it gives one notice and the built-in engine is used. `<Tab>` is Neovim's own snippet jump with the built-in engine. A completion plugin that maps `<Tab>` keeps working: blink.cmp with `snippets = { preset = "luasnip" }` and `<Tab>` as `{ "snippet_forward", "fallback" }` jumps with both engines.


### Pauses

`<localleader>w` (wait) puts a pause in before the word the cursor is on (on a space, before the next word), with the length the machine measured: the gap between the two words in the clip's JSON. It is written as `hljod --write-proof` writes the same gap: one dot more than the half seconds (`..` for half a second, `...` for one second), in the place of the comma or full stop that ends the word before it (`dag, men` becomes `dag... men`; a question or exclamation mark stays in front of the dots), and for a gap of 15 s or more the marker `[ingen transkription, N s]` after the word. A pause that is already there is replaced, not added to: with the cursor on it the pause goes before the word after it, and a joining `=`, `(..)`, and dots or a comma or full stop just inside `*`, `↑`, `↓` or `)` are taken too. The line is matched to the machine's words as the compare does; with no certain match (also where a repeated word may have been taken away), no word times or a gap under half a second the key puts in `..` and says that the length was not measured (a pause that is already there is then left as it is). A count is the number of half seconds, given by hand, and nothing is measured then (`3<localleader>w` puts in `....`; above 20 it is written in figures, `(10.5 s)`). The cursor in the timestamp, the label, on the first word of the line or inside a mark (a sound, a comment, an emphasis) gives a message and no edit. It is one undo step and `.` repeats it at the cursor, with the same count.

## Marks around a word

Raised and lowered voice are marked with arrows around a word, `↑så↑` and `↓så↓`, and the save check reads them as the word itself. Arrows are hard to type on a Swedish keyboard, so in a proofreading buffer they are surrounds of [nvim-surround](https://github.com/kylechui/nvim-surround): `ysiwu` puts `↑` around the word under the cursor and `ysiwn` puts `↓`, `yssu` takes the whole line, `S` in visual mode takes the selection, `dsu` takes the arrows away and `csun` changes `↑` to `↓`, all with dot repeat and as one undo step, also around å, ä and ö.

Without nvim-surround nothing is registered, and hljod has no operator of its own for the marks. Only proofreading buffers get them, and a surround of your own on `u` or `n`, in your setup or for the buffer, is kept: the marks of hljod never replace it. nvim-surround may be loaded after the file is opened (a plugin manager that loads it on its keys): the buffer is then set up when it has loaded, without hljod loading it and without a timer; with lazy.nvim that is after its configuration has run, with a manager that sources the plugin file first, one tick later so that a `setup()` that follows is in the buffer too. A `setup()` that is called much later than that is not seen by a buffer that was set up before it (nvim-surround copies the global options into the buffer when `buffer_setup` is called); open the file again.

The marks are the setting `marks`, a table of one-character keys, each `{ before = "↑", after = "↑", desc = "raised voice" }` or `false`. Only `u` and `n` are there by default; add a key, change a pair (the parts you leave out keep their value) or set a key to `false` to leave it out. The key help (`<localleader>.`) lists them.

The keys do not look at where the cursor is: `ysiwu` in the timestamp or the speaker label puts the arrows into it, as `ysiw` would put anything. The save check finds most of it (an arrow in the label is an unknown or a damaged label, an arrow around the timestamp is a timestamp in the middle of the line), but not the digits of a timestamp, as a line that has lost its timestamp and keeps its words is accepted, as hljod accepts it.

## Keys

A common prefix, `<localleader>` by default, followed by a short suffix. `<localleader>` is the default because it is Vim's prefix for buffer-local mappings and therefore stays free from global `<leader>` mappings (for example gitsigns `<leader>h...`). The chords work in normal mode (press Esc first); play from line, loop on/off and the three annotation capture keys also work in visual mode, where they act on the selected lines. The prefix is configurable via `keys_prefix` (for example `§` on a Swedish keyboard).

| Action | Keys |
|---|---|
| Play/pause (a resume after a pause starts a little earlier, see `resume_rewind_seconds`) | `<localleader><Space>` |
| Play from cursor line (visual: play the selected lines once) | `<localleader><CR>` |
| Seek back / forward (exact; default 3 s each, see `seek_back_seconds`, `seek_forward_seconds`) | `<localleader>h` / `<localleader>l` |
| Speed presets (default 70 / 100 / 140 %, see `speed_presets`) | `<localleader>7` / `<localleader>0` / `<localleader>8` |
| Speed step (default ±3 percentage points, see `speed_step_percent`) | `<localleader>+` / `<localleader>-` |
| Loop on/off (visual: loop the selected lines) | `<localleader>b` |
| Shift loop span back / forward | `<localleader>k`, `<localleader>j` |
| Cursor follow on/off (entering insert or replace mode turns it off) | `<localleader>f` |
| Compare with machine text on/off | `<localleader>v` |
| Play from start | `<localleader>r` |
| Stop mpv | `<localleader>s` |
| Detach buffer | `<localleader>d` |
| Bookmark (visual: the selected lines) | `<localleader>m` |
| Tag with a code (visual: the selected lines) | `<localleader>t` |
| Comment (visual: the selected lines) | `<localleader>c` |
| Edit the tag or comment on the cursor line | `<localleader>e` |
| Delete an annotation on the cursor line | `<localleader>x` |
| Annotation signs on/off | `<localleader>a` |
| Next unreviewed segment (takes a count; wraps) | `<localleader>n` |
| Previous unreviewed segment (takes a count; wraps) | `<localleader>N` |
| New reply below the cursor line, for the other speaker (see [Speaker lines](#speaker-lines)) | `<localleader>o` |
| Put a reply of the other speaker in at the cursor word; the rest of the line keeps its speaker | `<localleader>i` |
| Split the cursor line at the cursor word; the rest goes to the other speaker | `<localleader>I` |
| Change the speaker of the cursor line to the next one the reader knows | `<localleader>p` |
| Put a measured pause in before the cursor word (a count: half seconds by hand) | `<localleader>w` |
| Help | `<localleader>.` (or `:HljodHelp`) |

### Words and sentences

On a proofreading buffer the word keys `w b e ge W B E gE`, the sentence keys `)` and `(` and the text objects `is` and `as` skip the timestamp and the speaker label. Nothing is learned: they are Vim's keys, with the text of the line as the only thing they see.

- Without an operator, a count walks from text to text over the line ends: `w` from the last word of a line goes to the first word of the text of the next, `b` from the first goes to the last of the line above, and an empty line is a stop, as in Vim. A line that is only a label or a timestamp has no text and is passed over; an operator there works on that line alone, as in a label (`cw` corrects it).
- An operator never goes past the end of the text of the line it starts on: `d2w` or `d5w` over a line end takes the rest of the line and stops, and `c` and `y` do the same. Backwards (`db`, `dge`, `d(`) it stops at the first character of the text, and from there takes nothing. No operator from the text takes a timestamp or a label, and none joins two lines, with one exception: `dw`, `dW` and `d)` on an empty line delete that line, whatever the count. `>` is not done on a line with a timestamp or a label, since the indent would go in front of it. `dVw` takes the line and `dvw` is forced to the other side as in Vim.
- `)` and `(` go to the beginning of a sentence: `.`, `?` and `!` end one, the closing marks `" ' ) ] > *` after it belong to it. Two dots, three dots, a timed pause such as `(2 s)` and `=` do not end one, nor does a full stop inside `[ ]` or `< >`. A mark before the first word (`*`, a hesitation `[hesitantly:]`) belongs to the sentence it begins, and a full stop before a closing mark ends the sentence with the mark in it. Abbreviations such as `t.ex.` are not known and end one. `)` and `(` set the previous context mark, so `<C-o>` goes back; the word keys do not, as in Vim.
- With the cursor in the timestamp or the label, an operator works on that line as Vim would (`cw` corrects a label) and never leaves it, so a count stops at the end of the line. Without an operator, and in a file without a timestamp, the keys are Vim's own.
- The keys follow the options that change what a motion or a Visual range gives, as Vim's do: `selection` (`exclusive` too: `dis` takes the full stop), `virtualedit` (`onemore` and `all`), and `cpoptions` (`cw` is `dw` without `_`). `iskeyword` is read as it is set.

The word keys follow `iskeyword`, as Vim's do. The keys are on by default; `motions = { words = false }` or `motions = { sentences = false }` turns off the word keys or the sentence keys and the objects, separately. A mapping you have on a key, global or buffer-local, is never overwritten. The other keys are `<Plug>(hljod-word-w)` and so on (`-b`, `-e`, `-ge`, `-W`, `-B`, `-E`, `-gE`), `<Plug>(hljod-sentence-next)`, `<Plug>(hljod-sentence-previous)`, `<Plug>(hljod-inner-sentence)` and `<Plug>(hljod-a-sentence)`; in a buffer that is not a proofreading buffer they are Vim's own keys.

Mappings are buffer-local (only on proofreading buffers) and are data: change the prefix with `keys_prefix`, or override any action's complete lhs in `setup({ keys = { play_pause = "..." } })` (or set it to `false` to disable). For example, `require("hljod").setup({ keys_prefix = "§" })` selects the section-sign prefix on a Swedish keyboard, and `require("hljod").setup({ keys = { seek_back_3 = "x" } })` replaces the seek-back-3 suffix with `x`. The action names `seek_back_3`, `seek_forward_3`, `speed_70`, `speed_100` and `speed_140` are historical: they name the key slot, not the amount, which follows the settings above (key descriptions, `:HljodHelp` and the winbar show the configured values). Every mapping carries a description; if you use which-key.nvim the plugin registers a `+hljod` group under the prefix so the menu appears as you type; without which-key everything works the same. The winbar shows the current mode (`LISTEN` / `LOOP mm:ss–mm:ss` / `STOPPED`, with `COMPARE` added while the overlay is on), the speed, and a short key reminder.

The help window groups the keys by what one is doing (playback, loop, speaker lines, moving and reading, annotations, the rest) and shows them as they are mapped in your setup. It scrolls like any window (`j`, `k`, `<C-d>`, `<C-u>`, the mouse wheel); the footer says where in the text you are when not all of it fits, and `q` or `<Esc>` closes it.

## Settings

All settings go in `require("hljod").setup({ ... })`; defaults shown:

| Setting | Default | Meaning |
|---|---|---|
| `proof_suffix` | `"_proof"` | file-name suffix that identifies proofreading files and revised subtitles |
| `files` | `{ "*_proof.txt" }` | buffer name patterns that auto-attach (derived from `proof_suffix` when not set) |
| `audio_exts` | `{ ".mp3", ".wav", ".m4a", ".flac" }` | extensions tried for the audio file |
| `window` | `false` | mpv's own window (showwaves + rendered subtitles) |
| `waveform_editor` | `true` | editor waveform band above the proofreading buffer |
| `waveform_rows` | `6` | waveform rows (8 block levels each, 48 by default) |
| `waveform_span_rows` | `1` | loop-span marker rows (0 hides) |
| `waveform_time_rows` | `1` | time/position label rows (0 hides) |
| `waveform_view_seconds` | `120` | visible waveform window length |
| `waveform_bucket_seconds` | `0.1` | peak bucket size when computing peaks |
| `waveform_pos_hl` / `waveform_loop_hl` | `"CursorLine"` / `"Visual"` | highlight groups for position and loop span |
| `hl_group` | `"CursorLine"` | highlight for the currently heard line |
| `loop_range_hl` | `"HljodLoopLine"` | highlight group for the loop span in the proofreading buffer (defaults to `Visual`) |
| `loop_mark` | `"sign"` | loop span marking in the proofreading buffer: `"sign"` (gutter only), `"line"`, `"both"` or `"none"`. For `"sign"`, set `signcolumn=yes` (or `yes:2`) so the gutter does not shift text on loop toggle; with `yes:2` the diff sign can also show. |
| `loop_back_seconds` | `20` | N: seconds back when loop mode engages |
| `loop_seconds` | `30` | M: loop span length |
| `loop_shift_seconds` | `nil` (= M) | step for shifting the span |
| `follow_cursor` | `false` | move the cursor with the audio (toggle also at runtime); entering insert or replace mode turns it off, and the follow key turns it on again; the cursor is not moved in visual, operator-pending or command-line mode either, and goes to the heard line when that mode is left |
| `srt_last_seconds` | `10` | fallback end for the last segment before duration is known |
| `seek_back_seconds` / `seek_forward_seconds` | `3` / `3` | length of the exact seek keys, backwards and forwards separately |
| `resume_rewind_seconds` | `5` | playback resumed with the play/pause key starts this many seconds before the place of the pause, so the thread is not lost; a fraction is allowed and `0` turns it off. The waveform and the heard line stay where you stopped until you resume. Every resume goes back the full length, also past the place where you started listening, so short pauses one after the other walk the position back by one length each time. The limits are the start of the file, the start of the loop span in loop mode and, after a visual play from line, the start of the played lines. There is no rewind when the position was moved while paused (a seek key, play from line, a loop switched on or shifted, a seek in mpv's own window; turning the loop off moves nothing), at the end of the file, or at the first start. A plain `set_pause(session, false)` from a mapping of your own does not rewind |
| `speed_presets` | `{ 70, 100, 140 }` | percent set by the three preset keys (`speed_70`, `speed_100`, `speed_140`) |
| `speed_step_percent` | `3` | additive percentage points of the speed step keys |
| `coverage_max_speed` | `1.5` | playback at or below this speed counts as listened, `false` for no limit (see [Coverage](#coverage)); faster spans are logged but not counted |
| `worktime` | `true` | log when you work on the recording, as times only (see [Working time](#working-time)); `false` for off |
| `worktime_idle_minutes` | `5` | the longest pause that `:HljodWorktime` counts as work |
| `annotation_creator` | `""` | name written as `creator` on new annotations; empty writes none (see [Annotations](#annotations)) |
| `annotation_codes` | `nil` | path of the code list; `nil` searches upward from the proofreading file's folder for `codes.txt` |
| `annotation_display` | `false` | per-line display of annotations when on: `"sign"`, `"text"` or `"both"`; `false` for off (the display key then toggles `"sign"`) |
| `speed_min` / `speed_max` | `0.1` / `4.0` | speed clamp |
| `hljod_command` | `nil` | hljod's command as a list of arguments, such as `{ "python3", "/path/to/transcript2pandoc.py" }`; `:HljodInit` then writes the new file with pauses (see [Creating the proofreading file](#creating-the-proofreading-file)) |
| `hljod_timeout` | `60` | seconds `hljod_command` may take before it is given up |
| `diff_overlay` | `true` | allow the mini.diff compare overlay; `false` disables it entirely (needs mini.diff set up) |
| `notify` | `true` | short action notifications (speed, loop, seek, follow, compare); `false` or a per-action table with those keys (`{ speed = true, loop = false, seek = true, follow = true, compare = true }`) to disable selectively |
| `save_warnings` | `"diagnostics"` | how the save check tells what it found: `"diagnostics"` (and one short message), `"messages"` (one per problem) or `"both"` |
| `marks_display` | `true` | show the transcription marks in the text (see [Marks in the text](#marks-in-the-text)); `false` for off |
| `subs_original` | `true` | load the machine srt as mpv's secondary track |
| `keys_prefix` | `"<localleader>"` | common key prefix for every action |
| `keys` | `{}` | per-action complete-lhs overrides (or `false` to disable) |
| `marks` | `u` = `↑`, `n` = `↓` | the marks around a word as surrounds of nvim-surround: a table of keys, each `{ before, after, desc }` or `false` (see [Marks around a word](#marks-around-a-word)) |
| `snippet_engine` | `"builtin"` | engine for the speaker-line snippets: `"builtin"` (Neovim's `vim.snippet`) or `"luasnip"` (see [Speaker lines](#speaker-lines)) |
| `motions` | `{ words = true, sentences = true }` | the word keys (`w b e ge W B E gE`), and the sentence keys with `is` and `as`, that skip the timestamp and the label, each on or off (see [Words and sentences](#words-and-sentences)) |
| `keys_modes` | `{ "n" }` | modes the keys apply in (play from line and loop are always also mapped in visual mode) |
| `mpv_args_extra` | `{}` | extra arguments passed to mpv |

Example: Swedish file naming and key prefix, with a taller waveform band:

```lua
require("hljod").setup({
  proof_suffix = "_korr",
  keys_prefix = "§",
  waveform_rows = 8,
  waveform_view_seconds = 180,
  loop_back_seconds = 15,
})
```

## How it works

One persistent `vim.uv` pipe per audio file carries mpv JSON IPC commands, matched by `request_id`; the same connection holds the `time-pos` observation that drives line highlighting, cursor following and waveform redraws. Seeks always use `absolute+exact` / `relative+exact`. The socket lives at a short path under `/tmp` (`/tmp/hljod-<hash>.sock`, required by macOS's 104-byte `sun_path` limit) and is cleaned up on stop. Loop mode is thin logic over mpv's `ab-loop-a`/`ab-loop-b`; speeds are mpv's `speed` property (steps are additive percentage points: 100 → 103 → 106); subtitles are mpv tracks, the revised one regenerated from your buffer on every save and reloaded with `sub-reload`.

## Tests

`make test` runs the mini.test suite (parser units plus real-mpv integration with generated sine fixtures; every case stops its mpv). The suite needs `mpv`, `ffmpeg`, and mini.nvim for mini.test, found via `$HLJOD_MINI_NVIM`, `./deps/mini.nvim` (`make deps/mini.nvim`), or the lazy.nvim path. Lint: `make lint` (stylua, selene, lua-language-server (`make types`; CI pins 3.19.4), check-public, check-callback-guards, and check-em-dash).

## Prior art

Closest neighbours are `subed` (Emacs; persistent mpv connection with `observe_property`, separate sync directions, and a socket per buffer with connection retries), `tsv_edl.vim` (Vim, GPL; play-from-line territory), `transcribe.nvim` (abandoned), and `transcript-audio-controller` (unlicensed). Transcribe! contributed the key scheme as data. The full survey is in `docs/prior-art.md`.

Ideas borrowed (no code copied; subed, tsv_edl.vim and transcribe.nvim are GPL and transcript-audio-controller has no license): the persistent connection with a single `time-pos` observation, loop margins before/after (back N, loop M), a socket per audio file with connect retries and stale-socket cleanup, percent-based speed keys with ±3 steps as a data table, and play-from-line as the manual sync primitive. The word and sentence keys take the mechanics of vim-wordmotion and nvim-spider (counts and the `cw` rule), not their code; the survey is in `docs/prior-art.md`. Everything mpv already does (ab-loop, speed with pitch correction, showwaves, two subtitle tracks, `sub-reload`) is left to mpv; the plugin writes only what mpv does not do.

## Limitations

Exact seeking is verified for CBR mp3. Typing does not pause playback automatically, and a resume with the play/pause key starts `resume_rewind_seconds` earlier. The machine original is visible in the editor with the compare key (mini.diff overlay); with `window = true` mpv also shows it as a secondary subtitle during continuous listening. The waveform in Neovim is the top band; mpv's own window shows the full showwaves display when `window = true`. Waveform peaks are computed once per attach (about 0.7 s per 10 minutes of audio, async).

## License

MIT. See `LICENSE`.

# Tool survey: proofreading and reviewing machine transcripts against audio (hljod.nvim)

Retrieved 2026-12-12. Labels: **[primary]** = read in the repository, source code, official manual or the vendor's help page; **[secondary]** = only the search hit's rendering or a third party; **[not verified]** = not checked. Repository data (license, stars, latest push) was read with `gh api` the same day. Web pages that claims rest on were saved as PDF (and pdftotext extracts) in local working copies, not kept; the sources are in the maintainer's reference library (url, retrieval date and file recorded in `meta.yaml`). No repositories were changed, no code was written, and the hljod.nvim design documents were only read.

## Summary

Of the six tool claims, five are essentially correct (FlowScribe, ELAN, Potato, DOTE, Hyperaudio Lite Editor) and one partly (noScribe Editor: Ctrl+Space plays the segment from the start, not from the cursor). FlowScribe (`mvonrenteln/FlowScribe`) was not found at first because the first search missed the repository; corrected 2026-12-12 after reading a local checkout of FlowScribe.

The most useful finding beyond the proposed ones is CLAN's Walker Controller (walk length, loop number, backspace in ms, pause length, speed, function keys), which is in practice the specification for a parameterized loop with rewind, and OCTRA (BAS Munich), which logs user actions, has color status per unit, ASR per unit and an overview with validation where one clicks through to the error spots.

DOTE imports WhisperX JSON directly and has word confidence thresholds on import (words below the threshold are put in parentheses in the text), Git-based checkpoints with the user's comment and a 5-minute autobackup. It is the closest documented traceability model for transcript work found.

The only tool read with explicit review status per segment is FlowScribe: `confirmed` and `bookmarked` as boolean fields on the segment, set with the keys `C` and `B`, and kept in the JSON export. It is a two-valued status (confirmed or not), without a distinction between listened-to-unchanged, corrected, uncertain and corrected from context. Next closest: document-level status (Limecraft "Mark Completed", Hyperaudio's Provenance "whether a person corrected it") and Echo360's behavior where an edit clears the confidence for the whole cue ("edited = assumed correct", the opposite of hljod's point of principle).

Neovim: the claim that no plugin does systematic proofreading by listening is confirmed in the weak form "none found" (awesome-neovim read, GitHub repository and code search, web search). A new finding missing from `prior-art.md` is `cueline` (Bajortski, October 2026): a Neovim plugin for transcript editing against IINA, but without a status model. Dotfyle could not be searched in a structured way.

What hljod.nvim already has and the field lacks: persistent mpv IPC with a following cursor, loop mode with span shift, diff against the machine original, the `basis` field in corrections.json. What is missing in design.md and that several tools have: rewind on pause/restart, loop count and pause between loops, per-segment status and coverage, QC navigation (jump to the next uncertain place), and a log of actually listened-to spans.

## Claims checked

| Claim (starting point (the section Starting point in `docs/research.md`)) | Outcome | Source |
|---|---|---|
| FlowScribe: Apache 2.0, local web interface, imports Whisper/WhisperX JSON, filter on low confidence, speaker changes, split/merge, bookmarks, review confirmations | **Correct.** https://github.com/mvonrenteln/FlowScribe, Apache-2.0, 1 star, created 2025-12-19, push 2026-08-01. All sub-claims evidenced in README, Features.md, docs/shortcuts.md, docs/usage.md and the source code | [primary] local checkout of FlowScribe (HEAD 99677a3), `gh api repos/mvonrenteln/FlowScribe`. The first search missed the repository and found `Ducker-Fry/FlowScribe` (unrelated) |
| ELAN Transcription Mode: segment by segment, auto-playback on a new segment, Enter saves and moves on, looping | **Correct** | [primary] the ELAN manual, see below |
| noScribe Editor: Ctrl+Space plays from the cursor position, highlighting follows the audio, adjustable speed, standalone editor | **Partly.** Ctrl+Space (Meta+Space on macOS) is called "Listen to Audio" and plays "the current transcript segment from the beginning", that is the start of the segment. Speed 60–200 % is correct. Standalone: `kaixxx/noScribeEditor` exists (README 3 lines), the noScribe README says it includes an editor. That the highlighting follows the audio: the slider's status text "update the highlighted transcript segment" was read, the following logic itself was not | [primary] `noScribeEdit.py` (2095 lines) lines 399–425, 455–460 |
| Potato: review of ASR transcripts, imports WhisperX JSON, error categorization | **Correct** (with a reservation: the schema is general speech/ASR/TTS errors, not only ASR) | [primary] `docs/guides/working_with_transcripts.md`, `potato/server_utils/schemas/speech_transcript.py` |
| DOTE: Aalborg, synchronized text/audio, transparent text formats, version control | **Correct**, and more: Whisper/WhisperX import with confidence thresholds | [primary] the DOTE repository's help pages, dote.aau.dk |
| Hyperaudio Lite Editor: word-synchronized editing, keeps the time link on text change | **Correct** (with a table of what each edit does to the timings) | [primary] README, `docs/editing-and-timings.md` |
| Sperber et al. 2016, the Estonian platform 2024 | Outside this assignment (tool survey); not checked here | – |
| No established Neovim plugin for systematic proofreading of ASR transcripts by listening | **Confirmed as "none found"**, cannot be proven. Closest: cueline, transcribe.nvim, tsv_edl.vim, transcript-audio-controller, nvimedia.nvim; none has status/coverage | [primary] see section 4 |
| Status model Unreviewed/Reviewed/Corrected/Uncertain/Inferred; "unchanged ≠ verified" | Closest is FlowScribe's two-valued `confirmed` per segment (plus `bookmarked`); the five-valued model and the distinction listened-to-unchanged versus corrected have no counterpart in the tools read. Echo360 does the opposite (edited cue = confidence cleared = assumed correct) | [primary] the Echo360 page |

## Tool by tool

### ELAN (MPI Nijmegen), Transcription Mode and Segmentation Mode

Manual (read, saved as PDF): https://www.mpi.nl/tools/elan/docs/manual/Sec_Transcription_Mode.html, `Sec_TM_Entering_Annotation.html`, `Sec_TM_Shortcuts.html`, `Sec_Segmentation_mode.html`. Repository/license/stars not checked for ELAN (MPI's own distribution) [not verified].

Transcription Mode presupposes that the segmentation is already done ("listen, type, listen, type"), either in Annotation Mode or in Segmentation Mode. Annotations of one tier type are shown in a vertical list.

Keys (Sec_TM_Shortcuts, [primary]):
- ENTER saves the current annotation, moves to the next and plays it if "Automatic playback" is selected. The setting "Navigate across columns" decides whether one moves down the column or to the right.
- ALT+UP/DOWN/LEFT/RIGHT moves between cells and behaves like ENTER.
- TAB plays the current annotation and works as play/pause; with a selection in the waveform or the timeline, the selection is played.
- SHIFT+TAB plays the current annotation from the start.
- CTRL+A merges with the next annotation, CTRL+B with the previous. SHIFT+DELETE deletes. ESC cancels the change before commit. Full list: View > Shortcuts, and the keys can be customized.

Settings (Sec_TM_Entering_Annotation, [primary]):
- "Automatic playback of media": the annotation is played automatically when it enters edit mode. Default: on.
- "Loop mode": plays the selected annotation's media in a loop until a new annotation is selected. Default: off.
- "Create missing annotations", "Show tier names", "Scroll current annotation to center" (default off).

Segmentation Mode (Sec_Segmentation_mode, [primary]): segmentation only, no text input. ENTER marks the start and/or end of a segment, both during playback and in pause. Each new annotation becomes a step of its own in the undo list. Up/down arrows change the editable tier. A controlled vocabulary (CV) with shortcut keys can be used instead of ENTER.

Review status per annotation: none found on the pages read [not verified for the rest of the manual].

Relevance for hljod.nvim: Transcription Mode is the same model that hljod already has (one segment at a time, auto-play, loop), but with a clear two-step principle: segment first, correct afterwards. hljod's segments come from WhisperX, so segmentation is already done.

### FlowScribe

Corrected section (2026-12-12, read in a local checkout of FlowScribe, HEAD 99677a3; the first search missed the repository). https://github.com/mvonrenteln/FlowScribe, Apache-2.0, description "The precision GUI for WhisperX". Web app (Vite/React/TypeScript) that reads audio plus Whisper or WhisperX JSON (also WebVTT), shows a waveform with speaker regions and a minimap next to the text, highlights words during playback and exports JSON (the WhisperX format with the changes), SRT, VTT and text. The session is saved in the browser's local storage.

Keys (`docs/shortcuts.md`): `Space` play/pause, `J`/`L` ±5 s, left/right ±1 s, up/down changes segment, `E` edit (Enter saves, Esc cancels), `S` split at the current word, `P`/`M` merge with previous/next, `C` confirm segment, `B` bookmark, `1..9` set speaker, `T`+digit or `Alt`+digit toggle tag 1–10, `Z` undo. No loop, no rewind on restart and no speed keys in the list; the speed is set in the interface.

Review (`Features.md`, `docs/usage.md` sections 5 and 7): filter on low confidence with adjustable threshold, glossary with common misspellings and false positives as a review filter of its own, bookmarks, confirmations, speaker filter. Storage (`client/src/lib/store/types.ts`): `Segment` has `confirmed?: boolean` and `bookmarked?: boolean`; the JSON export (`client/src/lib/exportUtils.ts`) spreads the whole segment, so the status goes out with it. The AI functions can exclude confirmed segments (`excludeConfirmed` in `client/src/lib/ai/core/batch.ts`). No log of what has been played, no distinction between confirmed-unchanged and corrected, no note per correction about basis or certainty.

Lesson for hljod.nvim: FlowScribe is the closest tool for the review flow (confirm per segment, filter to problem spots, glossary), and its `confirmed`/`bookmarked` on the segment is a simple model for status storage. hljod's addition is to distinguish status by basis (listened to, corrected, uncertain, from context) and to measure coverage from playback instead of from a manual confirmation.

The pattern described (confidence filter + review confirmation) exists elsewhere, see the pattern catalog: Echo360, Sonix, Limecraft, DOTE.

### noScribe Editor

Repository: https://github.com/kaixxx/noScribeEditor (GPL-3.0, 30 stars, push 2026-10-05; README: "Editor for transcripts conducted with noScribe ... work in progress"). noScribe: https://github.com/kaixxx/noScribe (GPL-3.0, 2292 stars, push 2026-12-08, release v0.8 2026-10-06). noScribe README: "includes a nice editor to review, verify and correct the resulting transcript" [primary].

Source code `noScribeEdit.py` [primary]:
- "Listen to Audio": Meta+Space (macOS) / Ctrl+Space (otherwise), status text "Play the current transcript segment from the beginning".
- Alt+Left / Alt+Right: jump 5 s back/forward.
- Speed: combo box 60, 80, 100, 120, 135, 150, 180, 200 %.
- No hit on confidence, review or similar in the source; code search on "confidence" in the noScribe repository gave no hits.
- The segment's highlight color `#ff8c00`; a slider "update the highlighted transcript segment" exists.

Relevance: confirms the model "play the segment from the start" (which hljod has as `play_from_line`), but no review status.

### Potato (Johns Hopkins/Michigan, David Jurgens)

Repository: https://github.com/davidjurgens/potato (GPL-3.0, 456 stars, push 2026-12-11) [primary].

WhisperX: `docs/guides/working_with_transcripts.md` describes "Path B: you ran Whisper": `potato transcripts ./whisper_out --media-dir ./audio -o data/interviews.json` recognizes Whisper JSON and WhisperX JSON, pairs against audio via base name, and `--dry-run` lists "WhisperX JSON, 51 turns, 2 speaker(s): SPEAKER_00, SPEAKER_01". Potato can also run WhisperX/faster-whisper itself (`--transcribe`, `--diarize`). One row per turn in `conversation.turns` with `turn_id, speaker, start, end, text`.

Error categories (c): the schema `speech_transcript` (`potato/server_utils/schemas/speech_transcript.py`, config reference `docs/configuration/config_reference.md` line 402): "Aligned-transcript speech-error annotation: per-segment ASR/TTS error tags + correction". Segment cards with timestamp and text; error categories (tags) configurable via `error_types`, default `["asr_error", "tts_artifact", "mispronunciation", "disfluency"]`; `allow_correction` gives a box for corrected text. The module's comment gives the references Speak&Improve 2025 (arXiv 2412.11986) and NVSpeech.

Storage: hidden JSON list `[{index, start, end, errors:[...], correction}]`, keyed on `index`, and "saved is a filtered list of only-annotated segments". Thus only segments that received a tag or correction are stored; an unannotated segment cannot be distinguished from a reviewed one without errors. It is the same gap that hljod wants to close.

Other: the audio is an HTML `<audio controls>` element; keyboard-controlled loop/rewind not found [not verified]. The schema `text_edit` ("Inline text editing with diff tracking for post-editing and correction tasks", `show_diff`, `show_edit_distance`) also exists. Potato is a web-based annotation platform for several annotators, not a single-user proofreading tool.

### DOTE (Distributed Open Transcription Environment, BigSoftVideo, Aalborg)

Website: https://www.dote.aau.dk/ (saved), help/repository: https://github.com/BigSoftVideo/DOTE (9 stars, push 2026-12-02, release v2.0.7 the same day; license field empty in the API; releases/"editions" according to the website [secondary for the license terms]). Desktop program for Windows and macOS. Version 1.0 2022, 2.0 2026. [primary]

Help pages read (saved): `importWhisper.html`, `versioncontrol.html`, `errors.md`.

Whisper/WhisperX import [primary]: JSON from OpenAI Whisper, WhisperX, Faster-Whisper, whisper.cpp and MacWhisper `.dote`. Options: transcription convention (Jefferson or Mondada), default speaker, sync codes from times (line start or start→end interval), timestamp per line as technical comment (`// [Time: 0:22 - 00:27]`), silence markers for pauses over 1 s. If word confidence exists:
- "Print average confidence % per line": `// [Avg. Confidence: 85%]` at the end of the line.
- "Minimum confidence threshold": words below the threshold are put in parentheses, `hello my name is (jane)`.
- "No confidence threshold": words below a lower threshold are replaced by spaces (one per 0.1 s) inside parentheses, `( )`.

Error marking [primary]: parsing of the transcript against the chosen transcription style; critical error = double red underline, warning = blue wavy.

Traceability [primary]: two independent systems. Autobackup (default every 5 minutes, only if something changed; "peek" to see and play an older version, editing forbidden during peek, restoration non-destructive). Checkpoints: user-driven, "semantic and timely", built on Git behind the scenes, with the user's comment, intended to "leave a trace of the substantive changes"; several users can in principle share via GitHub. Difference from "transcript clips" (notes and annotations during analysis).

Relevance: the closest found to hljod's intended workflow (WhisperX import, timestamps in text, confidence visible in the text). The difference: DOTE puts confidence in the transcript text itself (parentheses), which ruins "clean text"; hljod can instead put it as extmarks.

### Hyperaudio Lite Editor

Repository: https://github.com/hyperaudio/hyperaudio-lite-editor (AGPL-3.0, 87 stars, push 2026-12-10) [primary]. Browser-based PWA; transcription locally (Whisper, Parakeet) or via cloud with your own key; word-level times; projects autosaved; `.hyperaudio` format.

`docs/editing-and-timings.md` (saved) [primary]: table of how each edit affects the timings. Correcting a word keeps the word's time; several words instead of one share its time roughly by syllable count; words that are added share the previous word's time (pasted paragraphs likewise); deletion removes the word but the audio remains; split/join of paragraphs changes no times; search-and-replace keeps time per hit. The table also distinguishes how reliable the times are depending on source (the engine's own time; segment time distributed over words = estimate; SRT time distributed equally = estimate).

Traceability: "Settings > Provenance can add a record of the engine and model that made a transcript, and whether a person corrected it" (document level). No confidence in the README (0 hits).

Relevance: explains what happens to times on correction, which hljod.nvim handles at line level (end = next start time, `parser.to_srt`) and not at word level.

### OCTRA (BAS, Ludwig-Maximilians-Universität München)

Repository: https://github.com/IPS-LMU/octra (MIT, 40 stars, push 2026-11-23) [primary]. Manual v1.4.0: https://clarin.phonetik.uni-muenchen.de/apps/octra/manual/1.4.0/en/ (pages the-editors, using-asr, the-gui, the-2D-editor, the-linear-editor, the-dictaphone-editor; three saved as PDF). Article: Draxler & Pomp (2022), "OCTRA – An Innovative Approach to Orthographic Transcription", Interspeech 2022, pp. 5217–5218 [primary: abstract in the ISCA archive].

Three editor modes, switchable in the middle of work [primary]: Dictaphone (audio player and text field, no signal view, autosave, unit boundaries with ALT+S), Linear (two signal views, ENTER opens a text field, S places a boundary, A marks a pause), 2D (whole signal in multi-row view, unit is transcribed in a separate window, S/D/R/M on the unit under the mouse).

Status per unit (colors) [primary]: pink = no transcription, blue = pause, green = has transcription. It is content status, not review status, but it is a per-unit marking that is visible in the signal view.

ASR [primary]: ASR via BAS WebServices (provider chosen per unit; Shibboleth login), three units in parallel. Units under ASR yellow, finished ones green; R starts/stops ASR on the unit under the mouse, M ASR with word alignment. Note the privacy warning in the manual (audio goes to the ASR provider).

Overview with validation [primary]: "After you created some transcription units or at the end ... open the overview ... the transcript is validated using the guidelines. If an error occurs, the text is underlined red ... click on the line number. After that the transcription unit is opened automatically (supported by Linear Editor and 2D-Editor only)". The last column starts playback of one unit or all in sequence.

Traceability [primary]: the setting "Log user actions": "If the transcription process needs to be analyzed later this option should be active. In Local mode you can ... export the protocol". Also "Follow playcursor", "Play on hover" (play while the mouse moves over the signal view).

### EXMARaLDA Partitur-Editor, FOLKER, OrthoNormal

Pages read: https://exmaralda.org/en/partitur-editor/, `/folker-en/`, `/orthonormal-en/` [primary]. Repository: https://github.com/Exmaralda-Org/exmaralda (35 stars, push 2026-12-11; license field empty in the API).

Partitur-Editor: time-aligned multi-track transcription with the conventions HIAT, GAT, CHAT, output in score notation, data exchange with Praat, ELAN, Transcriber; "Aufruf von Webservices für automatische Arbeitsschritte (Alignment, Token-Annotation, Übersetzung, Spracherkennung)". Java, open source. FOLKER: for the FOLK corpus (IDS), cGAT, three views (segment, score, contribution), oscillogram. OrthoNormal: semi-automatic orthographic normalization and manual proofreading of automatic lemmatization and POS. Review status, proofreading navigation and key scheme have not been investigated [not verified]; the help manuals are separate PDFs that have not been read.

### CLAN (TalkBank, CHAT format), Sonic Mode, Walker Controller

Manual: https://talkbank.org/0info/manuals/CLAN.html (the whole HTML manual fetched; not saved as PDF because it is about 540 kB of text) [primary].

Chapter 5 (lines 2450–2870 in the extract): linking of transcripts to media via the `@Media` header and "bullets" with millisecond times; Continuous Playback (`esc-8`): "the computer plays back the entire transcript, one utterance after another, while moving the cursor ... 'following the bouncing ball'"; `esc-9` plays only the time-marked segments. Cmd-click plays one utterance. Sonic Mode: transcribe from the waveform (mark, Cmd-click to replay, type, expand).

**Walker Controller** (lines 2824–2863) [primary]: "allows you to step forward and backwards ... using a few function keys. It attempts to imitate the old transcriber foot pedal". Parameters:
1. walk length: how long a segment that is repeated.
2. loop number: number of repetitions per step before the next.
3. backspace: rewind in ms at the end of each loop.
4. walk pause length: pause between loops.
5. playback speed.

Keys: F6 walk, F7 step back, F8 play the current step, F9 step forward, Shift+F7 play to the end, F1–F12 stop. Difference "step" (one step) versus "walk" (step on automatically). Pedal support (X-keys).

ASR: the CLAN manual says that Batchalign `transcribe` now does both transcription and linking, that the result is CHAT format with links per utterance or word, "although the output of ASR still needs to be checked for accuracy". `CHECK` validates CHAT format (esc-L). No review status per utterance found [not verified for the whole manual].

### Transcriber / TranscriberAG, Praat

TranscriberAG: only the archive `giuliopaci/transcriber-ag` (12 stars, push 2016-08-04, inactive) found; functions not investigated [not verified]. Praat/TextGrid: not investigated here (no review flow to compare; relevant mainly as an exchange format, EXMARaLDA mentions Praat exchange) [not investigated].

### Desktop and CAQDAS tools

- **MAXQDA** [primary, pages saved]. Transcription Mode: the playback bar is active during editing; F4 or F5 (or double press Ctrl/Shift) play/pause; arrow keys for small steps, buttons for 5 s; "Rewind interval: When you resume playback, MAXQDA automatically rewinds by a short interval ... Adjust the default two-second interval (0–10 seconds) in the Transcription Settings"; timestamps link text to audio; abbreviations (up to 15 per project); automatic speaker change. The help page says that AI-generated transcripts "usually need review and correction". No confidence marking found on the pages (0 hits in the saved text).
- **NVivo 15** [primary, page saved]. Skip back/forward with adjustable interval (Player Skip Interval, seconds), F4 play/pause, F8 stop, F9/F10 skip, speed control, "Loop" (replays the whole media), Play Mode "Synchronize" where the transcript follows the media. Mac default interval 5 s [secondary, search hit on an older version].
- **f4transkript / f4x** (dr. dresing & pehl) [secondary]: the Heise entry and Hamburg's medienzentrum: automatic return at each pause, timestamps via shortcuts, foot pedal, f4x for automatic transcription where "manual checking of the automatic output remains necessary" and raw data is then edited in MAXQDA. The current online manual has not been read; confidence marking not found [not verified].
- **InqScribe** [secondary, search hit against support articles]: "Skipback" command with a fixed number of seconds bound to a key (default 8 s on Ctrl-Tab), no automatic rewind-on-pause found.
- **Express Scribe** [primary, page saved]: Options > Playback > "Auto Backstep on Stop", value in ms, 1500 gives 1.5 s, 0 turns off, max 60000.
- **ATLAS.ti**: nothing useful found [not verified].

### Web services for ASR transcripts (brief: uncertainty and review)

- **Echo360** [primary]: "Word Confidence" slider above the transcript; words below the slider's value are underlined; the default is the transcript's mean confidence; confidence is stored in `NOTE CONF` in WebVTT; "Word Confidence is not the same as accuracy ... should not be the only indicator, nor a substitute for reading the entire transcript and confirming its accuracy against the media's audio"; **if a word is edited the confidence for the whole cue is cleared**; if `NOTE CONF` is missing the transcript is assumed to be human and 100 %. The tip: lower the slider a little to find terms that are repeatedly wrong and correct with search-and-replace, then raise it for the rest.
- **Sonix** [primary]: thermometer icon turns on a "heatmap"; lighter word = lower confidence; "A lighter color indicates low confidence" and, per the same page, not necessarily an error; File > Transcript Quality shows how many words Sonix is unsure about.
- **Limecraft** [primary, saved page]: button "Highlight Confidence"; editing via a box that preserves in/out times and interpolates word times ("the wider the selection, the higher the risk of misalignment"); **"Mark Completed"** at document level so that filters find clips that still need editing and clips with finished transcripts.
- **Descript** [primary, page saved]: underlining shows timing/alignment problems, not confidence.
- **Rev** ("Show Low Confidence Words", a click on a word plays the audio) [secondary; the page was blocked by Cloudflare]. **Trint, Amberscript**: nothing on confidence marking found [not verified].

### Subtitle Edit

https://github.com/SubtitleEdit/subtitleedit (MIT, 15,303 stars, push 2026-12-12) [primary]. The help page (saved, https://www.nikse.dk/subtitleedit/help): the translation mode has "Auto repeat" ("the subtitle will be repeated x-times while you are typing in the correct text") and Alt+Up/Down for previous/next line; "Tools > Fix common errors" and Hunspell spell checking; **bookmarks per line** with comment, saved in a separate file next to the subtitle (`video.srt` gets a bookmark file, can be emailed along). The latter is a ready-made pattern for a sidecar file with status.

### Whisper-based editors

- **wscribe-editor** (geekodour; https://github.com/geekodour/wscribe-editor, MIT, 149 stars, push 2024-08-16) [primary]: imports JSON from wscribe and SRT/VTT; audio local in the browser; export JSON "without confidence/word level data", SRT, VTT, text; "Diff view" on the wish list. The README says "code is shit, but works".
- Potato, DOTE, Hyperaudio: see above.
- Others (Audapolis, transcribee, Buzz, Sunet Scribe) are in `prior-art.md` and have not been investigated again here.

## 4. The Neovim/Vim ecosystem, structured

Searches (2026-12-12):
- **awesome-neovim** (README read, 2031 lines; `rockerBOO/awesome-neovim`): the section "Media" (line 1027 onward) contains only music and audio players (`ricmonmol/nvim-music-player`, `music-controls.nvim`, `nvim-yt-player`, and others) and `johannww/tts.nvim` (text to speech). Nothing about transcripts, subtitles or ASR review. [primary]
- **dotfyle.com**: the search result page is client-rendered, and the retrieval gave only a general plugin list. Not searched in a structured way [not done].
- **GitHub repository search** (topics neovim-plugin, mpv, transcription, whisper, subtitle, srt): `tamton-aquib/mpv.nvim` (music player, 70 stars), `liraymond04/ass-mpv.nvim`, `Avi-D-coder/whisper.nvim` (dictation, 28 stars), `olekli/DrDictaphone` (dictation, 7), `mitolocya/gosavetool.nvim` (SRT↔VTT, shifting, 1), `rohitsrao/readalong.nvim` (text to speech with word highlighting, 1). None for reviewing ASR text.
- **GitHub code search** (`observe_property time-pos` in lua; `time-pos input-ipc-server`; `whisperx nvim`; `srt neovim mpv`; `confidence transcript quickfix`; `transcript mpv extmark`): hits are mpv scripts (thumbfast, sponsorblock and others), `martineausimon/nvim-lilypond-suite` (mpv player in a floating window, `mpv.lua`, notes with `m`/`'`/`dm`), `florestan-fl/nvimedia.nvim`; `whisperx nvim` gave 0 hits.
- **Web search** gave `Bajortski/cueline`, `gaalcaras/transcribe.nvim`, `PatJRobinson/transcript-audio-controller`, `francium/mpv-audio.vim`, `rohitsrao/readalong.nvim`, subed.

New compared with `prior-art.md`:
- **cueline** (https://github.com/Bajortski/cueline, no license line in the API, 0 stars, push 2026-10-22) [primary, README read]. Neovim ≥ 0.10 and IINA ≥ 1.4 (macOS). Made for SRT/ASS files including Whisper-generated transcripts. Marks the line being spoken and keeps it in view; following is paused for 2.5 s after the cursor is moved or something is typed (`follow_idle_ms`); IINA shows the current line as subtitle including unsaved changes; keys: `<CR>` jump to the line (two quickly = play/pause), `<localleader>r` play the line from the start, `h/l` ±2 s, `[`/`]` and `{`/`}` move start/end 0.1 s, `S`/`E` set start/end to the play position; `:CuelineSpeed`, `:CuelineFollow`; a Python tool guesses speakers. No status model, no loop, no rewind-on-pause. Since it is mpv-free and bound to IINA it does not replace hljod, but it has the same core idea and is dated only three weeks before the retrieval.
- **nvimedia.nvim** (https://github.com/florestan-fl/nvimedia.nvim, MIT, 1 star, push 2026-10-15) [primary]: mpv IPC via libuv without socat/nc, loads `song.srt` next to the media as lyrics, ±10 s. Confirms that the technique (a persistent `vim.uv` pipe) is used outside hljod, but has nothing to do with review.

Conclusion: the claim "no established Neovim plugin for systematic proofreading of existing ASR transcripts by listening" holds. Closest: cueline (follows and edits, no status), transcribe.nvim (abandoned), tsv_edl.vim (EDL), transcript-audio-controller (commands). Absence cannot be proven; the searches are samples and GitHub's code search does not cover everything.

Neovim features (quickfix/loclist, extmarks, signs, diff mode) for status model and QC navigation: no existing plugins found that use them for transcript QC, so nothing to mention under the terms of the assignment. The only thing that touches the area is `nvim-lilypond-suite` (quickfix for compile errors; marks in the player), which is not transcript review.

## Pattern catalog

**M1. Status/coverage per segment**
- Color per unit by content (OCTRA: pink/blue/green) [primary].
- Document-level done/not done (Limecraft Mark Completed; Hyperaudio Provenance "whether a person corrected it") [primary].
- Only annotated segments are stored (Potato `speech_transcript`) [primary].
- Editing clears confidence for the cue (Echo360): "edited" becomes implicitly "reviewed" [primary].
- No per-segment status with a distinction between unchanged/reviewed/uncertain found [not verified outside what has been read].

**M2. Navigation to problem spots**
- Confidence slider with underlining (Echo360), heatmap (Sonix), "Highlight Confidence" (Limecraft), word parentheses in the text on import (DOTE) [primary].
- Validation overview where one clicks the line number and the unit opens (OCTRA) [primary].
- Parsing with red/blue underlining by transcription style (DOTE) [primary].
- Fix common errors and spell checking (Subtitle Edit) [primary].
- Jump to the next uncertain word with automatic playback: not found in any tool read (one search hit mentioned a patent with a "quick-edit button" [secondary]).

**M3. Loop, auto-play and rewind**
- Auto-play on switching to the next segment (ELAN, default on); Loop checkbox (ELAN, default off); Tab = play/pause on the annotation, Shift+Tab = from the start [primary].
- Walker Controller: walk length, loop number, backspace (ms), pause between loops, speed; F6–F9 [primary, CLAN].
- Rewind on restart: MAXQDA 2 s (0–10), Express Scribe "Auto Backstep on Stop" in ms (0–60000), f4transkript automatic return on pause [secondary], oTranscribe 1.5 s (`prior-art.md`).
- Auto repeat x times while typing (Subtitle Edit translation mode) [primary].
- Fixed jumps: noScribe 5 s, cueline 2 s, nvimedia 10 s, InqScribe 8 s [secondary], NVivo adjustable [primary].
- Play the segment from the start: noScribe Ctrl/Meta+Space, cueline `<localleader>r`, ELAN Shift+Tab [primary].
- Following is paused when editing: cueline 2.5 s (`follow_idle_ms`), subed (`prior-art.md`) [primary].

**M4. Documentation of changes (traceability)**
- Git-based checkpoints with user comment plus autobackup with peek (DOTE) [primary].
- Log of user actions that can be exported (OCTRA "Log user actions") [primary].
- Provenance: engine, model, whether a person corrected (Hyperaudio, document level) [primary].
- Per-segment correction and error category as data (Potato) [primary].
- Sidecar file per subtitle for bookmarks (Subtitle Edit) [primary].
- Diff/edit distance as schema (Potato `text_edit`) [primary].
- No solution read documents what has actually been listened to (played spans).

**M5. What happens to times on correction**
- Word times are preserved when one word is corrected, distributed for several words (Hyperaudio, table) [primary]; Limecraft interpolates word times in the editing box [primary].

## Concrete lessons for hljod.nvim

The reasoning distinguishes what design.md already has (read in the design documents: loop mode with N/M, span shift, follow, diff against original, srt on save, key scheme), what should be borrowed, and what is missing. The recommendations are an assessment, not source findings.

**Already in design.md.** Persistent IPC and `observe_property time-pos` (subed, nvimedia share the technique). Auto-play from the start of the segment (`play_from_line`; noScribe, ELAN Shift+Tab, cueline `r`). Loop over a span with shift (ELAN Loop mode and CLAN Walker partly cover). Speed 70/100/140 and ±3 s. Paused following on editing exists in subed and cueline; design.md describes following as switched off during loop, not as a timer on typing (not compared in detail).

**Should be borrowed.**
1. **Rewind on restart as a setting in ms** (Express Scribe, MAXQDA 2 s, oTranscribe 1.5 s). design.md and requirements.md mention no rewind on pause/restart (grep on "rewind" gave 0 hits). Cheap to add.
2. **The Walker parameters as configuration for loop mode:** number of loops, pause between loops, backspace per loop. hljod has N and M; CLAN shows which additional parameters users with a foot pedal actually set. "Step" versus "walk" corresponds to hljod's one-off loop versus continuous.
3. **QC navigation from `<base>_raw.qc.txt`:** OCTRA's overview with clickable rows that open the unit, and DOTE's colored underlines. In Neovim this corresponds to quickfix/loclist built from the qc report's warnings and listening list, with a jump to the segment and auto-play. No existing plugin does it (section 4), so it is a construction of its own.
4. **Confidence and uncertainty as extmarks or virtual text, not as characters in the file.** DOTE's parenthesis method and Echo360's `NOTE CONF` show that one needs it visible; DOTE's solution pollutes the text. The proofreading file should stay clean (`[mm:ss.cc] SPEAKER: text`); WhisperX word scores can come from `_raw.json` without being written in. Echo360's warning that confidence is not accuracy fits into the `basis` reasoning.
5. **Confidence must not disappear on editing.** Echo360 clears it for the whole cue and then assumes "human = 100 %". For hljod the opposite applies: status (reviewed, corrected, uncertain) should be kept separate from both confidence and diff.
6. **Traceability as a combination of OCTRA's action log and DOTE's checkpoints.** Evidence of what has been listened to can be computed from observed `time-pos` spans (actually played time per segment, including loop passes and speed) instead of a manual flag. No solution read does this; it is a design idea and a choice of its own, but it follows from hljod already observing `time-pos`. Check against `corrections.json` (the field `basis`, the notes `avlyssnat`/`oklart`) before anything is built.
7. **Sidecar file for status, as Subtitle Edit does for bookmarks**, instead of putting status in the proofreading lines. Fits the plan that proofreading file → corrections.json (krissen/hljod@c61bc26).
8. **Potato's error categories as a comparison for `basis`/`oklart`:** `asr_error`, `mispronunciation`, `disfluency`, `tts_artifact` are generic; for research interviews hljod's own categories (listened to, unclear, corrected from context) are more useful. The lesson from Potato is the negative one: only annotated segments are stored, which makes coverage impossible to read out. Save all segments with status.
9. **Time handling on correction:** Hyperaudio's table is a good checklist for what `parser.to_srt` does with times when text changes (line level in hljod, word level there).

**Missing both in design.md and in most tools.** Explicit status per segment with a distinction between "unchanged but listened to" and "not listened to"; a coverage view ("how much of the audio has actually been played at normal speed"); a jump to the next unreviewed segment; data on speed during review. Since the field has no established model there is nothing ready to copy; Limecraft Mark Completed and the OCTRA colors are the closest, but both are coarser than what is asked for.

## Open points

- FlowScribe: read in the checkout; the tag system (`docs/features/tags-system.md`) and the threshold logic of the confidence filter have not been read in detail.
- Source code for Potato (ASR player and keys), noScribeEdit (the following logic for the highlighting) and cueline (whether there is a status layer) has not been read in detail.
- ELAN: no review status found, but the whole manual has not been read through; Praat, Transcriber/TranscriberAG, EXMARaLDA/FOLKER manuals, ATLAS.ti, Trint, Amberscript, the f4x online manual and the InqScribe manual have not been read in a primary source. Rev and Happy Scribe were blocked by Cloudflare (secondary via search hit).
- Dotfyle has not been searched in a structured way.
- The license of DOTE (empty in the API, terms according to the website: "editions") and EXMARaLDA (empty in the API) needs to be read in the LICENSE files before anything is reused.
- Measure before judging: if rewind length, loop count and confidence threshold are to be set, do it after measuring on own interviews; the tools above only give default values (MAXQDA 2 s, Express Scribe 1.5 s in the example, oTranscribe 1.5 s, cueline 2 s, NVivo/noScribe 5 s).

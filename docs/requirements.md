# Requirements: transcript proofreading workflow

The workflow is a transcript proofreading tool for Neovim (or Neovide) that replaces Transcribe!.

## Layout (tiling)

- Above a band with the audio: waveform with playback position and the active loop span marked.
- Left: the proofreading file in Neovim/Neovide (one segment per line, `[mm:ss.cc] SPEAKER: text`).
- Right: scrolling subtitles or a rendered result, with the original and the revised version side by side or as a diff.
- In the right-hand view the speaker side alternates at a turn change and color carries speaker identity. That view is generated, so it belongs there and not in the proofreading window: right-aligned inline virtual text fails on wrapped lines (neovim/neovim#35341, `docs/research.md` section 5).

## Playback

- Two modes that are toggled by a key:
  - **Continuous:** plays on, and the marker follows the segment as it sounds.
  - **Loop:** when the mode switches, back N seconds (default 20) and loop a span of M seconds (default 30) until the span has been listened to. N and M are settable; the defaults are working values, not evidence-based, and context around the span helps (`docs/research.md` section 3).
- Reviewed means listened to: coverage is derived from playback (the spans played, with speed and date), not from a manual confirmation flag or from unchanged text. Low-score words are a to-do list; ticking them off is not review (`docs/research.md` section 5).
- Move the span forward and backward.
- Play and pause, continue, play from the segment's timestamp, ±3 s.
- Speed: 70, 100 and 140 % plus ±3 %. The steps are working values, not evidence-based.

## Text

- The current line is marked and the subtitles scroll with the sound.
- The original and the revised version are shown together.
- When the file is saved the revised subtitle is updated.
- Later: the proofreading file is compared with the machine transcript and becomes `corrections.json`, so that `transcript2pandoc --corrections --annotated` builds the proofread document.
- The proofreading file is the only source of transcript text. Coverage, tags, bookmarks, comments and status live in a sidecar file anchored to the recording time, and speaker display (color, layout) is a toggleable view layer, never text in the file (`docs/research.md` section 5).
- Annotations (tag, bookmark, comment) are captured while listening (`docs/research.md` section 5) and stored as W3C Web Annotation, one per line (JSONL), time-anchored with Media Fragments (`#t=start,end`). `corrections.json` stays, and REFI-QDA and timestamped text are exports from hljod (krissen/hljod#10, `docs/research.md` section 4b).
- The word `score` in `_raw.json` is the wav2vec2 forced-alignment score, not Whisper's token probability. Measure precision and recall against `corrections.json` (krissen/hljod@c61bc26) before any threshold (`docs/research.md`, the appendix on the word score).
- Low-score words are a to-do list to jump between (`docs/research.md` section 5, item 4), and the marking never counts as review or coverage (`docs/research.md` section 3).

## Cheap path (to try against the measured gaps)

mpv already has much of this built in: A–B-loop, speed, waveform via `--lavfi-complex` (showwaves), two subtitle tracks at the same time (`secondary-sid`: original as the secondary track, revised as primary) and `sub-reload` when the file is saved. What needs building is the loop (back N seconds, loop M seconds, move the span), the sync between line and time, and the srt from the proofreading file when it is saved.

# Requirements: transcript proofreading workflow

The workflow is a transcript proofreading tool for Neovim (or Neovide) that replaces Transcribe!.

## Layout (tiling)

- Above a band with the audio: waveform with playback position and the active loop span marked.
- Left: the proofreading file in Neovim/Neovide (one segment per line, `[mm:ss.cc] SPEAKER: text`).
- Right: scrolling subtitles or a rendered result, with the original and the revised version side by side or as a diff.

## Playback

- Two modes that are toggled by a key:
  - **Continuous:** plays on, and the marker follows the segment as it sounds.
  - **Loop:** when the mode switches, back N seconds (default 20) and loop a span of M seconds (default 30) until the span has been checked. N and M are settable.
- Move the span forward and backward.
- Play and pause, continue, play from the segment's timestamp, ±3 s.
- Speed: 70, 100 and 140 % plus ±3 %.

## Text

- The current line is marked and the subtitles scroll with the sound.
- The original and the revised version are shown together.
- When the file is saved the revised subtitle is updated.
- Later: the proofreading file is compared with the machine transcript and becomes `corrections.json`, so that `transcript2pandoc --corrections --annotated` builds the proofread document.

## Cheap path (to try against the measured gaps)

mpv already has much of this built in: A–B-loop, speed, waveform via `--lavfi-complex` (showwaves), two subtitle tracks at the same time (`secondary-sid`: original as the secondary track, revised as primary) and `sub-reload` when the file is saved. What needs building is the loop (back N seconds, loop M seconds, move the span), the sync between line and time, and the srt from the proofreading file when it is saved.

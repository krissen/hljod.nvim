# hljod.nvim in Neovide: static layout sketch

A static text sketch of the layout: a narrow waveform window at the top for the korr file below, no separate mpv surface and no side panel.

Measurements, approximate but showing the intent: a Neovide window about 170 columns wide and 46 rows high; the waveform window takes the top 3 rows across the full width (row 1 waveform as block characters, row 2 the loop-span line under the matching columns, row 3 time labels and mode); the korr file fills the rest (about 40 rows) from row 4; the status line at the bottom shows mode, speed and position. The waveform shows a 120-second window over 160 columns, that is 0.75 seconds per column, and pans so the playback position stays about one third in from the left; in loop mode the window instead locks so the whole span with about 10 seconds of margin is visible.

## Mode 1: continuous listening

```text
┌─ tone_korr.txt ─ waveform 120 s ──────────────────────────────────────────────────────────────────────────────┐
│ ▁▁▂▂▃▃▃▄▄▄▅▅▅▆▆▆▆▇▇▇▇██▇▇▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇██▇▇▇▆▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▅▅▆▆▇▇▇██▇▇▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇█▇▆▅▅▄▃▃▂▂▁▁▂▃▃▄▄▅▅▆▆▇▇▇▇██▇▆▅▅▃▃▂▁▁▂▂▃▃▄▅▅▆▆▇▇█▇▇▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▃│
│                                                                                                                    │
│ 03:40          04:00          04:20          04:40          05:00          05:20          05:40      ▲ pos 04:52   │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ [03:41.20] SPEAKER_00: ... and then she said the meeting starts on Thursday morning, │
│ [03:48.65] SPEAKER_00: because the train ...                                        │
│ [03:55.10] SPEAKER_01: mm, I had not seen that.                                     │
│ [04:02.30] SPEAKER_00: no, it came on short notice last night.                      │
│ [04:09.80] SPEAKER_00: we will see who has time to read the papers before.           │
│ [04:17.45] SPEAKER_01: I have read them, and there are three pages about the budget  │
│              that do not match last year's figures.                                 │
▸[04:24.90] SPEAKER_00: that was what I wanted to ask, because the table says         │  ← current line (extmark), heard now
│              1.4 million but the text says 1.04 million.                            │
│ [04:33.15] SPEAKER_01: ...                                                          │
│ [04:41.00] SPEAKER_00: ...                                                          │
│   ⋮ (about 40 korr lines visible)                                                    │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ HLJOD  playing  100%  pos 04:52 / 10:00  row 41                                     │
└────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Reading the sketch: the playback position is a marked column in the waveform (in the implementation an extmark over a character on row 1, hinted here with `▲ pos` on row 3); there is no loop span to draw in continuous mode, so row 2 is empty; the current line in the text is marked with an extmark (`CursorLine`-like background) and the cursor stays where the user left it — in continuous mode the audio never moves the cursor unless follow mode is on; no original is visible in this mode (the machine version appears in loop mode, see below; the secondary subtitle in mpv's window is not present because mpv runs without a window when the editor waveform is used).

## Mode 2: loop and correct (same toggle, after a press at 04:52)

```text
┌─ tone_korr.txt ─ waveform 120 s ──────────────────────────────────────────────────────────────────────────────┐
│ ▁▁▂▂▃▃▃▄▄▄▅▅▅▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇██▇▇▇▆▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▅▅▆▆▇▇▇██▇▇▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇█▆▅▅▄▃▃▂▂▁▁▂▃▃▄▄▅▅▆▆▇▇▇▇██▇▆▅▅▃▃▂▁▁▂▂▃▃▄▅▅▆▆▇▇█▇▇▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▃│
│                                  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━                                      │
│ 04:20          04:30          04:40          04:50          05:00          05:10          LOOP 04:32–05:02      │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ [04:17.45] SPEAKER_01: I have read them, and there are three pages about the budget  │
│              that do not match last year's figures.                                 │
│ [04:24.90] SPEAKER_00: that was what I wanted to ask, because the table says         │
│              1.4 million but the text says 1.04 million.                            │
│ [04:33.15] SPEAKER_01: you are right, we must correct that in the papers.            │
│ [04:41.00] SPEAKER_00: ...                                                          │
│   machine: [04:49.60] SPEAKER_01: I will check that by Friday                        │  ← reference line (mini.diff virtual line)
│ [04:49.60] SPEAKER_01: I will check that [[before]] Friday                          │  ← corrected line (the one heard), change marked
│              ████ CURSOR at the start of the text                                    │
│ [04:57.20] SPEAKER_00: ...                                                          │
│   ⋮                                                                              │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ HLJOD  LOOP 04:32–05:02  140%  pos 04:36 (replaying)  overlay ON                    │
└────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Reading the sketch: the toggle happened at position 04:52 — the audio rewound 20 seconds (N) to 04:32 and the span 04:32–05:02 (M = 30 s) is now looping; the span is marked on waveform row 2 (a line under the matching columns, in the implementation an extmark over row 2) and the boundary times are on row 3; the cursor is on the heard line (the 04:49.60 line that played at the key press at 04:52, at the start of the text) ready for correction, while the extmark for the current line follows the audio inside the loop and will move between the span's lines on every replay without moving the cursor; under the corrected line the mini.diff overlay is visible: the machine version's matching line as a virtual reference line above (`machine:`) and the changed words marked in the line itself — the overlay is on exactly as long as loop mode is on; when switching back to continuous mode the loop marking is cleared, the overlay is turned off and playback continues from the current position without a seek.

## What the sketch intentionally does not show

A secondary subtitle in an mpv window (replaced by the overlay + line marking in the editor waveform layout), any side panel or diff in another window, and the mpv window itself as an option when the editor waveform is off — these are deliberate limits to accept or change, not oversights; the heights above (3 waveform rows) are a suggestion that can be adjusted to 1 row (only the blocks, without the line and time rows) for an even thinner band.

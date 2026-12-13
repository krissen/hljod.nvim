# User tests, 2026-12-12

## FlowScribe (mvonrenteln/FlowScribe, HEAD 99677a3)

- Good: segment-wise proofreading. The low-confidence filter ("they should almost be seen as todos"). Confirmed marking as such.
- Clumsy: confirmed must be set manually. A segment must be opened with edit before it can be edited. After edit it moves on to the next segment instead of playing from the previous segment onward, so that the correction can be read and confirmed against the audio.
- In practice several listenings and revisions of the same place are needed (the point of the loop mode in hljod.nvim). In FlowScribe this becomes many unnecessary jumps, clicks and edits.
- Web interface: FlowScribe seems to be the best starting point, if one becomes relevant.

## Potato

- Tried in the interface: an annotation tool, not a tool for revising transcripts. Speakers left- and right-aligned; otherwise little to learn for the interface. See `docs/research.md` section 1.

## Decision (maintainer, 2026-12-12)

- Reviewed is what has actually been listened to. Markings for low confidence are todos to go through, but ticking them off does not count as review. Coverage is derived from playback.

## What the word score in `_raw.json` measures (checked 2026-12-12)

- `score` per word in WhisperX output comes from `whisperx.align` (wav2vec2 forced alignment), not from Whisper's token probabilities. Evidence: whisperx 2.0.1 `alignment.py` lines 261–271 (character scores from the alignment path) and lines 314–315 ("score of word is mean (excluding nan)"); hljod's `diarisera.py` lines 2177–2191 call `load_align_model` and `whisperx.align`. Words that could not be aligned lack `score` (transcript2pandoc.py lines 486–488).
- Consequence: the studies of Whisper's confidence (Kuhn et al. 2025; Huo 2025; Aggarwal 2025; Ballier 2024) concern a different quantity and cannot be transferred directly. The alignment score measures how well the text fits the audio acoustically; it is a reasonable signal for text without corresponding speech (hallucination) and for mistimed words, but is not established as an error indicator. No study was found on it as an error indicator.
- `berget.py` line 187 keeps `score` from the Berget API's response; what Berget fills in has not been checked.
- The version on the node has not been checked (locally: whisperx 2.0.1 in pyenv 3.8.5).

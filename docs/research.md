# Prior art and research: proofreading ASR transcripts by listening (hljod.nvim)

Retrieved 2026-12-12. Builds on `docs/prior-art.md` (2026-12-11), which covers Vim/Neovim plugins, subed, oTranscribe, Transcribe!, Subtitle Edit, Aegisub and mpv IPC. Basis: three survey tracks (tools, interface research, method literature) and user tests of FlowScribe. The sources were read in full text unless stated otherwise and are kept in the reference library (citekey in square brackets). The labels `[not verified]` and `[secondary]` follow the prior-art document.

## Starting point

The survey checked an incoming compilation with the following claims: FlowScribe (Apache 2.0, WhisperX import, filter on low confidence, confirmations), ELAN Transcription Mode, noScribe Editor, Potato, DOTE and Hyperaudio Lite Editor as models; Sperber et al. (2016) and Olev & Alumäe (2025) as interface research; a status model per segment (unreviewed, listened to, corrected, uncertain, inferred from context) with the point that unchanged does not mean verified; and that no Neovim plugin does systematic proofreading of ASR transcripts by listening. The outcome is in the respective sections and in the underlying documents in `docs/research/`.

## Summary

The purpose of hljod.nvim is efficient proofreading by listening that can be accounted for: what has been listened to, what has been changed, on what basis and how certainly. The survey gives three main results.

1. **Coverage is the gap that neither tools nor literature fill.** No tool read logs what has actually been listened to. The only one with review status per segment is FlowScribe (`confirmed`, a manual yes/no flag). The method literature requires that transcripts are reviewed against the recording and that the review is reported [Poland2001; WollinGiering2024; Davidson2009], but gives no measure of coverage. Decision 2026-12-12: reviewed is what has actually been listened to, and coverage is derived from playback.
2. **Low-confidence markings work as a to-do list, not as review.** Confidence marking gave neither faster nor better correction in the two studies that measured it [Sperber2016; Kuhn2025], and reviewers miss errors that are not flagged [Parasuraman2010; Harrington2026]. The word scores in hljod's `_raw.json` are also alignment scores from wav2vec2, not Whisper's probabilities, so the research on Whisper confidence cannot be transferred directly. How well the scores point out real errors can be measured against `corrections.json`, which krissen/hljod@c61bc26 builds from the proofreading file.
3. **Playback control lacks research support but has clear models.** There is no empirical work on loop, speed, auto-pause or rewind during correction. The models are the tools: CLAN's Walker Controller (loop with repeat count, backspace and pause), rewind on restart (MAXQDA, Express Scribe, oTranscribe), ELAN's auto-play per segment. The user test of FlowScribe points the same way as hljod's loop mode: editing should happen directly in the text, and the same place needs to be listenable several times without extra clicks.

## 1. User test: FlowScribe

FlowScribe (https://github.com/mvonrenteln/FlowScribe, Apache-2.0, web app, reads WhisperX JSON) tested 2026-12-12.

- Good: segment-wise proofreading; the low-confidence filter, which works as a to-do list; confirmation per segment.
- Clumsy: confirmation is set by hand (`C`); a segment must be opened with `E` before it can be edited; after editing, the tool moves on to the next segment instead of playing again from the previous segment, so that the correction can be confirmed against the audio. Repeated listening and revision of the same place gives many jumps, clicks and edits.
- As a basis for a possible web interface, FlowScribe is the best starting point found (the license allows a fork).

Lesson for hljod.nvim: confirmation should be a side effect of listening, not a step of its own. Leaving the loop, or a span having been played to the end at normal speed, can mark the span as listened to.

Potato (https://github.com/davidjurgens/potato): tried in the interface. Good: the speakers are left- and right-aligned respectively, so it is immediately visible who is speaking. Otherwise little to learn for the interface: a lot of scrolling and clicking, the transcript cannot be edited and the waveform is not shown. It is an annotation tool and not a tool for revising transcripts, that is, a different project. The lesson, which is also in FlowScribe: bookmarks and tags. Analysis often starts already during transcription, and that applies to proofreading as well. Codes, bookmarks and free-text comments should be settable directly while listening instead of in a later pass. hljod.nvim therefore needs to be both a proofreading and an annotation tool. Follow-up in hljod: krissen/hljod#10 (tags, bookmarks and comments alongside `corrections.json`, and documents with any combination of raw or corrected text and tags or comments).

## 2. Tools (new findings beyond prior-art.md)

| Tool | License | What is relevant |
|---|---|---|
| FlowScribe | Apache-2.0 | `confirmed`/`bookmarked` per segment, saved in the JSON export; low-confidence filter with threshold; glossary with misspellings as a review filter; keys `Space`, `J`/`L` ±5 s, `C`, `B`, `S` split, `P`/`M` merge. No loop, no rewind, no playback log. |
| ELAN Transcription Mode | – | Enter saves, moves to the next and plays it (auto-play on by default); loop per annotation (off by default); Tab play/pause, Shift+Tab from the start. Presupposes finished segmentation. |
| CLAN Walker Controller | – | Parameters: walk length, loop number, backspace (ms) per loop, pause between loops, speed; F6–F9. Imitates the foot pedal. Almost a finished specification for hljod's loop mode. |
| OCTRA (BAS Munich) | MIT | Color per unit (empty, pause, transcribed); validation overview where a click on the row opens the unit; "Log user actions", which can be exported. |
| DOTE (Aalborg) | not read | Imports WhisperX JSON; words below a confidence threshold are put in parentheses in the text; Git-based checkpoints with comment and autobackup. |
| Potato | GPL-3.0 | Reads WhisperX JSON; the `speech_transcript` schema gives error categories and correction per segment. Saves only segments that received a tag or correction, so a reviewed segment without errors is not visible. |
| noScribe Editor | GPL-3.0 | Ctrl/Meta+Space plays the segment from the start (not from the cursor); speed 60–200 %. |
| Hyperaudio Lite Editor | AGPL-3.0 | Documents what each edit does to the word timings; "Provenance" at document level. |
| MAXQDA, Express Scribe | proprietary | Rewind on restart: MAXQDA 2 s (0–10), Express Scribe "Auto Backstep on Stop" in ms. |
| Subtitle Edit | MIT | "Auto repeat" while typing; bookmarks in a sidecar file next to the subtitle. |
| Echo360 | proprietary | Warns that confidence is not accuracy, but clears the confidence for the whole cue when a word is edited ("edited = correct", the opposite of hljod's principle). |
| cueline | no license | Neovim plugin (October 2026) that follows and edits SRT against IINA; pauses following for 2.5 s on edit. No status, no loop. |

Neovim: no plugin for systematic proofreading of ASR transcripts by listening was found (awesome-neovim, GitHub repository and code search, web search; dotfyle could not be searched). That is "not found", not proven absence.

## 3. Research on interfaces and ways of working

**Correction versus typing from scratch.** Correcting ASR text is about twice as fast as typing from scratch on short segments, as long as the error rate per segment is low. Rewriting the segment with the machine text as support does better than correction when the error rate exceeds roughly 20–30 % [Sperber2016, pp. 1989–1990; Gaur2016]. On whole interviews with dialect, a study with two annotators found no time difference, about seven times real time in both cases [Gorisch2024].

**Confidence marking.** Sperber et al. [Sperber2016] (p. 1991): "the visualization of confidences has little effect on transcription". Kuhn et al. [Kuhn2025]: Whisper's word probability gave precision 0.48 and recall 0.54 at the best threshold; the marking did not improve correction, and many participants found it distracting. Whisper is overconfident, especially in noise [Huo2025; Aggarwal2025]. No study concerns Swedish, KB-Whisper or WhisperX's alignment scores.

**Missed errors.** Automation bias gives both missed and wrong decisions when the support is imperfect, and does not disappear with training [Parasuraman2010]. Reviewers of ASR transcripts miss errors even in good audio [Harrington2026, partly secondary]. Segments that were skipped because they had high confidence still had 2.5 % errors [Sperber2016].

**Segments and context.** Short segments cost more time per word, and playback with a little of the neighboring segments gives context [Sperber2014; Sperber2017]. Nothing supports or contradicts hljod's 20 s back and 30 s loop; the values are working values.

**Playback and speaker errors.** No empirical work was found on loop, speed, auto-pause, rewind or foot pedal during correction, and none on how diarization errors are reviewed efficiently. Olev and Alumäe [Olev2025] describe renaming a speaker on all occurrences, without evaluation.

## 4. Method and traceability

**Requirement for review.** The last step in all transcription, regardless of who or what made the text, is review against the recording by someone in the research group [WollinGiering2024, section 3]. The review should be reported [Davidson2009; Poland2001]. Poland [Poland2001] (pp. 642–643) proposes spot checks with a table of minor and meaning-changing errors, and warns that a small random sample can mislead when quality varies between transcripts. No source gives a sample size, a coverage measure or an acceptable residual error rate.

**Whisper risks to direct the reviewer to.** Invented text, most common during long pauses [Koenecke2024]; text in silence, repetition loops and deleted passages in long recordings [Ahn2026]; hallucination on audio repetitions [Sridhar2025]; deletions at disfluencies and meaning-changing substitutions of content words and proper names [Harrington2026]. What can be flagged automatically: text in silence, speech without text (hljod's QC already does this), repeated n-grams, unusual word density. What is missed: fluent substitutions of proper names, single deleted words, normalized grammar, speaker changes in the middle of a segment. There is no Swedish evaluation of KB-Whisper on interviews [Vesterbacka2025 concerns FLEURS, Common Voice and NST].

**The status model.** The five-step model that was proposed (unreviewed, listened to, corrected, uncertain, inferred from context) is not formulated in the literature. The parts have counterparts: uncertain transcription in CHAT (`[?]`, `[=? text]`) [Macwhinney2026] and GAT 2 (`( )`, `(solche)`) [Selting2009]; the distinction between evidence in the source and inference in TEI's `@evidence` (internal, external, conjecture) and `@cert`/`@resp` [TEIConsortium2026a, ch. 12]; degree of uncertainty in `certainty` [TEIConsortium2026b, ch. 22]; change log in TEI's `revisionDesc` (TEI P5 chapter 2, not added to the reference library). No convention has a state for "not reviewed" or "reviewed and unchanged". That a diff shows changes but not coverage is an argument, not a citable rule. PROV-DM [W3C2013] and TEI XML work as a conceptual scheme but are too heavy as a storage format.

## 4b. Data formats (format survey 2026-12-12)

Decision 2026-12-12: annotations are stored as W3C Web Annotation (JSONL); `corrections.json` is kept; REFI-QDA and timestamped text become exports. Written in krissen/hljod#10.

Basis: `docs/research/formats.md`; specifications and schemas saved locally, not kept. Checked in the primary source: `Project.xsd` (REFI-QDA, QDA-XML 1.0) has `AudioSource`, `Transcript`, `SyncPoint`, `AudioSelection` (begin/end in ms), `TranscriptSelection`, `Coding`, `Note` and `NoteRef`, but nothing for bookmarks; the W3C Web Annotation Data Model has the motivations `bookmarking`, `tagging` and `commenting` (section 3.3.5, example 15).

- **Annotations (tag, bookmark, comment):** W3C Web Annotation, one annotation per line (JSONL), with time selectors according to Media Fragments (`#t=start,end`). Anchored in time, with `creator` and `created`; readable with `vim.json` and Python's `json`; gives clean git diffs. No analysis program reads it, so the export is needed.
- **Export to analysis programs:** REFI-QDA (`.qdpx`) is written on request from hljod (Python), not as storage. Reasons: the format lacks bookmarks, corrections and certainty; MAXQDA imports the audio without a transcript and the transcript as a separate document; NVivo turns notes on media into memos. Complement: timestamped text (`[hh:mm:ss.xx]`) or SRT/VTT, which ATLAS.ti and MAXQDA read with sync. No import test in NVivo, ATLAS.ti or MAXQDA has been done.
- **Corrections:** `corrections.json` is kept. No format was found for corrections with basis and certainty; TEI P5 (`<choice><sic/><corr cert evidence resp>`) comes closest and can become an export, not storage.
- **Code list:** a plain text file that maps one to one onto the REFI Codebook (`.qdc`).
- **Coverage:** no counterpart in any format. It is stored as a field of its own, kept simple (time span, speed, date), in `corrections.json` or in the sidecar file.

## 5. Recommendations

**Basic principle (decision 2026-12-12).** The proofreading file is the only source for the transcript text (timestamp, speaker, text per segment). What the user sees is the file with a display layer on top (color or indent per speaker, hidden or shortened timestamp and label via extmarks and conceal, with `concealcursor` so that the timestamp is visible on the cursor line), and the layer can be switched on and off. Everything that is not transcript text, that is coverage, tags, bookmarks, comments and status, lives in a sidecar file anchored in the time of the recording. The format of the sidecar file is chosen after the format survey. Reasons against a view with a hidden file behind it: two sources for the same text, an interpretation back on every save, and that undo, search and replace, `git diff` and krissen/hljod@c61bc26 presuppose that the buffer is the file.

The order is priority order. What is only design reasoning is marked as such.

1. **Coverage log from playback.** Save the time spans that were played (with speed and date) in a sidecar file, not as characters in the proofreading file. Row status is derived from coverage. Support: the method requirements above and the decision of 2026-12-12. Open design choice: whether a span played at 140 % counts, or whether a pass at normal speed or a loop that was left is required.
2. **Confirmation as a side effect.** Leaving the loop marks the span as listened to; no separate confirmation key is required, but one can exist for exceptions. Support: the user test of FlowScribe (design reasoning).
3. **The basis of each correction.** `basis` per rule in `corrections.json` with the values `audio` and `context` (Swedish `ljud` and `sammanhang` in the current implementation), next to the existing certainty words. Coverage is written as a field of its own. Belongs in krissen/hljod@c61bc26. Support: TEI `@evidence`, the method requirements.
4. **To-do list with quickfix.** Build a list from the QC report (warnings, the listening list) and from words with a low alignment score; jump to the place and play. Ticking off an item does not count as review. Support: OCTRA's validation overview, FlowScribe's filter; the research speaks against markings replacing review.
5. **Measure the word score before it steers anything.** When krissen/hljod@c61bc26 provides real corrections: precision, recall and AUC for the alignment score against the corrections, as a reusable tool in hljod (`tools/compare_asr.py` already exists). The threshold is set after the measurement.
6. **Rewind on restart and Walker parameters.** Rewind in ms on restart (default values in the tools: 1.5–2 s), plus repeat count, pause between loops and backspace per loop for loop mode. Support: the tools; no empirical work on the values.
7. **Rewriting a segment.** A command that empties the segment's text and shows the machine text alongside, for segments with many errors. Support: [Sperber2016; Gaur2016].
8. **Speakers: overview and operations on all occurrences.** Make speaker changes visible without reading the labels, like Potato's left and right alignment, and rename or merge a speaker across the whole file. Support: the user test of Potato and Olev and Alumäe [Olev2025] (design ideas, no evaluation). Tried in Neovim 0.12.7 (2026-12-12, proofreading file with four turns, window width 90, test scripts in local working copies, not kept; the sources are in the maintainer's reference library):
   - Color per speaker with `hl_group` on the whole line works, also on wrapped lines.
   - Right alignment with indent as virtual text (`virt_text_pos = "inline"`) only works for turns that fit on one line. For long turns the continuation lines end up at the left edge, because `breakindent` does not count virtual text, and `virt_text_repeat_linebreak` does not apply to inline text.
   - What works is a column with hanging indent. `breakindentopt=list:-1` and a `formatlistpat` that matches `[mm:ss.cc] SPEAKER_01: ` give continuation lines with the same indent as the prefix. The prefix is hidden with conceal and replaced by virtual text of equal width, so that the speaker's turns stand in a column of their own with an even left edge. The indent is the width of the prefix (23 characters), so there are two modes: left edge and one column. Real right alignment of wrapped turns is not possible.
   - The timestamp is then hidden. It can be shown on the cursor line (`concealcursor`), in the sign column or as virtual text at the far right, so that the anchor does not disappear.
   - Rule for the side (maintainer, 2026-12-12): the side switches at a change of turn, that is when the speaker changes, regardless of who the next speaker is. 1→1 no switch, 1→2 switch, 2→3 switch, 3→3 no switch. Two modes are then enough for any number of speakers; the color carries the speaker's identity, the mode carries the change of turn.
   - Tried the same day (six turns, three speakers): the switching is counted correctly and the colors work, but the hanging indent cannot be controlled per line. `formatlistpat` is matched against the line's text without line number (`\%3l` does not match), and the side depends on the neighboring line, not on the line's own text. Indent as virtual text is not repeated on wrapped lines; that is neovim/neovim#35341 (open, labeled wontfix by the maintainer until a better approach exists).
   - Conclusion: in the proofreading window, color per speaker (and preferably a marker at the change of turn in the sign column); the alternating conversation view is shown in the right-hand window that the requirements draft already has (rolling subtitle or rendered result). There the buffer is generated, so real spaces can be used and wrapped turns end up in the right place. The proofreading file remains unchanged.
9. **Annotation while listening.** Keys for tag (code), bookmark and free-text comment on the current span, saved in a layer of its own anchored in time, not in text position, so that the notes survive later corrections. Corrections and interpretations are kept apart: the corrected transcript is built the same way with or without annotations. Support: the user tests; the hljod side in krissen/hljod#10.
10. **Reporting line.** The QC report and the annotated copy get a line about coverage ("X of Y minutes listened to"), and preferably a template for method text from `corrections.json`. Support: [Poland2001; Davidson2009].

Without support, and therefore not to be presented as evidence-based: that confidence marking makes correction faster or better; specific values for loop, rewind or speed; that KB-Whisper normalizes spoken language (plausible, but not evaluated); any particular sample size.

## 6. Open points

- What the Berget API fills in as `score` (berget.py line 187) has not been checked, nor has the WhisperX version on the node.
- Not read in full text: Luz et al. 2008 (confidence and alternative lists), Suhm et al. 2001, Poland 1995, McLellan et al. 2003, Lapadat 2000. [Bucholtz2000]: abstract only.
- Tools not examined: Praat, TranscriberAG, ATLAS.ti, Trint, Amberscript; the EXMARaLDA and FOLKER manuals; the license of DOTE and EXMARaLDA.

## Appendix: what the word score in `_raw.json` measures

`score` per word in WhisperX output comes from `whisperx.align` (wav2vec2 forced alignment): the mean of the character scores along the alignment path (whisperx 2.0.1, `alignment.py` lines 261–271 and 314–315). hljod's `diarisera.py` calls `load_align_model` and `whisperx.align` (lines 2177–2191). Words that could not be aligned lack `score`. The score thus measures how well the text fits the audio acoustically, not how certain Whisper was. That makes it a reasonable candidate for finding text without corresponding speech, but it has not been tested as an error indicator.

## References

Aggarwal, V., Nair, S. S., Verma, Y., & Jogi, Y. (2025). *Adopting Whisper for Confidence Estimation*. https://arxiv.org/abs/2502.13446

Ahn, H., Chae, J., Park, Y., & Shim, K. (2026). *Whisper-CD: Accurate long-form speech recognition using multi-negative contrastive decoding*. https://arxiv.org/abs/2603.06193

Bucholtz, M. (2000). The politics of transcription. *Journal of Pragmatics*, *32*(10), 1439–1465. https://doi.org/10.1016/s0378-2166(99)00094-6

Davidson, C. (2009). Transcription: Imperatives for qualitative research. *International Journal of Qualitative Methods*, *8*(2), 35–52. https://doi.org/10.1177/160940690900800206

Gaur, Y., Lasecki, W. S., Metze, F., & Bigham, J. P. (2016). The effects of automatic speech recognition quality on human transcription latency. In *Proceedings of the 13th International Web for All Conference*. ACM. https://doi.org/10.1145/2899475.2899478

Gorisch, J., & Schmidt, T. (2024). Evaluating Workflows for Creating Orthographic Transcripts for Oral Corpora by Transcribing from Scratch or Correcting ASR-Output. In *Proceedings of the 2024 Joint International Conference on Computational Linguistics, Language Resources and Evaluation (LREC-COLING 2024)* (pp. 6564–6574).

Harrington, L., Wormald, J., & Buckley, T. (2026). *A linguistic evaluation of transcription errors produced by an automatic speech recognition system*. https://arxiv.org/abs/2611.37415

Huo, M., Zhang, Y., & Tang, Y. (2025). *Identifying and Calibrating Overconfidence in Noisy Speech Recognition*. https://arxiv.org/abs/2509.07195

Koenecke, A., Choi, A. S. G., Mei, K. X., Schellmann, H., & Sloane, M. (2024). Careless Whisper: Speech-to-text hallucination harms. In *The 2024 ACM Conference on Fairness, Accountability, and Transparency* (pp. 1672–1681). ACM. https://doi.org/10.1145/3630106.3658996

Kuhn, K., Kersken, V., & Zimmermann, G. (2025). Evaluating ASR Confidence Scores for Automated Error Detection in User-Assisted Correction Interfaces. In *Extended Abstracts of the CHI Conference on Human Factors in Computing Systems*. ACM. https://doi.org/10.1145/3706599.3720038

MacWhinney, B. (2026). *Tools for analyzing talk, part 1: The CHAT transcription format*. https://talkbank.org/0info/manuals/CHAT.pdf

Olev, A., & Alumäe, T. (2025). Open source platform for Estonian speech transcription. *Language Resources and Evaluation*, *59*(4), 4421–4438. https://doi.org/10.1007/s10579-024-09777-1

Parasuraman, R., & Manzey, D. H. (2010). Complacency and Bias in Human Use of Automation: An Attentional Integration. *Human Factors*, *52*(3), 381–410. https://doi.org/10.1177/0018720810376055

Poland, B. D. (2001). Transcription quality. In J. Gubrium & J. Holstein (Eds.), *Handbook of interview research* (pp. 628–649). Sage. https://doi.org/10.4135/9781412973588.n36

Selting, M., Auer, P., Barth-Weingarten, D., Bergmann, J., Bergmann, P., Birkner, K., Couper-Kuhlen, E., Deppermann, A., Gilles, P., Günthner, S., Hartung, M., Kern, F., Mertzlufft, C., Meyer, C., Morek, M., Oberzaucher, F., Peters, J., Quasthoff, U., Schütte, W., ... Uhmann, S. (2009). Gesprächsanalytisches Transkriptionssystem 2 (GAT 2). *Gesprächsforschung – Online-Zeitschrift zur verbalen Interaktion*, *10*, 353–402.

Sperber, M., Simantzik, M., Neubig, G., Nakamura, S., & Waibel, A. (2014). Segmentation for Efficient Supervised Language Annotation with an Explicit Cost-Utility Tradeoff. *Transactions of the Association for Computational Linguistics*, *2*, 169–180. https://doi.org/10.1162/tacl_a_00174

Sperber, M., Neubig, G., Nakamura, S., & Waibel, A. (2016). Optimizing computer-assisted transcription quality with iterative user interfaces. In *Proceedings of the Tenth International Conference on Language Resources and Evaluation (LREC 2016)* (pp. 1986–1992). https://aclanthology.org/L16-1314/

Sperber, M., Neubig, G., Niehues, J., Nakamura, S., & Waibel, A. (2017). Transcribing against time. *Speech Communication*, *93*, 20–30. https://doi.org/10.1016/j.specom.2017.07.006

Sridhar, C., & Wu, S. (2025). J-j-j-just stutter: Benchmarking Whisper's performance disparities on different stuttering patterns. In *Interspeech 2025* (pp. 3753–3757). ISCA. https://doi.org/10.21437/interspeech.2025-2700

TEI Consortium. (2026a). *TEI P5: Guidelines, chapter 12 Representation of primary sources (version 4.12.0)*. https://tei-c.org/release/doc/tei-p5-doc/en/html/PH.html

TEI Consortium. (2026b). *TEI P5: Guidelines, chapter 22 Certainty, precision, and responsibility (version 4.12.0)*. https://tei-c.org/release/doc/tei-p5-doc/en/html/CE.html

Vesterbacka, L., Rekathati, F., Kurtz, R., Sikora, J., & Toftgård, A. (2025). Swedish Whispers; leveraging a massive speech corpus for Swedish speech recognition. In *Interspeech 2025* (pp. 758–762). ISCA. https://doi.org/10.21437/interspeech.2025-2646

W3C. (2013). *PROV-DM: The PROV data model (W3C Recommendation)*. https://www.w3.org/TR/prov-dm/

Wollin-Giering, S., Hoffmann, M., Höfting, J., & Ventzke, C. (2024). Automatic transcription of English and German qualitative interviews. *Forum Qualitative Sozialforschung / Forum: Qualitative Social Research*, *25*(1). https://doi.org/10.17169/fqs-25.1.4129

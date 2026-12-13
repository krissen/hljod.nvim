# Method, quality and traceability in proofreading machine transcripts (hljod / hljod.nvim)

Survey 2026-12-12. No code, no commits. The reading evidence refers to full text read with `pdftotext`, except where it says `[not read in full text]`.

## Summary

The method literature requires that the reliability of the transcript is tested against the recording and that the test is reported, but it gives no quantitative norm for coverage, sample size or residual error rate. The closest is Poland (2001), who recommends spot checks and a running count of minor (semantic) and major (meaning-changing) errors, but explicitly warns that a small random sample (she mentions 10 percent) can mislead because quality varies greatly between transcripts.

The proposed status model (Unreviewed / Reviewed / Corrected / Uncertain / Inferred) is not formulated as such in any of the material read. The parts do have support: marking of uncertainty (CHAT, GAT 2, TEI), the distinction between evidence from the source and inference (TEI `@evidence` internal/external/conjecture) and the risks of reviewing a draft without listening (Harrington et al. 2026, Sperber et al. 2016, Wollin-Giering et al. 2024). No established convention marks "not reviewed" or "reviewed and unchanged", however. That gap is for hljod to fill, and it is methodically motivated.

For Whisper risks there is support for hallucination (Koenecke et al. 2024), hallucination in silence, repetition loops and content deletions in long-form audio (Ahn et al. 2026, preprint), hallucination on audio repetitions (Sridhar & Wu 2025) and deletions at disfluencies (Harrington et al. 2026, preprint). Swedish evidence is lacking for interview speech specifically: KB-Whisper (Vesterbacka et al. 2025) is evaluated with WER on FLEURS, Common Voice and NST, not on spontaneous interviews.

Recommendation in brief: keep three things apart in storage, namely (a) what has been listened to (coverage as time intervals), (b) what has been changed and on what basis, and (c) how certainly. "Unchanged" must not carry information about (a). That is an entry of its own.

## Question 1. Transcription quality as rigor

**What the literature requires of verification.** Poland (2001, chapter in Handbook of interview research, pp. 642-643 in the scan read) discusses review of transcription quality. Reviewing all transcripts is time-consuming and costly and can be unwarranted; the alternatives are to not transcribe everything, or to be selective in the review. She describes how selected transcripts can be reviewed with the recording running and a table kept of minor (semantic) and major (meaning-changing) errors to decide whether a full review of the rest is needed. Documenting the quality in a sample is described as a clear improvement on common practice. Davidson (2009, p. 45) restates Poland's requirement from 1995 (p. 306) that the methods section should report measures for recording quality, instructions to transcribers and an assessment of the reliability of the transcription based on review of selected transcripts. That is secondary for 1995; Poland 1995 `[not read in full text]`.

**What counts as verified.** Wollin-Giering et al. (2024, section 3, paragraph 16) are the clearest: the last act in all transcription, regardless of who or what produced the text, should be a review against the recording by someone from the original research group, and if interviewer and analyst are different people both should review. Analysis on unreviewed transcripts risks building on invented statements. This is a process definition (listened against the recording, by the right person), not a quantitative one.

**Reporting.** Davidson (2009) shows that transcription is under-reported: among 42 healthcare articles in Wellard & McKenna (2001, as reproduced in Davidson) 66 percent stated nothing more than that data had been transcribed. Lapadat (2000, from Davidson p. 45): transcription decisions and processes should be explained clearly in the report. Lapadat 2000 `[not read in full text]`, cited via Davidson.

**Other sources.** Bucholtz (2000) argues for a reflexive transcription practice that reports the transcriber's choices and limitations; only the abstract has been read. Oliver et al. (2005) propose two versions, a naturalized reference copy and a denaturalized copy, which supports hljod's division between `_raw` and the corrected copy. Hagens et al. (2009): member checking of transcripts (22 of 51 invited responded) added little to the accuracy of the transcript; text without audio is thus no substitute for proofreading by listening. McLellan et al. (2003), Lapadat & Lindsay (1999) and Tilley `[not read in full text]`, no free full text reachable (McLellan behind a paywall, the Lapadat & Lindsay server did not respond).

**Automatic transcription 2020-2026.** Wollin-Giering et al. (2024) compare Whisper with eight commercial services and recommend review of the text for all transcription. Bokhove & Downey (2018, already in the reference library) call machine transcripts "good enough" as a first draft; only the abstract and headings have been read. Kabir et al. (2025, NZMJ) has been fetched but read only as far as the abstract. Harrington et al. (2026, preprint) is the most useful new source (see question 2). No studies evaluating KB-Whisper on research interviews were found.

**Coverage and uncertainty.** No established method for reporting the share listened to was found. Poland proposes an error table over a sample, but not a coverage measure. That coverage (the share of the recording's time that has actually been listened to) should be reported is therefore a conclusion drawn from the gap, not a recommendation in the literature.

## Question 2. Whisper-specific risks

Established:

- **Hallucination.** Koenecke et al. (2024, FAccT): Whisper API on AphasiaBank segments of about 10 s; about 1 percent of the transcriptions contained entirely invented phrases or sentences, 38 percent of the hallucinations had explicitly harmful content, and they were more common among speakers with longer non-vocal pauses. The point for hljod: the hallucination is fluent, plausible text and is not visible on reading.
- **Three failure patterns in long-form.** Ahn et al. (2026, preprint): hallucination in silent regions, repetition loops carried across segment boundaries and content deletions; errors can be amplified when the previous segment's text is used as context. The remedy (contrastive decoding) is outside hljod.
- **Non-speech sounds.** Barański et al. (2025): some hallucinations recur often for non-speech sounds and can be filtered via a list ("bag of hallucinations"). Abstract and introduction read.
- **Disfluencies.** Sridhar & Wu (2025): according to the summary, sound repetitions trigger hallucination in over 20 percent of cases (stuttering, English). Harrington et al. (2026): deletions about 37 percent of the errors, about 30 percent of them at disfluencies; one case where eleven seconds of speech (about 50 words) was not transcribed at all. Substitutions the most common error, mostly content words and proper names, and most do not preserve the meaning. This concerns CrisperWhisper on British English with 13 speakers.
- **Normalization of spoken language.** Harrington et al.: insertions that standardize grammar. For KB-Whisper: Vesterbacka et al. (2025, section 3.1) state that the Swedish subtitling tradition tends to condense rather than reproduce verbatim, and that subtitles are part of the training data. That this gives normalization of spoken language is an inference here, not an established result.
- **Word timings and diarization.** Bain et al. (2023, WhisperX) motivate the time alignment (Whisper's own timestamps are unreliable) but nothing was read that quantifies diarization errors for Swedish interviews. That is a gap.

What leads the reviewer there, and what is missed:

- Can be flagged automatically: long pauses and speech without text (hljod's QC already does this), segments in silence with text, repeated n-grams, known hallucination phrases, unusually high or low word density per second.
- Missed by such flags: fluent substitutions of proper names and content words, single deleted words, normalized grammar and speaker changes in the middle of a segment. Sperber et al. (2016) show that even confidence-prioritized review leaves errors: high-confidence segments that were skipped had WER 2.5 percent against 21.2 percent in the reviewed low-confidence segments (English TED talks, mean WER 11.3 percent). Confidence display had little effect on quality.

## Question 3. Status model and provenance

**Check of the claim in the starting point (the section Starting point in `docs/research.md`).** The status model with five states is not formulated in anything read. However:

- "Unchanged ≠ verified" has indirect support. Harrington et al. (2026, introduction) point out that human review is the main safeguard for ASR in high-risk settings but that earlier research has shown varying effect, including over-reliance on machine output, and that exposure to an existing transcription affects listeners' perception of the content. They say that priming of reviewers is an open research area, not an established result. Sperber et al.: high-confidence segments that are never reviewed still had 2.5 percent errors. Wollin-Giering et al.: review against the recording is required.
- A diff shows changes but not coverage: that is a logical consequence, not something found formulated in the literature. Nothing was found that explicitly calls "reviewed without change" a state of its own. That makes the claim an argument that hljod can make, but not a citable established rule.

**Conventions for uncertainty.**

- CHAT (MacWhinney, manual dated 3 Dec 2026): `xxx` for unintelligible, `[?]` for best guess (applies to the preceding word or angle-bracket group), `[=? text]` for alternative transcription, speaker role UNC when it is unclear who spoke (Part 1, the sections Best Guess and Unintelligible Speech).
- GAT 2 (Selting et al. 2009, section 3): `( )` unintelligible passage, `(xxx xxx)` with number of syllables, `((unintelligible, ca 3 sec.))` with duration, `(solche)` for presumed wording that cannot be reconstructed with certainty. The convention table was read; Jefferson has not been read, no free source fetched.
- TEI P5 4.12.0: chapter 8 (spoken material) gives `u`, `pause`, `vocal`, `incident`, `shift`; the examples use `unclear` and `gap`. Chapter 12 gives the classes `att.global.responsibility` (`@cert`, `@resp`) and `att.editLike` with `@evidence` (suggested values internal, external, conjecture). Chapter 22 (numbered 22 in version 4.12.0) describes `note type="certainty"`, the `certainty` element with `degree` between 0 and 1, and `respons`/`respStmt`; it also says that `unclear` should be used instead of `certainty` when the content can be read in several ways. `<revisionDesc>`/`<change>` (chapter 2, the header) is a change log that is "strongly recommended" and where no substantial changes should be made without a log entry. Note that `@cert`/`@resp`/`@evidence` are markup of the editor's interpretation, and TEI has no term for "not reviewed".
- W3C PROV-DM (recommendation 30 April 2013): entities, activities and agents with `wasGeneratedBy`, `wasDerivedFrom`, `wasAttributedTo`. The overview and the examples have been read, not the whole specification.

**What hljod should mirror and what is excessive.**

- Mirror: uncertainty in three degrees (evidenced against audio, probable, unclear), which hljod's notes already have (`säker`, `sannolik`, `osäker`, `stavning`, `oklart`); a distinction between *evidenced against audio* and *inference from context* (TEI `@evidence` internal/external/conjecture is the closest standard counterpart, but `internal` and `external` refer to the text's own and external material respectively, so the mapping is an interpretation here); who and when (TEI `@resp`, `revisionDesc/change`, PROV agent and time).
- Excessive: PROV-DM or TEI XML as storage format. For a repository with `corrections.json` and a Lua plugin, neither PROV nor `certainty degree` 0-1 gives anything beyond three or four discrete levels, and there is no calibration that would give the numbers meaning. Use PROV as a conceptual scheme, not as serialization.

## Question 4. Control listening and sampling

- No recommended sample sizes or procedures for estimating the residual error rate after proofreading were found in the sources read. Poland (2001, pp. 642-643) gives a practical procedure (a sample, plus transcripts that the transcriber has marked as difficult, with an error table) and warns that a 10 percent random sample can mislead when quality varies, with the example that errors could affect up to 60 percent of the passages in poorly recorded transcripts while others were almost error-free.
- Inter-transcriber agreement in qualitative research: no established reporting was found; the literature on agreement in annotation (kappa etc.) outside transcription has not been searched. Gap.
- Own inference, not established in a source: to estimate the residual error rate in the *unreviewed* parts after a review, one can draw a random stratified sample of time intervals from the unreviewed part and listen; with n reviewed intervals without errors the upper 95 percent limit for the error proportion is roughly 3/n (the "rule of three" rule of thumb, standard statistics, not taken from the sources read). Stratification per recording is needed according to Poland, since quality varies greatly. It is a proposal that requires a decision on what an "error" is (Poland's minor/major errors are a viable starting point).

## Proposals

**hljod: `corrections.json` and the QC report (prioritized)**

1. Add a field for *listened coverage*: a list of time intervals (start, end) that the reviewer has listened to, plus date and reviewer. Compute the share of the recording's length and the share of spoken time. Reason: it is the only piece of information that is missing to distinguish "reviewed, unchanged" from "never reviewed" and it is missing in all literature read. Support: Wollin-Giering (review against recording), Poland (document the review), Harrington (the draft can prime), Sperber (unreviewed is not error-free).
2. Separate the `note` about certainty from a separate field for evidence: `basis` per rule with the values `ljud` (evidenced against audio) and `sammanhang` (inference). Today `basis` exists only globally and as free text. Map to TEI `@evidence` in the documentation but store simple values.
3. Keep the existing certainty words (`säker`, `sannolik`, `osäker`, `oklart`); check that they are used consistently. Do not add numeric degrees (no calibration support).
4. The QC report: add a line "Coverage: X of Y minutes listened to (Z %)" and one line per flag type (text in silence, loops, speech without text, known hallucination phrases). Also flag deletion risk: unusually low word density per second in spoken intervals.
5. Optional: a short template for *reporting in method text* generated from `corrections.json` (number of corrections, number of notes per degree, share of time listened to). Poland and Davidson require reporting of the reliability assessment.

**hljod.nvim: status storage, navigation, coverage measure (prioritized)**

1. Store *coverage* as time intervals, not as a status flag per line: the plugin knows which intervals playback has actually passed (continuous and loop mode) and can suggest intervals to confirm. Each line can then be derived as `ogranskad` (unreviewed) or `avlyssnad` (listened to) (all parts of the line covered). Reason: a segment can be partly listened to, and "reviewed but unchanged" cannot then be lost.
2. Keep four line statuses for navigation (`ogranskad`, `avlyssnad`, `rättad`, `osäker`); the fifth state "inferred" (corrected from context, not against audio) is an evidence attribute on a correction, not a line status. It follows from point 2 above (`basis`).
3. Navigation: jump to the next unreviewed interval, the next uncertain line, the next QC-flagged passage. Show coverage in the status line (X % of spoken time listened to).
4. On export to `corrections.json` (issue krissen/hljod#114): write the coverage intervals and `basis` per rule. A line that was only passed without being listened to (speed 140 %, fast-forward) should not count as listened to; require a minimum played share or explicit confirmation. The threshold is a design decision, nothing in the literature specifies it.
5. Confidence coloring as a navigation aid is *not* motivated as a quality guarantee (Sperber: small effect, 2.5 percent errors in skipped segments); use it as a supplement, not as a replacement for coverage.

**Without support in the sources (should not be presented as established)**

- A five-step status model as a norm. It is a reasonable design proposal, not an established model.
- That priming of the reviewer has been demonstrated. Harrington et al. describe it as an open research question.
- That KB-Whisper normalizes spoken language. Plausible via subtitle training data, but not evaluated in what has been read.
- A particular sample size or a particular residual error limit.

## Source list (citekey and file)

The PDFs were fetched to local working copies, not kept; the sources are in the maintainer's reference library (date and URL for each file recorded in a local `meta.yaml`). Analyses were saved with project `hljod`, perspective "hljod: proofreading by listening and reporting of ASR transcripts". No checkout was done.

Newly ingested:

- `Poland2001` (chapter, OCR scan without title page): Poland, B. D. (2001). Transcription quality. In J. Gubrium & J. Holstein (Eds.), Handbook of interview research (pp. 628–649). SAGE. DOI 10.4135/9781412973588.n36. Bibliography corrected 2026-12-12 against Crossref (chapter and book record); the first record had year 2002, pp. 629–649 and a subtitle taken from secondary information.
- `Sperber2016`: Sperber, Neubig, Nakamura & Waibel (2016), LREC 2016, pp. 1986-1992.
- `Harrington2026`: Harrington, Wormald & Buckley (2026), preprint, arXiv id according to the fetched URL 2611.37415 (not cross-checked).
- `Hagens2009`: Hagens, Dobrow & Chafe (2009), BMC Medical Research Methodology 9:47, doi 10.1186/1471-2288-9-47.
- `Selting2009`: GAT 2, Gesprächsforschung 10, pp. 353-402.
- `Ahn2026`: Whisper-CD, preprint, arXiv 2603.06193.
- `Sridhar2025`: Sridhar & Wu, Interspeech 2025, pp. 3753-3757, doi 10.21437/Interspeech.2025-2700.
- `Oliver2005`: Oliver, Serovich & Mason (2005), Social Forces 84(2):1273-1289, doi 10.1353/sof.2006.0023 (PMC author manuscript, print of HTML).
- `Bucholtz2000`: Journal of Pragmatics 32(10):1439-1465, doi 10.1016/S0378-2166(99)00094-6 (abstract only read).
- `Macwhinney2026`: the CHAT manual, version dated 2026-12-03.
- `W3C2013`: PROV-DM.
- `TEIConsortium2026` (ch. 8), `TEIConsortium2026b` (ch. 22), `TEIConsortium2026a` (ch. 12), TEI P5 4.12.0. Chapter 2 (the header) was also fetched but not ingested; it concerns `revisionDesc`.

Already in the reference library (read in full text or in part): `WollinGiering2024` (read: section 3 and 5.3), `Davidson2009` (read: the section on reporting), `Koenecke2024` (abstract, introduction), `Vesterbacka2025` (sections 3 and 5), `Baranski2025` (abstract and introduction), `Bokhove2018` (abstract), `Bain2023`, `Radford2023`, `OpenAIWhisperLargeV3`.

Fetched but not used as evidence: Kabir et al. 2025 (NZMJ, only cited for the Poland reference), Witcher 2010, Mero-Jaffe 2011. Not ingested.

## Gaps

- Not read in full text: Poland 1995, McLellan et al. 2003, Lapadat 2000, Lapadat & Lindsay 1999, Tilley, MacLean et al. 2004, Jefferson. Reason: paywalls, blocked PMC PDF retrieval (Oliver was reached via HTML) and the server with Lapadat & Lindsay did not respond.
- "Open source platform for Estonian speech transcription" (2024, Springer): the PDF retrieval gave an empty file; does not verify the claim in the starting point (the section Starting point in `docs/research.md`).
- Sperber et al. is verified; the claim in the starting point (the section Starting point in `docs/research.md`) that retyping was best at many errors is correct, as is the claim that confidence display was not generally better. The statement that "all machine-assisted conditions gave gains" is correct compared with transcription from scratch.
- No source that quantifies diarization errors or word-timing errors in Swedish interviews.
- No Swedish evaluation of KB-Whisper on spontaneous interviews with a human reference.
- No literature found on anchoring/priming in proofreading of ASR beyond Harrington et al. (who themselves call it open).
- FlowScribe, Potato, DOTE etc. are outside this assignment (tool survey).
- The arXiv ids 2611.37415 (Harrington) and 2603.06193 (Ahn) have not been cross-checked against the arXiv listing; the PDFs were opened and the content has been read.

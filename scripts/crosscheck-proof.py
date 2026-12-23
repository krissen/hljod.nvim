#!/usr/bin/env python3
"""Compare hljod.nvim's save warnings with transcript2pandoc.py --proof.

hljod.nvim warns at save about edits the conversion refuses (lua/hljod/proof_rules.lua,
save_problems). This tool runs both on the same input and reports where they
differ, so a change in hljod's rules shows up here before it shows up as a wrong
or missing warning.

Usage:
  python3 -I scripts/crosscheck-proof.py --hljod DIR
      built-in cases: the samtal fixture with one edit each, a synthetic
      transcript and corrections files; exit 0 when every case agrees
  python3 -I scripts/crosscheck-proof.py --hljod DIR --proof P --json J [--corrections C]
      one real file: prints both verdicts, exit 0 when they agree
  python3 -I scripts/crosscheck-proof.py --hljod DIR --fuzz N [--seed S] [--fuzz-source samtal|synthetic]
      N random edits, of the samtal fixture (default) or of short synthetic
      transcripts with close starts, empty texts, partial word timestamps and
      random corrections files (also files hljod wrote for an earlier edit, with
      notes on parts, replies and merges), with speaker changes anywhere between
      words, new replies, rewrites above them, transcription marks (in the file and in the
      machine's own text) and several problems per file. Half of the files are those that
      hljod's --write-proof makes from a transcript with pauses between the words. hljod lists every problem it finds in one run
      and so must hljod.nvim: the two lists must agree problem by problem (rule
      and line, and the machine words a refusal names), except for the problems
      hljod.nvim does not check (see docs/design.md)
  python3 -I scripts/crosscheck-proof.py --hljod DIR --chars
      every Unicode code point through hljod's _bare_words and hljod.nvim's
      proof_rules.bare_words (the words that tell a new reply from a speaker change)
  python3 -I scripts/crosscheck-proof.py --hljod DIR --costs
      60000 random pairs of words through hljod's _word_change_cost, hljod.nvim's with
      the bounds that spare most comparisons, and hljod.nvim's without them: all three
      must give the same cost

  python3 -I scripts/crosscheck-proof.py --hljod DIR --marks N [--seed S]
      N random texts with transcription marks, halves of marks and Unicode spaces, digits
      and letters, and every character where a class decides, through hljod's read_marks
      and _unmarked_word and proof_rules.read_marks and unmarked_word, and N random rows
      through _align_runs and _deleted_members and proof_rules.row_reading
  --fuzz N --baseline DIR2 also compares with the hljod.nvim checkout in DIR2 and lists
      every file without marks (--without pauses or brackets: without those) that the two judge differently
  --checkout DIR2 judges the Lua of the hljod.nvim checkout in DIR2 instead of this one, in every
      mode, with the cases and the harness scripts of this one (what does a new case find in an
      older version?). What DIR2 is too old to be asked is printed as SKIPPED and not compared

DIR is a hljod checkout, krissen/hljod@9fd4e64 or later (it holds transcript2pandoc.py;
reading it is enough, nothing is installed). Needs python3 and nvim on PATH. Rules hljod refuses that
hljod.nvim does not check (see docs/design.md) are reported as "not checked"
and do not fail the run.
"""

import argparse
import collections
import inspect
import itertools
import json
import os
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURE = ROOT / "tests" / "fixtures" / "samtal"

# hljod's message fragment -> hljod.nvim rule. Every rule whose fragment is in the text counts.
HLJOD_RULES = [
    ("okänd talaretikett", "unknown_label"),
    ("ser ut som en skadad talaretikett", "damaged_label"),
    ("en tidsstämpel mitt i raden", "inline_timestamp"),
    ("en talaretikett mitt i raden", "inline_label"),
    ("** används inte", "strong_emphasis"),
    ("tidsstämpeln går inte att läsa", "malformed_timestamp"),
    ("text före första tidsstämpeln", "orphan_line"),
    ("talaretikett utan text", "empty_label"),
    ("inget segment i transkriptet börjar vid tidsstämpeln", "unmatched_timestamp"),
    ("har ingen rad ovan att slås ihop med", "leading_segment_missing"),
    ("och inget av dess ord finns kvar", "merged_segment_without_words"),
    ("två segment börjar samtidigt vid", "segments_start_together"),
    ("kan inte pekas ut: ett annat segment börjar vid samma tid", "ambiguous_key"),
    ("har 'global' eller 'insert'", "corrections_global_insert"),
    ("har tvetydiga nycklar", "corrections_ambiguous_key"),
    ("slår ihop segment utan starttid", "corrections_merge_without_start"),
    ("hör inte till transkriptet", "corrections_stale_parts"),
    ("'parts' för segment", "corrections_invalid_parts"),
    ("har 'parts', som anger hela segmentet", "corrections_invalid_parts"),
    ("inget segment börjar där", "corrections_orphan_note"),
    ("saknas i korrfilen;", "empty_file"),
    (": repliken ", "corrections_orphan_insert_note"),
    (": texten ", "corrections_orphan_part_note"),
    ("segmentet saknar text i transkriptet", "text_added_to_empty"),
    ("talaretiketter finns inte i transkriptet", "corrections_unknown_speaker"),
]
HLJOD_PATTERNS = []
# Rules reported once for the whole file, not tied to a line.
FILE_LEVEL = {
    "empty_file",
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_orphan_part_note",
    "corrections_unknown_speaker",
    "corrections_merge_without_start",
    "corrections_stale_parts",
    "corrections_invalid_parts",
}
# hljod names no line for these (the segment is named by its time, or the file is the
# subject).
NO_LINE = FILE_LEVEL | {"leading_segment_missing"}
# What hljod stops at alone, before it reads the rows: hljod.nvim reports the rest too.
STOPS = {
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_merge_without_start",
    "corrections_stale_parts",
    "corrections_invalid_parts",
}
# Checks that run only when nothing else was found: hljod.nvim cannot tell that a
# problem it does not check would have stopped them.
LATE = {
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_orphan_part_note",
    "corrections_unknown_speaker",
}
# What hljod.nvim does not decide: an edit hljod refuses with a text no rule matches.
UNCHECKED = {"not checked"}
# The hljod version the rules are mirrored from; an older one refuses the lines below a segment without text.
HLJOD_VERSION = "krissen/hljod@9fd4e64"
NOTES_PREFIX = "noter i den befintliga korrigeringsfilen kan inte föras över: "
NOTES_SUFFIX = " (ta bort dem ur filen eller återställ texten de hör till)"


def classify(text):
    """The problems one refusal text stands for: [(rule, line or None)].

    A text no rule matches is "not checked".
    """
    rules = [rule for fragment, rule in HLJOD_RULES if fragment in text + ";"]
    rules += [rule for pattern, rule in HLJOD_PATTERNS if pattern.search(text)]
    lines = [int(n) for n in re.findall(r"rad (\d+):", text)]
    if not rules:
        return [("not checked", lines[0] if lines else None)]
    out = []
    for rule in rules:
        if rule in NO_LINE:
            out.append((rule, None))
        else:
            out.extend((rule, n) for n in lines or [None])
    return out


def hljod_verdict(t2p, json_path, proof_text, corrections):
    """(problems, message, inserts): every problem hljod lists, as (rule, line)."""
    segments = t2p.load_segments_from_json(str(json_path))
    try:
        existing = t2p.normalize_corrections(corrections) if corrections else None
        data, _ = t2p.corrections_from_proof(segments, proof_text.split("\n"), existing)
    except t2p.CorrectionsError as exc:
        message = str(exc)
        texts = list(exc.problems) or [message]
        if message.startswith(NOTES_PREFIX):
            # One refusal for every note that cannot be carried over: one problem each.
            texts = message.removeprefix(NOTES_PREFIX).removesuffix(NOTES_SUFFIX).split("; ")
        problems = [item for text in texts for item in classify(text)]
        return problems, message, 0
    return [], "", len(data.get("insert", []))


def agreement(hljod, plugin):
    """Why the two lists of problems disagree, or an empty list.

    Every problem hljod lists and hljod.nvim checks must be warned about, with the
    same line; every warning must be a problem hljod lists. Two things are allowed: after
    a refusal hljod stops at alone (STOPS) hljod.nvim reports more, and when hljod lists a
    problem hljod.nvim does not check, the problems that hljod.nvim finds only because that
    one did not stop it may be extra: the later checks of the same row, and the LATE ones.
    """
    mine = {
        (rule, None if rule in NO_LINE else lnum) for rule, lnum in hljod if rule != "not checked"
    }
    theirs = {(p["rule"], None if p["rule"] in NO_LINE else p.get("lnum")) for p in plugin}
    unchecked = any(rule == "not checked" for rule, _ in hljod)
    unchecked_rows = {lnum for rule, lnum in hljod if rule == "not checked"}
    stopped = any(rule in STOPS for rule, _ in hljod)
    why = []
    for key in sorted(mine, key=str):
        if key not in theirs:
            why.append(f"hljod.nvim misses {key}")
    if not stopped:
        for key in sorted(theirs, key=str):
            if key not in mine and not (
                (unchecked and key[0] in LATE) or (key[1] is not None and key[1] in unchecked_rows)
            ):
                why.append(f"hljod.nvim warns about {key}, hljod does not list it")
    return why


def run_lua(script, checkout, *args, timeout=120):
    """(stdout, what the checkout lacks) of this checkout's `script`, run with the Lua modules of
    `checkout` (see scripts/harness.lua). stdout is None when that Lua is too old for the script."""
    run = subprocess.run(
        ["nvim", "--headless", "--noplugin", "-u", "NONE", "-l", str(ROOT / "scripts" / script), *map(str, args)],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
        env={**os.environ, "HLJOD_CHECKOUT": str(Path(checkout).resolve())},
    )
    lacks = re.findall(r"^lacks: (\S+)", run.stderr, re.M)
    if run.returncode == 3 and lacks:
        return None, lacks
    if run.returncode != 0:
        sys.exit(f"nvim failed ({run.returncode}): {run.stderr.strip()}")
    return run.stdout, lacks


def skipped(what, checkout, lacks):
    print(f"SKIPPED      {what}: {checkout} has no {', '.join(lacks)}")


def nvim_verdicts(manifest, checkout):
    """The save problems per case name, of the hljod.nvim in `checkout`."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "manifest.json"
        path.write_text(json.dumps(manifest))
        out, lacks = run_lua("proof_verdict.lua", checkout, path)
    if out is None:
        sys.exit(f"nothing to compare: {checkout} has no {', '.join(lacks)}")
    return json.loads(out)


def nvim_readings(manifest, checkout):
    """The parts the reader in `checkout` makes of the lines, per case name (see proof_verdict.lua),
    or None, which is said, when it is too old to be asked."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "manifest.json"
        path.write_text(json.dumps(manifest))
        out, lacks = run_lua("proof_verdict.lua", checkout, path, "reading")
    if out is None:
        skipped("how the lines are read", checkout, lacks)
        return None
    return json.loads(out)


def misread(t2p, json_path, proof_text, corrections, parts):
    """The first part that hljod.nvim's reader takes another way than hljod does, as
    (hljod's, hljod.nvim's), or None. A part is [line number, label, text]. A file with a line that
    hljod cannot read has no reading to compare; that the same lines are reported is compared."""
    known = {seg["speaker"] for seg in t2p.load_segments_from_json(str(json_path))}
    known |= set((corrections or {}).get("speakers") or {})
    segments, problems = t2p._scan_proof_lines(proof_text.split("\n"), known)
    if problems:
        return None
    # A line without a label has the speaker above it, in both.
    want = [[part["lnum"], part["speaker"], part["text"].strip()] for seg in segments for part in seg["parts"]]
    for hljod, plugin in itertools.zip_longest(want, parts):
        if hljod != plugin:
            return hljod, plugin
    return None


def plugin_proof_lines(datas):
    """The proofreading lines hljod.nvim writes from each transcript (a list of dicts)."""
    with tempfile.TemporaryDirectory() as tmp:
        manifest = []
        for number, data in enumerate(datas):
            path = Path(tmp) / f"{number}.json"
            path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
            manifest.append({"name": str(number), "json": str(path)})
        path = Path(tmp) / "manifest.json"
        path.write_text(json.dumps(manifest))
        # Always this checkout's: what --checkout judges must not depend on what it writes.
        out = json.loads(run_lua("proof_lines.lua", ROOT, path)[0])
    return [out[str(number)] for number in range(len(datas))]


def synthetic_json(last=5.04):
    """Three segments. The last two start within 0.1 s of each other, so that a key needs two decimals;
    with `last` = 5.0 they start at the same time, and no key names one of them."""
    return {
        "segments": [
            {"start": 0.0, "end": 4.0, "text": "Hej alla.", "speaker": "SPEAKER_00"},
            {"start": 5.0, "end": 5.03, "text": "Ja visst.", "speaker": "SPEAKER_01"},
            {
                "start": last,
                "end": 9.0,
                "text": "Det stämmer.",
                "speaker": "SPEAKER_01",
            },
        ]
    }


def machine(*segments, words=True):
    """A machine transcript from (start, text[, speaker]) tuples, with word timestamps."""
    out = []
    for start, text, *speaker in segments:
        seg = {
            "start": start,
            "end": start + 1.0,
            "text": text,
            "speaker": speaker[0] if speaker else "SPEAKER_00",
        }
        if words:
            seg["words"] = [{"word": word} for word in text.split()]
        out.append(seg)
    return {"segments": out}


def reply_cases():
    """Cases for new replies (hljod#21): (name, lines, machine json, corrections, expected).

    A name with [reply] marks a file hljod accepts with at least one new reply; any other
    accepted file must have none.
    """
    two = machine((0.0, "Hej alla."), (5.0, "Vad sa du?"))
    close = machine((0.0, "Hej alla."), (5.0, "Ja visst.", "SPEAKER_01"), (5.04, "Det stämmer.", "SPEAKER_01"))
    hej = "[00:00.00] SPEAKER_00: Hej alla."
    vad = "[00:05.00] SPEAKER_00: Vad sa du?"
    note = {"after": "00:00", "untimed": True, "speaker": "SPEAKER_01", "text": "Mm.", "note": "avlyssnat"}
    return [
        ("new reply after a row [reply]", [hej, "SPEAKER_01: Mm.", vad], two, None, set()),
        # What the new-reply key (`o`) leaves: a label and a typed reply below a line, in the
        # middle of the file, at its end, and of more than one sentence.
        # A named speaker that only the transcript or only corrections.json knows (the label the
        # key suggests then), written as a reply: hljod reads it as that speaker's.
        (
            "new reply of a named speaker that only the transcript has [reply]",
            [hej, "Eva: Mm.", "[00:05.00] Vad sa du?"],
            machine((0.0, "Hej alla."), (5.0, "Vad sa du?", "Eva")),
            None,
            set(),
        ),
        (
            "new reply of a named speaker that only corrections.json has [reply]",
            [hej, "Eva: Mm.", vad],
            two,
            {"speakers": {"Eva": "Eva"}},
            set(),
        ),
        # A name nobody knows, typed over the suggestion: no new reply, the line is text of the
        # speaker above (what the notice at the end of insert mode says; the advised variant is
        # the case above, with the name in `speakers`).
        (
            "a reply of a name nobody knows is text of the speaker above",
            [hej, "Eva: Mm.", vad],
            two,
            None,
            set(),
        ),
        (
            "a reply whose colon is missing",
            [hej, "SPEAKER_01 Mm.", vad],
            two,
            None,
            {"damaged_label"},
        ),
        ("new reply after the last row [reply]", [hej, vad, "SPEAKER_01: Mm."], two, None, set()),
        (
            "new reply of two sentences after a row [reply]",
            [hej, "SPEAKER_01: Ja visst. Det stämmer.", vad],
            two,
            None,
            set(),
        ),
        (
            "a name for a label nobody has is refused",
            [hej],
            machine((0.0, "Hej alla.")),
            {"speakers": {"SPEAKER_00": "Anna", "SPEAKER_02": "Eva"}},
            {"corrections_unknown_speaker"},
        ),
        (
            "advice: the name removed from speakers",
            [hej],
            machine((0.0, "Hej alla.")),
            {"speakers": {"SPEAKER_00": "Anna"}},
            set(),
        ),
        (
            "advice: a reply with the label restored [reply]",
            [hej, "SPEAKER_02: Mm."],
            machine((0.0, "Hej alla.")),
            {"speakers": {"SPEAKER_00": "Anna", "SPEAKER_02": "Eva"}},
            set(),
        ),
        (
            "a speaker change to the named label counts as having it",
            ["[00:00.00] SPEAKER_00: Hej.", "SPEAKER_02: Alla."],
            machine((0.0, "Hej. Alla.")),
            {"speakers": {"SPEAKER_02": "Eva"}},
            set(),
        ),
        (
            "a timestamped line with the named label counts as having it",
            ["[00:00.00] SPEAKER_02: Hej alla."],
            machine((0.0, "Hej alla.")),
            {"speakers": {"SPEAKER_02": "Eva"}},
            set(),
        ),
        (
            "the label of a segment merged away is not left by the file",
            ["[00:00.00] SPEAKER_00: Hej alla. Ja visst."],
            machine((0.0, "Hej alla."), (5.0, "Ja visst.", "SPEAKER_01")),
            {"speakers": {"SPEAKER_01": "Bo"}},
            set(),
        ),
        (
            "a name for a label nobody has waits for the problems of the file",
            ["[00:00.00] SPEAKER_00: Hej alla.", "[00:09.00] SPEAKER_00: Okej."],
            machine((0.0, "Hej alla.")),
            {"speakers": {"SPEAKER_02": "Eva"}},
            {"unmatched_timestamp"},
        ),
        (
            "a no-break space after a label: the line is a reply [reply]",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", "SPEAKER_00:\u00a0Mm."],
            machine((0.0, "Hej alla. Vad sa du?")),
            None,
            set(),
        ),
        (
            "a no-break space after a label: the note of an untimed insert is carried [reply]",
            [hej, "SPEAKER_01:\u00a0Mm."],
            machine((0.0, "Hej alla.")),
            {"insert": [note]},
            set(),
        ),
        (
            "a no-break space after a label: a cut sentence and a speaker change are accepted",
            ["[00:00.00] SPEAKER_00: Vi ses", "SPEAKER_01:\u00a0Mm."],
            machine((0.0, "Vi ses sen igen")),
            None,
            set(),
        ),
        (
            "an ideographic space after a timestamp and a label, an em space inside the text [reply]",
            ["[00:00.00]\u3000SPEAKER_00:\u3000Hej\u2003alla.", "SPEAKER_01:\u2009Mm."],
            machine((0.0, "Hej alla.")),
            None,
            set(),
        ),
        (
            "a control space (FS) after a label is a space to Python [reply]",
            [hej, "SPEAKER_01:\x1fMm."],
            machine((0.0, "Hej alla.")),
            None,
            set(),
        ),
        (
            "a no-break space after the last colon is an empty label, not a reply",
            [hej, "SPEAKER_01:\u00a0"],
            machine((0.0, "Hej alla.")),
            None,
            {"empty_label"},
        ),
        (
            "new reply without a timestamp or a sentence end above it [reply]",
            ["[00:00.00] SPEAKER_00: Det är nog så, men jag vet inte", "SPEAKER_01: Okej."],
            machine((0.0, "Det är nog så, men jag vet inte")),
            None,
            set(),
        ),
        (
            "a repeated last word that was cut down: a speaker change, no new reply",
            ["[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det det")),
            None,
            set(),
        ),
        (
            "a last word that was cut away: a speaker change",
            ["[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det men")),
            None,
            set(),
        ),
        (
            "the cut word left in above a reply [reply]",
            ["[00:00.00] SPEAKER_00: Jag tror det men", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det men")),
            None,
            set(),
        ),
        (
            "several words cut near the end: a speaker change",
            ["[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja."],
            machine((0.0, "Vi sågs sen igår på torget.")),
            None,
            set(),
        ),
        (
            "the cut words left in above a reply [reply]",
            ["[00:00.00] SPEAKER_00: Vi sågs sen igår på torget.", "SPEAKER_01: Ja."],
            machine((0.0, "Vi sågs sen igår på torget.")),
            None,
            set(),
        ),
        (
            "words taken away above and said again below: a new reply [reply]",
            ["[00:00.00] SPEAKER_00: Det är bra", "SPEAKER_01: Ja nej."],
            machine((0.0, "Ja nej. Det är bra")),
            None,
            set(),
        ),
        (
            "the moved words left in above a reply [reply]",
            ["[00:00.00] SPEAKER_00: Ja nej. Det är bra", "SPEAKER_01: Ja nej."],
            machine((0.0, "Ja nej. Det är bra")),
            None,
            set(),
        ),
        (
            "the row above a line that matched nothing is not judged",
            [
                "[00:00.00] SPEAKER_00: Hej",
                "SPEAKER_01: Mm",
                "[00:05.00] SPEAKER_00: Vad sa",
                "SPEAKER_01: du?",
                "[00:09.50] SPEAKER_00: Okej.",
            ],
            machine((0.0, "Hej alla."), (5.0, "Vad sa du?"), (9.0, "Okej.")),
            None,
            {"unmatched_timestamp"},
        ),
        (
            "a reply in the middle of a row (a missed reply inside the segment)",
            [hej, "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?"],
            machine((0.0, "Hej alla. Vad sa du?")),
            None,
            set(),
        ),
        (
            "a rewritten sentence with a reply below it, no word timestamps [reply]",
            ["[00:00.00] SPEAKER_00: A b x y.", "SPEAKER_01: Mm."],
            machine((0.0, "A b. C d."), words=False),
            None,
            set(),
        ),
        (
            "a rewritten sentence with a reply below it [reply]",
            ["[00:00.00] SPEAKER_00: A b x y.", "SPEAKER_01: Mm."],
            machine((0.0, "A b. C d.")),
            None,
            set(),
        ),
        (
            "a sentence rewritten away from the reply is a reply [reply]",
            ["[00:00.00] SPEAKER_00: A b c d.", "SPEAKER_01: Mm."],
            machine((0.0, "A b. C d.")),
            None,
            set(),
        ),
        (
            "several replies in a row [reply]",
            [hej, "SPEAKER_01: Mm.", "SPEAKER_00: Ja.", "SPEAKER_01: Okej.", vad],
            two,
            None,
            set(),
        ),
        (
            "a reply after a segment that was merged into the row [reply]",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm."],
            two,
            None,
            set(),
        ),
        (
            "a reply after a rewritten text [reply]",
            ["[00:00.00] SPEAKER_00: Hejsan alla.", "SPEAKER_01: Mm.", vad],
            two,
            None,
            set(),
        ),
        (
            "a reply after the first of two close segments [reply]",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst.",
                "SPEAKER_00: Mm.",
                "[00:05.04] SPEAKER_01: Det stämmer.",
            ],
            close,
            None,
            set(),
        ),
        (
            "a reply needs a key for the segment above it",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst.",
                "SPEAKER_00: Mm.",
                "[00:05.00] SPEAKER_01: Det stämmer.",
            ],
            synthetic_json(5.0),
            None,
            {"ambiguous_key"},
        ),
        (
            "a reply after a merged row of two close segments [reply]",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst. Det stämmer.",
                "SPEAKER_00: Mm.",
            ],
            close,
            None,
            set(),
        ),
        (
            "a reply after a merged row of two segments at the same time",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst. Det stämmer.",
                "SPEAKER_00: Mm.",
            ],
            synthetic_json(5.0),
            None,
            {"segments_start_together"},
        ),
        (
            "advice: the reply removed",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst.",
                "[00:05.04] SPEAKER_01: Det stämmer.",
            ],
            close,
            None,
            set(),
        ),
        (
            "Swedish capitals and ß fold as casefold does",
            ["[00:00.00] SPEAKER_00: ÅSA vet Straße", "SPEAKER_01: Mm."],
            machine((0.0, "åsa vet Straße Straße")),
            None,
            set(),
        ),
        (
            "ß folds to ss, so STRASSE is the repeated word",
            ["[00:00.00] SPEAKER_00: Vi vet STRASSE", "SPEAKER_01: Mm."],
            machine((0.0, "Vi vet Straße Straße")),
            None,
            set(),
        ),
        (
            "decomposed å loses its ring in \\w, so it is another word",
            ["[00:00.00] SPEAKER_00: Vi vet A\u030asa", "SPEAKER_01: Mm."],
            machine((0.0, "Vi vet Åsa Åsa")),
            None,
            set(),
        ),
        (
            "punctuation and underscore: x_y is a word, dashes and quotes are not",
            ["[00:00.00] SPEAKER_00: \u201cx_y\u201d \u2013 x_y", "SPEAKER_01: Mm."],
            machine((0.0, "x_y \u2013 x_y x_y")),
            None,
            set(),
        ),
        (
            "several problems in one file are all listed",
            [
                "[00:00.00] Anna: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst. Och så vidare",
                "SPEAKER_00: Mm.",
                "[00:09.00] SPEAKER_00: Vad sa du",
                "SPEAKER_01: Nej.",
                "[00:12.00] SPEAKER_00: Okej.",
                "[00:30.00] SPEAKER_00: Tid utan segment.",
            ],
            machine(
                (0.0, "Hej alla."),
                (5.0, "Ja visst. Och så vidare", "SPEAKER_01"),
                (9.0, "Vad sa du? Nej. Vad", "SPEAKER_00"),
                (12.0, "Okej."),
            ),
            None,
            {"unknown_label", "unmatched_timestamp"},
        ),
        (
            "the file starts with a line that cannot be read: nothing else is judged",
            ["[00:00,00] SPEAKER_00: Hej alla.", "[00:05.00] SPEAKER_00: Vad sa", "SPEAKER_01: du?"],
            two,
            None,
            {"malformed_timestamp"},
        ),
        (
            "a first line with an unknown label is a segment: the other rows are judged",
            ["[00:00.00] Anna: Hej alla.", "[00:05.00] SPEAKER_00: Vad sa", "SPEAKER_01: du?"],
            two,
            None,
            {"unknown_label"},
        ),
        (
            "a row with a line that cannot be read is not judged, the others are",
            [
                "[00:00.00] SPEAKER_00: Hej alla. [00:01.00] igen",
                "[00:05.00] SPEAKER_00: Vad sa",
                "SPEAKER_01: du?",
            ],
            two,
            None,
            {"inline_timestamp"},
        ),
        (
            "an untimed insert of corrections.json is replaced by the file [reply]",
            [hej, "SPEAKER_01: Mm.", vad],
            two,
            {"insert": [note]},
            set(),
        ),
        (
            "an untimed insert of corrections.json is replaced by the file, with no reply",
            [hej, vad],
            two,
            {"insert": [{**note, "note": None}] and [{k: v for k, v in note.items() if k != "note"}]},
            set(),
        ),
        (
            "a note on an untimed insert whose reply is gone",
            [hej, vad],
            two,
            {"insert": [note]},
            {"corrections_orphan_insert_note"},
        ),
        (
            "advice: the note removed",
            [hej, vad],
            two,
            {"insert": [{k: v for k, v in note.items() if k != "note"}]},
            set(),
        ),
        (
            "advice: the reply put back [reply]",
            [hej, "SPEAKER_01: Mm.", vad],
            two,
            {"insert": [note]},
            set(),
        ),
        (
            "a note on an untimed insert after a segment that has another reply",
            [hej, "SPEAKER_01: Okej.", vad],
            two,
            {"insert": [note]},
            {"corrections_orphan_insert_note"},
        ),
        (
            "an insert with times is refused",
            [hej, vad],
            two,
            {"insert": [{"after": "00:00", "start": 1.0, "end": 2.0, "speaker": "SPEAKER_00", "text": "Hm."}]},
            {"corrections_global_insert"},
        ),
    ]


def word_part_cases():
    """Cases for speaker changes anywhere between words (hljod#25), a first line with a label and
    no text, merges across a segment without start time (hljod#26), existing `parts` rules and
    their notes, and the shifted match (hljod#18): (name, lines, machine json, corrections,
    expected rules)."""
    data = machine((0.0, "Hej alla. Vad sa du?"), (5.0, "Okej då."))
    hej = "[00:00.00] SPEAKER_00: Hej alla."
    okej = "[00:05.00] SPEAKER_00: Okej då."
    parts = {
        "speaker": "SPEAKER_00",
        "words": [0, 2],
        "text": "Hej alla.",
    }
    reply = {"speaker": "SPEAKER_01", "words": [2, 2], "text": "Mm."}
    rest = {"speaker": "SPEAKER_00", "words": [2, 5], "text": "Vad sa du?"}
    rule = {"segments": {"00:00": {"parts": [parts, reply, rest]}}}
    noted = {"segments": {"00:00": {"parts": [parts, {**reply, "note": "hörs knappt"}, rest]}}}
    startless = {
        "segments": [
            {"start": 0.0, "end": 1.0, "text": "Hej.", "speaker": "SPEAKER_00"},
            {"start": None, "end": 9.0, "text": "Ja.", "speaker": "SPEAKER_00"},
            {"start": 5.0, "end": 6.0, "text": "Nej.", "speaker": "SPEAKER_00"},
        ]
    }
    return [
        (
            "a speaker change in the middle of a sentence",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad", "SPEAKER_01: sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "the words one by one with alternating speakers",
            [
                "[00:00.00] SPEAKER_00: Hej",
                "SPEAKER_01: alla.",
                "SPEAKER_00: Vad",
                "SPEAKER_01: sa",
                "SPEAKER_00: du?",
                okej,
            ],
            data,
            None,
            set(),
        ),
        (
            "a change back to the speaker of the segment",
            ["[00:00.00] SPEAKER_00: Hej", "SPEAKER_01: alla. Vad", "SPEAKER_00: sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "a missed reply in the middle of a sentence",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad", "SPEAKER_01: Mm.", "SPEAKER_00: sa du?", okej],
            data,
            None,
            set(),
        ),
        # What the interjection key (`i`) leaves: a reply in the middle of a turn, the same speaker
        # on both sides, between sentences and inside one, with the label of the moved text written
        # out whether the segment has a label or not, and with the number of the reply changed.
        # What the switch key (`p`) leaves on a timestamped line: the label of the segment changed.
        (
            "a changed label on a segment (the switch key)",
            ["[00:00.00] SPEAKER_01: Hej alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "a label written on a segment that had none (the switch key)",
            ["[00:00.00] SPEAKER_01: Hej alla. Vad sa du?", "[00:05.00] SPEAKER_01: Okej då."],
            data,
            None,
            set(),
        ),
        (
            "an interjection between two sentences, the same speaker on both sides",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an interjection inside a sentence, the same speaker on both sides",
            ["[00:00.00] SPEAKER_00: Hej", "SPEAKER_01: Mm.", "SPEAKER_00: alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an interjection in a segment without a label, the speaker written on the moved text",
            ["[00:00.00] Hej", "SPEAKER_01: Mm.", "SPEAKER_00: alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an interjection with the number of the reply changed",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_07: Mm.", "SPEAKER_00: Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an interjection of a named speaker, who only the transcript has",
            ["[00:00.00] SPEAKER_00: Hej alla.", "Eva: Mm.", "SPEAKER_00: Vad sa du?", okej],
            machine((0.0, "Hej alla. Vad sa du?"), (5.0, "Okej då.", "Eva")),
            None,
            set(),
        ),
        (
            "two interjections in one turn",
            ["[00:00.00] SPEAKER_00: Hej", "SPEAKER_01: Mm.", "SPEAKER_00: alla.", "SPEAKER_01: Ja.", "SPEAKER_00: Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an interjection left empty",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01:", "SPEAKER_00: Vad sa du?", okej],
            data,
            None,
            {"empty_label"},
        ),
        (
            "a missed reply between two speaker changes",
            [hej, "SPEAKER_01: Vad", "SPEAKER_02: Mm.", "SPEAKER_01: sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "a speaker change in a rewritten sentence",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa ni?", okej],
            data,
            None,
            set(),
        ),
        (
            "all the words moved to the next speaker (a first line with a label and no text)",
            ["[00:00.00] SPEAKER_00:", "SPEAKER_01: Hej alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "the same with a space after the label",
            ["[00:00.00] SPEAKER_00: ", "SPEAKER_01: Hej alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "a first line with a label and no text, then a name nobody knows: text of that line",
            ["[00:00.00] SPEAKER_00:", "Anna: Hej alla. Vad sa du?", okej],
            data,
            None,
            set(),
        ),
        (
            "an empty label on a line of its own in the middle of a row",
            [hej, "SPEAKER_01:", "SPEAKER_00: Vad sa du?", okej],
            data,
            None,
            {"empty_label"},
        ),
        (
            "a label that only an empty first line has is no speaker of the file",
            ["[00:00.00] SPEAKER_02:", "SPEAKER_01: Hej alla. Vad sa du?", okej],
            data,
            {"speakers": {"SPEAKER_02": "Eva"}},
            {"corrections_unknown_speaker"},
        ),
        (
            "a label that a spoken part has is a speaker of the file",
            ["[00:00.00] SPEAKER_02: Hej alla.", "SPEAKER_01: Vad sa du?", okej],
            data,
            {"speakers": {"SPEAKER_02": "Eva"}},
            set(),
        ),
        (
            "a segment without start time is merged into the segment above it",
            ["[00:00.00] SPEAKER_00: Hej. Ja.", "[00:05.00] SPEAKER_00: Nej."],
            startless,
            None,
            set(),
        ),
        (
            "a segment without start time merged by hand is refused (hljod#26)",
            ["[00:00.00] SPEAKER_00: Hej. Ja.", "[00:05.00] SPEAKER_00: Nej."],
            startless,
            {"segments": {"00:09": {"merge": "previous"}}},
            {"corrections_merge_without_start"},
        ),
        (
            "a segment with start time merged by hand is accepted",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du? Okej då."],
            data,
            {"segments": {"00:05": {"merge": "previous"}}},
            set(),
        ),
        (
            "an existing parts rule that still holds",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", okej],
            data,
            rule,
            set(),
        ),
        (
            "an existing parts rule whose words are not the segment's",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", okej],
            machine((0.0, "Hej alla. Vad sa ni då?"), (5.0, "Okej då.")),
            rule,
            {"corrections_stale_parts"},
        ),
        (
            "an existing parts rule that is not valid",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", okej],
            data,
            {"segments": {"00:00": {"parts": [{"speaker": "SPEAKER_00", "words": [0, 2]}]}}},
            {"corrections_invalid_parts"},
        ),
        (
            "the note of a missed reply is carried",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", okej],
            data,
            noted,
            set(),
        ),
        (
            "the note of a missed reply is lost when the reply is gone",
            [hej + " Vad sa du?", okej],
            data,
            noted,
            {"corrections_orphan_insert_note"},
        ),
        (
            "the note of a missed reply is lost when its words are changed",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Jaså.", "SPEAKER_00: Vad sa du?", okej],
            data,
            noted,
            {"corrections_orphan_insert_note"},
        ),
        (
            "the note of a part is carried",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", okej],
            data,
            {
                "segments": {
                    "00:00": {
                        "parts": [
                            parts,
                            {"speaker": "SPEAKER_01", "words": [2, 5], "text": "Vad sa du?", "note": "n"},
                        ]
                    }
                }
            },
            set(),
        ),
        (
            "a shifted file whose first time meets another segment is refused (hljod#18)",
            ["[00:00.00] SPEAKER_00: Hej.", "[00:05.00] SPEAKER_00: Ja. Hmm."],
            machine((100.0, "Hej."), (105.0, "Ja."), (0.0, "Hmm.")),
            None,
            {"leading_segment_missing", "unmatched_timestamp"},
        ),
    ]


def mark_cases():
    """Cases for the transcription marks (hljod#43): (name, lines, machine json, corrections,
    expected rules). They are those of hljod's tests/test_transcription_marks.py that go through
    --proof, and one for each rule the marks take part in."""
    cases = []

    def case(name, lines, data, corrections=None, expected=(), reply=False):
        cases.append((f"marks: {name}" + (" [reply]" if reply else ""), lines, data, corrections, set(expected)))

    last = "[00:10.00] SPEAKER_00: Och sedan for vi hem."
    two = machine((0.0, "Det var så bra."), (5.0, "Ja."))
    for mark in ["*så*", "(så)", "\u2191så\u2191", "\u2193så\u2193", "så..", "så .....", "så (2s)", "så (2,5 s)", "så=", "så [skrattar]", "<skrattar högt> så", "så ( )", "[ohörbart]", "(OHÖRBART)"]:
        case(f"{mark} is accepted", [f"[00:00.00] SPEAKER_00: Det var {mark} bra.", "[00:05.00] SPEAKER_00: Ja."], two)
    for text in ["**så** bra", "***så*** bra", "så ** bra", "så** bra"]:
        lines = [f"[00:00.00] SPEAKER_00: Det var {text}", "", "[00:05.00] SPEAKER_00: Ja.", f"Jo, {text}"]
        case(f"{text} is refused, on both lines", lines, two, None, {"strong_emphasis"})
    joined = "[00:00.00] SPEAKER_00: Det **var** så bra. "
    case("** after a timestamp in the line: one problem", [joined + "[00:05.00] Ja."], two, None, {"inline_timestamp"})
    case("** after a label in the line: one problem", [joined + "SPEAKER_00: Ja."], two, None, {"inline_label"})
    case("** after an unknown label: one problem", ["[00:00.00] Bo: Det **var** så bra.", "[00:05.00] SPEAKER_00: Ja."], two, None, {"unknown_label"})
    case("** in a line of another speaker", ["[00:00.00] SPEAKER_00: Det var så bra.", "SPEAKER_01: **Mm**", "[00:05.00] SPEAKER_00: Ja."], two, None, {"strong_emphasis"})
    case("** in the machine's own text", ["[00:00.00] SPEAKER_00: Det ** var."], machine((0.0, "Det ** var.")), None, {"strong_emphasis"})

    day = machine((0.0, "Det var en bra dag tycker jag."))
    for sound in ["[skrattar]", "<skrattar högt>", "(2 s)", "(2s)", "..", "="]:
        lines = ["[00:00.00] SPEAKER_00: Det var en bra dag", f"SPEAKER_01: {sound}", "SPEAKER_00: tycker jag."]
        case(f"a reply that is only {sound}", lines, day)
        case(f"a reply after the row that is only {sound}", ["[00:00.00] SPEAKER_00: Det var en bra dag tycker jag.", f"SPEAKER_01: {sound}"], day, reply=True)
    for reply in ["( )", "(mm)", "[ohörbart]"]:
        lines = ["[00:00.00] SPEAKER_00: Det var en bra dag.", f"SPEAKER_01: {reply}", "SPEAKER_00: Tycker jag."]
        case(f"{reply} keeps the machine's word", lines, machine((0.0, "Det var en bra dag. Mm. Tycker jag.")))
    # The place of the change decides whether the last run has machine words, so whether it is a
    # reply after the row and the segment needs a key.
    for first in ["mm.", "*mm*.", "(mm.)", "mm..", "\u2191mm.\u2191", "mm.=", "mm=", "mm (2s)", "mm ..=", "mm. [skrattar]", "<skrattar> mm."]:
        lines = [f"[00:00.00] SPEAKER_00: {first}", "SPEAKER_01: Mm for sen.", "SPEAKER_00: en så huset"]
        case(f"{first} does not move a change of speaker", lines, machine((0.0, "mm. for sen. en så huset")))
    lines = ["[00:00.00] SPEAKER_00: Vi for dit", "SPEAKER_01: ... ja", "SPEAKER_00: och sen hem"]
    case("the machine's dots stay words", lines, machine((0.0, "Vi for dit ... ja och sen hem")))
    case("the machine's dots are the words of the last speaker", ["[00:00.00] SPEAKER_00: Vi for dit", "SPEAKER_01: ..."], machine((0.0, "Vi for dit ...")))
    case("the machine's sound is the word of the last speaker", ["[00:00.00] SPEAKER_00: Vi for dit", "SPEAKER_01: [Musik]"], machine((0.0, "Vi for dit [Musik]")))

    kyrka = "[00:00.00] SPEAKER_00: Det var en gammal kyrka."
    church = machine((0.0, "Det var en gammal kyrka."), (5.0, "Ja."), (10.0, "Och sedan for vi hem."))
    for word in ["Ja.", "*Ja.*", "*Ja*.", "\u2191Ja.\u2191", "(Ja.)", "Ja..", "Ja= och", "[skrattar] *Ja*... (2s)"]:
        case(f"a removed timestamp is known by {word}", [f"{kyrka} {word}", last], church)
    for word in ["[skrattar] *nej*", "ja", "Ja!", "(2s)", "*Jaså.*", "ja,", "*ja*"]:
        case(f"a deleted line is refused with {word}", [f"{kyrka} {word}", last], church, None, {"merged_segment_without_words"})
    for text in ["Nja...", "(Ja)", "*Ja*", "Jaha..", "Nej... Ja...", "x=", "[Musik]", "så...att", "..."]:
        data = machine((0.0, "Det var en gammal kyrka."), (5.0, text), (10.0, "Och sedan for vi hem."))
        case(f"the machine's {text} joined unchanged", [f"{kyrka} {text}", last], data)
        case(f"the machine's {text} joined as another speaker's", [kyrka, f"SPEAKER_01: {text}", last], data)
        case(f"the machine's {text} deleted", [kyrka, last], data, None, {"merged_segment_without_words"})
    for above, below in [("Han sa (det", "var)"), ("Han sa *det", "var*"), ("Det var [hans", "bror]"), ("Ja <så", "x>")]:
        data = machine((0.0, above), (5.0, below), (10.0, "Och sedan for vi hem."))
        case(f"a pair across two segments, {above} {below}", [f"[00:00.00] SPEAKER_00: {above} {below}", last], data)
    for deleted in ["hem.", "ja hem", "hem"]:
        for word in ["hem..", "hem=", "hem (2s)", "*hem*="]:
            data = machine((0.0, "Vi for hem,"), (5.0, deleted), (10.0, "Och sedan sov vi."))
            lines = [f"[00:00.00] SPEAKER_00: Vi for {word}", "[00:10.00] SPEAKER_00: Och sedan sov vi."]
            case(f"{word} does not stand for a deleted {deleted}", lines, data, None, {"merged_segment_without_words"})

    def noted_part(text):
        heard = {"speaker": "SPEAKER_00", "words": [0, 4], "text": "Det var en bra"}
        return {"segments": {"00:00": {"parts": [heard, {"speaker": "SPEAKER_01", "words": [4, 7], "text": text, "note": "n", **({} if text == "dag tycker jag." else {"old": "dag tycker jag."})}]}}}

    insert = {"insert": [{"after": "00:00", "untimed": True, "speaker": "SPEAKER_01", "text": "Mm", "note": "n"}]}
    # A Unicode space in the machine's "(2,5 s)": not the sign that the file has, so a reply of its own.
    pause = {"insert": [{"after": "00:00", "untimed": True, "speaker": "SPEAKER_01", "text": "(2,5 s)", "note": "i"}]}
    lines = ["[00:00.00] SPEAKER_00: Hej x", "SPEAKER_01: (2,5 s)"]
    for space, char in SPACES:
        case(f"a pause that the machine wrote, {space}", lines, machine((0.0, f"Hej x (2,5{char}s)")), pause, reply=True)
    whole = "[00:00.00] SPEAKER_00: Det var en bra dag tycker jag."
    for marked in ["*{}*", "\u2191{}\u2191", "({})", "{}="]:
        lines = ["[00:00.00] SPEAKER_00: Det var en bra", "SPEAKER_01: " + marked.format("dag") + " tycker jag."]
        case(f"{marked} on a word of a noted part", lines, day, noted_part("dag tycker jag."))
        case(f"{marked} on a noted reply", [whole, "SPEAKER_01: " + marked.format("Mm")], day, insert, reply=True)
        case(f"{marked} taken away from a noted part", ["[00:00.00] SPEAKER_00: Det var en bra", "SPEAKER_01: dag tycker jag."], day, noted_part(marked.format("dag") + " tycker jag."))
    case("a sound added to a noted reply: the text is another", [whole, "SPEAKER_01: [skrattar] Mm"], day, insert, {"corrections_orphan_insert_note"})
    case("a noted part with a word changed under its mark", ["[00:00.00] SPEAKER_00: Det var en bra", "SPEAKER_01: *kväll* tycker jag."], day, noted_part("dag tycker jag."), {"corrections_orphan_part_note"})
    return cases


# A space of each kind that Python splits a text at and a mark's own pattern may not take.
# What may stand in brackets: what it is called, the text, whether "[...]" is a comment with it, and
# whether a line that begins with it in "[...]" is a damaged timestamp.
BRACKETED = [
    ("a colon", "syftar på: rektorn", True, False),
    ("a colon last", "trevande:", True, False),
    ("a digit first", "2 personer skrattar", True, False),
    ("a digit first and a colon", "2 personer: ja", True, False),
    ("a quotation mark first", "“rektorn” är hunden", True, False),
    ("only digits", "12", False, True),
    ("only digits and o, O, l, I", "1oO lI", True, True),
    ("a time with letters for digits", "0o:l1.OO", True, True),
    ("only o, O, l, I", "oO lI", True, False),
    ("one letter", "a", True, False),
    ("a digit and one letter", "1 a", True, True),
    ("a time first", "12:30 sa rektorn", True, True),
    ("a label", "enligt SPEAKER_01: rektorn", True, False),
]


DAMAGED = [
    *["SPEAKER_:", "SPEAKER:", "SPEAKER_1 :", "SPEAKER 01:", "SPEAKER-01:", "SPEAKER01:", "SPEAKER_O1:", "SPEAKER_0l:"],
    *["SPEAKR_01:", "EAKER_01:", "_01:", "speaker_01:", "Speaker_1:", "SPEAKER_01", "SPEAKER_01;", "SPEAKER_01.", "SPEAKER_"],
]
# What may be speech, or somebody's name.
NOT_DAMAGED = ["Speaker:", "Speaker 1:", "speaker 01:", "SPEAKER", "SPEAKER 1", "Eva_B:", "Obs:", "SPEAKERS:", "[SPEAKER_01:]", "(SPEAKER_01:)", "90_tal:"]


def damaged_label_cases(t2p):
    """Cases for a speaker label that has been damaged (hljod.nvim#63): (name, lines, machine json,
    corrections, expected rules), those of hljod's tests/test_damaged_labels.py among them (hljod#50)."""
    cases = []

    def case(name, lines, data, expected=(), corrections=None):
        cases.append((f"damaged label: {name}", lines, data, corrections, None if expected is None else set(expected)))

    two = machine((0.0, "Det var bra."), (5.0, "Ja."))
    last = "[00:05.00] SPEAKER_00: Ja."
    first = "[00:00.00] SPEAKER_00: Det var bra."
    for label in [*DAMAGED, *NOT_DAMAGED]:
        warned = {"damaged_label"} if label in DAMAGED else set()
        refused = {"unknown_label"} if label.endswith(":") else warned
        case(f"{label} without a timestamp", [first, f"{label} Ja precis.", last], two, warned)
        case(f"{label} without a timestamp, below a label [reply]", [first, "SPEAKER_01: Mm.", f"{label} Ja precis.", last], two, warned)
        case(f"{label} alone", [first, label, last], two, warned)
        case(f"{label} after a timestamp", [f"[00:00.00] {label} Det var bra.", last], two, refused)
        case(f"{label} alone after a timestamp", [f"[00:00.00] {label}", "Det var bra.", last], two, warned)
        case(f"{label} after an empty label", [f"[00:00.00] : {label} Det var bra.", last], two)
        case(f"{label} inside a line", [f"{first} {label} Ja precis.", last], two)
        if label.endswith(":") and " :" not in label:
            named = {"speakers": {label[:-1].strip(): "Eva"}}
            case(f"{label} is a name in speakers [reply]", [first, f"{label} Ja precis.", last], two, (), named)
            heard = machine((0.0, "Det var bra."), (5.0, "Ja.", label[:-1].strip()))
            case(f"{label} is a speaker of the transcript [reply]", [first, f"{label} Ja precis.", last], heard)
    case("no space after the colon", [first, "SPEAKER_01:Ja precis.", last], two, {"damaged_label"})
    case("no space after the colon, after a timestamp", ["[00:00.00] SPEAKER_00:Det var bra.", last], two, {"damaged_label"})
    case("after a label that is right", ["[00:00.00] SPEAKER_00: SPEAKER_: Det var bra.", last], two, {"damaged_label"})
    case("the label of a timestamped line", ["[00:00.00] SPEAKR_01: Det var bra.", "SPEAKR_01: Ja precis.", last], two, {"unknown_label", "damaged_label"})
    said = machine((0.0, "SPEAKER_01: ja"), (5.0, "Ja."))
    case("written by the machine", ["[00:00.00] SPEAKER_00: SPEAKER_01: ja", last], said)
    case("written by the machine, and again on a line", ["[00:00.00] SPEAKER_00: SPEAKER_01: ja", "SPEAKER_01:Nej", last], said, {"damaged_label"})
    case("another one than the machine's", ["[00:00.00] SPEAKER_00: SPEAKER_O1: ja", last], said, {"damaged_label"})
    # The machine's label is no damage on the line of its own segment only: {the same segment,
    # another segment, a clip file with an offset, an older file that merges two segments} x {the
    # label as the machine wrote it, another damaged label}.
    heard = "[00:00.00] SPEAKER_00: SPEAKER_01 ja"
    said = machine((0.0, "SPEAKER_01 ja"), (5.0, "Ja."))
    clip = machine((10.0, "SPEAKER_01 ja"), (15.0, "Ja."))
    joined = machine((0.0, "SPEAKER_01 ja"), (5.0, "SPEAKER_01 nej"), (10.0, "Ja."))
    case("same segment, as the machine wrote it", [heard, last], said)
    case("same segment, another damaged label", ["[00:00.00] SPEAKER_00: SPEAKER_O1 ja", last], said, {"damaged_label"})
    case("another segment, as the machine wrote it", [heard, "[00:05.00] SPEAKER_01 Nej"], said, {"damaged_label"})
    case("another segment, another damaged label", [heard, "[00:05.00] SPEAKER_O1 Nej"], said, {"damaged_label"})
    case("clip file, as the machine wrote it", [heard, last], clip)
    case("clip file, as the machine wrote it, on another line", [heard, "[00:05.00] SPEAKER_01 Nej"], clip, {"damaged_label"})
    case("clip file, another damaged label", ["[00:00.00] SPEAKER_00: SPEAKER_O1 ja", last], clip, {"damaged_label"})
    two_in_one = "[00:00.00] SPEAKER_00: SPEAKER_01 ja SPEAKER_01 nej"
    case("merged row, as the machine wrote it", [two_in_one, "[00:10.00] SPEAKER_00: Ja."], joined)
    case("merged row, as the machine wrote it, on another line", [two_in_one, "[00:10.00] SPEAKER_01 Ja."], joined, {"damaged_label"})
    case("merged row, another damaged label", ["[00:00.00] SPEAKER_00: SPEAKER_O1 ja SPEAKER_01 nej", "[00:10.00] SPEAKER_00: Ja."], joined, {"damaged_label"})
    case("merged row, the first one's label on the next line", ["[00:00.00] SPEAKER_00: SPEAKER_01 ja", "[00:05.00] SPEAKER_00: SPEAKER_01 nej", "[00:10.00] SPEAKER_00: SPEAKER_01 Ja."], joined, {"damaged_label"})
    merged = machine((0.0, "Det var bra."), (5.0, "SPEAKER_01 nej"), (10.0, "Ja."))
    case("the label of a merged segment first in the row", ["[00:00.00] SPEAKER_01 nej Det var bra.", "[00:10.00] SPEAKER_00: Ja."], merged, {"damaged_label"})
    # A line above one that matches nothing still has its segment; the one that matches nothing has none.
    case("a file that does not match, the machine's label", [heard, "[00:07.00] SPEAKER_00: Ja."], said, {"unmatched_timestamp"})
    case("a file that does not match, the machine's label on that line", [f"[00:07.00]{heard[10:]}", last], said, None)
    case("a file that does not match, the machine's label on the second line", [last.replace("05", "00"), "[00:07.00] SPEAKER_00: SPEAKER_01 ja"], machine((0.0, "Ja."), (5.0, "SPEAKER_01 ja")), {"unmatched_timestamp", "damaged_label"})
    # Pauses: typed after the machine's word, and written out by --write-proof in place of a sign.
    for text in ["SPEAKER_01 ja", "speaker_1. ja", "SPEAKER_01:ja", "SPEAKER_01", "SPEAKER_01, ja", "SPEAKER_01 : ja", "SPEAKER_01. ja", "SPEAKER_01... ja", "SPEAKER_01\u2026 ja", "SPEAKER_, ja"]:
        spoken = {"segments": [timed_segment("Det var bra."), timed_segment(text, [1.2, 1.2, 1.2], start=10.0)]}
        above = "[00:00.00] SPEAKER_00: Det var bra."
        for what, lines in [("as the machine has it", [above, f"[00:10.00] SPEAKER_00: {text}"]), ("with its pauses written", [above, *hljod_proof_lines(t2p, spoken)[1:]])]:
            case(f"the machine's {text}, {what}", lines, spoken)
            case(f"the machine's {text}, {what} and a pause after it", [lines[0], f"{lines[1]}.."], spoken)
            case(f"the machine's {text}, {what}, on another line", [lines[0].replace("Det", text.split()[0] + " Det"), lines[1]], spoken, {"damaged_label"})
        for pause in ["..", "...", ",", " (1s)", "="]:
            first_word, _, others = text.partition(" ")
            cases.append((f"damaged label: the machine's {text}, {pause} after its first word", [above, f"[00:10.00] SPEAKER_00: {first_word}{pause} {others}".rstrip()], spoken, None, None))
    # What else is wrong is still found, but not in the row of the line.
    case("and a deleted line", [first, "SPEAKER_: Mm."], two, {"damaged_label"})
    case("and a deleted line in another row", ["[00:00.00] SPEAKER_00: Nej.", last, "SPEAKER_: Mm."], machine((0.0, "Nej."), (2.0, "Det var bra."), (5.0, "Ja.")), {"damaged_label", "merged_segment_without_words"})
    case("and two asterisks on the line: one problem", [first, "SPEAKER_: **Mm**", last], two, {"strong_emphasis"})
    case("and two asterisks on a line with a timestamp: one problem", ["[00:00.00] SPEAKER_01 **Mm**", last], two, {"strong_emphasis"})
    case("and a timestamp that matches nothing", ["[00:00.00] SPEAKER_O0 hej", "SPEAKER_: nja", "[00:05.00] SPEAKER_01 ja", "[00:09.00] x"], two, {"damaged_label", "unmatched_timestamp"})
    case("first in the file, before any timestamp", ["SPEAKER_: Mm.", "[00:00.00] SPEAKER_01 Det", last], two, {"orphan_line"})
    orphan = {"segments": {"00:09": {"note": "n"}}}
    case("and a note without a place", [first, "SPEAKER_: Mm.", last], two, {"damaged_label"}, orphan)
    case("and a note without a place, after a timestamp", [first, "[00:05.00] SPEAKER_01 Ja."], two, {"damaged_label"}, orphan)
    return cases


def comment_cases():
    """Cases for "<...>" told from "[...]" (hljod#46): (name, lines, machine json, corrections,
    expected rules). A matrix of what stands in the brackets, where, and on what kind of line, and
    the cases of hljod's tests/test_transcription_marks.py that go through --proof."""
    cases = []

    def case(name, lines, data, expected=()):
        cases.append((f"comments: {name}", lines, data, None, set(expected)))

    two = machine((0.0, "Jag vet inte."), (5.0, "Ja."))
    last = "[00:05.00] SPEAKER_00: Ja."
    forms = {
        "a timestamp and a label": ["[00:00.00] SPEAKER_00: {}"],
        "a timestamp and an empty label": ["[00:00.00] : {}"],
        "a timestamp": ["[00:00.00] {}"],
        "a label": ["[00:00.00] SPEAKER_00: Jag", "SPEAKER_01: {}"],
        "no label": ["[00:00.00] SPEAKER_00: Jag", "{}"],
        "no label, below a label": ["[00:00.00] SPEAKER_00: Jag", "SPEAKER_01: vet", "{}"],
    }
    places = {"first": "{} vet inte.", "inside": "Jag {} vet inte.", "last": "Jag vet inte. {}", "alone": "{}"}
    for what, text, comment, damaged in BRACKETED:
        for signs in ("[{}]", "<{}>"):
            bracketed = signs.format(text)
            for place, words in places.items():
                body = words.format(bracketed)
                for form, lines in forms.items():
                    expected = set()
                    # Outside a comment the colon ends a label that nobody has.
                    if form == "a timestamp" and ": " in body.replace(bracketed, "" if signs[0] == "[" and comment else bracketed):
                        expected.add("unknown_label")
                    elif " SPEAKER_01: " in body and signs[0] == "<" :
                        expected.add("inline_label")
                    if signs[0] == "[" and damaged and place in ("first", "alone") and form.startswith("no label"):
                        expected.add("malformed_timestamp")
                    whole = [line.format(body) for line in lines]
                    if place == "alone":
                        whole[0] += "" if len(whole) > 1 else " Jag"
                        whole.append("SPEAKER_00: vet inte.")
                    case(f"{bracketed} ({what}) {place}, {form}", [*whole, last], two, expected)

    say = machine((0.0, "Jag vet inte."))
    for label in ("SPEAKER_00: ", ": ", ""):
        for text in (
            *("[trevande:] Jag vet inte.", "[syftar på: rektorn?] Jag vet inte.", "Jag [syftar på: rektorn] vet inte."),
            *("Jag vet inte. [fråga: vem?]", "Jag [enligt SPEAKER_01: rektorn] vet inte."),
        ):
            case(f"a comment with a colon is no speaker: {label}{text}", [f"[00:00.00] {label}{text}"], say)
    for comment in ("2 personer skrattar", "50% säkert", "2:a försöket", "1,5 sekunder", "3-4 ord", "90-tal"):
        for lines in (
            *(["SPEAKER_00: {} Jag vet inte."], ["{} Jag vet inte."], ["SPEAKER_00: Jag {} vet inte."]),
            *(["SPEAKER_00: Jag", "{} vet inte."], ["SPEAKER_00: Jag", "SPEAKER_00: {} vet inte."], ["SPEAKER_00: Jag vet inte.", "{}"]),
        ):
            first, *rest = [line.format(f"[{comment}]") for line in lines]
            case(f"[{comment}] on its own in {lines}", [f"[00:00.00] {first}", *rest], say)
    for stamp in (
        *("[00:o1.00]", "[00:oo.00]", "[00:01,00]", "[00 01.00]", "[1a:00.00]", "[00.01.00]", "[00:01.00"),
        *("[00:01.00 SPEAKER_00: Jag]", "[12]", "[00:01]", "[1", "[1 <ja>]", "[2 personer (ja)]", "[2 *så* bra]"),
    ):
        data = machine((0.0, "Jag vet"), (1.0, "inte."))
        case(f"a damaged timestamp, {stamp}", ["[00:00.00] SPEAKER_00: Jag vet", f"{stamp} inte."], data, {"malformed_timestamp"})
        case(f"a damaged timestamp first in the file, {stamp}", [f"{stamp} Jag", "[00:00.00] SPEAKER_00: vet"], data, {"malformed_timestamp"})
    case("a comment before the first timestamp", ["[2 personer skrattar]", "[00:00.00] SPEAKER_00: Jag vet inte."], say, {"orphan_line"})
    case("a colon outside a comment still needs a label", ["[00:00.00] [trevande:] Hon sa: ja."], machine((0.0, "Hon sa: ja.")), {"unknown_label"})
    case("a comment with a timestamp in it is none", ["[00:00.00] SPEAKER_00: Jag [se [00:05.00] ovan] vet inte."], say, {"inline_timestamp"})
    case("a label right after a comment", ["[00:00.00] SPEAKER_00: Jag [så: ja] SPEAKER_01: vet inte."], say, {"inline_label"})
    case("a comment is no word of a deleted line", ["[00:00.00] SPEAKER_00: Jag vet inte. [ja: ja.]"], two, {"merged_segment_without_words"})
    for mark in ("[suckar:]", "[syftar på: rektorn]", "[2 personer skrattar]"):
        lines = ["[00:00.00] SPEAKER_00: Jag", f"SPEAKER_01: {mark}", "SPEAKER_00: vet inte."]
        case(f"a reply that is only {mark}", lines, say)
    case("the machine's [skrattar] written as <skrattar>", ["[00:00.00] SPEAKER_00: <skrattar> Ja."], machine((0.0, "[skrattar] Ja.")))
    case("the machine's [x: y] is words", ["[00:00.00] SPEAKER_00: Vi for dit", "SPEAKER_01: [x: y]"], machine((0.0, "Vi for dit [x: y]")))
    return cases


SPACES = [("em space", " "), ("no-break space", " "), ("ideographic space", "　"), ("U+001F", "\x1f")]
# Where the space stands: the text with {s} for it. With an ASCII space the first three are marks and the fourth is not.
SPACE_PLACES = [
    ("inside a timed pause", "Ja (2{s}s)"),
    ("inside ( )", "Ja. ({s})"),
    ("inside a sound", "Ja. [skrattar{s}högt]"),
    ("just inside an emphasis", "*{s}Ja.*"),
    ("between two words", "Ja.{s}Nej"),
    ("before and after the text", "{s}Ja.{s}"),
]


def space_cases():
    """The matrix of Unicode spaces: {space} x {where in the text} x {whose text it is}. hljod keeps
    the space in the machine's text and in the replacements of corrections.json, and writes it as an
    ASCII one where the parts of a line are joined to a run (_proof_runs), so a timed pause with an
    em space is a pause in the file and words in the machine's text. hljod's verdict is the key."""
    cases = []
    last = "[00:10.00] SPEAKER_00: Och sedan for vi hem."
    hem = (10.0, "Och sedan for vi hem.")

    def noted(**rule):
        return {"segments": {"00:00": rule}}

    for (space, char), (place, shape) in itertools.product(SPACES, SPACE_PLACES):
        text, plain = shape.format(s=char), shape.format(s=" ")

        def case(whose, lines, data, corrections=None, expected=None):
            cases.append((f"spaces: {space} {place}, {whose}", lines, data, corrections, expected))

        heard = machine((0.0, "Hej."), (5.0, "Ja."), hem)
        example = set() if (space, place) == ("em space", "inside a timed pause") else None
        case("timestamped line", [f"[00:00.00] SPEAKER_00: Hej. {text}", last], heard, expected=example)
        case("timestamped line, its own segment", ["[00:00.00] SPEAKER_00: Hej.", f"[00:05.00] SPEAKER_00: {text}", last], heard)
        case("untimed line with a label", ["[00:00.00] SPEAKER_00: Hej.", f"SPEAKER_01: {text}", last], heard)
        case("continuation line", ["[00:00.00] SPEAKER_00: Hej.", text, last], heard)

        for whose, said in [("ASCII in the file", plain), ("the same in the file", text)]:
            data = machine((0.0, "Hej."), (5.0, text), hem)
            case(f"machine text, {whose}", [f"[00:00.00] SPEAKER_00: Hej. {said}", last], data)
            case(f"machine text, another speaker, {whose}", ["[00:00.00] SPEAKER_00: Hej.", f"SPEAKER_01: {said}", last], data)
            insert = {"insert": [{"after": "00:00", "untimed": True, "speaker": "SPEAKER_01", "text": text, "note": "n"}]}

            # corrections.json: the space in each text that it holds.
            lines = ["[00:00.00] SPEAKER_00: Hej.", f"SPEAKER_01: {said}", "SPEAKER_00: Vi ses.", last]
            data = machine((0.0, "Hej. Ja. Vi ses."), hem)
            parts = [
                {"speaker": "SPEAKER_00", "words": [0, 1], "text": "Hej."},
                {"speaker": "SPEAKER_01", "words": [1, 2], "text": text, "old": "Ja.", "note": "n"},
                {"speaker": "SPEAKER_00", "words": [2, 4], "text": "Vi ses."},
            ]
            case(f"corrections.json, parts, {whose}", lines, data, noted(parts=parts))
            split = {"replace": [["Ja.", f"{text}."]], "split": [{"text": f"{text}.", "note": "n"}]}
            dotted = [lines[0], f"{lines[1]}.", *lines[2:]]
            case(f"corrections.json, split, {whose}", dotted, data, noted(**split))
            reply = ["[00:00.00] SPEAKER_00: Hej. Ja. Vi ses.", f"SPEAKER_01: {said}", last]
            case(f"corrections.json, insert, {whose}", reply, data, insert)
            # The replacement finds its text in the machine's only when the characters are the same.
            data = machine((0.0, f"Hej. {text} Vi ses."), hem)
            for old, written in [("the same", text), ("ASCII", plain)]:
                rule = {"replace": [[written, "Jo."]], "split": [{"text": "Jo.", "note": "n"}]}
                lines = ["[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Jo.", "SPEAKER_00: Vi ses.", last]
                if said == text:
                    case(f"corrections.json, replace, {old} in old", lines, data, noted(**rule))
            old_part = [parts[0], {**parts[1], "text": "Jo.", "old": said, "words": [1, 1 + len(plain.split())]}]
            old_part.append({**parts[2], "words": [old_part[1]["words"][1], old_part[1]["words"][1] + 2]})
            case(f"corrections.json, old of a part, {whose}", lines, data, noted(parts=old_part))
    # The keys: float() takes spaces around a number, but U+001F only at the ends of the key, where
    # str.strip() has taken it. (A key that hljod refuses is in docs/design.md as not checked.)
    for space, char in [("ASCII space", " "), *SPACES]:
        inside = [] if char == "\x1f" else ["00:{s}00.0", "00{s}:00.0", "00{s}:{s}00.0{s}", "00:{s}00"]
        for key in ["{s}00:00.0{s}", "{s}00:00", *inside]:
            rule = {"segments": {key.format(s=char): {"note": "n"}}}
            name = f"spaces: {space}, the key {key} in corrections.json"
            cases.append((name, ["[00:00.00] SPEAKER_00: Hej.", last], machine((0.0, "Hej."), hem), rule, None))
    return cases


def timed_segment(text, gaps=(), start=0.0, speaker="SPEAKER_00", speakers=None):
    """A machine segment as hljod's tests/test_pauses.py makes it: every word lasts 0.3 s and is
    followed by the gap with its number (0.1 s when there is none)."""
    words, at = [], start
    for i, word in enumerate(text.split()):
        words.append({"word": word, "start": round(at, 3), "end": round(at + 0.3, 3), "speaker": speakers[i] if speakers else speaker})
        at += 0.3 + (gaps[i] if i < len(gaps) else 0.1)
    return {"start": start, "end": words[-1]["end"] if words else start + 0.5, "text": text, "speaker": speaker, "words": words}


def hljod_proof_lines(t2p, data, *thresholds):
    """The file that hljod's --write-proof makes from the transcript `data` (a dict)."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "x_raw.json"
        path.write_text(json.dumps(data), encoding="utf-8")
        return t2p.proof_lines(t2p.load_segments_from_json(str(path)), *thresholds)


def pause_cases(t2p):
    """Cases for the pauses written out from the word times (hljod#13): those of hljod's
    tests/test_pauses.py that go through --proof, files that --write-proof made, unedited and
    edited, and segments without text, which need no line any more."""
    cases = []

    def case(name, lines, segments, corrections=None, expected=(), reply=False):
        cases.append((f"pauses: {name}" + (" [reply]" if reply else ""), lines, {"segments": segments}, corrections, None if expected is None else set(expected)))

    def written(segments, *thresholds):
        return hljod_proof_lines(t2p, {"segments": segments}, *thresholds)

    gone = {"merged_segment_without_words"}
    three = [
        timed_segment("Det var... en dag, men huset. Alltså", [0.1, 0.1, 0.1, 1.0, 0.6, 2.0]),
        timed_segment("Ja...", start=20.0, speaker="SPEAKER_01"),
        timed_segment("Hur då? Nej, [Musik] så", [1.5, 1.5, 0.1, 18.0], start=30.0),
        timed_segment("Ja. Ja. Ja. Ja, så ja. Ja.", [0.1, 1.0, 0.1, 0.7, 0.1, 2.0], start=60.0),
        timed_segment("Han sa: ja", [2.0], start=70.0, speaker=None),
        timed_segment("Hej: ja", start=75.0, speaker=None, speakers=["SPEAKER_01", "SPEAKER_01"]),
        {"start": 80.0, "end": 80.5, "text": " ", "words": []},
        timed_segment("ja... 25 nej", [2.0, 2.0], start=90.0),
    ]
    for threshold in [0.5, 1.0, 1.5, 0]:
        for gap in [15.0, 5, 0]:
            case(f"a written file, unedited, --pause-threshold {threshold} --gap-threshold {gap}", written(three, threshold, gap), three)
    lines = written(three)
    case("the short reply joined with its dots taken away", [f"{lines[0]} Ja.", *lines[2:]], three)
    case("the short reply deleted", [lines[0], *lines[2:]], three, None, gone)
    case("a written file with a segment's own line for the one without text", [*lines[:6], "[01:20.00] SPEAKER_00:", *lines[6:]], three)

    for above, deleted in [("Det var bra...", "Nej, bra."), ("Bra ja...", "Bra ja. Mm."), ("Ja...", "Ja."), ("Ja...", "Ja"), ("Ja...", "Ja..."), ("Ja", "Ja."), ("Ja.", "Ja"), ("Ja,", "Ja...")]:
        segments = [timed_segment(above), timed_segment(deleted, start=10.0, speaker="SPEAKER_01"), timed_segment("Vi tar nästa.", start=20.0)]
        for what, rows in [("written", written(segments)), ("as the machine has it", written(segments, 0))]:
            text = rows[1].partition(": ")[2]
            case(f"{deleted} deleted under {above}, {what}", [rows[0], rows[2]], segments, None, gone)
            case(f"{deleted} joined to {above}, {what}", [f"{rows[0]} {text}", rows[2]], segments)
            case(f"{deleted} below {above} without its timestamp, {what}", [rows[0], rows[1].partition("] ")[2], rows[2]], segments)
    # The machine's dots may become any of these; its other stops only a pause.
    for heard in ["Jo...", "Jo.", "Jo,", "Jo"]:
        for said in ["Jo", "Jo.", "Jo,", "Jo..", "Jo....", "Jo (2s)", "Jo (2 s).", "Jo=", "Jo..="]:
            segments = [timed_segment("Det var så."), timed_segment(heard, start=10.0), timed_segment("Sen.", start=20.0)]
            case(f"the machine's {heard} joined as {said}", [f"[00:00.00] SPEAKER_00: Det var så. {said}", "[00:20.00] SPEAKER_00: Sen."], segments, None, None)
    for pause in ["..", " (1s)", " (1 s)", "="]:
        segments = [timed_segment("Ja. Ja. Ja. Ja.")]
        case(f"repeated words with {pause}", [f"[00:00.00] SPEAKER_00: Ja{pause} Ja{pause} Ja. Ja."], segments)
        case(f"repeated words with {pause}, another speaker", [f"[00:00.00] SPEAKER_00: Ja{pause} Ja{pause}", "SPEAKER_01: Ja. Ja."], segments)

    # Edits of a written file with pauses, on both sides of a pause.
    segments = [
        timed_segment("Vi for dit. Sen kom vi hem.", [0.1, 0.1, 1.0, 0.1, 0.1, 0.6], start=0.0),
        timed_segment("Ja, just det. Så var det.", [0.6, 0.1, 2.0], start=10.0, speaker="SPEAKER_01"),
        timed_segment("Mm. Ja.", [1.0], start=20.0),
    ]
    lines = written(segments)
    plain = [line.partition(": ")[2] for line in lines]
    for what, old, new in [("removed", "dit... Sen", "dit Sen"), ("a full stop again", "dit... Sen", "dit. Sen"), ("longer", "dit... Sen", "dit..... Sen"), ("in figures", "dit... Sen", "dit (1 s) Sen"), ("moved", "dit... Sen kom", "dit. Sen... kom"), ("and the sentence end gone", "dit... Sen", "dit sen")]:
        changed = lines[0].replace(old, new)
        assert changed != lines[0], lines[0]
        case(f"a pause {what}", [changed, *lines[1:]], segments)
        case(f"a pause {what}, the next line joined", [f"{changed} {plain[1]}", lines[2]], segments)
        case(f"a pause {what}, the next line deleted", [changed, lines[2]], segments, None, gone)
    case("a change of speaker at a pause", [lines[0].replace("... Sen", "..."), "SPEAKER_01: Sen kom vi hem.", *lines[1:]], segments)
    case("a reply at a pause", [lines[0].replace(" Sen kom vi hem.", ""), "SPEAKER_01: Mm.", "SPEAKER_00: Sen kom vi hem.", *lines[1:]], segments)
    case("all joined", [" ".join([lines[0], *plain[1:]])], segments)

    # Segments without text need no line, and go with the two that they stand between.
    def spoken(start, text, speaker="SPEAKER_00"):
        return {"start": start, "end": start + 1, "text": text, "speaker": speaker, "words": [{"word": w} for w in text.split()]}

    def note(key, **rule):
        return {"segments": {key: {"note": "n", **rule}}}

    for empty in range(4):
        texts = ["Ja då.", "Nej då.", "Jo då."]
        texts.insert(empty, " ")
        segments = [spoken(5.0 * i, text) for i, text in enumerate(texts)]
        rows = [f"[00:{5 * i:02d}.00] SPEAKER_00: {text}" for i, text in enumerate(texts) if text.strip()]
        key = f"00:{5 * empty:02d}"
        name = f"segment {empty} without text"
        case(f"{name}, no line", rows, segments)
        case(f"{name}, its note has no row", rows, segments, note(key), {"corrections_orphan_note"})
        case(f"{name}, a note on its merge has no row", rows, segments, note(key, merge="previous"), {"corrections_orphan_note"})
        case(f"{name}, a reply noted after it has no place", rows, segments, {"insert": [{"after": key, "untimed": True, "speaker": "SPEAKER_01", "text": "Mm.", "note": "n"}]}, None)
        case(f"{name}, a decimal key without a note", rows, segments, {"segments": {f"{key}.0": {"speaker": "SPEAKER_01"}}})
        case(f"{name}, the lines after the first joined to it", [" ".join([rows[0], *(row.partition(": ")[2] for row in rows[1:])])], segments)
        case(f"{name}, joined, with its note", [" ".join([rows[0], *(row.partition(": ")[2] for row in rows[1:])])], segments, note(key), None)
        case(f"{name}, the second line deleted", [rows[0], rows[2]], segments, None, gone)
        case(f"{name}, the first line deleted", rows[1:], segments, None, {"leading_segment_missing"})
        with_line = [*rows[:empty], f"[{key}.00] SPEAKER_00:", *rows[empty:]]
        case(f"{name}, with a line", with_line, segments, note(key))
        case(f"{name}, a reply after the last line", [*rows, "SPEAKER_01: Mm."], segments, reply=True)
        # A clip: counted from the first segment with text, then from the first one.
        for late in [2.5, 7.0]:
            moved = [{**seg, "start": seg["start"] + late, "end": seg["end"] + late} for seg in segments]
            case(f"{name}, a clip {late} s in, counted from the first text", hljod_clip(rows), moved)
            case(f"{name}, a clip {late} s in, counted from the first segment", with_line, moved)
            case(f"{name}, a clip {late} s in, a line that meets nothing", [*hljod_clip(rows), "[00:59.00] SPEAKER_00: Nej."], moved, None, None)
    close = [spoken(5.0, "Ja."), spoken(5.04, " "), spoken(9.0, "Nej.")]
    case("a segment without text so close that the key names both", ["[00:05.00] SPEAKER_00: Ja!", "[00:09.00] SPEAKER_00: Nej."], close, None, None)
    case("a file without lines, and no segment has text", [""], [spoken(0.0, " ")], None, None)
    case("a line for a transcript without text", ["[00:00.00] SPEAKER_00: Ja."], [spoken(5.0, " "), spoken(8.0, "")], None, None)
    return cases


def pause_key_cases(t2p):
    """Cases for the key that puts a measured pause in (hljod.nvim#50): the line as the key leaves
    it for each gap (the same table is in tests/test_pause.lua), which must be what hljod's
    --write-proof writes for the same gap, and accepted; and the forms of a pause that is put in
    by hand or without a measure (dots, a time in figures, a pause where the machine has none)."""
    cases = []

    def case(name, lines, segments, expected=()):
        cases.append((f"pause key: {name}", lines, {"segments": segments}, None, None if expected is None else set(expected)))

    text = "Det var en dag, men huset. Alltså"
    stamp = "[00:00.00] SPEAKER_00: "
    forms = [
        (0.5, "dag.. men"), (0.99, "dag.. men"), (1.0, "dag... men"), (1.2, "dag... men"), (1.5, "dag.... men"),
        (2.0, "dag..... men"), (4.2, "dag......... men"), (14.9, "dag" + "." * 30 + " men"),
        (15.0, "dag, [ingen transkription, 15 s] men"), (20.4, "dag, [ingen transkription, 20 s] men"),
        (22.5, "dag, [ingen transkription, 22 s] men"),
    ]
    for gap, form in forms:
        segments = [timed_segment(text, [0.1, 0.1, 0.1, gap, 0.1, 0.1]), timed_segment("Nästa.", start=60.0)]
        written = hljod_proof_lines(t2p, {"segments": segments})
        key = stamp + text.replace("dag, men", form)
        assert written[0] == key, f"the key writes {key!r}, hljod writes {written[0]!r} for a gap of {gap} s"
        case(f"{gap} s, {form}", [key, written[1]], segments)
    # A pause that replaces another, a stop kept before a question mark, and the sentence end.
    segments = [timed_segment("Hur då? Nej, så. Ja!", [0.1, 1.0, 1.0, 1.0]), timed_segment("Nästa.", start=60.0)]
    written = hljod_proof_lines(t2p, {"segments": segments})
    assert written[0] == stamp + "Hur då?... Nej... så... Ja!", written[0]
    case("a question mark and two stops", [written[0], written[1]], segments)
    # What the key puts in without a measure: two dots, and a count by hand (dots, then figures).
    plain = [timed_segment(text), timed_segment("Nästa.", start=60.0)]
    for form in ["*dag*... men", "(dag)... men", "\u2191dag\u2191... men", "*dag*, [ingen transkription, 20 s] men", "dag.. men", "dag.... men", "dag" + "." * 21 + " men", "dag (10.5 s) men", "dag (10 s) men"]:
        case(f"by hand, {form}", [stamp + text.replace("dag, men", form), "[01:00.00] SPEAKER_00: Nästa."], plain)
    case("by hand, in a machine segment with no word times", [stamp + text.replace("dag, men", "dag.. men"), "[01:00.00] SPEAKER_00: Nästa."], [{"start": 0.0, "end": 5.0, "text": text, "speaker": "SPEAKER_00"}, timed_segment("Nästa.", start=60.0)])
    # The pause in a line with a change of speaker and a reply between, and in a clip file.
    machine_row = [timed_segment("Hej alla. Det var en dag, men huset. Alltså", [0.1, 0.1, 0.1, 0.1, 0.1, 3.0, 0.1, 0.1]), timed_segment("Nästa.", start=60.0)]
    case("a reply between, the pause on a line below it", ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Det var en dag....... men huset.", "Alltså", "[01:00.00] SPEAKER_00: Nästa."], machine_row, None)
    return cases


def crowded_transcript(rng):
    """Invented segments on top of each other, some without text or without a speaker, as hljod's
    tests/test_pauses.py makes them (hljod#51)."""
    start, segments = 5.0, []
    for _ in range(rng.randint(2, 5)):
        words = rng.choices(["ja", "nej", "mm", "precis.", "så"], k=rng.randint(0, 4))
        gaps = [rng.choice([0.1, 0.7, 1.2]) for _ in words[1:]]
        segments.append(timed_segment(" ".join(words), gaps, start=round(start, 4)))
        if rng.random() < 0.3:
            segments[-1].pop("speaker")
        start += rng.choice([0.0, 0.0005, 0.001, 0.004, 0.008, 0.01, 0.014, 0.02, 0.06, 0.4, 3.0])
    return segments


def stamped(start, text="", speaker="SPEAKER_00"):
    """A line at `start` seconds, written as --write-proof writes it."""
    return f"[{int(start // 60):02d}:{start % 60:05.2f}] {speaker}: {text}".rstrip()


def crowded_cases(t2p):
    """Cases for segments that begin at the same time, or almost (hljod#51): which line is whose, a line
    too few for them, and the keys that tell them apart."""
    cases = []

    def case(name, lines, segments, corrections=None, expected=()):
        cases.append((f"crowded: {name}", lines, {"segments": segments}, corrections, None if expected is None else set(expected)))

    together = {"segments_start_together"}
    end = timed_segment("slut", start=9.0)
    for gap in [0.0, 0.001, 0.004, 0.008, 0.01, 0.014, 0.02, 0.021, 0.03, 0.06]:
        pair = [timed_segment("det stämmer", start=5.0), timed_segment("det är så", start=round(5.0 + gap, 3)), end]
        lines = hljod_proof_lines(t2p, {"segments": pair})
        first, second = (line.partition(": ")[2] for line in lines[:2])
        # Within the tolerance on both sides the line fits both. A little further apart it is known
        # which one is gone, and only its words can say whether it was merged.
        near = together if gap <= 0.02 else {"merged_segment_without_words"}
        case(f"{gap} s apart, unchanged", lines, pair)
        case(f"{gap} s apart, the second line deleted", [lines[0], lines[2]], pair, None, near)
        case(f"{gap} s apart, the first line deleted", lines[1:], pair, None, None)
        case(f"{gap} s apart, the lines joined by hand", [f"{lines[0]} {second}", lines[2]], pair, None, together if gap <= 0.02 else set())
        case(f"{gap} s apart, the first one emptied", [lines[0].removesuffix(first), *lines[1:]], pair, None, {"ambiguous_key"} if gap == 0 else set())
        case(f"{gap} s apart, the first one changed", [lines[0].replace("stämmer", "stämde"), *lines[1:]], pair, None, {"ambiguous_key"} if gap == 0 else set())
        case(f"{gap} s apart, a reply between them" + (" [reply]" if gap else ""), [lines[0], "SPEAKER_01: Mm.", *lines[1:]], pair, None, {"ambiguous_key"} if gap == 0 else set())
        case(f"{gap} s apart, the lines in the wrong order", [lines[1], lines[0], lines[2]], pair, None, None)
        for decimals in range(4):
            key = f"00:{5 + gap:0{3 + decimals if decimals else 2}.{decimals}f}"
            case(f"{gap} s apart, a note on {key}", lines, pair, {"segments": {key: {"note": "n"}}}, None)
    for first, second in [(5.045, 5.052), (5.499, 5.502), (5.0, 5.004)]:
        for texts in [["", "mm ja"], ["mm ja", ""], ["", ""]]:
            pair = [timed_segment(text, start=start) for text, start in zip(texts, (first, second), strict=True)]
            name = f"{first} {texts[0] or '(no text)'}, {second} {texts[1] or '(no text)'}"
            case(f"{name}, a line for each", [stamped(first, texts[0]), stamped(second, texts[1])], pair)
            for start in (first, second) if any(texts) else ():
                case(f"{name}, one line at {start}", [stamped(start, "mm ja")], pair, None, None)
                case(f"{name}, one line at {start}, emptied", [stamped(start)], pair, None, None)
    # Keys with 1, 2 and 3 decimals, rounded up to the next minute and over an hour.
    for start, other in [(5.0, 5.5), (5.0, 5.04), (5.0, 5.004), (5.0, 5.0004), (59.996, 59.999), (59.96, 59.0), (3599.96, 3599.0), (3725.04, 3725.0), (2.675, 2.68), (0.125, 0.13)]:
        pair = sorted([timed_segment("ja då", start=start), timed_segment("nej då", start=other)], key=lambda seg: seg["start"])
        lines = hljod_proof_lines(t2p, {"segments": pair})
        for changed in ("ja", "nej"):
            case(f"{start} and {other}, {changed} changed", [line.replace(f"{changed} då", f"{changed} visst") for line in lines], pair, None, None)
    quiet = [timed_segment("", start=1.0), timed_segment("", start=3.0)]
    case("the empty file of a recording without speech", [""], quiet)
    case("an empty file for a recording with speech", [""], [timed_segment("ja", start=1.0), quiet[1]], None, {"empty_file"})

    rng = random.Random(51)
    for number in range(400):
        segments = crowded_transcript(rng)
        if number % 4 == 3:
            segments += crowded_transcript(rng)
            rng.shuffle(segments)
        order = " (not in order of time)" if number % 4 == 3 else ""
        lines = hljod_proof_lines(t2p, {"segments": segments})
        case(f"transcript {number}{order}, unchanged", lines or [""], segments)
        if len(lines) < 2:
            continue
        at = rng.randrange(len(lines))
        case(f"transcript {number}{order}, line {at + 1} deleted", lines[:at] + lines[at + 1 :], segments, None, None)
        edited = list(lines)
        edited[at] = rng.choice([edited[at] + " jo", edited[at].partition("] ")[0] + "]", edited[at].replace("ja", "jo"), edited[at] + "\nSPEAKER_01: Hm."])
        case(f"transcript {number}{order}, line {at + 1} changed", "\n".join(edited).split("\n"), segments, None, None)
        for seg in segments:
            seg["speaker"] = "SPEAKER_00"
        older = [stamped(seg["start"], seg["text"]) for seg in segments]
        case(f"transcript {number}{order}, a line for every segment", older, segments, None, None)
    return cases


def hljod_clip(rows):
    """The lines with their times counted from the first one's; lines without a time as they are."""
    out, first = [], None
    for row in rows:
        stamp = re.match(r"\[(\d+):(\d+\.\d\d)\]", row)
        if stamp:
            at = round(int(stamp.group(1)) * 6000 + float(stamp.group(2)) * 100)
            first = at if first is None else first
            if at >= first:
                row = f"[{(at - first) // 6000:02d}:{(at - first) % 6000 // 100:02d}.{(at - first) % 100:02d}]{row[stamp.end():]}"
        out.append(row)
    return out


def empty_segment_cases():
    """A noted reply next to a segment without text (hljod#38: hljod crashed on some of these)."""
    cases = []
    for empty in range(3):
        for added in ["", "Mm."]:
            for reply in ["Ja.", "Nej.", None]:
                for after in range(3):
                    texts = ["" if i == empty else ["Hej alla.", "Vad bra.", "Tack."][i] for i in range(3)]
                    data = machine(*((5.0 * i, text, f"SPEAKER_0{i % 2}") for i, text in enumerate(texts)))
                    note = {"after": f"00:{5 * after:02d}", "untimed": True, "speaker": "SPEAKER_01", "text": "Ja.", "note": "N"}
                    lines = []
                    for i, text in enumerate(texts):
                        lines.append(f"[00:{5 * i:02d}.00] SPEAKER_0{i % 2}: {added if i == empty else text}".rstrip())
                        if i == after and reply:
                            lines.append(f"SPEAKER_01: {reply}")
                    name = f"segment {empty} without text, {added or 'nothing'} added, reply {reply} after {after}"
                    cases.append((name, lines, data, {"insert": [note]}, None))
    return cases


def untouched_cases():
    """Files hljod.nvim writes from transcripts whose texts have Unicode spaces and colons.

    The lines come from the plugin's own writer, unedited; both programs must accept them
    (a text that reads as "label: text" on its own gets an explicit empty label)."""
    texts = [
        "Note:{s}hello",
        "Note:{s}hello{s}",
        "{s}hello",
        "hello{s}",
        "hello{s}world",
        "Anna:{s}",
        "{s}",
        "Hej:{s}x:{s}y",
    ]
    cases = []
    for name, space in [
        ("no-break space", "\u00a0"),
        ("em space", "\u2003"),
        ("ideographic space", "\u3000"),
        ("narrow no-break space", "\u202f"),
        ("next line (U+0085)", "\u0085"),
        ("file separator (U+001F)", "\x1f"),
    ]:
        for speaker in ("SPEAKER_01", None):
            segments = [{"start": 0.0, "end": 1.0, "text": "Hej alla.", "speaker": "SPEAKER_00"}]
            for index, text in enumerate(texts, start=1):
                seg = {"start": 5.0 * index, "end": 5.0 * index + 1, "text": text.format(s=space)}
                if speaker:
                    seg["speaker"] = speaker
                segments.append(seg)
            cases.append((f"untouched generated file, {name}, {speaker or 'no speaker'}", None, {"segments": segments}, None, set()))
    written = plugin_proof_lines([case[2] for case in cases])
    return [(name, lines, data, corr, expected) for (name, _, data, corr, expected), lines in zip(cases, written)]


def builtin_cases(t2p):
    """(name, proof lines, machine json, corrections, expected rules)."""
    raw = json.loads((FIXTURE / "samtal_raw.json").read_text(encoding="utf-8"))
    base = (
        (FIXTURE / "samtal_proof.txt")
        .read_text(encoding="utf-8")
        .rstrip("\n")
        .split("\n")
    )
    synth = synthetic_json()
    synth_base = [
        "[00:00.00] SPEAKER_00: Hej alla.",
        "[00:05.00] SPEAKER_01: Ja visst.",
        "[00:05.04] SPEAKER_01: Det stämmer.",
    ]

    def edit(lines, number, new):
        out = list(lines)
        out[number - 1 : number] = new if isinstance(new, list) else [new]
        return out

    ts_edit = edit(
        base, 5, "[00:10.50] SPEAKER_00: Innan dess var jag vikarie i Kristinehamn."
    )
    joined_time = edit(base, 2, [base[1] + " " + base[2]])
    joined_time.pop(2)
    return [
        ("clean", base, raw, None, set()),
        ("edited timestamp", ts_edit, raw, None, {"unmatched_timestamp"}),
        (
            "removed timestamp, text kept",
            edit(base, 2, "Vi börjar med det praktiska."),
            raw,
            None,
            set(),
        ),
        (
            "removed timestamp, text rewritten",
            edit(base, 2, "Helt annat."),
            raw,
            None,
            {"merged_segment_without_words"},
        ),
        (
            "deleted line",
            base[:1] + base[2:],
            raw,
            None,
            {"merged_segment_without_words"},
        ),
        (
            "first line removed, all times shifted",
            base[1:],
            raw,
            None,
            {"unmatched_timestamp"},
        ),
        (
            "first line removed, times as in the JSON",
            synth_base[1:],
            synth,
            None,
            {"leading_segment_missing"},
        ),
        ("empty file", [""], raw, None, {"empty_file"}),
        (
            "speaker change mid sentence (accepted, hljod#25)",
            edit(
                base,
                7,
                [
                    "[00:16.79] SPEAKER_00: Religionskunskap och historia,",
                    "SPEAKER_01: och sen lite filosofi i tre ander.",
                ],
            ),
            raw,
            None,
            set(),
        ),
        (
            "speaker change at a sentence start",
            edit(
                base,
                16,
                [
                    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela skolan.",
                    "SPEAKER_01: Ja,",
                ],
            ),
            raw,
            None,
            set(),
        ),
        (
            "speaker change that moves a sentence boundary (accepted, hljod#25)",
            edit(
                base,
                8,
                [
                    "[00:20.65] SPEAKER_00: Det finns elever.",
                    "SPEAKER_01: Som väljer det.",
                ],
            ),
            raw,
            None,
            set(),
        ),
        (
            "unknown label",
            edit(
                base,
                3,
                "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?",
            ),
            raw,
            None,
            {"unknown_label"},
        ),
        (
            "explicit empty label",
            edit(
                base, 3, "[00:02.84] : Hur länge har du arbetat på skolan i Ängsbacka?"
            ),
            raw,
            None,
            set(),
        ),
        (
            "label from corrections.json",
            edit(
                base,
                3,
                "[00:02.84] Anna: Hur länge har du arbetat på skolan i Ängsbacka?",
            ),
            raw,
            {"speakers": {"Anna": "Anna"}},
            set(),
        ),
        (
            "two lines joined, timestamp inside",
            joined_time,
            raw,
            None,
            {"inline_timestamp"},
        ),
        (
            "two lines joined, label inside",
            edit(
                base,
                4,
                "[00:06.74] SPEAKER_00: Sedan hösten 2018, så snart åtta år. SPEAKER_01: Hej.",
            ),
            raw,
            None,
            {"inline_label"},
        ),
        ("orphan line", ["Lös text"] + base, raw, None, {"orphan_line"}),
        (
            "malformed timestamp",
            edit(
                base,
                3,
                "[00:02,84] SPEAKER_01: Hur länge har du arbetat på skolan i Ängsbacka?",
            ),
            raw,
            None,
            {"malformed_timestamp"},
        ),
        ("synthetic clean", synth_base, synth, None, set()),
        (
            "two changed segments within 0.1 s",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst!",
                "[00:05.04] SPEAKER_01: Det stämmer!",
            ],
            synth,
            None,
            set(),
        ),
        (
            "two changed segments at the same time",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst!",
                "[00:05.00] SPEAKER_01: Det stämmer!",
            ],
            synthetic_json(5.0),
            None,
            {"ambiguous_key"},
        ),
        (
            "one changed segment of two close ones",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst!",
                "[00:05.04] SPEAKER_01: Det stämmer.",
            ],
            synth,
            None,
            set(),
        ),
        (
            "one changed segment of two at the same time",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst!",
                "[00:05.00] SPEAKER_01: Det stämmer.",
            ],
            synthetic_json(5.0),
            None,
            {"ambiguous_key"},
        ),
        (
            "corrections.json with global",
            base,
            raw,
            {"global": {"a": "b"}},
            {"corrections_global_insert"},
        ),
        (
            "corrections.json with insert",
            base,
            raw,
            {
                "insert": [
                    {
                        "after": "00:01",
                        "start": 1.0,
                        "end": 2.0,
                        "speaker": "SPEAKER_00",
                        "text": "Hm.",
                    }
                ]
            },
            {"corrections_global_insert"},
        ),
        (
            "corrections.json key naming two segments",
            synth_base,
            synth,
            {"segments": {"00:05": {"note": "x"}}},
            {"corrections_ambiguous_key"},
        ),
        (
            "corrections.json note on a missing segment",
            base,
            raw,
            {"segments": {"09:59": {"note": "oklart"}}},
            {"corrections_orphan_note"},
        ),
        (
            "text added to an empty segment",
            ["[00:00.00] SPEAKER_00: Hmm."],
            {
                "segments": [
                    {"start": 0.0, "end": 1.0, "text": "", "speaker": "SPEAKER_00"}
                ]
            },
            None,
            {"text_added_to_empty"},
        ),
        (
            "a merged segment's word moved above the line's text",
            ["[00:00.00] SPEAKER_00: p x y z"],
            {
                "segments": [
                    {"start": 0.0, "text": "x y z", "speaker": "SPEAKER_00"},
                    {"start": 5.0, "text": "p", "speaker": "SPEAKER_00"},
                ]
            },
            None,
            {"merged_segment_without_words"},
        ),
        (
            "a long line keeps its popular word (difflib autojunk=False)",
            [
                "[00:00.00] SPEAKER_00: ja "
                + " ".join(
                    word
                    for i in range(1, 251)
                    for word in ([f"f{i}", "ja"] if i % 40 == 0 else [f"f{i}"])
                )
            ],
            {
                "segments": [
                    {"start": 0.0, "text": "u v w", "speaker": "SPEAKER_00"},
                    {"start": 5.0, "text": "ja", "speaker": "SPEAKER_00"},
                ]
            },
            None,
            set(),
        ),
        (
            "advice: a rewritten merged segment keeps its timestamp",
            edit(base, 2, "[00:01.24] SPEAKER_01: Helt annat."),
            raw,
            None,
            set(),
        ),
        (
            "speaker change inside a sentence of a segment with two",
            edit(
                base,
                16,
                [
                    "[00:49.54] SPEAKER_00: Budgeten för nya läromedel var 1,04 miljoner för hela",
                    "SPEAKER_01: skolan. Ja,",
                ],
            ),
            raw,
            None,
            set(),
        ),
        (
            "ending the sentence before a speaker change moves the sentence count",
            edit(
                base,
                7,
                [
                    "[00:16.79] SPEAKER_00: Religionskunskap och historia.",
                    "SPEAKER_01: och sen lite filosofi i tre ander.",
                ],
            ),
            raw,
            None,
            set(),
        ),
        (
            "no speaker change (words, repeated sentence)",
            ["[00:00.00] SPEAKER_00: Ja. Nej. Ja."],
            {
                "segments": [
                    {
                        "start": 0.0,
                        "text": "Ja. Nej. Ja.",
                        "speaker": "SPEAKER_00",
                        "words": [{"word": "Ja."}, {"word": "Nej."}, {"word": "Ja."}],
                    }
                ]
            },
            None,
            set(),
        ),
        (
            "no speaker change (no word timestamps)",
            ["[00:00.00] SPEAKER_00: Hej. Ja."],
            {"segments": [{"start": 0.0, "text": "Hej. Ja.", "speaker": "SPEAKER_00"}]},
            None,
            set(),
        ),
        (
            "advice: a joined label removed",
            ["[00:00.00] SPEAKER_00: Hej. Ja."],
            {
                "segments": [
                    {
                        "start": 0.0,
                        "text": "Hej. Ja.",
                        "speaker": "SPEAKER_00",
                        "words": [{"word": "Hej."}, {"word": "Ja."}],
                    }
                ]
            },
            None,
            set(),
        ),
        (
            "corrections key naming two segments with different decimals",
            [
                "[00:00.00] SPEAKER_00: Hej.",
                "[00:05.04] SPEAKER_01: Ja.",
                "[00:05.40] SPEAKER_01: Nej.",
            ],
            {
                "segments": [
                    {"start": 0.0, "text": "Hej.", "speaker": "SPEAKER_00"},
                    {"start": 5.04, "text": "Ja.", "speaker": "SPEAKER_01"},
                    {"start": 5.4, "text": "Nej.", "speaker": "SPEAKER_01"},
                ]
            },
            {"segments": {"00:05": {"note": "x"}}},
            {"corrections_ambiguous_key"},
        ),
        (
            "advice: one decimal key per segment",
            [
                "[00:00.00] SPEAKER_00: Hej.",
                "[00:05.04] SPEAKER_01: Ja.",
                "[00:05.40] SPEAKER_01: Nej.",
            ],
            {
                "segments": [
                    {"start": 0.0, "text": "Hej.", "speaker": "SPEAKER_00"},
                    {"start": 5.04, "text": "Ja.", "speaker": "SPEAKER_01"},
                    {"start": 5.4, "text": "Nej.", "speaker": "SPEAKER_01"},
                ]
            },
            {"segments": {"00:05.0": {"note": "x"}, "00:05.4": {"note": "y"}}},
            set(),
        ),
        (
            "a key with one decimal names both segments within 0.1 s",
            synth_base,
            synth,
            {"segments": {"00:05.0": {"note": "x"}}},
            {"corrections_ambiguous_key"},
        ),
        (
            "advice: a key with two decimals for each of them",
            synth_base,
            synth,
            {"segments": {"00:05.00": {"note": "x"}, "00:05.04": {"note": "y"}}},
            set(),
        ),
        (
            "deleted first line that fits a negative shift (one line left)",
            ["[00:05.00] SPEAKER_01: Ja visst."],
            {
                "segments": [
                    {"start": 0.0, "text": "Hej alla.", "speaker": "SPEAKER_00"},
                    {"start": 5.0, "text": "Ja visst.", "speaker": "SPEAKER_01"},
                ]
            },
            None,
            {"leading_segment_missing"},
        ),
        (
            "a first segment without text has no line (accepted, hljod#13)",
            ["[00:03.00] SPEAKER_01: Ja visst.", "[00:05.00] SPEAKER_00: Bra."],
            {
                "segments": [
                    {"start": 1.0, "text": "", "speaker": "SPEAKER_00"},
                    {"start": 3.0, "text": "Ja visst.", "speaker": "SPEAKER_01"},
                    {"start": 5.0, "text": "Bra.", "speaker": "SPEAKER_00"},
                ]
            },
            None,
            set(),
        ),
        (
            "speaker change in a segment without word timestamps (accepted, hljod#25)",
            ["[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja."],
            {"segments": [{"start": 0.0, "text": "Hej. Ja.", "speaker": "SPEAKER_00"}]},
            None,
            set(),
        ),
        (
            "speaker change where the words end sentences elsewhere (accepted, hljod#25)",
            ["[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja."],
            {
                "segments": [
                    {
                        "start": 0.0,
                        "text": "Hej. Ja.",
                        "speaker": "SPEAKER_00",
                        "words": [{"word": "Hej"}, {"word": "Ja."}],
                    }
                ]
            },
            None,
            set(),
        ),
        (
            "speaker change on a sentence that occurs twice (accepted, hljod#25)",
            ["[00:00.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja."],
            {
                "segments": [
                    {
                        "start": 0.0,
                        "text": "Ja. Nej. Ja.",
                        "speaker": "SPEAKER_00",
                        "words": [{"word": "Ja."}, {"word": "Nej."}, {"word": "Ja."}],
                    }
                ]
            },
            None,
            set(),
        ),
        (
            "speaker change on a sentence that occurs three times",
            ["[00:00.00] SPEAKER_00: Ja. Ja.", "SPEAKER_01: Nej. Ja."],
            machine((0.0, "Ja. Ja. Nej. Ja.")),
            None,
            set(),
        ),
        (
            "a sentence that occurs three times beside one that occurs twice",
            ["[00:00.00] SPEAKER_00: Ja. Ja.", "SPEAKER_01: Nej. Ja.", "[00:05.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja."],
            machine((0.0, "Ja. Ja. Nej. Ja."), (5.0, "Ja. Nej. Ja.")),
            None,
            set(),
        ),
        (
            "a repeated word in the machine text and a speaker change",
            ["[00:00.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej."],
            {
                "segments": [
                    {
                        "start": 0.0,
                        "text": "Ja. Ja.",
                        "speaker": "SPEAKER_00",
                        "words": [{"word": "Ja."}, {"word": "Ja."}],
                    }
                ]
            },
            None,
            set(),
        ),
        (
            "corrections.json note on an existing segment",
            base,
            raw,
            {"segments": {"00:01": {"note": "oklart"}}},
            set(),
        ),
        *reply_cases(),
        *word_part_cases(),
        *mark_cases(),
        *comment_cases(),
        *damaged_label_cases(t2p),
        *space_cases(),
        *pause_cases(t2p),
        *pause_key_cases(t2p),
        *crowded_cases(t2p),
        *empty_segment_cases(),
        *untouched_cases(),
    ]


def speaker_line_cases():
    """Cases for the speaker keys (`o`, `i`, `I`, `p`): (name, lines, machine json, speaker of each line).

    The speaker of a line is what hljod gives it: its own label, else the speaker above it in the
    segment, else (the segment's first line) the transcript's. The plugin writes the label of the
    line below on a plain line that follows the cursor line, so that it keeps its speaker when a
    new line comes in between; these are the finished files, and what hljod reads from them.
    """
    one = machine((0.0, "Hej alla. Vad sa du?"), (5.0, "Tack.", "SPEAKER_01"))
    return [
        (
            "o: the line below keeps its speaker as a label",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm.", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_01"},
        ),
        (
            "I: the moved text is the new speaker's, the line below keeps its own",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_01"},
        ),
        (
            "a blank line between the new line and the one below",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm.", "", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 4: "SPEAKER_00", 5: "SPEAKER_01"},
        ),
        (
            "the speaker of the line below is the transcript's (the segment has no label)",
            ["[00:00.00] Hej alla. Vad sa du?", "SPEAKER_01: Mm.", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            machine((0.0, "Hej alla. Vad sa du?", "SPEAKER_00"), (5.0, "Tack.", "SPEAKER_01")),
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_01"},
        ),
        (
            "a speaker that only the transcript names",
            ["[00:00.00] Hej alla. Vad sa du?", "SPEAKER_01: Mm.", "Eva: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            machine((0.0, "Hej alla. Vad sa du?", "Eva"), (5.0, "Tack.", "SPEAKER_01")),
            {1: "Eva", 2: "SPEAKER_01", 3: "Eva", 4: "SPEAKER_01"},
        ),
        (
            "i: the reply between, the moved text and the line below keep the speaker of the line",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", "Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_00", 5: "SPEAKER_01"},
        ),
        (
            "i: the speaker of the line is the transcript's and is written on the moved text",
            ["[00:00.00] Hej alla.", "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?", "[00:05.00] SPEAKER_01: Tack."],
            machine((0.0, "Hej alla. Vad sa du?", "SPEAKER_00"), (5.0, "Tack.", "SPEAKER_01")),
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_01"},
        ),
        (
            "p: a changed label, the line below that followed it keeps its speaker",
            ["[00:00.00] SPEAKER_01: Hej alla. Vad sa du?", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_01", 2: "SPEAKER_00", 3: "SPEAKER_01"},
        ),
        (
            "p: a label written on a plain line, the line below that followed it keeps its speaker",
            ["[00:00.00] SPEAKER_00: Hej alla.", "SPEAKER_01: Vad sa du?", "SPEAKER_00: Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_00", 4: "SPEAKER_01"},
        ),
        (
            "p: a label written on a timestamped line that had none",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "[00:05.00] SPEAKER_00: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_00"},
        ),
        (
            "without the label the line below follows the new speaker",
            ["[00:00.00] SPEAKER_00: Hej alla. Vad sa du?", "SPEAKER_01: Mm.", "Och sen fortsatte jag.", "[00:05.00] SPEAKER_01: Tack."],
            one,
            {1: "SPEAKER_00", 2: "SPEAKER_01", 3: "SPEAKER_01", 4: "SPEAKER_01"},
        ),
    ]


def hljod_line_speakers(t2p, lines, data):
    """{line number: speaker} as hljod reads the proofreading lines, or the problems it stops at."""
    known = {segment["speaker"] for segment in data["segments"] if segment.get("speaker")}
    segments, problems = t2p._scan_proof_lines(lines, known)
    if problems:
        return {"problems": problems}
    out = {}
    for segment in segments:
        base = None
        for candidate in data["segments"]:
            if abs(candidate["start"] - segment["start"]) <= 0.0101:
                base = candidate.get("speaker")
        previous = base
        for part in segment["parts"]:
            previous = part["speaker"] or previous
            out[part["lnum"]] = previous
    return out


def report_speaker_lines(t2p):
    """Print and judge the speaker_line_cases; True when hljod reads every line as expected."""
    ok = True
    for name, lines, data, expected in speaker_line_cases():
        got = hljod_line_speakers(t2p, lines, data)
        status = "PASS" if got == expected else "FAIL"
        ok = ok and status == "PASS"
        print(f"{status:12} speaker lines: {name}: hljod={got}")
        if status != "PASS":
            print(f"             expected {expected}")
    return ok


def report_case(name, expected, hljod, plugin, message, inserts, reading=None):
    """Print one case; returns True when the case counts as agreeing."""
    rules = {rule for rule, _ in hljod}
    why = agreement(hljod, plugin)
    if reading:
        why.append(f"hljod reads the part {reading[0]}, hljod.nvim {reading[1]}")
    if rules and rules <= UNCHECKED:
        status = "NOT CHECKED" if not plugin else "FAIL"
    elif why or (expected is not None and rules != expected):
        status = "FAIL"
    else:
        status = "PASS"
    # An accepted file has new replies exactly when the case is marked [reply].
    if expected is not None and not hljod and (inserts > 0) != ("[reply]" in name):
        status = "FAIL"
        why.append(f"hljod accepts with {inserts} new replies")
    shown = sorted({(rule, lnum) for rule, lnum in hljod}, key=str)
    got = sorted({(p["rule"], p.get("lnum")) for p in plugin}, key=str)
    print(f"{status:12} {name}: hljod={shown} nvim={got}", end="")
    if inserts:
        print(f" inserts={inserts}", end="")
    if expected is not None and rules != expected and not (rules and rules <= UNCHECKED):
        print(f" expected={sorted(expected)}", end="")
    print()
    if status != "PASS":
        for line in why:
            print(f"             {line}")
        print(f"             hljod says: {message[:300]}")
    return status != "FAIL"


def speaker_edit(rng, lines, pick):
    """A speaker change edit of line `pick`, as hljod#25 accepts them: a change between any
    two words (also inside a sentence, also back to the same speaker), the words one by
    one with alternating speakers, a first line with a label and no text (all its words go
    to the next speaker), and a missed reply between two speaker changes."""
    lines = list(lines)
    line = lines[pick]
    match = re.match(r"^(\[[^\]]*\] )?(?:([^\s:]+): )?(.*)$", line)
    stamp, who, text = match.group(1) or "", match.group(2), match.group(3)
    words = text.split(" ")
    labels = ["SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_02"]
    first = (who or "SPEAKER_00")
    kind = rng.choice(["anysplit", "anysplit", "wordwise", "emptyfirst", "midreply", "twice"])
    if kind == "emptyfirst" and stamp:
        trailing = rng.choice(["", " "])
        lines[pick : pick + 1] = [f"{stamp}{first}:{trailing}", f"{rng.choice(labels)}: {text}"]
    elif kind == "wordwise" and len(words) > 1:
        count = rng.randint(2, min(6, len(words)))
        rest = words[count - 1 :]
        out = [f"{stamp}{first}: {words[0]}"] + [
            f"{labels[index % 2]}: {words[index]}" for index in range(1, count - 1)
        ]
        out.append(f"{labels[(count - 1) % 2]}: {' '.join(rest)}")
        lines[pick : pick + 1] = out
    elif kind == "midreply" and len(words) > 2:
        cut = rng.randrange(1, len(words))
        lines[pick : pick + 1] = [
            f"{stamp}{first}: {' '.join(words[:cut])}",
            f"{rng.choice(labels)}: {rng.choice(REPLIES)}",
            f"{first}: {' '.join(words[cut:])}",
        ]
    elif kind == "twice" and len(words) > 3:
        one, two = sorted(rng.sample(range(1, len(words)), 2))
        lines[pick : pick + 1] = [
            f"{stamp}{first}: {' '.join(words[:one])}",
            f"{rng.choice(labels)}: {' '.join(words[one:two])}",
            f"{rng.choice(labels)}: {' '.join(words[two:])}",
        ]
    elif len(words) > 1:
        cut = rng.randrange(1, len(words))
        lines[pick : pick + 1] = [
            f"{stamp}{first}: {' '.join(words[:cut])}",
            f"{rng.choice(labels)}: {' '.join(words[cut:])}",
        ]
    return lines


def carried_corrections(rng, t2p, tmpdir, machine, lines):
    """The corrections file hljod writes for `lines` (an earlier edit of the same transcript),
    with notes and now and then a mistake added, or None when hljod refuses the lines.

    The edit that follows runs against this file, so the notes of parts, sentences and
    missed replies, merges, names in `speakers` and rules that no longer fit are reached
    the way they arise: from a file hljod itself wrote."""
    path = tmpdir / f"carried{rng.random()}.json"
    path.write_text(json.dumps(machine), encoding="utf-8")
    try:
        segments = t2p.load_segments_from_json(str(path))
        data, _ = t2p.corrections_from_proof(segments, lines, None)
    except Exception:  # noqa: BLE001 (a refused file has no corrections to carry)
        return None
    rules = data.get("segments", {})
    for key, rule in rules.items():
        if rng.random() < 0.2:
            rule["note"] = "n"
        for change in rule.get("replace", []):
            if rng.random() < 0.4:
                change["note"] = "r"
        for part in rule.get("parts", []):
            if rng.random() < 0.4:
                part["note"] = "p"
            if "old" in part and rng.random() < 0.15:
                try:
                    changes = t2p.part_replacements(part)
                except Exception:  # noqa: BLE001
                    changes = []
                if changes:
                    change = rng.choice(changes)
                    part["notes"] = [{"old": change["old"], "new": change["new"], "note": "c"}]
    for entry in data.get("insert", []):
        if rng.random() < 0.6:
            entry["note"] = "i"
    for seg in machine["segments"]:
        # A merge by hand of a segment that has an end time but no start time.
        if seg.get("start") is None and seg.get("end") is not None and rng.random() < 0.5:
            at = round(seg["end"])
            rules[f"{at // 60:02d}:{at % 60:02d}"] = {"merge": "previous"}
    if rules and rng.random() < 0.06:
        key = rng.choice(sorted(rules))
        parts = rules[key].get("parts")
        if parts:
            if rng.random() < 0.5:
                parts[-1]["words"][1] += 1  # no longer the machine's words
            else:
                rng.choice([lambda: parts[0].pop("text"), lambda: parts[0].update(extra=1)])()
    if rng.random() < 0.3:
        labels = {part["speaker"] for rule in rules.values() for part in rule.get("parts", [])}
        labels |= {entry["speaker"] for entry in data.get("insert", [])}
        labels |= {seg.get("speaker") for seg in machine["segments"] if seg.get("speaker")}
        data["speakers"] = {label: "Namn " + label[-1] for label in rng.sample(sorted(labels), min(2, len(labels)))}
    return data


def carried_notes(corrections):
    """What kinds of notes an existing corrections file has on parts, missed replies and
    segments, for the report of what the fuzz reached."""
    found = set()
    for rule in ((corrections or {}).get("segments") or {}).values():
        if not isinstance(rule, dict):
            continue
        for part in rule.get("parts", []):
            if part.get("note"):
                found.add("a missed reply inside a segment" if part["words"][0] == part["words"][1] else "a part")
        if rule.get("note") and rule.get("merge"):
            found.add("a merged segment")
    if any(entry.get("note") for entry in (corrections or {}).get("insert", [])):
        found.add("an untimed insert")
    return found


def random_inserts(rng, segments):
    """None, or a corrections file with untimed inserts (hljod#21) and their notes.

    The texts come from the replies the fuzz edits write, so some match a reply of
    the file and some do not. Timed inserts and global rules come from
    synthetic_corrections.
    """
    names = {}
    if rng.random() < 0.3:
        # Names for labels the transcript has, and for ones only an edit can bring.
        for label in rng.sample(["SPEAKER_00", "SPEAKER_01", "SPEAKER_02", "SPEAKER_02", "SPEAKER_03"], 2):
            names[label] = "Namn " + label[-1]
    starts = [seg["start"] for seg in segments if seg.get("start") is not None]
    if rng.random() < 0.7 or not starts:
        return {"speakers": names} if names else None
    inserts = []
    for _ in range(rng.choice([1, 1, 2])):
        start = round(rng.choice(starts))
        entry = {
            "after": f"{start // 60:02d}:{start % 60:02d}",
            "untimed": True,
            "speaker": rng.choice(["SPEAKER_00", "SPEAKER_01"]),
            "text": rng.choice(REPLIES),
        }
        if rng.random() < 0.7:
            entry["note"] = "n"
        inserts.append(entry)
    return {"insert": inserts, **({"speakers": names} if names else {})}


# How a mark is put on a word, or on a few words in a row ("{}").
WORD_MARKS = [
    *["*{}*", "*{}*", "({})", "\u2191{}\u2191", "\u2193{}\u2193", "{}=", "{}..", "{}...", "{}.....", "{} ..", "{} ="],
    *["{} (2s)", "{} (2,5 s)", "{} [skrattar]", "<skrattar h\u00f6gt> {}", "{} ( )", "*({})*", "(*{}*..)", "\u2191{}", "[{}]", "<{}>"],
    *["[trevande:] {}", "{} [syftar på: rektorn]", "[2 personer skrattar] {}", "[“{}”?]", "[{}: {}]", "<{}: ja>", "[12] {}"],
]
# A text that is nothing but marks, or that stands for words nobody heard.
MARK_REPLIES = ["[skrattar]", "<skrattar>", "(2s)", "..", "( )", "[ohörbart]", "(OHÖRBART)", "(mm)", "*Mm.*", "Ja..", "=", "([skrattar])"] + ["[suckar:]", "[2 personer: ja]", "[1 a] så", "[12:30 så]", "[“ja”?]"]


def with_marks(rng, text, refused=0.0):
    """`text` with one to three marks: on a word or a few, in the place of the full stop or comma
    of one, taken away again, or (with the chance `refused`) two asterisks, which --proof refuses."""
    words = text.split(" ")
    for _ in range(rng.choice([1, 1, 2, 3])):
        first = rng.randrange(len(words))
        last = min(len(words), first + rng.choice([1, 1, 1, 2, 3]))
        said = " ".join(words[first:last])
        if rng.random() < refused:
            said = rng.choice(["**{}**", "{}**", "** {}"]).format(said)
        elif rng.random() < 0.15:
            said = re.sub(r"[*()=\u2191\u2193\[\]<>]|\.\.+", "", said) or said
        else:
            mark = rng.choice(WORD_MARKS)
            if rng.random() < 0.4:
                said = said.rstrip(".,") or said
            said = mark.replace("{}: {}", "{}: ja").format(said)
        words[first:last] = [said]
    return " ".join(words)


def damage_label(rng, line):
    """`line` with its speaker label damaged: a character gone, another one, or put in."""
    match = re.match(r"^(\[[^\]]*\] )?(SPEAKER_\d+: ?)", line)
    if not match:
        return rng.choice(DAMAGED) + " " + re.sub(r"^\[[^\]]*\] ", "", line)
    start, end = match.span(2)
    at = rng.randrange(start, end)
    put = rng.choice(["", "", "", " ", "O", "l", ";", "-", line[at].lower()])
    return line[:at] + put + line[at + 1 :]


def mark_edit(rng, lines, pick):
    """Marks in the text of line `pick` (not in its timestamp or label), or a reply of marks."""
    lines = list(lines)
    if rng.random() < 0.15:
        labelled = [i for i, line in enumerate(lines) if line.startswith("SPEAKER_")]
        pick = rng.choice(labelled) if labelled and rng.random() < 0.7 else pick
        lines[pick] = damage_label(rng, lines[pick])
        return lines
    if rng.random() < 0.25:
        # What stands in brackets decides how the line is read when it has no timestamp or label:
        # on a line of its own, or before the last words of this one, which move to the next.
        bracketed = rng.choice(["[{}]", "[{}]", "<{}>"]).format(rng.choice(BRACKETED)[1])
        words = lines[pick].split(" ")
        cut = rng.randrange(2, len(words) + 1) if len(words) > 2 else len(words)
        label = rng.choice(["", "", "", "SPEAKER_00: ", "SPEAKER_01: "])
        lines[pick : pick + 1] = [" ".join(words[:cut]), " ".join([label + bracketed, *words[cut:]])]
        return lines
    if rng.random() < 0.2:
        label = rng.choice(["SPEAKER_00: ", "SPEAKER_01: ", "SPEAKER_02: ", ""])
        lines.insert(pick + 1, label + rng.choice(MARK_REPLIES))
        return lines
    head = re.match(r"^(?:\[[^\]]*\] )?(?:[^\s:]+: )?", lines[pick]).group()
    text = lines[pick][len(head) :]
    if text:
        lines[pick] = head + with_marks(rng, text, refused=0.04)
    return lines


def pause_join(rng, lines, pick):
    """Line `pick` + 1 without its timestamp, joined to the line above or left as a line of its own,
    with a timed pause in the place of its last stop: the pause alone says that the word is the
    machine's, and with a Unicode space in it hljod reads it so in the file but not in the
    machine's text. That decides something only when the line has one word, so such a line is
    taken when there is one."""
    lines = list(lines)
    single = [i for i, line in enumerate(lines) if i and re.match(r"\[[^\]]*\] (?:[^\s:]+: )?[^\s.,]+[.,]$", line)]
    if single and rng.random() < 0.8:
        pick = rng.choice(single) - 1
    if pick + 1 >= len(lines):
        return lines
    body = re.sub(r"^\[[^\]]*\] ", "", lines[pick + 1]).rstrip(" .,")
    said = re.sub(r"^[^\s:]+: ", "", body)
    pause = rng.choice(["(2{}s)", "(2,5{}s)"]).format(rng.choice([" ", "", *rng.sample(UNICODE_SPACES, 3)]))
    if rng.random() < 0.5:
        lines[pick : pick + 2] = [f"{lines[pick]} {said} {pause}"]
    else:
        lines[pick + 1] = f"{rng.choice([body, said])} {pause}"
    return lines


PAUSE = re.compile(r"\.{2,}| \(\d[\d.,]* ?s\)")
# --pause-threshold and --gap-threshold of a file that hljod writes.
THRESHOLDS = [(0.5, 15.0), (0.5, 15.0), (0.5, 15.0), (1.0, 15.0), (1.5, 5.0), (0.5, 0), (0, 15.0)]


def dots_edit(rng, lines, pick):
    """An edit of a pause that the file has (hljod#13), on line `pick` or, when it has none, on
    another: taken away, with or without the sentence end, made longer or shorter, given in
    figures, or moved to another word; and now and then the line below is joined to it or deleted."""
    lines = list(lines)
    having = [i for i, line in enumerate(lines) if PAUSE.search(line, line.find("]") + 1)]
    if not having:
        return lines
    pick = pick if pick in having else rng.choice(having)
    line = lines[pick]
    match = rng.choice(list(PAUSE.finditer(line, line.find("]") + 1)))
    new = rng.choice(["", "", ".", ".", ",", "..", "...", ".....", " (2s)", " (1,5 s)", "=", "moved"])
    if new == "moved":
        words = (line[: match.start()] + line[match.end() :]).split(" ")
        at = rng.randrange(1, len(words)) if len(words) > 1 else 0
        words[at] = words[at].rstrip(".,") + match.group().strip()
        lines[pick] = " ".join(words)
    else:
        after = line[match.end() :]
        if new == "" and rng.random() < 0.5:
            after = after[:1] + after[1:2].lower() + after[2:]
        lines[pick] = line[: match.start()] + new + after
    if pick + 1 < len(lines) and rng.random() < 0.4:
        below = re.sub(r"^\[[^\]]*\] ", "", lines.pop(pick + 1))
        action = rng.choice(["delete", "join", "join", "own line"])
        if action == "join":
            lines[pick] += " " + re.sub(r"^[^\s:]*: ", "", below)
        elif action == "own line":
            lines.insert(pick + 1, below)
    return lines


def with_gaps(rng, data):
    """The transcript `data` with word times where it has none, and with pauses: in half of the
    segments some words come later, so that --write-proof has gaps of every length to write."""
    data = json.loads(json.dumps(data))
    for seg in data["segments"]:
        words = seg.get("words") or []
        if seg.get("start") is None or not words:
            continue
        if [word["word"] for word in words] != seg["text"].split() and rng.random() < 0.8:
            words = seg["words"] = [{"word": word} for word in seg["text"].split()]
        at, shift, paused = seg["start"], 0.0, rng.random() < 0.5
        for word in words:
            if "start" not in word:
                word["start"], word["end"] = at, at + 0.2
                at += 0.25
            word["start"], word["end"] = round(word["start"] + shift, 3), round(word["end"] + shift, 3)
            word.setdefault("speaker", seg.get("speaker") or "SPEAKER_00")
            if paused and rng.random() < 0.3:
                shift += rng.choice([0.3, 0.5, 0.7, 1.0, 1.2, 2.0, 6.0, 20.0])
    return data


def samtal_with_marks(rng, raw, base):
    """The fixture as if the machine had written some of the signs itself: the same marks in the
    segments' texts and in the lines of the unedited file. Some segments are one word (the fixture
    has none), which pause_join needs."""
    raw, base = json.loads(json.dumps(raw)), list(base)
    for seg in rng.sample(raw["segments"], min(len(raw["segments"]), rng.choice([2, 4, 8]))):
        text = seg["text"].strip()
        rows = [i for i, line in enumerate(base) if text and line.endswith(": " + text)]
        if len(rows) == 1:
            marked = rng.choice(["Ja.", "Nej.", "Jo,", "Ja...", "ja.. nej", "Ja"]) if rng.random() < 0.4 else with_marks(rng, text)
            base[rows[0]] = base[rows[0]][: -len(text)] + marked
            seg["text"] = marked
    return raw, base


def fuzz_samtal_cases(count, seed, t2p, tmpdir):
    """Random edits of the fixture: (name, lines, machine json, corrections, None). In a third of
    the cases the machine's own text has marks."""
    raw = json.loads((FIXTURE / "samtal_raw.json").read_text(encoding="utf-8"))
    base = (
        (FIXTURE / "samtal_proof.txt")
        .read_text(encoding="utf-8")
        .rstrip("\n")
        .split("\n")
    )
    rng = random.Random(seed)
    labels = ["SPEAKER_00", "SPEAKER_01", "Anna", ""]

    def mutate(lines):
        lines = list(lines)
        if not lines:
            return lines
        pick = rng.randrange(len(lines))
        kind = rng.choice(
            [
                "delete",
                "strip_ts",
                "edit_ts",
                "word",
                "word",
                "join",
                "split",
                "label",
                "punct",
                "blank",
                "swap",
                "malform",
                "reply",
                "reply",
                "reply",
                "cuttail",
                "cuttail",
                "speaker",
                "speaker",
                "speaker",
                "mark",
                "mark",
                "mark",
                "mark",
                "pause",
                "dots",
                "dots",
                "dots",
            ]
        )
        line = lines[pick]
        match = re.match(r"^(\[[^\]]*\]) (.*)$", line)
        if kind == "speaker":
            lines = speaker_edit(rng, lines, pick)
        elif kind == "mark":
            lines = mark_edit(rng, lines, pick)
        elif kind == "pause":
            lines = pause_join(rng, lines, pick)
        elif kind == "dots":
            lines = dots_edit(rng, lines, pick)
            if rng.random() < 0.3 and len(lines) > 1:
                del lines[rng.randrange(len(lines))]
        elif kind == "delete":
            del lines[pick]
        elif kind == "strip_ts" and match:
            lines[pick] = (
                match.group(2).split(": ", 1)[-1]
                if rng.random() < 0.5
                else match.group(2)
            )
        elif kind == "edit_ts" and match:
            lines[pick] = (
                f"[00:{rng.randrange(60):02d}.{rng.randrange(100):02d}] {match.group(2)}"
            )
        elif kind == "word":
            words = line.split(" ")
            index = rng.randrange(2, len(words)) if len(words) > 2 else len(words) - 1
            action = rng.choice(["drop", "change", "add"])
            if action == "drop":
                del words[index]
            elif action == "change":
                words[index] = rng.choice(["alltså", "ja.", "nej,", "hej!", "x"])
            else:
                words.insert(index, rng.choice(["alltså", "ja.", "nej,", "hej!"]))
            lines[pick] = " ".join(words)
        elif kind == "join" and pick + 1 < len(lines):
            lines[pick] = line + " " + lines[pick + 1]
            del lines[pick + 1]
        elif kind == "split":
            words = line.split(" ")
            if len(words) > 4:
                cut = rng.randrange(3, len(words))
                label = rng.choice(["", "SPEAKER_00 ", "SPEAKER_01 ", "Anna "])
                tail = " ".join(words[cut:])
                lines[pick : pick + 1] = [
                    " ".join(words[:cut]),
                    (label.strip() + ": " if label else "") + tail,
                ]
        elif kind == "label" and match:
            body = match.group(2).split(": ", 1)[-1]
            label = rng.choice(labels)
            lines[pick] = (
                f"{match.group(1)} {label}: {body}"
                if label
                else f"{match.group(1)} {body}"
            )
        elif kind == "punct":
            lines[pick] = re.sub(
                r"[.?!]+( |$)", rng.choice([" ", ", ", ". "]), line, count=1
            )
        elif kind == "reply":
            # A reply the machine missed, after any line.
            label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_02"])
            lines.insert(pick + 1, f"{label}: {rng.choice(REPLIES)}")
        elif kind == "cuttail":
            # The last words of a line go, and somebody else's words follow: said
            # by the other speaker (a split) or not (a reply and cut-off words).
            words = line.split(" ")
            if len(words) > 4:
                cut = len(words) - rng.randint(1, min(4, len(words) - 3))
                label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_02"])
                tail = " ".join(words[cut:]) if rng.random() < 0.5 else rng.choice(REPLIES)
                lines[pick : pick + 1] = [" ".join(words[:cut]), f"{label}: {tail}"]
        elif kind == "malform" and match:
            lines[pick] = match.group(1).replace(".", ",") + " " + match.group(2)
        elif kind == "blank":
            lines.insert(pick, "")
        elif kind == "swap" and pick + 1 < len(lines):
            lines[pick], lines[pick + 1] = lines[pick + 1], lines[pick]
        return lines

    cases = []
    plain_raw, plain_base = raw, base
    for number in range(count):
        raw, base = samtal_with_marks(rng, plain_raw, plain_base) if rng.random() < 0.33 else (plain_raw, plain_base)
        if rng.random() < 0.5:
            # The file that hljod writes from a transcript with pauses (hljod#13).
            raw = with_gaps(rng, raw)
            base = hljod_proof_lines(t2p, raw, *rng.choice(THRESHOLDS))
            if rng.random() < 0.1:
                cases.append((f"written {number}", base, raw, None, None))
                continue
        lines = base
        for _ in range(rng.choice([1, 1, 2, 3, 4, 6])):
            lines = mutate(lines)
        corrections = random_inserts(rng, raw["segments"])
        if rng.random() < 0.4:
            # Against the file hljod wrote for an earlier edit, with notes.
            carried = carried_corrections(rng, t2p, tmpdir, raw, lines)
            if carried:
                corrections = carried
                for _ in range(rng.choice([0, 1, 1, 2])):
                    lines = mutate(lines)
        lines = unicode_spaces(rng, lines)
        if rng.random() < 0.06:
            lines = hljod_clip(lines)
        cases.append((f"fuzz {number}", lines, raw, corrections, None))
    return cases


# Every space Python's \\s knows besides the ASCII ones (str.split("\\n") keeps them in a line).
UNICODE_SPACES = (
    ["\u00a0", "\u0085", "\u1680", "\u2028", "\u2029", "\u202f", "\u205f", "\u3000", "\x0b", "\x0c"]
    + ["\x1c", "\x1d", "\x1e", "\x1f"]
    + [chr(code) for code in range(0x2000, 0x200B)]
)


# Where a space may stand inside a mark: in round, square and angle brackets (not a timestamp's)
# and just inside an asterisk.
IN_BRACKETS = re.compile(r"\((?=[^()]*\))|\[(?=[^\[\]]*\])(?!\d+:)|<(?=[^<>]*>)")


def space_in_mark(rng, line):
    """`line` with a Unicode space inside one of its marks, or None when it has none: in the place
    of a space there, or put in after the opening sign, before the closing one or after a number."""
    spots = []  # (from, to): what the space takes the place of
    for match in IN_BRACKETS.finditer(line):
        start = match.end()
        end = start + re.search(r"[)\]>]", line[start:]).start()
        spots += [(start, start), (end, end)]
        inside = [m.span() for m in re.finditer(r" |(?<=\d)(?=s)", line[start:end])]
        spots += [(start + a, start + b) for a, b in inside] * 3
    spots += [(m.start() + side, m.start() + side) for m in re.finditer(r"\*", line) for side in (0, 1)]
    if not spots:
        return None
    start, end = rng.choice(spots)
    return line[:start] + rng.choice(UNICODE_SPACES) + line[end:]


def unicode_spaces(rng, lines):
    """Some single spaces after a timestamp or a label, or between words, become Unicode spaces,
    and some marks get one inside."""
    if rng.random() >= 0.5:
        return lines
    lines = list(lines)
    for _ in range(rng.choice([1, 1, 2, 3])):
        if not lines:
            break
        marked = [i for i, line in enumerate(lines) if space_in_mark(random.Random(0), line)]
        if marked and rng.random() < 0.6:
            pick = rng.choice(marked)
            lines[pick] = space_in_mark(rng, lines[pick])
            continue
        pick = rng.randrange(len(lines))
        spots = [m.end() - 1 for m in re.finditer(r"\] |: | ", lines[pick])]
        if spots:
            at = rng.choice(spots)
            lines[pick] = lines[pick][:at] + rng.choice(UNICODE_SPACES) + lines[pick][at + 1 :]
    return lines


REPLIES = ["Mm.", "Ja.", "Okej", "Precis.", "Nej", "Aha.", "Jaha, okej.", "Ja ja", "Å"]

VOCAB = [
    "Å",
    "åsa",
    "Straße",
    "STRASSE",
    "x_y",
    "\u2013",
    "1,04",
    "ja",
    "nej",
    "och",
    "så",
    "det",
    "är",
    "bra",
    "Ja.",
    "Nej.",
    "Hej.",
    "Okej.",
    "tack.",
    "va?",
    "x",
    "\u201dså.\u201d",
    "(ja.)",
    "Note:",
    "Anna:",
    "Note:",
    "Anna:",
]


def spaced_text(rng, text):
    """A segment text as WhisperX may have it: Unicode spaces between words, around the
    text, after a colon, or the text a Unicode space alone (the writer strips it, as
    Python's strip() does)."""
    if rng.random() >= (0.8 if ":" in text else 0.3):
        return text
    if rng.random() < 0.1:
        return rng.choice(UNICODE_SPACES)
    words = text.split()
    out = ""
    for index, word in enumerate(words):
        if index == 0:
            out += word
        elif words[index - 1].endswith(":") and rng.random() < 0.8:
            out += rng.choice(UNICODE_SPACES) + word  # a colon and a Unicode space: a label?
        else:
            out += rng.choice([" ", rng.choice(UNICODE_SPACES)]) + word
    if rng.random() < 0.3:
        out = rng.choice(UNICODE_SPACES) + out
    if rng.random() < 0.3:
        out += rng.choice(UNICODE_SPACES)
    return out


def synthetic_transcript(rng):
    """A short transcript: close starts, empty texts, full/partial/no word timestamps."""
    segments = []
    at = 0.0
    for _ in range(rng.randint(2, 6)):
        at += rng.choice([0.0, 0.001, 0.008, 0.02, 0.03, 0.05, 0.06, 0.12, 1.0, 1.0, 2.5, 2.5, 0.25, 1.25])
        text = " ".join(
            rng.choice(VOCAB) for _ in range(rng.choice([0, 1, 2, 3, 4, 5]))
        )
        if rng.random() < 0.15:
            text = rng.choice(["Ja.", "Nej.", "Jo,", "Ja...", "Ja... nej.", "Ja", "Nej..."])
        if text and rng.random() < 0.15:
            text += " " + text.split()[-1]  # a repeated last word
        if text and rng.random() < 0.2:
            text = with_marks(rng, text)  # signs the machine wrote itself
        words_of_text = text.split()
        text = spaced_text(rng, text)
        seg = {
            "start": round(at, 3),
            "end": round(at + 0.5, 3),
            "text": text,
            "speaker": rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_00"]),
        }
        if rng.random() < 0.15:
            del seg["speaker"]
        mode = rng.random()
        if mode < 0.6:
            seg["words"] = [{"word": word} for word in words_of_text]
        elif mode < 0.75:
            words = list(words_of_text)
            if words:
                index = rng.randrange(len(words))
                words[index] = words[index].rstrip(".?!") or "y"
            seg["words"] = [{"word": word} for word in words]
        if rng.random() < 0.05:
            seg["start"] = None
        segments.append(seg)
    return {"segments": segments}


def synthetic_proof(data):
    """The unedited proofreading lines of a synthetic transcript."""
    lines = []
    for seg in data["segments"]:
        if seg.get("start") is None:
            continue
        start = seg["start"]
        speaker = seg.get("speaker") or "UNKNOWN"
        lines.append(
            f"[{int(start // 60):02d}:{start % 60:05.2f}] {speaker}: {seg['text']}".rstrip()
        )
    return lines


def synthetic_edit(rng, lines):
    """One to three edits: speaker changes at sentence ends, words, labels, joins, deletes."""
    lines = list(lines)
    for _ in range(rng.choice([1, 1, 2, 3])):
        if not lines:
            break
        pick = rng.randrange(len(lines))
        kind = rng.choice(
            ["sentsplit"] * 3
            + ["reply"] * 4
            + ["cuttail"] * 3
            + ["dedup"] * 2
            + ["dotreply"] * 2
            + ["speaker"] * 5
            + ["mark"] * 6
            + ["pause"] * 2
            + ["dots"] * 4
            + ["strip", "word", "label", "split", "delete", "punct", "addtext", "join"]
        )
        line = lines[pick]
        head, _, body = line.partition("] ")
        if kind == "speaker":
            lines = speaker_edit(rng, lines, pick)
        elif kind == "mark":
            lines = mark_edit(rng, lines, pick)
        elif kind == "pause":
            lines = pause_join(rng, lines, pick)
        elif kind == "dots":
            lines = dots_edit(rng, lines, pick)
            if rng.random() < 0.3 and len(lines) > 1:
                del lines[rng.randrange(len(lines))]
        elif kind == "strip" and line.startswith("["):
            lines[pick] = body if rng.random() < 0.5 else body.split(": ", 1)[-1]
        elif kind == "word":
            words = line.split(" ")
            index = rng.randrange(1, len(words) + 1)
            action = rng.choice(["drop", "change", "add"])
            if action == "drop" and len(words) > 2:
                del words[min(index, len(words) - 1)]
            elif action == "change" and len(words) > 2:
                words[min(index, len(words) - 1)] = rng.choice(VOCAB)
            else:
                words.insert(index, rng.choice(VOCAB))
            lines[pick] = " ".join(words)
        elif kind == "label" and line.startswith("["):
            text = body.split(": ", 1)[-1]
            lines[pick] = f"{head}] {rng.choice(['SPEAKER_00', 'SPEAKER_01'])}: {text}"
        elif kind == "split":
            words = line.split(" ")
            if len(words) > 2:
                cut = rng.randrange(2, len(words))
                label = rng.choice(["SPEAKER_00: ", "SPEAKER_01: ", ""])
                lines[pick : pick + 1] = [
                    " ".join(words[:cut]),
                    label + " ".join(words[cut:]),
                ]
        elif kind == "sentsplit":
            words = line.split(" ")
            ends = [
                i + 1
                for i, word in enumerate(words[:-1])
                if i >= 1 and word.rstrip("\u201d)").endswith((".", "?", "!"))
            ]
            if ends:
                cut = rng.choice(ends)
                label = rng.choice(["SPEAKER_00: ", "SPEAKER_01: "])
                rest = " ".join(words[cut:])
                if rng.random() < 0.3:
                    rest = rest.replace(".", "", 1)
                lines[pick : pick + 1] = [" ".join(words[:cut]), label + rest]
        elif kind == "reply":
            label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_02"])
            lines.insert(pick + 1, f"{label}: {rng.choice(REPLIES + VOCAB)}")
        elif kind == "cuttail":
            words = line.split(" ")
            if len(words) > 2:
                cut = len(words) - rng.randint(1, len(words) - 2)
                label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_02"])
                tail = " ".join(words[cut:]) if rng.random() < 0.4 else rng.choice(REPLIES)
                lines[pick : pick + 1] = [" ".join(words[:cut]), f"{label}: {tail}"]
        elif kind == "dedup":
            # A repeated last word cut down to one, and a reply after it.
            words = line.split(" ")
            if len(words) > 2 and words[-1].casefold() == words[-2].casefold():
                label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_02"])
                lines[pick : pick + 1] = [" ".join(words[:-1]), f"{label}: {rng.choice(REPLIES)}"]
        elif kind == "dotreply":
            # Two sentences read as one, its last words rewritten, and a reply: the
            # alignment decides whether the reply is a speaker change or a missed reply.
            words = line.split(" ")
            if len(words) > 3:
                words[-1] = rng.choice(["x", "y.", "Okej."])
                text = " ".join(words)
                text = re.sub(r"(?<=\S)[.?!]( )", r"\1", text, count=1)
                label = rng.choice(["SPEAKER_00", "SPEAKER_01", "SPEAKER_02"])
                lines[pick : pick + 1] = [text, f"{label}: {rng.choice(REPLIES)}"]
        elif kind == "delete":
            del lines[pick]
        elif kind == "punct":
            lines[pick] = line.rstrip(".?!") if rng.random() < 0.5 else line + "."
        elif kind == "addtext":
            lines[pick] = line + " " + rng.choice(VOCAB)
        elif kind == "join" and pick + 1 < len(lines):
            following = lines[pick + 1]
            joined = (
                following.partition("] ")[2].split(": ", 1)[-1]
                if following.startswith("[")
                else following
            )
            lines[pick] = line + " " + joined
            del lines[pick + 1]
    return lines


def synthetic_corrections(rng, data):
    """None, or a corrections file: notes under time-column and decimal keys, an orphan key,
    speakers, untimed inserts with notes (hljod#21), and now and then a refused rule."""
    inserts = random_inserts(rng, data["segments"])
    if rng.random() < 0.6:
        return inserts
    segments = {}
    for seg in data["segments"]:
        if seg.get("start") is None or rng.random() < 0.6:
            continue
        start = seg["start"]
        if rng.random() < 0.5:
            key = f"{int(start // 60):02d}:{int(start % 60):02d}"
        else:
            key = f"{int(start // 60):02d}:{start % 60:04.1f}"
            if rng.random() < 0.15:  # float() takes a space around a number, but not these four
                space = rng.choice([" ", *(char for char in UNICODE_SPACES if not "\x1c" <= char <= "\x1f")])
                key = rng.choice([key.replace(":", ":" + space), key.replace(":", space + ":"), space + key + space])
        segments[key] = {"note": "n"}
    if rng.random() < 0.2:
        segments["09:59"] = {"note": "gone"}
    corrections = {"segments": segments}
    if rng.random() < 0.2:
        corrections["speakers"] = {"SPEAKER_00": "Anna"}
    if rng.random() < 0.05:
        corrections["global"] = {"x": "y"}
    if rng.random() < 0.05:
        corrections["insert"] = [
            {"after": "00:01", "start": 1.0, "end": 2.0, "speaker": "SPEAKER_00", "text": "Hm."}
        ]
    elif inserts:
        corrections.update(inserts)
    return corrections


def fuzz_synthetic_cases(count, seed, t2p, tmpdir):
    """Random edits of short synthetic transcripts, with random corrections files.

    A tenth of the cases are "untouched": the file hljod.nvim writes from the transcript
    (whose texts may have Unicode spaces and colons), unedited, which both programs
    must accept. The rest start from that file or from the plain one, and are edited."""
    rng = random.Random(seed)
    plans = []
    for number in range(count):
        data = synthetic_transcript(rng)
        untouched = rng.random() < 0.1
        if untouched:
            data = {
                "segments": [
                    seg
                    for seg in data["segments"]
                    if seg.get("start") is not None and seg["text"].strip()
                ]
            }
        plans.append((number, data, untouched))
    written = plugin_proof_lines([data for _, data, _ in plans])
    cases = []
    for (number, data, untouched), plugin_lines in zip(plans, written):
        if untouched:
            cases.append((f"untouched {number}", plugin_lines, data, None, None))
            continue
        base = plugin_lines if rng.random() < 0.5 else synthetic_proof(data)
        if rng.random() < 0.5:
            # The file that hljod writes from a transcript with pauses (hljod#13).
            data = with_gaps(rng, data)
            base = hljod_proof_lines(t2p, data, *rng.choice(THRESHOLDS))
            if rng.random() < 0.15:
                cases.append((f"written {number}", base, data, None, None))
                continue
        lines = unicode_spaces(rng, synthetic_edit(rng, base))
        corrections = synthetic_corrections(rng, data)
        if rng.random() < 0.4:
            # Against the file hljod wrote for an earlier edit, with notes.
            carried = carried_corrections(rng, t2p, tmpdir, data, lines)
            if carried:
                corrections = carried
                for _ in range(rng.choice([0, 1, 1, 2])):
                    lines = synthetic_edit(rng, lines)
                lines = unicode_spaces(rng, lines)
        if rng.random() < 0.06:
            lines = hljod_clip(lines)
        cases.append((f"synthetic {number}", lines, data, corrections, None))
    return cases


def has_marks(t2p, lines, machine):
    """True when the file or the machine's text has anything that hljod reads as a mark, or the
    asterisks it refuses."""
    texts = [*lines, *(str(seg.get("text") or "") for seg in machine["segments"])]
    return any("**" in text or t2p.read_marks(text)[1] for text in texts)


def has_pauses(t2p, lines, machine):
    """True when the file or the machine's text has a pause: dots in a row, a time in figures, "="."""
    texts = [*lines, *(str(seg.get("text") or "") for seg in machine["segments"])]
    return any(re.search(r"\.{2,}|=", text) or t2p._TIMED_PAUSE.search(text) for text in texts)


def has_brackets(t2p, lines, machine):
    """True when the file or the machine's text has a "[" or a "<" that is not a timestamp's (a
    damaged one counts as a timestamp here, so such a file is among those without)."""
    texts = [*lines, *(str(seg.get("text") or "") for seg in machine["segments"])]
    return any(re.search(r"[\[<]", re.sub(r"^\[[\d:.,]+\]", "", text)) for text in texts)


def report_baseline(t2p, cases, verdicts, older, without):
    """How the verdicts differ from those of another hljod.nvim checkout, file by file: every
    difference in a file without marks or pauses (`without`), and the number in the others."""
    has = {"marks": has_marks, "pauses": has_pauses, "brackets": has_brackets}[without]
    marked = collections.Counter()
    plain = collections.Counter()
    for name, lines, machine, corrections, _ in cases:
        now, before = ({(p["rule"], p.get("lnum")) for p in v[name]} for v in (verdicts, older))
        kind = marked if has(t2p, lines, machine) else plain
        kind["cases"] += 1
        if now == before:
            continue
        kind["differ"] += 1
        if kind is plain:
            print(f"DIFFERS without {without}: {name}: before {sorted(before, key=str)} now {sorted(now, key=str)}")
            print("\n".join(lines) + f"\n  machine {[s.get('text') for s in machine['segments']]}\n  corrections {corrections}")
    print(f"against the other checkout: without {without} {dict(plain)}, with {without} {dict(marked)}")


def run_fuzz(t2p, count, seed, source, tmpdir, checkout, baseline=None, without="marks"):
    """Compare the hljod.nvim in `checkout` on random edits; returns True when no case disagrees.
    `baseline` is another checkout whose verdicts are compared too (report_baseline)."""
    make = fuzz_synthetic_cases if source == "synthetic" else fuzz_samtal_cases
    cases = make(count, seed, t2p, tmpdir)
    manifest, texts, paths = [], {}, {}
    for index, (name, lines, machine, corrections, _) in enumerate(cases):
        json_path = tmpdir / f"fuzz{index}.json"
        json_path.write_text(json.dumps(machine), encoding="utf-8")
        proof_path = tmpdir / f"fuzz{index}.txt"
        texts[name] = "\n".join(lines) + "\n"
        paths[name] = json_path
        proof_path.write_text(texts[name], encoding="utf-8")
        entry = {"name": name, "proof": str(proof_path), "json": str(json_path)}
        if corrections:
            corrections_path = tmpdir / f"fuzz{index}_corrections.json"
            corrections_path.write_text(json.dumps(corrections), encoding="utf-8")
            entry["corrections"] = str(corrections_path)
        manifest.append(entry)
    verdicts = nvim_verdicts(manifest, checkout)
    readings = nvim_readings(manifest, checkout)
    if baseline:
        report_baseline(t2p, cases, verdicts, nvim_verdicts(manifest, baseline), without)
    stats = {"accepted": 0, "refused": 0, "unchecked": 0, "disagree": 0}
    tally = collections.Counter()
    reached = collections.Counter()
    for name, lines, machine, corrections, _ in cases:
        try:
            hljod, message, inserts = hljod_verdict(t2p, paths[name], texts[name], corrections)
        except Exception as exc:  # noqa: BLE001 (a crash in hljod is a finding, not a stop)
            hljod, message, inserts = [("crash", None)], repr(exc), 0
        plugin = verdicts[name]
        why = ["hljod crashed"] if hljod == [("crash", None)] else agreement(hljod, plugin)
        if not why and readings and (reading := misread(t2p, paths[name], texts[name], corrections, readings[name])):
            why = [f"hljod reads the part {reading[0]}, hljod.nvim {reading[1]}"]
        if any(re.match(r"\[\d", line) and t2p._starts_with_comment(line) for line in lines):
            reached["files with a line that begins with a comment and a digit"] += 1
        if any(t2p._without_comment_colons(line) != line for line in lines):
            reached["files with a colon in a comment"] += 1
        # (A transcript in which the machine itself wrote "**" is refused by both.)
        if name.startswith("untouched") and not why and any(r != "strong_emphasis" for r, _ in hljod):
            why = ["a file hljod.nvim wrote from the transcript was refused: " + message[:200]]
        if name.startswith("untouched"):
            reached["untouched generated files"] += 1
        # A pause is a change of the text, so a segment that has one needs a key of its own.
        if name.startswith("written"):
            # (From a transcript without text it writes an empty file, which it does not read.)
            if lines and not why and any(r not in ("strong_emphasis", "ambiguous_key") for r, _ in hljod):
                why = ["a file that --write-proof wrote was refused: " + message[:200]]
            reached["files --write-proof wrote, unedited, " + ("refused" if hljod else "accepted")] += 1
        if any(PAUSE.search(line) for line in lines):
            reached["files with a pause"] += 1
        if has_marks(t2p, lines, machine):
            reached["files with marks, " + ("refused" if hljod else "accepted")] += 1
        if any(re.search(r"[(\[<*][^\S ]|\(\d[\d.,]*[^\S ]s\)|[(\[<][^)\]>]*[^\S ][^(\[<]*[)\]>]", line) for line in lines):
            reached["files with a Unicode space inside a mark"] += 1
        if any(t2p.read_marks(str(seg.get("text") or ""))[1] for seg in machine["segments"]):
            reached["files with marks in the machine's text"] += 1
        rules = {rule for rule, _ in hljod}
        if why:
            stats["disagree"] += 1
            print(f"FAIL {name}: {why}\n     hljod says: {message[:400]}")
            print(texts[name])
        elif not hljod:
            stats["accepted"] += 1
            if inserts:
                reached["accepted with new replies"] += 1
                reached["new replies accepted"] += inserts
            if corrections and corrections.get("speakers"):
                reached["accepted with names in speakers"] += 1
            carried = carried_notes(corrections)
            for what in carried:
                reached[f"accepted with a note on {what} carried over"] += 1
        elif rules and rules <= UNCHECKED:
            stats["unchecked"] += 1
            reached["not checked: " + re.sub(r"['\"].*", "", message)[:70]] += 1
        else:
            stats["refused"] += 1
            tally.update(rules)
            if len(hljod) > 1:
                reached["refused with several problems"] += 1
            if any(p["rule"] == "ambiguous_key" and p.get("kind") == "insert" for p in plugin):
                reached["refused: no key for the segment a reply follows"] += 1
    print(f"fuzz {source} seed {seed}: {count} cases, {stats}")
    print(
        "refusals by rule: "
        + ", ".join(f"{rule} {n}" for rule, n in sorted(tally.items()))
    )
    print("reached: " + ", ".join(f"{what} {n}" for what, n in sorted(reached.items())))
    return stats["disagree"] == 0


def check_chars(checkout):
    """Compare _bare_words of hljod with proof_rules.bare_words for every code point."""
    words = []
    for code in range(0x20, 0x110000):
        char = chr(code)
        if 0xD800 <= code < 0xE000 or char.isspace():
            continue
        # Alone, and between letters (where the other characters of a word are kept).
        words += [char, f"a{char}B"]
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "words.txt"
        path.write_text("\n".join(words) + "\n", encoding="utf-8")
        out, lacks = run_lua("bare_words.lua", checkout, path, timeout=300)
    if out is None:
        skipped("the words", checkout, lacks)
        return True
    lua = [json.loads(line) for line in out.split("\n") if line]
    # hljod's _bare_words, per word.
    def bare(word):
        return [re.sub(r"[^\w]+", "", w).casefold() or w for w in word.split()]

    wrong = [(w, bare(w), got) for w, got in zip(words, lua, strict=True) if bare(w) != got]
    print(f"{len(words)} words, {len(wrong)} differ")
    for word, want, got in wrong[:10]:
        print(f"  {word!r}: hljod {want} nvim {got}")
    return not wrong


# What check_marks puts together at random: the marks, halves of them, what is nearly a mark, the
# spaces, digits and letters of Python's Unicode classes, and the characters hljod reads with.
MARK_PIECES = [
    *["*", "*", "*", "(", ")", "[", "]", "<", ">", "=", ".", "..", "...", ",", "?", "!", "-", "_"],
    *["\u2191", "\u2193", " ", " ", " ", " ", "\u00a0", "\u2003", "\x1f", "\t", "s", "S", "\u017f"],
    *["2", "14", "\u0662", "\u0969", "\u00b2", "\u2167", "\u0301", "\ue000", "\ue001", "\ue002", "\u20ac"],
    *["hus", "\u00e5", "\u00d6l", "ja", "Nej.", "\u4e2d", "\U0001d7d9", "\U0001f600", "ohörbart", "OHÖRBART", "oho\u0308rbart"],
    *["*så*", "<skrattar>", "[skrattar högt]", "[a, b. c-d]", "[a: b]", "[så:]", "[2 hus: ja]", "[“ja”?]", ":", ":", "(2s)", "(2 s)", "(2,5 s)", "(1.5s)", "(2  s)", "(2 S)"],
    *["( )", "()", "[ohörbart]", "<Ohörbart>", "( ohörbart\u00a0)", "(ja)", "(..)", "x=", "= ", "\u2191så\u2191", "\u00d6="],
]


# Words of which many are alike, so that the alignment and the word diff have near ties.
ROW_WORDS = ["hem", "hem.", "hem,", "hem...", "ja..", "ja (2s)", "Ja...", "ja", "Ja.", "Ja", "nej", "så", "så.", "och", "for", "...", "(ja)", "[Musik]", "x=", "..", "*så*"]


def row_case(rng):
    """One row of the file for check_marks: the texts of its machine segments, of its speaker runs
    (the machine's words with words changed, marks put on and divided anywhere) and their whole."""
    group = [" ".join(rng.choice(ROW_WORDS) for _ in range(rng.randint(1, 5))) for _ in range(rng.randint(1, 4))]
    words = " ".join(group).split()
    for _ in range(rng.choice([0, 1, 2, 4])):
        at = rng.randrange(len(words) + 1)
        words[at : at + rng.choice([0, 1, 1, 2, 4])] = rng.choice([[], [rng.choice(ROW_WORDS)], [rng.choice(MARK_REPLIES)]])
    cuts = sorted({0, len(words), *(rng.randrange(len(words) + 1) for _ in range(rng.choice([0, 1, 2, 3])))})
    runs = [" ".join(words[a:b]) for a, b in zip(cuts, cuts[1:], strict=False)]
    for _ in range(rng.choice([0, 1, 2])):
        runs.insert(rng.randrange(len(runs) + 1), rng.choice(MARK_REPLIES + REPLIES))
    runs = [with_marks(rng, run) if rng.random() < 0.5 else run for run in runs if run] or ["ja"]
    runs = [" ".join(run.split()) for run in runs]
    return [group, runs, " ".join(runs)]


def hljod_row(t2p, group, runs, new_text):
    """The ranges of _align_runs and the segments (1-based) that _deleted_members finds gone."""
    members = [{"text": text, "time": f"{n} \u2013 ", "start": n} for n, text in enumerate(group, start=1)]
    base = " ".join(group)
    ranges, _ = t2p._align_runs(base, [(1, str(n), run) for n, run in enumerate(runs)])
    row = {"lnum": 1, "group": members, "seg": members[0], "base": {"text": base}, "new_text": new_text}
    gone = [int(re.search(r"segmentet vid (\d+) ", text).group(1)) for text in t2p._deleted_members(row)]
    return {"ranges": [list(span) for span in ranges], "missing": gone}


# What read_marks.lua leaves out when the checkout it runs has no such function.
MARK_FIELDS = {
    "parser.without_comment_colons": ["masked"],
    "parser.damaged_timestamp": ["damaged"],
    "proof_rules.row_reading": ["ranges", "missing"],
}


def check_marks(t2p, count, seed, checkout):
    """Compare hljod's read_marks and _unmarked_word with proof_rules', on `count` random texts of
    MARK_PIECES, half of them read against a machine text that shares pieces with them, and every
    code point (below U+30000) where a character class decides: beside an asterisk, inside a sound,
    in a timed pause, in an uncertain hearing and before "="; and, on `count` random rows, the
    machine words each speaker run stands for (_align_runs) and the merged segments that keep no
    word (_deleted_members). Each text is also taken as a line: which colons stand in a comment
    (_without_comment_colons) and whether it is a damaged timestamp (_starts_with_comment)."""
    rng = random.Random(seed)
    cases = []
    for _ in range(count):
        pieces = [rng.choice(MARK_PIECES) for _ in range(rng.randint(1, 12))]
        joiner = rng.choice(["", "", " "])
        text = joiner.join(pieces)
        keep = None
        if rng.random() < 0.5:
            kept = [p for p in pieces if rng.random() < 0.7] + rng.sample(MARK_PIECES, 2)
            keep = rng.choice([joiner, " "]).join(kept) if rng.random() < 0.7 else text
        if rng.random() < 0.2:
            text = rng.choice(["[2", "[12:", "[12:3", "[0o", "[1 ", "[\u0662"]) + text + rng.choice(["]", ""])
        cases.append((text, keep))
    for code in range(1, 0x30000):
        char = chr(code)
        if not 0xD800 <= code < 0xE000 and char not in "\r\n":
            cases.append((f"{char}*{char}a* [a{char}b] ({char}s) (2 {char}) [{char}] ({char}) {char}= *a*{char}", None))
            cases.append((f"[{char}1{char}x: {char}{char}] [{char}:] <a{char}:> a:", None))
            cases.append((f"[1{char}{char}: ]", None))
    rows = [{"row": row_case(rng)} for _ in range(count)]
    texts = len(cases)
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "cases.json"
        path.write_text(json.dumps(cases + rows), encoding="utf-8")
        out, lacks = run_lua("read_marks.lua", checkout, path, timeout=300)
    if out is None:
        skipped("the marks", checkout, lacks)
        return True
    if lacks:
        skipped("a part of the comparison", checkout, lacks)
    absent = {field for name in lacks for field in MARK_FIELDS[name]}
    wrong, marked = [], 0
    lines = [line for line in out.split("\n") if line]
    for (text, keep), line in zip(cases, lines[:texts], strict=True):
        words, marks = t2p.read_marks(text, keep or "")
        marked += bool(marks)
        want = {
            "words": [word for word, _ in words],
            "on": [on for _, on in words],
            "unmarked": [t2p._unmarked_word(word) for word in text.split()],
            "masked": t2p._without_comment_colons(text),
            "damaged": bool(re.match(r"\[\d", text)) and not t2p._starts_with_comment(text),
        }
        # An empty Lua table is an object in JSON.
        got = {field: [] if value == {} else value for field, value in json.loads(line).items()}
        want = {field: value for field, value in want.items() if field not in absent}
        if want != got:
            wrong.append((text, keep, want, got))
    print(f"{len(cases)} texts ({marked} with marks), {len(wrong)} differ")
    for text, keep, want, got in wrong[:10]:
        print(f"  {text!r} (machine {keep!r})\n    hljod {want}\n    nvim  {got}")
    wrong_rows, gone, missed = [], 0, 0
    if absent & {"ranges", "missing"}:
        return not wrong
    for case, line in zip(rows, lines[texts:], strict=True):
        want = hljod_row(t2p, *case["row"])
        got = {field: value or [] for field, value in json.loads(line).items()}
        gone += bool(want["missing"])
        missed += any(first == last for first, last in want["ranges"])
        if want != got:
            wrong_rows.append((case["row"], want, got))
    print(f"{len(rows)} rows ({gone} with a segment gone, {missed} with a missed reply), {len(wrong_rows)} differ")
    for row, want, got in wrong_rows[:10]:
        print(f"  {row}\n    hljod {want}\n    nvim  {got}")
    return not wrong and not wrong_rows


def check_costs(t2p, checkout):
    """Compare hljod's _word_change_cost with proof_rules.word_change_cost (with the bounds that
    leave out most comparisons) and without them, on random pairs of words: short words of a
    small alphabet (alike by chance), words with a changed letter, an added or a dropped one,
    swapped neighbours, repeated letters, and Swedish words with å, ä and ö."""
    rng = random.Random(7)
    pairs = []

    def word(alphabet, low=1, high=12):
        return "".join(rng.choice(alphabet) for _ in range(rng.randint(low, high)))

    alphabets = ["ab", "abc", "abcde", "aeinrst", "abcdefghijklmnopqrstuvwxyz", "aeiouåäöstrnl", "aåbä\u0301ß1-"]
    for _ in range(60000):
        alphabet = rng.choice(alphabets)
        old = word(alphabet)
        kind = rng.randrange(6)
        if kind == 0:
            new = word(alphabet)
        elif kind == 1 and len(old) > 1:
            at = rng.randrange(len(old))
            new = old[:at] + rng.choice(alphabet) + old[at + 1 :]
        elif kind == 2:
            at = rng.randrange(len(old) + 1)
            new = old[:at] + rng.choice(alphabet) + old[at:]
        elif kind == 3 and len(old) > 1:
            at = rng.randrange(len(old))
            new = old[:at] + old[at + 1 :]
        elif kind == 4 and len(old) > 2:
            at = rng.randrange(len(old) - 1)
            new = old[:at] + old[at + 1] + old[at] + old[at + 2 :]
        else:
            new = old * rng.randint(1, 3) + word(alphabet, 0, 3)
        pairs.append((old, new))
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "pairs.txt"
        path.write_text("\n".join(f"{o}\t{n}" for o, n in pairs) + "\n", encoding="utf-8")
        out, lacks = run_lua("word_costs.lua", checkout, path, timeout=300)
    if out is None:
        skipped("the costs", checkout, lacks)
        return True
    got = [tuple(int(n) for n in line.split()) for line in out.split("\n") if line]
    wrong = []
    ranges = collections.Counter()
    for (old, new), (bounded, unbounded) in zip(pairs, got, strict=True):
        want = t2p._word_change_cost(old, new)
        ranges["alike (cost < 100)" if want < 100 else "unlike (cost 100)" if want == 100 else "equal"] += 1
        if not want == bounded == unbounded:
            wrong.append((old, new, want, bounded, unbounded))
    print(f"{len(pairs)} pairs ({dict(ranges)}), {len(wrong)} differ")
    for old, new, want, bounded, unbounded in wrong[:10]:
        print(f"  {old!r} -> {new!r}: hljod {want} bounded {bounded} unbounded {unbounded}")
    return not wrong


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--hljod",
        help=f"hljod checkout holding transcript2pandoc.py, {HLJOD_VERSION} or later (required)",
    )
    parser.add_argument("--proof", help="one proofreading file (with --json)")
    parser.add_argument("--json", help="machine transcript JSON for --proof")
    parser.add_argument("--corrections", help="corrections.json for --proof")
    parser.add_argument(
        "--fuzz", type=int, metavar="N", help="compare on N random edits of the fixture"
    )
    parser.add_argument(
        "--chars",
        action="store_true",
        help="compare hljod's _bare_words with hljod.nvim's for every code point",
    )
    parser.add_argument(
        "--costs",
        action="store_true",
        help="compare hljod's _word_change_cost with hljod.nvim's, with and without its bounds",
    )
    parser.add_argument(
        "--marks",
        type=int,
        metavar="N",
        help="compare how hljod and hljod.nvim read the marks, on N random texts, every character and N rows",
    )
    parser.add_argument(
        "--seed", type=int, default=1, help="seed for --fuzz (default 1)"
    )
    parser.add_argument(
        "--baseline",
        metavar="DIR",
        help="another hljod.nvim checkout: with --fuzz, also list where its verdicts differ",
    )
    parser.add_argument(
        "--without",
        choices=["marks", "pauses", "brackets"],
        default="marks",
        help="with --baseline: list the differing files that have no marks (default), no pauses, or no brackets (\"[\" and \"<\")",
    )
    parser.add_argument(
        "--checkout",
        metavar="DIR",
        default=ROOT,
        help="the hljod.nvim checkout to judge (default: this one): shows what this script finds in an older version",
    )
    parser.add_argument(
        "--fuzz-source",
        choices=["samtal", "synthetic"],
        default="samtal",
        help="what --fuzz edits: the samtal fixture or synthetic transcripts",
    )
    args = parser.parse_args()
    if not args.hljod:
        parser.error(f"--hljod is required: a checkout of {HLJOD_VERSION} or later")
    # The hljod checkout is read only: importing it must not leave a
    # __pycache__ there (or here).
    sys.dont_write_bytecode = True
    sys.path.insert(0, args.hljod)
    try:
        import transcript2pandoc as t2p
    except ModuleNotFoundError as exc:
        sys.exit(f"cannot import transcript2pandoc from {args.hljod} ({exc}): it must be a checkout of {HLJOD_VERSION} or later")
    proof_runs = getattr(t2p, "_proof_runs", None)
    if proof_runs is None or "silent" not in inspect.signature(proof_runs).parameters:
        sys.exit(f"{args.hljod} is older than {HLJOD_VERSION}, whose rules hljod.nvim mirrors (_proof_runs has no silent)")

    if args.chars:
        sys.exit(0 if check_chars(args.checkout) else 1)
    if args.marks:
        sys.exit(0 if check_marks(t2p, args.marks, args.seed, args.checkout) else 1)
    if args.costs:
        sys.exit(0 if check_costs(t2p, args.checkout) else 1)
    with tempfile.TemporaryDirectory() as tmp:
        tmpdir = Path(tmp)
        if args.fuzz:
            sys.exit(
                0
                if run_fuzz(t2p, args.fuzz, args.seed, args.fuzz_source, tmpdir, args.checkout, args.baseline, args.without)
                else 1
            )
        cases = []  # (name, proof text, json path, corrections dict | None, expected | None)
        if args.proof:
            if not args.json:
                parser.error("--proof needs --json")
            corrections = (
                json.loads(Path(args.corrections).read_text(encoding="utf-8"))
                if args.corrections
                else None
            )
            cases.append(
                (
                    Path(args.proof).name,
                    Path(args.proof).read_text(encoding="utf-8"),
                    Path(args.json),
                    corrections,
                    None,
                )
            )
        else:
            for index, (name, lines, machine, corrections, expected) in enumerate(
                builtin_cases(t2p)
            ):
                json_path = tmpdir / f"{index}.json"
                json_path.write_text(json.dumps(machine), encoding="utf-8")
                cases.append(
                    (name, "\n".join(lines) + "\n", json_path, corrections, expected)
                )
        manifest = []
        for index, (name, text, json_path, corrections, _) in enumerate(cases):
            proof_path = tmpdir / f"{index}.txt"
            proof_path.write_text(text, encoding="utf-8")
            entry = {"name": name, "proof": str(proof_path), "json": str(json_path)}
            if corrections:
                corrections_path = tmpdir / f"{index}_corrections.json"
                corrections_path.write_text(json.dumps(corrections), encoding="utf-8")
                entry["corrections"] = str(corrections_path)
            manifest.append(entry)
        verdicts = nvim_verdicts(manifest, args.checkout)
        readings = nvim_readings(manifest, args.checkout)
        ok = True
        for name, text, json_path, corrections, expected in cases:
            hljod, message, inserts = hljod_verdict(t2p, json_path, text, corrections)
            reading = readings and misread(t2p, json_path, text, corrections, readings[name])
            ok = report_case(name, expected, hljod, verdicts[name], message, inserts, reading) and ok
        if not args.proof:
            ok = report_speaker_lines(t2p) and ok
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

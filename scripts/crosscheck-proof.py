#!/usr/bin/env python3
"""Compare hljod.nvim's save warnings with transcript2pandoc.py --proof.

hljod.nvim warns at save about edits the conversion refuses (lua/hljod/parser.lua,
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
      random corrections files, with new replies, rewrites above them and
      several problems per file. hljod lists every problem it finds in one run
      and so must hljod.nvim: the two lists must agree problem by problem (rule
      and line, and the machine words a refusal names), except for the problems
      hljod.nvim does not check (see docs/design.md)
  python3 -I scripts/crosscheck-proof.py --hljod DIR --chars
      every Unicode code point through hljod's _bare_words and hljod.nvim's
      proof_rules.bare_words (the words that tell a new reply from a speaker change)

DIR is a hljod checkout (it holds transcript2pandoc.py; reading it is enough,
nothing is installed). Needs python3 and nvim on PATH. Rules hljod refuses that
hljod.nvim does not check (see docs/design.md) are reported as "not checked"
and do not fail the run.
"""

import argparse
import collections
import json
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURE = ROOT / "tests" / "fixtures" / "samtal"

# hljod's message fragment -> hljod.nvim rule. Order matters: first match wins.
HLJOD_RULES = [
    ("okänd talaretikett", "unknown_label"),
    ("en tidsstämpel mitt i raden", "inline_timestamp"),
    ("en talaretikett mitt i raden", "inline_label"),
    ("tidsstämpeln går inte att läsa", "malformed_timestamp"),
    ("text före första tidsstämpeln", "orphan_line"),
    ("talaretikett utan text", "empty_label"),
    ("inget segment i transkriptet börjar vid tidsstämpeln", "unmatched_timestamp"),
    ("har ingen rad ovan att slås ihop med", "leading_segment_missing"),
    ("och inget av dess ord finns kvar", "merged_segment_without_words"),
    ("talarbytet måste börja en ny mening", "speaker_change_mid_sentence"),
    ("meningar men maskinutskriften", "sentence_count"),
    ("kan inte pekas ut: ett annat segment börjar inom", "ambiguous_key"),
    ("har 'global' eller 'insert'", "corrections_global_insert"),
    ("har tvetydiga nycklar", "corrections_ambiguous_key"),
    ("inget segment börjar där", "corrections_orphan_note"),
    ("saknas i korrfilen;", "empty_file"),
    (": repliken ", "corrections_orphan_insert_note"),
    ("segmentet saknar text i transkriptet", "text_added_to_empty"),
    ("saknar ordtidsstämplar", "split_without_words"),
    ("meningar men orden", "split_word_sentences"),
    ("talaretiketter finns inte i transkriptet", "corrections_unknown_speaker"),
]
# Rules whose text has a number in it (a sentence that occurs twice, three times ...).
HLJOD_PATTERNS = [(re.compile(r"finns \d+ gånger; tvetydigt"), "split_repeated_sentence")]
# Rules reported once for the whole file, not tied to a line.
FILE_LEVEL = {
    "empty_file",
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_unknown_speaker",
}
# hljod names no line for these (the segment is named by its time, or the file is the
# subject).
NO_LINE = FILE_LEVEL | {
    "leading_segment_missing",
    "split_without_words",
    "split_word_sentences",
    "split_repeated_sentence",
}
# What hljod stops at alone, before it reads the rows: hljod.nvim reports the rest too.
STOPS = {"corrections_global_insert", "corrections_ambiguous_key"}
# Checks that run only when nothing else was found: hljod.nvim cannot tell that a
# problem it does not check would have stopped them.
LATE = {
    "corrections_orphan_note",
    "corrections_orphan_insert_note",
    "corrections_unknown_speaker",
    "split_without_words",
    "split_word_sentences",
    "split_repeated_sentence",
}
NOTES_PREFIX = "noter i den befintliga korrigeringsfilen kan inte föras över: "
NOTES_SUFFIX = " (ta bort dem ur filen eller återställ texten de hör till)"
HINT = re.compile(
    r"; rad (\d+) räknas inte som en ny replik, eftersom maskinens ord »(.*?)« inte"
)


def classify(text):
    """The problems one refusal text stands for: [(rule, line or None, hint)].

    ``hint`` is (line, machine words) when the refusal names words that could not be
    placed. A text no rule matches is "not checked".
    """
    found = HINT.search(text)
    hint = (int(found.group(1)), found.group(2)) if found else None
    body = text[: found.start()] if found else text
    rules = [rule for fragment, rule in HLJOD_RULES if fragment in body + ";"]
    rules += [rule for pattern, rule in HLJOD_PATTERNS if pattern.search(body)]
    lines = [int(n) for n in re.findall(r"rad (\d+):", body)]
    if not rules:
        return [("not checked", lines[0] if lines else None, None)]
    out = []
    for rule in rules:
        if rule in NO_LINE:
            out.append((rule, None, None))
        else:
            out.extend((rule, n, hint) for n in lines or [None])
    return out


def hljod_verdict(t2p, json_path, proof_text, corrections):
    """(problems, message, inserts): every problem hljod lists, as (rule, line, hint)."""
    segments = t2p.load_segments_from_json(str(json_path))
    existing = t2p.normalize_corrections(corrections) if corrections else None
    try:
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
    same line and the same machine words in its hint; every warning must be a
    problem hljod lists. Two things are allowed: after a refusal hljod stops at alone
    (STOPS) hljod.nvim reports more, and when hljod lists a problem hljod.nvim does
    not check, the problems that hljod.nvim finds only because that one did not stop
    it may be extra: the later checks of the same row, and the LATE ones.
    """
    mine = {
        (rule, None if rule in NO_LINE else lnum): hint
        for rule, lnum, hint in hljod
        if rule != "not checked"
    }
    theirs = {
        (p["rule"], None if p["rule"] in NO_LINE else p.get("lnum")): (
            (p["hint"]["lnum"], " ".join(p["hint"]["words"])) if p.get("hint") else None
        )
        for p in plugin
    }
    unchecked = any(rule == "not checked" for rule, _, _ in hljod)
    unchecked_rows = {lnum for rule, lnum, _ in hljod if rule == "not checked"}
    stopped = any(rule in STOPS for rule, _, _ in hljod)
    why = []
    for key, hint in mine.items():
        if key not in theirs:
            why.append(f"hljod.nvim misses {key}")
        elif theirs[key] != hint:
            why.append(f"hint of {key}: hljod {hint} nvim {theirs[key]}")
    if not stopped:
        for key in theirs:
            if key not in mine and not (
                (unchecked and key[0] in LATE) or (key[1] is not None and key[1] in unchecked_rows)
            ):
                why.append(f"hljod.nvim warns about {key}, hljod does not list it")
    return why


def nvim_verdicts(manifest):
    """hljod.nvim's save problems per case name, via nvim --headless."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "manifest.json"
        path.write_text(json.dumps(manifest))
        script = ROOT / "scripts" / "proof_verdict.lua"
        run = subprocess.run(
            [
                "nvim",
                "--headless",
                "--noplugin",
                "-u",
                "NONE",
                "-l",
                str(script),
                str(path),
            ],
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
    if run.returncode != 0:
        sys.exit(f"nvim failed ({run.returncode}): {run.stderr.strip()}")
    return json.loads(run.stdout)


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
        run = subprocess.run(
            ["nvim", "--headless", "--noplugin", "-u", "NONE", "-l", str(ROOT / "scripts" / "proof_lines.lua"), str(path)],
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
    if run.returncode != 0:
        sys.exit(f"nvim failed ({run.returncode}): {run.stderr.strip()}")
    out = json.loads(run.stdout)
    return [out[str(number)] for number in range(len(datas))]


def synthetic_json():
    """Three segments; the last two start within 0.1 s (no unique key)."""
    return {
        "segments": [
            {"start": 0.0, "end": 4.0, "text": "Hej alla.", "speaker": "SPEAKER_00"},
            {"start": 5.0, "end": 5.03, "text": "Ja visst.", "speaker": "SPEAKER_01"},
            {
                "start": 5.04,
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
            "a reply whose colon is missing is text of the speaker above",
            [hej, "SPEAKER_01 Mm.", vad],
            two,
            None,
            set(),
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
            "a no-break space after a label: a cut sentence is still a refused speaker change",
            ["[00:00.00] SPEAKER_00: Vi ses", "SPEAKER_01:\u00a0Mm."],
            machine((0.0, "Vi ses sen igen")),
            None,
            {"speaker_change_mid_sentence"},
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
            "a repeated last word that was cut down does not make the reply a split [reply]",
            ["[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det det")),
            None,
            set(),
        ),
        (
            "a last word that was cut away is not a reply",
            ["[00:00.00] SPEAKER_00: Jag tror det", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det men")),
            None,
            {"speaker_change_mid_sentence"},
        ),
        (
            "advice: the cut word left in [reply]",
            ["[00:00.00] SPEAKER_00: Jag tror det men", "SPEAKER_01: Mm."],
            machine((0.0, "Jag tror det men")),
            None,
            set(),
        ),
        (
            "several words cut near the end name all of them",
            ["[00:00.00] SPEAKER_00: Vi sågs sen", "SPEAKER_01: Ja."],
            machine((0.0, "Vi sågs sen igår på torget.")),
            None,
            {"speaker_change_mid_sentence"},
        ),
        (
            "advice: the cut words left in [reply]",
            ["[00:00.00] SPEAKER_00: Vi sågs sen igår på torget.", "SPEAKER_01: Ja."],
            machine((0.0, "Vi sågs sen igår på torget.")),
            None,
            set(),
        ),
        (
            "a moved reply is not new: its words were taken away above",
            ["[00:00.00] SPEAKER_00: Det är bra", "SPEAKER_01: Ja nej."],
            machine((0.0, "Ja nej. Det är bra")),
            None,
            {"speaker_change_mid_sentence"},
        ),
        (
            "advice: the moved words left in above [reply]",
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
            {"unmatched_timestamp", "speaker_change_mid_sentence"},
        ),
        (
            "a reply in the middle of a row changes its sentence count",
            [hej, "SPEAKER_01: Mm.", "SPEAKER_00: Vad sa du?"],
            machine((0.0, "Hej alla. Vad sa du?")),
            None,
            {"sentence_count"},
        ),
        (
            "a rewritten sentence is read as the speaker change it replaces, not as a reply",
            ["[00:00.00] SPEAKER_00: A b x y.", "SPEAKER_01: Mm."],
            machine((0.0, "A b. C d."), words=False),
            None,
            {"split_without_words"},
        ),
        (
            "a rewritten sentence is read as a speaker change when the words allow it",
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
            "a reply needs a key for the segment above it",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst.",
                "SPEAKER_00: Mm.",
                "[00:05.04] SPEAKER_01: Det stämmer.",
            ],
            close,
            None,
            {"ambiguous_key"},
        ),
        (
            "a reply needs a key for the last segment of a merged row",
            [
                "[00:00.00] SPEAKER_00: Hej alla.",
                "[00:05.00] SPEAKER_01: Ja visst. Det stämmer.",
                "SPEAKER_00: Mm.",
            ],
            close,
            None,
            {"ambiguous_key"},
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
            "Swedish capitals and ß fold as casefold does [reply]",
            ["[00:00.00] SPEAKER_00: ÅSA vet Straße", "SPEAKER_01: Mm."],
            machine((0.0, "åsa vet Straße Straße")),
            None,
            set(),
        ),
        (
            "ß folds to ss, so STRASSE is the repeated word [reply]",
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
            {"speaker_change_mid_sentence"},
        ),
        (
            "punctuation and underscore: x_y is a word, dashes and quotes are not [reply]",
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
            {"unknown_label", "unmatched_timestamp", "speaker_change_mid_sentence"},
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
            {"unknown_label", "speaker_change_mid_sentence"},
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
            {"inline_timestamp", "speaker_change_mid_sentence"},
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


def builtin_cases():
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
            "speaker change mid sentence",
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
            {"speaker_change_mid_sentence"},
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
            "speaker change that moves a sentence boundary",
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
            {"sentence_count"},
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
            {"speaker_change_mid_sentence"},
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
            {"sentence_count"},
        ),
        (
            "advice: the speaker change removed (words, repeated sentence)",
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
            "advice: the speaker change removed (no word timestamps)",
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
            "within 0.1 s no corrections key names one segment",
            synth_base,
            synth,
            {"segments": {"00:05.0": {"note": "x"}}},
            {"corrections_ambiguous_key"},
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
            "deleted first line before an empty segment",
            ["[00:03.00] SPEAKER_01: Ja visst.", "[00:05.00] SPEAKER_00: Bra."],
            {
                "segments": [
                    {"start": 1.0, "text": "", "speaker": "SPEAKER_00"},
                    {"start": 3.0, "text": "Ja visst.", "speaker": "SPEAKER_01"},
                    {"start": 5.0, "text": "Bra.", "speaker": "SPEAKER_00"},
                ]
            },
            None,
            {"leading_segment_missing"},
        ),
        (
            "speaker change in a segment without word timestamps",
            ["[00:00.00] SPEAKER_00: Hej.", "SPEAKER_01: Ja."],
            {"segments": [{"start": 0.0, "text": "Hej. Ja.", "speaker": "SPEAKER_00"}]},
            None,
            {"split_without_words"},
        ),
        (
            "speaker change where the words end sentences elsewhere",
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
            {"split_word_sentences"},
        ),
        (
            "speaker change on a sentence that occurs twice",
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
            {"split_repeated_sentence"},
        ),
        (
            "speaker change on a sentence that occurs three times",
            ["[00:00.00] SPEAKER_00: Ja. Ja.", "SPEAKER_01: Nej. Ja."],
            machine((0.0, "Ja. Ja. Nej. Ja.")),
            None,
            {"split_repeated_sentence"},
        ),
        (
            "a sentence that occurs three times beside one that occurs twice",
            ["[00:00.00] SPEAKER_00: Ja. Ja.", "SPEAKER_01: Nej. Ja.", "[00:05.00] SPEAKER_00: Ja.", "SPEAKER_01: Nej. Ja."],
            machine((0.0, "Ja. Ja. Nej. Ja."), (5.0, "Ja. Nej. Ja.")),
            None,
            {"split_repeated_sentence"},
        ),
        (
            "an edit that cannot be pinned down (not checked)",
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
            {"not checked"},
        ),
        (
            "corrections.json note on an existing segment",
            base,
            raw,
            {"segments": {"00:01": {"note": "oklart"}}},
            set(),
        ),
        *reply_cases(),
        *untouched_cases(),
    ]


def speaker_line_cases():
    """Cases for the speaker keys (`o`, `i`): (name, lines, machine json, speaker of each line).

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
            "i: the moved text is the new speaker's, the line below keeps its own",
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


def report_case(name, expected, hljod, plugin, message, inserts):
    """Print one case; returns True when the case counts as agreeing."""
    rules = {rule for rule, _, _ in hljod}
    why = agreement(hljod, plugin)
    if rules == {"not checked"}:
        status = "NOT CHECKED" if not plugin else "FAIL"
    elif why or (expected is not None and rules != expected):
        status = "FAIL"
    else:
        status = "PASS"
    # An accepted file has new replies exactly when the case is marked [reply].
    if not hljod and (inserts > 0) != ("[reply]" in name):
        status = "FAIL"
        why.append(f"hljod accepts with {inserts} new replies")
    shown = sorted({(rule, lnum) for rule, lnum, _ in hljod}, key=str)
    got = sorted({(p["rule"], p.get("lnum")) for p in plugin}, key=str)
    print(f"{status:12} {name}: hljod={shown} nvim={got}", end="")
    if inserts:
        print(f" inserts={inserts}", end="")
    if expected is not None and rules != expected and rules != {"not checked"}:
        print(f" expected={sorted(expected)}", end="")
    print()
    if status != "PASS":
        for line in why:
            print(f"             {line}")
        print(f"             hljod says: {message[:300]}")
    return status != "FAIL"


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


def fuzz_samtal_cases(count, seed):
    """Random edits of the fixture: (name, lines, machine json, corrections, None)."""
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
            ]
        )
        line = lines[pick]
        match = re.match(r"^(\[[^\]]*\]) (.*)$", line)
        if kind == "delete":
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
    for number in range(count):
        lines = base
        for _ in range(rng.choice([1, 1, 2, 3, 4, 6])):
            lines = mutate(lines)
        lines = unicode_spaces(rng, lines)
        cases.append(
            (f"fuzz {number}", lines, raw, random_inserts(rng, raw["segments"]), None)
        )
    return cases


# Every space Python's \\s knows besides the ASCII ones (str.split("\\n") keeps them in a line).
UNICODE_SPACES = (
    ["\u00a0", "\u0085", "\u1680", "\u2028", "\u2029", "\u202f", "\u205f", "\u3000", "\x0b", "\x0c"]
    + ["\x1c", "\x1d", "\x1e", "\x1f"]
    + [chr(code) for code in range(0x2000, 0x200B)]
)


def unicode_spaces(rng, lines):
    """Some single spaces after a timestamp or a label, or between words, become Unicode spaces."""
    if rng.random() >= 0.4:
        return lines
    lines = list(lines)
    for _ in range(rng.choice([1, 1, 2, 3])):
        if not lines:
            break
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
        at += rng.choice([0.03, 0.05, 0.06, 0.12, 1.0, 2.5, 0.25, 1.25])
        text = " ".join(
            rng.choice(VOCAB) for _ in range(rng.choice([0, 1, 2, 3, 4, 5]))
        )
        if text and rng.random() < 0.15:
            text += " " + text.split()[-1]  # a repeated last word (_missing_tail)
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
            + ["strip", "word", "label", "split", "delete", "punct", "addtext", "join"]
        )
        line = lines[pick]
        head, _, body = line.partition("] ")
        if kind == "strip" and line.startswith("["):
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
            # Two sentences read as one, its last words rewritten, and a reply: a
            # rewritten sentence that may be read as the speaker change it replaces.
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


def fuzz_synthetic_cases(count, seed):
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
        lines = unicode_spaces(rng, synthetic_edit(rng, base))
        cases.append(
            (f"synthetic {number}", lines, data, synthetic_corrections(rng, data), None)
        )
    return cases


def run_fuzz(t2p, count, seed, source, tmpdir):
    """Compare on random edits; returns True when no case disagrees."""
    make = fuzz_synthetic_cases if source == "synthetic" else fuzz_samtal_cases
    cases = make(count, seed)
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
    verdicts = nvim_verdicts(manifest)
    stats = {"accepted": 0, "refused": 0, "unchecked": 0, "disagree": 0}
    tally = collections.Counter()
    reached = collections.Counter()
    for name, _, _, corrections, _ in cases:
        try:
            hljod, message, inserts = hljod_verdict(t2p, paths[name], texts[name], corrections)
        except Exception as exc:  # noqa: BLE001 (a crash in hljod is a finding, not a stop)
            hljod, message, inserts = [("crash", None, None)], repr(exc), 0
        plugin = verdicts[name]
        why = ["hljod crashed"] if hljod == [("crash", None, None)] else agreement(hljod, plugin)
        if name.startswith("untouched") and not why and (hljod or plugin):
            why = ["a file hljod.nvim wrote from the transcript was refused: " + message[:200]]
        if name.startswith("untouched"):
            reached["untouched generated files"] += 1
        rules = {rule for rule, _, _ in hljod}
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
        elif rules == {"not checked"}:
            stats["unchecked"] += 1
        else:
            stats["refused"] += 1
            tally.update(rules)
            if len(hljod) > 1:
                reached["refused with several problems"] += 1
            if any(hint for _, _, hint in hljod):
                reached["refusal naming machine words (hint)"] += 1
            if any(p["rule"] == "ambiguous_key" and p.get("kind") == "insert" for p in plugin):
                reached["refused: no key for the segment a reply follows"] += 1
    print(f"fuzz {source} seed {seed}: {count} cases, {stats}")
    print(
        "refusals by rule: "
        + ", ".join(f"{rule} {n}" for rule, n in sorted(tally.items()))
    )
    print("reached: " + ", ".join(f"{what} {n}" for what, n in sorted(reached.items())))
    return stats["disagree"] == 0


def check_chars():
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
        run = subprocess.run(
            [
                "nvim",
                "--headless",
                "--noplugin",
                "-u",
                "NONE",
                "-l",
                str(ROOT / "scripts" / "bare_words.lua"),
                str(path),
            ],
            capture_output=True,
            text=True,
            timeout=300,
            check=False,
        )
    if run.returncode != 0:
        sys.exit(f"nvim failed ({run.returncode}): {run.stderr.strip()}")
    lua = [json.loads(line) for line in run.stdout.split("\n") if line]
    # hljod's _bare_words, per word.
    def bare(word):
        return [re.sub(r"[^\w]+", "", w).casefold() or w for w in word.split()]

    wrong = [(w, bare(w), got) for w, got in zip(words, lua, strict=True) if bare(w) != got]
    print(f"{len(words)} words, {len(wrong)} differ")
    for word, want, got in wrong[:10]:
        print(f"  {word!r}: hljod {want} nvim {got}")
    return not wrong


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--hljod", required=True, help="hljod checkout holding transcript2pandoc.py"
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
        "--seed", type=int, default=1, help="seed for --fuzz (default 1)"
    )
    parser.add_argument(
        "--fuzz-source",
        choices=["samtal", "synthetic"],
        default="samtal",
        help="what --fuzz edits: the samtal fixture or synthetic transcripts",
    )
    args = parser.parse_args()
    # The hljod checkout is read only: importing it must not leave a
    # __pycache__ there (or here).
    sys.dont_write_bytecode = True
    sys.path.insert(0, args.hljod)
    import transcript2pandoc as t2p

    if args.chars:
        sys.exit(0 if check_chars() else 1)
    with tempfile.TemporaryDirectory() as tmp:
        tmpdir = Path(tmp)
        if args.fuzz:
            sys.exit(
                0
                if run_fuzz(t2p, args.fuzz, args.seed, args.fuzz_source, tmpdir)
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
                builtin_cases()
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
        verdicts = nvim_verdicts(manifest)
        ok = True
        for name, text, json_path, corrections, expected in cases:
            hljod, message, inserts = hljod_verdict(t2p, json_path, text, corrections)
            ok = report_case(name, expected, hljod, verdicts[name], message, inserts) and ok
        if not args.proof:
            ok = report_speaker_lines(t2p) and ok
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

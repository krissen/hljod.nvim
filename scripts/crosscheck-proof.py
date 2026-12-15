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
      random corrections files; every warning must be a refusal and
      every refusal hljod.nvim checks must be warned about (hljod stops at its
      first problem, so hljod.nvim may report more)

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
    ("segmentet saknar text i transkriptet", "text_added_to_empty"),
    ("saknar ordtidsstämplar", "split_without_words"),
    ("meningar men orden", "split_word_sentences"),
    ("finns 2 gånger; tvetydigt", "split_repeated_sentence"),
]
# Rules reported once for the whole file, not tied to a line.
FILE_LEVEL = {
    "empty_file",
    "corrections_global_insert",
    "corrections_ambiguous_key",
    "corrections_orphan_note",
}


def hljod_verdict(t2p, json_path, proof_text, corrections):
    """(rules, message): the rules hljod's refusal maps to, or an empty set."""
    segments = t2p.load_segments_from_json(str(json_path))
    existing = t2p.normalize_corrections(corrections) if corrections else None
    try:
        t2p.corrections_from_proof(segments, proof_text.split("\n"), existing)
    except t2p.CorrectionsError as exc:
        message = str(exc)
        # An empty file lists every segment as "saknas i korrfilen" with no further text.
        message_for_rules = message + ";"
        rules = {
            rule for fragment, rule in HLJOD_RULES if fragment in message_for_rules
        }
        return rules or {"not checked"}, message
    return set(), ""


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
    ]


def report_case(name, expected, hljod, plugin, message, plugin_lnums, hljod_lines):
    """Print one case; returns True when the case counts as agreeing."""
    if hljod == {"not checked"}:
        status = "NOT CHECKED" if not plugin else "FAIL"
    elif hljod == plugin and (expected is None or hljod == expected):
        status = "PASS"
    else:
        status = "FAIL"
    # A line-numbered problem must point at a line hljod names.
    for rule, lnum in plugin_lnums:
        if (
            lnum is not None
            and rule not in FILE_LEVEL
            and hljod_lines
            and lnum not in hljod_lines
        ):
            status = "FAIL"
    print(f"{status:12} {name}: hljod={sorted(hljod)} nvim={sorted(plugin)}", end="")
    if expected is not None and hljod != expected and hljod != {"not checked"}:
        print(f" expected={sorted(expected)}", end="")
    print()
    if status != "PASS":
        print(f"             hljod says: {message[:300]}")
    return status != "FAIL"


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
                "join",
                "split",
                "label",
                "punct",
                "blank",
                "swap",
                "malform",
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
        for _ in range(rng.choice([1, 1, 2, 3])):
            lines = mutate(lines)
        cases.append((f"fuzz {number}", lines, raw, None, None))
    return cases


VOCAB = [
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
]


def synthetic_transcript(rng):
    """A short transcript: close starts, empty texts, full/partial/no word timestamps."""
    segments = []
    at = 0.0
    for _ in range(rng.randint(2, 6)):
        at += rng.choice([0.03, 0.05, 0.06, 0.12, 1.0, 2.5, 0.25, 1.25])
        text = " ".join(
            rng.choice(VOCAB) for _ in range(rng.choice([0, 1, 2, 3, 4, 5]))
        )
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
            seg["words"] = [{"word": word} for word in text.split()]
        elif mode < 0.75:
            words = text.split()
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
    """None, or a corrections file: notes under time-column and decimal keys, an orphan key, speakers."""
    if rng.random() < 0.6:
        return None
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
    return corrections


def fuzz_synthetic_cases(count, seed):
    """Random edits of short synthetic transcripts, with random corrections files."""
    rng = random.Random(seed)
    cases = []
    for number in range(count):
        data = synthetic_transcript(rng)
        lines = synthetic_edit(rng, synthetic_proof(data))
        cases.append(
            (f"synthetic {number}", lines, data, synthetic_corrections(rng, data), None)
        )
    return cases


def fuzz_agrees(hljod, plugin):
    """Every warning is a refusal; every checked refusal is warned about."""
    if not hljod:
        return not plugin
    return hljod == {"not checked"} or hljod <= plugin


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
    for name, _, _, corrections, _ in cases:
        try:
            hljod, message = hljod_verdict(t2p, paths[name], texts[name], corrections)
        except Exception as exc:  # noqa: BLE001 (a crash in hljod is a finding, not a stop)
            hljod, message = {"crash"}, repr(exc)
        plugin = {problem["rule"] for problem in verdicts[name]}
        if "crash" in hljod or not fuzz_agrees(hljod, plugin):
            stats["disagree"] += 1
            print(
                f"FAIL {name}: hljod={sorted(hljod)} nvim={sorted(plugin)}\n     hljod says: {message[:300]}"
            )
            print(texts[name])
        elif not hljod:
            stats["accepted"] += 1
        elif hljod == {"not checked"}:
            stats["unchecked"] += 1
        else:
            stats["refused"] += 1
            tally.update(hljod)
    print(f"fuzz {source} seed {seed}: {count} cases, {stats}")
    print(
        "refusals by rule: "
        + ", ".join(f"{rule} {n}" for rule, n in sorted(tally.items()))
    )
    return stats["disagree"] == 0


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
            hljod, message = hljod_verdict(t2p, json_path, text, corrections)
            problems = verdicts[name]
            plugin = {problem["rule"] for problem in problems}
            plugin_lnums = [
                (problem["rule"], problem.get("lnum")) for problem in problems
            ]
            hljod_lines = {int(n) for n in re.findall(r"rad (\d+)", message)}
            ok = (
                report_case(
                    name, expected, hljod, plugin, message, plugin_lnums, hljod_lines
                )
                and ok
            )
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

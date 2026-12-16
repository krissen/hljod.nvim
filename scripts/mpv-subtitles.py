#!/usr/bin/env python3
"""Draw lines of subtitle text with mpv, to see what it takes for markup.

  python3 -I scripts/mpv-subtitles.py OUTDIR [--raw] [TEXT ...]

Every TEXT (default: one of each mark) becomes a cue and a picture in OUTDIR, 00.png and up, drawn by
mpv without a window. The text goes through parser.srt_as_typed, as the revised srt does; --raw leaves
it as it is, which shows what mpv does on its own. For each cue mpv's `sub-text` is printed too, but the
picture is what to trust: `sub-text` leaves out every {...}, also an escaped one that is drawn.
"""

import argparse
import json
import os
import pathlib
import socket
import subprocess
import tempfile
import time

DEFAULT = [
    "a <laughs> b",
    "a <b>bold</b> c",
    "a {soft} b",
    r"a {\b1}bold b",
    "a *so* ↑so↑ ↓so↓ b",
    "a .. (2 s) ( ) = b",
    r"a \N b \h c",
    "a [hesitantly:] < b > c",
]
SECONDS = 2
ROOT = pathlib.Path(__file__).resolve().parent.parent


def as_typed(text):
    """parser.srt_as_typed of this checkout."""
    code = 'io.write(require("hljod.parser").srt_as_typed(io.read("*a")))'
    command = ["nvim", "--headless", "-u", "NONE", "--cmd", f"set rtp^={ROOT}", "-c", f"lua {code}", "-c", "qa!"]
    return subprocess.run(command, input=text.encode(), capture_output=True, check=True, timeout=20).stdout.decode()


class Mpv:
    """An mpv of our own, spoken to over its socket."""

    def __init__(self, srt, seconds, folder):
        self.path = os.path.join(folder, "s")
        options = ["--no-config", "--vo=null", "--ao=null", "--pause", "--keep-open", "--no-terminal"]
        options += ["--sub-font-size=180", "--sub-margin-y=200", f"--sub-file={srt}", f"--input-ipc-server={self.path}"]
        self.process = subprocess.Popen(
            ["mpv", *options, f"av://lavfi:color=c=gray:s=1000x120:d={seconds}"], stdin=subprocess.DEVNULL
        )
        self.rest = b""
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(5)

    def __enter__(self):
        for _ in range(50):
            try:
                self.socket.connect(self.path)
                return self
            except OSError:
                time.sleep(0.1)
        self.__exit__()
        raise SystemExit("mpv did not start")

    def __exit__(self, *_):
        self.socket.close()
        self.process.terminate()
        try:
            self.process.wait(5)
        except subprocess.TimeoutExpired:
            self.process.kill()

    def command(self, *words):
        self.socket.sendall(json.dumps({"command": words, "request_id": 1}).encode() + b"\n")
        while True:
            while b"\n" not in self.rest:
                self.rest += self.socket.recv(65536)
            line, self.rest = self.rest.split(b"\n", 1)
            answer = json.loads(line)
            if answer.get("request_id") == 1:
                return answer.get("data")


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("outdir", type=pathlib.Path)
    options.add_argument("--raw", action="store_true")
    options.add_argument("text", nargs="*", default=DEFAULT)
    args = options.parse_args()
    args.outdir.mkdir(parents=True, exist_ok=True)
    outdir = args.outdir.resolve()
    cues = []
    for number, text in enumerate(args.text):
        times = [f"00:{at // 60:02d}:{at % 60:02d},000" for at in (number * SECONDS, (number + 1) * SECONDS)]
        cues.append(f"{number + 1}\n{times[0]} --> {times[1]}\n{text}\n")
    srt = "\n".join(cues)
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder, "a.srt")
        path.write_text(srt if args.raw else as_typed(srt), encoding="utf-8")
        with Mpv(path, len(cues) * SECONDS, folder) as mpv:
            time.sleep(1)
            for number, text in enumerate(args.text):
                mpv.command("seek", number * SECONDS + 1, "absolute+exact")
                time.sleep(0.4)
                mpv.command("screenshot-to-file", str(outdir / f"{number:02d}.png"), "subtitles")
                print(f"{number:02d}.png  typed {text!r}  sub-text {mpv.command('get_property', 'sub-text')!r}")


if __name__ == "__main__":
    main()

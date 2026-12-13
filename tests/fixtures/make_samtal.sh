#!/bin/sh
# Recreates tests/fixtures/samtal/samtal.mp3 from samtal/manus.tsv with
# macOS say (the voices Klara and Oskar) and ffmpeg.
#
# The transcription (samtal_raw.json, samtal.srt, samtal_proof.txt) is an
# external run on 2026-12-11 with KBLab/kb-whisper-large and is committed
# as-is — this script only recreates the audio.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/samtal"
script="$src/manus.tsv"
out="$src/samtal.mp3"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

: > "$tmp/list.txt"
n=0
while IFS="$(printf '\t')" read -r speaker text; do
  n=$((n + 1))
  case "$speaker" in
    Klara) voice="Klara" ;;
    Oskar) voice="Oskar" ;;
    *) echo "unknown speaker: $speaker" >&2; exit 1 ;;
  esac
  part=$(printf "%s/part%03d.aiff" "$tmp" "$n")
  say -v "$voice" -o "$part" "$text"
  printf "file '%s'\n" "$part" >> "$tmp/list.txt"
done < "$script"

ffmpeg -y -v error -f concat -safe 0 -i "$tmp/list.txt" -c:a libmp3lame -b:a 192k "$out"
echo "wrote $out"

#!/bin/sh
# Återskapar tests/fixtures/samtal/samtal.mp3 ur samtal/manus.tsv med
# macOS say (rösterna Klara och Oskar) och ffmpeg.
#
# Transkriptionen (samtal_raw.json, samtal.srt, samtal_proof.txt) är en
# extern körning på noden med KBLab/kb-whisper-large 2026-12-11 och
# committas som den är — detta skript återskapar bara ljudet.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/samtal"
manus="$src/manus.tsv"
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
    *) echo "okänd talare: $speaker" >&2; exit 1 ;;
  esac
  part=$(printf "%s/part%03d.aiff" "$tmp" "$n")
  say -v "$voice" -o "$part" "$text"
  printf "file '%s'\n" "$part" >> "$tmp/list.txt"
done < "$manus"

ffmpeg -y -v error -f concat -safe 0 -i "$tmp/list.txt" -c:a libmp3lame -b:a 192k "$out"
echo "skrev $out"

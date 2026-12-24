#!/bin/bash
# Turns a two-sided script into them.wav and me.wav, silent while the other side talks.
# Usage: Tests/make-call-audio.sh <script.txt> <english|hebrew|hindi> <output folder>
set -euo pipefail
script=$1; language=$2; out=$3
case $language in
  hebrew) them=Carmit; me=Carmit ;;
  hindi) them=Lekha; me=Lekha ;;  # macOS's Hindi voice; add it in System Settings > Accessibility > Spoken Content.
  *) them=Samantha; me=Daniel ;;
esac
mkdir -p "$out"; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
n=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  n=$((n + 1)); speaker=${line%%:*}; text=${line#*: }
  say -v "${!speaker}" -o "$tmp/$(printf %03d $n)-$speaker.wav" --data-format=LEI16@48000 "$text"
done < "$script"
/usr/bin/python3 - "$tmp" "$out" <<'P'
import glob, os, sys, wave
gap = bytes(2 * 48_000 * 12 // 10)  # 1.2 s between turns
tracks = {"them": b"", "me": b""}
for path in sorted(glob.glob(sys.argv[1] + "/*.wav")):
    with wave.open(path) as w: audio = w.readframes(w.getnframes())
    speaker = path.rsplit("-", 1)[1][:-4]
    for name in tracks: tracks[name] += (audio if name == speaker else bytes(len(audio))) + gap
for name, audio in tracks.items():
    with wave.open(f"{sys.argv[2]}/{name}.wav", "w") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48_000); w.writeframes(audio)
print(len(tracks["them"]) // 96_000 + 1)
P

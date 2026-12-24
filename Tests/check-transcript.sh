#!/bin/bash
# Compares a Baruch transcript with the script that was played: speakers, order and words.
# Usage: Tests/check-transcript.sh <script.txt> <transcript.txt>
/usr/bin/python3 - "$1" "$2" <<'P'
import re, sys
NUMBERS = {"1": "one", "2": "two"}
# Devanagari vowel signs aren't \w in Python, so its letters and signs are listed; the danda (।) ends a sentence.
words = lambda t: [NUMBERS.get(w, w) for w in re.findall(r"(?:[^\W_]|[\u0900-\u0963\u0966-\u097F])+(?:'\w+)?", t.lower())]
def turns(lines):  # Joins consecutive lines by the same speaker.
    out = []
    for speaker, text in lines:
        if out and out[-1][0] == speaker: out[-1][1] += words(text)
        else: out.append([speaker, words(text)])
    return out
def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1]
want = turns([l.strip().split(": ", 1) for l in open(sys.argv[1]) if l.strip()])
text = open(sys.argv[2]).read()
got = turns([(m[1].lower(), m[2]) for m in re.finditer(r"^\[[^\]]*\] (Me|Them): (.*)$", text, re.M)])
total = sum(len(w) for _, w in want)
same = [s for s, _ in want] == [s for s, _ in got]
errors = sum(distance(w, g) for (_, w), (_, g) in zip(want, got)) if same else None
print(f"speakers and order: {'ok' if same else 'WRONG'}")
if same: print(f"words wrong: {errors} of {total} ({100 * errors / total:.0f}%)")
ok = same and errors / total <= 0.15 and "ERROR:" not in text
print("PASS" if ok else "FAIL")
sys.exit(not ok)
P

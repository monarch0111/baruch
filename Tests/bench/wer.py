#!/usr/bin/env python3
"""Word error rate of a transcript against a reference, after removing punctuation and quotes.
usage: wer.py reference.txt hypothesis.txt [--show]"""
import re, sys, unicodedata

def words(text):
    text = unicodedata.normalize("NFKC", text)
    text = re.sub(r"[\u0591-\u05C7\u200e\u200f\u202a-\u202e]", "", text)  # niqqud, direction marks
    text = re.sub(r"[\"'״׳”“’‘`]", "", text)
    text = re.sub(r"[^\w%]+", " ", text.lower())
    return text.split()

def align(ref, hyp):
    rows = [list(range(len(hyp) + 1))]
    for i, r in enumerate(ref, 1):
        row = [i]
        for j, h in enumerate(hyp, 1):
            row.append(min(rows[-1][j] + 1, row[-1] + 1, rows[-1][j - 1] + (r != h)))
        rows.append(row)
    i, j, pairs = len(ref), len(hyp), []
    while i or j:
        if i and j and rows[i][j] == rows[i - 1][j - 1] + (ref[i - 1] != hyp[j - 1]):
            pairs.append((ref[i - 1], hyp[j - 1])); i -= 1; j -= 1
        elif i and rows[i][j] == rows[i - 1][j] + 1:
            pairs.append((ref[i - 1], None)); i -= 1
        else:
            pairs.append((None, hyp[j - 1])); j -= 1
    return rows[-1][-1], pairs[::-1]

if __name__ == "__main__":
    ref, hyp = (words(open(p, encoding="utf-8").read()) for p in sys.argv[1:3])
    errors, pairs = align(ref, hyp)
    print(f"WER {100 * errors / len(ref):.1f}%  ({errors} errors in {len(ref)} words)")
    if "--show" in sys.argv:
        for r, h in pairs:
            if r != h: print(f"  {r or '-'}  ->  {h or '-'}")

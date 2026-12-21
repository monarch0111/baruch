#!/usr/bin/env python3
"""Turns AMI Meeting Corpus manual annotations into Baruch transcripts, for the meeting replay benchmark.

usage: ami_to_transcript.py AMI_MANUAL_DIR OUT_DIR MEETING [MEETING...] [--me LETTER]

AMI_MANUAL_DIR is the unzipped "AMI manual annotations" (ami_public_manual_1.6.2.zip, CC BY 4.0) from
https://groups.inf.ed.ac.uk/ami/download/ . For each meeting it writes OUT_DIR/MEETING.txt with lines like
"[10:00:32] Them: Okay. Good morning everybody." and OUT_DIR/MEETING.speakers.json with the true speaker, role, start and
end of every line, and the dialogue acts in it (for checking the question judge, and for a speaker naming test).

One speaker becomes "Me": the one most often asked something (an AMI "elicit" dialogue act) addressed to them alone, or
when a meeting has no addressee annotations, the one who most often speaks right after someone else asks. Everyone else
is "Them". Lines follow the AMI segments, split at sentence ends so a line covers at most about 8 seconds, as live speech
recognition would deliver it. The transcripts are data: keep them in Tests/bench/data, which git ignores.
"""
import json, os, re, sys, xml.etree.ElementTree as ET
from collections import Counter

NITE = "{http://nite.sourceforge.net/}"
ELICIT = {"el.inf", "el.sug", "el.ass", "el.und"}
MAX_LINE = 8.0
BASE = 10 * 3600  # the call starts at 10:00:00


def number(word_id):
    return int(re.search(r"(\d+)$", word_id).group(1))


def ranges(element):
    """Word numbers covered by an element's nite:child links."""
    for child in element.iter(NITE + "child"):
        ids = re.findall(r"id\(([^)]+)\)", child.get("href"))
        yield number(ids[0]), number(ids[-1])


def da_types(root):
    types = {}
    for element in ET.parse(os.path.join(root, "ontologies", "da-types.xml")).iter():
        if element.get(NITE + "id") and element.get("name"):
            types[element.get(NITE + "id")] = element.get("name")
    return types


def roles(root, meeting):
    found = {}
    for m in ET.parse(os.path.join(root, "corpusResources", "meetings.xml")).getroot():
        if m.get("observation") == meeting:
            for speaker in m:
                found[speaker.get("nxt_agent")] = speaker.get("role")
    return found


def speaker_data(root, meeting, letter, types):
    words = {}
    for w in ET.parse(os.path.join(root, "words", f"{meeting}.{letter}.words.xml")).getroot():
        if w.tag != "w" or w.get("starttime") is None:
            continue
        words[number(w.get(NITE + "id"))] = {
            "start": float(w.get("starttime")), "end": float(w.get("endtime") or w.get("starttime")),
            "text": w.text or "", "punc": w.get("punc") == "true"}
    segments = []
    for s in ET.parse(os.path.join(root, "segments", f"{meeting}.{letter}.segments.xml")).getroot():
        for a, b in ranges(s):
            segments.append([n for n in range(a, b + 1) if n in words])
    acts = []  # (first word, last word, type, addressee)
    path = os.path.join(root, "dialogueActs", f"{meeting}.{letter}.dialog-act.xml")
    if os.path.exists(path):
        for d in ET.parse(path).getroot():
            pointer = d.find(NITE + "pointer")
            kind = types.get(re.search(r"id\(([^)]+)\)", pointer.get("href")).group(1)) if pointer is not None else None
            for a, b in ranges(d):
                acts.append((a, b, kind, d.get("addressee")))
    return words, segments, acts


def join(tokens):
    text = ""
    for t in tokens:
        text += t["text"] if t["punc"] or not text else " " + t["text"]
    return text.strip()


def lines_for(words, segment):
    """Splits a segment at sentence ends so no line runs much past MAX_LINE seconds."""
    tokens = [words[n] | {"n": n} for n in segment]
    current = []
    for t in tokens:
        current.append(t)
        spoken = [x for x in current if not x["punc"]]
        if t["punc"] and t["text"] in ".?!" and spoken and spoken[-1]["end"] - spoken[0]["start"] >= MAX_LINE * 0.6:
            yield current
            current = []
        elif spoken and spoken[-1]["end"] - spoken[0]["start"] >= MAX_LINE * 1.5 and t["text"] in ",":
            yield current
            current = []
    if any(not x["punc"] for x in current):
        yield current


def convert(root, meeting, out, me=None):
    types = da_types(root)
    role = roles(root, meeting)
    letters = sorted(role)
    lines, acts = [], []
    for letter in letters:
        words, segments, speaker_acts = speaker_data(root, meeting, letter, types)
        for a, b, kind, addressee in speaker_acts:
            spoken = [words[n] for n in range(a, b + 1) if n in words and not words[n]["punc"]]
            if spoken:
                acts.append({"speaker": letter, "type": kind, "addressee": addressee, "start": spoken[0]["start"],
                             "first": a, "last": b, "text": join([words[n] for n in range(a, b + 1) if n in words])})
        for segment in segments:
            for chunk in lines_for(words, segment):
                spoken = [t for t in chunk if not t["punc"]]
                text = join(chunk)
                if not spoken or not re.search(r"\w", text):
                    continue
                numbers = {t["n"] for t in chunk}
                inside = [x for x in speaker_acts if x[0] in numbers or x[1] in numbers or (x[0] < min(numbers) and x[1] > max(numbers))]
                lines.append({"speaker": letter, "role": role[letter], "start": spoken[0]["start"], "end": spoken[-1]["end"],
                              "text": text, "acts": [{"type": k, "addressee": ad} for _, _, k, ad in inside]})
    lines.sort(key=lambda l: l["start"])
    acts.sort(key=lambda a: a["start"])

    # Who gets asked the most.
    asked = Counter()
    has_addressees = any(a["addressee"] for a in acts)
    for i, a in enumerate(acts):
        if a["type"] not in ELICIT:
            continue
        if has_addressees:
            if a["addressee"] and "," not in a["addressee"]:
                asked[a["addressee"]] += 1
        else:
            reply = next((b for b in acts[i + 1:] if b["speaker"] != a["speaker"] and b["type"] not in ("bck", "stl", "fra")), None)
            if reply:
                asked[reply["speaker"]] += 1
    me = me or (asked.most_common(1)[0][0] if asked else letters[0])

    first = lines[0]["start"]
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, f"{meeting}.txt"), "w") as f:
        f.write(f"# AMI Meeting Corpus {meeting} (CC BY 4.0, https://groups.inf.ed.ac.uk/ami/). Real meeting, manual transcript.\n")
        f.write(f"# Me is speaker {me} ({role[me]}). Them is " + ", ".join(f"{l} ({role[l]})" for l in letters if l != me) + ".\n")
        f.write("# Roles: PM project manager, ID industrial designer, UI user interface designer, ME marketing expert.\n")
        for l in lines:
            t = int(BASE + l["start"] - first)
            l["call_start"] = round(l["start"] - first, 2)
            l["call_end"] = round(l["end"] - first, 2)
            who = "Me" if l["speaker"] == me else "Them"
            f.write(f"[{t // 3600:02d}:{t % 3600 // 60:02d}:{t % 60:02d}] {who}: {l['text']}\n")
    with open(os.path.join(out, f"{meeting}.speakers.json"), "w") as f:
        json.dump({"meeting": meeting, "source": "AMI Meeting Corpus manual annotations 1.6.2, CC BY 4.0",
                   "offset": round(first, 2), "me": me, "roles": role, "asked_alone": dict(asked),
                   "lines": [{"line": i, "speaker": l["speaker"], "role": l["role"], "me": l["speaker"] == me,
                              "start": l["call_start"], "end": l["call_end"], "text": l["text"], "acts": l["acts"]}
                             for i, l in enumerate(lines)]}, f, indent=1)
    print(f"{meeting}: {len(lines)} lines, {lines[-1]['end'] - first:.0f} s, Me = {me} ({role[me]}), asked alone: {dict(asked)}")


if __name__ == "__main__":
    args = sys.argv[1:]
    me = None
    if "--me" in args:
        i = args.index("--me")
        me = args[i + 1]
        del args[i:i + 2]
    if len(args) < 3:
        sys.exit(__doc__)
    for meeting in args[2:]:
        convert(args[0], meeting, args[1], me)

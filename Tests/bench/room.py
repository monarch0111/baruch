#!/usr/bin/env python3
"""Room benchmark: with several people at one microphone, are the user's own lines told from the others'?

usage: room.py [--data Tests/bench/data] [--other 0.6] [--sweep]

Uses the embeddings voices.py keeps in DATA/voices. Each person in turn is the user, sharing the microphone with the
others of that meeting. The voices are grouped by the app's code (voice-groups); the rules after that repeat
SpeakerLabels.userVoice and roomVoices (the app names nobody without a stored voice; --sweep also shows
guessing by who was heard most). "Stored" means the user's voice is known, here from the first third of their
lines (left out of the score), as it would be from earlier calls.
  taken   the user's lines shown as someone else in the room (the worst mistake)
  caught  other people's lines shown as someone in the room (the rest stay "Me")
  alone   the user's lines shown as someone else when nobody else is there
"""
import argparse, json, math, os, subprocess, tempfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
BINARY = os.path.join(os.path.dirname(os.path.dirname(HERE)), ".build", "debug", "voice-groups")
IS_USER, ROOM_SECONDS = 0.5, 20


def unit(v):
    n = math.sqrt(sum(x * x for x in v)) or 1
    return [x / n for x in v]


def direction(clips):
    total = [0.0] * len(clips[0]["embedding"])
    for c in clips:
        w = min(c["seconds"], 10)
        for i, x in enumerate(unit(c["embedding"])):
            total[i] += x * w
    return unit(total)


def alike(a, b):
    return sum(x * y for x, y in zip(a, b))


def voices_of(clips):
    with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
        json.dump(clips, f)
        f.flush()
        out = subprocess.run([BINARY, "group", f.name], check=True, capture_output=True, text=True).stdout
    given = {int(k): v for k, v in json.loads(out).items()}
    groups = defaultdict(list)
    for c in clips:
        if given.get(c["line"]) is not None:
            groups[given[c["line"]]].append(c)
    return given, {v: (direction(cs), sum(c["seconds"] for c in cs)) for v, cs in groups.items()}


def room(voices, stored, other):
    if not voices:
        return set()
    user = max(voices, key=lambda v: voices[v][1])
    if stored:
        best = max(voices, key=lambda v: alike(voices[v][0], stored))
        if alike(voices[best][0], stored) >= IS_USER:
            user = best
    if voices[user][1] < 5:
        return set()
    return {v for v, (d, s) in voices.items() if v != user and s >= ROOM_SECONDS and alike(d, voices[user][0]) < other
            and (stored is None or alike(d, stored) < other)}


def prepare(case):
    folder, meeting, user = case
    truth = {l["line"]: l["speaker"] for l in json.load(open(f"{folder}/{meeting}.speakers.json"))["lines"]}
    clips = json.load(open(f"{folder}/{meeting}.campplus.embeddings.json"))
    mine = [c for c in clips if truth[c["line"]] == user]
    learn = {c["line"] for c in mine[:len(mine) // 3]}
    rest = [c for c in clips if c["line"] not in learn]
    known = [c for c in mine if c["line"] in learn and c["seconds"] >= 1]
    alone = [c for c in mine if c["line"] not in learn]
    return meeting, user, truth, direction(known) if known else None, (rest, *voices_of(rest)), (alone, *voices_of(alone))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--data", default=os.path.join(HERE, "data"))
    parser.add_argument("--other", type=float, default=0.6)
    parser.add_argument("--sweep", action="store_true")
    args = parser.parse_args()
    folder = os.path.join(args.data, "voices")
    cases = []
    for f in sorted(os.listdir(folder)):
        if f.endswith(".campplus.embeddings.json"):
            m = f.split(".")[0]
            lines = json.load(open(f"{folder}/{m}.speakers.json"))["lines"]
            cases += [(folder, m, p) for p in sorted({l["speaker"] for l in lines if not l["me"]})]
    with ThreadPoolExecutor(4) as pool:
        ready = list(pool.map(prepare, cases))
    for other in (0.5, 0.6, 0.7) if args.sweep else (args.other,):
        for known in (True,) if not args.sweep else (False, True):
            n = defaultdict(int)
            for meeting, user, truth, stored, (rest, given, voices), (alone, given1, voices1) in ready:
                stored = stored if known else None
                others = room(voices, stored, other)
                for c in rest:
                    kind = "mine" if truth[c["line"]] == user else "theirs"
                    n[kind] += 1
                    n[kind + " shown"] += given.get(c["line"]) in others
                others = room(voices1, stored, other)
                n["alone"] += len(alone)
                wrong = sum(given1.get(c["line"]) in others for c in alone)
                n["alone shown"] += wrong
                n["alone calls"] += wrong > 0
            print(f"other<{other:.2f} {'stored' if known else 'most heard':10}: taken {n['mine shown'] / n['mine']:.1%}  "
                  f"caught {n['theirs shown'] / n['theirs']:.1%}  alone {n['alone shown'] / n['alone']:.1%} "
                  f"({n['alone calls']} of {len(ready)} calls)")


if __name__ == "__main__":
    main()

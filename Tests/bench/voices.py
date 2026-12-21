#!/usr/bin/env python3
"""Voice grouping benchmark: does Baruch tell the other side's speakers apart by voice?

usage: voices.py --audio DIR [--data Tests/bench/data] [--model campplus|wespeaker] [--sweep] [MEETING...]

For each AMI meeting with a sidecar in DATA/voices/MEETING.speakers.json (made by ami_to_transcript.py) and its
recording in AUDIO/MEETING.wav (the AMI "Mix-Headset" file, CC BY 4.0, from
https://groups.inf.ed.ac.uk/ami/download/ ; keep recordings out of the repo, and delete them when done), every Them
line is cut from the recording and turned into a voice embedding on the device (the voice-groups executable, the
app's own BaruchVoices code). Embeddings are kept in DATA/voices/MEETING.MODEL.embeddings.json.

The lines are then grouped one by one, as the app would during the call, and scored:
  purity    of the lines given a voice, the share whose voice is mostly that same person
  together  of each person's lines, the share in that person's biggest voice (1.0 = never split)
  no voice  lines too short to tell
  voices    voices made, against the true number of people on the other side
--sweep tries several thresholds and prints them all.

It also writes DATA/voices/MEETING.labels.json, the voice label of every line as the app would show it (a line too short
to tell takes the voice of the Them line right before it), for speakers.py --modes audio.
"""
import argparse, json, os, subprocess, sys
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
BINARY = os.path.join(ROOT, ".build", "debug", "voice-groups")


def embed(meeting, sidecar, audio, folder, model):
    out = os.path.join(folder, f"{meeting}.{model}.embeddings.json")
    if os.path.exists(out):
        return out
    # Line times count from the first word; the recording starts earlier.
    offset = sidecar["offset"]
    spans = [{"line": l["line"], "start": l["start"] + offset, "end": l["end"] + offset} for l in sidecar["lines"] if not l["me"]]
    path = os.path.join(folder, f"{meeting}.spans.json")
    json.dump(spans, open(path, "w"))
    subprocess.run([BINARY, "embed", "--model", model, os.path.join(audio, f"{meeting}.wav"), path, out], check=True)
    return out


def group(embeddings, join, merge, shortest):
    result = subprocess.run([BINARY, "group", "--join", str(join), "--merge", str(merge), "--shortest", str(shortest),
                             embeddings], check=True, capture_output=True, text=True)
    return {int(k): v for k, v in json.loads(result.stdout).items()}


def score(sidecar, voices):
    truth = {l["line"]: l["speaker"] for l in sidecar["lines"] if not l["me"]}
    given = {line: v for line, v in voices.items() if v is not None}
    by_voice = defaultdict(Counter)
    for line, v in given.items():
        by_voice[v][truth[line]] += 1
    pure = sum(c.most_common(1)[0][1] for c in by_voice.values())
    by_person = defaultdict(Counter)
    for line, v in given.items():
        by_person[truth[line]][v] += 1
    together = sum(c.most_common(1)[0][1] for c in by_person.values())
    return {
        "purity": pure / max(len(given), 1),
        "together": together / max(len(given), 1),
        "no voice": 1 - len(given) / max(len(truth), 1),
        "voices": len(by_voice),
        "people": len(set(truth.values())),
    }


def labels(sidecar, voices):
    """The label of every line as the app shows it: "Me", "Voice N", or for a short line the Them voice before it."""
    out, last = {}, None
    for l in sidecar["lines"]:
        if l["me"]:
            out[l["line"]] = "Me"
            continue
        v = voices.get(l["line"])
        if v is None:
            label = last or f"Line {l['line']}"
        else:
            label = f"Voice {v}"
            last = label
        out[l["line"]] = label
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--data", default=os.path.join(HERE, "data"))
    parser.add_argument("--audio", required=True)
    parser.add_argument("--model", default="campplus")
    parser.add_argument("--join", type=float, default=None)
    parser.add_argument("--merge", type=float, default=None)
    parser.add_argument("--shortest", type=float, default=1.0)
    parser.add_argument("--sweep", action="store_true")
    parser.add_argument("meetings", nargs="*")
    args = parser.parse_args()
    folder = os.path.join(args.data, "voices")
    meetings = args.meetings or sorted(f[:-len(".speakers.json")] for f in os.listdir(folder) if f.endswith(".speakers.json"))
    meetings = [m for m in meetings if os.path.exists(os.path.join(args.audio, f"{m}.wav"))]
    sidecars = {m: json.load(open(os.path.join(folder, f"{m}.speakers.json"))) for m in meetings}
    files = {m: embed(m, sidecars[m], args.audio, folder, args.model) for m in meetings}

    defaults = {"campplus": (0.5, 0.8), "wespeaker": (0.55, 0.7)}[args.model]
    join = args.join if args.join is not None else defaults[0]
    merge = args.merge if args.merge is not None else defaults[1]
    settings = [(j, mg) for j in (0.35, 0.4, 0.45, 0.5, 0.55, 0.6, 0.65) for mg in (0.55, 0.6, 0.65, 0.7, 0.8) if mg >= j] \
        if args.sweep else [(join, merge)]
    for j, mg in settings:
        rows = {m: score(sidecars[m], group(files[m], j, mg, args.shortest)) for m in meetings}
        mean = {k: sum(r[k] for r in rows.values()) / len(rows) for k in ("purity", "together", "no voice")}
        print(f"join {j:.2f} merge {mg:.2f}: purity {mean['purity']:.1%} together {mean['together']:.1%} "
              f"no voice {mean['no voice']:.1%}  voices/people " +
              " ".join(f"{rows[m]['voices']}/{rows[m]['people']}" for m in meetings))
        if not args.sweep:
            for m in meetings:
                r = rows[m]
                print(f"  {m:8} purity {r['purity']:.1%} together {r['together']:.1%} no voice {r['no voice']:.1%} "
                      f"voices {r['voices']} of {r['people']} people")
                voices = group(files[m], j, mg, args.shortest)
                json.dump(labels(sidecars[m], voices), open(os.path.join(folder, f"{m}.labels.json"), "w"))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Speaker naming benchmark: how many "Them" lines get the right person's name from what was said (clue 2).

usage: speakers.py [--data Tests/bench/data] [--modes voices,turns] [--jobs 4] [--fresh] [MEETING...]

Reads AMI Meeting Corpus sidecars, DATA/ami/MEETING.speakers.json, made by ami_to_transcript.py from the AMI manual
annotations (CC BY 4.0). They hold the true speaker of every line. The people in AMI meetings play roles and introduce
themselves in the first meeting of each series; NAMES below is what they said, so the true name of every line is known
for the series listed there. Lines of someone whose name was never said have no true name: any name given to them is
wrong.

Each meeting is run through the app's own naming code (the name-speakers executable, BaruchNotes.SpeakerNamer) with the
other speakers' names as the participant list and the "Me" speaker's name as the user's name, in two modes:
  voices  every Them speaker is one label ("Speaker A"), as if voices were grouped perfectly on the device
  turns   every run of lines by one Them speaker is its own label, as if there were no voice grouping at all
and scores each Them line as correct, wrong or unnamed. Replies are kept in DATA/results-speakers (git ignores DATA),
so a rerun only scores, unless --fresh. Every run that asks Claude uses your Claude plan.

DATA/interviews/en-work.txt (a GitLab meeting with no per-line speakers) is run in turns mode and its names printed,
to be checked by hand.
"""
import argparse, json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))

# Series -> role -> the name that person gave in the kick-off meeting (the "a" meeting).
NAMES = {
    "ES2002": {"PM": "Laura", "ID": "David", "UI": "Craig", "ME": "Andrew"},
    "ES2006": {"PM": "Jen", "ID": "Gaurav", "UI": "Maarika", "ME": "Cat"},
    "ES2008": {"PM": "Rose Lindgren", "ID": "Alima Bucciantini", "UI": "Iain", "ME": "Jessy"},
    "ES2009": {"PM": "Marty", "ID": "Nathan", "UI": "Ron", "ME": "Sarah"},
    "ES2011": {"PM": "Abigail Claflin", "ID": "Krista", "UI": "Stephanie", "ME": "Chiara"},
    "ES2014": {"PM": "Alastair", "ID": "Nick", "UI": "Louisa", "ME": "Robin"},
    "ES2015": {"PM": "Heather", "ID": "Poppy", "UI": "Tara", "ME": "Genevieve"},
    "IS1003": {"PM": "Ada Longmund"},
    "IS1005": {"PM": "Fabien Cardinaux", "ID": "Petre", "UI": "Hamed Getabdar", "ME": "Bob Morris"},
    "IS1008": {"PM": "Shrida Daseri", "ID": "Christine", "UI": "Agnes", "ME": "Ed"},
    "TS3005": {},
    "TS3012": {"PM": "Mark", "ID": "Xavier Juergens", "UI": "Nick Broer", "ME": "Dirk Meinfeld"},
}

EN_WORK = {
    "userName": "Eric Johnson",
    "participants": ["Sid", "Lily", "Christopher", "Mek", "Craig", "Steve", "Christie"],
}


def letters():
    n = 0
    while True:
        n += 1
        label, k = "", n
        while k:
            k, r = divmod(k - 1, 26)
            label = chr(65 + r) + label
        yield "Speaker " + label


def labelled(lines, mode):
    """The input for name-speakers, and the label of every line."""
    labels, names, previous = [], {}, None
    fresh = letters()
    for line in lines:
        if line["me"]:
            label = "Me"
        elif mode == "voices":
            label = names.setdefault(line["speaker"], next(fresh))
        else:
            label = labels[-1] if previous == line["speaker"] else next(fresh)
        previous = line["speaker"]
        labels.append(label)
    return labels


def run(name, payload, out, fresh, binary):
    if os.path.exists(out) and not fresh:
        return json.load(open(out))
    path = out.replace(".json", ".input.json")
    json.dump(payload, open(path, "w"), indent=1)
    result = subprocess.run([binary, path], capture_output=True, text=True, timeout=900)
    if result.returncode != 0:
        print(f"{name}: {result.stderr.strip()}", file=sys.stderr)
        return None
    reply = json.loads(result.stdout)
    json.dump(reply, open(out, "w"), indent=1)
    return reply


RULES = {"names": "checked (introduction, or named in 2 lines)", "lenient": "checked, named in 1 line is enough",
         "proposed": "Claude alone, no checks"}


def score(meeting, sidecar, mode, reply, rule="names"):
    truth = NAMES.get(meeting[:6], {})
    lines = sidecar["lines"]
    labels = labelled(lines, mode)
    given = {}
    for n in reply.get(rule, []):
        given.setdefault(n["label"], n["name"])
    counts = {"correct": 0, "wrong": 0, "unnamed": 0, "lines": 0, "no_true_name": 0}
    mistakes = []
    for line, label in zip(lines, labels):
        if line["me"]:
            continue
        counts["lines"] += 1
        true = truth.get(line["role"])
        if true is None:
            counts["no_true_name"] += 1
        name = given.get(label)
        if name is None:
            counts["unnamed"] += 1
        elif true is not None and name.lower() == true.lower():
            counts["correct"] += 1
        else:
            counts["wrong"] += 1
            mistakes.append((label, name, true))
    return counts, sorted(set(mistakes))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("meetings", nargs="*")
    parser.add_argument("--data", default=os.path.join(HERE, "data"))
    parser.add_argument("--modes", default="voices,turns")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--fresh", action="store_true")
    args = parser.parse_args()

    subprocess.run(["swift", "build", "--product", "name-speakers"], cwd=ROOT, check=True, capture_output=True)
    binary = os.path.join(ROOT, ".build", "debug", "name-speakers")
    ami = os.path.join(args.data, "ami")
    results = os.path.join(args.data, "results-speakers")
    os.makedirs(results, exist_ok=True)
    meetings = args.meetings or sorted(f[:-len(".speakers.json")] for f in os.listdir(ami) if f.endswith(".speakers.json"))
    modes = args.modes.split(",")

    jobs = []
    for meeting in meetings:
        sidecar = json.load(open(os.path.join(ami, f"{meeting}.speakers.json")))
        truth = NAMES.get(meeting[:6], {})
        me_role = sidecar["roles"][sidecar["me"]]
        participants = [truth[r] for r in sorted(truth) if r != me_role]
        for mode in modes:
            labels = labelled(sidecar["lines"], mode)
            payload = {"userName": truth.get(me_role, ""), "participants": participants,
                       "lines": [{"speaker": label, "text": line["text"], "seconds": line["start"]}
                                 for line, label in zip(sidecar["lines"], labels)]}
            jobs.append((meeting, mode, sidecar, payload, os.path.join(results, f"{meeting}.{mode}.json")))

    work = os.path.join(args.data, "interviews", "en-work.txt")
    if os.path.exists(work) and "turns" in modes and not args.meetings:
        rows = [m for m in (re.match(r"^\[(\d+):(\d+):(\d+)\] (Me|Them): (.+)$", l) for l in open(work)) if m]
        labels, fresh, previous = [], letters(), None
        for m in rows:
            labels.append("Me" if m.group(4) == "Me" else (labels[-1] if previous == "Them" else next(fresh)))
            previous = m.group(4)
        payload = dict(EN_WORK, lines=[{"speaker": label, "text": m.group(5),
                                        "seconds": int(m.group(1)) * 3600 + int(m.group(2)) * 60 + int(m.group(3))}
                                       for m, label in zip(rows, labels)])
        jobs.append(("en-work", "turns", None, payload, os.path.join(results, "en-work.turns.json")))

    with ThreadPoolExecutor(args.jobs) as pool:
        replies = list(pool.map(lambda j: run(f"{j[0]} {j[1]}", j[3], j[4], args.fresh, binary), jobs))

    totals = {(mode, rule): {"correct": 0, "wrong": 0, "unnamed": 0, "lines": 0, "no_true_name": 0}
              for mode in modes for rule in RULES}
    cost = 0.0
    print(f"{'meeting':10} {'mode':6} {'lines':>5} {'correct':>8} {'wrong':>6} {'unnamed':>8}  mistakes")
    for (meeting, mode, sidecar, payload, _), reply in zip(jobs, replies):
        if reply is None:
            print(f"{meeting:10} {mode:6} failed")
            continue
        cost += reply.get("usage", {}).get("listPriceUSD", 0)
        if sidecar is None:
            print(f"{meeting:10} {mode:6} named {len(reply['names'])} turns ({len(reply['lenient'])} if one line is "
                  f"enough), check by hand:")
            for n in reply["lenient"]:
                first = next(i for i, l in enumerate(payload["lines"]) if l["speaker"] == n["label"])
                ev = "; ".join(f"{e['kind']} [{e['line']}] {e['said']}" for e in n["evidence"])
                print(f"    {n['label']} = {n['name']}  ({ev})  first line [{first}]: {payload['lines'][first]['text'][:70]}")
            continue
        for rule in RULES:
            c, _ = score(meeting, sidecar, mode, reply, rule)
            for k in c:
                totals[(mode, rule)][k] += c[k]
        counts, mistakes = score(meeting, sidecar, mode, reply)
        n = counts["lines"]
        wrong = ", ".join(f"{label}={name} (is {true or 'unlisted'})" for label, name, true in mistakes)
        print(f"{meeting:10} {mode:6} {n:5} {counts['correct'] / n:8.1%} {counts['wrong'] / n:6.1%} "
              f"{counts['unnamed'] / n:8.1%}  {wrong}")
    print()
    for (mode, rule), t in totals.items():
        if t["lines"]:
            n = t["lines"]
            print(f"{'TOTAL':10} {mode:6} {n:5} {t['correct'] / n:8.1%} {t['wrong'] / n:6.1%} {t['unnamed'] / n:8.1%}"
                  f"  {RULES[rule]}")
    some = next(iter(totals.values()))
    print(f"({some['no_true_name']} of the lines are by people whose name was never said)")
    print(f"list price of these replies: ${cost:.2f}")


if __name__ == "__main__":
    main()

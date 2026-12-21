#!/usr/bin/env python3
"""Scores a meeting replay: did Baruch's answers come for the right questions, at the right time, and help?

usage: score_replay.py transcript.txt events.jsonl [--out DIR] [--model MODEL] [--speakers file.speakers.json]

events.jsonl comes from `notes-demo transcript.txt --events events.jsonl`. Two `claude -p` judging passes run, each
cached so it runs once: which questions in the transcript were asked of Me (cached next to the transcript as
NAME.questions.json, so every replay of a transcript is scored against the same questions), and a grade per answer
(cached as EVENTS.grades.json). The judge runs on your Claude plan.

Timing is measured as if the replay ran at normal speed: an answer's first word is placed at the call time its
question line arrived plus the real seconds Claude took. Lines arrive at their start time, or with `--arrival end` at
the time they were probably finished.

  on-time      the first word showed by the time Me started replying (or the question ended, if later) plus 3 s
  latency      question line arrival to first word, in real seconds
  folded-early the answer folded (the line that marked it spent, plus the panel's 5 s fold delay) while
               Me's reply went on for at least 5 more seconds
  too quick    questions Me started answering within 2.5 s of their end, shown apart: no help can beat that
  noise        answers shown for anything that wasn't a question for Me
  duplicates   extra answers for a question that already had one
  useful       share of shown answers the judge graded useful (others: weak, wrong, noise; judged on merit, not against what Me said), judging the first
               finished text (hints for a big question may be rewritten later as the talk goes on)
"""
import argparse, hashlib, json, os, re, statistics, subprocess, sys

ON_TIME_GRACE = 3.0
FOLD_DELAY = 5.0  # the panel folds a spent answer this long after it is marked (LivePanelView foldDelay)
FOLD_EARLY = 5.0
TOO_QUICK = 2.5  # Me replied this soon after the question: no help could have come in time
WORDS_PER_SECOND = 2.5


def parse_transcript(path):
    lines = []
    for row in open(path, encoding="utf-8"):
        m = re.match(r"^\[(\d{1,2}):(\d{2}):(\d{2})\s*(AM|PM)?\] (Me|Them): (.+)$", row.rstrip("\n"))
        if not m:
            continue
        h, mi, s = int(m[1]), int(m[2]), int(m[3])
        if m[4]:
            h = h % 12 + (12 if m[4] == "PM" else 0)
        lines.append({"time": h * 3600 + mi * 60 + s, "speaker": m[5], "text": m[6]})
    first = lines[0]["time"]
    for i, l in enumerate(lines):
        l["i"] = i
        l["start"] = l["time"] - first
        l["end"] = l["start"] + len(l["text"].split()) / WORDS_PER_SECOND
    return lines


def claude(prompt, schema, model):
    command = ["claude", "-p", "--model", model, "--tools", "", "--strict-mcp-config", "--setting-sources", "",
               "--disable-slash-commands", "--no-session-persistence", "--output-format", "json",
               "--json-schema", json.dumps(schema)]
    for attempt in range(3):
        run = subprocess.run(command, input=prompt, capture_output=True, text=True, timeout=900)
        try:
            reply = json.loads(run.stdout)
            if reply.get("structured_output") is not None:
                return reply["structured_output"], reply.get("total_cost_usd", 0)
            return json.loads(reply["result"]), reply.get("total_cost_usd", 0)
        except Exception:
            print(f"judge attempt {attempt + 1} failed: {run.stderr[-500:] or run.stdout[-500:]}", file=sys.stderr)
    sys.exit("the judge failed three times")


def numbered(lines, rows=None):
    rows = rows if rows is not None else range(len(lines))
    return "\n".join(f"{i} [{lines[i]['start']:.0f}s] {lines[i]['speaker']}: {lines[i]['text']}" for i in rows)


QUESTIONS_SCHEMA = {"type": "object", "additionalProperties": False, "required": ["questions"], "properties": {
    "questions": {"type": "array", "items": {"type": "object", "additionalProperties": False,
        "required": ["first_line", "last_line", "question", "target", "kind"],
        "properties": {"first_line": {"type": "integer"}, "last_line": {"type": "integer"}, "question": {"type": "string"},
                       "target": {"type": "string", "enum": ["me", "group", "other"]},
                       "kind": {"type": "string", "enum": ["real", "small_talk", "rhetorical", "self_answered"]}}}}}}


def judge_questions(lines, model):
    prompt = f"""Below is a numbered meeting transcript. "Me" is one person, the user of a live assistant that shows them \
answers to questions they are asked. "Them" is everyone else (possibly several people, not told apart).

List every question or request asked by a "Them" speaker: anything that asks someone on the call for information, an \
opinion, a decision, a suggestion or an action, including requests phrased as statements ("tell us about...", \
"so you're doing the buttons?"). Skip questions asked by Me.

For each give:
- first_line, last_line: line numbers where the question starts and ends (the same line if it fits in one).
- question: the question in a few words.
- target: "me" if it is addressed to Me (by name, by role, or because Me is clearly the one expected to answer, for \
example Me answers it, or it follows up on what Me just said); "group" if it is open to everyone and Me could \
reasonably answer; "other" if it is meant for someone else (another Them speaker answers it, or it follows up on \
what another Them speaker said).
- kind: "real" for a genuine question; "small_talk" for greetings, sound checks and chit-chat; "rhetorical" for \
questions nobody is expected to answer, tag questions ("right?") and thinking aloud; "self_answered" when the asker \
answers it themselves right away.

Use the replies after each question to decide who it was for. Be complete: a meeting has many questions.

<transcript>
{numbered(lines)}
</transcript>"""
    result, cost = claude(prompt, QUESTIONS_SCHEMA, model)
    return result["questions"], cost


GRADES_SCHEMA = {"type": "object", "additionalProperties": False, "required": ["grades"], "properties": {
    "grades": {"type": "array", "items": {"type": "object", "additionalProperties": False,
        "required": ["answer", "grade", "reason"],
        "properties": {"answer": {"type": "integer"}, "grade": {"type": "string", "enum": ["useful", "weak", "wrong", "noise"]},
                       "reason": {"type": "string"}}}}}}


def judge_answers(lines, answers, model):
    blocks = []
    for n, a in enumerate(answers):
        line = a["line"] if a["line"] is not None else 0
        before = range(max(0, line - 10), line + 1)
        after = range(line + 1, min(len(lines), line + 7))
        reply = a.get("reply_start")
        blocks.append(f"""<answer number="{n}">
<before>
{numbered(lines, before)}
</before>
<after>
{numbered(lines, after)}
</after>
Asked after line {line}. Question as the assistant understood it: {a['question'] or '(help now)'}
Text shown:
{a.get('done_text') or a['text']}
</answer>""")
    prompt = f"""A live assistant shows "Me" short answers or talking points during a meeting, when it thinks someone \
asked Me something. "Them" is everyone else. Judge each answer on its merits, as an expert in the topic would, \
using only what was known up to the question (<before>). Many replies can be good: in a design interview there are \
endless sensible clarifying questions and designs, and in a behavioral question many stories fit. That Me went on \
to say something different (<after>) does not make the answer worse. Use <after> only to learn facts about Me or \
to see whether the question was really for Me. Timing is measured separately, so ignore when it showed. Grade:
- useful: a question for Me (or open to Me), and the text is a sound, relevant, concrete way to reply that would \
help Me, even if Me chose another.
- weak: for Me and not wrong, but vague, generic or thin, so it adds little.
- wrong: for Me, but incorrect, misleading or off the question (for example it invents facts about Me that <before> \
doesn't support, or misreads what was asked).
- noise: nothing was asked of Me here (small talk, a question for someone else, rhetorical), so it only distracts.
Give a short reason for each.

{chr(10).join(blocks)}"""
    result, cost = claude(prompt, GRADES_SCHEMA, model)
    return {g["answer"]: g for g in result["grades"]}, cost


def cached(path, make):
    if os.path.exists(path):
        return json.load(open(path)), 0
    value, cost = make()
    json.dump(value, open(path, "w"), indent=1)
    return value, cost


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("transcript")
    p.add_argument("events")
    p.add_argument("--out", help="directory for NAME.score.json and NAME.score.txt")
    p.add_argument("--model", default="claude-opus-5-5")
    p.add_argument("--speakers", help="AMI sidecar with true end times and dialogue acts (default: next to the transcript)")
    args = p.parse_args()

    lines = parse_transcript(args.transcript)
    base = os.path.splitext(args.transcript)[0]
    speakers_path = args.speakers or base + ".speakers.json"
    speakers = json.load(open(speakers_path)) if os.path.exists(speakers_path) else None
    if speakers and len(speakers["lines"]) == len(lines):
        for l, s in zip(lines, speakers["lines"]):
            l["end"] = s["end"]

    events = [json.loads(e) for e in open(args.events)]
    start = next(e for e in events if e["type"] == "start")
    arrival = {e["line"]: e["t"] for e in events if e["type"] == "line"}
    if len(arrival) < len(lines):
        print(f"warning: the replay delivered {len(arrival)} of {len(lines)} lines", file=sys.stderr)

    cost = 0
    questions, c = cached(base + ".questions.json", lambda: judge_questions(lines, args.model))
    cost += c
    for q in questions:
        q["first_line"] = max(0, min(q["first_line"], len(lines) - 1))
        q["last_line"] = max(q["first_line"], min(q["last_line"], len(lines) - 1))
    for_me = [q for q in questions if q["target"] == "me" and q["kind"] == "real"]
    acceptable = [q for q in questions if q["target"] in ("me", "group") and q["kind"] == "real"]

    # Answers, as the app would show them.
    answers, order = {}, []
    asked_lines = {}
    skipped = []
    notes = []
    for e in events:
        kind, id = e["type"], e.get("id")
        if kind == "asked":
            asked_lines.setdefault(id, []).append((e["line"], e["t"]))
        elif kind == "skipped":
            skipped.append(e)
        elif kind == "answer_shown":
            asked = asked_lines.get(id, [(None, e["t"])])[-1]
            answers[id] = {"id": id, "question": e.get("question"), "text": e.get("text", ""), "shown_t": e["t"],
                           "line": asked[0], "asked_t": asked[1], "first_word_s": e.get("first_word_s"),
                           "lines": [l for l, _ in asked_lines.get(id, []) if l is not None], "updates": 0}
            order.append(id)
        elif id in answers and kind in ("answer_done", "answer_updated", "answer_state"):
            a = answers[id]
            a["updates"] += kind == "answer_updated"
            a["text"] = e.get("text", a["text"])
            a["question"] = e.get("question", a["question"])
            a["finished_s"] = e.get("finished_s")
            a["hints"] = e.get("hints")
            a["state"] = e.get("state")
            a["first_word_s"] = a["first_word_s"] or e.get("first_word_s")
            # A detected question asked again keeps its id; the newest try decides when it was asked.
            if kind == "answer_done":
                a.setdefault("done_text", a["text"])
            if kind == "answer_done" and asked_lines.get(id):
                a["line"], a["asked_t"] = asked_lines[id][-1]
        elif id in answers and kind == "answer_spent":
            answers[id]["spent_line"] = e.get("line")
            answers[id]["spent_t"] = e["t"]
        elif id in answers and kind == "answer_removed":
            answers[id]["removed_t"] = e["t"]
        elif kind == "notes":
            notes.append(e)
    shown = [answers[i] for i in order if answers[i].get("state", "").startswith("failed") is False or answers[i]["text"]]

    def reply_after(line):
        """Me's reply to a question ending at this line: (start, end) of Me's turn, or None."""
        for l in lines[line + 1:]:
            if l["start"] - lines[line]["end"] > 20:
                return None
            if l["speaker"] == "Me" and len(l["text"].split()) > 1:
                end = l["end"]
                for m in lines[l["i"] + 1:]:
                    if m["speaker"] == "Me":
                        end = max(end, m["end"])
                    elif len(m["text"].split()) > 3:
                        break
                return l["start"], end, l["i"]
        return None

    for a in shown:
        a["first_word_t"] = a["asked_t"] + (a["first_word_s"] or 0)
        # Which question it answers: one whose lines include a line that asked for it.
        best = None
        for q in questions:
            hits = [l for l in a["lines"] + ([a["line"]] if a["line"] is not None else []) if q["first_line"] <= l <= q["last_line"] + 2]
            if hits and (best is None or abs(q["last_line"] - max(hits)) < abs(best["last_line"] - max(hits))):
                best = q
        a["matched"] = best
        if best:
            r = reply_after(best["last_line"])
            a["reply_start"] = r[0] if r else None
        else:
            r = reply_after(a["line"]) if a["line"] is not None else None
            a["reply_start"] = r[0] if r else None
        # When the app marked it spent: at the arrival of the line that did it, which doesn't depend on replay speed.
        a["fold_t"] = arrival.get(a["spent_line"]) if a.get("spent_line") is not None else None

    # Per question.
    report = []
    for q in for_me + [q for q in acceptable if q not in for_me]:
        mine = [a for a in shown if a["matched"] is q]
        q_end = arrival.get(q["last_line"], lines[q["last_line"]]["end"])
        r = reply_after(q["last_line"])
        row = {"lines": [q["first_line"], q["last_line"]], "question": q["question"], "target": q["target"],
               "answered": bool(mine), "duplicates": max(0, len(mine) - 1),
               "reply_start": r[0] if r else None, "reply_end": r[1] if r else None}
        row["too_quick"] = bool(r and r[0] - q_end <= TOO_QUICK)
        if mine:
            a = min(mine, key=lambda a: a["first_word_t"])
            row["latency_s"] = round(a["first_word_t"] - q_end, 1)
            deadline = max(r[0] if r else q_end, q_end) + ON_TIME_GRACE
            row["on_time"] = a["first_word_t"] <= deadline
            row["folded_early"] = bool(r and a["fold_t"] is not None and a["fold_t"] + FOLD_DELAY < r[1] - FOLD_EARLY
                                       and a["fold_t"] >= r[0] - 1)
            row["answer"] = a["text"][:200]
        report.append(row)
    scored = [r for r in report if r["target"] == "me"]

    # Grades.
    grades = {}
    if shown:
        digest = hashlib.sha1(open(args.events, "rb").read()).hexdigest()[:10]
        grades_path = os.path.splitext(args.events)[0] + f".grades3-{digest}.json"
        raw, c = cached(grades_path, lambda: (lambda g: ({str(k): v for k, v in g[0].items()}, g[1]))(judge_answers(lines, shown, args.model)))
        cost += c
        grades = {int(k): v for k, v in raw.items()}
    for n, a in enumerate(shown):
        a["grade"] = grades.get(n, {}).get("grade")
        a["grade_reason"] = grades.get(n, {}).get("reason")
        a["noise"] = a["matched"] is None or a["matched"] not in acceptable

    latencies = [r["latency_s"] for r in scored if "latency_s" in r]
    on_time = sum(1 for r in scored if r.get("on_time"))
    quick = sum(1 for r in scored if not r.get("on_time") and r["too_quick"])
    folded = sum(1 for r in report if r.get("folded_early"))
    noise = sum(1 for a in shown if a["noise"])
    dups = sum(r["duplicates"] for r in report) + sum(
        1 for i, a in enumerate(shown) if a["noise"] and any(
            b["noise"] and b["question"] == a["question"] and abs(b["shown_t"] - a["shown_t"]) < 60 for b in shown[:i]))
    useful = sum(1 for a in shown if a["grade"] == "useful")
    withdrawn = sum(1 for a in shown if "removed_t" in a)
    gradecount = {g: sum(1 for a in shown if a["grade"] == g) for g in ("useful", "weak", "wrong", "noise")}
    end = next((e for e in events if e["type"] == "end"), {})
    name = os.path.basename(base)
    summary = (f"{name}: on-time {on_time}/{len(scored)} (missed but too quick to help: {quick}), answered {sum(r['answered'] for r in scored)}/{len(scored)}, "
               f"median first word {statistics.median(latencies) if latencies else float('nan'):.1f} s, "
               f"noise {noise}, duplicates {dups}, folded-early {folded}, "
               f"useful {100 * useful / len(shown) if shown else 0:.0f}% ({useful}/{len(shown)})")

    failures = sum(1 for e in events if e["type"] == "notes_failed" or str(e.get("state", "")).startswith("failed"))
    if failures:
        summary += f"  [WARNING: {failures} Claude failures in the replay, e.g. a usage limit; rerun it]"
    out = [summary, "",
           f"replay: speed {start.get('speed')}, arrival {start.get('arrival')}, {len(lines)} lines, "
           f"{end.get('claude_calls', '?')} Claude calls, ${end.get('list_price_usd', 0):.2f} at list prices; judge ${cost:.2f} this run",
           f"questions judged: {len(questions)} from Them, {len(for_me)} for Me, "
           f"{len(acceptable) - len(for_me)} open to the group; {len(skipped)} detected questions skipped by Claude; "
           f"grades {gradecount}; {withdrawn} shown then withdrawn; {len(notes)} notes updates"]
    if speakers:
        gold = [l for l in speakers["lines"] if not l["me"] and any(
            a["type"] and a["type"].startswith("el.") and a["addressee"] == speakers["me"] for a in l["acts"])]
        found = sum(1 for g in gold if any(q["first_line"] - 1 <= g["line"] <= q["last_line"] + 1 for q in for_me))
        out.append(f"AMI check: {len(gold)} lines hold an elicit act addressed to Me alone; the judge's questions for Me cover {found}")
    out += ["", "QUESTIONS FOR ME (and open to the group)"]
    for r in report:
        if r["answered"]:
            status = ("on time" if r["on_time"] else "LATE") + f", first word {r['latency_s']:+.1f} s" + (
                ", FOLDED EARLY" if r["folded_early"] else "") + (f", {r['duplicates']} duplicate(s)" if r["duplicates"] else "")
        else:
            status = "NO ANSWER" + (f" (Me replied within {TOO_QUICK:g} s)" if r["too_quick"] else "")
        reply = f"Me replies at {r['reply_start']:.0f}s" if r["reply_start"] is not None else "no reply from Me"
        out.append(f"  [{r['target']}] lines {r['lines'][0]}-{r['lines'][1]} ({lines[r['lines'][0]]['start']:.0f}s) "
                   f"{r['question']}  ->  {status}; {reply}")
    out += ["", "ANSWERS SHOWN"]
    for n, a in enumerate(shown):
        m = a["matched"]
        withdrawn = f", WITHDRAWN after {(a['removed_t'] - a['shown_t']) / start['speed']:.1f} s real, state {a.get('state') or 'writing'}" if "removed_t" in a else ""
        what = f"for [{m['target']}/{m['kind']}] \"{m['question']}\"" if m else "for no question in the judge's list"
        out.append(f"  #{n} at {a['first_word_t']:.0f}s (line {a['line']}, first word {a['first_word_s'] or 0:.1f} s, "
                   f"updates {a['updates']}{withdrawn}) {what}: {a['grade']} — {a['grade_reason']}")
        out.append(f"      Q: {a['question']}")
        out.append("      A: " + (a.get("done_text") or a["text"]).replace("\n", " / ")[:300])
        if a.get("done_text") and a["text"] != a["done_text"]:
            out.append("      last version: " + a["text"].replace("\n", " / ")[:300])
    text = "\n".join(out)
    print(text)
    if args.out:
        os.makedirs(args.out, exist_ok=True)
        stem = os.path.join(args.out, os.path.splitext(os.path.basename(args.events))[0])
        open(stem + ".score.txt", "w").write(text + "\n")
        json.dump({"summary": summary, "questions": report,
                   "answers": [{k: v for k, v in a.items() if k != "matched"} | {"matched": a["matched"]} for a in shown]},
                  open(stem + ".score.json", "w"), indent=1, default=str)


if __name__ == "__main__":
    main()

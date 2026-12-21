# Benchmark log

One line per round: what changed, the scores before and after, kept or reverted.

Hebrew set: ivrit.ai turbo-benchmark (297 s two-person podcast interview, 540 words), `Tests/bench/wer.py`. Replay set: see `Tests/bench/README` once added.

- **Round 1, Hebrew baseline:** 2.8% WER (15 errors; about half are spelling choices such as ד"ר/דוקטור and עשרים/20). Tried a Whisper prompt with names: 3.5% (list) and 4.1% (one name), because Whisper dropped lines that matched the prompt. Reverted.
- **Round 1, replays (kept):** answers stay open until the user replied and the other side speaks again; no "..." fill-in templates; nothing shows before two words; skip notes with reasons stay hidden. 8 tuning calls at 2×, old → new: folded early 34 → 0, on time 47 → 50 of 97, useful 29% → 33% (23/80 → 27/83), noise 14 → 15.
- **Round 2 (reverted):** don't restart an answer Claude has begun writing when the other side keeps talking. On time 50 → 46 of 97, noise 15 → 16, useful 33% → 31%. The usefulness grade swings a lot between runs on the same answers (system design 89% then 20%), so on time, folded early and noise count more.
- **Round 3, speakers (kept):** merged names from what people say (`SpeakerNames`), a first screen reader for the highlighted Meet/Zoom tile (`ActiveSpeaker`) and `Tests/bench/speakers.py`. On 20 AMI meetings (5,622 Them lines) with true voice groups: 29.1% named correctly, 0.0% wrongly, 70.9% left as "Speaker N". Not yet wired into the live app; needs voice groups or the screen reader.
- **Round 4, briefing (kept):** before a call Claude may look things up with the user's own connectors, read only: built-in writes and Bash blocked, MCP tools allowed only by exact name when they start with a read verb, `mcp__*send*`-style deny patterns for every write word, `--permission-mode dontAsk`. Real run: 9.1 s, used calendar, mail and Slack search; 38 of 133 MCP tools allowed. Safety test: asked to send an email and create an event, the tools weren't even present. Live answers are unchanged (same locked-down flags), so the replay scores stand.
- **Judge change:** answers are now graded on their merits (useful, weak, wrong, noise), not against what Me went on to say, and without timing, which is measured exactly. Both runs below were regraded with it.
- **Round 5 (kept):** skip questions inside Them's own back and forth, thinking aloud and fragments. Noise 16 → 8, on time 46 → 48 of 97, folded early 0 → 0. Useful 61/84 → 49/74; the weak grades are mostly "I'll check" hedges and generic story hints, which this round didn't touch.

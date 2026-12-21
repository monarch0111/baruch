# Benchmark log

One line per round: what changed, the scores before and after, kept or reverted.

Hebrew set: ivrit.ai turbo-benchmark (297 s two-person podcast interview, 540 words), `Tests/bench/wer.py`. Replay set: see `Tests/bench/README` once added.

- **Round 1, Hebrew baseline:** 2.8% WER (15 errors; about half are spelling choices such as ד"ר/דוקטור and עשרים/20). Tried a Whisper prompt with names: 3.5% (list) and 4.1% (one name), because Whisper dropped lines that matched the prompt. Reverted.
- **Round 1, replays (kept):** answers stay open until the user replied and the other side speaks again; no "..." fill-in templates; nothing shows before two words; skip notes with reasons stay hidden. 8 tuning calls at 2×, old → new: folded early 34 → 0, on time 47 → 50 of 97, useful 29% → 33% (23/80 → 27/83), noise 14 → 15.
- **Round 2 (reverted):** don't restart an answer Claude has begun writing when the other side keeps talking. On time 50 → 46 of 97, noise 15 → 16, useful 33% → 31%. The usefulness grade swings a lot between runs on the same answers (system design 89% then 20%), so on time, folded early and noise count more.
- **Round 3, speakers (kept):** merged names from what people say (`SpeakerNames`), a first screen reader for the highlighted Meet/Zoom tile (`ActiveSpeaker`) and `Tests/bench/speakers.py`. On 20 AMI meetings (5,622 Them lines) with true voice groups: 29.1% named correctly, 0.0% wrongly, 70.9% left as "Speaker N". Not yet wired into the live app; needs voice groups or the screen reader.

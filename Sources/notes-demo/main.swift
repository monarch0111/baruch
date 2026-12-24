import BaruchKit
import BaruchNotes
import Foundation

// Plays a saved transcript through the notes as if the call were happening, and prints what the app would show.

let usage = """
    usage: notes-demo [transcript.txt] [options]
      --provider claude|codex|agy|copilot  default claude
      --language english|hebrew|hindi   default english
      --speed N                   play N times faster than the call (default 1)
      --interval N                seconds of call time between notes updates (default 120)
      --background file.txt       what the user wrote before the call
      --name NAME                 the user's name
      --participants "A, B"       the other people on the call
      --ask TEXT                  ask for help on demand at the end of the call
      --slide image.jpg           show this slide from the start
      --markdown file.md          save the final notes
      --events file.jsonl         log every event, with call-time seconds, for Tests/bench/score_replay.py
      --arrival start|end         when a line reaches the notes: at its start time (default), or when it was
                                  probably finished, at two and a half words a second, as live speech recognition does
      --summary yes|no            write the final notes at the end (default yes)
      --briefing                  first look up a briefing in your calendar, email and files, read-only, and add
                                  it to the background; without a transcript, only the briefing runs
      --app NAME                  the meeting app, for the briefing
      --lookups                   look things up during the call, in your accounts (read-only) and on the web, as far as
                                  the provider can, and print each step with its time
      --kinds accounts|web|files  only this kind of lookup, and in the files given
      --file PATH                 a file for the call, as the user would add it; can be given several times
      --servers file.json         only the MCP servers in this file in place of your own, and none of your files, to try
                                  account lookups without your data (Claude Code). Tests/fake-accounts.py is one
      --only-lookups              nothing but lookups: no notes, answers or summary
      --calls FOLDER              saved calls that this one may continue, as Baruch keeps them
      --before DATE               only those that began before, such as 2026-12-20T15:00:00Z
      --side-model MODEL          for looking up what the call is about (default the one for the answers)
      --look-up-now               at the end, look up what was just said, as the button does
    Transcript lines look like: [19:50:12] Them: text
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var options: [String: String] = [:]
var path: String?
var arguments = CommandLine.arguments.dropFirst()
var wantsBriefing = false, wantsLookups = false, onlyLookups = false, looksUpNow = false, filePaths: [String] = []
while let argument = arguments.popFirst() {
    if argument == "--briefing" {
        wantsBriefing = true
    } else if ["--lookups", "--only-lookups", "--look-up-now"].contains(argument) {
        wantsLookups = true
        if argument == "--only-lookups" { onlyLookups = true }
        if argument == "--look-up-now" { looksUpNow = true }
    } else if argument == "--file" {
        guard let file = arguments.popFirst() else { fail(usage) }
        filePaths.append(file)
    } else if argument.hasPrefix("--") {
        let known = ["language", "speed", "interval", "background", "name", "participants", "ask", "slide", "markdown",
                     "events", "arrival", "summary", "app", "provider", "kinds", "servers", "calls", "before", "side-model"]
        let name = String(argument.dropFirst(2))
        guard known.contains(name), let value = arguments.popFirst() else { fail(usage) }
        options[name] = value
    } else { path = argument }
}
guard path != nil || wantsBriefing, let language = NotesLanguage(rawValue: options["language"] ?? "english"),
      let speed = Double(options["speed"] ?? "1"), speed > 0,
      let interval = Double(options["interval"] ?? "120"), interval > 0,
      ["start", "end"].contains(options["arrival"] ?? "start"), ["yes", "no"].contains(options["summary"] ?? "yes")
else { fail(usage) }

/// Writes one JSON object per line. Times: `t` is seconds of call time since the first line, `real` is real seconds
/// since the replay began. Latencies inside answers are always real seconds.
@MainActor final class EventLog {
    private let handle: FileHandle?
    private let started = ContinuousClock.now
    private let speed: Double
    /// Call time and real time of the last line delivered, to place everything else on the call's clock.
    private var anchor: (call: Double, real: Double) = (0, 0)

    init(path: String?, speed: Double) throws {
        self.speed = speed
        guard let path else { handle = nil; return }
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: path) else { throw CocoaError(.fileWriteNoPermission) }
        self.handle = handle
    }

    var real: Double { (ContinuousClock.now - started).seconds }
    var call: Double { anchor.call + (real - anchor.real) * speed }
    func setCallTime(_ seconds: Double) { anchor = (seconds, real) }

    func write(_ type: String, _ fields: [String: Any?]) {
        guard let handle else { return }
        var object: [String: Any] = ["type": type, "t": (call * 100).rounded() / 100, "real": (real * 100).rounded() / 100]
        for (key, value) in fields { if let value { object[key] = value } }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        handle.write(data + Data("\n".utf8))
    }
}

do {
    var background = try options["background"].map { try String(contentsOfFile: $0, encoding: .utf8) } ?? ""
    let participants = (options["participants"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let provider = ClaudeCLI.Provider(rawValue: options["provider"] ?? "claude") else { fail(usage) }
    if wantsBriefing && provider != .claude { fail("--briefing requires Claude Code.") }
    var cli = try await ClaudeCLI.find(provider: provider)
    if let servers = options["servers"] {
        guard provider == .claude, FileManager.default.isReadableFile(atPath: servers) else { fail("--servers needs Claude Code and a file that can be read.") }
        cli.testServers = URL(filePath: servers).absoluteURL
    }
    cli.sideAgentModel = options["side-model"]
    var earlierCalls: [EarlierCall] = []
    if let folder = options["calls"] {
        var before = Date.distantFuture
        if let text = options["before"] {
            guard let date = try? Date(text, strategy: .iso8601) else { fail(usage) }
            before = date
        }
        let saved = await FolderStore(folder: URL(filePath: folder)).load()
        if let problem = saved.problem { print(problem) }
        earlierCalls = saved.calls.filter { $0.began < before }.sorted { $0.began > $1.began }.compactMap(EarlierCall.init)
        print("Past calls: \(earlierCalls.map(\.title))")
    }
    var kinds = provider.lookups
    if let only = options["kinds"] {
        guard let kind = LookupKind(rawValue: only) else { fail(usage) }
        kinds.formIntersection([kind])
    }
    let files = filePaths.map { path in
        let started = ContinuousClock.now
        do throws(CallFile.Failure) {
            let file = try CallFile(reading: URL(filePath: path))
            print("Read \(file.name) in \(String(format: "%.2f", (ContinuousClock.now - started).seconds)) s")
            return file
        } catch { fail("\(path) can't be used: \(error)") }
    }
    if wantsLookups && kinds.isEmpty && files.isEmpty { fail("This kind of lookup isn't available with \(provider.rawValue).") }
    guard try await cli.account().isLoggedIn else { fail(ClaudeError.notLoggedIn.message(for: provider)) }

    if wantsBriefing {
        print("Looking up a briefing...")
        let started = ContinuousClock.now
        let result = try await Briefing(language: language, background: background, userName: options["name"] ?? "",
                                        participants: participants, meetingApp: options["app"] ?? "").write(using: cli)
        let seconds = (ContinuousClock.now - started).seconds
        print("\n  BRIEFING (\(String(format: "%.1f", seconds)) s, \(result.allowedTools.count) MCP tools allowed, "
            + "\(String(format: "$%.3f", result.usage.listPriceUSD)) at API list prices)")
        print("    tools used: \(result.toolsUsed.isEmpty ? "none" : result.toolsUsed.joined(separator: ", "))")
        if !result.deniedTools.isEmpty { print("    refused: \(result.deniedTools.joined(separator: ", "))") }
        print("    " + (result.text ?? "(nothing found)").replacingOccurrences(of: "\n", with: "\n    ") + "\n")
        if let text = result.text { background = Briefing.merge(text, into: background) }
    }
    guard let path else { exit(0) }

    let lines = TranscriptLine.parse(try String(contentsOfFile: path, encoding: .utf8))
    guard let first = lines.first else { fail("No transcript lines found in \(path).") }
    let log = try EventLog(path: options["events"], speed: speed)

    var configuration = CallNotes.Configuration(
        language: language, background: background, userName: options["name"] ?? "",
        participants: participants, interval: .seconds(interval / speed))
    configuration.keepsClaudeReady = !onlyLookups
    configuration.answersAutomatically = !onlyLookups
    if wantsLookups { configuration.lookups = kinds }
    configuration.files = files
    configuration.earlierCalls = { [earlierCalls] in earlierCalls }
    let call = CallNotes(assistant: cli, configuration: configuration)
    if let slide = options["slide"] { call.show(Slide(jpeg: try Data(contentsOf: URL(filePath: slide)))) }

    /// The line being added right now, so an answer can be tied to the line that asked for it.
    var addingLine: Int?
    call.trace = { trace in
        switch trace {
        case .asked(let id, let question, let detected):
            log.write("asked", ["id": id.uuidString, "question": question, "detected": detected, "line": addingLine])
        case .skipped(let id, let question):
            log.write("skipped", ["id": id.uuidString, "question": question])
        }
    }
    log.write("start", ["transcript": path, "speed": speed, "interval": interval, "arrival": options["arrival"] ?? "start",
                        "language": language.rawValue, "name": options["name"], "lines": lines.count])
    var lookupsDone = 0, looksAbout = false
    call.lookups.trace = { trace in
        func time(_ seconds: Double) -> String { String(format: "%.1f s", seconds) }
        switch trace {
        case .cue(let text): print("  LOOK UP?  \(text)")
        case .decided(let kind, let query, let seconds): print("    \(kind?.rawValue ?? "nothing") after \(time(seconds)): \(query)")
        case .matter(let query, let web, let wantsCV, let summary, let seconds):
            looksAbout = query != nil
            print("  ABOUT  \(query ?? "nothing yet") (\(time(seconds)))"
                + (web.isEmpty ? "" : "\n    online: \(web)") + (wantsCV ? "\n    with the CV" : "") + "\n    so far: \(summary)")
        case .dropped(let query): print("    already looked up, or over the limit: \(query)")
        case .ended(let lookup, let seconds, let reply):
            let tools = reply?.toolsUsed ?? [], denied = reply?.deniedTools ?? []
            lookupsDone += 1
            if lookup.isAboutCall { looksAbout = false }
            print("  LOOKED UP in \(time(seconds)) (\(lookup.isAboutCall ? "about the call" : lookup.kind?.rawValue ?? "nowhere"), \(String(format: "$%.3f", reply?.usage.listPriceUSD ?? 0)), tools: \(tools.isEmpty ? "none" : tools.joined(separator: ", "))"
                + (denied.isEmpty ? ")" : ", refused: \(denied.joined(separator: ", ")))"))
            if case .failed(let error) = lookup.state { print("    failed: \(error.message(for: provider))") }
            if lookup.state == .nothing { print("    nothing found") }
            for query in reply?.webQueries ?? [] { print("    searched the web for: \(query)") }
            for fact in lookup.facts { print("    - \(fact.text) [\(fact.source)]") }
        }
    }
    if !onlyLookups { call.start() }

    var shownNotes = LiveNotes()
    var shownError: ClaudeError?
    var shownAnswers: [UUID: Answer] = [:]
    var loggedAnswers: [UUID: Answer] = [:]
    var loggedCurrent: UUID?
    var now = first.time
    var nowSet = ContinuousClock.now
    /// The time on the call, in the transcript's own format.
    func clock() -> String {
        now.addingTimeInterval((ContinuousClock.now - nowSet).seconds * speed)
            .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(Locale(identifier: "en_GB")))
    }
    func describe(_ answer: Answer) -> [String: Any?] {
        let state: String
        switch answer.state {
        case .writing: state = "writing"
        case .done: state = "done"
        case .failed(let error): state = "failed: \(error.message(for: provider))"
        }
        return ["id": answer.id.uuidString, "question": answer.question, "text": answer.text, "state": state,
                "first_word_s": answer.firstWordAfter, "finished_s": answer.finishedAfter,
                "hints": answer.hints.isEmpty ? nil : answer.hints.map { ($0.isCovered ? "+ " : "- ") + $0.text }]
    }
    func logNews() {
        let ids = Set(call.answers.map(\.id))
        for answer in call.answers {
            let earlier = loggedAnswers.updateValue(answer, forKey: answer.id)
            guard let earlier else { log.write("answer_shown", describe(answer)); continue }
            if earlier.state != answer.state {
                log.write(answer.state == .done ? "answer_done" : "answer_state", describe(answer))
            } else if earlier.text != answer.text, earlier.state != .writing {
                log.write("answer_updated", describe(answer))
            }
            if earlier.repliedAt == nil, answer.repliedAt != nil { log.write("answer_spent", ["id": answer.id.uuidString, "line": addingLine]) }
        }
        for id in loggedAnswers.keys where !ids.contains(id) {
            log.write("answer_removed", ["id": id.uuidString])
            loggedAnswers[id] = nil
        }
        if call.currentAnswerID != loggedCurrent {
            loggedCurrent = call.currentAnswerID
            log.write("current", ["id": loggedCurrent?.uuidString])
        }
        if call.notes != shownNotes {
            log.write("notes", ["summary": call.notes.summary, "decisions": call.notes.decisions, "follow_ups": call.notes.followUps])
        }
        if call.notesError != shownError, let error = call.notesError {
            log.write("notes_failed", ["error": error.localizedDescription])
        }
    }
    func printNews() {
        logNews()
        if call.notes != shownNotes {
            shownNotes = call.notes
            print("\n  NOTES  \(call.notes.summary)")
            for decision in call.notes.decisions { print("    decided: \(decision)") }
            for followUp in call.notes.followUps { print("    ask: \(followUp)") }
            print()
        }
        if call.notesError != shownError {
            shownError = call.notesError
            if let shownError { print("  NOTES FAILED  \(shownError.message(for: provider))") }
        }
        for answer in call.answers where answer.state != .writing {
            let earlier = shownAnswers.updateValue(answer, forKey: answer.id)
            if let earlier, earlier.text == answer.text, earlier.state == answer.state { continue }
            if case .failed(let error) = answer.state {
                print("  ANSWER FAILED  \(error.message(for: provider))")
            } else {
                let times = [answer.firstWordAfter, answer.finishedAfter].map { String(format: "%.1fs", $0 ?? 0) }
                print("\n  \(earlier == nil ? "ANSWER" : "NEW ANSWER") at \(clock()) (first word \(times[0]), all \(times[1])) to: \(answer.question ?? "help now")\n    \(answer.text.replacingOccurrences(of: "\n", with: "\n    "))\n")
            }
        }
    }
    func wait(_ seconds: Double) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            try await Task.sleep(for: min(.milliseconds(100), end - ContinuousClock.now))
            printNews()
        }
    }

    // A line reaches the notes when it starts, or when it was probably said in full.
    let arrivesAtEnd = options["arrival"] == "end"
    let schedule = lines.enumerated().map { index, line in
        let words = Double(line.text.split(separator: " ").count)
        return (index: index, line: line, arrives: line.time.timeIntervalSince(first.time) + (arrivesAtEnd ? words / 2.5 : 0))
    }.sorted { $0.arrives < $1.arrives }

    var previous = 0.0
    for (index, line, arrives) in schedule {
        try await wait((arrives - previous) / speed)
        previous = arrives
        (now, nowSet) = (first.time.addingTimeInterval(arrives), .now)
        log.setCallTime(arrives)
        print("[\(clock())] \(line.speaker.rawValue): \(line.text)")
        log.write("line", ["line": index, "start": line.time.timeIntervalSince(first.time), "speaker": line.speaker.rawValue, "text": line.text])
        addingLine = index
        call.add(line)
        printNews()
        addingLine = nil
    }
    try await wait(wantsLookups ? 26 : 6)
    for _ in 0..<60 where looksAbout { try await wait(1) }
    if looksUpNow {
        call.lookups.lookUpNow()
        while call.lookups.isLooking { try await wait(0.2) }
        if let last = call.lookups.shown.last, last.isRequested { print("  ON REQUEST: \(last.state) \(last.query)") }
    }
    if onlyLookups {
        call.cancel()
        for lookup in call.lookups.shown where lookup.state == .found {
            print("  ON SCREEN (\(lookup.isAboutCall ? "about the call" : lookup.kind?.rawValue ?? "")): \(lookup.query)")
            for fact in lookup.facts { print("    - \(fact.text) [\(fact.source)]") }
        }
        print("\(lookupsDone) lookups, \(call.usage.calls) calls, \(String(format: "$%.3f", call.usage.listPriceUSD)) at API list prices")
        exit(0)
    }
    await call.updateNotes()
    if let question = options["ask"] {
        call.answerNow(question.isEmpty ? nil : question)
        try await wait(8)
    }
    printNews()
    log.write("end", ["claude_calls": call.usage.calls, "input_tokens": call.usage.inputTokens,
                      "output_tokens": call.usage.outputTokens, "list_price_usd": call.usage.listPriceUSD])
    guard options["summary"] != "no" else {
        call.cancel()
        print("\(call.usage.calls) Claude calls, \(String(format: "$%.3f", call.usage.listPriceUSD)) at API list prices")
        exit(0)
    }

    print("\nWriting the final notes...")
    let started = ContinuousClock.now
    let summary = try await call.finish()
    print("(took \(String(format: "%.1f", (ContinuousClock.now - started).seconds)) s)\n")
    for fix in summary.corrections ?? [] { print("misheard: \(fix.heard) -> \(fix.meant)") }
    let markdown = summary.markdown(title: summary.title ?? "Call", date: first.time, language: language)
    print(markdown)
    if let file = options["markdown"] { try markdown.write(toFile: file, atomically: true, encoding: .utf8) }
    print("\(call.usage.calls) \(provider.rawValue) calls, \(call.usage.inputTokens) tokens in, \(call.usage.outputTokens) out, "
        + (provider != .claude ? "price unavailable" : "\(String(format: "$%.3f", call.usage.listPriceUSD)) at API list prices"))
} catch {
    let provider = ClaudeCLI.Provider(rawValue: options["provider"] ?? "claude") ?? .claude
    fail((error as? ClaudeError)?.message(for: provider) ?? error.localizedDescription)
}

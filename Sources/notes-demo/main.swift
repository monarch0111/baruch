import BaruchNotes
import Foundation

// Plays a saved transcript through the notes as if the call were happening, and prints what the app would show.

let usage = """
    usage: notes-demo transcript.txt [options]
      --language english|hebrew   default english
      --speed N                   play N times faster than the call (default 1)
      --interval N                seconds of call time between notes updates (default 120)
      --background file.txt       what the user wrote before the call
      --name NAME                 the user's name
      --participants "A, B"       the other people on the call
      --ask TEXT                  ask for help on demand at the end of the call
      --slide image.jpg           show this slide from the start
      --markdown file.md          save the final notes
    Transcript lines look like: [19:50:12] Them: text
    Every run uses your Claude plan.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var options: [String: String] = [:]
var path: String?
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument.hasPrefix("--") {
        let known = ["language", "speed", "interval", "background", "name", "participants", "ask", "slide", "markdown"]
        let name = String(argument.dropFirst(2))
        guard known.contains(name), let value = arguments.popFirst() else { fail(usage) }
        options[name] = value
    } else { path = argument }
}
guard let path, let language = NotesLanguage(rawValue: options["language"] ?? "english"),
      let speed = Double(options["speed"] ?? "1"), speed > 0,
      let interval = Double(options["interval"] ?? "120"), interval > 0 else { fail(usage) }

do {
    let lines = TranscriptLine.parse(try String(contentsOfFile: path, encoding: .utf8))
    guard let first = lines.first else { fail("No transcript lines found in \(path).") }
    let background = try options["background"].map { try String(contentsOfFile: $0, encoding: .utf8) } ?? ""

    let cli = try await ClaudeCLI.find()
    guard try await cli.account().isLoggedIn else { throw ClaudeError.notLoggedIn }

    var configuration = CallNotes.Configuration(
        language: language, background: background, userName: options["name"] ?? "",
        participants: (options["participants"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
        interval: .seconds(interval / speed))
    configuration.keepsClaudeReady = true
    let call = CallNotes(cli: cli, configuration: configuration)
    if let slide = options["slide"] { call.show(Slide(jpeg: try Data(contentsOf: URL(filePath: slide)))) }
    call.start()

    var shownNotes = LiveNotes()
    var shownError: ClaudeError?
    var shownAnswers: [UUID: Answer] = [:]
    var now = first.time
    var nowSet = ContinuousClock.now
    /// The time on the call, in the transcript's own format.
    func clock() -> String {
        now.addingTimeInterval((ContinuousClock.now - nowSet).seconds * speed)
            .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).locale(Locale(identifier: "en_GB")))
    }
    func printNews() {
        if call.notes != shownNotes {
            shownNotes = call.notes
            print("\n  NOTES  \(call.notes.summary)")
            for decision in call.notes.decisions { print("    decided: \(decision)") }
            for followUp in call.notes.followUps { print("    ask: \(followUp)") }
            print()
        }
        if call.notesError != shownError {
            shownError = call.notesError
            if let shownError { print("  NOTES FAILED  \(shownError.localizedDescription)") }
        }
        for answer in call.answers where answer.state != .writing {
            let earlier = shownAnswers.updateValue(answer, forKey: answer.id)
            if let earlier, earlier.text == answer.text, earlier.state == answer.state { continue }
            if case .failed(let error) = answer.state {
                print("  ANSWER FAILED  \(error.localizedDescription)")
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

    var previous = first.time
    for line in lines {
        try await wait(line.time.timeIntervalSince(previous) / speed)
        previous = line.time
        (now, nowSet) = (line.time, .now)
        print("[\(clock())] \(line.speaker.rawValue): \(line.text)")
        call.add(line)
    }
    try await wait(6)
    await call.updateNotes()
    if let question = options["ask"] {
        call.answerNow(question.isEmpty ? nil : question)
        try await wait(8)
    }
    printNews()

    print("\nWriting the final notes...")
    let started = ContinuousClock.now
    let summary = try await call.finish()
    print("(took \(String(format: "%.1f", (ContinuousClock.now - started).seconds)) s)\n")
    for fix in summary.corrections ?? [] { print("misheard: \(fix.heard) -> \(fix.meant)") }
    let markdown = summary.markdown(title: summary.title ?? "Call", date: first.time, language: language)
    print(markdown)
    if let file = options["markdown"] { try markdown.write(toFile: file, atomically: true, encoding: .utf8) }
    print("\(call.usage.calls) Claude calls, \(call.usage.inputTokens) tokens in, \(call.usage.outputTokens) out, "
        + "\(String(format: "$%.3f", call.usage.listPriceUSD)) at API list prices")
} catch {
    fail(error.localizedDescription)
}

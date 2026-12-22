import BaruchNotes
import Foundation

// Names the voices in a transcript from what was said, for the speaker benchmark (Tests/bench/speakers.py).
// usage: name-speakers input.json   ->  prints {"names":[...],"lenient":[...],"proposed":[...],"usage":{...}}
// input.json: {"userName":"…","participants":["…"],"language":"english","lines":[{"speaker":"Me|Speaker A","text":"…"}]}
// Every run uses your Claude plan.

struct Input: Decodable {
    struct Line: Decodable { var speaker: String; var text: String; var seconds: Double? }
    var userName: String?
    var participants: [String]
    var language: String?
    var lines: [Line]
}

struct Output: Encodable {
    var names: [SpeakerName]
    /// With one line naming a voice being enough, to see what the stricter rule costs.
    var lenient: [SpeakerName]
    var proposed: [SpeakerName]
    var usage: ClaudeUsage
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: name-speakers input.json\n".utf8))
    exit(1)
}
do {
    let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(filePath: CommandLine.arguments[1])))
    let lines = input.lines.enumerated().map { index, line in
        LabeledLine(speaker: line.speaker, time: Date(timeIntervalSince1970: line.seconds ?? Double(index)), text: line.text)
    }
    let cli = try await ClaudeCLI.find()
    let userName = input.userName ?? ""
    let found = try await SpeakerNamer(assistant: cli).propose(
        for: lines, participants: input.participants, userName: userName,
        language: NotesLanguage(rawValue: input.language ?? "english") ?? .english)
    func check(_ needed: Int) -> [SpeakerName] {
        SpeakerNamer.check(found.names, lines: lines, participants: input.participants, userName: userName, mentionsNeeded: needed)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(Output(names: check(2), lenient: check(1), proposed: found.names, usage: found.usage)), as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}

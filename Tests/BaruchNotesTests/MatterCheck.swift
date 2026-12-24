import Foundation
import Synchronization
import Testing
@testable import BaruchNotes

/// How well the model for it tells what has a history to look up. Runs only from Tests/matter-check.sh, and uses a little of your plan.
struct MatterCheck {
    private static let part = ProcessInfo.processInfo.environment["BARUCH_MATTERS"]

    @Test(.enabled(if: part != nil), .timeLimit(.minutes(5))) func tellsWhatHasAHistory() async throws {
        var found = try await ClaudeCLI.find(provider: .claude)
        if let model = ProcessInfo.processInfo.environment["BARUCH_MATTERS_MODEL"] { found.matterModel = model }
        let cli = found
        let names = Set((Self.part ?? "").split(separator: ",").map(String.init))
        let cases = try Self.outside() ?? MatterCase.all.filter { names.contains("all") || names.contains($0.part.rawValue) || names.contains($0.id) }
        var results: [(item: MatterCase, isRight: Bool, isWebRight: Bool?, line: String)] = []
        await withTaskGroup(of: (MatterCase, Bool, Bool?, String).self) { group in
            var left = cases[...]
            for _ in 0..<5 { if let next = left.popFirst() { group.addTask { await Self.ask(next, cli) } } }
            for await result in group {
                results.append(result)
                if let next = left.popFirst() { group.addTask { await Self.ask(next, cli) } }
            }
        }
        for result in results.sorted(by: { $0.item.id < $1.item.id }) { print("MATTER \(result.isRight ? "ok   " : "WRONG") \(result.isWebRight.map { $0 ? "web ok   " : "web WRONG" } ?? "web -    ") \(result.item.part.rawValue) \(result.item.id): \(result.line)") }
        for part in [DecisionCase.Part.tune, .held] {
            let all = results.filter { $0.item.part == part }, yes = all.filter { !$0.item.has.isEmpty }, no = all.filter { $0.item.has.isEmpty }
            if !all.isEmpty { print("MATTERS \(part.rawValue): found \(yes.count { $0.isRight }) of \(yes.count); left alone \(no.count { $0.isRight }) of \(no.count); web right \(all.count { $0.isWebRight == true }) of \(all.count { $0.isWebRight != nil })") }
        }
        let paid = Self.prices.withLock { $0 }
        print("MATTERS \(paid.count) checks with \(cli.matterModel), \(paid.reduce(0, +) / Double(max(paid.count, 1))) dollars each at list prices")
    }

    /// Cases kept outside the repository, so that nobody tunes on them: JSON with id, language, has, chunks.
    private static func outside() throws -> [MatterCase]? {
        struct Outside: Decodable { let id, language: String, has, chunks: [String]; let web: [String]? }
        guard let path = ProcessInfo.processInfo.environment["BARUCH_MATTERS_FILE"] else { return nil }
        return try JSONDecoder().decode([Outside].self, from: Data(contentsOf: URL(filePath: path))).map {
            MatterCase(id: $0.id, part: .held, language: $0.language == "hebrew" ? .hebrew : .english, has: $0.has, web: $0.web, most: $0.chunks.count,
                       talk: $0.chunks.joined(separator: "\n---\n"))
        }
    }

    private static let prices = Mutex<[Double]>([])

    private static func ask(_ item: MatterCase, _ cli: ClaudeCLI) async -> (MatterCase, Bool, Bool?, String) {
        var soFar = "", looked = item.earlier.map { MatterDecision.Topic(query: $0) }, found: [MatterDecision.Topic] = [], number = 0, places: [Int] = []
        for (place, part) in item.talk.components(separatedBy: "\n---\n").enumerated() {
            let lines = part.split(whereSeparator: \.isNewline).map { text in
                number += 1
                let isMe = text.hasPrefix("Me: ")
                return TranscriptLine(speaker: isMe ? .me : .them, time: Date(timeIntervalSinceNow: Double(number * 6 - 90)), text: String(text.dropFirst(isMe ? 4 : 6)))
            }
            let conversation = CallLookups.Conversation(language: item.language, background: "", userName: "Noa Barak", participants: [], recent: [], microphoneOnly: false)
            do {
                let reply = try await cli.run(AssistantRequest(instructions: Prompts.matterInstructions(searchesWeb: true, microphoneOnly: false),
                                                               prompt: Prompts.matterPrompt(conversation, soFar: soFar, new: lines, earlier: looked.map(\.remembered)), timeout: .seconds(40), isSmall: true, isAboutCall: true))
                prices.withLock { $0.append(reply.usage.listPriceUSD) }
                guard let json = HostAssistant.json(in: reply.text) else { return (item, false, nil, "no JSON: \(reply.text.prefix(200))") }
                let decision = try JSONDecoder().decode(MatterDecision.self, from: json)
                soFar = decision.summary
                if let topic = decision.topic?.unseen(after: looked) { found.append(topic); places.append(place); looked.append(topic) }
            } catch { return (item, false, nil, "failed: \(error)") }
        }
        let isRight = item.has.isEmpty ? found.isEmpty
            : found.count <= item.most && found.contains { topic in item.has.contains { topic.query.lowercased().contains($0) } }
        // Nothing for the web, or the right name each time there is one.
        let searches = found.map { $0.web.lowercased() }.filter { !$0.isEmpty }
        let isWebRight = item.web.map { names in names.isEmpty ? searches.isEmpty : !searches.isEmpty && searches.allSatisfy { web in names.contains { web.contains($0) } } }
        return (item, isRight, isWebRight, found.isEmpty ? "-" : zip(places, found).map { "\($0): \($1.query) | web: \($1.web.isEmpty ? "-" : $1.web)\($1.wantsCV ? " | cv" : "")" }.joined(separator: "  THEN  "))
    }
}

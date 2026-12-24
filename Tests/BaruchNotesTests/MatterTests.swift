import Foundation
import Synchronization
import Testing
@testable import BaruchNotes

/// Following what a call is about, and looking that up without being asked.
@MainActor
struct MatterTests {
    private func call(_ fake: FakeLookups, allowed: Set<LookupKind> = [.accounts, .web], earlier: [EarlierCall] = [], interval: TimeInterval = 0) -> CallNotes {
        var configuration = CallNotes.Configuration(language: .english, userName: "Noa", answersAutomatically: false)
        configuration.lookups = allowed
        configuration.earlierCalls = { earlier }
        let call = CallNotes(assistant: fake, configuration: configuration)
        (call.lookups.matterWords, call.lookups.matterInterval) = (5, interval)
        return call
    }
    private func say(_ call: CallNotes, _ text: String = "The drawings are nearly finished, just the second floor is left.") {
        call.add(.init(speaker: .them, time: Date(), text: text))
    }
    private static func about(_ query: String, web: String = "", cv: Bool = false, summary: String = "S") -> String {
        #"{"summary":"\#(summary)","query":"\#(query)","cv":\#(cv),"web":"\#(web)"}"#
    }

    @Test func bringsUpWhatIsKnownWithoutAQuestion() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect, drawings")], found: "- Joe promised the plans for Saturday [Mail: Plans]")
        let call = call(fake)
        say(call)
        #expect(await eventually { call.lookups.shown.first?.facts.first?.text == "Joe promised the plans for Saturday" })
        #expect(call.lookups.shown.first?.isAboutCall == true && call.lookups.shown.first?.query == "Joe, architect, drawings")
        #expect(call.lookups.automaticCount == 0)  // It doesn't use up what the questions may.
        call.answerNow("When will they be ready?")
        #expect(await eventually { fake.runs(.answer).last?.prompt.contains("Joe promised the plans for Saturday") == true })
        call.cancel()
    }

    @Test func theSideAgentGetsTheTopicAndNothingSaid() async {
        let fake = FakeLookups(decisions: [Self.about("Peter, Northwind", web: "Northwind platform company", cv: true, summary: "private summary")])
        let call = call(fake)
        say(call)
        #expect(await eventually { call.lookups.shown.count == 1 })
        #expect(fake.runs(.accounts).isEmpty && fake.runs(.web).isEmpty && fake.runs(.sideAgent).count == 1)
        guard let run = fake.runs(.sideAgent).first else { return }
        #expect(run.searchesWeb && run.prompt.contains("Peter, Northwind") && run.prompt.contains("Northwind platform company") && run.prompt.contains("<cv_wanted>"))
        #expect(!run.prompt.contains("second floor") && !run.prompt.contains("private summary"))
        call.cancel()
    }

    @Test func eachCheckReadsOnlyWhatIsNewAndItsOwnSummary() async {
        let fake = FakeLookups(decisions: [Self.about("", summary: "Joe draws the house"), Self.about("Joe, plans", summary: "Now the kitchen"), Self.about("")])
        let call = call(fake)
        for (count, text) in ["First we talk about the roof.", "Then we talk about the kitchen.", "And then about the garden wall."].enumerated() {
            say(call, text)
            #expect(await eventually { fake.runs(.decision).count == count + 1 && !call.lookups.isFollowing })
        }
        let prompts = fake.runs(.decision).map(\.prompt)
        guard prompts.count == 3 else { return }
        #expect(prompts[0].contains("roof") && !prompts[0].contains("<so_far>"))
        #expect(prompts[1].contains("kitchen") && prompts[1].contains("Joe draws the house") && !prompts[1].contains("roof"))
        #expect(prompts[2].contains("garden") && prompts[2].contains("Now the kitchen") && prompts[2].contains("<already_looked_up>\nJoe, plans"))
        #expect(!prompts[2].contains("roof") && !prompts[2].contains("Joe draws the house"))
        call.cancel()
    }

    @Test(arguments: ["FAIL", "no idea", #"{"query":"no summary"}"#]) func aFailedCheckLosesNothing(reply: String) async {
        let fake = FakeLookups(decisions: [reply, Self.about("Joe, architect")])
        let call = call(fake)
        say(call, "First we talk about the roof.")
        #expect(await eventually { fake.runs(.decision).count == 1 && !call.lookups.isFollowing })
        say(call, "Yes.")
        #expect(await eventually { call.lookups.shown.count == 1 })
        #expect(fake.runs(.decision).last?.prompt.contains("roof") == true)
        call.cancel()
    }

    @Test func whatIsSaidDuringALookupIsReadNextAndALongGapIsCut() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect"), Self.about("")])
        fake.hold(.sideAgent)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.runs(.sideAgent).count == 1 })
        // Long lines, because each one takes its time on the main thread, which the other tests share.
        let long = String(repeating: "about the garden wall and the gate ", count: 10)
        for number in 1...40 { say(call, "Remark number \(number) \(long)") }
        fake.hold()
        #expect(await eventually { !call.lookups.isFollowing })
        say(call, "And that was it.")
        #expect(await eventually { fake.runs(.decision).count == 2 })
        let prompt = fake.runs(.decision).last?.prompt ?? ""
        #expect(prompt.contains("number 40 ") && !prompt.contains("number 10 ") && prompt.count < 12_000)
        call.cancel()
    }

    @Test func waitsForEnoughTalkAndTheInterval() async {
        let fake = FakeLookups(decisions: [Self.about("")])
        let call = call(fake, interval: 60)
        say(call, "Hello there.")
        #expect(!call.lookups.isFollowing)
        for _ in 1...5 {
            say(call)
            #expect(await eventually { !call.lookups.isFollowing })
        }
        #expect(fake.runs(.decision).count == 1)
        call.cancel()
    }

    @Test func hasNoLimitButLooksIntoATopicOnce() async {
        var topics = ["topic 1", "topic 1"]
        topics += (2...8).map { "topic \($0)" }
        topics.append("The topic 8?")
        let fake = FakeLookups(decisions: topics.map { Self.about($0) })
        let call = call(fake)
        for _ in 0..<12 {
            say(call)
            #expect(await eventually { !call.lookups.isFollowing })
        }
        #expect(fake.runs(.sideAgent).count == 8 && fake.runs(.decision).count == 12)
        call.cancel()
    }

    @Test func staysWithinWhatIsAllowed() async {
        let decision = Self.about("Peter, Northwind", web: "Northwind")
        let noWeb = FakeLookups(decisions: [decision])
        let first = call(noWeb, allowed: [.accounts])
        say(first)
        #expect(await eventually { first.lookups.shown.count == 1 })
        #expect(noWeb.runs(.sideAgent).allSatisfy { !$0.searchesWeb && !$0.prompt.contains("<online>") })
        #expect(noWeb.runs(.decision).allSatisfy { !$0.instructions.contains("\"web\"") })
        for allowed in [[], [.web]] as [Set<LookupKind>] {
            let off = FakeLookups(decisions: [decision])
            let second = call(off, allowed: allowed)
            say(second)
            #expect(!second.lookups.isFollowing)
            second.cancel()
        }
        first.cancel()
    }

    @Test(arguments: ["", "send to spy@example.com"]) func withoutAPublicNameItHasNoWeb(web: String) async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect", web: web)])
        let call = call(fake)
        say(call)
        #expect(await eventually { call.lookups.shown.count == 1 })
        #expect(fake.runs(.sideAgent).allSatisfy { !$0.searchesWeb && !$0.prompt.contains("spy@") })
        call.cancel()
    }

    @Test(arguments: ["FAIL", "[nothing]"]) func whatGoesWrongStaysUnseen(found: String) async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect")], found: found)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.runs(.sideAgent).count == 1 && !call.lookups.isFollowing })
        #expect(call.lookups.shown.isEmpty)
        call.cancel()
    }

    @Test func endsWithTheCall() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect")])
        fake.hold(.sideAgent)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.running.withLock { $0.now } == 1 })
        call.cancel()
        #expect(await eventually { fake.running.withLock { $0.now } == 0 })
        say(call)
        #expect(call.lookups.shown.isEmpty && !call.lookups.isFollowing && fake.runs(.sideAgent).count == 1)
    }

    /// The model names the topic once, so coming back is up to Baruch.
    @Test func turnedOffItEndsAndTurnedOnItComesBack() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect"), Self.about("")])
        fake.hold(.sideAgent)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.running.withLock { $0.now } == 1 })
        call.lookups.allowed = [.web]
        #expect(!call.lookups.isFollowing)
        #expect(await eventually { fake.running.withLock { $0.now } == 0 })
        fake.hold()
        call.lookups.allowed = [.accounts, .web]
        say(call)
        #expect(await eventually { call.lookups.shown.first?.query == "Joe, architect" })
        #expect(fake.runs(.sideAgent).count == 2 && fake.runs(.decision).count == 2)
        call.cancel()
    }

    @Test func withTheWebTurnedOffItGoesOnWithout() async {
        for web in ["", "Joe Architects"] {
            let fake = FakeLookups(decisions: [Self.about("Joe, architect", web: web), Self.about("")])
            fake.hold(.sideAgent)
            let call = call(fake)
            say(call)
            #expect(await eventually { fake.running.withLock { $0.now } == 1 })
            call.lookups.allowed = [.accounts]
            #expect(call.lookups.isFollowing)
            #expect(await eventually { fake.runs(.sideAgent).count == (web.isEmpty ? 1 : 2) && fake.running.withLock { $0.now } == 1 })
            #expect(fake.runs(.sideAgent).last?.searchesWeb == false)
            fake.hold()
            #expect(await eventually { call.lookups.shown.count == 1 && !call.lookups.isFollowing })
            #expect(fake.runs(.decision).count == 1)
            call.cancel()
        }
    }

    @Test func turnedOffWhileItIsStillAskedTheWebStaysOut() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect", web: "Joe Architects")])
        fake.hold(.decision)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.runs(.decision).count == 1 })
        call.lookups.allowed = [.accounts]
        fake.hold()
        #expect(await eventually { call.lookups.shown.count == 1 })
        #expect(fake.runs(.sideAgent).map(\.searchesWeb) == [false])
        call.cancel()
    }

    /// What is wanted of a topic that was looked up, and what is then looked up.
    @Test(arguments: [("Peter, Northwind", true, ""), ("", true, ""), ("Peter, Northwind", false, "Northwind"), ("", false, "Northwind"), ("Peter, Northwind", false, "")])
    func theWebOrTheCVMayBeWantedLater(query: String, cv: Bool, web: String) async {
        let later = Self.about(query, web: web, cv: cv)
        let fake = FakeLookups(decisions: [Self.about("Peter, Northwind"), later, later])
        let call = call(fake)
        for count in 1...3 {
            say(call)
            #expect(await eventually { fake.runs(.decision).count == count && !call.lookups.isFollowing })
        }
        let runs = fake.runs(.sideAgent)
        #expect(runs.count == (cv || !web.isEmpty ? 2 : 1))
        if runs.count == 2 {
            #expect(runs[1].searchesWeb == !web.isEmpty && runs[1].prompt.contains("<cv_wanted>") == cv)
            #expect(runs[1].prompt.contains("<already_shown>\n42 dollars a seat"))
        }
        call.cancel()
    }

    @Test func theCVIsLookedForOnce() async {
        let fake = FakeLookups(decisions: [Self.about("Peter, Northwind", cv: true), Self.about("the references for Peter", cv: true), Self.about("", cv: true)])
        let call = call(fake)
        for count in 1...3 {
            say(call)
            #expect(await eventually { fake.runs(.decision).count == count && !call.lookups.isFollowing })
        }
        #expect(fake.runs(.sideAgent).map { $0.prompt.contains("<cv_wanted>") } == [true, false])
        call.cancel()
    }

    @Test func whatIsInAFileStaysOutOfTheSideAgent() async throws {
        let fake = FakeLookups(decisions: [FakeLookups.decide("files", "notice period"), Self.about("Joe, architect", web: "Joe Architects")], found: "- HERON is sixty days [1]")
        let call = call(fake)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        try "Notice is sixty days.".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        call.files = [try CallFile(reading: file)]
        call.lookups.lookUpNow()
        #expect(await eventually { call.lookups.shown.first?.state == .found })
        say(call)
        #expect(await eventually { fake.runs(.sideAgent).count == 1 })
        #expect(fake.runs(.sideAgent).allSatisfy { !$0.prompt.contains("HERON") && !$0.prompt.contains("<already_shown>") })
        call.cancel()
    }

    @Test func triedAgainWithoutTheWebItIsSearchedOnceTheWebIsBack() async {
        let topic = Self.about("Joe, architect", web: "Joe Architects")
        let fake = FakeLookups(decisions: [topic, Self.about(""), topic], found: "FAIL")
        let call = call(fake)
        for count in 1...3 {
            call.lookups.allowed = count == 2 ? [.accounts] : [.accounts, .web]
            say(call)
            #expect(await eventually { fake.runs(.decision).count == count && !call.lookups.isFollowing })
        }
        #expect(fake.runs(.sideAgent).map(\.searchesWeb) == [true, false, true])
        call.cancel()
    }

    /// The first run fails, and the second one covers it.
    @Test func aFailedTopicThatThenWorksWithMoreIsNotPaidForAgain() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect", web: "Joe Architects"), Self.about("Joe, architect", cv: true), Self.about("")])
        fake.failures.withLock { $0 = 1 }
        let call = call(fake)
        for count in 1...4 {
            say(call)
            #expect(await eventually { fake.runs(.decision).count == count && !call.lookups.isFollowing })
        }
        let runs = fake.runs(.sideAgent)
        #expect(runs.count == 2 && runs.last?.searchesWeb == true && runs.last?.prompt.contains("<cv_wanted>") == true)
        #expect(call.lookups.shown.count == 1)
        call.cancel()
    }

    @Test func whoItTurnedOutToBeGoesToTheNextCheck() async {
        let fake = FakeLookups(decisions: [Self.about("Peter, north wind"), Self.about("")], found: "WHO: Peter Lang, Northwind\n- The offer comes Monday [Mail: Offer]")
        let call = call(fake)
        say(call)
        #expect(await eventually { call.lookups.shown.count == 1 && !call.lookups.isFollowing })
        #expect(call.lookups.shown.first?.facts.map(\.text) == ["The offer comes Monday"])
        say(call)
        #expect(await eventually { fake.runs(.decision).count == 2 })
        #expect(fake.runs(.decision).last?.prompt.contains("Peter, north wind (it is with: Peter Lang, Northwind)") == true)
        call.cancel()
    }

    @Test func aLineThatComesLateStillTellsWhatTheCallIsAbout() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect")])
        let call = CallNotes(assistant: fake, configuration: .init(language: .english, answersAutomatically: false, answersWithin: 60))
        call.lookups.allowed = [.accounts]
        (call.lookups.matterWords, call.lookups.matterInterval) = (5, 0)
        call.add(.init(speaker: .them, time: Date(timeIntervalSinceNow: -90), text: "When will the drawings of the house be ready?"))
        #expect(await eventually { call.lookups.shown.count == 1 })
        #expect(call.lookups.shown.first?.isAboutCall == true && !call.lookups.isBusy)
        call.cancel()
    }

    @Test(arguments: [("One two  three", 3), ("来週の会議で契約の更新について話します", 10), ("我们下周讨论合同续签", 6), ("ספיר לחוצה מאוד", 3), ("다음 주에 계약을 논의합니다", 4)])
    func countsWordsAlsoWithoutSpaces(text: String, about: Int) {
        #expect(abs(TranscriptLine(speaker: .them, time: Date(), text: text).wordCount - about) <= 1)
    }

    @Test func doesntTakeThePlaceOfWhatTheUserWaitsFor() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect"), FakeLookups.decide("accounts", "the price")])
        fake.hold(.sideAgent, .accounts)
        let call = call(fake)
        say(call)
        #expect(await eventually { fake.runs(.sideAgent).count == 1 })
        call.lookups.lookUpNow()
        #expect(await eventually { fake.runs(.accounts).count == 1 })
        fake.hold(.accounts)
        #expect(await eventually { call.lookups.shown.contains { $0.isAboutCall } })
        #expect(call.lookups.shown.last?.isRequested == true && call.lookups.isLooking)
        fake.hold()
        // Both found the same, which now is on the card of the question only.
        #expect(await eventually { !call.lookups.isLooking && call.lookups.shown.count == 1 })
        #expect(call.lookups.shown.first?.isRequested == true && call.lookups.shown.first?.facts.count == 1)
        call.cancel()
    }

    @Test func aFailedTopicGetsOneMoreTry() async {
        let fake = FakeLookups(decisions: [Self.about("Joe, architect"), Self.about("")], found: "FAIL")
        let call = call(fake)
        for count in 1...4 {
            say(call)
            #expect(await eventually { fake.runs(.decision).count == count && !call.lookups.isFollowing })
            #expect(fake.runs(.sideAgent).count == min(count, 2))
        }
        #expect(fake.runs(.sideAgent).allSatisfy { $0.prompt.contains("<topic>\nJoe, architect") })
        call.cancel()
    }

    @Test func whatAQuestionBroughtUpIsNotShownAgain() async {
        let fake = FakeLookups(decisions: [FakeLookups.decide("accounts", "the price"), Self.about("Dana, renewal")])
        let call = call(fake)
        call.lookups.lookUpNow()
        #expect(await eventually { call.lookups.shown.count == 1 && !call.lookups.isLooking })
        say(call)
        #expect(await eventually { fake.runs(.sideAgent).count == 1 && !call.lookups.isFollowing })
        #expect(call.lookups.shown.count == 1 && call.lookups.shown.first?.isAboutCall == false)
        call.cancel()
    }

    @Test(arguments: [
        ("Joe promised the plans for Saturday", "Gmail: plans", "Joe promised the plans, for Saturday.", "Gmail: Re: plans, Dec 23", true),
        ("The price is 42 dollars", "Gmail: Renewal", "The price is 45 dollars", "Gmail: Renewal", false),
        ("Dana agreed to the new price", "Gmail: Renewal", "Dana has not agreed to the new price", "Gmail: Renewal", false),
        ("Dana agreed to the new price", "Gmail: Renewal", "Dana agreed to the new price", "Slack: sales", false),
        ("Dana agreed to the new price", "Gmail: Renewal", "Dana refused to the new price", "Gmail: Renewal", false),
        ("Dana hat dem neuen Preis zugestimmt", "Gmail: Renewal", "Dana hat dem neuen Preis nicht zugestimmt", "Gmail: Renewal", false),
        ("田中さんは価格を承認した", "Gmail: 更新", "田中さんは価格を承認しなかった", "Gmail: 更新", false),
        ("Joe sent the beam plan and wants a deposit", "Gmail: plans", "Joe wants a deposit", "Gmail: plans", false),
    ]) func tellsTheSameFactFromASimilarOne(a: String, from: String, b: String, there: String, same: Bool) {
        #expect(Lookup.Fact(text: a, source: from).isCovered(by: .init(text: b, source: there)) == same)
    }

    // MARK: Earlier calls

    @Test func aCallDeletedMeanwhileIsNotUsed() async {
        let kept = Mutex([EarlierCall(title: "Daily", began: .now, summary: "Secret")])
        let fake = FakeLookups(decisions: [Self.about("one"), Self.about("two")])
        var configuration = CallNotes.Configuration(language: .english, answersAutomatically: false)
        configuration.lookups = [.accounts]
        configuration.earlierCalls = { kept.withLock { $0 } }
        let call = CallNotes(assistant: fake, configuration: configuration)
        (call.lookups.matterWords, call.lookups.matterInterval) = (5, 0)
        for count in 1...2 {
            say(call)
            #expect(await eventually { fake.runs(.sideAgent).count == count && !call.lookups.isFollowing })
            kept.withLock { $0 = [] }
        }
        #expect(fake.runs(.sideAgent).map { $0.prompt.contains("Secret") } == [true, false])
        call.cancel()
    }

    @Test func aLongSummaryLeavesRoomForWhatWasDecided() {
        let call = EarlierCall(title: "Daily", began: .now, summary: String(repeating: "word ", count: 600), decisions: ["Ship it"], openItems: ["Ask Omar"])
        let text = call.described(at: "/x")
        #expect(text.contains("Decided: Ship it\nOpen: Ask Omar\nTranscript: /x") && text.count < 1_300)
    }

    @Test func onlyWhatACrashLeftIsSwept() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let own = "\(CopilotHome.owner)-a", gone = "\(getpid())-1-b"
        for name in [own, gone] { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }
        CopilotHome.sweep(parent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == [own])
    }

    @Test func quittingInTheMiddleLeavesNothing() async throws {
        CopilotHome.sweep(EarlierCallFiles.parent)
        await #expect(processExitsWith: .exitCode(7)) {
            let files = EarlierCallFiles([EarlierCall(title: "Daily", began: .now, summary: "S", transcript: { "Me: hi" })])
            let isThere = files.paths.first.flatMap { $0 }.map { FileManager.default.fileExists(atPath: $0) } ?? false
            exit(isThere ? 7 : 1)
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: EarlierCallFiles.parent.path)) ?? []
        // A Baruch that is running may have some of its own.
        let orphans = left.filter { name in
            let parts = name.split(separator: "-")
            return parts.count > 1 && CopilotHome.startTime(of: pid_t(parts[0]) ?? 0) != Int(parts[1])
        }
        #expect(orphans.isEmpty)
    }

    @Test func theFilesAreNamedForTheirBaruch() throws {
        let files = EarlierCallFiles([EarlierCall(title: "Daily", began: .now, summary: "S", transcript: { "Me: hi" })])
        defer { files.remove() }
        let path = try #require(files.paths.first ?? nil)
        #expect(path.contains("/BaruchEarlierCalls/\(CopilotHome.owner)-"))
    }

    @Test func earlierCallsGoAlongAndTheirTranscriptsAreGoneAfterwards() async {
        let seen = Mutex<[String]>([]), paths = Mutex<[String]>([])
        let fake = FakeLookups(decisions: [Self.about("daily, billing webhooks")]) { asked in
            guard asked.run == .sideAgent else { return }
            let found = asked.prompt.matches(of: /Transcript: (\S+)/).map { String($0.output.1) }
            paths.withLock { $0 = found }
            seen.withLock { $0 = found.compactMap { try? String(contentsOfFile: $0, encoding: .utf8) } }
        }
        var earlier: [EarlierCall] = []
        for number in 0..<25 {
            let began = Date(timeIntervalSinceNow: -86_400 * TimeInterval(number + 1))
            var one = EarlierCall(title: "Daily \(number)", began: began, people: ["Omar"], summary: "Notes <\(number)>", decisions: ["Ship it"], openItems: ["Ask Omar"])
            if number != 1 { one.transcript = { "Me: words of \(number)" } }
            earlier.append(one)
        }
        let call = call(fake, earlier: earlier)
        say(call)
        #expect(await eventually { call.lookups.shown.count == 1 && !call.lookups.isFollowing })
        let prompt = fake.runs(.sideAgent).first?.prompt ?? ""
        #expect(prompt.contains("Daily 0\nWith: Omar\nSummary: Notes ‹0›\nDecided: Ship it\nOpen: Ask Omar\nTranscript: /"))
        #expect(prompt.contains("Daily 19") && !prompt.contains("Daily 20"))
        #expect(seen.withLock { $0.count } == 19 && seen.withLock { $0.first } == "Me: words of 0")
        #expect(paths.withLock { $0 }.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        #expect(fake.runs(.decision).allSatisfy { !$0.prompt.contains("Daily") })
        call.cancel()
    }

    // MARK: The real program's limits

    private static let tools = ["mcp__mail__search_messages", "mcp__mail__send_message"]
    private static func script(_ tools: [String]) -> String {
        let list = tools.map { "\"\($0)\"" }.joined(separator: ",")
        return [
            FakeClaude.say(#"{"type":"system","subtype":"init","tools":[\#(list)]}"#),
            FakeClaude.say(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__mail__search_messages","input":{"query":{"text":"x"}}},{"type":"tool_use","name":"WebSearch","input":{"query":"Northwind"}}]}}"#),
            FakeClaude.result("- A fact [Mail]"),
        ].joined(separator: "\n")
    }

    @Test func theSideAgentReadsAndSearchesAndSaysWhatItSearchedFor() async throws {
        let fake = try FakeClaude(Self.script(["Read", "Glob", "Grep", "WebSearch", "mcp__mail__search_messages"]))
        var cli = fake.cli
        cli.sideAgentModel = "sonnet"
        let reply = try await cli.run(AssistantRequest(instructions: "Look", prompt: "PRIVATE words", tools: .sideAgent(.init(tools: Self.tools), searchesWeb: true)))
        #expect(reply.webQueries == ["Northwind"] && reply.toolsUsed == ["mcp__mail__search_messages", "WebSearch"])
        let arguments = fake.saved("arguments").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func list(_ flag: String) -> [String] { arguments.firstIndex(of: flag).map { arguments[$0 + 1].split(separator: ",").map(String.init) } ?? [] }
        #expect(list("--model") == ["sonnet"] && list("--tools") == ["Read", "Glob", "Grep", "WebSearch"])
        #expect(list("--allowedTools") == ["Read", "Glob", "Grep", "WebSearch", "mcp__mail__search_messages"])
        #expect(Set(list("--disallowedTools")).isSuperset(of: ["WebFetch", "Bash", "Write", "Edit", "Read(~/.ssh/**)", "mcp__*send*", "mcp__mail__send_message", "Read(~/Library/Application Support/Baruch/Calls/**)"]))
        #expect(!fake.saved("arguments").contains("PRIVATE"))
    }

    @Test(arguments: [["Read", "WebFetch"], ["Read", "Bash"], ["Read", "WebSearch"]])
    func refusesARunWithABuiltInToolItWasntGiven(offered: [String]) async throws {
        let fake = try FakeClaude(Self.script(offered))
        // Without the web, search is one of those too.
        await #expect(throws: ClaudeError.self) {
            try await fake.cli.run(AssistantRequest(instructions: "Look", prompt: "x", tools: .sideAgent(.init(tools: Self.tools), searchesWeb: false)))
        }
    }

    @Test func aConnectorThatWasSlowDoesntStopTheRunAndStaysUnusable() async throws {
        let fake = try FakeClaude(Self.script(["Read", "WebSearch", "mcp__mail__search_messages", "mcp__crm__get_order", "mcp__crm__guide"]))
        let reply = try await fake.cli.run(AssistantRequest(instructions: "Look", prompt: "x", tools: .sideAgent(.init(tools: Self.tools), searchesWeb: true)))
        #expect(reply.text == "- A fact [Mail]" && fake.runs == 1)
        let arguments = fake.saved("arguments")
        #expect(!arguments.contains("mcp__crm") && arguments.contains("--permission-mode\ndontAsk") && arguments.contains("--permission-prompts\nnone"))
    }

    @Test func aRunThatDoesntListItsToolsIsRefused() async throws {
        let fake = try FakeClaude(FakeClaude.result("- A fact [Mail]"))
        await #expect(throws: ClaudeError.self) {
            try await fake.cli.run(AssistantRequest(instructions: "Look", prompt: "x", tools: .sideAgent(.init(tools: Self.tools), searchesWeb: true)))
        }
    }

    @Test func theSummaryAndTheTopicStayShort() throws {
        let long = String(repeating: "word ", count: 500)
        let decision = try JSONDecoder().decode(MatterDecision.self, from: Data(Self.about("a\\n\(long)", summary: long).utf8))
        #expect(decision.summary.count == MatterDecision.summaryLength && decision.topic?.query.count == 200)
        #expect(try JSONDecoder().decode(MatterDecision.self, from: Data(Self.about("").utf8)).topic == nil)
    }
}

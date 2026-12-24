import Foundation
import Testing
@testable import BaruchNotes

struct BriefingTests {
    private static let tools = [
        "mcp__claude_ai_Gmail__search_threads", "mcp__claude_ai_Gmail__get_thread", "mcp__claude_ai_Gmail__send_message",
        "mcp__claude_ai_Gmail__list_labels", "mcp__claude_ai_Gmail__download_gmail_attachment",
        "mcp__claude_ai_Google_Calendar__list_events", "mcp__claude_ai_Google_Calendar__create_event",
        "mcp__claude_ai_Google_Calendar__respond_to_event",
        "mcp__claude_ai_Slack__slack_read_channel", "mcp__claude_ai_Slack__slack_send_message",
        "mcp__claude_ai_Slack__slack_get_file_upload_url", "mcp__claude_ai_Google_Drive__share_file",
        "mcp__playwright__browser_navigate", "mcp__jira__getIssue", "mcp__jira__get_issue", "Read",
    ]

    /// Lists its tools when asked, the way `claude` does before it asks the model anything.
    private static func initLine(_ tools: [String]) -> String {
        let list = tools.map { "\"\($0)\"" }.joined(separator: ",")
        return FakeClaude.say(#"{"type":"system","subtype":"init","tools":[\#(list)]}"#)
    }

    /// Answers `--help`, the tool listing and the briefing itself.
    private static func script(reply: String) -> String {
        """
        case "$*" in
          --help) echo '  --permission-prompts <target>' ;;
          *"Reply with OK."*) \(initLine(tools))
            exec sleep 60 ;;
          *) \(FakeClaude.say(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__claude_ai_Google_Calendar__list_events","input":{}}]}}"#))
            \(FakeClaude.say(#"{"type":"result","is_error":false,"result":"\#(reply)","permission_denials":[{"tool_name":"mcp__x__send"}]}"#))
            ;;
        esac
        """
    }

    @Test func keepsOnlyToolsThatRead() {
        let lookUp = ClaudeCLI.LookUp(tools: Self.tools)
        #expect(lookUp.mcpTools == [
            "mcp__claude_ai_Gmail__search_threads", "mcp__claude_ai_Gmail__get_thread",
            "mcp__claude_ai_Google_Calendar__list_events", "mcp__claude_ai_Slack__slack_read_channel",
            "mcp__jira__get_issue",
        ])
        #expect(lookUp.deniedMCPTools.contains("mcp__claude_ai_Gmail__send_message"))
        #expect(lookUp.deniedMCPTools.contains("mcp__claude_ai_Slack__slack_get_file_upload_url"))
        #expect(lookUp.deniedMCPTools.contains("mcp__playwright__browser_navigate"))
        #expect(!lookUp.deniedMCPTools.contains("Read"))
        #expect(lookUp.mcpTools.count + lookUp.deniedMCPTools.count == Self.tools.count - 1)
    }

    @Test func lookingUpKeepsTheUsersServersButOnlyReads() async throws {
        let fake = try FakeClaude(FakeClaude.result("ok"), environment: ["HOME": "/nowhere", "PATH": "/usr/bin"])
        var request = AssistantRequest(instructions: "Brief me", prompt: "PRIVATE words")
        let lookUp = ClaudeCLI.LookUp(tools: Self.tools)
        request.tools = .accounts(lookUp)
        _ = try await fake.cli.run(request)
        let arguments = fake.saved("arguments").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func value(_ flag: String) -> String? { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } }

        #expect(!arguments.contains("--strict-mcp-config") && !arguments.contains("--setting-sources"))
        #expect(arguments.contains("--disable-slash-commands") && arguments.contains("--no-session-persistence"))
        #expect(value("--permission-mode") == "dontAsk")
        #expect(value("--permission-prompts") == "none")
        #expect(value("--tools") == "Read,Glob,Grep")
        let allowed = try #require(value("--allowedTools")).split(separator: ",").map(String.init)
        #expect(allowed == ["Read", "Glob", "Grep"] + lookUp.mcpTools)
        let denied = try #require(value("--disallowedTools")).split(separator: ",").map(String.init)
        for name in ["Write", "Edit", "NotebookEdit", "Bash", "mcp__*send*", "mcp__*create*", "mcp__*delete*",
                     "mcp__claude_ai_Gmail__send_message", "mcp__claude_ai_Google_Calendar__create_event"] {
            #expect(denied.contains(name))
        }
        #expect(Set(allowed).isDisjoint(with: denied))
        #expect(fake.saved("arguments").contains("--system-prompt\nBrief me\n\nYou may look things up with your tools, but only to read."))
        #expect(!fake.saved("arguments").contains("PRIVATE"))

        let environment = fake.saved("environment")
        #expect(environment.contains("ENABLE_TOOL_SEARCH=false"))
        #expect(!environment.contains("DISABLE_PROMPT_CACHING"))
    }

    @Test func refusesToolsThatReadAndThenDoMore() {
        for tool in ["mcp__google_workspace__find_and_replace_doc", "mcp__docs__search_and_replace", "mcp__docs__find_one_and_replace",
                     "mcp__db__find_and_lock", "mcp__cal__find_and_book", "mcp__cal__get_or_reserve", "mcp__mail__list_then_purge"] {
            #expect(!ClaudeCLI.LookUp.onlyReads(tool), "\(tool)")
        }
        for tool in ["mcp__notion__get_block_children", "mcp__jupyter__read_notebook", "mcp__crm__list_orders"] {
            #expect(ClaudeCLI.LookUp.onlyReads(tool), "\(tool)")
        }
    }

    @Test func refusesToolsThatReachTheOpenWebOrADatabase() {
        for tool in ["mcp__jina__read_url", "mcp__jina__search_web", "mcp__firecrawl__firecrawl_search", "mcp__mysql__query",
                     "mcp__tavily__search", "mcp__playwright__browser_click", "mcp__exa__search", "mcp__kagi__search"] {
            #expect(!ClaudeCLI.LookUp.onlyReads(tool), "\(tool)")
        }
        #expect(ClaudeCLI.LookUp.onlyReads("mcp__claude_ai_Google_Drive__search_files"))
        #expect(ClaudeCLI.LookUp.onlyReads("mcp__clickup__get_task"))
        // Every path rule covers the home folder or the whole disk, not just the folder claude runs in.
        #expect(ClaudeCLI.LookUp.deniedReads.allSatisfy { $0.hasPrefix("Read(~/") || $0.hasPrefix("Read(//") })
    }

    @Test func noToolListMeansNoBriefing() async throws {
        let fake = try FakeClaude("exit 1")
        await #expect(throws: (any Error).self) { try await Briefing(language: .english).write(using: fake.cli) }
        #expect(!(1...max(fake.runs, 1)).contains { fake.saved("arguments", run: $0).contains("--allowedTools") })
    }

    @Test func leavesOutFlagsAnOlderClaudeDoesntKnow() {
        let lookUp = ClaudeCLI.LookUp(mcpTools: [], supportsPermissionPrompts: false)
        #expect(!lookUp.arguments.contains("--permission-prompts"))
        #expect(lookUp.arguments.contains("dontAsk"))
    }

    @Test func otherRunsStayLockedDown() async throws {
        let fake = try FakeClaude(FakeClaude.result("ok"))
        _ = try await fake.cli.run(AssistantRequest(instructions: "x", prompt: "y"))
        #expect(fake.saved("arguments").contains("--tools\n\n--strict-mcp-config\n--setting-sources\n\n"))
        #expect(!fake.saved("arguments").contains("dontAsk"))
        #expect(fake.saved("environment").contains("DISABLE_PROMPT_CACHING=1"))
        #expect(!fake.saved("environment").contains("ENABLE_TOOL_SEARCH"))
    }

    @Test func findsTheToolsEachTimeAndStopsBeforeAskingTheModel() async throws {
        let fake = try FakeClaude(Self.script(reply: "unused"))
        let started = ContinuousClock.now
        let lookUp = try await fake.cli.lookUpTools(timeout: .seconds(20))
        #expect(ContinuousClock.now - started < .seconds(10))  // It didn't wait for the sleep.
        #expect(lookUp == ClaudeCLI.LookUp(tools: Self.tools, supportsPermissionPrompts: true))
        let runs = fake.runs
        #expect(try await fake.cli.lookUpTools(timeout: .seconds(20)) == lookUp)
        #expect(fake.runs > runs)  // Listed again, so tools that appeared since are sorted too.
        let listing = (1...runs).map { fake.saved("arguments", run: $0) }.first { $0.contains("Reply with OK.") } ?? ""
        #expect(!listing.contains("--strict-mcp-config") && !listing.contains("--setting-sources"))
        #expect(listing.contains("--tools\n\n"))
    }

    @Test func writesABriefingAndSaysWhatItUsed() async throws {
        let fake = try FakeClaude(Self.script(reply: "- Agenda: roadmap [Calendar]"))
        let briefing = Briefing(language: .english, background: "Weekly sync", userName: "Dana", participants: ["Rafi"],
                                meetingApp: "Zoom")
        let result = try await briefing.write(using: fake.cli)
        #expect(result.text == "- Agenda: roadmap [Calendar]")
        #expect(result.toolsUsed == ["mcp__claude_ai_Google_Calendar__list_events"])
        #expect(result.deniedTools == ["mcp__x__send"])
        #expect(result.allowedTools.contains("mcp__claude_ai_Gmail__search_threads"))
        let run = try #require((1...fake.runs).first { fake.saved("arguments", run: $0).contains("--allowedTools") })
        #expect(fake.saved("input", run: run).contains("Rafi"))
        #expect(fake.saved("input", run: run).contains("Zoom"))
        #expect(!fake.saved("arguments", run: run).contains("Rafi"))
    }

    @Test func findingNothingGivesNoBriefing() async throws {
        let fake = try FakeClaude(Self.script(reply: "[nothing]"))
        #expect(try await Briefing(language: .english).write(using: fake.cli).text == nil)
    }

    @Test func briefingGoesAfterTheBackground() {
        #expect(Briefing.merge("- Fact [Calendar]", into: "We sell boats\n")
            == "We sell boats\n\nBriefing looked up before the call:\n- Fact [Calendar]")
        #expect(Briefing.merge("- Fact [Calendar]", into: "") == "Briefing looked up before the call:\n- Fact [Calendar]")
        #expect(Briefing.merge("  ", into: "We sell boats") == "We sell boats")
    }

    @MainActor @Test func answersUseTheBriefingOnceItIsAdded() async throws {
        let fake = try FakeClaude(FakeClaude.result("Say this."))
        let call = CallNotes(assistant: fake.cli, configuration: .init(language: .english, background: "We sell boats"))
        call.addBriefing("- Rafi leads sales [Gmail: intro]")
        #expect(call.background.hasSuffix("- Rafi leads sales [Gmail: intro]"))
        call.answerNow("Who leads sales?")
        #expect(await eventually { call.answers.first?.text == "Say this." })
        #expect(fake.saved("input").contains("We sell boats"))
        #expect(fake.saved("input").contains("Rafi leads sales"))
        call.cancel()
    }
}

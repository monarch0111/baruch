import Foundation
import Testing
@testable import BaruchNotes

struct ClaudeCLITests {
    private let request = ClaudeCLI.Request(instructions: "fixed instructions", prompt: "PRIVATE words from a call")

    @Test func streamsTextThenTheWholeReply() async throws {
        let fake = try FakeClaude([FakeClaude.delta("Hel"), FakeClaude.delta("lo"), FakeClaude.result("Hello")].joined(separator: "\n"))
        var pieces: [String] = []
        var reply: ClaudeCLI.Reply?
        for try await part in fake.cli.stream(request) {
            switch part {
            case .text(let text): pieces.append(text)
            case .reply(let whole): reply = whole
            }
        }
        #expect(pieces == ["Hel", "lo"])
        #expect(reply?.text == "Hello")
        #expect(reply?.usage == ClaudeUsage(calls: 1, inputTokens: 100, outputTokens: 7, listPriceUSD: 0.01))
    }

    @Test func keepsCallWordsOffTheCommandLineAndToolsOff() async throws {
        let fake = try FakeClaude(FakeClaude.result("ok"))
        var request = request
        request.jpeg = Data([0xFF, 0xD8])
        _ = try await fake.cli.run(request)
        #expect(!fake.saved("arguments").contains("PRIVATE"))
        #expect(fake.saved("arguments").contains("--tools\n\n--strict-mcp-config\n--setting-sources\n\n"))
        #expect(fake.saved("arguments").contains("--no-session-persistence"))
        #expect(fake.saved("input").contains("PRIVATE words from a call"))
        #expect(fake.saved("input").contains(#""data":"\/9g=""#))
    }

    @Test func dropsSessionVariablesAndKeysAndUsesAnEmptyFolder() async throws {
        let fake = try FakeClaude(FakeClaude.result("ok"), environment: [
            "HOME": "/nowhere", "PATH": "/usr/bin", "CLAUDE_CONFIG_DIR": "/config", "CLAUDECODE": "1",
            "CLAUDE_CODE_SESSION_ID": "x", "CLAUDE_EFFORT": "max", "AI_AGENT": "x", "ANTHROPIC_API_KEY": "x",
        ])
        _ = try await fake.cli.run(request)
        let environment = fake.saved("environment")
        #expect(environment.contains("CLAUDE_CONFIG_DIR=/config"))
        for name in ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_EFFORT", "AI_AGENT", "ANTHROPIC_API_KEY"] {
            #expect(!environment.contains("\(name)="))
        }
        #expect(environment.contains(":/nowhere/.local/bin:"))
        let folder = fake.saved("directory").trimmingCharacters(in: .newlines)
        #expect(folder.hasSuffix("/BaruchClaude"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).isEmpty)
    }

    @Test func sendsMoreInputThanAPipeHolds() async throws {
        let fake = try FakeClaude(FakeClaude.result("ok"))
        var request = request
        request.prompt = String(repeating: "שלום ", count: 60_000)
        _ = try await fake.cli.run(request)
        #expect(fake.saved("input").utf8.count > 500_000)
    }

    @Test(arguments: [
        ("Not logged in · Please run /login", ClaudeError.notLoggedIn),
        ("You've hit your limit · resets 3pm", .usageLimit(resetsAt: nil)),
        ("You've hit your weekly limit", .usageLimit(resetsAt: nil)),
        ("Overloaded", .failed("Overloaded")),
    ])
    func explainsFailures(message: String, expected: ClaudeError) async throws {
        let fake = try FakeClaude(FakeClaude.failure(message))
        await #expect(throws: expected) { try await fake.cli.run(request) }
    }

    @Test func saysWhenTheLimitResets() async throws {
        let limit = #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1797735000}}"#
        let fake = try FakeClaude(FakeClaude.say(limit) + "\n" + FakeClaude.failure("API Error"))
        await #expect(throws: ClaudeError.usageLimit(resetsAt: Date(timeIntervalSince1970: 1_797_735_000))) {
            try await fake.cli.run(request)
        }
    }

    @Test func reportsACrash() async throws {
        let fake = try FakeClaude("echo 'bad option' >&2; exit 2")
        await #expect(throws: ClaudeError.failed("bad option")) { try await fake.cli.run(request) }
    }

    @Test func reportsAMissingCommand() async {
        let cli = ClaudeCLI(executable: URL(filePath: "/nowhere/claude"))
        await #expect(throws: ClaudeError.notInstalled) { try await cli.run(request) }
        #expect(ClaudeCLI.search(["/nowhere"]) == nil)
    }

    @Test func usesTheCommandThatIsReady() async throws {
        let fake = try FakeClaude(FakeClaude.result("Hi"))
        let request = ClaudeCLI.Request(instructions: "Be brief", prompt: "Hello there")
        fake.cli.prepare(request)
        fake.cli.prepare(request)  // One is enough.
        #expect(await eventually { !fake.saved("arguments").isEmpty })
        #expect(fake.saved("input").isEmpty)
        #expect(try await fake.cli.run(request).text == "Hi")
        #expect(fake.runs == 1 && fake.saved("input").contains("Hello there"))
        #expect(try await fake.cli.run(request).text == "Hi")  // None is ready, so it starts one.
        #expect(fake.runs == 2)

        fake.cli.prepare(request)
        #expect(await eventually { !fake.saved("pid", run: 3).isEmpty })
        let pid = try #require(pid_t(fake.saved("pid", run: 3).trimmingCharacters(in: .whitespacesAndNewlines)))
        fake.cli.stopWaiting()
        #expect(await eventually { kill(pid, 0) != 0 })
    }

    @Test func timesOutAndStopsTheCommand() async throws {
        let fake = try FakeClaude("exec sleep 60")
        var request = request
        request.timeout = .seconds(1)
        await #expect(throws: ClaudeError.timedOut) { try await fake.cli.run(request) }
        #expect(await eventually { !isRunning(fake) })
    }

    @Test func cancellingStopsTheCommand() async throws {
        let fake = try FakeClaude("exec sleep 60")
        let task = Task { try await fake.cli.run(request) }
        #expect(await eventually { !fake.saved("pid").isEmpty })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await eventually { !isRunning(fake) })
    }

    private func isRunning(_ fake: FakeClaude) -> Bool {
        kill(Int32(fake.saved("pid").trimmingCharacters(in: .newlines)) ?? 0, 0) == 0
    }

    @Test func readsTheAccount() async throws {
        let fake = try FakeClaude(FakeClaude.say(#"{"loggedIn":true,"email":"a@example.com","orgName":"Example","subscriptionType":"max"}"#))
        #expect(try await fake.cli.account()
            == ClaudeAccount(isLoggedIn: true, email: "a@example.com", organization: "Example", plan: "max"))
        let loggedOut = try FakeClaude(FakeClaude.say(#"{"loggedIn":false}"#) + "\nexit 1")
        #expect(try await loggedOut.cli.account().isLoggedIn == false)
    }

    @Test func asksTheShellWhenTheUsualFoldersDontHaveIt() async throws {
        let shell = try FakeClaude("echo 'Welcome!'; echo \"$folder/claude\"") // stands in for the shell
        let path = shell.folder.appending(path: "claude").path
        #expect(await ClaudeCLI.askLoginShell(environment: ["SHELL": path])?.path == path)
        #expect(shell.saved("arguments") == "-lic\ncommand -v claude\n")
    }
}

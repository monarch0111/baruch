import Foundation
import Testing
@testable import BaruchNotes

struct AgyTests {
    @Test func checksAccountViaUsageSubcommand() async throws {
        let loggedIn = try FakeClaude("echo 'Quota:\nGemini Models  Weekly Limit Remaining  97%'")
        let cli1 = ClaudeCLI(executable: loggedIn.folder.appending(path: "claude"), provider: .agy)
        let account1 = try await cli1.account()
        #expect(account1.isLoggedIn)
        #expect(account1.organization == "Antigravity CLI")

        let loggedOut = try FakeClaude("echo 'Error: Please sign in to view account usage.'")
        let cli2 = ClaudeCLI(executable: loggedOut.folder.appending(path: "claude"), provider: .agy)
        let account2 = try await cli2.account()
        #expect(!account2.isLoggedIn)
    }

    @Test func streamsTextDeltasAndUsage() async throws {
        let fake = try FakeClaude(#"""
            cat <<'END'
            {"event":"init","conversation_id":"c1","init":{"cwd":"/tmp","tools":[]}}
            {"event":"step_update","step_update":{"step_type":"agent_response","state":"ACTIVE","text_delta":"Hel"}}
            {"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE","text_delta":"lo\n"}}
            {"event":"result","result":{"status":"SUCCESS","response":"Hello\n","usage":{"input_tokens":42,"output_tokens":9}}}
            END
            """#)
        let cli = ClaudeCLI(executable: fake.folder.appending(path: "claude"), provider: .agy)
        var pieces: [String] = []
        var reply: AssistantReply?
        for try await part in cli.stream(.init(instructions: "Be brief", prompt: "PRIVATE")) {
            switch part {
            case .text(let chunk): pieces.append(chunk)
            case .reply(let full): reply = full
            }
        }
        #expect(pieces == ["Hel", "lo\n"])
        #expect(reply?.text == "Hello")
        #expect(reply?.usage == ClaudeUsage(calls: 1, inputTokens: 42, outputTokens: 9, listPriceUSD: 0))
        #expect(fake.saved("input").contains("PRIVATE"))
        #expect(!fake.saved("arguments").contains("PRIVATE"))
    }

    @Test func readsStructuredOutputAndRemovesAttachments() async throws {
        let fake = try FakeClaude(#"""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --json-schema|--settings) test -s "$2" || exit 2; echo "$2" >> "$folder/run$n/files" ;;
                esac
                shift
            done
            test -s ".agents/hooks.json" || exit 3
            test ! -e "slide.jpg" || exit 4
            echo "$PWD/.agents/hooks.json" >> "$folder/run$n/files"
            cat <<'END'
            {"event":"result","result":{"status":"SUCCESS","response":"{\"summary\":\"ok\"}\n","structured_output":{"summary":"ok"},"usage":{"input_tokens":15,"output_tokens":7}}}
            END
            """#)
        let cli = ClaudeCLI(executable: fake.folder.appending(path: "claude"), provider: .agy)
        let request = AssistantRequest(instructions: "Summarize", prompt: "PRIVATE", jpeg: Data([1, 2, 3]), jsonSchema: #"{"type":"object"}"#)
        let reply = try await cli.run(request)
        #expect(reply.json == Data(#"{"summary":"ok"}"#.utf8))
        #expect(reply.usage.inputTokens == 15)
        #expect(reply.usage.outputTokens == 7)
        #expect(fake.saved("input").contains("PRIVATE"))
        #expect(!fake.saved("arguments").contains("PRIVATE"))
        let files = fake.saved("files").split(separator: "\n")
        #expect(files.count == 3)
        for file in files { #expect(!FileManager.default.fileExists(atPath: String(file))) }
    }

    /// The command agy runs before each tool. That agy obeys it was tried by hand with agy 1.6.1.
    @Test(arguments: [
        (#"{"toolCall":{"name":"finish","args":{}},"other":null}"#, "allow"),
        (#"{"toolCall":{"name":"read_file","args":{"Path":"/etc/hosts"}}}"#, "deny"),
        (#"{"toolCall":{"name":"call_mcp_tool","args":{"name":"finish"}}}"#, "deny"),
        (#"{"toolCall":{"name":"search_web","args":{}}}"#, "deny"),
        ("not json", "deny"), ("", "deny"),
    ]) func hookRefusesEveryToolButFinish(input: String, decision: String) throws {
        #expect(try Self.decide(input) == decision)
        #expect(try Self.decide(input, except: ["search_web"]) == (input.contains("search_web") ? "allow" : decision))
    }

    private static func decide(_ input: String, except allowed: [String] = []) throws -> String? {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", ClaudeCLI.agyHook(except: allowed)]
        (process.standardInput, process.standardOutput) = (stdin, stdout)
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        let reply = try JSONSerialization.jsonObject(with: output) as? [String: String]
        return reply?["decision"]
    }

    @Test func theLockOutlivesACancelledRequest() async throws {
        let fake = try FakeClaude(#"""
            trap '' TERM
            echo "$PWD" > "$folder/run$n/files"
            for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do sleep 0.1; done
            """#)
        let cli = ClaudeCLI(executable: fake.folder.appending(path: "claude"), provider: .agy)
        let run = Task { try await cli.run(.init(instructions: "Answer", prompt: "Hi")) }
        while fake.runs == 0 || fake.saved("files").isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let hooks = fake.saved("files").trimmingCharacters(in: .newlines) + "/.agents/hooks.json"
        run.cancel()
        _ = try? await run.value
        try await Task.sleep(for: .milliseconds(700))
        #expect(FileManager.default.fileExists(atPath: hooks))
        try await Task.sleep(for: .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: hooks))
    }

    @Test func errorsNameTheProgramUsed() {
        #expect(ClaudeError.notLoggedIn.message(for: .codex).contains("codex login"))
        #expect(ClaudeError.usageLimit(resetsAt: nil).message(for: .agy) == "Your Antigravity usage limit is reached.")
        #expect(ClaudeError.notLoggedIn.message(for: .copilot).contains("copilot login"))
        #expect(ClaudeError.notLoggedIn.message(for: .claude) == ClaudeError.notLoggedIn.localizedDescription)
    }

    @Test func mapsAuthQuotaAndGeneralErrors() async throws {
        let authFake = try FakeClaude("echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"authentication required\"}}'; exit 1")
        let authCLI = ClaudeCLI(executable: authFake.folder.appending(path: "claude"), provider: .agy)
        await #expect(throws: ClaudeError.notLoggedIn) {
            try await authCLI.run(.init(instructions: "Answer", prompt: "Hi"))
        }

        let quotaFake = try FakeClaude("echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"RESOURCE_EXHAUSTED quota\"}}'; exit 1")
        let quotaCLI = ClaudeCLI(executable: quotaFake.folder.appending(path: "claude"), provider: .agy)
        await #expect(throws: ClaudeError.usageLimit(resetsAt: nil)) {
            try await quotaCLI.run(.init(instructions: "Answer", prompt: "Hi"))
        }

        let failFake = try FakeClaude("echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"Busy\"}}'; exit 1")
        let failCLI = ClaudeCLI(executable: failFake.folder.appending(path: "claude"), provider: .agy)
        await #expect(throws: ClaudeError.failed("Busy")) {
            try await failCLI.run(.init(instructions: "Answer", prompt: "Hi"))
        }
    }
}

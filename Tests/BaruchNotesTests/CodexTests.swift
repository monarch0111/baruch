import Foundation
import Testing
@testable import BaruchNotes

struct CodexTests {
    @Test func readsStructuredReplyAndRemovesAttachments() async throws {
        let fake = try FakeClaude(#"""
            if [ "$1" = features ]; then echo 'apps  stable  true'; echo 'shell_tool  stable  true'; exit 0; fi
            if [ "$1" = login ]; then echo 'Logged in using ChatGPT' >&2; exit 0; fi
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --output-schema|--image) test -s "$2" || exit 2; echo "$2" >> "$folder/run$n/files" ;;
                esac
                shift
            done
            cat <<'END'
            {"type":"item.completed","item":{"type":"agent_message","text":"{\"summary\":\"ok\"}"}}
            {"type":"turn.completed","usage":{"input_tokens":15,"output_tokens":7}}
            END
            """#)
        let cli = ClaudeCLI(executable: fake.folder.appending(path: "claude"), provider: .codex)
        let account = try await cli.account()
        #expect(account.isLoggedIn)
        let request = AssistantRequest(instructions: "Summarize", prompt: "PRIVATE", jpeg: Data([1]), jsonSchema: "{}")
        let reply = try await cli.run(request)
        #expect(reply.json == Data(#"{"summary":"ok"}"#.utf8))
        #expect(reply.usage.inputTokens == 15)
        #expect(fake.saved("input", run: 3).contains("PRIVATE"))
        #expect(!fake.saved("arguments", run: 3).contains("PRIVATE"))
        #expect(fake.saved("arguments", run: 3).contains("--disable\napps\n"))
        #expect(!fake.saved("arguments", run: 3).contains("view_image"))  // This version doesn't know it.
        let files = fake.saved("files", run: 3).split(separator: "\n")
        #expect(files.count == 2)
        for file in files { #expect(!FileManager.default.fileExists(atPath: String(file))) }
    }

    @Test func reportsTurnFailure() async throws {
        let fake = try FakeClaude("[ $1 = features ] && echo shell_tool && exit; echo '{\"type\":\"turn.failed\",\"error\":{\"message\":\"Busy\"}}'; exit 1")
        let cli = ClaudeCLI(executable: fake.folder.appending(path: "claude"), provider: .codex)
        await #expect(throws: ClaudeError.failed("Busy")) {
            try await cli.run(.init(instructions: "Answer", prompt: "Hello"))
        }
    }
}

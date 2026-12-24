import Foundation
import Testing
@testable import BaruchNotes

/// A stand-in for `copilot`. Unlike `FakeClaude` it begins its session before it reads its input, as the real one does.
private final class FakeCopilot: Sendable {
    let folder: URL
    let cli: ClaudeCLI
    static let account = #"{"lastLoggedInUser":{"host":"https://github.com","login":"LOGIN"},"loggedInUsers":[{"host":"https://github.com","login":"LOGIN","kind":"githubDotCom"}],"copilotTokens":{"a":"TOKEN"}}"#

    /// `script` can read `$folder` and the run number `$n`. `$model` is the model asked for.
    init(_ script: String, account: String? = FakeCopilot.account, keepsApart: Bool = true) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "fake-copilot-\(UUID().uuidString)")
        let settings = folder.appending(path: "user")
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        // Every fake has an account of its own, because the missing model is remembered for each.
        let name = folder.lastPathComponent
        let account = account.map { "// Managed automatically.\n" + $0.replacingOccurrences(of: "LOGIN", with: name) }
        try account?.write(to: settings.appending(path: "config.json"), atomically: true, encoding: .utf8)
        let file = folder.appending(path: "copilot")
        try """
            #!/bin/sh
            folder='\(folder.path)'
            n=1; while ! mkdir "$folder/run$n" 2>/dev/null; do n=$((n+1)); done
            printf '%s\\n' "$@" > "$folder/run$n/arguments"
            env > "$folder/run$n/environment"
            cp -R "$COPILOT_HOME" "$folder/run$n/home"
            gh auth token > "$folder/run$n/gh" 2>&1; echo "code $?" >> "$folder/run$n/gh"
            model=; before=
            for a in "$@"; do [ "$before" = --model ] && model=$a; [ "$before" = --attachment ] && cp "$a" "$folder/run$n/slide"
                [ "$before" = --usage-output-file ] && usage=$a; before=$a; done
            \(keepsApart ? #"mkdir -p "$COPILOT_HOME/session-state/s""# : ":")
            echo $$ > "$folder/run$n/pid"
            cat > "$folder/run$n/input"
            \(script)
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        cli = ClaudeCLI(executable: file, provider: .copilot, environment: [
            "HOME": "/nowhere", "COPILOT_HOME": settings.path, "GH_TOKEN": "TOKEN", "COPILOT_GITHUB_TOKEN": "TOKEN", "COPILOT_ALLOW_ALL": "true",
        ])
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var runs: Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count { $0.hasPrefix("run") }) ?? 0 }
    func saved(_ name: String, run: Int = 1) -> String {
        (try? String(contentsOf: folder.appending(path: "run\(run)/\(name)"), encoding: .utf8)) ?? ""
    }
    func model(run: Int) -> String { saved("arguments", run: run).split(separator: "\n").dropFirst().first.map(String.init) ?? "" }
    func pid(run: Int) -> pid_t? { pid_t(saved("pid", run: run).trimmingCharacters(in: .whitespacesAndNewlines)) }
    /// The folder the run was given.
    func home(run: Int = 1) -> String {
        saved("environment", run: run).split(separator: "\n").first { $0.hasPrefix("COPILOT_HOME=") }.map { String($0.dropFirst(13)) } ?? ""
    }
    func root(run: Int = 1) -> String { URL(filePath: home(run: run)).deletingLastPathComponent().path }

    static func say(_ json: String...) -> String { json.map { "cat <<'END'\n\($0)\nEND" }.joined(separator: "\n") }
    static func answer(_ text: String) -> String { say(#"{"type":"assistant.message","data":{"content":"\#(text)","phase":"final_answer"}}"#) }
    static let missing = #"[ "$model" = gpt-6-luna ] && { echo '{"type":"session.error","data":{"errorType":"query","message":"Execution failed: Model \"gpt-6-luna\" is not available."}}'; exit 1; }"#
}

struct CopilotTests {
    private let request = AssistantRequest(instructions: "Be brief", prompt: "PRIVATE")

    @Test func streamsTheAnswerWithoutCommentary() async throws {
        let fake = try FakeCopilot(FakeCopilot.say(
            #"{"type":"session.start","data":{"sessionId":"s"}}"#,
            #"{"type":"assistant.message_start","data":{"messageId":"a","phase":"commentary"}}"#,
            #"{"type":"assistant.message_delta","data":{"messageId":"a","deltaContent":"Let me see."}}"#,
            #"{"type":"assistant.message","data":{"messageId":"a","content":"Let me see.","phase":"commentary"}}"#,
            #"{"type":"assistant.message","data":{"messageId":"b","content":""}}"#,
            #"{"type":"assistant.message_start","data":{"messageId":"c","phase":"final_answer"}}"#,
            #"{"type":"assistant.message_delta","data":{"messageId":"c","deltaContent":"Write to "}}"#,
            #"{"type":"assistant.message_delta","data":{"messageId":"c","deltaContent":"dana＠example.com"}}"#,
            #"{"type":"assistant.message","data":{"messageId":"c","content":"Write to dana＠example.com","phase":"final_answer"}}"#,
            #"{"type":"result","exitCode":0}"#)
            + "\n" + #"echo '{"tokenDetails":{"input":{"tokenCount":40},"cache_read":{"tokenCount":2},"output":{"tokenCount":9}}}' > "$usage""#)
        var pieces: [String] = [], reply: AssistantReply?
        for try await part in fake.cli.stream(request) {
            switch part {
            case .text(let piece): pieces.append(piece)
            case .reply(let whole):
                reply = whole
                #expect(!FileManager.default.fileExists(atPath: fake.root()))
            }
        }
        #expect(pieces == ["Write to ", "dana@example.com"])
        #expect(reply?.text == "Write to dana@example.com")
        #expect(reply?.usage == ClaudeUsage(calls: 1, inputTokens: 42, outputTokens: 9))
    }

    @Test func keepsTheCallAndTheLoginToItself() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"))
        _ = try await fake.cli.run(.init(instructions: "Be brief", prompt: "PRIVATE see @/etc/hosts and @~/a.png"))
        let arguments = fake.saved("arguments").split(separator: "\n").map(String.init)
        for flag in ["--available-tools=", "--sync-session=off", "--disable-builtin-mcps", "--no-custom-instructions"] { #expect(arguments.contains(flag)) }
        #expect(!arguments.contains { $0.contains("PRIVATE") || $0.hasPrefix("--allow") || $0 == "-p" })
        #expect(fake.saved("input").contains("Be brief") && fake.saved("input").contains("PRIVATE see ＠/etc/hosts and ＠~/a.png"))
        #expect(!fake.saved("input").contains("@"))

        #expect(fake.saved("home/settings.json").contains(#""remoteExport":false"#))
        #expect(fake.saved("home/agents/baruch.agent.md").contains("tools: []"))
        #expect(fake.saved("home/config.json").contains(fake.folder.lastPathComponent))
        #expect(!fake.saved("home/config.json").contains("TOKEN") && !fake.saved("environment").contains("TOKEN"))
        #expect(!fake.saved("environment").contains("COPILOT_ALLOW_ALL"))
        #expect(fake.saved("gh") == "code 1\n")  // GitHub's own command has no login to give.
        #expect(fake.home() != fake.folder.appending(path: "user").path && !fake.home().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fake.root()))
    }

    @Test func sendsNothingUnlessTheFolderIsUsed() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"), keepsApart: false)
        var request = request
        request.timeout = .milliseconds(800)
        await #expect { try await fake.cli.run(request) } throws: { "\($0)".contains("nothing was sent") }
        #expect(fake.saved("input").isEmpty)
        #expect(await eventually { !FileManager.default.fileExists(atPath: fake.root()) })
    }

    @Test func readsJSONAndPassesTheSlide() async throws {
        let fake = try FakeCopilot(FakeCopilot.say(#"{"type":"assistant.message","data":{"content":"Here:\n```json\n{\"summary\":\"ok\"}\n```"}}"#))
        let reply = try await fake.cli.run(.init(instructions: "Sum up", prompt: "PRIVATE", jpeg: Data("jpeg".utf8), jsonSchema: #"{"type":"object"}"#))
        #expect(reply.json == Data(#"{"summary":"ok"}"#.utf8))
        #expect(fake.saved("slide") == "jpeg" && fake.saved("input").contains(#"{"type":"object"}"#))

        // Inside a copy of the schema, with a list for a text, or without what was asked for.
        let schema = #"{"type":"object","required":["a","b"],"properties":{"a":{"type":"string"},"b":{"type":"array"}}}"#
        #expect(ClaudeCLI.json(in: #"{"type":"object","properties":{"a":"1","b":[]}}"#, schema: schema) == Data(#"{"a":"1","b":[]}"#.utf8))
        #expect(ClaudeCLI.json(in: #"{"a":["1","2"],"b":["3"]}"#, schema: schema) == Data(#"{"a":"1\n2","b":["3"]}"#.utf8))
        #expect(ClaudeCLI.json(in: #"{"a":"1"}"#, schema: schema) == nil)

        let words = try FakeCopilot(FakeCopilot.answer("No."))
        await #expect(throws: ClaudeError.wrongFormat) { try await words.cli.run(.init(instructions: "", prompt: "", jsonSchema: "{}")) }
    }

    @Test func asksInVainForTheLiveModelOnlyOnce() async throws {
        let fake = try FakeCopilot(FakeCopilot.missing + "\n" + FakeCopilot.answer("Hi"))
        fake.cli.prepare(request)
        #expect(await eventually { fake.pid(run: 1) != nil })
        #expect(try await fake.cli.run(request).text == "Hi")
        #expect((1...2).map(fake.model) == ["gpt-6-luna", "auto"] && fake.runs == 2)
        #expect(!fake.saved("arguments", run: 2).contains("--reasoning-effort"))  // `auto` refuses it.
        // Also for another call, and for the one that waits.
        let other = ClaudeCLI(executable: fake.folder.appending(path: "copilot"), provider: .copilot, environment: fake.cli.environment)
        other.prepare(request)
        #expect(await eventually { fake.pid(run: 3) != nil })
        _ = try await other.run(request)
        #expect(fake.model(run: 3) == "auto" && fake.runs == 3)
    }

    @Test func usesTheLiveModelDuringTheCallAndAutoForTheFinalNotes() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"))
        _ = try await fake.cli.run(request)
        #expect(fake.saved("arguments").contains("gpt-6-luna\n--reasoning-effort\nlow"))
        var final = request
        final.effort = .high
        _ = try await fake.cli.run(final)
        #expect(fake.model(run: 2) == "auto")
    }

    @Test(arguments: [
        (#"echo '{"type":"session.error","data":{"message":"402 Budget spent","statusCode":402}}'; exit 1"#, ClaudeError.usageLimit(resetsAt: nil)),
        (#"echo '{"type":"session.error","data":{"message":"You have exceeded your quota","statusCode":403}}'; exit 1"#, .usageLimit(resetsAt: nil)),
        (#"echo '{"type":"session.error","data":{"message":"Bad login","statusCode":401}}'; exit 1"#, .notLoggedIn),
        ("echo 'Error: No authentication information found.' >&2; exit 1", ClaudeCLI.copilotLoginOutOfReach),
        ("echo 'Error: Failed to load models' >&2; exit 1", .failed("Error: Failed to load models")),
        (#"echo '{"type":"session.error","data":{"message":"Execution failed: Model \"other\" is not available."}}'; exit 1"#,
         .failed(#"Execution failed: Model "other" is not available."#)),
    ]) func otherErrorsDontChangeTheModel(script: String, error: ClaudeError) async throws {
        let fake = try FakeCopilot(script)
        await #expect(throws: error) { try await fake.cli.run(request) }
        #expect(fake.runs == 1 && !FileManager.default.fileExists(atPath: fake.root()))
    }

    @Test func endsSilentRetriesAsAUsageLimit() async throws {
        let fake = try FakeCopilot(#"echo '{"type":"model.call_failure","data":{"statusCode":429}}'; exec sleep 30"#)
        var request = request
        request.timeout = .seconds(4)
        await #expect(throws: ClaudeError.usageLimit(resetsAt: nil)) { try await fake.cli.run(request) }
        let pid = try #require(fake.pid(run: 1))
        #expect(await eventually { kill(pid, 0) != 0 && !FileManager.default.fileExists(atPath: fake.root()) })
    }

    @Test func aCancelledRequestLeavesNothing() async throws {
        let fake = try FakeCopilot("exec sleep 30")
        let run = Task { try await fake.cli.run(request) }
        #expect(await eventually { fake.saved("input").contains("PRIVATE") })
        run.cancel()
        _ = try? await run.value
        let pid = try #require(fake.pid(run: 1))
        #expect(await eventually { kill(pid, 0) != 0 && !FileManager.default.fileExists(atPath: fake.root()) })
    }

    @Test func onlyOneWaitsAndItGoesWithTheCall() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"))
        for instructions in ["Answer", "Hints", "Answer"] { fake.cli.prepare(.init(instructions: instructions, prompt: "")) }
        #expect(await eventually { fake.pid(run: 1) != nil })
        #expect(try await fake.cli.run(.init(instructions: "Hints", prompt: "PRIVATE")).text == "Hi")
        #expect(fake.runs == 1 && fake.saved("input").contains("Hints"))
    }

    @Test func theOneThatWaitsIsLeftForAnswers() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"))
        fake.cli.prepare(.init(instructions: "Answer", prompt: ""))
        #expect(await eventually { fake.pid(run: 1) != nil })
        _ = try await fake.cli.run(.init(instructions: "Look in the files", prompt: "PRIVATE"))
        #expect(fake.runs == 2)
        _ = try await fake.cli.run(.init(instructions: "Answer", prompt: "PRIVATE"))
        #expect(fake.runs == 2)
    }

    @Test func whatWaitsEndsWithTheCall() async throws {
        let fake = try FakeCopilot(FakeCopilot.answer("Hi"))
        fake.cli.prepare(.init(instructions: "Answer", prompt: ""))
        #expect(await eventually { fake.pid(run: 1) != nil })
        _ = try await fake.cli.run(.init(instructions: "Answer", prompt: "PRIVATE"))

        fake.cli.prepare(request)
        #expect(await eventually { fake.pid(run: 2) != nil })
        let pid = try #require(fake.pid(run: 2))
        fake.cli.stopWaiting()
        #expect(await eventually { kill(pid, 0) != 0 && !FileManager.default.fileExists(atPath: fake.root(run: 2)) })

        // The same when nobody says so, as after a change of provider.
        var cli: ClaudeCLI? = ClaudeCLI(executable: fake.folder.appending(path: "copilot"), provider: .copilot, environment: fake.cli.environment)
        cli?.prepare(request)
        #expect(await eventually { fake.pid(run: 3) != nil })
        cli = nil
        let last = try #require(fake.pid(run: 3))
        #expect(await eventually { kill(last, 0) != 0 && !FileManager.default.fileExists(atPath: fake.root(run: 3)) })
    }

    @Test func checksTheLoginWithoutAModel() async throws {
        let check = #"echo '{"type":"session.error","data":{"message":"Execution failed: Model \"baruch-login-check\" is not available."}}'; exit 1"#
        let loggedIn = try FakeCopilot(check)
        #expect(try await loggedIn.cli.account().isLoggedIn)
        #expect(loggedIn.model(run: 1) == ClaudeCLI.copilotLoginCheck)

        // GitHub's own login is not enough: Copilot isn't even started.
        for account in [nil, "{}"] {
            let none = try FakeCopilot(check, account: account)
            #expect(try await !none.cli.account().isLoggedIn)
            await #expect(throws: ClaudeError.notLoggedIn) { try await none.cli.run(request) }
            #expect(none.runs == 0)
        }
        let elsewhere = try FakeCopilot("echo 'Error: No authentication information found.' >&2; exit 1")
        await #expect(throws: ClaudeCLI.copilotLoginOutOfReach) { try await elsewhere.cli.account() }
        let old = try FakeCopilot("echo \"error: unexpected argument '--sync-session' found\" >&2; exit 2")
        await #expect { try await old.cli.account() } throws: { "\($0)".contains("Update it") }
    }

    @Test func sweepsOnlyFoldersWithoutAnOwner() throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "sweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let began = try #require(CopilotHome.startTime(of: getpid())), launchd = try #require(CopilotHome.startTime(of: 1))
        let used = ["\(getpid())-\(began)-A", "1-\(launchd)-B", "something else"]
        let left = ["\(getpid())-\(began - 60)-C", "99999999-\(began)-D"]
        for name in used + left { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }
        CopilotHome.sweep(parent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == used.sorted())
    }

    @Test func looksNothingUp() async throws {
        let fake = try FakeCopilot("exit 1")
        #expect(fake.cli.lookups.isEmpty && !fake.cli.canLookUp)
        for tools in [AssistantRequest.Tools.web, .accounts(.init())] {
            let request = AssistantRequest(instructions: "Search", prompt: "PRIVATE", tools: tools)
            fake.cli.prepare(request)
            await #expect(throws: ClaudeError.self) { try await fake.cli.run(request) }
        }
        #expect(fake.runs == 0)
    }
}

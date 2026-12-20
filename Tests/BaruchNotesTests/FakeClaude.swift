import Foundation
@testable import BaruchNotes

/// A shell script that stands in for the `claude` command, so tests never call the real one.
final class FakeClaude: Sendable {
    let folder: URL
    let cli: ClaudeCLI

    /// `script` runs after the fake has saved what it was given. It can read `$folder` and the run number `$n`.
    init(_ script: String, environment: [String: String] = ["HOME": "/nowhere"]) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "fake-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "claude")
        try """
            #!/bin/sh
            folder='\(folder.path)'
            n=1; while ! mkdir "$folder/run$n" 2>/dev/null; do n=$((n+1)); done
            echo $$ > "$folder/run$n/pid"
            printf '%s\\n' "$@" > "$folder/run$n/arguments"
            env > "$folder/run$n/environment"
            pwd > "$folder/run$n/directory"
            cat > "$folder/run$n/input"
            \(script)
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        cli = ClaudeCLI(executable: file, environment: environment)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var runs: Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count { $0.hasPrefix("run") }) ?? 0 }

    func saved(_ name: String, run: Int = 1) -> String {
        (try? String(contentsOf: folder.appending(path: "run\(run)/\(name)"), encoding: .utf8)) ?? ""
    }

    static func delta(_ text: String) -> String {
        say(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(text)"}}}"#)
    }

    static func result(_ text: String) -> String {
        say(#"{"type":"result","is_error":false,"result":"\#(text)","usage":{"input_tokens":2,"cache_creation_input_tokens":98,"output_tokens":7},"total_cost_usd":0.01}"#)
    }

    static func result(json: String) -> String {
        say(#"{"type":"result","is_error":false,"result":"","structured_output":\#(json)}"#)
    }

    static func failure(_ text: String) -> String {
        say(#"{"type":"result","is_error":true,"result":"\#(text)"}"#) + "\nexit 1"
    }

    static func say(_ line: String) -> String { "cat <<'END'\n\(line)\nEND" }
}

/// Waits for something that happens in the background.
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

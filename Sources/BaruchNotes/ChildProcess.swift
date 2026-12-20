import Foundation

/// Runs a program and streams its output lines. Ending or cancelling the stream kills the program.
enum ChildProcess {
    enum Output: Sendable {
        case line(String)
        case exit(code: Int32, errorText: String)
    }
    struct TimedOut: Error {}

    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String],
        directory: URL, input: Data = Data(), timeout: Duration
    ) -> AsyncThrowingStream<Output, any Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = directory
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr

            let finished = DispatchGroup()
            finished.enter()
            process.terminationHandler = { _ in finished.leave() }
            do { try process.run() } catch {
                continuation.finish(throwing: error)
                return
            }

            let timer = DispatchWorkItem { continuation.finish(throwing: TimedOut()) }
            let running = Running(process: process, timer: timer)
            continuation.onTermination = { _ in
                running.stop()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds, execute: timer)

            let writer = stdin.fileHandleForWriting
            // Without this, a program that exits before reading its input would take the whole app down with SIGPIPE.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }

            let errors = ErrorText()
            let errorReader = stderr.fileHandleForReading
            DispatchQueue.global().async(group: finished) {
                errors.data = (try? errorReader.readToEnd()) ?? Data()
            }
            let reader = stdout.fileHandleForReading
            DispatchQueue.global().async(group: finished) {
                var buffer = Data()
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let end = buffer.firstIndex(of: 0x0A) {
                        continuation.yield(.line(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)))
                        buffer = Data(buffer[(end + 1)...])
                    }
                }
                if !buffer.isEmpty { continuation.yield(.line(String(decoding: buffer, as: UTF8.self))) }
            }
            finished.notify(queue: .global()) {
                continuation.yield(.exit(code: running.process.terminationStatus,
                                         errorText: String(decoding: errors.data, as: UTF8.self)))
                continuation.finish()
            }
        }
    }

    /// Neither type is Sendable, but cancelling, signalling and reading the status are safe from any thread.
    private struct Running: @unchecked Sendable {
        let process: Process
        let timer: DispatchWorkItem

        func stop() {
            timer.cancel()
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    /// Written by one thread, then read after the dispatch group says that thread is done.
    private final class ErrorText: @unchecked Sendable { var data = Data() }
}

extension Duration {
    public var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

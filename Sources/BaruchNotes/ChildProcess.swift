import Foundation

/// Runs a program and streams its output lines. Ending or cancelling the stream kills the program.
enum ChildProcess {
    /// A program that has started and waits for its input, so the time it takes to start isn't spent later.
    final class Waiting: Sendable {
        let output: AsyncThrowingStream<Output, any Error>
        private let begin: @Sendable (Data, Duration) -> Void
        private let stop: @Sendable () -> Void
        private let running: @Sendable () -> Bool

        fileprivate init(output: AsyncThrowingStream<Output, any Error>, begin: @escaping @Sendable (Data, Duration) -> Void,
                         stop: @escaping @Sendable () -> Void, running: @escaping @Sendable () -> Bool) {
            (self.output, self.begin, self.stop, self.running) = (output, begin, stop, running)
        }

        var isRunning: Bool { running() }
        /// Gives the program its input. The time limit counts from here.
        func send(_ input: Data, timeout: Duration) { begin(input, timeout) }
        func cancel() { stop() }
    }
    enum Output: Sendable {
        case line(String)
        case exit(code: Int32, errorText: String)
    }
    struct TimedOut: Error {}

    static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String],
        directory: URL, input: Data = Data(), timeout: Duration
    ) -> AsyncThrowingStream<Output, any Error> {
        do {
            let waiting = try start(executable, arguments, environment: environment, directory: directory)
            waiting.send(input, timeout: timeout)
            return waiting.output
        } catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    }

    static func start(
        _ executable: URL, _ arguments: [String], environment: [String: String], directory: URL
    ) throws -> Waiting {
        let (output, continuation) = AsyncThrowingStream.makeStream(of: Output.self)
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
            finished.leave()
            throw error
        }

        let timer = DispatchWorkItem { continuation.finish(throwing: TimedOut()) }
        let running = Running(process: process, timer: timer)
        continuation.onTermination = { _ in
            running.stop()
        }

        let writer = stdin.fileHandleForWriting
        // Without this, a program that exits before reading its input would take the whole app down with SIGPIPE.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let begin: @Sendable (Data, Duration) -> Void = { input, timeout in
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds, execute: running.timer)
            DispatchQueue.global().async {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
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
        return Waiting(output: output, begin: begin, stop: { continuation.finish(throwing: CancellationError()) },
                       running: { running.process.isRunning })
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
                guard process.isRunning else { return }
                // `copilot` is a launcher, and what it started would live on without it.
                var children = [pid_t](repeating: 0, count: 64)
                let count = proc_listchildpids(process.processIdentifier, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
                for child in children.prefix(max(0, Int(count))) where child > 0 { Darwin.kill(child, SIGKILL) }
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// Written by one thread, then read after the dispatch group says that thread is done.
    private final class ErrorText: @unchecked Sendable { var data = Data() }
}

extension Duration {
    public var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

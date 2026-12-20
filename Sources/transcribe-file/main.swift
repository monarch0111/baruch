import AVFoundation
import Foundation
import BaruchCore

// Usage: transcribe-file <automatic|english|hebrew> <audio file> [Whisper model to use instead of the default engine]
// Feeds the file at real-time speed, like a live call, and prints timings to stderr.
// --fast feeds it as quickly as the engine takes it.
let isFast = CommandLine.arguments.contains("--fast")
let args = CommandLine.arguments.filter { $0 != "--fast" }
guard args.count == 3 || args.count == 4, let choice = LanguageChoice(rawValue: args[1]) else {
    FileHandle.standardError.write(Data("usage: transcribe-file <automatic|english|hebrew> <audio file> [whisper model]\n".utf8))
    exit(2)
}
let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
let began = ContinuousClock.now
@Sendable func log(_ s: String) {
    let t = (ContinuousClock.now - began) / .seconds(1)
    FileHandle.standardError.write(Data((String(format: "[%6.2fs] ", t) + s + "\n").utf8))
}
let engine = if args.count == 4 {
    try await TranscriptionEngine(language: choice.fixed ?? .english, whisperModel: URL(fileURLWithPath: args[3]))
} else {
    try await TranscriptionEngine(choice: choice) { log("language: \($0.label)") }
}
let transcriber = try await engine.makeTranscriber { update in
    log((update.isFinal ? "FINAL " : "  ... ") + update.text)
    if update.isFinal { print(update.text) }
}
log("ready, engine: \(engine.name)")
let audioBegan = ContinuousClock.now
let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
while file.framePosition < file.length {
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)!
    try file.read(into: buffer, frameCount: chunk)
    try transcriber.feed(buffer)
    let fed = Double(file.framePosition) / file.processingFormat.sampleRate
    if !isFast { try await Task.sleep(until: audioBegan + .seconds(fed)) }
}
log("audio ended")
try await transcriber.finish()
engine.stop()
log("done")

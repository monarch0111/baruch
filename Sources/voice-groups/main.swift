import AVFoundation
import BaruchVoices
import Foundation

// Voice grouping benchmark tool (Tests/bench/voices.py drives it).
//
//   voice-groups embed [--model campplus|wespeaker] AUDIO SPANS OUT
//       SPANS is JSON [{"line": 3, "start": 1.5, "end": 4.2}, ...] in seconds. Writes OUT, JSON
//       [{"line": 3, "seconds": 2.7, "embedding": [...]}, ...], for each span, from that part of AUDIO, made even in
//       loudness as the app does.
//   voice-groups group [--join 0.5] [--join-long 0.65] [--merge 0.8] [--shortest 1.0] [--starts 4.0] EMBEDDINGS
//       Prints JSON {"3": 1, "4": null, ...}: the voice VoiceGroups gives each line, in order, as the app would live.

struct Span: Decodable { var line: Int; var start: Double; var end: Double }
struct Embedded: Codable { var line: Int; var seconds: Double; var embedding: [Float] }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func option(_ name: String, in args: inout [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func samples(of url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let frames = AVAudioFrameCount(file.length)
    guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { fail("can't read audio") }
    try file.read(into: input)
    if file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1, let data = input.floatChannelData {
        return Array(UnsafeBufferPointer(start: data[0], count: Int(input.frameLength)))
    }
    guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
          let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(frames) * 16_000 / file.processingFormat.sampleRate) + 64)
    else { fail("can't convert audio") }
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
        defer { pending = nil }
        status.pointee = pending == nil ? .endOfStream : .haveData
        return pending
    }
    if let error { throw error }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

func evened(_ samples: ArraySlice<Float>) -> [Float] {
    let peak = samples.reduce(0) { max($0, abs($1)) }
    return peak > 0 ? samples.map { $0 * 0.9 / peak } : Array(samples)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: voice-groups embed|group ...") }
args.removeFirst()

switch command {
case "embed":
    let kind = VoiceModelKind(rawValue: option("--model", in: &args) ?? "campplus") ?? .campPlus
    guard args.count == 3 else { fail("usage: voice-groups embed [--model campplus|wespeaker] AUDIO SPANS OUT") }
    let audio = try samples(of: URL(fileURLWithPath: args[0]))
    let spans = try JSONDecoder().decode([Span].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
    let model = try await VoiceModels.load(kind)
    var out: [Embedded] = []
    let clock = ContinuousClock(), began = clock.now
    for span in spans {
        let from = max(0, Int(span.start * 16_000)), to = min(audio.count, Int(span.end * 16_000))
        guard to - from >= 1_600 else { continue }
        let embedding = try await model.embedding(of: evened(audio[from..<to]))
        guard !embedding.isEmpty else { continue }
        out.append(Embedded(line: span.line, seconds: Double(to - from) / 16_000, embedding: embedding))
    }
    try JSONEncoder().encode(out).write(to: URL(fileURLWithPath: args[2]))
    let took = (clock.now - began) / .seconds(1)
    FileHandle.standardError.write(Data(String(format: "%d clips in %.1f s (%.0f ms each)\n", out.count, took,
                                               took * 1000 / Double(max(out.count, 1))).utf8))
case "group":
    var settings = VoiceGroups.Settings()
    if let v = option("--join", in: &args).flatMap(Float.init) { settings.joinAt = v }
    if let v = option("--join-long", in: &args).flatMap(Float.init) { settings.joinLongAt = v }
    if let v = option("--merge", in: &args).flatMap(Float.init) { settings.mergeAt = v }
    if let v = option("--shortest", in: &args).flatMap(Double.init) { settings.shortest = v }
    if let v = option("--starts", in: &args).flatMap(Double.init) { settings.starts = v }
    guard args.count == 1 else { fail("usage: voice-groups group [--join X] [--merge X] [--shortest S] EMBEDDINGS") }
    let clips = try JSONDecoder().decode([Embedded].self, from: Data(contentsOf: URL(fileURLWithPath: args[0])))
    var groups = VoiceGroups(settings: settings)
    var given: [(Int, Int?)] = []
    for clip in clips { given.append((clip.line, groups.add(clip.embedding, seconds: clip.seconds))) }
    // Labels as they stand at the end of the call, after merges.
    var result: [String: Int?] = [:]
    for (line, voice) in given { result[String(line)] = voice.map(groups.current) }
    let data = try JSONSerialization.data(withJSONObject: result.mapValues { $0 as Any? ?? NSNull() }, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
default:
    fail("usage: voice-groups embed|group ...")
}

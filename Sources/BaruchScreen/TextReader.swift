import CoreGraphics
import Foundation
import os
import Vision

/// What Vision found in a frame.
public struct TextReading: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public let text: String
        /// 0 to 1 coordinates from the top left.
        public let box: CGRect
    }
    public var lines: [Line] = []
    /// Places that look like writing Vision couldn't read, such as Hebrew.
    public var unreadBoxes: [CGRect] = []

    public init() {}
    public var text: String { lines.map(\.text).joined(separator: "\n") }
}

/// Reads text on this Mac with Apple's Vision framework.
public final class TextReader: Sendable {
    private let queue = DispatchQueue(label: "baruch.screen.text", qos: .userInitiated)
    private let isBusy = OSAllocatedUnfairLock(initialState: false)
    private let perform: @Sendable (CGImage) throws -> TextReading

    public init() { perform = { try Self.readNow($0) } }
    init(perform: @escaping @Sendable (CGImage) throws -> TextReading) { self.perform = perform }

    /// Languages this Mac's Vision can read, such as "en-US".
    public static var supportedLanguages: [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    public static var readsHebrew: Bool {
        supportedLanguages.contains { $0.hasPrefix("he") || $0.hasPrefix("iw") }
    }

    /// Whether Vision on this Mac reads Devanagari, as names on tiles in Hindi calls may be written.
    public static var readsHindi: Bool { supportedLanguages.contains { $0.hasPrefix("hi") } }

    /// Loads Vision's text models. The first use after each install or build takes a minute or more,
    /// so call this when the app starts.
    public func warmUp() async {
        guard let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let image = context.makeImage() else { return }
        _ = try? await read(image)
    }

    public func read(_ image: CGImage) async throws -> TextReading {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [perform] in continuation.resume(with: Result { try perform(image) }) }
        }
    }

    /// Reads the image, or gives nil if that fails, takes longer than `limit` seconds, or an earlier read is still going.
    func read(_ image: CGImage, within limit: TimeInterval) async -> TextReading? {
        let wasBusy = isBusy.withLock { busy in
            defer { busy = true }
            return busy
        }
        if wasBusy { return nil }
        return await withCheckedContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<TextReading?, Never>?>(initialState: continuation)
            let answer: @Sendable (TextReading?) -> Void = { reading in
                waiting.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(returning: reading)
            }
            queue.async { [perform, isBusy] in
                let reading = try? perform(image)
                isBusy.withLock { $0 = false }
                answer(reading)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { answer(nil) }
        }
    }

    private static func readNow(_ image: CGImage) throws -> TextReading {
        let hebrew = readsHebrew, hindi = readsHindi
        let words = VNRecognizeTextRequest()
        words.recognitionLevel = .accurate
        words.automaticallyDetectsLanguage = false
        words.recognitionLanguages = ["en-US"] + (hebrew ? ["he-IL"] : []) + (hindi ? ["hi-IN"] : [])
        let places = VNDetectTextRectanglesRequest()
        try VNImageRequestHandler(cgImage: image).perform([words, places])

        var reading = TextReading()
        var read: [CGRect] = []
        for found in words.results ?? [] {
            guard let best = found.topCandidates(1).first, best.confidence >= 0.3 else { continue }
            // Vision turns Hebrew into look-alike letters, often Cyrillic. Drop those words.
            let all = best.string.split(separator: " ")
            let good = all.filter { isReadable($0, hebrew: hebrew, hindi: hindi) }
            let box = flipped(found.boundingBox)
            if good.count == all.count { read.append(box) } else { reading.unreadBoxes.append(box) }
            if !good.isEmpty { reading.lines.append(.init(text: good.joined(separator: " "), box: box)) }
        }
        for place in places.results ?? [] {
            let box = flipped(place.boundingBox)
            let known = (read + reading.unreadBoxes).contains { other in
                let shared = box.intersection(other)
                return !shared.isNull && shared.width * shared.height > 0.3 * box.width * box.height
            }
            if !known { reading.unreadBoxes.append(box) }
        }
        return reading
    }

    static func isReadable(_ word: Substring, hebrew: Bool, hindi: Bool = false) -> Bool {
        word.unicodeScalars.allSatisfy { scalar in
            guard scalar.properties.isAlphabetic else { return true }
            return scalar.value < 0x0250 || (hebrew && (0x0590...0x05FF).contains(scalar.value))
                || (hindi && (0x0900...0x097F).contains(scalar.value))
        }
    }

    private static func flipped(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}

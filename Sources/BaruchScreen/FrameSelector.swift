import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A frame worth keeping as context for the notes. It lives in memory only.
public struct ScreenFrame: Sendable {
    public let time: Date
    public let windowTitle: String
    /// Text read on this Mac. Hebrew is missing when `TextReader.readsHebrew` is false.
    public let text: String
    /// The frame seems to hold writing that isn't in `text`, or reading took too long, so the image matters more.
    public let hasUnreadText: Bool
    public let jpeg: Data
    public let width: Int
    public let height: Int
}

/// Turns a series of plain images into the few frames worth keeping. Needs no screen permission.
public actor FrameSelector {
    public enum Outcome: Sendable {
        case unchanged
        /// Something is moving. Send another image soon.
        case settling
        case kept(ScreenFrame)
    }

    private let settings: ChangeDetector.Settings
    private let reader: TextReader
    private let textTimeout: TimeInterval
    private let longEdge: Int
    private var detector: ChangeDetector
    private var keptWords: Set<String> = []
    private var dismissedReading: TextReading?

    /// After `textTimeout` seconds a frame is judged and kept by its picture alone.
    public init(settings: ChangeDetector.Settings = .init(), longEdge: Int = 1280, textTimeout: TimeInterval = 5,
                reader: TextReader = TextReader()) {
        self.settings = settings
        self.textTimeout = textTimeout
        self.reader = reader
        self.longEdge = longEdge
        detector = ChangeDetector(settings: settings)
    }

    /// Forgets everything, for a new target.
    public func reset() {
        detector = ChangeDetector(settings: settings)
        keptWords = []
        dismissedReading = nil
    }

    /// Send images one at a time, in order. `uptime` is in seconds on a clock that only goes forward.
    public func process(_ image: CGImage, title: String, at uptime: TimeInterval, time: Date = Date()) async -> Outcome {
        switch detector.observe(image, at: uptime) {
        case .unchanged: return .unchanged
        case .settling: return .settling
        case .changed(let area):
            let reading: TextReading?
            if area.isStill, let dismissedReading {
                reading = dismissedReading
            } else {
                reading = await reader.read(image, within: textTimeout)
            }
            guard !area.wasResized && area.isStill || isNew(reading, in: area),
                  let picture = Self.jpeg(image, longEdge: longEdge) else {
                detector.dismiss()
                dismissedReading = reading
                return .unchanged
            }
            detector.keep()
            dismissedReading = nil
            keptWords = Set((reading?.lines ?? []).flatMap { Self.words($0.text) })
            return .kept(ScreenFrame(
                time: time, windowTitle: title, text: reading?.text ?? "",
                hasUnreadText: reading.map { !$0.unreadBoxes.isEmpty } ?? true,
                jpeg: picture.data, width: picture.width, height: picture.height))
        }
    }

    private func isNew(_ reading: TextReading?, in area: ChangedArea) -> Bool {
        // Without a reading, accept anything from about one line of writing up.
        guard let reading else { return !area.wasResized && area.pixelShare >= 0.003 }
        let fresh = reading.lines.filter { area.coverage(of: $0.box) >= 0.3 }
            .flatMap { Self.words($0.text) }
            .filter { word in !keptWords.contains { Self.sameWord(word, $0) } }
        if fresh.reduce(0, { $0 + $1.count }) >= 3 { return true }
        // Unreadable writing can't be compared, so go by whether its place in the picture changed.
        return !area.wasResized && reading.unreadBoxes.contains { $0.width >= 0.08 && area.coverage(of: $0) >= 0.6 }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Allows one misread letter in longer words, but never in numbers.
    static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) >= 5, abs(a.count - b.count) <= 1,
              !a.contains(where: \.isNumber), !b.contains(where: \.isNumber) else { return false }
        let x = Array(a), y = Array(b)
        var start = 0, end = 0
        while start < min(x.count, y.count), x[start] == y[start] { start += 1 }
        while end < min(x.count, y.count) - start, x[x.count - 1 - end] == y[y.count - 1 - end] { end += 1 }
        return max(x.count, y.count) - start - end <= 1
    }

    static func jpeg(_ image: CGImage, longEdge: Int, quality: Double = 0.7) -> (data: Data, width: Int, height: Int)? {
        let scale = min(1, Double(longEdge) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let small = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? (data as Data, width, height) : nil
    }
}

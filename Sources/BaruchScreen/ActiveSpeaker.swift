import CoreGraphics
import Foundation

/// Finds who is talking in a meeting window: Meet and Zoom outline the speaking person's tile in a bright color, and
/// their name is written in the tile. A prototype: the colors and layout rules come from how the apps look today.
public enum ActiveSpeaker {
    /// A bright outline color, as a hue range in degrees.
    public struct OutlineColor: Sendable {
        public var hues: ClosedRange<Double>
        public var minSaturation = 0.35
        public var minBrightness = 0.55

        public init(hues: ClosedRange<Double>) { self.hues = hues }

        /// Google Meet's blue outline.
        public static let meet = OutlineColor(hues: 200...228)
        /// Zoom's green (and yellow-green) outline.
        public static let zoom = OutlineColor(hues: 75...150)
    }

    /// The name of the person whose tile is outlined, or nil when there is no single outlined tile or no name in it.
    public static func name(in image: CGImage, reader: TextReader,
                            colors: [OutlineColor] = [.meet, .zoom], ignoring: Set<String> = []) async -> String? {
        guard let box = outline(in: image, colors: colors), let reading = try? await reader.read(image) else { return nil }
        return name(in: reading, inside: box, ignoring: ignoring)
    }

    /// The box, 0 to 1 from the top left, of the one tile with a bright outline. Nil if none, or more than one.
    public static func outline(in image: CGImage, colors: [OutlineColor] = [.meet, .zoom]) -> CGRect? {
        guard let pixels = Pixels(image, longSide: 1200) else { return nil }
        let (width, height) = (pixels.width, pixels.height)
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (h, s, v) = pixels.hsv(x, y)
                mask[y * width + x] = colors.contains { $0.hues.contains(h) && s >= $0.minSaturation && v >= $0.minBrightness }
            }
        }
        var seen = [Bool](repeating: false, count: width * height)
        var outlines: [CGRect] = []
        for start in mask.indices where mask[start] && !seen[start] {
            // One connected patch of the color.
            var stack = [start], count = 0
            var (minX, minY, maxX, maxY) = (width, height, 0, 0)
            seen[start] = true
            while let index = stack.popLast() {
                count += 1
                let (x, y) = (index % width, index / width)
                (minX, minY, maxX, maxY) = (min(minX, x), min(minY, y), max(maxX, x), max(maxY, y))
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let (nx, ny) = (x + dx, y + dy)
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    let next = ny * width + nx
                    if mask[next] && !seen[next] { seen[next] = true; stack.append(next) }
                }
            }
            let (w, h) = (maxX - minX + 1, maxY - minY + 1)
            // Big enough to be a tile, thin like a frame, and going most of the way round.
            guard Double(w) >= 0.04 * Double(width), Double(h) >= 0.04 * Double(height) else { continue }
            let perimeter = 2 * (w + h)
            guard Double(count) < 0.35 * Double(w * h), Double(count) >= 0.6 * Double(perimeter) else { continue }
            guard pixels.sidesCovered(mask, minX, minY, maxX, maxY) >= 3 else { continue }
            outlines.append(CGRect(x: Double(minX) / Double(width), y: Double(minY) / Double(height),
                                   width: Double(w) / Double(width), height: Double(h) / Double(height)))
        }
        return outlines.count == 1 ? outlines[0] : nil
    }

    /// The name written in the tile: the text line nearest its bottom left corner, where both apps put it.
    public static func name(in reading: TextReading, inside box: CGRect, ignoring: Set<String> = []) -> String? {
        let ignored = Set((ignoring.union(["you", "presenting", "pinned", "muted"])).map { $0.lowercased() })
        let candidates = reading.lines.compactMap { line -> (String, Double)? in
            guard box.insetBy(dx: -0.005, dy: -0.005).contains(CGPoint(x: line.box.midX, y: line.box.midY)) else { return nil }
            var text = line.text.replacing(#/\s*\((host|co-host|me|you|presenting)\)\s*$/#.ignoresCase(), with: "")
            // Hearings number their speakers: "#13 & 36 - Harriet".
            text = text.replacing(#/^#?\d+(\s*&\s*\d+)*\s*[-–:]\s*/#, with: "")
            text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard text.count >= 2, text.count <= 40, text.contains(where: \.isLetter),
                  !ignored.contains(text.lowercased()) else { return nil }
            let dx = (line.box.minX - box.minX) / box.width, dy = (box.maxY - line.box.maxY) / box.height
            return (text, dx * dx + dy * dy)
        }
        return candidates.min { $0.1 < $1.1 }?.0
    }
}

/// An image drawn small, as RGBA bytes.
private struct Pixels {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage, longSide: Int) {
        let scale = min(1, Double(longSide) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        (self.width, self.height) = (width, height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // Thin outlines must survive the shrinking.
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
    }

    /// Hue in degrees, saturation and brightness from 0 to 1. Rows count from the top.
    func hsv(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let i = (y * width + x) * 4
        let r = Double(bytes[i]) / 255, g = Double(bytes[i + 1]) / 255, b = Double(bytes[i + 2]) / 255
        let high = max(r, g, b), low = min(r, g, b), range = high - low
        guard range > 0 else { return (0, 0, high) }
        var hue: Double
        if high == r { hue = (g - b) / range } else if high == g { hue = 2 + (b - r) / range } else { hue = 4 + (r - g) / range }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, range / high, high)
    }

    /// How many of the box's four sides are mostly drawn in the color.
    func sidesCovered(_ mask: [Bool], _ minX: Int, _ minY: Int, _ maxX: Int, _ maxY: Int) -> Int {
        func row(_ y: Int) -> Bool {
            (minX...maxX).count { x in (max(0, y - 2)...min(height - 1, y + 2)).contains { mask[$0 * width + x] } }
                >= (maxX - minX + 1) * 7 / 10
        }
        func column(_ x: Int) -> Bool {
            (minY...maxY).count { y in (max(0, x - 2)...min(width - 1, x + 2)).contains { mask[y * width + $0] } }
                >= (maxY - minY + 1) * 7 / 10
        }
        return [row(minY), row(maxY), column(minX), column(maxX)].count { $0 }
    }
}

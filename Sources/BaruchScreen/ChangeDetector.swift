import CoreGraphics
import Foundation

/// A small greyscale copy of a frame, divided into square tiles for comparison.
struct TileGrid: Sendable {
    static let tile = 8
    let columns: Int
    let rows: Int
    private let pixels: [UInt8]

    init?(_ image: CGImage) {
        // About 920 tiles whatever the shape: 40 x 23 for a 16:9 frame.
        let aspect = Double(image.width) / Double(max(1, image.height))
        columns = min(120, max(8, Int((920 * aspect).squareRoot().rounded())))
        rows = min(120, max(8, Int((920 / aspect).squareRoot().rounded())))
        let width = columns * Self.tile, height = rows * Self.tile
        var buffer = [UInt8](repeating: 0, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        pixels = buffer
    }

    func sameShape(as other: TileGrid) -> Bool { columns == other.columns && rows == other.rows }

    /// How many of each tile's 64 pixels differ clearly from `other`.
    func changedPixels(from other: TileGrid, threshold: Int) -> [Int] {
        var counts = [Int](repeating: 0, count: columns * rows)
        let width = columns * Self.tile
        pixels.withUnsafeBufferPointer { a in
            other.pixels.withUnsafeBufferPointer { b in
                for y in 0..<(rows * Self.tile) {
                    let tileRow = (y / Self.tile) * columns
                    for x in 0..<width where abs(Int(a[y * width + x]) - Int(b[y * width + x])) > threshold {
                        counts[tileRow + x / Self.tile] += 1
                    }
                }
            }
        }
        return counts
    }
}

/// The part of a frame that differs from the last kept one.
public struct ChangedArea: Sendable {
    let columns: Int
    let rows: Int
    let tiles: [Bool]
    /// Share of the frame's pixels that changed, 0 to 1.
    public let pixelShare: Double
    /// The change has been motionless long enough to count even without new text.
    public let isStill: Bool
    /// The frame's size differs from the kept one, so the layout may have moved without new content.
    public let wasResized: Bool

    /// The share of a box that changed. The box uses 0 to 1 coordinates from the top left.
    func coverage(of box: CGRect) -> Double {
        let scaled = CGRect(x: box.minX * Double(columns), y: box.minY * Double(rows),
                            width: box.width * Double(columns), height: box.height * Double(rows))
            .intersection(CGRect(x: 0, y: 0, width: columns, height: rows))
        guard !scaled.isNull, scaled.width > 0, scaled.height > 0 else { return 0 }
        var changed = 0.0
        for row in Int(scaled.minY)..<min(rows, Int(scaled.maxY.rounded(.up))) {
            for column in Int(scaled.minX)..<min(columns, Int(scaled.maxX.rounded(.up))) where tiles[row * columns + column] {
                let shared = scaled.intersection(CGRect(x: column, y: row, width: 1, height: 1))
                changed += shared.width * shared.height
            }
        }
        return changed / (scaled.width * scaled.height)
    }
}

/// Decides from plain images whether the picture has changed and stopped moving.
///
/// It compares tiles against the last kept frame. Specks the size of a cursor are dropped, and tiles that
/// keep moving between checks made in quick succession (webcams, video) are learned and ignored.
public struct ChangeDetector: Sendable {
    public struct Settings: Sendable {
        /// Grey levels (of 255) a pixel must move to count.
        public var pixelThreshold = 24
        /// Changed pixels, of 64, for a tile to count.
        public var tilePixels = 3
        /// Changed patches no larger than this many tiles each way are ignored. A tile is 1/40 of a 16:9 frame's width.
        public var speckTiles = 3
        /// Checks at most this far apart are evidence of movement rather than of a new slide.
        public var quickGap: TimeInterval = 1.2
        /// Quick checks in which a tile must move before it is treated as video.
        public var videoHits = 4
        /// A video tile that is motionless this long is watched again.
        public var videoForget: TimeInterval = 8
        /// Longest wait for movement to stop before judging the parts that are still.
        public var maxSettle: TimeInterval = 8
        /// How long a change without new text must be motionless before it counts.
        public var stillTime: TimeInterval = 6
        /// Smallest share of the frame's pixels for a change without new text.
        public var stillPixelShare = 0.02
        public init() {}
    }

    public enum Verdict: Sendable {
        case unchanged
        /// Something is moving. Check again soon.
        case settling
        /// Settled and different. Answer with `keep()` or `dismiss()`.
        case changed(ChangedArea)
    }

    public let settings: Settings
    private var kept: TileGrid?
    private var keptSize = CGSize.zero
    private var dismissed: TileGrid?
    private var previous: TileGrid?
    private var previousTime: TimeInterval = 0
    private var size = CGSize.zero
    private var hits: [Int] = []
    private var lastMoved: [TimeInterval] = []
    private var settlingSince: TimeInterval?

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// `time` is in seconds on any clock that only goes forward.
    public mutating func observe(_ image: CGImage, at time: TimeInterval) -> Verdict {
        guard let grid = TileGrid(image) else { return .unchanged }
        size = CGSize(width: image.width, height: image.height)
        guard let last = previous, last.sameShape(as: grid) else {
            previous = grid
            previousTime = time
            dismissed = nil
            hits = Array(repeating: 0, count: grid.columns * grid.rows)
            lastMoved = Array(repeating: time, count: hits.count)
            settlingSince = time
            return .settling
        }

        let moved = changedTiles(grid, last)
        let quick = time - previousTime <= settings.quickGap
        for i in moved.indices {
            if moved[i] {
                lastMoved[i] = time
                if quick { hits[i] += 1 }
            } else if time - lastMoved[i] >= settings.videoForget {
                hits[i] = 0
            }
        }
        previous = grid
        previousTime = time

        let isVideo = hits.map { $0 >= settings.videoHits }
        var counts = [Int](repeating: TileGrid.tile * TileGrid.tile, count: moved.count)
        if let kept, kept.sameShape(as: grid) { counts = grid.changedPixels(from: kept, threshold: settings.pixelThreshold) }
        var candidate = withoutSpecks(counts.indices.map { counts[$0] >= settings.tilePixels && !isVideo[$0] }, grid)
        guard candidate.contains(true) else {
            settlingSince = nil
            return .unchanged
        }

        let unsettled = withoutSpecks(zip(moved, candidate).map { $0 && $1 }, grid)
        if unsettled.contains(true) {
            let since = settlingSince ?? time
            settlingSince = since
            if time - since < settings.maxSettle { return .settling }
            candidate = withoutSpecks(zip(candidate, moved).map { $0 && !$1 }, grid)
            guard candidate.contains(true) else { return .unchanged }
        } else {
            settlingSince = nil
        }

        let changed = candidate.indices.filter { candidate[$0] }
        let share = Double(changed.reduce(0) { $0 + counts[$1] }) / Double(counts.count * TileGrid.tile * TileGrid.tile)
        let still = changed.count { time - lastMoved[$0] >= settings.stillTime }
        let area = ChangedArea(
            columns: grid.columns, rows: grid.rows, tiles: candidate, pixelShare: share,
            isStill: Double(still) >= 0.97 * Double(changed.count) && share >= settings.stillPixelShare,
            wasResized: kept != nil && keptSize != size)
        if let dismissed, !area.isStill {
            let since = changedTiles(grid, dismissed)
            // Already judged, and nothing new since.
            if !withoutSpecks(zip(since, candidate).map { $0 && $1 }, grid).contains(true) { return .unchanged }
        }
        return .changed(area)
    }

    /// Makes the latest frame the one that later frames are compared with.
    public mutating func keep() {
        kept = previous
        keptSize = size
        dismissed = nil
        settlingSince = nil
    }

    /// Records that the latest frame holds nothing new.
    public mutating func dismiss() {
        // After a resize the old picture no longer lines up, so start again from the new layout.
        if kept != nil, keptSize != size { keep() } else { dismissed = previous }
    }

    private func changedTiles(_ a: TileGrid, _ b: TileGrid) -> [Bool] {
        a.changedPixels(from: b, threshold: settings.pixelThreshold).map { $0 >= settings.tilePixels }
    }

    /// Clears connected patches small enough to be a cursor.
    private func withoutSpecks(_ tiles: [Bool], _ grid: TileGrid) -> [Bool] {
        var result = tiles, seen = [Bool](repeating: false, count: tiles.count)
        for start in tiles.indices where tiles[start] && !seen[start] {
            var patch = [start], next = 0
            var left = grid.columns, right = 0, top = grid.rows, bottom = 0
            seen[start] = true
            while next < patch.count {
                let column = patch[next] % grid.columns, row = patch[next] / grid.columns
                next += 1
                left = min(left, column); right = max(right, column)
                top = min(top, row); bottom = max(bottom, row)
                for y in max(0, row - 1)...min(grid.rows - 1, row + 1) {
                    for x in max(0, column - 1)...min(grid.columns - 1, column + 1) {
                        let i = y * grid.columns + x
                        if tiles[i], !seen[i] { seen[i] = true; patch.append(i) }
                    }
                }
            }
            if right - left < settings.speckTiles, bottom - top < settings.speckTiles {
                for i in patch { result[i] = false }
            }
        }
        return result
    }
}

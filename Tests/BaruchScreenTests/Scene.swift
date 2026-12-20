import AppKit
@testable import BaruchScreen

/// Draws made-up meeting frames, 1280 x 720 unless told otherwise. Positions are from the top left.
struct Scene {
    var title = ""
    var bullets: [String] = []
    var background = NSColor.white
    var photo: Int?
    var cursor: CGPoint?
    /// Changing this number changes what the webcam shows.
    var webcam: Int?
    var webcamBox = CGRect(x: 1020, y: 40, width: 230, height: 130)
    var ring = false
    var size = CGSize(width: 1280, height: 720)

    func image() -> CGImage { Self.draw(size) { paint() } }

    static func blend(_ a: Scene, _ b: Scene, _ amount: Double) -> CGImage {
        let first = a.image(), second = b.image()
        return draw(a.size) {
            let context = NSGraphicsContext.current!.cgContext, box = CGRect(origin: .zero, size: a.size)
            for (image, alpha) in [(first, 1.0), (second, amount)] {
                context.saveGState()
                context.translateBy(x: 0, y: a.size.height)
                context.scaleBy(x: 1, y: -1)
                context.setAlpha(alpha)
                context.draw(image, in: box)
                context.restoreGState()
            }
        }
    }

    private static func draw(_ size: CGSize, _ body: () -> Void) -> CGImage {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private func paint() {
        background.setFill()
        CGRect(origin: .zero, size: size).fill()
        if let photo { blocks(CGRect(x: 80, y: 120, width: 860, height: 520), seed: photo, step: 43) }
        text(title, 44, CGPoint(x: 80, y: 60))
        for (i, bullet) in bullets.enumerated() { text(bullet, 30, CGPoint(x: 100, y: 180 + Double(i) * 64)) }
        if let webcam { blocks(webcamBox, seed: webcam, step: 23) }
        if ring {
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: webcamBox.insetBy(dx: -3, dy: -3))
            path.lineWidth = 5
            path.stroke()
        }
        if let cursor {
            let arrow = NSBezierPath()
            arrow.move(to: cursor)
            arrow.line(to: CGPoint(x: cursor.x, y: cursor.y + 26))
            arrow.line(to: CGPoint(x: cursor.x + 18, y: cursor.y + 18))
            arrow.close()
            NSColor.black.setFill()
            arrow.fill()
        }
    }

    private func text(_ string: String, _ size: Double, _ point: CGPoint) {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black,
        ]).draw(at: point)
    }

    private func blocks(_ box: CGRect, seed: Int, step: Double) {
        var state = UInt64(truncatingIfNeeded: seed &* 7_919 &+ 13)
        for y in stride(from: box.minY, to: box.maxY, by: step) {
            for x in stride(from: box.minX, to: box.maxX, by: step) {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                NSColor(white: Double(state >> 40 & 0xFF) / 255, alpha: 1).setFill()
                CGRect(x: x, y: y, width: min(step, box.maxX - x), height: min(step, box.maxY - y)).fill()
            }
        }
    }
}

struct Kept {
    let at: TimeInterval
    let frame: ScreenFrame
}

/// Runs a scene through the selector at the watcher's pace, without waiting in real time.
func play(for duration: TimeInterval, _ selector: FrameSelector = FrameSelector(textTimeout: 900),
          _ scene: (TimeInterval) -> CGImage) async -> [Kept] {
    var time = 0.0, kept: [Kept] = []
    let settings = ScreenWatcher.Settings()
    while time < duration {
        switch await selector.process(scene(time), title: "Test", at: time) {
        case .settling: time += settings.settleInterval
        case .unchanged: time += settings.interval
        case .kept(let frame):
            kept.append(Kept(at: time, frame: frame))
            time += settings.interval
        }
    }
    return kept
}

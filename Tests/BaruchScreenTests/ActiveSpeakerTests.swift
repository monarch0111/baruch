import AppKit
import Testing
@testable import BaruchScreen

struct ActiveSpeakerTests {
    private let names = ["Noa Katz", "Dana Levi", "Rafi Cohen", "Omri Golan", "Maya Shir", "You"]

    /// A made-up gallery of six tiles, 1280 x 720, with the given tiles outlined in `color`.
    private func gallery(outlined: [Int], color: NSColor) -> CGImage {
        let size = CGSize(width: 1280, height: 720)
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSColor(srgbRed: 0.125, green: 0.13, blue: 0.14, alpha: 1).setFill()
        CGRect(origin: .zero, size: size).fill()
        for (index, name) in names.enumerated() {
            let tile = CGRect(x: 24 + Double(index % 3) * 416, y: 24 + Double(index / 3) * 340, width: 400, height: 324)
            NSColor(srgbRed: 0.24, green: 0.25, blue: 0.26, alpha: 1).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 10, yRadius: 10).fill()
            // A colored avatar, filled, which isn't an outline.
            NSColor(srgbRed: 0.1, green: 0.45, blue: 0.91, alpha: 1).setFill()
            NSBezierPath(ovalIn: CGRect(x: tile.midX - 50, y: tile.midY - 60, width: 100, height: 100)).fill()
            NSAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor.white,
            ]).draw(at: CGPoint(x: tile.minX + 14, y: tile.maxY - 40))
            if outlined.contains(index) {
                color.setStroke()
                let path = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
                path.lineWidth = 4
                path.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private let meetBlue = NSColor(srgbRed: 0.54, green: 0.71, blue: 0.97, alpha: 1)
    private let zoomGreen = NSColor(srgbRed: 0.14, green: 0.85, blue: 0.35, alpha: 1)

    @Test func readsTheNameInTheOutlinedTile() async throws {
        let reader = TextReader()
        #expect(await ActiveSpeaker.name(in: gallery(outlined: [1], color: meetBlue), reader: reader) == "Dana Levi")
        #expect(await ActiveSpeaker.name(in: gallery(outlined: [3], color: zoomGreen), reader: reader) == "Omri Golan")
    }

    @Test func findsTheOutlineWhereItIs() throws {
        let box = try #require(ActiveSpeaker.outline(in: gallery(outlined: [4], color: meetBlue)))
        #expect(abs(box.minX - 440.0 / 1280) < 0.01 && abs(box.minY - 364.0 / 720) < 0.01)
    }

    @Test func noOutlineOrTwoOutlinesSayNothing() {
        #expect(ActiveSpeaker.outline(in: gallery(outlined: [], color: meetBlue)) == nil)
        #expect(ActiveSpeaker.outline(in: gallery(outlined: [0, 2], color: meetBlue)) == nil)
    }

    @Test func picksTheLabelNearTheBottomLeft() {
        var reading = TextReading()
        reading.lines = [
            .init(text: "Presenting", box: CGRect(x: 0.40, y: 0.10, width: 0.10, height: 0.03)),
            .init(text: "Rafi Cohen (Host)", box: CGRect(x: 0.36, y: 0.40, width: 0.12, height: 0.03)),
            .init(text: "Q3 numbers", box: CGRect(x: 0.40, y: 0.25, width: 0.10, height: 0.03)),
            .init(text: "Elsewhere", box: CGRect(x: 0.80, y: 0.40, width: 0.10, height: 0.03)),
        ]
        let box = CGRect(x: 0.35, y: 0.05, width: 0.30, height: 0.40)
        #expect(ActiveSpeaker.name(in: reading, inside: box) == "Rafi Cohen")
        #expect(ActiveSpeaker.name(in: reading, inside: box, ignoring: ["Rafi Cohen"]) == "Q3 numbers")
    }
}

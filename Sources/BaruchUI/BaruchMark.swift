import SwiftUI

/// A path on the 100-unit grid that covers the icon's tile.
private struct Art100: Shape {
    let path: Path
    init(_ path: Path) { self.path = path }
    /// Drawings aren't mirrored right to left.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    func path(in rect: CGRect) -> Path {
        path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 100, y: rect.height / 100))
    }
}

/// A reed pen, the scribe's tool of Baruch's time, whose stroke turns into a sound wave.
private enum ReedArt {
    static func place(_ path: Path, x: CGFloat, y: CGFloat, lean: CGFloat, scale: CGFloat = 1) -> Path {
        path.applying(CGAffineTransform(translationX: x, y: y).rotated(by: lean).scaledBy(x: scale, y: scale))
    }

    /// Swells and fades, like a spoken word.
    static func wave(from x0: CGFloat, to x1: CGFloat, y: CGFloat, height: CGFloat, cycles: Double) -> [CGPoint] {
        (0...160).map { i in
            let t = Double(i) / 160
            return CGPoint(x: x0 + (x1 - x0) * t, y: y - height * pow(sin(.pi * t), 0.8) * sin(2 * .pi * cycles * t))
        }
    }

    /// What a flat-cut pen leaves: thick one way, thin the other.
    static func ribbon(_ points: [CGPoint], edge: CGVector) -> Path {
        Path { p in
            for (a, b) in zip(points, points.dropFirst()) {
                let quad = [CGPoint(x: a.x - edge.dx, y: a.y - edge.dy), CGPoint(x: a.x + edge.dx, y: a.y + edge.dy),
                            CGPoint(x: b.x + edge.dx, y: b.y + edge.dy), CGPoint(x: b.x - edge.dx, y: b.y - edge.dy)]
                // One winding for every piece, or overlapping pieces would cancel out.
                let turn = edge.dx * (b.y - a.y) - edge.dy * (b.x - a.x)
                p.addLines(turn >= 0 ? quad : quad.reversed())
                p.closeSubpath()
            }
        }
    }

    // The pen is drawn upright with its tip at the origin.
    static let reed = Path { p in
        p.move(to: CGPoint(x: -3.4, y: 0.6))
        p.addLine(to: CGPoint(x: 3.4, y: -0.6))
        p.addCurve(to: CGPoint(x: 8, y: -30), control1: CGPoint(x: 3.4, y: -14), control2: CGPoint(x: 8, y: -18))
        p.addLine(to: CGPoint(x: 8, y: -110))
        p.addLine(to: CGPoint(x: -8, y: -110))
        p.addLine(to: CGPoint(x: -8, y: -30))
        p.addCurve(to: CGPoint(x: -3.4, y: 0.6), control1: CGPoint(x: -8, y: -18), control2: CGPoint(x: -3.4, y: -14))
        p.closeSubpath()
    }
    static let cut = Path { p in
        p.move(to: CGPoint(x: 0, y: -5))
        p.addCurve(to: CGPoint(x: 0, y: -38), control1: CGPoint(x: 5.5, y: -16), control2: CGPoint(x: 6.5, y: -34))
        p.addCurve(to: CGPoint(x: 0, y: -5), control1: CGPoint(x: -6.5, y: -34), control2: CGPoint(x: -5.5, y: -16))
        p.closeSubpath()
    }
    static let joint = Path(roundedRect: CGRect(x: -8.8, y: -58, width: 17.6, height: 4), cornerRadius: 2)

    /// One colour: the pen's shaft is separated from its tip so it doesn't read as a plain stick.
    static let glyph: Path = {
        let shaft = Path(roundedRect: CGRect(x: -8.5, y: -66, width: 17, height: 38), cornerRadius: 3)
        let tip = Path { p in
            p.addLines([CGPoint(x: -3.4, y: 0), CGPoint(x: 3.4, y: 0), CGPoint(x: 8.5, y: -24), CGPoint(x: -8.5, y: -24)])
            p.closeSubpath()
        }
        var path = place(shaft, x: 65, y: 66, lean: 0.55)
        path.addPath(place(tip, x: 65, y: 66, lean: 0.55))
        let stroke = Path { $0.addLines(wave(from: 60, to: 7, y: 67, height: 21, cycles: 1.5)) }
        path.addPath(stroke.strokedPath(StrokeStyle(lineWidth: 8.5, lineCap: .round, lineJoin: .round)))
        let box = path.boundingRect
        let scale = 96 / max(box.width, box.height)
        return path.applying(CGAffineTransform(translationX: 50, y: 50).scaledBy(x: scale, y: scale).translatedBy(x: -box.midX, y: -box.midY))
    }()
}

/// The app icon on the standard 1024 macOS grid (824 tile with 100 margin). `ui-demo --icon <file>` renders it.
public struct BaruchAppIcon: View {
    let side: CGFloat

    /// `side` is the drawn size. Small icons are separate, simpler drawings, not a shrunken copy.
    public init(side: CGFloat) { self.side = side }

    private enum Detail { case full, small, tiny }
    private var detail: Detail { side > 40 ? .full : side > 20 ? .small : .tiny }
    private var tileSide: CGFloat { side * 0.8047 }
    private var u: CGFloat { tileSide / 100 }
    private var tile: RoundedRectangle { RoundedRectangle(cornerRadius: tileSide * 0.2247, style: .continuous) }

    public var body: some View {
        ZStack {
            stroke
            pen
        }
        .frame(width: tileSide, height: tileSide)
        .background(gradient(0x1F6B66, 0x072423))
        .clipShape(tile)
        .overlay {
            // A pale teal rim all the way round keeps the dark tile visible on dark backgrounds.
            tile.strokeBorder(LinearGradient(colors: [hex(0xB5F2E8, 0.6), hex(0x6CC9BD, 0.5)], startPoint: .top, endPoint: .bottom),
                              lineWidth: detail == .full ? max(0.5, u * 0.8) : 0.75)
        }
        .background(tile.fill(.black).shadow(color: .black.opacity(0.3), radius: u * 1.5, y: u * 1.2).padding(1))
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private var stroke: some View {
        let path = switch detail {
        case .full: ReedArt.ribbon(ReedArt.wave(from: 64, to: 9, y: 63, height: 25, cycles: 4), edge: CGVector(dx: 2.5, dy: -1.9))
        case .small: ReedArt.ribbon(ReedArt.wave(from: 62, to: 10, y: 64, height: 25, cycles: 2), edge: CGVector(dx: 4.4, dy: -3.4))
        case .tiny: Path { $0.addLines([.init(x: 11, y: 66), .init(x: 24, y: 42), .init(x: 38, y: 82), .init(x: 52, y: 66)]) }
            .strokedPath(StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
        }
        return paint(path, gradient(0xEFFDFA, detail == .full ? 0x2DD4BF : 0x7FE7D8, .leading, .trailing))
    }

    @ViewBuilder private var pen: some View {
        let scale: CGFloat = switch detail { case .full: 0.95; case .small: 1.2; case .tiny: 1.5 }
        let put = { (p: Path) in ReedArt.place(p, x: detail == .tiny ? 61 : 64, y: 62, lean: 0.55, scale: scale) }
        paint(put(ReedArt.reed), detail == .tiny ? gradient(0xFFB65C, 0xF0983A) : gradient(0xFAD49A, detail == .full ? 0xB9722F : 0xD98C3F, .topLeading, .bottomTrailing))
        if detail == .full {
            Art100(put(ReedArt.cut)).fill(gradient(0x7A4318, 0xA8682F).shadow(.inner(color: .black.opacity(0.4), radius: u, y: u)))
            paint(put(ReedArt.joint), gradient(0xE5AC67, 0xA86428, .leading, .trailing))
        }
    }

    @ViewBuilder private func paint(_ path: Path, _ style: LinearGradient) -> some View {
        if detail == .tiny {
            // Light and shade would only wash out the few pixels there are.
            Art100(path).fill(style)
        } else {
            Art100(path).fill(style
                .shadow(.inner(color: .white.opacity(0.55), radius: u * 0.7, y: u * 0.9))
                .shadow(.inner(color: .black.opacity(0.18), radius: u * 0.9, y: -u * 1.1))
                .shadow(.drop(color: .black.opacity(0.5), radius: u * 2.2, y: u * 2)))
        }
    }

    private func hex(_ value: UInt32, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255, opacity: opacity)
    }

    private func gradient(_ a: UInt32, _ b: UInt32, _ start: UnitPoint = .top, _ end: UnitPoint = .bottom) -> LinearGradient {
        LinearGradient(colors: [hex(a), hex(b)], startPoint: start, endPoint: end)
    }
}

/// Template image for the menu bar item: the mark, plus a badge for the state.
public struct MenuBarIcon: View {
    let status: CallStatus?
    let callDetected: Bool

    /// `status` is nil when there is no call; `callDetected` then says one seems to have started.
    public init(status: CallStatus?, callDetected: Bool = false) { (self.status, self.callDetected) = (status, callDetected) }

    public var body: some View {
        Image(nsImage: image).accessibilityLabel(label)
    }

    private var label: String {
        let name = Brand.current.name
        if let status { return "\(name), \(status.label)" }
        return callDetected ? String(localized: "\(name), call detected") : name
    }

    private var image: NSImage {
        let badge = status != nil || callDetected
        let mark = Brand.current.mark
        let image = NSImage(size: NSSize(width: badge ? 26 : 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let box = CGRect(x: 0, y: 0, width: 18, height: 18)
            if let mark {
                let scale = min(box.width / mark.size.width, box.height / mark.size.height)
                let size = CGSize(width: mark.size.width * scale, height: mark.size.height * scale)
                mark.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSBezierPath(cgPath: Art100(ReedArt.glyph).path(in: box).cgPath).fill()
            }
            switch status {
            case nil where callDetected:
                let ring = NSBezierPath(ovalIn: NSRect(x: 20.75, y: 6.75, width: 4.5, height: 4.5))
                ring.lineWidth = 1.5
                ring.stroke()
            case nil: break
            case .paused:
                for x in [20.5, 23.7] { NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: 1.8, height: 6), xRadius: 0.9, yRadius: 0.9).fill() }
            default: NSBezierPath(ovalIn: NSRect(x: 20, y: 6, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Mark on a tinted tile, for headings.
struct MarkTile: View {
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let mark = Brand.current.mark { Image(nsImage: mark).resizable().scaledToFit() } else { Art100(ReedArt.glyph) }
        }
        .foregroundStyle(Theme.brandText)
        .padding(size * 0.2)
        .frame(width: size, height: size)
        .background(Theme.brandTint, in: .rect(cornerRadius: size / 3, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Baruch's own mark in Baruch's own teal, whatever the host's brand.
struct BaruchGlyph: View {
    var body: some View { Art100(ReedArt.glyph).fill(Theme.ownAccent).accessibilityHidden(true) }
}

extension CallStatus {
    var label: String {
        switch self {
        case .preparing: String(localized: "Getting ready")
        case .listening: String(localized: "Listening")
        case .paused: String(localized: "Paused")
        case .finishing: String(localized: "Writing notes")
        }
    }
}

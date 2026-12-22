import AppKit
import Synchronization

/// How the app shows itself. A host sets `current` once, before any window or call.
public struct Brand: Sendable {
    /// Hex colours, such as 0x0F766E.
    public struct Accent: Equatable, Sendable {
        public var light, dark: UInt32
        public init(light: UInt32, dark: UInt32) { (self.light, self.dark) = (light, dark) }
        public static let baruch = Accent(light: 0x0F766E, dark: 0x2DD4BF)
    }

    public var name: String
    /// What System Settings calls the program that records, if that isn't `name`: a host may record in a helper of its own.
    public var permissionName: String?
    /// What the host calls its own AI. Nil means it has none to offer.
    public var assistantName: String?
    /// Any colour will do: the shades made from it are moved until words on them can be read.
    public var accent: Accent { didSet { palette = Palette(accent) } }
    /// Shown in place of Baruch's. A one-colour drawing; a template image takes the accent.
    public var mark: NSImage?
    private(set) var palette: Palette

    public init(name: String = "Baruch", assistantName: String? = nil, accent: Accent = .baruch, mark: NSImage? = nil) {
        (self.name, self.assistantName, self.accent, self.mark) = (name, assistantName, accent, mark)
        palette = Palette(accent)
    }

    private static let shared = Mutex(Brand())
    /// Safe from any thread.
    public static var current: Brand {
        get { shared.withLock { $0 } }
        set { shared.withLock { $0 = newValue } }
    }
}

/// Every shade of the accent, as light and dark hex.
struct Palette: Sendable {
    typealias Shade = (light: UInt32, dark: UInt32)
    /// Behind white words, so it is about as dark in both.
    let brand: Shade
    /// For thin or small things (progress, carets), where the button colour is too dark on black.
    let accent: Shade
    let pressed, text, tint, wash, border: Shade

    init(_ host: Brand.Accent) {
        guard host != .baruch else {
            brand = (0x0F766E, 0x0F766E)
            accent = (0x0F766E, 0x2DD4BF)
            pressed = (0x115E59, 0x0B5F59)
            text = (0x115E59, 0x5EEAD4)
            tint = (0xE3F6F3, 0x122B2A)
            wash = (0xF4FBFA, 0x131F1F)
            border = (0xB9E3DD, 0x21504C)
            return
        }
        let button = Self.move(host.light, to: black) { Self.contrast($0, white) >= 4.5 }
        brand = (button, Self.move(button, to: white) { Self.contrast($0, Theme.cardHex.dark) >= 3 })
        accent = (Self.move(host.light, to: black) { Self.contrast($0, Theme.fillHex.light) >= 3 },
                  Self.move(host.dark, to: white) { Self.contrast($0, Theme.fillHex.dark) >= 3 })
        pressed = (Self.mix(brand.light, black, 0.2), Self.mix(brand.dark, black, 0.2))
        // Muted words are shown on the tint too.
        tint = (Self.move(Self.mix(white, host.light, 0.12), to: white) { Self.contrast($0, Theme.mutedHex.light) >= 4.5 },
                Self.move(Self.mix(Theme.cardHex.dark, host.dark, 0.12), to: Theme.cardHex.dark) { Self.contrast($0, Theme.mutedHex.dark) >= 4.5 })
        wash = (Self.mix(white, tint.light, 0.4), Self.mix(Theme.cardHex.dark, tint.dark, 0.4))
        border = (Self.mix(white, host.light, 0.3), Self.mix(Theme.cardHex.dark, host.dark, 0.3))
        // A pale tint can be lighter than the window.
        let tint = tint
        text = (Self.move(Self.mix(host.light, black, 0.2), to: black) { shade in [tint.light, Theme.windowHex.light].allSatisfy { Self.contrast(shade, $0) >= 4.5 } },
                Self.move(Self.mix(host.dark, white, 0.25), to: white) { Self.contrast($0, tint.dark) >= 4.5 })
    }

    /// The first shade on the way from one colour to another that is good enough.
    private static func move(_ from: UInt32, to: UInt32, until enough: (UInt32) -> Bool) -> UInt32 {
        for step in 0..<50 {
            let shade = mix(from, to, Double(step) / 50)
            if enough(shade) { return shade }
        }
        return to
    }

    private static func mix(_ a: UInt32, _ b: UInt32, _ share: Double) -> UInt32 {
        [16, 8, 0].reduce(0) { sum, shift in
            let (x, y) = (Double(a >> shift & 0xFF), Double(b >> shift & 0xFF))
            return sum | UInt32((x + (y - x) * share).rounded()) << shift
        }
    }

    /// As WCAG measures it.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            zip([16, 8, 0], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let c = Double(hex >> part.0 & 0xFF) / 255
                return sum + part.1 * (c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
            }
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

private let white: UInt32 = 0xFFFFFF, black: UInt32 = 0

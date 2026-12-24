import SwiftUI
import Testing
@testable import BaruchUI

/// One at a time, since they change the brand everyone shares.
@Suite(.serialized) struct BrandTests {
    private func with<T>(_ brand: Brand, _ body: () throws -> T) rethrows -> T {
        let before = Brand.current
        Brand.current = brand
        defer { Brand.current = before }
        return try body()
    }

    @Test func wordsCanBeReadInAnyAccent() {
        // Every corner and middle of the colour cube, in both modes.
        let steps: [UInt32] = [0x00, 0x55, 0xAA, 0xFF]
        for r in steps { for g in steps { for b in steps {
            let hex = r << 16 | g << 8 | b
            let p = Palette(.init(light: hex, dark: hex))
            let name = String(format: "%06X", hex)
            #expect(Palette.contrast(p.brand.light, 0xFFFFFF) >= 4.5 && Palette.contrast(p.brand.dark, 0xFFFFFF) >= 4.5, "button \(name)")
            #expect(Palette.contrast(p.pressed.light, 0xFFFFFF) >= 4.5 && Palette.contrast(p.pressed.dark, 0xFFFFFF) >= 4.5, "pressed \(name)")
            for (light, dark) in [p.tint, p.wash, Theme.cardHex, Theme.windowHex] {
                #expect(Palette.contrast(p.text.light, light) >= 4.5 && Palette.contrast(p.text.dark, dark) >= 4.5, "text \(name)")
                #expect(Palette.contrast(Theme.mutedHex.light, light) >= 4.5 && Palette.contrast(Theme.mutedHex.dark, dark) >= 4.5, "muted \(name)")
            }
        } } }
    }

    @Test func accentCanBeChangedLater() {
        var brand = Brand()
        #expect(brand.palette.tint == (0xE3F6F3, 0x122B2A))
        brand.accent = .init(light: 0x4F46E5, dark: 0x818CF8)
        #expect(brand.palette.brand.light == 0x4F46E5)
    }

    @Test func hostsAssistantComesFirst() {
        with(Brand()) {
            #expect(AssistantProvider.available == [.claude, .codex, .agy, .copilot])
            #expect(AssistantProvider.picked(stored: nil, useCodex: false) == .claude)
            #expect(AssistantProvider.picked(stored: "", useCodex: true) == .codex)
            #expect(AssistantProvider.picked(stored: "host", useCodex: false) == .claude)
            #expect(CallSetup().provider == .claude)
        }
        with(Brand(name: "Sunbird", assistantName: "Sunbird's AI")) {
            #expect(AssistantProvider.available == [.host, .claude, .codex, .agy, .copilot])
            #expect(AssistantProvider.host.label == "Sunbird's AI")
            #expect(AssistantProvider.picked(stored: nil, useCodex: false) == .host)
            #expect(AssistantProvider.picked(stored: "agy", useCodex: false) == .agy)
            #expect(AssistantProvider.picked(stored: "copilot", useCodex: false) == .copilot)
            #expect(CallSetup().provider == .host)
        }
    }

    @Test func textWithoutWordsFollowsTheInterface() {
        #expect(CallTextDirection("", interface: .rightToLeft).layout == .rightToLeft)
        #expect(CallTextDirection("", in: .hebrew).layout == .leftToRight)
        #expect(CallTextDirection("Hello there", interface: .rightToLeft).layout == .leftToRight)
        #expect(CallTextDirection("Postgres זה בסדר").layout == .rightToLeft)
        #expect(!CallTextDirection("2.1%", interface: .rightToLeft).followsLayout)
    }
}

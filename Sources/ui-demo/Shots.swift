import AppKit
import BaruchUI
import SwiftUI

/// Renders views to PNG in a window that is never put on screen, so no screen recording permission is needed.
@MainActor enum Shots {
    static func run(folder: URL, only filter: String?) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for shot in Screens.all where filter.map({ shot.name.contains($0) }) ?? true {
            for dark in [false, true] {
                let url = folder.appending(path: "\(shot.name)-\(dark ? "dark" : "light").png")
                var png = try await render(shot.view, size: shot.size, dark: dark, chrome: shot.windowChrome)
                if let moment = shot.meeting, let strip = NSImage(data: png) {
                    png = try await render(AnyView(MeetingScene(baruch: strip, moment: moment)), size: MeetingScene.size, dark: dark, chrome: false)
                }
                try png.write(to: url)
                print(url.path)
            }
        }
    }

    static func render(_ view: AnyView, size: CGSize?, dark: Bool, chrome: Bool) async throws -> Data {
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        let window = NSWindow(contentRect: .zero, styleMask: chrome ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        // Lets scroll anchors, tasks and the split view settle.
        try await Task.sleep(for: .milliseconds(400))
        let target: NSView = chrome ? host.superview ?? host : host
        let scale = 2.0
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.bounds.width * scale), pixelsHigh: Int(target.bounds.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = target.bounds.size
        target.cacheDisplay(in: target.bounds, to: bitmap)
        window.close()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }

    /// The icon at exactly this many pixels.
    static func iconImage(pixels: Int) throws -> CGImage {
        let renderer = ImageRenderer(content: BaruchAppIcon(side: CGFloat(pixels)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    /// `iconutil` turns a temporary .iconset with every standard size into the .icns.
    static func icon(to output: URL) throws {
        let set = FileManager.default.temporaryDirectory.appending(path: "Baruch-\(UUID().uuidString).iconset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: set) }
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let png = NSBitmapImageRep(cgImage: try iconImage(pixels: points * scale)).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: set.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
            }
        }
        let process = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", output.path])
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        print(output.path)
    }
}

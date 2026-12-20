import AppKit
import BaruchScreen

/// Slides for the self-test, drawn in a window of its own process because a process can't watch its own windows.
final class SlideView: NSView {
    var lines: [String] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        for (i, line) in lines.enumerated() {
            NSAttributedString(string: line, attributes: [
                .font: NSFont.systemFont(ofSize: i == 0 ? 30 : 20), .foregroundColor: NSColor.black,
            ]).draw(at: CGPoint(x: 30, y: 30 + Double(i) * 48))
        }
    }
}

/// Opens the window, prints its number, and obeys one-word commands on standard input.
@MainActor func showTestWindow() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(contentRect: CGRect(x: 40, y: 80, width: 720, height: 405),
                          styleMask: [.titled, .miniaturizable, .resizable, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Baruch test slides"
    let view = SlideView()
    view.lines = ["Quarterly revenue", "Sales grew in March"]
    window.contentView = view
    window.orderFrontRegardless()
    print("window \(window.windowNumber)")

    Thread.detachNewThread {
        while let line = readLine() {
            // Not the main queue: it is blocked here, because app.run() is called from inside it.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    switch line {
                    case "bullet": view.lines.append("Margin is 42 percent")
                    case "slide": view.lines = ["Hiring plan", "Two engineers in Berlin"]
                    case "hebrew": view.lines = ["תוכנית גיוס עובדים", "שני מהנדסים בברלין"]
                    case "resize": window.setFrame(window.frame.insetBy(dx: -60, dy: 20), display: true)
                    case "minimise": window.miniaturize(nil)
                    case "restore": window.deminiaturize(nil)
                    case "hide": window.orderOut(nil)
                    case "show": window.orderFrontRegardless()
                    case "close": exit(0) // a closed window can linger, hidden, while its app runs
                    default: break
                    }
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        exit(0)
    }
    app.run()
}

/// Watches only the window opened here, never the user's.
func selfTest() async throws {
    guard ScreenTarget.hasPermission else { throw ScreenError.needsPermission }
    let child = Process(), input = Pipe(), output = Pipe()
    child.executableURL = Bundle.main.executableURL
    child.arguments = ["test-window"]
    child.standardInput = input
    child.standardOutput = output
    try child.run()
    defer { child.terminate() }

    let first = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    guard let id = first.split(whereSeparator: \.isWhitespace).last.flatMap({ CGWindowID($0) }) else {
        fail("The test window didn't open.")
    }
    try await Task.sleep(for: .seconds(1))
    let target = ScreenTarget(kind: .window(id), title: "Baruch test slides", appName: "screen-demo")
    let watcher = ScreenWatcher()
    await watcher.watch(target, as: .meeting)
    let script = Task {
        for step in ["bullet", "slide", "resize", "hebrew", "minimise", "restore", "hide", "show", "slide", "close"] {
            try await Task.sleep(for: .seconds(8))
            print("test window: \(step)")
            input.fileHandleForWriting.write(Data((step + "\n").utf8))
        }
        try await Task.sleep(for: .seconds(4))
        await watcher.stop()
    }
    var number = 0
    for await event in watcher.events { try show(event, number: &number) }
    try await script.value
}

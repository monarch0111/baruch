import BaruchScreen
import CoreGraphics
import Foundation

// tile-check APP_ID [SECONDS]: every second, reads the outlined tile in the app's front window and prints what it saw.
let appID = CommandLine.arguments.dropFirst().first ?? "com.google.Chrome"
let seconds = Int(CommandLine.arguments.dropFirst(2).first ?? "10") ?? 10
let source = LiveScreenSource(maxEdge: 1600)
let reader = TextReader()
let windows = try await ScreenTarget.available().filter { $0.appID == appID && { if case .window = $0.kind { true } else { false } }($0) }
guard let target = windows.first(where: { $0.title.contains("🔊") }) ?? windows.first else {
    print("no window"); exit(1)
}
print("window:", target.title)
for _ in 0..<seconds {
    if case .picture(let image, _) = await source.look(at: target) {
        let box = ActiveSpeaker.outline(in: image)
        var name: String? = nil
        var near: [String] = []
        if let box, let reading = try? await reader.read(image) {
            name = ActiveSpeaker.name(in: reading, inside: box)
            near = reading.lines.filter { box.insetBy(dx: -0.01, dy: -0.01).contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }.map(\.text)
        }
        print(Date().formatted(date: .omitted, time: .standard), "outline:", box.map { String(format: "%.2f,%.2f %.2fx%.2f", $0.minX, $0.minY, $0.width, $0.height) } ?? "none",
              "name:", name ?? "-", "text in box:", near)
    }
    try await Task.sleep(for: .seconds(1))
}

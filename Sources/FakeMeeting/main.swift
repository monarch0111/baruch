import AVFoundation
import SwiftUI
import WebKit

// A stand-in for Zoom/Meet/Teams: plays the "other side" of a call and shows changing slides.
// Usage: FakeMeeting <audio file> <start file>   (plays at the unix time found in the start file, once it exists)
//    or: FakeMeeting <http url>   (shows the page in a web view that allows autoplay)
struct Slides: View {
    private let slides = ["Beta launch plan", "Q3 revenue: $4.7M, churn 2.9%", "Next steps"]
    var body: some View {
        TimelineView(.periodic(from: .now, by: 8)) { context in
            let i = Int(context.date.timeIntervalSinceReferenceDate / 8) % slides.count
            Text(slides[i]).font(.system(size: 44, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white).foregroundStyle(.black)
        }
    }
}

let args = CommandLine.arguments
guard args.count >= 3 || args.last!.hasPrefix("http") else { print("usage: FakeMeeting <audio file> <start file> | <url>"); exit(2) }

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 450),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "Fake Meeting"
var player: AVAudioPlayer?
if args[1].hasPrefix("http"), let url = URL(string: args[1]) {
    let config = WKWebViewConfiguration()
    config.mediaTypesRequiringUserActionForPlayback = []
    let web = WKWebView(frame: .zero, configuration: config)
    web.load(URLRequest(url: url))
    window.contentView = web
} else {
    let sound = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: args[1]))
    window.contentView = NSHostingView(rootView: Slides())
    Task { @MainActor in
        while true {
            if let text = try? String(contentsOfFile: args[2], encoding: .utf8), let start = Double(text) {
                sound.play(atTime: sound.deviceCurrentTime + max(start - Date().timeIntervalSince1970, 0))
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    player = sound
}
window.orderFront(nil)
app.run()

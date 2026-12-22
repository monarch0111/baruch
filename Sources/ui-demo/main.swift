import AppKit
import BaruchUI
import SwiftUI

// ui-demo                            browse every screen, and play a scripted call
// ui-demo --shots <folder> [filter]  write PNGs, light and dark. Options go before --shots
//   --rtl                            laid out right to left, as in Hebrew. For words to match, put a he.lproj beside the program
//   --host                           as in an app with its own name, colours, mark and AI
// ui-demo --icon <file.icns>         write the app icon
// ui-demo --check                    check that new content doesn't move what is being read

let arguments = CommandLine.arguments
func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

if arguments.contains("--rtl") {
    // Before the app object exists, or toolbars and split views stay left to right.
    UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["he"], "AppleTextDirection": true, "NSForceRightToLeftWritingDirection": true],
                                            forName: UserDefaults.argumentDomain)
}
if arguments.contains("--host") { Brand.current = Samples.host }

if let file = value(after: "--icon") {
    try Shots.icon(to: URL(filePath: file))
} else if arguments.contains("--check") {
    NSApplication.shared.setActivationPolicy(.prohibited)
    try await Checks.run()
} else if let folder = value(after: "--shots") {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let filter = arguments.last.flatMap { $0 == folder || $0.hasPrefix("--") ? nil : $0 }
    try await Shots.run(folder: URL(filePath: folder), only: filter)
} else {
    DemoApp.main()
}

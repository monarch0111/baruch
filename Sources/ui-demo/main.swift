import AppKit
import BaruchUI
import SwiftUI

// ui-demo                            browse every screen, and play a scripted call in the side panel
// ui-demo --shots <folder> [filter]  write PNGs, light and dark
// ui-demo --icon <file.icns>         write the app icon
// ui-demo --check                    check that new content doesn't move what is being read

let arguments = CommandLine.arguments
func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

if let file = value(after: "--icon") {
    try Shots.icon(to: URL(filePath: file))
} else if arguments.contains("--check") {
    NSApplication.shared.setActivationPolicy(.prohibited)
    try await Checks.run()
} else if let folder = value(after: "--shots") {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let filter = arguments.last == folder ? nil : arguments.last
    try await Shots.run(folder: URL(filePath: folder), only: filter)
} else {
    DemoApp.main()
}

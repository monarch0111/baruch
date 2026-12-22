import AppKit
import BaruchKit
import BaruchUI

/// Saves the call and ends recordings before Baruch quits, also when it's asked to by a signal (`kill`, Ctrl-C or a closed terminal).
final class CleanExit: NSObject, NSApplicationDelegate {
    private var signals: [any DispatchSourceSignal] = []
    private var isWaiting = false
    /// Saves the call.
    @MainActor static var willQuit: () -> Void = {}
    /// Seconds until everything heard is written down. Quitting before loses the rest.
    @MainActor static var timeLeft: () -> Double = { 0 }
    @MainActor private static var mustQuit = false

    /// Closing the window must not end a call. Baruch stays in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { Self.willQuit() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signals = [SIGTERM, SIGINT, SIGHUP].map(Self.quit(on:))
    }

    /// Not on the main actor: its closures run on other threads, and Swift ends the app when a main-actor one does.
    nonisolated private static func quit(on number: Int32) -> any DispatchSourceSignal {
        signal(number) { _ in }  // Not SIG_IGN, which child processes would inherit.
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { onMain { mustQuit = true; NSApplication.shared.terminate(nil) } }
        source.resume()
        return source
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !Self.mustQuit, !isWaiting, Self.timeLeft() > 5, !confirmsLoss() { return .terminateCancel }
        Self.willQuit()  // First, in case stopping takes too long and macOS ends Baruch.
        guard Recordings.isActive else { return .terminateNow }
        guard !isWaiting else { return .terminateLater }
        isWaiting = true
        Task.detached {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await Recordings.stopAllForQuit() }
                group.addTask { try? await Task.sleep(for: .seconds(20)) }  // macOS was once seen taking 13 seconds.
                await group.next()
                Self.onMain { NSApplication.shared.reply(toApplicationShouldTerminate: true) }
                group.cancelAll()
            }
        }
        return .terminateLater
    }

    @MainActor private func confirmsLoss() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "\(productName) is still writing down your call")
        alert.informativeText = String(localized: "It needs \(CatchingUp.duration(Self.timeLeft())) more. If you quit now, the rest of the call is lost, because the sound is never saved.")
        alert.addButton(withTitle: String(localized: "Keep \(productName) Open"))
        alert.addButton(withTitle: String(localized: "Quit and Lose the Rest")).hasDestructiveAction = true
        NSApplication.shared.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The main queue stands still when `terminate` was called from it, so this goes through the run loop.
    nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated(work) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

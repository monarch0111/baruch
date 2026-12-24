import BaruchUI
import Foundation
import os

/// What the app that shows Baruch may move. Set it once, before any window or call; the values here are Baruch's own.
public enum HostSettings {
    /// Where the user's choices are remembered, under Baruch's keys such as "provider" and "language".
    nonisolated(unsafe) public static var defaults = UserDefaults.standard
    /// The numbers that describe the user's voice. See `MyVoice`.
    nonisolated(unsafe) public static var myVoiceFile = URL.applicationSupportDirectory.appending(path: "Baruch/my-voice.json")
    /// The languages offered before a call. "Automatic" tells English and Hebrew apart, "Automatic (English, Hindi)" English and
    /// Hindi, no others.
    nonisolated(unsafe) public static var languages = LanguageSetting.own
    /// Whether the window offers the Hebrew model by itself the first time it opens. It can always be reached from the form.
    nonisolated(unsafe) public static var offersHebrewAtFirst = true
    /// For a host's tests: heard in place of the microphone, which is then never opened.
    nonisolated(unsafe) public static var microphoneFile: URL?
    nonisolated(unsafe) public static var logSubsystem = "com.elashvili.baruch"
}

/// The name in every sentence that says who is listening.
package var productName: String { Brand.current.name }
/// As System Settings lists it.
package var permissionName: String { Brand.current.permissionName ?? productName }

extension Logger {
    static func kit(_ category: String) -> Logger { Logger(subsystem: HostSettings.logSubsystem, category: category) }
}

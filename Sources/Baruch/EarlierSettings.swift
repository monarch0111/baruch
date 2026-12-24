import Foundation

/// Baruch was "local.baruch.app" before its first release, and macOS keeps an app's settings under its ID.
enum EarlierSettings {
    private static let earlierID = "local.baruch.app", done = "tookEarlierSettings"

    /// Copies them once. What was already chosen under the new ID stays.
    static func take(into defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: done) else { return }
        // Only what is set for Baruch itself counts: `object(forKey:)` also finds settings of the whole Mac, such as its languages.
        let chosen = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        for (key, value) in defaults.persistentDomain(forName: earlierID) ?? [:] where chosen[key] == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: done)
    }
}

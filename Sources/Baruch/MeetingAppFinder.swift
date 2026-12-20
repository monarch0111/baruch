import AppKit
import BaruchUI
import CoreAudio

/// Works out which app the call is in, from which apps are using the microphone or playing sound right now.
/// Only asks macOS who is using sound; it doesn't listen to anything.
enum MeetingAppFinder {
    struct Use: Equatable {
        var microphone = false
        var sound = false
    }

    /// The best guess among `running`, or nil when there is nothing to go by. `last` is the app of the previous call.
    static func pick(from uses: [String: Use], running: [String], last: String?) -> AutomaticApp? {
        func score(_ id: String) -> Int {
            // Games, editors and music players can keep the sound open all day, so for them it says nothing.
            guard let use = uses[id], use.microphone || use.sound && (isUsedForCalls(id) || id == last) else { return 0 }
            // A dictation app has only the microphone, and shouldn't win from a call.
            return (use.microphone ? 4 : 0) + (use.sound ? 2 : 0) + (isUsedForCalls(id) ? 2 : 0) + (id == last ? 1 : 0)
        }
        if let best = running.max(by: { score($0) < score($1) }), score(best) > 0 {
            return AutomaticApp(id: best, reason: uses[best]?.microphone == true ? .microphone : .sound)
        }
        return last.flatMap { running.contains($0) ? AutomaticApp(id: $0, reason: .lastTime) : nil }
    }

    private static let callApps = [
        "us.zoom.", "com.microsoft.teams", "com.apple.FaceTime", "com.cisco.webex", "Cisco-Systems.Spark", "com.tinyspeck.slack",
        "com.hnc.Discord", "net.whatsapp.", "ru.keepcoder.Telegram", "org.whispersystems.signal",
        "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac", "org.mozilla.", "company.thebrowser.", "com.brave.", "com.vivaldi.", "com.operasoftware.",
    ]
    static func isUsedForCalls(_ id: String) -> Bool { callApps.contains { id.hasPrefix($0) } }

    // MARK: Asking macOS

    /// Who uses the microphone or plays sound now, by the bundle ID of the app the user knows.
    @MainActor static func current() async -> [String: Use] {
        var apps: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            apps[app.processIdentifier] = app.bundleIdentifier
        }
        return await uses(by: apps)
    }

    /// Takes some 30 ms, so it stays off the main thread.
    @concurrent private static func uses(by apps: [pid_t: String]) async -> [String: Use] {
        var uses: [String: Use] = [:]
        for process in processes() {
            let use = Use(microphone: flag(process, kAudioProcessPropertyIsRunningInput), sound: flag(process, kAudioProcessPropertyIsRunningOutput))
            guard use.microphone || use.sound, let pid: pid_t = value(process, kAudioProcessPropertyPID, 0), let id = owner(of: pid, in: apps) else { continue }
            uses[id, default: Use()].microphone = uses[id]?.microphone == true || use.microphone
            uses[id, default: Use()].sound = uses[id]?.sound == true || use.sound
        }
        uses[Bundle.main.bundleIdentifier ?? ""] = nil
        return uses
    }

    /// Browsers and some meeting apps leave sound to a helper process, so look for the app it works for.
    private static func owner(of pid: pid_t, in apps: [pid_t: String]) -> String? {
        var next = pid
        for _ in 0..<8 where next > 1 {
            if let id = apps[next] { return id }
            next = parent(of: next)
        }
        // Safari's helpers are started by macOS itself, which does keep track of whom they're for.
        return responsible.flatMap { apps[$0(pid)] }
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
    }

    /// Not in Apple's headers, so it's looked up by name. Without it only Safari-like apps are missed.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func processes() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func flag(_ process: AudioObjectID, _ property: AudioObjectPropertySelector) -> Bool {
        (value(process, property, UInt32(0)) ?? 0) != 0
    }

    private static func value<T: BitwiseCopyable>(_ process: AudioObjectID, _ property: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = address(property), value = initial, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func address(_ property: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}

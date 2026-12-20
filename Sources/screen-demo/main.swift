import AppKit
import BaruchScreen
import ImageIO

// Tries out BaruchScreen from the command line. Pictures are written only when a folder is given.

let usage = """
    screen-demo list                                  windows and displays that can be watched
    screen-demo watch window|display ID [options]     watch one and print the frames worth keeping
        --shared        it is what you're sharing (a browser's other tabs count too)
        --seconds N     stop after N seconds
        --out FOLDER    save the kept JPEGs here
    screen-demo read IMAGE...                         read the text in image files
    screen-demo languages                             languages Vision reads on this Mac
    screen-demo self-test [--out FOLDER]              watch a window this tool opens itself
    screen-demo bench                                 time each step on made-up slides
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name) else { return nil }
    guard i + 1 < arguments.count else { fail("\(name) needs a value.") }
    return arguments[i + 1]
}

func show(_ event: ScreenEvent, number: inout Int) throws {
    switch event {
    case .state(let state): print("state: \(state)")
    case .frame(let frame):
        number += 1
        print("frame \(number): \(frame.time.formatted(date: .omitted, time: .standard)) \"\(frame.windowTitle)\" "
            + "\(frame.width)x\(frame.height), \(frame.jpeg.count / 1024) KB\(frame.hasUnreadText ? ", has unread text" : "")")
        print(frame.text.split(separator: "\n").map { "    \($0)" }.joined(separator: "\n"))
        if let folder = option("--out") {
            let folder = URL(filePath: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try frame.jpeg.write(to: folder.appending(path: "frame-\(number).jpg"))
        }
    }
}

func watch(_ target: ScreenTarget, as role: ScreenRole, seconds: Double?) async throws {
    let watcher = ScreenWatcher()
    await watcher.watch(target, as: role)
    if let seconds {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            await watcher.stop()
        }
    }
    var number = 0
    for await event in watcher.events { try show(event, number: &number) }
}

setvbuf(stdout, nil, _IOLBF, 0)
do {
    switch arguments.first {
    case "list":
        for target in try await ScreenTarget.available() {
            switch target.kind {
            case .window(let id): print("window \(id)  \(target.appName): \(target.title)")
            case .display(let id): print("display \(id)  \(target.title)")
            }
        }
    case "watch" where arguments.count >= 3:
        guard let id = UInt32(arguments[2]), ["window", "display"].contains(arguments[1]) else { fail(usage) }
        let kind: ScreenTarget.Kind = arguments[1] == "window" ? .window(id) : .display(id)
        guard let target = try await ScreenTarget.available().first(where: { $0.kind == kind }) else {
            fail("No such \(arguments[1]). Run: screen-demo list")
        }
        let seconds = option("--seconds").map { Double($0) ?? 0 }
        try await watch(target, as: arguments.contains("--shared") ? .shared : .meeting, seconds: seconds)
    case "read" where arguments.count >= 2:
        for path in arguments.dropFirst() {
            guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("Can't open \(path)") }
            let reading = try await TextReader().read(image)
            print("\(path): \(reading.unreadBoxes.count) unread places\n\(reading.text)")
        }
    case "languages":
        print(TextReader.supportedLanguages.joined(separator: " "))
        print("Hebrew: \(TextReader.readsHebrew ? "yes" : "no")")
    case "self-test": try await selfTest()
    case "test-window": await MainActor.run { showTestWindow() }
    case "bench": try await bench()
    default: fail(usage)
    }
} catch ScreenError.needsPermission {
    fail("Screen Recording isn't allowed. Turn it on in System Settings > Privacy & Security.")
} catch {
    fail("\(error)")
}

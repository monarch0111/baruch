// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Baruch",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Baruch", targets: ["Baruch"]),
        // For another app to show Baruch as its own. See docs/library.md.
        .library(name: "BaruchKit", type: .static, targets: ["BaruchKit", "BaruchUI", "BaruchNotes", "BaruchCore", "BaruchVoices"]),
        .executable(name: "transcribe-file", targets: ["transcribe-file"]),
    ],
    dependencies: [
        // Voice models for telling the other side's speakers apart. Only the diarizer is built: no TTS, no text engine.
        .package(url: "https://github.com/FluidInference/FluidAudio.git",
                 revision: "7e73ea3099706a21cf06e478c4440d1e9cdd0830", traits: ["Diarizer"]),
    ],
    targets: [
        .target(name: "BaruchCore"),
        .target(name: "BaruchVoices", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(name: "voice-groups", dependencies: ["BaruchVoices"]),
        .testTarget(name: "BaruchVoicesTests", dependencies: ["BaruchVoices"]),
        .target(name: "BaruchKit", dependencies: ["BaruchCore", "BaruchNotes", "BaruchScreen", "BaruchUI", "BaruchVoices"]),
        .executableTarget(name: "Baruch", dependencies: ["BaruchKit", "BaruchCore", "BaruchUI"]),
        .target(name: "BaruchUI"),
        .testTarget(name: "BaruchUITests", dependencies: ["BaruchUI"]),
        .executableTarget(name: "ui-demo", dependencies: ["BaruchUI"]),
        .target(name: "BaruchNotes"),
        .target(name: "BaruchScreen"),
        .executableTarget(name: "notes-demo", dependencies: ["BaruchNotes", "BaruchKit"]),
        .executableTarget(name: "name-speakers", dependencies: ["BaruchNotes"]),
        .executableTarget(name: "screen-demo", dependencies: ["BaruchScreen"]),
        .executableTarget(name: "tile-check", dependencies: ["BaruchScreen"]),
        .testTarget(name: "BaruchKitTests", dependencies: ["BaruchKit"]),
        .testTarget(name: "BaruchCoreTests", dependencies: ["BaruchCore"]),
        .testTarget(name: "BaruchNotesTests", dependencies: ["BaruchNotes"], exclude: ["Transcripts"]),
        .testTarget(name: "BaruchScreenTests", dependencies: ["BaruchScreen"]),
        .executableTarget(name: "FakeMeeting"),
        .executableTarget(name: "transcribe-file", dependencies: ["BaruchCore"]),
    ]
)

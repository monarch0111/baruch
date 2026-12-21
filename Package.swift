// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Baruch",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Baruch", targets: ["Baruch"]),
        .executable(name: "transcribe-file", targets: ["transcribe-file"]),
    ],
    targets: [
        .target(name: "BaruchCore"),
        .executableTarget(name: "Baruch", dependencies: ["BaruchCore", "BaruchNotes", "BaruchScreen", "BaruchUI"]),
        .target(name: "BaruchUI"),
        .executableTarget(name: "ui-demo", dependencies: ["BaruchUI"]),
        .target(name: "BaruchNotes"),
        .target(name: "BaruchScreen"),
        .executableTarget(name: "notes-demo", dependencies: ["BaruchNotes"]),
        .executableTarget(name: "name-speakers", dependencies: ["BaruchNotes"]),
        .executableTarget(name: "screen-demo", dependencies: ["BaruchScreen"]),
        .testTarget(name: "BaruchTests", dependencies: ["Baruch"]),
        .testTarget(name: "BaruchCoreTests", dependencies: ["BaruchCore"]),
        .testTarget(name: "BaruchNotesTests", dependencies: ["BaruchNotes"], exclude: ["Transcripts"]),
        .testTarget(name: "BaruchScreenTests", dependencies: ["BaruchScreen"]),
        .executableTarget(name: "FakeMeeting"),
        .executableTarget(name: "transcribe-file", dependencies: ["BaruchCore"]),
    ]
)

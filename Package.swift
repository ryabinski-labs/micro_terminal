// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "micro_terminal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MicroTerminal", targets: ["MicroTerminal"]),
    ],
    targets: [
        // Terminal engine: parser, grid, compressed scrollback, trim policy, config. No AppKit.
        .target(name: "TermCore"),
        // CoreText renderer and AppKit windows.
        .target(name: "TermUI", dependencies: ["TermCore"]),
        .executableTarget(name: "MicroTerminal", dependencies: ["TermCore", "TermUI"]),
        // Unit + integration scenarios from tdd/micro-terminal.tdd.yaml.
        .testTarget(name: "TermCoreTests", dependencies: ["TermCore", "TermUI"]),
        // Acceptance scenarios: launch the built app. Run with MICROTERM_ACCEPTANCE=1.
        .testTarget(name: "AcceptanceTests", dependencies: ["TermCore"]),
    ]
)

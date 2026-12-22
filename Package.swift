// swift-tools-version:6.4
import PackageDescription

/// The Xcode 27 template settings: Swift 6, approachable concurrency, imports each file names
/// itself, and everything @MainActor unless it says otherwise. What runs off the main thread
/// says so: the Finder Apple events are isolated to their own queue (`FinderQueue`), and the
/// menu bar glyph is `nonisolated` because AppKit may draw it on any thread. SwiftTerm keeps
/// its own language mode.
let modern: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "FinderTerminal",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "FinderTerminal", targets: ["FinderTerminal"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(
            name: "FinderTerminal",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/FinderTerminal",
            swiftSettings: modern
        ),
        .testTarget(
            name: "FinderTerminalTests",
            dependencies: ["FinderTerminal"],
            path: "Tests/FinderTerminalTests",
            swiftSettings: modern
        ),
    ]
)

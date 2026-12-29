// swift-tools-version: 6.2
import PackageDescription

// Three programs share one core:
//   NetWatch        the SwiftUI app with the dashboard, which ends when its window closes
//   NetWatchAgent   the background part: monitor, history, menu bar and questions, plain AppKit
//   NetWatchHelper  the root helper that allows or blocks connections
//   NetWatchCore    rules, storage, GeoIP, packets and parsing, with no UI, covered by unit tests
//   NetWatchSystem  C wrappers for macOS calls that Swift cannot import
// scripts/build.sh assembles and signs the .app bundle from these binaries.
let package = Package(
    name: "NetWatch",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NetWatch", targets: ["NetWatch"]),
        .executable(name: "NetWatchAgent", targets: ["NetWatchAgent"]),
        .executable(name: "NetWatchHelper", targets: ["NetWatchHelper"]),
    ],
    targets: [
        .target(name: "NetWatchCore"),
        .target(name: "NetWatchSystem"),
        .executableTarget(
            name: "NetWatch",
            dependencies: ["NetWatchCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "NetWatchAgent",
            dependencies: ["NetWatchCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "NetWatchHelper", dependencies: ["NetWatchCore", "NetWatchSystem"]),
        .testTarget(name: "NetWatchCoreTests", dependencies: ["NetWatchCore"]),
    ]
)

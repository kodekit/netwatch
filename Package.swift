// swift-tools-version: 6.2
import PackageDescription

// Three programs share one core:
//   NetWatch           the background app: monitor, history, menu bar and questions, plain AppKit
//   NetWatchDashboard  the SwiftUI window, a process of its own that ends when it closes
//   NetWatchHelper     the root helper that allows or blocks connections
//   NetWatchCore       rules, storage, GeoIP, packets and parsing, with no UI, covered by unit tests
//   NetWatchSystem     C wrappers for macOS calls that Swift cannot import
// scripts/build.sh assembles and signs the .app bundle from these binaries.
let package = Package(
    name: "NetWatch",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NetWatch", targets: ["NetWatch"]),
        .executable(name: "NetWatchDashboard", targets: ["NetWatchDashboard"]),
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
            name: "NetWatchDashboard",
            dependencies: ["NetWatchCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "NetWatchHelper", dependencies: ["NetWatchCore", "NetWatchSystem"]),
        .testTarget(name: "NetWatchCoreTests", dependencies: ["NetWatchCore"]),
    ]
)

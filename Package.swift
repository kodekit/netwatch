// swift-tools-version: 6.2
import PackageDescription

// Three products share one core:
//   NetWatch        the SwiftUI app
//   NetWatchFilter  the Network Extension system extension that allows or blocks flows
//   NetWatchCore    rules, storage, GeoIP and parsing, with no UI, covered by unit tests
// scripts/build.sh assembles and signs the .app bundle from these binaries.
let package = Package(
    name: "NetWatch",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NetWatch", targets: ["NetWatch"]),
        .executable(name: "NetWatchFilter", targets: ["NetWatchFilter"]),
    ],
    targets: [
        .target(name: "NetWatchCore"),
        .executableTarget(
            name: "NetWatch",
            dependencies: ["NetWatchCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "NetWatchFilter", dependencies: ["NetWatchCore"]),
        .testTarget(name: "NetWatchCoreTests", dependencies: ["NetWatchCore"]),
    ]
)

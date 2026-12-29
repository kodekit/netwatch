import AppKit
import NetWatchCore
import os

/// The dashboard is a program of its own, so all of its memory is returned when its window closes.
enum Dashboard {
    private static let log = Logger(subsystem: Identifiers.app, category: "dashboard")

    static func open() {
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: Identifiers.dashboard)
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.dashboard).first {
            running.activate(from: .current)
            return
        }
        let process = Process()
        process.executableURL = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/NetWatch Dashboard.app/Contents/MacOS/NetWatchDashboard")
        // Such as -page Rules.
        process.arguments = Array(CommandLine.arguments.dropFirst())
        do { try process.run() } catch { log.error("Could not open the dashboard: \(error)") }
    }

    static func close() {
        NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.dashboard).forEach { $0.terminate() }
    }
}

import AppKit
import NetWatchCore
import os

/// The dashboard is a program of its own, so all of its memory is returned when its window closes.
enum Dashboard {
    private static let log = Logger(subsystem: Identifiers.app, category: "dashboard")
    private static let app = Bundle.main.bundleURL.appending(path: "Contents/Helpers/NetWatch Dashboard.app")

    private static var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.dashboard).first
    }

    static func open() {
        if running == nil {
            // A child process: Launch Services would have Gatekeeper ask about the dashboard separately.
            let process = Process()
            process.executableURL = app.appending(path: "Contents/MacOS/NetWatchDashboard")
            // Otherwise macOS takes the dashboard for another copy of the agent.
            process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "__CFBundleIdentifier" }
            // Such as -page Rules.
            process.arguments = Array(CommandLine.arguments.dropFirst())
            do { try process.run() } catch { return log.error("Could not open the dashboard: \(error)") }
        }
        Task {
            for _ in 0..<50 where running?.isFinishedLaunching != true { try? await Task.sleep(for: .milliseconds(100)) }
            // Opening a program that already runs brings it to the front. It could not do that by itself.
            guard running != nil else { return log.error("The dashboard did not start") }
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func close() { running?.terminate() }
}

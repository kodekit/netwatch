import AppKit
import NetWatchCore

/// NetWatch.app, which contains the agent at Contents/Helpers/NetWatch Agent.app.
enum AppBundle {
    static let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let resources = url.appending(path: "Contents/Resources")

    /// Shows the dashboard, or brings it to the front.
    static func open() {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    static func close() {
        NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.app).forEach { $0.terminate() }
    }
}

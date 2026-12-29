import Foundation

/// The firewall helper as the agent sees it.
public enum FirewallState: Codable, Equatable, Sendable {
    /// Not installed.
    case off
    case working
    case running
    /// Installed, but by another copy or version of the app.
    case outdated
    case failed(String)

    public var isRunning: Bool { self == .running }
}

/// The three things NetWatch can be doing, as one choice for the user.
public enum OperatingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case monitor, firewall, paused
    public var id: Self { self }

    public var title: String {
        switch self {
        case .monitor: "Monitor Only"
        case .firewall: "Firewall"
        case .paused: "Pause Firewall"
        }
    }

    /// Without a running helper nothing is enforced, whatever the settings say.
    public init(state: FirewallState, preferences: Preferences) {
        if state == .off || preferences.mode == .monitor { self = .monitor } else { self = preferences.isPaused ? .paused : .firewall }
    }
}

/// The one place that turns firewall state into words, shared by the dashboard and the menu bar.
public struct FirewallStatus: Equatable, Sendable {
    public var title: String
    public var detail: String
    public var isEnforcing = false

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    public init(state: FirewallState, preferences: Preferences) {
        switch state {
        case .off: (title, detail) = ("Monitoring only", "Turn on the firewall to block connections")
        case .working: (title, detail) = ("Working…", "Setting up the firewall helper")
        case .outdated: (title, detail) = ("Firewall needs an update", "The helper belongs to another version of NetWatch")
        case .failed(let message): (title, detail) = ("Firewall problem", message)
        case .running where preferences.mode == .monitor: (title, detail) = ("Monitoring only", "Nothing is blocked")
        case .running where preferences.isPaused: (title, detail) = ("Firewall paused", "All connections are allowed")
        case .running:
            (title, detail) = ("Firewall active", "Your rules are enforced")
            isEnforcing = true
        }
    }
}

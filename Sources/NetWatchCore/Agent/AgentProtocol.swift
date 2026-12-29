import Foundation

public enum AgentAddress {
    public static let path = URL.applicationSupportDirectory.appending(path: "NetWatch/agent.socket").path(percentEncoded: false)
}

/// What the dashboard asks of the background agent. Every request gets one `AgentReply`.
public enum AgentRequest: Codable, Sendable {
    /// Settings, rules and firewall state, plus activity of the last `seconds` with a history of `bars`.
    case observe(seconds: TimeInterval, bars: Int)
    case setPreferences(Preferences)
    case setMode(OperatingMode)
    case saveRule(Rule)
    case deleteRule(Rule.ID)
    case removeHelper
    case setOpensAtLogin(Bool)
    case clearHistory
    case events(seconds: TimeInterval)
    case dismissProblem
    /// Stops the agent. The helper keeps enforcing rules.
    case quit
}

public struct AgentReply: Codable, Sendable {
    /// Build of the running agent, which differs from the dashboard's right after an update.
    public var build: String
    public var preferences: Preferences
    public var rules: [Rule]
    public var firewall: FirewallState
    public var opensAtLogin: Bool
    public var problem: String?
    /// Bytes per second by app key.
    public var rates: [String: Rate]
    /// Only for `observe`.
    public var activity: ActivitySnapshot?
    /// Only for `events`.
    public var events: [Connection]?

    public init(build: String, preferences: Preferences, rules: [Rule], firewall: FirewallState, opensAtLogin: Bool,
                problem: String? = nil, rates: [String: Rate] = [:], activity: ActivitySnapshot? = nil, events: [Connection]? = nil) {
        self.build = build
        self.preferences = preferences
        self.rules = rules
        self.firewall = firewall
        self.opensAtLogin = opensAtLogin
        self.problem = problem
        self.rates = rates
        self.activity = activity
        self.events = events
    }
}

/// Bytes per second.
public struct Rate: Codable, Equatable, Sendable {
    public var bytesIn: Double
    public var bytesOut: Double

    public init(bytesIn: Double = 0, bytesOut: Double = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }

    public static func total(_ rates: some Sequence<Rate>) -> Rate {
        rates.reduce(into: Rate()) { $0.bytesIn += $1.bytesIn; $0.bytesOut += $1.bytesOut }
    }
}

/// Connections and totals for one time range.
public struct ActivitySnapshot: Codable, Sendable {
    public var connections: [Connection]
    public var summary: TrafficSummary

    public init(connections: [Connection] = [], summary: TrafficSummary = TrafficSummary()) {
        self.connections = connections
        self.summary = summary
    }
}

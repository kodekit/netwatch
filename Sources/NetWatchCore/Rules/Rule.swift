import Foundation

public enum RuleAction: String, Codable, Sendable, CaseIterable {
    case allow, block
}

/// What a rule matches on the remote side.
public enum Destination: Codable, Hashable, Sendable {
    case any
    case network(CIDR)
    /// Matches the domain and its subdomains. Best effort: macOS supplies a host name only for some flows.
    case domain(String)

    /// Reads what a user typed: empty for any, an address or range, or a domain.
    public init?(userInput: String) {
        let text = userInput.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty || text == "any" {
            self = .any
        } else if let cidr = CIDR(text) {
            self = .network(cidr)
        } else {
            let domain = text.hasPrefix("*.") ? String(text.dropFirst(2)) : text
            let pattern = /[a-z0-9_-]+(\.[a-z0-9_-]+)*\.?/
            // An all-numeric last label is a mistyped address, not a domain.
            guard domain.wholeMatch(of: pattern) != nil,
                  let last = domain.split(separator: ".").last, !last.allSatisfy(\.isNumber) else { return nil }
            self = .domain(domain.hasSuffix(".") ? String(domain.dropLast()) : domain)
        }
    }

    public var label: String {
        switch self {
        case .any: "Any destination"
        case .network(let cidr): cidr.description
        case .domain(let domain): domain
        }
    }

    func matches(address: IPAddress?, host: String?) -> Bool {
        switch self {
        case .any:
            return true
        case .network(let cidr):
            return address.map(cidr.contains) ?? false
        case .domain(let domain):
            guard var host = host?.lowercased() else { return false }
            if host.hasSuffix(".") { host.removeLast() }
            return host == domain || host.hasSuffix("." + domain)
        }
    }
}

public struct Rule: Identifiable, Codable, Hashable, Sendable {
    public enum Lifetime: String, Codable, Sendable, CaseIterable {
        case always, untilQuit
    }

    public var id: UUID
    /// `AppIdentity.key`, or nil to match every app.
    public var appKey: String?
    public var appName: String?
    public var destination: Destination
    public var port: UInt16?
    public var transport: TransportProtocol?
    public var direction: FlowDirection?
    public var action: RuleAction
    public var lifetime: Lifetime
    public var isEnabled: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(), appKey: String? = nil, appName: String? = nil, destination: Destination = .any,
        port: UInt16? = nil, transport: TransportProtocol? = nil, direction: FlowDirection? = nil,
        action: RuleAction, lifetime: Lifetime = .always, isEnabled: Bool = true, createdAt: Date = .now
    ) {
        self.id = id
        self.appKey = appKey
        self.appName = appName
        self.destination = destination
        self.port = port
        self.transport = transport
        self.direction = direction
        self.action = action
        self.lifetime = lifetime
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    /// True for the plain "this app, everything" rule that the app list controls.
    public var isAppWide: Bool {
        appKey != nil && destination == .any && port == nil && transport == nil && direction == nil
    }

    /// Higher wins. Weights give the order: app + destination + port, app + destination,
    /// destination, app + port, app-wide, port only.
    var specificity: Int {
        (destination == .any ? 0 : 8) + (appKey == nil ? 0 : 4) + (port == nil ? 0 : 2)
            + (transport == nil && direction == nil ? 0 : 1)
    }

    func matches(_ flow: FlowDescription) -> Bool {
        isEnabled
            && (appKey == nil || appKey == flow.appKey)
            && (port == nil || port == flow.port)
            && (transport == nil || transport == flow.transport)
            && (direction == nil || direction == flow.direction)
            && destination.matches(address: flow.address, host: flow.host)
    }

    public var summary: String {
        var parts = [appName ?? "Any app", destination.label]
        if let port { parts.append("port \(port)") }
        if let transport { parts.append(transport.label) }
        if let direction { parts.append(direction.rawValue) }
        return parts.joined(separator: ", ")
    }
}

extension [Rule] {
    public func appRule(for key: String) -> Rule? { first { $0.isAppWide && $0.appKey == key } }

    /// The app's own rule with a new action, or a new rule.
    public func appRule(for app: AppIdentity, action: RuleAction, lifetime: Rule.Lifetime) -> Rule {
        var rule = appRule(for: app.key) ?? Rule(appKey: app.key, appName: app.name, action: action)
        rule.action = action
        rule.lifetime = lifetime
        rule.isEnabled = true
        return rule
    }
}

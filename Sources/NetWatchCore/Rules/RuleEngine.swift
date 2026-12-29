import Foundation

/// The facts a rule can match on.
public struct FlowDescription: Hashable, Sendable {
    public var appKey: String
    public var isAppleSigned: Bool
    public var address: IPAddress?
    public var host: String?
    public var port: UInt16
    public var transport: TransportProtocol
    public var direction: FlowDirection

    public init(appKey: String, isAppleSigned: Bool = false, address: IPAddress?, host: String? = nil,
                port: UInt16, transport: TransportProtocol, direction: FlowDirection) {
        self.appKey = appKey
        self.isAppleSigned = isAppleSigned
        self.address = address
        self.host = host
        self.port = port
        self.transport = transport
        self.direction = direction
    }
}

/// Everything the firewall helper needs to decide on its own, sent to it as one snapshot.
public struct FirewallPolicy: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Record traffic, never block.
        case monitor
        /// Enforce rules.
        case firewall
    }

    /// What happens to connections that no rule covers.
    public enum DefaultAction: String, Codable, Sendable, CaseIterable {
        case allow, ask, block
    }

    public var mode: Mode
    public var isPaused: Bool
    public var defaultAction: DefaultAction
    /// Lets Apple-signed software connect when no rule covers it, so that a new
    /// installation cannot cut off DNS, software update or sign-in.
    public var allowsAppleSoftware: Bool
    public var rules: [Rule]

    /// Whether connections have to be checked at all. If not, the helper does not have to run.
    public var isEnforced: Bool { mode == .firewall && !isPaused }

    public init(mode: Mode = .monitor, isPaused: Bool = false, defaultAction: DefaultAction = .allow,
                allowsAppleSoftware: Bool = true, rules: [Rule] = []) {
        self.mode = mode
        self.isPaused = isPaused
        self.defaultAction = defaultAction
        self.allowsAppleSoftware = allowsAppleSoftware
        self.rules = rules
    }
}

public struct Evaluation: Equatable, Sendable {
    public enum Verdict: Sendable { case allow, block, ask }

    public var verdict: Verdict
    /// Shown to the user as the explanation for the decision.
    public var reason: String
    public var ruleID: UUID?

    public init(verdict: Verdict, reason: String, ruleID: UUID? = nil) {
        self.verdict = verdict
        self.reason = reason
        self.ruleID = ruleID
    }
}

/// Matches flows against a policy. Immutable, so it can be swapped atomically and read from any thread.
public struct RuleEngine: Sendable {
    public let policy: FirewallPolicy
    private let rulesByApp: [String: [Rule]]
    private let sharedRules: [Rule]

    public init(policy: FirewallPolicy) {
        self.policy = policy
        let ordered = policy.rules.filter(\.isEnabled).sorted(by: Self.precedes)
        rulesByApp = Dictionary(grouping: ordered.filter { $0.appKey != nil }) { $0.appKey! }
        sharedRules = ordered.filter { $0.appKey == nil }
    }

    public func evaluate(_ flow: FlowDescription) -> Evaluation {
        if policy.isPaused { return Evaluation(verdict: .allow, reason: "Firewall paused") }
        if flow.address?.isLoopback == true { return Evaluation(verdict: .allow, reason: "This Mac (loopback)") }
        if policy.mode == .monitor { return Evaluation(verdict: .allow, reason: "Monitor mode") }

        if let rule = winningRule(for: flow) {
            return Evaluation(verdict: rule.action == .allow ? .allow : .block,
                              reason: "Rule: \(rule.summary)", ruleID: rule.id)
        }
        if policy.allowsAppleSoftware && flow.isAppleSigned {
            return Evaluation(verdict: .allow, reason: "Default: Apple software")
        }
        switch policy.defaultAction {
        case .ask: return Evaluation(verdict: .ask, reason: "Default: ask")
        case .allow: return Evaluation(verdict: .allow, reason: "Default: allow")
        case .block: return Evaluation(verdict: .block, reason: "Default: block")
        }
    }

    public func winningRule(for flow: FlowDescription) -> Rule? {
        let own = rulesByApp[flow.appKey]?.first { $0.matches(flow) }
        let shared = sharedRules.first { $0.matches(flow) }
        guard let own, let shared else { return own ?? shared }
        return Self.precedes(own, shared) ? own : shared
    }

    /// Most specific first; Block wins a tie; then the older rule, so the result never depends on input order.
    private static func precedes(_ a: Rule, _ b: Rule) -> Bool {
        if a.specificity != b.specificity { return a.specificity > b.specificity }
        if a.action != b.action { return a.action == .block }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}

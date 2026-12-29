import Foundation

/// XPC contract between the app and the filter extension. Payloads are JSON so both sides can evolve.
@objc public protocol FilterService: Sendable {
    /// Registers the calling app for live reports and returns the policy in force (`FirewallPolicy`).
    func attach(reply: @escaping @Sendable (Data?) -> Void)
    /// Replaces the policy and saves it, so it also applies while the app is closed.
    func setPolicy(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void)
    /// Answers a flow that is waiting for the user.
    func resolve(flowID: String, allow: Bool)
}

/// Implemented by the app.
@objc public protocol FilterClient: Sendable {
    /// `[Connection]`: new, updated and closed flows since the last report.
    func report(_ connections: Data)
    /// `Connection`: a flow held until the user decides or the hold time runs out.
    func ask(_ connection: Data)
}

public enum FilterIdentifiers {
    public static let app = "io.github.kodekit.netwatch"
    public static let filterExtension = "io.github.kodekit.netwatch.filter"

    /// Mach service of the extension, taken from its own Info.plist so the two can never disagree.
    public static func machServiceName(in bundle: Bundle) -> String? {
        let settings = bundle.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any]
        return settings?["NEMachServiceName"] as? String
    }

    /// Requirement the XPC peer must meet: our identifier and, when `team` is set, our Developer ID team.
    public static func requirement(identifier: String, team: String?) -> String {
        let base = "identifier \"\(identifier)\""
        guard let team, !team.isEmpty else { return base }
        return base + " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}

/// How long a flow may be held while the user decides.
public enum HoldTime {
    /// The system drops a paused UDP flow after 10 seconds (NEFilterNewFlowVerdict.h), so answer just before.
    public static let udp: TimeInterval = 9
    /// TCP can be held indefinitely; most apps give up after about a minute.
    public static let tcp: TimeInterval = 45

    public static func seconds(for transport: TransportProtocol) -> TimeInterval {
        transport == .udp ? udp : tcp
    }
}

import Foundation

/// XPC contract between the app and the firewall helper. Payloads are JSON so both sides can evolve.
@objc public protocol HelperService: Sendable {
    /// Registers the calling app for live reports and replaces the policy (`FirewallPolicy`).
    /// It applies until the app disconnects. Then nothing is blocked and the helper ends.
    func attach(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void)
    func setPolicy(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void)
    /// Answers a connection that is waiting for the user.
    func resolve(connectionID: String, allow: Bool)
}

/// Implemented by the app.
@objc public protocol HelperClient: Sendable {
    /// `[Connection]`: decisions since the last report. Traffic volumes come from the monitor.
    func report(_ connections: Data)
    /// `Connection`: held until the user decides or the hold time runs out.
    func ask(_ connection: Data)
    /// Why rules are not being enforced, or nil once they are again.
    func problem(_ message: String?)
}

public enum Identifiers {
    public static let app = "io.github.kodekit.netwatch"
    public static let agent = "io.github.kodekit.netwatch.agent"
    /// Also the launchd label, the Mach service and the installed file name; see Resources/helper.sh.
    public static let helper = "io.github.kodekit.netwatch.helper"
}

/// How long a connection may be held while the user decides.
public enum HoldTime {
    /// Apps using UDP give up sooner than macOS does for TCP, which retries for 75 seconds.
    public static let udp: TimeInterval = 30
    public static let tcp: TimeInterval = 45

    public static func seconds(for transport: TransportProtocol) -> TimeInterval {
        transport == .udp ? udp : tcp
    }
}

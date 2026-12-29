import Foundation

/// One existing connection that must end because a rule now blocks it.
public struct ConnectionTuple: Hashable, Sendable {
    public var transport: TransportProtocol
    public var local: IPAddress
    public var localPort: UInt16
    public var remote: IPAddress
    public var remotePort: UInt16

    public init(transport: TransportProtocol, local: IPAddress, localPort: UInt16, remote: IPAddress, remotePort: UInt16) {
        self.transport = transport
        self.local = local
        self.localPort = localPort
        self.remote = remote
        self.remotePort = remotePort
    }
}

/// Rules for macOS's packet filter, pf(4), that send the first packet of each connection to the helper's tunnel.
///
/// TCP needs no state: only the opening packet (SYN without ACK) is redirected, so everything after it takes
/// the normal path at full speed. UDP has no opening packet, so releasing one creates a state that later packets match.
///
/// Released packets must be told apart from new ones:
/// - TCP carries a flag combination that no system sends, see `Packet.releaseSegment`.
/// - UDP over IPv4 carries `mark`.
/// - pf reads no such mark from IPv6, so UDP over IPv6 gets a rule of its own in `openings`.
public enum PacketFilterRules {
    /// macOS's own /etc/pf.conf evaluates every anchor under com.apple, so no system file has to change.
    public static let anchor = "com.apple/netwatch"
    /// Rules for single connections. Separate, so that adding one does not reload the others.
    public static let openings = "\(anchor)/openings"
    /// Type of service on released UDP packets: class selector 4 (RFC 2474), which almost nothing uses.
    /// pf compares these bit by bit, so the mark is a single bit and packets with any other bit are redirected first.
    public static let mark: UInt8 = 0x80
    public static let tunnelAddress = "10.255.77.1"
    public static let peerIPv4 = "10.255.77.2"
    static let peerIPv6 = "fd4e:7761::2"

    public static func text(tunnel: String, ending: Set<ConnectionTuple> = []) -> String {
        let mark = "0x" + String(self.mark, radix: 16), otherBits = "0x" + String(~self.mark, radix: 16)
        let redirect = "quick route-to (\(tunnel) \(peerIPv4)) inet", redirect6 = "quick route-to (\(tunnel) \(peerIPv6)) inet6"
        var lines = [
            "pass quick on lo0 all no state",
            "pass quick on \(tunnel) all no state",
        ]
        lines += ending.map { "block return out quick \(match($0))" }.sorted()
        lines += [
            // Everything after the opening packets of a TCP connection, first because it is nearly all traffic.
            "pass quick proto tcp all flags /S no state",
            // Local discovery and address assignment.
            "pass quick inet proto udp from any to { 224.0.0.0/4, 255.255.255.255 } no state",
            "pass out quick inet proto udp from any port 68 to any port 67 no state",
            "pass quick inet6 from any to { fe80::/10, ff00::/8 } no state",
            "anchor \"openings\"",
            // Released by the helper. Apps may set a type of service of their own.
            "pass out quick proto tcp all flags SE/SAEW no state",
            "pass out \(redirect) proto udp all tos \(otherBits) no state",
            "pass out quick inet proto udp all tos \(mark) keep state",
        ]
        for redirect in [redirect, redirect6] {
            lines += [
                "pass out \(redirect) proto tcp all flags S/SA no state",
                "pass out \(redirect) proto udp all no state",
                "pass in \(redirect) proto tcp all flags S/SA no state",
            ]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Lets one connection through that the helper cannot release by itself.
    public static func opening(_ tuple: ConnectionTuple, isIncoming: Bool) -> String {
        let state = tuple.transport == .udp ? "keep state" : "flags S/SA no state"
        guard isIncoming else { return "pass out quick \(match(tuple)) \(state)" }
        let reversed = ConnectionTuple(transport: tuple.transport, local: tuple.remote, localPort: tuple.remotePort,
                                       remote: tuple.local, remotePort: tuple.localPort)
        return "pass in quick \(match(reversed)) \(state)"
    }

    private static func match(_ tuple: ConnectionTuple) -> String {
        "proto \(tuple.transport.rawValue) from \(tuple.local) port \(tuple.localPort) to \(tuple.remote) port \(tuple.remotePort)"
    }
}

import Foundation

/// The app responsible for a connection.
///
/// `key` is what rules match on. It is derived from the code signature, so a different program
/// cannot inherit a rule by reusing a name or bundle identifier:
///   `apple/<signing id>`, `<team id>/<signing id>`, `path:<executable>` when unsigned,
///   or `unverified:<process name>` when its file is gone.
public struct AppIdentity: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    public var path: String
    public var bundleID: String?
    /// Apple-signed background service, as opposed to an app the user opens.
    public var isSystemService: Bool

    public init(key: String, name: String, path: String, bundleID: String? = nil, isSystemService: Bool = false) {
        self.key = key
        self.name = name
        self.path = path
        self.bundleID = bundleID
        self.isSystemService = isSystemService
    }

    /// The macOS kernel, or a process that ended before it could be identified.
    public static let unknown = AppIdentity(key: "unknown", name: "Unidentified program", path: "")

    public var isAppleSigned: Bool { key.hasPrefix("apple/") }
}

public enum TransportProtocol: String, Codable, Sendable, CaseIterable {
    case tcp, udp

    public var label: String { rawValue.uppercased() }
}

public enum FlowDirection: String, Codable, Sendable, CaseIterable {
    case outgoing, incoming
}

public enum Decision: String, Codable, Sendable, CaseIterable {
    case allowed
    case blocked
    /// Waiting for the user, or seen without the firewall having ruled on it.
    case unconfirmed
}

/// One network flow, as reported by the monitor or by the firewall helper.
public struct Connection: Identifiable, Codable, Hashable, Sendable {
    /// From `Connection.id(pid:…)`, so that the monitor and the helper agree on which connection they mean.
    public var id: String
    public var app: AppIdentity
    public var pid: Int32
    public var transport: TransportProtocol
    public var direction: FlowDirection
    public var localPort: UInt16
    public var remoteAddress: IPAddress?
    public var remoteHost: String?
    public var remotePort: UInt16
    public var decision: Decision
    public var reason: String
    public var firstSeen: Date
    public var lastSeen: Date
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var isOpen: Bool

    public init(
        id: String, app: AppIdentity, pid: Int32, transport: TransportProtocol, direction: FlowDirection,
        localPort: UInt16 = 0, remoteAddress: IPAddress?, remoteHost: String? = nil, remotePort: UInt16,
        decision: Decision = .unconfirmed, reason: String = "", firstSeen: Date, lastSeen: Date? = nil,
        bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, isOpen: Bool = true
    ) {
        self.id = id
        self.app = app
        self.pid = pid
        self.transport = transport
        self.direction = direction
        self.localPort = localPort
        self.remoteAddress = remoteAddress
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.decision = decision
        self.reason = reason
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.isOpen = isOpen
    }

    public static func id(pid: Int32, transport: TransportProtocol, localPort: UInt16, remote: IPAddress, remotePort: UInt16) -> String {
        "\(pid)/\(transport.rawValue)/\(localPort)/\(remote)/\(remotePort)"
    }

    /// Host name when known, otherwise the address.
    public var destination: String {
        remoteHost ?? remoteAddress?.description ?? "Unknown"
    }

    public var flow: FlowDescription {
        FlowDescription(appKey: app.key, isAppleSigned: app.isAppleSigned, address: remoteAddress,
                        host: remoteHost, port: remotePort, transport: transport, direction: direction)
    }
}

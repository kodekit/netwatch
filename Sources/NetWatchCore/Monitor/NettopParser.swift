import Foundation

/// One socket line from `nettop`.
public struct SocketSample: Hashable, Sendable {
    public var pid: Int32
    public var processName: String
    public var transport: TransportProtocol
    public var direction: FlowDirection
    public var localPort: UInt16
    public var remoteAddress: IPAddress
    public var remotePort: UInt16
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public var id: String {
        Connection.id(pid: pid, transport: transport, localPort: localPort, remote: remoteAddress, remotePort: remotePort)
    }
}

/// Reads the CSV from `nettop -L 1 -x -n -J interface,state,bytes_in,bytes_out`.
///
/// After a header there is a line per process (`name.pid,,,in,out,`), each followed by a line
/// per socket (`tcp4 local<->remote,interface,state,in,out,`). See nettop(1).
public enum NettopParser {
    /// interface, state, bytes in, bytes out, and the empty field after the final comma.
    private static let trailingColumns = 5

    /// Sockets that have a remote end. Listening sockets are used only to work out direction.
    public static func parse(_ text: String) -> [SocketSample] {
        var process: (name: String, pid: Int32)?
        var sockets: [SocketSample] = []
        var listening: Set<String> = []

        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > trailingColumns, !fields[0].isEmpty else { continue }
            guard fields[0].contains("<->") else {
                // A process name may itself contain commas, so count columns from the end.
                process = parseProcess(fields.dropLast(trailingColumns).joined(separator: ","))
                continue
            }
            guard let process, let socket = parseSocket(fields) else { continue }
            if fields[2] == "Listen" { listening.insert("\(process.pid)/\(socket.localPort)") }
            guard let address = socket.remote.address, let port = socket.remote.port else { continue }
            sockets.append(SocketSample(
                pid: process.pid, processName: process.name, transport: socket.transport, direction: .outgoing,
                localPort: socket.localPort, remoteAddress: address, remotePort: port,
                bytesIn: UInt64(fields[3]) ?? 0, bytesOut: UInt64(fields[4]) ?? 0))
        }

        // A connection on a port the same process listens on was opened by the other side.
        for index in sockets.indices where listening.contains("\(sockets[index].pid)/\(sockets[index].localPort)") {
            sockets[index].direction = .incoming
        }
        return sockets
    }

    private typealias Endpoint = (address: IPAddress?, port: UInt16?)

    private static func parseSocket(_ fields: [Substring]) -> (transport: TransportProtocol, localPort: UInt16, remote: Endpoint)? {
        let head = fields[0].split(separator: " ", maxSplits: 1)
        guard head.count == 2, let separator = head[1].range(of: "<->") else { return nil }
        let kind = head[0]
        let transport: TransportProtocol
        if kind.hasPrefix("tcp") {
            transport = .tcp
        } else if kind.hasPrefix("udp") || kind.hasPrefix("quic") {
            transport = .udp
        } else {
            return nil
        }
        let isIPv4 = kind.hasSuffix("4")
        guard let localPort = parseEndpoint(head[1][..<separator.lowerBound], isIPv4: isIPv4).port else { return nil }
        return (transport, localPort, parseEndpoint(head[1][separator.upperBound...], isIPv4: isIPv4))
    }

    private static func parseProcess(_ text: String) -> (name: String, pid: Int32)? {
        guard let dot = text.lastIndex(of: "."), let pid = Int32(text[text.index(after: dot)...]) else { return nil }
        return (String(text[..<dot]), pid)
    }

    /// IPv4 separates the port with a colon, IPv6 with a dot.
    private static func parseEndpoint(_ text: Substring, isIPv4: Bool) -> Endpoint {
        guard let split = text.lastIndex(of: isIPv4 ? ":" : ".") else { return (nil, nil) }
        return (IPAddress(String(text[..<split])), UInt16(text[text.index(after: split)...]))
    }
}

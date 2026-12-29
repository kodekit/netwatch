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
        "\(pid)/\(transport.rawValue)/\(localPort)/\(remoteAddress)/\(remotePort)"
    }
}

/// Turns the CSV from `nettop -L 0 -x -n -J interface,state,bytes_in,bytes_out` into samples.
///
/// Each sample starts with a header line, followed by a process line (`name.pid,,,in,out,`)
/// and one line per socket (`tcp4 local<->remote,interface,state,in,out,`). See nettop(1).
public struct NettopParser: Sendable {
    /// interface, state, bytes in, bytes out, and the empty field after the final comma.
    private static let trailingColumns = 5

    private var pending = ""
    private var process: (name: String, pid: Int32)?
    private var sockets: [SocketSample] = []
    private var listening: Set<String> = []
    private var hasHeader = false

    public init() {}

    /// Feeds raw output; returns every sample completed by it.
    public mutating func consume(_ text: String) -> [[SocketSample]] {
        pending += text
        var completed: [[SocketSample]] = []
        // A pty ends lines with \r\n, which Swift treats as a single newline character.
        while let end = pending.firstIndex(where: \.isNewline) {
            let line = String(pending[..<end])
            pending.removeSubrange(...end)
            if let sample = consume(line: line) { completed.append(sample) }
        }
        return completed
    }

    private mutating func consume(line: String) -> [SocketSample]? {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard fields.count > Self.trailingColumns else { return nil }
        if fields[0].isEmpty, fields[1] == "interface" { return startSample() }
        if let socket = parseSocket(fields) {
            sockets.append(socket)
        } else if !fields[0].contains("<->") {
            // A process name may itself contain commas, so count columns from the end.
            process = Self.parseProcess(fields.dropLast(Self.trailingColumns).joined(separator: ","))
        }
        return nil
    }

    private mutating func startSample() -> [SocketSample]? {
        defer {
            sockets.removeAll(keepingCapacity: true)
            listening.removeAll(keepingCapacity: true)
            process = nil
            hasHeader = true
        }
        guard hasHeader else { return nil }
        return sockets.map { socket in
            var socket = socket
            // A connection on a port the same process listens on was opened by the other side.
            if listening.contains("\(socket.pid)/\(socket.localPort)") { socket.direction = .incoming }
            return socket
        }
    }

    private mutating func parseSocket(_ fields: [String]) -> SocketSample? {
        let head = fields[0].split(separator: " ", maxSplits: 1)
        guard let process, head.count == 2, let separator = head[1].range(of: "<->") else { return nil }
        let kind = head[0]
        let transport: TransportProtocol
        if kind.hasPrefix("tcp") { transport = .tcp }
        else if kind.hasPrefix("udp") || kind.hasPrefix("quic") { transport = .udp }
        else { return nil }

        let isIPv4 = kind.hasSuffix("4")
        let local = Self.parseEndpoint(head[1][..<separator.lowerBound], isIPv4: isIPv4)
        let remote = Self.parseEndpoint(head[1][separator.upperBound...], isIPv4: isIPv4)
        guard let localPort = local.port else { return nil }
        if fields[2] == "Listen" { listening.insert("\(process.pid)/\(localPort)") }
        guard let address = remote.address, let remotePort = remote.port else { return nil }
        return SocketSample(
            pid: process.pid, processName: process.name, transport: transport, direction: .outgoing,
            localPort: localPort, remoteAddress: address, remotePort: remotePort,
            bytesIn: UInt64(fields[3]) ?? 0, bytesOut: UInt64(fields[4]) ?? 0)
    }

    private static func parseProcess(_ text: String) -> (String, Int32)? {
        guard let dot = text.lastIndex(of: "."), let pid = Int32(text[text.index(after: dot)...]) else { return nil }
        return (String(text[..<dot]), pid)
    }

    /// IPv4 separates the port with a colon, IPv6 with a dot.
    private static func parseEndpoint(_ text: Substring, isIPv4: Bool) -> (address: IPAddress?, port: UInt16?) {
        guard let split = text.lastIndex(of: isIPv4 ? ":" : ".") else { return (nil, nil) }
        return (IPAddress(String(text[..<split])), UInt16(text[text.index(after: split)...]))
    }
}

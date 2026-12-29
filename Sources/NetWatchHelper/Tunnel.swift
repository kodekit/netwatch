import Foundation
import NetWatchCore
import NetWatchSystem

struct SystemError: Error, CustomStringConvertible {
    let action: String
    let code: Int32
    init(_ action: String) { self.action = action; code = errno }
    var description: String { "\(action): \(String(cString: strerror(code)))" }
}

/// A private network interface. The packet filter sends the first packet of each connection here instead of
/// to the network, and the packet stays here until the firewall has decided.
final class Tunnel: Sendable {
    let name: String
    private let descriptor: Int32

    init() throws {
        var buffer = [CChar](repeating: 0, count: 32)
        descriptor = nw_open_tunnel(&buffer)
        guard descriptor >= 0 else { throw SystemError("Could not create a tunnel") }
        name = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        try Command.run("/sbin/ifconfig", [name, "inet", PacketFilterRules.tunnelAddress, PacketFilterRules.peerIPv4, "mtu", "1500", "up"])
        // The interface carries IPv6 only once it has an IPv6 address. A link-local one does not make macOS think it has IPv6 internet.
        try Command.run("/sbin/ifconfig", [name, "inet6", "fe80::4e57%\(name)", "prefixlen", "64"])
    }

    /// Delivers packets on a thread of its own.
    func read(_ handler: @escaping @Sendable (Packet) -> Void) {
        let thread = Thread { [descriptor] in
            var buffer = [UInt8](repeating: 0, count: 65_540)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0 && errno != EINTR { return }
                // Each packet starts with its address family in four bytes.
                if count > 4, let packet = Packet(buffer[4..<count]) { handler(packet) }
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Lets a connection that is leaving this Mac go out to the network.
    func release(_ packet: Packet) {
        if packet.isIPv4 {
            let raw = packet.rawIPv4(mark: PacketFilterRules.mark)
            nw_send_ipv4(raw, Int32(raw.count))
        } else {
            let addresses = packet.addressBytes, segment = packet.releaseSegment
            nw_send_ipv6(Array(addresses[..<16]), Array(addresses[16...]), packet.transport == .tcp ? IPPROTO_TCP : IPPROTO_UDP,
                         segment, Int32(segment.count))
        }
    }

    /// Tells the app that its connection was refused.
    func refuse(_ packet: Packet) {
        guard !packet.isIPv4 else { return deliver(packet.refusal()) }
        let own = Array(packet.addressBytes[..<16]), message = packet.refusalIPv6
        nw_send_ipv6(own, own, IPPROTO_ICMPV6, message, Int32(message.count))
    }

    /// Hands an IPv4 packet to this Mac as if it had just arrived.
    func deliver(_ packet: [UInt8]) {
        let framed = [0, 0, 0, UInt8(AF_INET)] + packet
        _ = framed.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    }
}

enum Command {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs a system tool and returns everything it printed.
    @discardableResult
    static func run(_ path: String, _ arguments: [String], input: String? = nil) throws -> String {
        let process = Process(), output = Pipe(), source = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = source
        try process.run()
        if let input { try source.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try source.fileHandleForWriting.close()
        let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "\(path) failed: \(text.suffix(300))")
        }
        return text
    }
}

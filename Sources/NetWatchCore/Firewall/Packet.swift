import Foundation

/// A TCP or UDP packet over IPv4 or IPv6: the first packet of a connection the firewall is deciding about.
/// Builds the packets needed to release or refuse it. Formats: RFC 791, 8200, 9293, 768, 792 and 4443.
public struct Packet: Equatable, Sendable {
    public let bytes: [UInt8]
    public let transport: TransportProtocol
    public let source: IPAddress
    public let destination: IPAddress
    public let sourcePort: UInt16
    public let destinationPort: UInt16
    private let headerLength: Int

    public var isIPv4: Bool { bytes[0] >> 4 == 4 }

    public init?(_ data: some Collection<UInt8>) {
        var bytes = Array(data)
        guard let first = bytes.first else { return nil }
        let length: Int, header: Int, protocolNumber: UInt8, addresses: Range<Int>
        switch first >> 4 {
        case 4 where bytes.count >= 20:
            header = Int(first & 0x0f) * 4
            length = Int(bytes[2]) << 8 | Int(bytes[3])
            protocolNumber = bytes[9]
            addresses = 12..<20
            // Later fragments have no ports.
            guard header >= 20, bytes[6] & 0x1f == 0, bytes[7] == 0 else { return nil }
        case 6 where bytes.count >= 40:
            header = 40
            length = 40 + (Int(bytes[4]) << 8 | Int(bytes[5]))
            protocolNumber = bytes[6]
            addresses = 8..<40
        default:
            return nil
        }
        switch protocolNumber {
        case 6: transport = .tcp
        case 17: transport = .udp
        default: return nil
        }
        guard length <= bytes.count, length >= header + (transport == .tcp ? 20 : 8) else { return nil }
        bytes.removeSubrange(length...)
        let half = addresses.count / 2
        guard let source = IPAddress(bytes: Array(bytes[addresses].prefix(half))),
              let destination = IPAddress(bytes: Array(bytes[addresses].suffix(half))) else { return nil }
        self.source = source
        self.destination = destination
        sourcePort = UInt16(bytes[header]) << 8 | UInt16(bytes[header + 1])
        destinationPort = UInt16(bytes[header + 2]) << 8 | UInt16(bytes[header + 3])
        headerLength = header
        self.bytes = bytes
    }

    // MARK: - Release

    /// The TCP or UDP part with a full checksum. macOS may leave it to the network card, which never sees this packet.
    public var segment: [UInt8] {
        var segment = Array(bytes[headerLength...])
        let offset = transport == .tcp ? 16 : 6
        segment[offset] = 0
        segment[offset + 1] = 0
        var sum = Self.checksum(segment, protocolNumber: transport == .tcp ? 6 : 17, addresses: addressBytes)
        // In UDP, zero means "no checksum".
        if transport == .udp && sum == 0 { sum = 0xffff }
        segment[offset] = UInt8(sum >> 8)
        segment[offset + 1] = UInt8(sum & 0xff)
        return segment
    }

    /// An IPv4 packet for a raw socket, with `mark` as its type of service.
    /// Darwin wants the length and fragment fields in host byte order and writes the header checksum itself.
    public func rawIPv4(mark: UInt8) -> [UInt8] {
        var packet = bytes[..<headerLength] + segment
        packet[1] = mark
        packet.swapAt(2, 3)
        packet.swapAt(6, 7)
        packet[10] = 0
        packet[11] = 0
        return Array(packet)
    }

    // MARK: - Refuse

    /// The answer a closed port would give: TCP reset, or ICMP "port unreachable" for UDP.
    /// The app fails at once and can say so, instead of waiting for a timeout.
    public func refusal() -> [UInt8] {
        let half = addressBytes.count / 2
        let reversed = Array(addressBytes[half...]) + Array(addressBytes[..<half])
        switch transport {
        case .tcp:
            let header = bytes[headerLength...]
            let base = headerLength
            let sequence = header[(base + 4)..<(base + 8)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let data = max(0, header.count - Int(header[base + 12] >> 4) * 4)
            let acknowledged = sequence &+ 1 &+ UInt32(data)
            var reset = [UInt8](repeating: 0, count: 20)
            reset.replaceSubrange(0..<2, with: header[(base + 2)..<(base + 4)])
            reset.replaceSubrange(2..<4, with: header[base..<(base + 2)])
            reset.replaceSubrange(8..<12, with: (0..<4).map { UInt8(truncatingIfNeeded: acknowledged >> (24 - 8 * $0)) })
            reset[12] = 5 << 4
            reset[13] = 0x14 // RST, ACK
            return Self.finish(reset, checksumAt: 16, protocolNumber: 6, addresses: reversed)
        case .udp where isIPv4:
            let message: [UInt8] = [3, 3, 0, 0, 0, 0, 0, 0] + Array(bytes.prefix(headerLength + 8))
            return Self.finish(message, checksumAt: 2, protocolNumber: 1, addresses: reversed)
        case .udp:
            // The whole reply must fit in the minimum IPv6 packet of 1280 bytes.
            let message: [UInt8] = [1, 4, 0, 0, 0, 0, 0, 0] + Array(bytes.prefix(1_232))
            return Self.finish(message, checksumAt: 2, protocolNumber: 58, addresses: reversed)
        }
    }

    /// Source address, then destination address, as they appear in the packet.
    public var addressBytes: [UInt8] { Array(isIPv4 ? bytes[12..<20] : bytes[8..<40]) }

    /// Adds the checksum and an IP header.
    private static func finish(_ body: [UInt8], checksumAt offset: Int, protocolNumber: UInt8, addresses: [UInt8]) -> [UInt8] {
        var body = body
        // ICMP for IPv4 is the only one without a pseudo header.
        let sum = protocolNumber == 1 ? fold(add(body)) : checksum(body, protocolNumber: protocolNumber, addresses: addresses)
        body[offset] = UInt8(sum >> 8)
        body[offset + 1] = UInt8(sum & 0xff)
        guard addresses.count == 8 else {
            return [0x60, 0, 0, 0, UInt8(body.count >> 8), UInt8(body.count & 0xff), protocolNumber, 64] + addresses + body
        }
        let length = 20 + body.count
        var header: [UInt8] = [0x45, 0, UInt8(length >> 8), UInt8(length & 0xff), 0, 0, 0, 0, 64, protocolNumber, 0, 0] + addresses
        let headerSum = fold(add(header))
        header[10] = UInt8(headerSum >> 8)
        header[11] = UInt8(headerSum & 0xff)
        return header + body
    }

    // MARK: - Internet checksum (RFC 1071)

    static func checksum(_ body: [UInt8], protocolNumber: UInt8, addresses: [UInt8]) -> UInt16 {
        fold(add(body, to: add(addresses, to: UInt32(protocolNumber) + UInt32(body.count))))
    }

    private static func add(_ bytes: [UInt8], to start: UInt32 = 0) -> UInt32 {
        var sum = start
        for index in stride(from: 0, to: bytes.count - 1, by: 2) { sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1]) }
        if bytes.count % 2 == 1 { sum += UInt32(bytes[bytes.count - 1]) << 8 }
        return sum
    }

    private static func fold(_ sum: UInt32) -> UInt16 {
        var sum = sum
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        return ~UInt16(sum)
    }
}

import Foundation
import Testing
@testable import NetWatchCore

@Suite struct PacketTests {
    /// SYN from 192.168.1.5:50000 to 1.1.1.1:443, sequence 0x01020304, checksum left empty as with hardware offload.
    private static let synIPv4: [UInt8] = [
        0x45, 0, 0, 40, 0, 1, 0x40, 0, 64, 6, 0, 0, 192, 168, 1, 5, 1, 1, 1, 1,
        0xc3, 0x50, 0x01, 0xbb, 1, 2, 3, 4, 0, 0, 0, 0, 0x50, 0x02, 0xff, 0xff, 0, 0, 0, 0,
    ]
    /// Three bytes of UDP from [2001:db8::5]:50000 to [2001:db8::9]:53.
    private static let udpIPv6: [UInt8] = [0x60, 0, 0, 0, 0, 11, 17, 64]
        + [0x20, 1, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5] + [0x20, 1, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9]
        + [0xc3, 0x50, 0, 53, 0, 11, 0, 0, 7, 8, 9]

    @Test func readsBothFamilies() throws {
        let tcp = try #require(Packet(Self.synIPv4 + [0, 0])) // trailing padding is ignored
        #expect(tcp.transport == .tcp && tcp.isIPv4 && tcp.bytes.count == 40)
        #expect(tcp.source.description == "192.168.1.5" && tcp.sourcePort == 50_000)
        #expect(tcp.destination.description == "1.1.1.1" && tcp.destinationPort == 443)
        let udp = try #require(Packet(Self.udpIPv6))
        #expect(udp.transport == .udp && !udp.isIPv4)
        #expect(udp.destination.description == "2001:db8::9" && udp.destinationPort == 53)
    }

    @Test func rejectsWhatItCannotJudge() {
        var icmp = Self.synIPv4; icmp[9] = 1
        var fragment = Self.synIPv4; fragment[7] = 9
        #expect(Packet(icmp) == nil && Packet(fragment) == nil)
        #expect(Packet([UInt8]()) == nil && Packet([0x45]) == nil && Packet(Self.synIPv4.prefix(30)) == nil)
    }

    @Test func fillsInChecksums() throws {
        for bytes in [Self.synIPv4, Self.udpIPv6] {
            let packet = try #require(Packet(bytes))
            // A correct checksum makes the whole sum zero.
            #expect(Packet.checksum(packet.segment, protocolNumber: packet.transport == .tcp ? 6 : 17, addresses: packet.addressBytes) == 0)
        }
    }

    @Test func marksReleasedPacketsInHostByteOrder() throws {
        var udp = Self.synIPv4; udp[9] = 17; udp[24] = 0; udp[25] = 20
        let raw = try #require(Packet(udp)).rawIPv4(mark: 0x80)
        #expect(raw[1] == 0x80 && Array(raw[2..<4]) == [40, 0] && Array(raw[6..<8]) == [0, 0x40])
    }

    /// Whatever the app asked for: nothing, ECN or Accurate ECN.
    @Test(arguments: [(0x50, 0x02), (0x50, 0xc2), (0x51, 0xc2)] as [(UInt8, UInt8)])
    func marksReleasedTCP(offset: UInt8, flags: UInt8) throws {
        var syn = Self.synIPv4; syn[1] = 0x10; syn[32] = offset; syn[33] = flags
        let packet = try #require(Packet(syn)), raw = packet.rawIPv4(mark: 0x80)
        #expect(raw[1] == 0x10 && raw[32] == 0x50 && raw[33] == 0x42)
        #expect(Packet.checksum(packet.releaseSegment, protocolNumber: 6, addresses: packet.addressBytes) == 0)
    }

    @Test func refusesTCPWithAReset() throws {
        let packet = try #require(Packet(Self.synIPv4))
        let reset = try #require(Packet(packet.refusal()))
        #expect(reset.source.description == "1.1.1.1" && reset.sourcePort == 443 && reset.destinationPort == 50_000)
        #expect(reset.bytes[33] == 0x14 && Array(reset.bytes[28..<32]) == [1, 2, 3, 5])
        #expect(reset.segment == Array(reset.bytes[20...]))
    }

    @Test func refusesUDPWithPortUnreachable() throws {
        var udp = Self.synIPv4; udp[9] = 17; udp[24] = 0; udp[25] = 20
        let refusal = try #require(Packet(udp)).refusal()
        #expect(refusal[9] == 1 && refusal[20] == 3 && refusal[21] == 3 && Array(refusal[28...]) == Array(udp[..<28]))
        #expect(try #require(Packet(Self.udpIPv6)).refusalIPv6 == [1, 4, 0, 0, 0, 0, 0, 0] + Self.udpIPv6)
    }
}

@Suite struct DNSAnswerTests {
    /// www.example.com is an alias of a.example.net, which is 93.184.216.34.
    private static let message: [UInt8] = [0x12, 0x34, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0]
        + [3] + Array("www".utf8) + [7] + Array("Example".utf8) + [3] + Array("com".utf8) + [0, 0, 1, 0, 1]
        + [0xc0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 4, 1, 0x61, 0xc0, 16]
        + [0xc0, 45, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 93, 184, 216, 34]

    @Test func namesTheAddressAfterTheQuestion() throws {
        let answer = try #require(DNSAnswer(Self.message))
        #expect(answer.name == "www.example.com" && answer.addresses.map(\.description) == ["93.184.216.34"])
    }

    @Test func survivesDamage() {
        var question = Self.message; question[2] = 0x01
        #expect(DNSAnswer(question) == nil)
        for length in 0..<Self.message.count { _ = DNSAnswer(Array(Self.message.prefix(length))) }
        for index in Self.message.indices {
            var damaged = Self.message; damaged[index] = 0xff
            _ = DNSAnswer(damaged)
        }
    }
}

@Suite struct PacketFilterRulesTests {
    @Test func endsConnectionsBeforeAnythingIsReleased() throws {
        let tuple = ConnectionTuple(transport: .tcp, local: try #require(IPAddress("10.0.0.2")), localPort: 5_000,
                                    remote: try #require(IPAddress("1.1.1.1")), remotePort: 443)
        let lines = PacketFilterRules.text(tunnel: "utun9", ending: [tuple]).split(separator: "\n")
        let block = try #require(lines.firstIndex(of: "block return out quick proto tcp from 10.0.0.2 port 5000 to 1.1.1.1 port 443"))
        let release = try #require(lines.firstIndex { $0.contains("flags SE/SAEW") })
        let opening = try #require(lines.firstIndex(of: "anchor \"openings\""))
        let established = try #require(lines.firstIndex(of: "pass quick proto tcp all flags /S no state"))
        #expect(block < established && established < opening && opening < release)
        #expect(lines.filter { $0.contains("route-to (utun9 ") }.count == 7)
        // Marks set by apps are caught before the helper's own mark is accepted.
        let caught = try #require(lines.firstIndex { $0.contains("tos 0x7f ") })
        let marked = try #require(lines.firstIndex { $0.contains("tos 0x80 ") })
        #expect(caught < marked)
    }

    @Test func opensSingleConnections() throws {
        let local = try #require(IPAddress("2001:db8::5")), remote = try #require(IPAddress("2001:db8::9"))
        let query = ConnectionTuple(transport: .udp, local: local, localPort: 5_000, remote: remote, remotePort: 53)
        #expect(PacketFilterRules.opening(query, isIncoming: false)
            == "pass out quick proto udp from 2001:db8::5 port 5000 to 2001:db8::9 port 53 keep state")
        let call = ConnectionTuple(transport: .tcp, local: local, localPort: 80, remote: remote, remotePort: 6_000)
        #expect(PacketFilterRules.opening(call, isIncoming: true)
            == "pass in quick proto tcp from 2001:db8::9 port 6000 to 2001:db8::5 port 80 flags S/SA no state")
    }
}

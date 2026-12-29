import Foundation

/// Reader for the MaxMind DB format, version 2.
/// Specification: https://maxmind.github.io/MaxMind-DB/
///
/// The file is memory-mapped, so only the pages a lookup touches are loaded.
public struct MMDBReader: Sendable {
    public enum ReadError: Error { case missingMetadata, unsupported, corrupt }

    public enum Value: Sendable, Equatable {
        case string(String), double(Double), unsigned(UInt64), signed(Int32), bool(Bool), bytes(Data)
        case map([String: Value]), array([Value])

        public subscript(key: String) -> Value? {
            if case .map(let map) = self { map[key] } else { nil }
        }

        public var string: String? { if case .string(let value) = self { value } else { nil } }
        public var double: Double? { if case .double(let value) = self { value } else { nil } }
        var integer: Int? { if case .unsigned(let value) = self { Int(exactly: value) } else { nil } }
    }

    private static let marker = Data([0xab, 0xcd, 0xef]) + Data("MaxMind.com".utf8)
    private static let maximumDepth = 32

    private let data: Data
    private let nodeCount: Int
    private let recordBits: Int
    private let treeSize: Int
    private let ipv4Root: Int?
    public let databaseType: String

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        // The metadata is in the last 128 KiB, after the last occurrence of the marker.
        let tail = max(data.startIndex, data.endIndex - 128 * 1024)..<data.endIndex
        guard let found = data.range(of: Self.marker, options: .backwards, in: tail) else { throw ReadError.missingMetadata }
        var cursor = found.upperBound
        let metadata = try Self.decode(data, at: &cursor, base: found.upperBound, depth: 0)
        guard let nodes = metadata["node_count"]?.integer, let bits = metadata["record_size"]?.integer,
              let version = metadata["ip_version"]?.integer,
              metadata["binary_format_major_version"]?.integer == 2, [24, 28, 32].contains(bits)
        else { throw ReadError.unsupported }
        nodeCount = nodes
        recordBits = bits
        databaseType = metadata["database_type"]?.string ?? ""
        let (size, overflow) = nodes.multipliedReportingOverflow(by: bits / 4)
        guard !overflow, size + 16 <= data.count else { throw ReadError.corrupt }
        treeSize = size

        // In an IPv6 tree, IPv4 addresses live under ::/96.
        if version == 4 {
            ipv4Root = 0
        } else {
            var node = 0
            for _ in 0..<96 where node < nodes { node = Self.record(data, node: node, bit: 0, bits: bits) }
            ipv4Root = node < nodes ? node : nil
        }
    }

    public func lookup(_ address: IPAddress) throws -> Value? {
        guard var node = address.isIPv4 ? ipv4Root : 0 else { return nil }
        for byte in address.bytes {
            for shift in stride(from: 7, through: 0, by: -1) {
                node = Self.record(data, node: node, bit: Int(byte >> shift) & 1, bits: recordBits)
                if node == nodeCount { return nil }
                if node > nodeCount {
                    let section = data.startIndex + treeSize + 16
                    var cursor = data.startIndex + treeSize + node - nodeCount
                    return try Self.decode(data, at: &cursor, base: section, depth: 0)
                }
            }
        }
        return nil
    }

    private static func record(_ data: Data, node: Int, bit: Int, bits: Int) -> Int {
        let at = data.startIndex + node * bits / 4
        func byte(_ offset: Int) -> Int { Int(data[at + offset]) }
        switch bits {
        case 24:
            let o = bit * 3
            return byte(o) << 16 | byte(o + 1) << 8 | byte(o + 2)
        case 28:
            return bit == 0
                ? (byte(3) & 0xf0) << 20 | byte(0) << 16 | byte(1) << 8 | byte(2)
                : (byte(3) & 0x0f) << 24 | byte(4) << 16 | byte(5) << 8 | byte(6)
        default:
            let o = bit * 4
            return byte(o) << 24 | byte(o + 1) << 16 | byte(o + 2) << 8 | byte(o + 3)
        }
    }

    // MARK: - Data section

    private static func decode(_ data: Data, at cursor: inout Int, base: Int, depth: Int) throws -> Value {
        guard depth < maximumDepth else { throw ReadError.corrupt }

        func take(_ count: Int) throws -> Data {
            guard count >= 0, cursor >= data.startIndex, count <= data.endIndex - cursor else { throw ReadError.corrupt }
            defer { cursor += count }
            return data[cursor..<cursor + count]
        }
        func number(_ count: Int) throws -> UInt64 {
            try take(count).reduce(0) { $0 << 8 | UInt64($1) }
        }

        let control = Int(try number(1))
        var type = control >> 5

        if type == 1 {
            let size = control >> 3 & 3
            let high = control & 7
            let pointer: Int
            switch size {
            case 0: pointer = high << 8 | Int(try number(1))
            case 1: pointer = (high << 16 | Int(try number(2))) + 2_048
            case 2: pointer = (high << 24 | Int(try number(3))) + 526_336
            default: pointer = Int(try number(4))
            }
            var target = base + pointer
            return try decode(data, at: &target, base: base, depth: depth + 1)
        }

        if type == 0 { type = 7 + Int(try number(1)) }
        var size = control & 0x1f
        switch size {
        case 29: size = 29 + Int(try number(1))
        case 30: size = 285 + Int(try number(2))
        case 31: size = 65_821 + Int(try number(3))
        default: break
        }

        switch type {
        case 2: return .string(String(decoding: try take(size), as: UTF8.self))
        case 3 where size == 8: return .double(Double(bitPattern: try number(8)))
        case 4: return .bytes(Data(try take(size)))
        case 5, 6, 9: 
            guard size <= 8 else { throw ReadError.corrupt }
            return .unsigned(try number(size))
        case 7:
            var map: [String: Value] = [:]
            for _ in 0..<size {
                guard let key = try decode(data, at: &cursor, base: base, depth: depth + 1).string
                else { throw ReadError.corrupt }
                map[key] = try decode(data, at: &cursor, base: base, depth: depth + 1)
            }
            return .map(map)
        case 8:
            guard size <= 4 else { throw ReadError.corrupt }
            return .signed(Int32(truncatingIfNeeded: try number(size)))
        case 10: return .bytes(Data(try take(size)))
        case 11:
            var items: [Value] = []
            for _ in 0..<size { items.append(try decode(data, at: &cursor, base: base, depth: depth + 1)) }
            return .array(items)
        case 14: return .bool(size != 0)
        case 15 where size == 4: return .double(Double(Float(bitPattern: UInt32(try number(4)))))
        default: throw ReadError.corrupt
        }
    }
}

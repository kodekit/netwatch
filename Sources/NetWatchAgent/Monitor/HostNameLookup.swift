import Foundation
import NetWatchCore

/// Optional reverse DNS for connections whose host name macOS did not supply.
/// Off by default, because each lookup tells the DNS server which address was contacted.
actor HostNameLookup {
    private var tried: Set<IPAddress> = []
    private let limit = 4_096

    /// Names for addresses not tried before. At most `count` lookups per call.
    func names(for addresses: [IPAddress], count: Int = 8) async -> [IPAddress: String] {
        if tried.count > limit { tried.removeAll() }
        let fresh = addresses.filter { $0.isPublic && !tried.contains($0) }.prefix(count)
        tried.formUnion(fresh)
        return await withTaskGroup(of: (IPAddress, String?).self) { group in
            for address in fresh { group.addTask { (address, Self.name(for: address)) } }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    private static func name(for address: IPAddress) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address.description, nil, &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(result.pointee.ai_addr, result.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                          nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}

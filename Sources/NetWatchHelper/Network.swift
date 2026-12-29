import Foundation
import NetWatchCore
import NetWatchSystem

/// Addresses and interfaces of this Mac.
enum LocalNetwork {
    static func addresses() -> Set<IPAddress> {
        var found: Set<IPAddress> = []
        each { interface in
            guard let address = interface.ifa_addr else { return }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr, Array.init) }
                if let value = IPAddress(bytes: bytes) { found.insert(value) }
            case AF_INET6:
                let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr, Array.init) }
                if let value = IPAddress(bytes: bytes) { found.insert(value) }
            default: break
            }
        }
        return found
    }

    /// Interfaces that are up and have an IP address.
    static func activeInterfaces() -> Set<String> {
        var names: Set<String> = []
        each { interface in
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, let family = interface.ifa_addr?.pointee.sa_family,
                  Int32(family) == AF_INET || Int32(family) == AF_INET6 else { return }
            names.insert(String(cString: interface.ifa_name))
        }
        return names
    }

    private static func each(_ body: (ifaddrs) -> Void) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var next = list
        while let interface = next {
            body(interface.pointee)
            next = interface.pointee.ifa_next
        }
    }
}

/// Learns which domain an address belongs to by reading the DNS answers this Mac receives.
/// Includes answers on loopback, from a DNS service on this Mac such as an ad blocker: it may answer from a cache or
/// use encrypted DNS itself. Otherwise encrypted DNS cannot be read, so names are missing when it is in use.
final class DNSWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "\(Identifiers.helper).dns", qos: .userInteractive)
    private var captures: [String: DispatchSourceRead] = [:]
    private let lock = NSLock()
    private var names: [IPAddress: String] = [:]
    private let limit = 20_000

    func name(for address: IPAddress) -> String? { lock.withLock { names[address] } }

    /// Follows interfaces that come and go. Call now and then.
    func update(ignoring tunnel: String) {
        queue.async { [self] in
            let active = LocalNetwork.activeInterfaces().subtracting([tunnel])
            for (name, source) in captures where !active.contains(name) {
                source.cancel()
                captures[name] = nil
            }
            for name in active where captures[name] == nil { captures[name] = capture(name) }
        }
    }

    private func capture(_ interface: String) -> DispatchSourceRead? {
        var header: Int32 = 0, size: Int32 = 0
        let descriptor = nw_open_dns_capture(interface, &header, &size)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self, header, size] in
            var buffer = [UInt8](repeating: 0, count: Int(size))
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return }
            nw_each_dns_message(buffer, Int32(count), header) { message, length in
                guard let message else { return }
                self?.learn(Array(UnsafeBufferPointer(start: message, count: Int(length))))
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func learn(_ message: [UInt8]) {
        guard let answer = DNSAnswer(message) else { return }
        lock.withLock {
            if names.count > limit { names.removeAll(keepingCapacity: true) }
            for address in answer.addresses { names[address] = answer.name }
        }
    }
}

import Foundation
import NetWatchCore
import NetWatchSystem
import os

/// Decides about the first packet of every connection, holds it while the user is asked, and reports to the app.
/// Called from the tunnel, XPC and timer threads, so all state sits behind one lock.
final class Firewall: @unchecked Sendable {
    private struct Key: Hashable { var transport: TransportProtocol; var isIncoming: Bool; var localPort: UInt16; var remote: IPAddress; var remotePort: UInt16 }
    /// Packets of a connection that has no decision yet. `connection` is set once the user is being asked.
    private struct Waiting { var packets: [Packet]; var connection: Connection? }

    private static let log = Logger(subsystem: Identifiers.helper, category: "firewall")
    private let lock = NSLock()
    private var engine: RuleEngine
    private var waiting: [Key: Waiting] = [:]
    private var localAddresses: Set<IPAddress> = []
    private var client: (any HelperClient)?
    /// The session `client` belongs to, so that a late disconnect of an old session cannot drop a new one.
    private var clientSession: ObjectIdentifier?
    /// Latest decisions, kept so that a newly opened app can show them.
    private var decisions: [String: Connection] = [:]
    private var outbox: Set<String> = []
    private var isFlushScheduled = false
    private var problem: String?
    private let decisionLimit = 2_000
    /// Enough for the opening packets of a QUIC connection.
    private let packetLimit = 8

    private let tunnel: Tunnel
    private let names = DNSWatcher()
    private let resolver = AppResolver()
    private let policyFile: URL
    /// Looking up and validating a program can take a while, and must not delay other connections.
    private let lookups = DispatchQueue(label: "\(Identifiers.helper).lookups", qos: .userInteractive, attributes: .concurrent)
    /// Messages to the app, in order.
    private let messages = DispatchQueue(label: "\(Identifiers.helper).messages")
    /// Owns `packetFilter`.
    private let control = DispatchQueue(label: "\(Identifiers.helper).control")
    private let packetFilter: PacketFilter
    private let openings = Openings()
    private let timer: DispatchSourceTimer

    init(policyFile: URL) throws {
        self.policyFile = policyFile
        engine = RuleEngine(policy: Self.loadPolicy(policyFile))
        tunnel = try Tunnel()
        packetFilter = PacketFilter(tunnel: tunnel.name)
        timer = DispatchSource.makeTimerSource(queue: control)
    }

    func start() {
        tunnel.read { [self] in receive($0) }
        names.update(ignoring: tunnel.name)
        control.async { [self] in applyPolicy() }
        timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        timer.setEventHandler { [self] in
            names.update(ignoring: tunnel.name)
            check { try packetFilter.verify() }
        }
        timer.resume()
    }

    /// Restores normal networking.
    func stop() {
        control.sync { packetFilter.turnOff() }
        releaseAll(reason: "Firewall stopped")
    }

    // MARK: - Connections

    private func receive(_ packet: Packet) {
        let isIncoming = !isLocal(packet.source) && isLocal(packet.destination)
        let key = isIncoming
            ? Key(transport: packet.transport, isIncoming: true, localPort: packet.destinationPort, remote: packet.source, remotePort: packet.sourcePort)
            : Key(transport: packet.transport, isIncoming: false, localPort: packet.sourcePort, remote: packet.destination, remotePort: packet.destinationPort)
        let isNew = lock.withLock {
            guard let packets = waiting[key]?.packets else {
                waiting[key] = Waiting(packets: [packet])
                return true
            }
            // TCP repeats the same packet until it is answered; UDP packets are all different.
            if packet.transport == .udp && packets.count < packetLimit { waiting[key]?.packets.append(packet) }
            return false
        }
        if isNew { lookups.async { [self] in decide(key) } }
    }

    private func decide(_ key: Key) {
        let pid = nw_socket_owner(key.transport == .tcp ? IPPROTO_TCP : IPPROTO_UDP, key.localPort, key.remotePort)
        if key.isIncoming && pid < 0 {
            // Nothing listens on that port, so macOS turns the caller away by itself.
            return accept(lock.withLock { waiting.removeValue(forKey: key)?.packets ?? [] })
        }
        let app = resolver.validatedIdentity(pid: pid)
        var connection = Connection(
            id: Connection.id(pid: pid, transport: key.transport, localPort: key.localPort, remote: key.remote, remotePort: key.remotePort),
            app: app, pid: pid, transport: key.transport, direction: key.isIncoming ? .incoming : .outgoing,
            localPort: key.localPort, remoteAddress: key.remote, remoteHost: names.name(for: key.remote),
            remotePort: key.remotePort, firstSeen: .now)

        let (evaluation, client) = lock.withLock {
            var evaluation = engine.evaluate(connection.flow)
            // Holding a connection only makes sense when the app is there to ask.
            if evaluation.verdict == .ask && self.client == nil {
                evaluation = Evaluation(verdict: .block, reason: "Blocked: NetWatch was closed, so it could not ask")
            }
            if evaluation.verdict == .ask {
                connection.reason = "Waiting for your decision"
                waiting[key]?.connection = connection
                record(connection)
            }
            return (evaluation, self.client)
        }
        guard evaluation.verdict == .ask else {
            return finish(key, connection, allow: evaluation.verdict == .allow, reason: evaluation.reason)
        }
        let question = connection
        messages.async { if let data = try? JSONEncoder().encode(question) { client?.ask(data) } }
        messages.asyncAfter(deadline: .now() + HoldTime.seconds(for: key.transport)) { [weak self] in
            self?.resolve(connectionID: question.id, allow: false, reason: "Blocked: no answer in time, the app may retry")
        }
    }

    private func finish(_ key: Key, _ connection: Connection, allow: Bool, reason: String) {
        var connection = connection
        connection.decision = allow ? .allowed : .blocked
        connection.reason = reason
        connection.isOpen = allow
        connection.lastSeen = .now
        let packets = lock.withLock {
            record(connection)
            return waiting.removeValue(forKey: key)?.packets ?? []
        }
        switch (allow, key.isIncoming) {
        case (true, true): accept(packets)
        case (true, false): release(packets)
        case (false, false): packets.forEach(tunnel.refuse)
        case (false, true): break // Say nothing to the other side.
        }
    }

    private func release(_ packets: [Packet]) {
        guard let first = packets.first, !first.isIPv4, first.transport == .udp else { return packets.forEach(tunnel.release) }
        let tuple = ConnectionTuple(transport: .udp, local: first.source, localPort: first.sourcePort,
                                    remote: first.destination, remotePort: first.destinationPort)
        openings.add(PacketFilterRules.opening(tuple, isIncoming: false)) { [tunnel] in packets.forEach(tunnel.release) }
    }

    private func accept(_ packets: [Packet]) {
        guard let first = packets.first, !first.isIPv4 else { return packets.forEach { tunnel.deliver($0.bytes) } }
        let tuple = ConnectionTuple(transport: first.transport, local: first.destination, localPort: first.destinationPort,
                                    remote: first.source, remotePort: first.sourcePort)
        // The packet itself cannot be handed over, see `Packet.refusalIPv6`. The caller repeats it after a second.
        openings.add(PacketFilterRules.opening(tuple, isIncoming: true)) {}
    }

    func resolve(connectionID: String, allow: Bool, reason: String) {
        let found = lock.withLock { waiting.first { $0.value.connection?.id == connectionID } }
        if let found, let connection = found.value.connection { finish(found.key, connection, allow: allow, reason: reason) }
    }

    private func releaseAll(reason: String) {
        for (key, item) in lock.withLock({ waiting }) {
            if let connection = item.connection { finish(key, connection, allow: true, reason: reason) }
        }
    }

    private func isLocal(_ address: IPAddress) -> Bool {
        if lock.withLock({ localAddresses.contains(address) }) { return true }
        let current = LocalNetwork.addresses()
        lock.withLock { localAddresses = current }
        return current.contains(address)
    }

    // MARK: - Policy

    func setPolicy(_ policy: FirewallPolicy) -> Bool {
        let engine = RuleEngine(policy: policy)
        let questions = lock.withLock {
            self.engine = engine
            return waiting.compactMap { key, item in item.connection.map { (key, $0) } }
        }
        // A new rule or a pause may already answer connections that are being held.
        for (key, connection) in questions {
            let evaluation = engine.evaluate(connection.flow)
            if evaluation.verdict != .ask {
                finish(key, connection, allow: evaluation.verdict == .allow, reason: evaluation.reason)
            }
        }
        control.async { [self] in applyPolicy() }
        do {
            try JSONEncoder().encode(policy).write(to: policyFile, options: .atomic)
            return true
        } catch {
            Self.log.error("Could not save the policy: \(error)")
            return false
        }
    }

    /// Falls back to monitor mode, which never blocks, if there is no readable policy.
    private static func loadPolicy(_ file: URL) -> FirewallPolicy {
        guard let data = try? Data(contentsOf: file) else { return FirewallPolicy() }
        do {
            return try JSONDecoder().decode(FirewallPolicy.self, from: data)
        } catch {
            log.error("Saved policy is unreadable, using monitor mode: \(error)")
            return FirewallPolicy()
        }
    }

    /// On `control`. With nothing to enforce, the redirection is removed and connections do not touch the helper at all.
    private func applyPolicy() {
        let engine = lock.withLock { self.engine }
        check {
            guard engine.policy.isEnforced else { return packetFilter.turnOff() }
            try packetFilter.turnOn()
            try packetFilter.end(blockedConnections(engine))
        }
    }

    /// Open connections that a rule blocks. Those that would only be asked about are left alone.
    private func blockedConnections(_ engine: RuleEngine) -> Set<ConnectionTuple> {
        guard engine.policy.rules.contains(where: { $0.isEnabled && $0.action == .block }) else { return [] }
        var sockets = [nw_socket](repeating: nw_socket(), count: 8_192)
        let count = Int(nw_list_sockets(&sockets, Int32(sockets.count)))
        var blocked: Set<ConnectionTuple> = []
        for socket in sockets.prefix(count) where socket.remote_port != 0 {
            func address(_ bytes: [UInt8]) -> IPAddress? { IPAddress(bytes: socket.is_ipv6 ? bytes : Array(bytes[..<4])) }
            guard let local = address(withUnsafeBytes(of: socket.local, Array.init)),
                  let remote = address(withUnsafeBytes(of: socket.remote, Array.init)), !remote.isLoopback else { continue }
            let transport: TransportProtocol = Int32(socket.protocol) == IPPROTO_TCP ? .tcp : .udp
            let app = resolver.validatedIdentity(pid: socket.pid)
            let flow = FlowDescription(appKey: app.key, isAppleSigned: app.isAppleSigned, address: remote, host: names.name(for: remote),
                                       port: socket.remote_port, transport: transport, direction: .outgoing)
            if engine.winningRule(for: flow)?.action == .block {
                blocked.insert(ConnectionTuple(transport: transport, local: local, localPort: socket.local_port,
                                               remote: remote, remotePort: socket.remote_port))
            }
        }
        return blocked
    }

    /// Runs work on the packet filter and tells the app when it starts or stops failing.
    private func check(_ work: () throws -> Void) {
        let message: String?
        do { try work(); message = nil } catch { message = "\(error)" }
        let client = lock.withLock {
            defer { problem = message }
            return problem == message ? nil : self.client
        }
        if let message { Self.log.error("\(message, privacy: .public)") }
        if let client { messages.async { client.problem(message) } }
    }

    // MARK: - App link

    func attach(_ client: any HelperClient, session: ObjectIdentifier) {
        let problem = lock.withLock {
            self.client = client
            clientSession = session
            outbox = Set(decisions.keys)
            scheduleFlush()
            return self.problem
        }
        if let problem { messages.async { client.problem(problem) } }
    }

    func detach(session: ObjectIdentifier) {
        let questions = lock.withLock {
            guard clientSession == session else { return [String]() }
            client = nil
            clientSession = nil
            return waiting.values.compactMap(\.connection?.id)
        }
        for id in questions { resolve(connectionID: id, allow: false, reason: "Blocked: NetWatch closed before you answered") }
    }

    /// Call with the lock held.
    private func record(_ connection: Connection) {
        decisions[connection.id] = connection
        outbox.insert(connection.id)
        if decisions.count > decisionLimit {
            // Dropping a quarter at once keeps this rare.
            for old in decisions.values.sorted(by: { $0.lastSeen < $1.lastSeen }).prefix(decisionLimit / 4) {
                decisions[old.id] = nil
                outbox.remove(old.id)
            }
        }
        scheduleFlush()
    }

    /// Batches reports to one message a second, and does nothing at all while the network is quiet.
    private func scheduleFlush() {
        guard client != nil, !isFlushScheduled, !outbox.isEmpty else { return }
        isFlushScheduled = true
        messages.asyncAfter(deadline: .now() + 1) { [weak self] in self?.flush() }
    }

    private func flush() {
        let (client, batch) = lock.withLock {
            isFlushScheduled = false
            guard let client = self.client else { return (nil as (any HelperClient)?, [Connection]()) }
            defer { outbox.removeAll(keepingCapacity: true) }
            return (client, outbox.compactMap { decisions[$0] })
        }
        if let client, let data = try? JSONEncoder().encode(batch) { client.report(data) }
    }
}

import Foundation
import NetWatchCore

/// Bytes per second.
nonisolated struct Rate: Equatable, Sendable {
    var bytesIn: Double = 0
    var bytesOut: Double = 0
}

/// What the interface shows, computed off the main thread.
nonisolated struct ActivitySnapshot: Sendable {
    var connections: [Connection] = []
    var summary = TrafficSummary()
}

/// Takes samples from the monitor and decisions from the firewall helper, keeps the live list, and writes history to the store.
actor ActivityPipeline {
    private let store: Store
    private let locator: GeoLocator?
    private let resolver = AppResolver()
    private var tracker = ConnectionTracker()
    private var engine = RuleEngine(policy: FirewallPolicy())
    private var hasBaseline = false
    private var isFirewallConnected = false
    /// What the helper decided, by connection id. The monitor cannot know this.
    private var decisions: [String: Connection] = [:]
    /// Connections waiting for the user, which may have no traffic for the monitor to see.
    private var held: Set<String> = []

    /// Active connections waiting to have their totals written to the log.
    private var unsaved: [String: Connection] = [:]
    private var lastFlush = Date.now
    /// Rewriting every active connection on every sample would be needless disk traffic.
    private let flushInterval: TimeInterval = 30

    private var recentBytes: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var lastRates = Date.now

    init(store: Store, locator: GeoLocator?) {
        self.store = store
        self.locator = locator
    }

    func setPolicy(_ policy: FirewallPolicy) {
        engine = RuleEngine(policy: policy)
    }

    func setFirewall(isConnected: Bool) {
        isFirewallConnected = isConnected
        if !isConnected { decisions.removeAll(); held.removeAll() }
    }

    /// A complete list of current sockets from the monitor. Anything missing has closed.
    func ingest(samples: [SocketSample]) async throws {
        let now = Date.now
        let reports = samples.map { sample in
            var connection = Connection(
                id: sample.id, app: resolver.identity(pid: sample.pid, fallbackName: sample.processName),
                pid: sample.pid, transport: sample.transport, direction: sample.direction,
                localPort: sample.localPort, remoteAddress: sample.remoteAddress, remotePort: sample.remotePort,
                firstSeen: now, bytesIn: sample.bytesIn, bytesOut: sample.bytesOut)
            if let previous = tracker.connections[sample.id],
               previous.bytesIn == sample.bytesIn, previous.bytesOut == sample.bytesOut {
                connection.lastSeen = previous.lastSeen
            }
            explain(&connection)
            return connection
        }
        // Two sockets can share an id for a moment (a forked process); keep the busier one.
        let unique = Dictionary(reports.map { ($0.id, $0) }) { $0.bytesIn >= $1.bytesIn ? $0 : $1 }
        let known = Set(tracker.connections.keys)
        let deltas = tracker.apply(Array(unique.values), isBaseline: !hasBaseline)
        hasBaseline = true
        let closed = tracker.closeAll(except: held.union(unique.keys), at: now)
        try await save(changed: unique.keys, important: unique.keys.filter { !known.contains($0) } + closed.map(\.id),
                       deltas: deltas, at: now)
    }

    /// Decisions from the firewall helper.
    /// `isBaseline` lists connections whose traffic is already in the history.
    func ingest(reports: [Connection], isBaseline: Bool = false) async throws {
        for report in reports {
            decisions[report.id] = report
            if report.decision == .unconfirmed { held.insert(report.id) } else { held.remove(report.id) }
        }
        if decisions.count > 4_000 {
            let open = Set(tracker.connections.values.lazy.filter(\.isOpen).map(\.id))
            decisions = decisions.filter { open.contains($0.key) }
        }
        let identified = tracker.identify(Dictionary(reports.map { ($0.pid, $0.app) }) { $1 })
        let ids = reports.map(\.id) + identified
        let previous = tracker.connections
        let important = reports.filter { !$0.isOpen || previous[$0.id]?.decision != $0.decision }.map(\.id)
        try await save(changed: ids, important: important, deltas: tracker.apply(reports, isBaseline: isBaseline), at: .now)
    }

    func setHost(_ host: String, for address: IPAddress) {
        tracker.setHost(host, for: address)
    }

    /// Forgets live state, for clearing history.
    func reset() {
        tracker.removeAll()
        unsaved.removeAll()
        recentBytes.removeAll()
        hasBaseline = false
    }

    /// Rates per app since the previous call.
    func takeRates() -> [String: Rate] {
        let now = Date.now
        let elapsed = max(now.timeIntervalSince(lastRates), 0.5)
        lastRates = now
        defer { recentBytes.removeAll(keepingCapacity: true) }
        return recentBytes.mapValues { Rate(bytesIn: Double($0.bytesIn) / elapsed, bytesOut: Double($0.bytesOut) / elapsed) }
    }

    func snapshot(since start: Date, bars: Int) async throws -> ActivitySnapshot {
        let live = tracker.connections.values.filter { $0.isOpen || $0.lastSeen >= start }
        return ActivitySnapshot(connections: live.sorted { ($0.lastSeen, $0.id) > ($1.lastSeen, $1.id) },
                                summary: try await store.summary(since: start, bars: bars))
    }

    /// Adds the helper's decision. Without one nothing was decided, so only say what the rules would do.
    private func explain(_ connection: inout Connection) {
        // The helper identified the program while it was running; it may have ended before the monitor could.
        let pid = connection.pid
        if connection.app.path.isEmpty, let app = decisions.values.first(where: { $0.pid == pid })?.app { connection.app = app }
        if let decision = decisions[connection.id] {
            connection.decision = decision.decision
            connection.reason = decision.reason
            connection.remoteHost = decision.remoteHost
            return
        }
        if isFirewallConnected && engine.policy.isEnforced {
            connection.reason = "Open since before the firewall started"
            return
        }
        switch engine.winningRule(for: connection.flow) {
        case let rule? where rule.action == .allow:
            connection.decision = .allowed
            connection.reason = "Rule: \(rule.summary)"
        case let rule?:
            connection.reason = "Not enforced: the firewall is off. Rule: \(rule.summary)"
        case nil:
            connection.reason = "Seen by the monitor, no rule"
        }
    }

    private func save(changed: some Sequence<String>, important: [String], deltas: [TrafficDelta], at now: Date) async throws {
        for id in changed { unsaved[id] = tracker.connections[id] }
        for id in important { unsaved[id] = tracker.connections[id] }
        for delta in deltas {
            let sum = recentBytes[delta.app.key] ?? (0, 0)
            recentBytes[delta.app.key] = (sum.bytesIn + delta.bytesIn, sum.bytesOut + delta.bytesOut)
        }

        let batch: [Connection]
        if now.timeIntervalSince(lastFlush) >= flushInterval {
            batch = Array(unsaved.values)
            unsaved.removeAll(keepingCapacity: true)
            lastFlush = now
        } else {
            batch = Set(important).compactMap { unsaved.removeValue(forKey: $0) }
        }

        let locator = locator
        try await store.record(batch, traffic: deltas.map { located($0) }, country: { connection in
            connection.remoteAddress.flatMap { locator?.place(for: $0)?.countryCode }
        }, at: now)
    }

    private func located(_ delta: TrafficDelta) -> TrafficDelta {
        var delta = delta
        delta.country = delta.address.flatMap { locator?.place(for: $0)?.countryCode }
        return delta
    }
}

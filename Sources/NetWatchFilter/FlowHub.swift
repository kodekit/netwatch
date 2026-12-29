import Foundation
import NetWatchCore
import NetworkExtension
import os

/// The filter's shared state: the policy in force, flows waiting for the user, and reports for the app.
/// Called from NetworkExtension, XPC and timer threads, so all state sits behind one lock.
final class FlowHub: @unchecked Sendable {
    private struct Held { var flow: NEFilterFlow; var connection: Connection }

    private let lock = NSLock()
    private var engine: RuleEngine
    private var client: (any FilterClient)?
    /// The session `client` belongs to, so that a late disconnect of an old session cannot drop a new one.
    private var clientSession: ObjectIdentifier?
    private var held: [String: Held] = [:]
    private var open: [String: Connection] = [:]
    private var outbox: [String: Connection] = [:]
    private var isFlushScheduled = false
    /// Kept for the app's next launch; oldest reports are dropped beyond this.
    private let outboxLimit = 2_000

    private let queue = DispatchQueue(label: "io.github.kodekit.netwatch.filter.hub")
    private let policyStore: PolicyStore

    /// Set by the provider: resumes a paused flow.
    var resume: (@Sendable (NEFilterFlow, Bool) -> Void)? {
        get { lock.withLock { _resume } }
        set { lock.withLock { _resume = newValue } }
    }
    private var _resume: (@Sendable (NEFilterFlow, Bool) -> Void)?

    init(policyStore: PolicyStore) {
        self.policyStore = policyStore
        engine = RuleEngine(policy: policyStore.load())
    }

    // MARK: - Flows

    func decide(_ connection: Connection, flow: NEFilterFlow) -> Evaluation.Verdict {
        var connection = connection
        lock.lock()
        var evaluation = engine.evaluate(connection.flow)
        // Holding a flow only makes sense when the app is there to ask.
        if evaluation.verdict == .ask && client == nil {
            evaluation = Evaluation(verdict: .block, reason: "Blocked: NetWatch was closed, so it could not ask")
        }
        connection.reason = evaluation.reason
        switch evaluation.verdict {
        case .allow:
            connection.decision = .allowed
            open[connection.id] = connection
        case .block:
            connection.decision = .blocked
            connection.isOpen = false
        case .ask:
            connection.decision = .unconfirmed
            connection.reason = "Waiting for your decision"
            held[connection.id] = Held(flow: flow, connection: connection)
        }
        enqueue(connection)
        let client = evaluation.verdict == .ask ? client : nil
        lock.unlock()

        if let client {
            let (id, question) = (connection.id, connection)
            queue.async { if let data = try? JSONEncoder().encode(question) { client.ask(data) } }
            queue.asyncAfter(deadline: .now() + HoldTime.seconds(for: connection.transport)) { [weak self] in
                self?.resolve(flowID: id, allow: false, reason: "Blocked: no answer in time, the app may retry")
            }
        }
        return evaluation.verdict
    }

    func resolve(flowID: String, allow: Bool, reason: String) {
        lock.lock()
        guard let waiting = held.removeValue(forKey: flowID) else { lock.unlock(); return }
        var connection = waiting.connection
        connection.decision = allow ? .allowed : .blocked
        connection.reason = reason
        connection.isOpen = allow
        connection.lastSeen = .now
        if allow { open[flowID] = connection }
        enqueue(connection)
        let resume = _resume
        lock.unlock()
        resume?(waiting.flow, allow)
    }

    func update(flowID: String, bytesIn: UInt64, bytesOut: UInt64, isClosed: Bool) {
        lock.withLock {
            guard var connection = open[flowID] else { return }
            connection.bytesIn = max(connection.bytesIn, bytesIn)
            connection.bytesOut = max(connection.bytesOut, bytesOut)
            connection.lastSeen = .now
            connection.isOpen = !isClosed
            open[flowID] = isClosed ? nil : connection
            enqueue(connection)
        }
    }

    /// Lets every waiting flow continue. Used when the filter stops.
    func releaseAll() {
        for id in lock.withLock({ Array(held.keys) }) { resolve(flowID: id, allow: true, reason: "Firewall stopped") }
    }

    // MARK: - App link

    var policy: FirewallPolicy { lock.withLock { engine.policy } }

    func setPolicy(_ policy: FirewallPolicy) -> Bool {
        let engine = RuleEngine(policy: policy)
        let waiting = lock.withLock {
            self.engine = engine
            return Array(held.values)
        }
        // A new rule or a pause may already answer flows that are being held.
        for item in waiting {
            let evaluation = engine.evaluate(item.connection.flow)
            if evaluation.verdict != .ask {
                resolve(flowID: item.connection.id, allow: evaluation.verdict == .allow, reason: evaluation.reason)
            }
        }
        return policyStore.save(policy)
    }

    func attach(_ client: any FilterClient, session: ObjectIdentifier) {
        lock.withLock {
            self.client = client
            clientSession = session
            // Bring a newly opened app up to date with connections already running.
            outbox.merge(open) { queued, _ in queued }
            scheduleFlush()
        }
    }

    func detach(session: ObjectIdentifier) {
        let waiting = lock.withLock {
            guard clientSession == session else { return [String]() }
            client = nil
            clientSession = nil
            return Array(held.keys)
        }
        for id in waiting { resolve(flowID: id, allow: false, reason: "Blocked: NetWatch closed before you answered") }
    }

    /// Call with the lock held.
    private func enqueue(_ connection: Connection) {
        outbox[connection.id] = connection
        if outbox.count > outboxLimit, let oldest = outbox.values.min(by: { $0.lastSeen < $1.lastSeen }) {
            outbox[oldest.id] = nil
        }
        scheduleFlush()
    }

    /// Batches reports to one message a second, and does nothing at all while the network is quiet.
    private func scheduleFlush() {
        guard client != nil, !isFlushScheduled, !outbox.isEmpty else { return }
        isFlushScheduled = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.flush() }
    }

    private func flush() {
        let (client, batch) = lock.withLock {
            isFlushScheduled = false
            guard let client = self.client else { return (nil as (any FilterClient)?, [Connection]()) }
            defer { outbox.removeAll(keepingCapacity: true) }
            return (client, Array(outbox.values))
        }
        if let client, let data = try? JSONEncoder().encode(batch) { client.report(data) }
    }
}

/// Keeps the policy in the extension's own container so that it applies from startup, before anyone logs in.
struct PolicyStore: Sendable {
    private static let log = Logger(subsystem: FilterIdentifiers.filterExtension, category: "policy")

    private var file: URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "policy.json")
    }

    /// Falls back to monitor mode, which never blocks, if there is no readable policy.
    func load() -> FirewallPolicy {
        guard let file, let data = try? Data(contentsOf: file) else { return FirewallPolicy() }
        do {
            return try JSONDecoder().decode(FirewallPolicy.self, from: data)
        } catch {
            Self.log.error("Saved policy is unreadable, using monitor mode: \(error)")
            return FirewallPolicy()
        }
    }

    func save(_ policy: FirewallPolicy) -> Bool {
        guard let file else { return false }
        do {
            try JSONEncoder().encode(policy).write(to: file, options: .atomic)
            return true
        } catch {
            Self.log.error("Could not save the policy: \(error)")
            return false
        }
    }
}

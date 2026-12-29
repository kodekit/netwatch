import Foundation

/// Bytes moved since the previous update, attributed to one app and destination.
public struct TrafficDelta: Hashable, Sendable {
    public var app: AppIdentity
    public var destination: String
    public var address: IPAddress?
    public var country: String?
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public init(app: AppIdentity, destination: String, address: IPAddress? = nil, country: String? = nil,
                bytesIn: UInt64, bytesOut: UInt64) {
        self.app = app
        self.destination = destination
        self.address = address
        self.country = country
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Folds successive reports into a bounded list of connections and works out the traffic between them.
public struct ConnectionTracker: Sendable {
    public private(set) var connections: [String: Connection] = [:]
    /// Oldest closed connections are dropped from memory beyond this; the event log keeps them.
    private let limit: Int

    public init(limit: Int = 2_000) {
        self.limit = limit
    }

    /// Merges a report. A connection first seen with `isBaseline` keeps its totals but adds no traffic,
    /// because those bytes moved before NetWatch was watching.
    public mutating func apply(_ reports: [Connection], isBaseline: Bool = false) -> [TrafficDelta] {
        var deltas: [TrafficDelta] = []
        for report in reports {
            let previous = connections[report.id]
            var merged = report
            if let previous {
                merged.firstSeen = previous.firstSeen
                merged.remoteHost = report.remoteHost ?? previous.remoteHost
                // Statistics can arrive out of order; totals never go down.
                merged.bytesIn = max(previous.bytesIn, report.bytesIn)
                merged.bytesOut = max(previous.bytesOut, report.bytesOut)
            }
            connections[report.id] = merged
            if previous == nil && isBaseline { continue }
            let bytesIn = merged.bytesIn - (previous?.bytesIn ?? 0)
            let bytesOut = merged.bytesOut - (previous?.bytesOut ?? 0)
            if bytesIn > 0 || bytesOut > 0 {
                deltas.append(TrafficDelta(app: merged.app, destination: merged.destination, address: merged.remoteAddress,
                                           bytesIn: bytesIn, bytesOut: bytesOut))
            }
        }
        trim()
        return deltas
    }

    /// Marks connections missing from a complete sample as closed and returns them.
    public mutating func closeAll(except live: Set<String>, at date: Date) -> [Connection] {
        var closed: [Connection] = []
        for (id, connection) in connections where connection.isOpen && !live.contains(id) {
            var connection = connection
            connection.isOpen = false
            connection.lastSeen = date
            connections[id] = connection
            closed.append(connection)
        }
        return closed
    }

    /// Names connections that were recorded before their process could be identified. Returns their ids.
    public mutating func identify(_ apps: [Int32: AppIdentity]) -> [String] {
        let found = connections.values.filter { $0.app.path.isEmpty && apps[$0.pid].map { !$0.path.isEmpty } == true }.map(\.id)
        for id in found { if let pid = connections[id]?.pid, let app = apps[pid] { connections[id]?.app = app } }
        return found
    }

    public mutating func setHost(_ host: String, for address: IPAddress) {
        for (id, connection) in connections where connection.remoteAddress == address && connection.remoteHost == nil {
            connections[id]?.remoteHost = host
        }
    }

    public mutating func removeAll() {
        connections.removeAll()
    }

    private mutating func trim() {
        guard connections.count > limit else { return }
        let closed = connections.values.filter { !$0.isOpen }.sorted { $0.lastSeen < $1.lastSeen }
        for connection in closed.prefix(connections.count - limit) { connections[connection.id] = nil }
    }
}

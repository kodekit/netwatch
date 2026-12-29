import Foundation

/// Rules, event log and traffic history in one small SQLite file.
public actor Store {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    /// Traffic is summed into buckets of this many seconds.
    public static let bucketSeconds = 120
    /// Upper bound on logged events, whatever the retention period.
    public static let maximumEvents = 100_000

    private let database: Database

    /// Pass nil for an in-memory store.
    public init(url: URL?) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        database = try Database(path: url?.path(percentEncoded: false) ?? ":memory:")
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute("PRAGMA synchronous = NORMAL")
        try Self.migrate(database)
    }

    /// Each entry upgrades the schema by one version. Append; never edit a released entry.
    private static let migrations = [
        """
        CREATE TABLE rules (id TEXT PRIMARY KEY, body BLOB NOT NULL) WITHOUT ROWID;
        CREATE TABLE apps (key TEXT PRIMARY KEY, body BLOB NOT NULL) WITHOUT ROWID;
        CREATE TABLE events (
            id TEXT PRIMARY KEY, first_seen REAL NOT NULL, last_seen REAL NOT NULL,
            app TEXT NOT NULL, decision TEXT NOT NULL, direction TEXT NOT NULL, country TEXT, body BLOB NOT NULL
        ) WITHOUT ROWID;
        CREATE INDEX events_by_time ON events (last_seen);
        CREATE TABLE traffic (
            bucket INTEGER NOT NULL, app TEXT NOT NULL, destination TEXT NOT NULL, country TEXT NOT NULL,
            bytes_in INTEGER NOT NULL, bytes_out INTEGER NOT NULL,
            PRIMARY KEY (bucket, app, destination, country)
        ) WITHOUT ROWID;
        """,
    ]

    private static func migrate(_ database: Database) throws {
        let version = try database.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        for (index, sql) in migrations.enumerated().dropFirst(version) {
            try database.transaction {
                try database.execute(sql)
                try database.execute("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    // MARK: - Rules

    public func rules() throws -> [Rule] {
        try database.query("SELECT body FROM rules") { try JSONDecoder().decode(Rule.self, from: $0.data(0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func save(_ rule: Rule) throws {
        try database.run("INSERT OR REPLACE INTO rules VALUES (?, ?)",
                         .text(rule.id.uuidString), .blob(try JSONEncoder().encode(rule)))
    }

    public func deleteRule(_ id: UUID) throws {
        try database.run("DELETE FROM rules WHERE id = ?", .text(id.uuidString))
    }

    // MARK: - Recording

    /// Records one update in a single transaction. `country` maps a connection to its country code.
    public func record(_ connections: [Connection], traffic: [TrafficDelta],
                       country: @Sendable (Connection) -> String?, at date: Date = .now) throws {
        guard !connections.isEmpty || !traffic.isEmpty else { return }
        let encoder = JSONEncoder()
        let bucket = Int(date.timeIntervalSince1970) / Self.bucketSeconds * Self.bucketSeconds
        try database.transaction {
            for connection in connections {
                try database.run(
                    "INSERT OR REPLACE INTO events VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    .text("\(connection.id)@\(connection.firstSeen.timeIntervalSince1970)"),
                    .real(connection.firstSeen.timeIntervalSince1970), .real(connection.lastSeen.timeIntervalSince1970),
                    .text(connection.app.key), .text(connection.decision.rawValue), .text(connection.direction.rawValue),
                    country(connection).map(Database.Value.text) ?? .null, .blob(try encoder.encode(connection)))
            }
            for app in Set(connections.map(\.app)).union(traffic.map(\.app)) {
                try database.run("INSERT OR REPLACE INTO apps VALUES (?, ?)", .text(app.key), .blob(try encoder.encode(app)))
            }
            for delta in traffic {
                try database.run(
                    """
                    INSERT INTO traffic VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT DO UPDATE SET bytes_in = bytes_in + excluded.bytes_in, bytes_out = bytes_out + excluded.bytes_out
                    """,
                    .int(bucket), .text(delta.app.key), .text(delta.destination), .text(delta.country ?? ""),
                    .int(Int(clamping: delta.bytesIn)), .int(Int(clamping: delta.bytesOut)))
            }
        }
    }

    // MARK: - Reading

    public func summary(since start: Date, bars: Int, now: Date = .now) throws -> TrafficSummary {
        let from = Int(start.timeIntervalSince1970) / Self.bucketSeconds * Self.bucketSeconds
        let since = Database.Value.int(from)
        let apps = Dictionary(uniqueKeysWithValues: try database.query("SELECT key, body FROM apps") {
            ($0.text(0), try JSONDecoder().decode(AppIdentity.self, from: $0.data(1)))
        })

        func top(_ column: String, limit: Int) throws -> [TrafficSummary.Entry] {
            try database.query(
                """
                SELECT \(column), SUM(bytes_in), SUM(bytes_out) FROM traffic
                WHERE bucket >= ? AND \(column) <> '' GROUP BY 1 ORDER BY SUM(bytes_in + bytes_out) DESC LIMIT \(limit)
                """, since) { .init(key: $0.text(0), bytesIn: UInt64($0.int(1)), bytesOut: UInt64($0.int(2))) }
        }

        var summary = TrafficSummary()
        summary.apps = try top("app", limit: 500)
        summary.identities = apps
        summary.destinations = try top("destination", limit: 5)
        summary.countries = try top("country", limit: 5)
        summary.bytesIn = summary.apps.reduce(0) { $0 + $1.bytesIn }
        summary.bytesOut = summary.apps.reduce(0) { $0 + $1.bytesOut }

        let span = max(1, (Int(now.timeIntervalSince1970) - from + bars) / bars)
        summary.history = Array(repeating: .init(), count: bars)
        for (bar, bytesIn, bytesOut) in try database.query(
            "SELECT (bucket - ?) / ?, SUM(bytes_in), SUM(bytes_out) FROM traffic WHERE bucket >= ? GROUP BY 1",
            since, .int(span), since, row: { ($0.int(0), $0.int(1), $0.int(2)) }) where summary.history.indices.contains(bar) {
            summary.history[bar] = .init(bytesIn: UInt64(bytesIn), bytesOut: UInt64(bytesOut))
        }

        for (decision, direction, count) in try database.query(
            "SELECT decision, direction, COUNT(*) FROM events WHERE last_seen >= ? GROUP BY 1, 2",
            .real(start.timeIntervalSince1970), row: { ($0.text(0), $0.text(1), $0.int(2)) }) {
            if let decision = Decision(rawValue: decision) { summary.decisions[decision, default: 0] += count }
            if direction == FlowDirection.incoming.rawValue { summary.incoming += count }
        }
        return summary
    }

    public func events(since start: Date, limit: Int = maximumEvents) throws -> [Connection] {
        try database.query("SELECT body FROM events WHERE last_seen >= ? ORDER BY last_seen DESC LIMIT \(limit)",
                           .real(start.timeIntervalSince1970)) {
            try JSONDecoder().decode(Connection.self, from: $0.data(0))
        }
    }

    // MARK: - Retention

    public func prune(olderThan date: Date) throws {
        try database.transaction {
            try database.run("DELETE FROM events WHERE last_seen < ?", .real(date.timeIntervalSince1970))
            try database.run("DELETE FROM traffic WHERE bucket < ?", .int(Int(date.timeIntervalSince1970)))
            try database.run("""
                DELETE FROM events WHERE id IN
                (SELECT id FROM events ORDER BY last_seen DESC LIMIT -1 OFFSET \(Self.maximumEvents))
                """)
            try database.run("""
                DELETE FROM apps WHERE key NOT IN (SELECT app FROM events) AND key NOT IN (SELECT app FROM traffic)
                """)
        }
    }

    public func clearHistory() throws {
        try database.execute("DELETE FROM events; DELETE FROM traffic; DELETE FROM apps; VACUUM;")
    }
}

/// Totals for one time range, ready for display.
public struct TrafficSummary: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var key: String
        public var bytesIn: UInt64
        public var bytesOut: UInt64
        public var id: String { key }
        public var total: UInt64 { bytesIn + bytesOut }
    }

    public struct Bar: Codable, Equatable, Sendable {
        public var bytesIn: UInt64 = 0
        public var bytesOut: UInt64 = 0
    }

    public var bytesIn: UInt64 = 0
    public var bytesOut: UInt64 = 0
    public var decisions: [Decision: Int] = [:]
    public var incoming = 0
    /// Every app with traffic, busiest first.
    public var apps: [Entry] = []
    public var identities: [String: AppIdentity] = [:]
    public var destinations: [Entry] = []
    public var countries: [Entry] = []
    public var history: [Bar] = []

    public init() {}
}

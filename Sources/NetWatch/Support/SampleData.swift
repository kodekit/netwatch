import Foundation
import NetWatchCore

/// Answers like the agent, with invented traffic, for screenshots and interface work.
/// Start the dashboard with `-SampleData YES`. It never touches real history, and the status bar says what is showing.
actor SampleAgent: AgentClient {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "SampleData") }

    private var store: Store?
    private var pipeline: ActivityPipeline?
    private var preferences = { var sample = Preferences(); sample.hasCompletedSetup = true; return sample }()

    @MainActor func start() {}

    func send(_ request: AgentRequest) async throws -> AgentReply {
        let (store, pipeline) = try await loaded()
        var activity: ActivitySnapshot?, events: [Connection]?
        switch request {
        case .observe(let seconds, let bars): activity = try await pipeline.snapshot(since: .now.addingTimeInterval(-seconds), bars: bars)
        case .events(let seconds): events = try await store.events(since: .now.addingTimeInterval(-seconds))
        case .saveRule(let rule): try await store.save(rule)
        case .deleteRule(let id): try await store.deleteRule(id)
        case .setPreferences(let new): preferences = new
        default: break
        }
        return AgentReply(build: "", preferences: preferences, rules: try await store.rules(), firewall: .off, opensAtLogin: false,
                          activity: activity, events: events)
    }

    private func loaded() async throws -> (Store, ActivityPipeline) {
        if let store, let pipeline { return (store, pipeline) }
        let store = try Store(url: nil), locator = GeoLocator.bundled(in: Bundle.main.resourceURL, cityDatabase: nil)
        let pipeline = ActivityPipeline(store: store, locator: locator)
        (self.store, self.pipeline) = (store, pipeline)
        try await pipeline.ingest(reports: SampleData.load(into: store, locator: locator), isBaseline: true)
        return (store, pipeline)
    }
}

nonisolated enum SampleData {
    private struct App { var name: String; var path: String; var key: String; var traffic: [(host: String, address: String, mb: Double)] }

    private static let apps = [
        App(name: "Safari", path: "/Applications/Safari.app", key: "apple/com.apple.Safari", traffic: [
            ("en.wikipedia.org", "185.15.59.224", 42), ("www.bbc.co.uk", "212.58.236.1", 88),
            ("www.lemonde.fr", "193.252.117.1", 23), ("ads.example", "91.198.174.192", 0)]),
        App(name: "Mail", path: "/System/Applications/Mail.app", key: "apple/com.apple.mail", traffic: [
            ("imap.gmx.net", "212.227.17.168", 12)]),
        App(name: "Music", path: "/System/Applications/Music.app", key: "apple/com.apple.Music", traffic: [
            ("aod.itunes.apple.com", "17.253.144.10", 260)]),
        App(name: "App Store", path: "/System/Applications/App Store.app", key: "apple/com.apple.AppStore", traffic: [
            ("osxapps.itunes.apple.com", "17.253.53.207", 510)]),
        App(name: "Terminal", path: "/System/Applications/Utilities/Terminal.app", key: "apple/com.apple.Terminal", traffic: [
            ("ftp.jaist.ac.jp", "150.65.7.130", 64), ("mirror.aarnet.edu.au", "202.158.214.106", 31)]),
        App(name: "Weather", path: "/System/Applications/Weather.app", key: "apple/com.apple.weather", traffic: [
            ("api.met.no", "157.249.81.141", 1.4)]),
        App(name: "TextEdit", path: "/System/Applications/TextEdit.app", key: "apple/com.apple.TextEdit", traffic: [
            ("tracker.example", "200.160.2.3", 0)]),
        App(name: "softwareupdated", path: "/usr/libexec/softwareupdated", key: "apple/com.apple.softwareupdated", traffic: [
            ("swcdn.apple.com", "17.253.144.10", 120)]),
    ]

    static let rules = [
        Rule(appKey: "apple/com.apple.Music", appName: "Music", action: .allow),
        Rule(appKey: "apple/com.apple.TextEdit", appName: "TextEdit", action: .block),
        Rule(appKey: "apple/com.apple.Safari", appName: "Safari", destination: .domain("ads.example"), action: .block),
        Rule(destination: .domain("met.no"), action: .allow),
    ]

    /// Connections and a day of matching history.
    static func load(into store: Store, locator: GeoLocator?) async throws -> [Connection] {
        for rule in rules { try await store.save(rule) }
        let engine = RuleEngine(policy: FirewallPolicy(mode: .firewall, defaultAction: .ask, allowsAppleSoftware: false, rules: rules))
        var random = SeededGenerator(state: 7)
        var connections: [Connection] = []
        for (index, app) in apps.enumerated() {
            let identity = AppIdentity(key: app.key, name: app.name, path: app.path, isSystemService: app.path.hasPrefix("/usr"))
            for (offset, item) in app.traffic.enumerated() {
                var connection = Connection(
                    id: "sample-\(index)-\(offset)", app: identity, pid: Int32(400 + index), transport: .tcp, direction: .outgoing,
                    localPort: 50_000, remoteAddress: IPAddress(item.address), remoteHost: item.host, remotePort: 443,
                    firstSeen: .now.addingTimeInterval(-600), lastSeen: .now)
                let evaluation = engine.evaluate(connection.flow)
                connection.reason = evaluation.reason
                connection.decision = switch evaluation.verdict { case .allow: .allowed; case .block: .blocked; case .ask: .unconfirmed }
                connection.isOpen = connection.decision != .blocked
                if connection.isOpen {
                    connection.bytesIn = UInt64(item.mb * 1_000_000)
                    connection.bytesOut = UInt64(item.mb * 60_000)
                }
                connections.append(connection)
            }
        }
        connections.append(Connection(
            id: "sample-in", app: AppIdentity(key: "apple/com.apple.sshd", name: "sshd", path: "/usr/sbin/sshd", isSystemService: true),
            pid: 90, transport: .tcp, direction: .incoming, localPort: 22, remoteAddress: IPAddress("196.25.1.200"), remotePort: 51_515,
            decision: .allowed, reason: "Default: Apple software", firstSeen: .now, bytesIn: 220_000, bytesOut: 910_000))

        for step in 0..<30 {
            let date = Date.now.addingTimeInterval(Double(step - 29) * 120)
            let share = Double.random(in: 0.2...1.8, using: &random) / 30
            let traffic = connections.filter { $0.bytesIn > 0 }.map { c in
                TrafficDelta(app: c.app, destination: c.destination,
                             country: c.remoteAddress.flatMap { locator?.place(for: $0)?.countryCode },
                             bytesIn: UInt64(Double(c.bytesIn) * share), bytesOut: UInt64(Double(c.bytesOut) * share * 4))
            }
            try await store.record(step == 29 ? connections : [], traffic: traffic, country: { c in
                c.remoteAddress.flatMap { locator?.place(for: $0)?.countryCode }
            }, at: date)
        }
        return connections
    }

    /// Repeatable, so screenshots are comparable between versions (SplitMix64).
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }
}

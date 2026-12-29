import Foundation
import Testing
@testable import NetWatchCore

@Suite struct NettopParserTests {
    /// Shortened output of `nettop -L 1 -x -n -J interface,state,bytes_in,bytes_out` on macOS 26.7.3.
    private static let sample = """
        ,interface,state,bytes_in,bytes_out,
        launchd.1,,,0,0,
        tcp4 *:22<->*:*,,Listen,,,
        tcp4 192.168.64.7:22<->203.0.114.9:50000,en0,Established,10,20,
        syspolicyd.221,,,9533,5653,
        quic4 192.168.64.7:52783<->17.248.194.67:443,en0,,9533,5653,
        Odd, name.1.42,,,5,6,
        tcp6 2001:db8::7.50123<->2606:4700::1111.443,en0,Established,5,6,
        udp6 *.5353<->*.*,en0,,4228,4228,

        """

    @Test func parsesASample() {
        let samples = NettopParser.parse(Self.sample)
        #expect(samples.map(\.processName) == ["launchd", "syspolicyd", "Odd, name.1"])
        #expect(samples.map(\.pid) == [1, 221, 42])
        #expect(samples.map(\.direction) == [.incoming, .outgoing, .outgoing])
        #expect(samples.map(\.transport) == [.tcp, .udp, .tcp])
        #expect(samples.last?.remoteAddress == IPAddress("2606:4700::1111"))
        #expect(samples.last?.remotePort == 443)
        #expect(samples.map(\.bytesIn) == [10, 9533, 5])
        #expect(samples.map(\.bytesOut) == [20, 5653, 6])
    }

    @Test(arguments: ["", "\n\n", "garbage", ",,,,,,", "tcp4 1.2.3.4:5<->6.7.8.9:10,en0,Established,1,2,", "x.1,,,0,0,\ntcp4 <->,,,,,"])
    func ignoresMalformedInput(text: String) {
        #expect(NettopParser.parse(text).isEmpty)
    }
}

@Suite struct ConnectionTrackerTests {
    private func connection(_ id: String, bytesIn: UInt64, isOpen: Bool = true) -> Connection {
        Connection(id: id, app: AppIdentity(key: "T/a", name: "A", path: ""), pid: 1, transport: .tcp, direction: .outgoing,
                   remoteAddress: IPAddress("8.8.8.8"), remotePort: 443, firstSeen: .now, bytesIn: bytesIn, isOpen: isOpen)
    }

    @Test func countsOnlyNewTraffic() {
        var tracker = ConnectionTracker()
        #expect(tracker.apply([connection("a", bytesIn: 500)], isBaseline: true).isEmpty)
        #expect(tracker.apply([connection("a", bytesIn: 700), connection("b", bytesIn: 30)]).map(\.bytesIn) == [200, 30])
        #expect(tracker.apply([connection("a", bytesIn: 600)]).isEmpty)
        #expect(tracker.connections["a"]?.bytesIn == 700)
    }

    @Test func closesMissingConnectionsOnceAndStaysBounded() {
        var tracker = ConnectionTracker(limit: 2)
        _ = tracker.apply([connection("a", bytesIn: 1), connection("b", bytesIn: 1)])
        #expect(tracker.closeAll(except: ["b"], at: .now).map(\.id) == ["a"])
        #expect(tracker.closeAll(except: ["b"], at: .now).isEmpty)
        _ = tracker.apply([connection("c", bytesIn: 1)])
        #expect(Set(tracker.connections.keys) == ["b", "c"])
    }

    @Test func namesConnectionsAfterTheirProcessEnded() {
        var tracker = ConnectionTracker()
        _ = tracker.apply([connection("a", bytesIn: 1)])
        let app = AppIdentity(key: "path:/bin/a", name: "a", path: "/bin/a")
        #expect(tracker.identify([2: app]).isEmpty && tracker.identify([1: .unknown]).isEmpty)
        #expect(tracker.identify([1: app]) == ["a"] && tracker.connections["a"]?.app == app)
        #expect(tracker.identify([1: app]).isEmpty)
    }
}

@Suite struct StoreTests {
    private let app = AppIdentity(key: "T/a", name: "A", path: "/A.app")

    private func connection(_ id: String, _ decision: Decision, at date: Date = .now, host: String = "example.com") -> Connection {
        Connection(id: id, app: app, pid: 1, transport: .tcp, direction: .outgoing, remoteAddress: IPAddress("8.8.8.8"),
                   remoteHost: host, remotePort: 443, decision: decision, firstSeen: date)
    }

    @Test func summarisesTraffic() async throws {
        let store = try Store(url: nil)
        let delta = TrafficDelta(app: app, destination: "example.com", country: "US", bytesIn: 100, bytesOut: 10)
        try await store.record([connection("1", .allowed), connection("2", .blocked)], traffic: [delta], country: { _ in "US" })
        try await store.record([], traffic: [delta], country: { _ in nil })
        try await store.record([], traffic: [delta], country: { _ in nil }, at: .now.addingTimeInterval(-7_200))

        let hour = try await store.summary(since: .now.addingTimeInterval(-3_600), bars: 30)
        #expect(hour.bytesIn == 200 && hour.bytesOut == 20)
        #expect(hour.decisions == [.allowed: 1, .blocked: 1])
        #expect(hour.countries.map(\.key) == ["US"])
        #expect(hour.identities["T/a"]?.name == "A")
        #expect(hour.history.count == 30 && hour.history.reduce(0) { $0 + $1.bytesIn } == 200)
        #expect(try await store.summary(since: .now.addingTimeInterval(-86_400), bars: 30).bytesIn == 300)
    }

    @Test func rulesAndHistorySurviveReopening() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "test.sqlite")
        let rule = Rule(appKey: "T/a", appName: "A", action: .block, createdAt: Date(timeIntervalSince1970: 1_000))
        do {
            let store = try Store(url: url)
            try await store.save(rule)
            try await store.record([connection("1", .blocked)], traffic: [], country: { _ in nil })
        }
        let store = try Store(url: url)
        #expect(try await store.rules() == [rule])
        #expect(try await store.events(since: .distantPast).map(\.id) == ["1"])
        try await store.deleteRule(rule.id)
        #expect(try await store.rules().isEmpty)
    }

    @Test func pruningRemovesOnlyOldHistory() async throws {
        let store = try Store(url: nil)
        try await store.record([connection("old", .allowed, at: .now.addingTimeInterval(-90_000)), connection("new", .allowed)],
                               traffic: [], country: { _ in nil })
        try await store.prune(olderThan: .now.addingTimeInterval(-86_400))
        #expect(try await store.events(since: .distantPast).map(\.id) == ["new"])
        try await store.clearHistory()
        #expect(try await store.events(since: .distantPast).isEmpty)
    }

    @Test func exportEscapesHostileText() throws {
        let csv = Exporter.csv([connection("1", .allowed, host: "=HYPERLINK(\"x\"),y")])
        #expect(csv.contains("\"'=HYPERLINK(\"\"x\"\"),y\""))
        #expect(csv.split(separator: "\r\n").count == 2)
        #expect(try Exporter.json([connection("1", .allowed)]).isEmpty == false)
    }
}

@Suite struct AppResolverTests {
    @Test func identifiesARunningAppleProcess() {
        let app = AppResolver().identity(pid: 1, fallbackName: "launchd")
        #expect(app.key == "apple/com.apple.xpc.launchd")
        #expect(app.isSystemService && app.isAppleSigned)
    }

    @Test func attributesHelpersToTheOutermostApp() {
        let helper = "/Applications/A.app/Contents/Frameworks/B Helper.app/Contents/MacOS/B Helper"
        #expect(AppResolver.outermostBundle(containing: helper) == "/Applications/A.app")
        #expect(AppResolver.outermostBundle(containing: "/usr/bin/curl") == nil)
    }
}

import Foundation
import Testing
@testable import NetWatchCore

@Suite struct AgentTests {
    private let path = "/tmp/netwatch-test-\(UUID().uuidString.prefix(8))"

    @Test func messagesTravelBothWays() async throws {
        let server = try MessageServer(path: path) { Data($0.reversed()) }
        defer { server.stop() }
        let client = MessageClient(path: path)
        // Larger than a socket buffer, and empty.
        for size in [3, 5_000_000, 0] {
            let message = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
            #expect(try await client.request(message) == Data(message.reversed()))
        }
    }

    @Test func onlyTheUserCanOpenTheSocket() throws {
        let server = try MessageServer(path: path) { $0 }
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func clientReconnectsToARestartedAgent() async throws {
        let first = try MessageServer(path: path) { _ in Data("first".utf8) }
        let client = MessageClient(path: path)
        #expect(try await client.request(Data()) == Data("first".utf8))
        first.stop()
        await #expect(throws: (any Error).self) { try await MessageClient(path: path).request(Data()) }
        let second = try MessageServer(path: path) { _ in Data("second".utf8) }
        defer { second.stop() }
        #expect(try await MessageClient(path: path).request(Data()) == Data("second".utf8))
    }

    @Test func requestsAndRepliesSurviveEncoding() throws {
        let rule = Rule(appKey: "apple/com.apple.Safari", appName: "Safari", action: .block)
        let request = try JSONDecoder().decode(AgentRequest.self, from: JSONEncoder().encode(AgentRequest.saveRule(rule)))
        guard case .saveRule(rule) = request else { Issue.record("Got \(request)"); return }

        var summary = TrafficSummary()
        summary.decisions = [.blocked: 4]
        let reply = AgentReply(build: "7", preferences: Preferences(), rules: [rule], firewall: .failed("No password"),
                               opensAtLogin: true, rates: ["a": Rate(bytesIn: 1.5)], activity: ActivitySnapshot(summary: summary))
        let decoded = try JSONDecoder().decode(AgentReply.self, from: JSONEncoder().encode(reply))
        #expect(decoded.rules == [rule])
        #expect(decoded.firewall == .failed("No password"))
        #expect(decoded.activity?.summary == summary)
        #expect(decoded.rates == reply.rates)
    }

    @Test func modeIsMonitorOnlyWithoutAHelper() {
        var preferences = Preferences()
        preferences.mode = .firewall
        #expect(OperatingMode(state: .off, preferences: preferences) == .monitor)
        #expect(OperatingMode(state: .running, preferences: preferences) == .firewall)
        #expect(FirewallStatus(state: .running, preferences: preferences).isEnforcing)
        preferences.isPaused = true
        #expect(OperatingMode(state: .running, preferences: preferences) == .paused)
        #expect(!FirewallStatus(state: .running, preferences: preferences).isEnforcing)
    }

    @Test func settingARuleAgainReusesIt() {
        let app = AppIdentity(key: "path:/bin/x", name: "x", path: "/bin/x")
        let first = [Rule]().appRule(for: app, action: .allow, lifetime: .always)
        let second = [first].appRule(for: app, action: .block, lifetime: .untilQuit)
        #expect(second.id == first.id)
        #expect(second.action == .block)
    }
}

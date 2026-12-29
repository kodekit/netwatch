import Foundation
import Testing
@testable import NetWatchCore

@Suite struct RuleEngineTests {
    private let safari = "apple/com.apple.Safari"

    private func flow(app: String? = nil, address: String = "93.184.216.34", host: String? = nil, port: UInt16 = 443,
                      transport: TransportProtocol = .tcp, direction: FlowDirection = .outgoing, apple: Bool = false) -> FlowDescription {
        FlowDescription(appKey: app ?? safari, isAppleSigned: apple, address: IPAddress(address), host: host,
                        port: port, transport: transport, direction: direction)
    }

    private func engine(_ rules: [Rule], mode: FirewallPolicy.Mode = .firewall, paused: Bool = false,
                        fallback: FirewallPolicy.DefaultAction = .ask, apple: Bool = false) -> RuleEngine {
        RuleEngine(policy: FirewallPolicy(mode: mode, isPaused: paused, defaultAction: fallback, allowsAppleSoftware: apple, rules: rules))
    }

    @Test func moreSpecificRuleWins() throws {
        let network = Destination.network(try #require(CIDR("93.184.0.0/16")))
        let ladder = [
            Rule(port: 443, action: .allow),
            Rule(appKey: safari, action: .block),
            Rule(appKey: safari, port: 443, action: .allow),
            Rule(destination: network, action: .block),
            Rule(appKey: safari, destination: network, action: .allow),
            Rule(appKey: safari, destination: network, port: 443, action: .block),
        ]
        // Each added rule is more specific than all before it, whatever the order they are stored in.
        for count in 1...ladder.count {
            let expected: Evaluation.Verdict = ladder[count - 1].action == .allow ? .allow : .block
            #expect(engine(Array(ladder.prefix(count))).evaluate(flow()).verdict == expected)
            #expect(engine(ladder.prefix(count).reversed()).evaluate(flow()).verdict == expected)
        }
    }

    @Test func blockWinsTies() {
        let allow = Rule(appKey: safari, action: .allow, createdAt: .distantPast)
        let block = Rule(appKey: safari, action: .block)
        #expect(engine([allow, block]).evaluate(flow()).ruleID == block.id)
        #expect(engine([block, allow]).evaluate(flow()).ruleID == block.id)
    }

    @Test func defaultsApplyWithoutRules() {
        #expect(engine([]).evaluate(flow()).verdict == .ask)
        #expect(engine([], fallback: .block).evaluate(flow()).verdict == .block)
        #expect(engine([], fallback: .block, apple: true).evaluate(flow(apple: true)).verdict == .allow)
        #expect(engine([], fallback: .block, apple: true).evaluate(flow(apple: false)).verdict == .block)
    }

    @Test func newAppsAreAskedAbout() {
        var preferences = Preferences()
        #expect(!preferences.policy(rules: []).isEnforced)
        preferences.mode = .firewall
        #expect(RuleEngine(policy: preferences.policy(rules: [])).evaluate(flow()).verdict == .ask)
        #expect(RuleEngine(policy: preferences.policy(rules: [Rule(appKey: safari, action: .allow)])).evaluate(flow()).verdict == .allow)
    }

    @Test func onlyOldSettingsMoveToAsk() throws {
        func decoded(_ json: String) throws -> Preferences { try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)) }
        #expect(try decoded(#"{"mode":"firewall","defaultAction":"ask"}"#).defaultAction == .ask)
        let old = try decoded(#"{"version":2,"mode":"firewall","defaultAction":"allow"}"#)
        #expect(old.defaultAction == .ask)
        #expect(old.mode == .firewall)
        #expect(try decoded(#"{"defaultAction":"block"}"#).defaultAction == .block)
        // Chosen after the update, so it stays.
        var chosen = old
        chosen.defaultAction = .allow
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(chosen)).defaultAction == .allow)
    }

    @Test func rulesOverrideTheAppleAllowance() {
        let block = Rule(appKey: safari, action: .block)
        #expect(engine([block], apple: true).evaluate(flow(apple: true)).verdict == .block)
    }

    @Test func pauseMonitorAndLoopbackNeverBlock() {
        let block = Rule(action: .block)
        #expect(engine([block], paused: true).evaluate(flow()).verdict == .allow)
        #expect(engine([block], mode: .monitor).evaluate(flow()).verdict == .allow)
        #expect(engine([block]).evaluate(flow(address: "127.0.0.1")).verdict == .allow)
        #expect(engine([block]).evaluate(flow()).verdict == .block)
    }

    @Test func disabledAndOtherAppsRulesAreIgnored() {
        let rules = [Rule(appKey: safari, action: .block, isEnabled: false), Rule(appKey: "TEAM/other", action: .block)]
        #expect(engine(rules).evaluate(flow()).verdict == .ask)
    }

    @Test func domainRulesCoverSubdomainsOnly() throws {
        let rule = Rule(destination: try #require(Destination(userInput: "*.Example.com")), action: .block)
        let engine = engine([rule], fallback: .allow)
        #expect(engine.evaluate(flow(host: "example.com")).verdict == .block)
        #expect(engine.evaluate(flow(host: "CDN.example.com.")).verdict == .block)
        #expect(engine.evaluate(flow(host: "badexample.com")).verdict == .allow)
        #expect(engine.evaluate(flow(host: nil)).verdict == .allow)
    }

    @Test func protocolAndDirectionMustMatch() {
        let rule = Rule(port: 53, transport: .udp, direction: .outgoing, action: .block)
        let engine = engine([rule], fallback: .allow)
        #expect(engine.evaluate(flow(port: 53, transport: .udp)).verdict == .block)
        #expect(engine.evaluate(flow(port: 53, transport: .tcp)).verdict == .allow)
        #expect(engine.evaluate(flow(port: 53, transport: .udp, direction: .incoming)).verdict == .allow)
    }

    @Test(arguments: [("", "Any destination"), ("10.0.0.0/8", "10.0.0.0/8"), ("1.1.1.1", "1.1.1.1"), ("Example.COM.", "example.com")])
    func destinationInput(input: String, label: String) {
        #expect(Destination(userInput: input)?.label == label)
    }

    @Test(arguments: ["10.0.0.0/33", "300.1.1.1", "exa mple.com", "https://example.com/", "a..b"])
    func invalidDestinationInput(input: String) {
        #expect(Destination(userInput: input) == nil)
    }

    @Test func policySurvivesEncoding() throws {
        let policy = FirewallPolicy(mode: .firewall, rules: [
            Rule(appKey: safari, destination: .network(try #require(CIDR("2001:db8::/32"))), port: 443, action: .block),
            Rule(destination: .domain("example.com"), action: .allow, lifetime: .untilQuit),
        ])
        #expect(try JSONDecoder().decode(FirewallPolicy.self, from: JSONEncoder().encode(policy)) == policy)
    }
}

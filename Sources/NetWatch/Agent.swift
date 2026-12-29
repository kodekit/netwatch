import AppKit
import NetWatchCore
import ServiceManagement
import os

/// The part of NetWatch that always runs: records traffic, keeps the rules, talks to the firewall helper
/// and answers the dashboard. `ActivityPipeline` does the work off the main thread.
final class Agent {
    private(set) var preferences = Preferences.load()
    private(set) var rules: [Rule] = []
    /// Bytes per second by app key.
    private(set) var rates: [String: Rate] = [:]
    /// Connections held by the helper until the user answers.
    private(set) var questions: [Connection] = [] {
        didSet { onQuestionsChanged?() }
    }
    private(set) var locator: GeoLocator?
    private var problem: String?

    let firewall = FirewallController()
    /// Speed, mode or firewall state changed.
    var onChange: (() -> Void)?
    var onQuestionsChanged: (() -> Void)?

    private let store: Store
    private var pipeline: ActivityPipeline
    private let hostNames = HostNameLookup()
    private var server: MessageServer?
    private var monitorTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    /// When the dashboard last asked for activity. It only does while its window is on screen.
    private var lastObserved = Date.distantPast
    private static let log = Logger(subsystem: Identifiers.app, category: "agent")
    private static let folder = URL.applicationSupportDirectory.appending(path: "NetWatch")
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    init() {
        do {
            store = try Store(url: Self.folder.appending(path: "netwatch.sqlite"))
        } catch {
            problem = "History cannot be saved: \(error)"
            do { store = try Store(url: nil) } catch { fatalError("SQLite is unavailable: \(error)") }
        }
        locator = GeoLocator.bundled(in: Bundle.main.resourceURL, cityDatabase: preferences.cityDatabase)
        pipeline = ActivityPipeline(store: store, locator: locator)
    }

    // MARK: - Lifecycle

    func start() async {
        await attempt {
            rules = try await store.rules()
            removeExpiredRules()
        }
        await pipeline.setPolicy(policy)
        do {
            server = try MessageServer(path: AgentAddress.path) { [weak self] message in
                await self?.reply(to: message) ?? Data()
            }
        } catch {
            Self.log.error("\(error)")
        }

        firewall.link.onReport = { [weak self] reports in
            guard let self else { return }
            Task { await self.attempt { try await self.pipeline.ingest(reports: reports) }; self.settleQuestions(reports) }
        }
        firewall.link.onAsk = { [weak self] in self?.questions.append($0) }
        firewall.policy = { [weak self] in self?.policy ?? FirewallPolicy() }
        firewall.onChange = { [weak self] in self?.firewallChanged() }
        startMonitor()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier
                Task { @MainActor in self?.appQuit(bundleID: bundleID) }
            }
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.prune()
                try? await Task.sleep(for: .seconds(3_600))
            }
        }
        await firewall.connect()
    }

    func stop() {
        monitorTask?.cancel()
        maintenanceTask?.cancel()
        firewall.link.disconnect()
        server?.stop()
    }

    func quit() {
        Dashboard.close()
        NSApp.terminate(nil)
    }

    private func firewallChanged() {
        if !firewall.isConnected { questions.removeAll() }
        let isConnected = firewall.isConnected
        Task { await pipeline.setFirewall(isConnected: isConnected) }
        onChange?()
    }

    /// Traffic volumes always come from the monitor; the helper adds the decisions.
    private func startMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self, pipeline] in
            while !Task.isCancelled {
                await self?.attempt { try await pipeline.ingest(samples: NettopSource.sample()) }
                await self?.sampled()
                // Totals are cumulative, so sampling less often while hidden loses no traffic of open connections.
                try? await Task.sleep(for: .seconds(self?.isObserved == true ? 2 : 5))
            }
        }
    }

    private var isObserved: Bool { Date.now.timeIntervalSince(lastObserved) < 5 }

    private func sampled() async {
        let new = await pipeline.takeRates()
        if new != rates { rates = new; onChange?() }
        guard isObserved && preferences.looksUpHostNames else { return }
        for (address, name) in await hostNames.names(for: await pipeline.unnamedAddresses) { await pipeline.setHost(name, for: address) }
    }

    private func prune() async {
        let cutoff = Date.now.addingTimeInterval(-Double(preferences.retentionDays) * 86_400)
        await attempt { try await store.prune(olderThan: cutoff) }
    }

    /// Keeps a failure for the dashboard instead of hiding it.
    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            Self.log.error("\(error)")
            problem = "\(error)"
        }
    }

    // MARK: - Dashboard

    private func reply(to message: Data) async -> Data {
        var activity: ActivitySnapshot?, events: [Connection]?
        do {
            switch try JSONDecoder().decode(AgentRequest.self, from: message) {
            case .observe(let seconds, let bars):
                lastObserved = .now
                activity = try await pipeline.snapshot(since: .now.addingTimeInterval(-seconds), bars: bars)
            case .setPreferences(let new): setPreferences(new)
            case .setMode(let mode): setMode(mode)
            case .saveRule(let rule): save(rule)
            case .deleteRule(let id): delete(id)
            case .removeHelper: Task { await firewall.remove() }
            case .setOpensAtLogin(let opens):
                if opens { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
            case .clearHistory:
                try await store.clearHistory()
                await pipeline.reset()
            case .events(let seconds): events = try await store.events(since: .now.addingTimeInterval(-seconds))
            case .dismissProblem: problem = nil
            case .quit: Task { NSApp.terminate(nil) }
            }
        } catch {
            Self.log.error("\(error)")
            problem = "\(error)"
        }
        let reply = AgentReply(build: Self.build, preferences: preferences, rules: rules, firewall: firewall.state,
                               opensAtLogin: SMAppService.mainApp.status == .enabled, problem: problem, rates: rates,
                               activity: activity, events: events)
        return await Self.encode(reply)
    }

    @concurrent private static func encode(_ reply: AgentReply) async -> Data {
        (try? JSONEncoder().encode(reply)) ?? Data()
    }

    // MARK: - Settings

    private var policy: FirewallPolicy { preferences.policy(rules: rules) }

    /// Switching to the firewall installs the helper when it is missing. macOS then asks for the password.
    func setMode(_ mode: OperatingMode) {
        var new = preferences
        new.mode = mode == .monitor ? .monitor : .firewall
        new.isPaused = mode == .paused
        setPreferences(new)
        switch (mode, firewall.state) {
        case (.firewall, .off), (.firewall, .outdated), (.firewall, .failed): Task { await firewall.install() }
        // Clears the message of an installation that did not happen.
        case (.monitor, .failed): Task { await firewall.connect() }
        default: break
        }
    }

    private func setPreferences(_ new: Preferences) {
        let old = preferences
        guard new != old else { return }
        preferences = new
        new.save()
        if policy != old.policy(rules: rules) { sendPolicy() }
        if new.retentionDays != old.retentionDays { Task { await prune() } }
        if new.cityDatabase != old.cityDatabase {
            locator = GeoLocator.bundled(in: Bundle.main.resourceURL, cityDatabase: new.cityDatabase)
            pipeline = ActivityPipeline(store: store, locator: locator)
            Task { await pipeline.setPolicy(policy) }
            startMonitor()
            // The helper sends its decisions again to a new pipeline.
            Task { await firewall.connect() }
        }
        onChange?()
    }

    private func sendPolicy() {
        let policy = policy
        firewall.link.send(policy)
        Task { await pipeline.setPolicy(policy) }
    }

    // MARK: - Rules

    private func save(_ rule: Rule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.insert(rule, at: 0) }
        sendPolicy()
        Task { await attempt { try await store.save(rule) } }
    }

    private func delete(_ id: Rule.ID) {
        rules.removeAll { $0.id == id }
        sendPolicy()
        Task { await attempt { try await store.deleteRule(id) } }
    }

    /// "Until quit" rules end with their app, including apps that quit while NetWatch was closed.
    private func removeExpiredRules() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for rule in rules where rule.lifetime == .untilQuit {
            if !running.contains(where: { rule.appKey?.hasSuffix("/" + $0) == true }) { delete(rule.id) }
        }
    }

    private func appQuit(bundleID: String?) {
        guard let bundleID else { return }
        for rule in rules where rule.lifetime == .untilQuit && rule.appKey?.hasSuffix("/" + bundleID) == true { delete(rule.id) }
    }

    // MARK: - Questions

    enum Answer {
        case always, untilQuit, once

        /// Only apps with a bundle announce that they quit.
        static func available(for app: AppIdentity) -> [Answer] {
            app.path.hasSuffix(".app") ? [.always, .untilQuit, .once] : [.always, .once]
        }

        var title: String {
            switch self {
            case .always: "Always"
            case .untilQuit: "Until it quits"
            case .once: "Just this time"
            }
        }
    }

    func answer(_ question: Connection, _ action: RuleAction, _ scope: Answer) {
        let app = question.app
        let same = questions.filter { $0.app.key == app.key }
        if scope != .once {
            save(rules.appRule(for: app, action: action, lifetime: scope == .always ? .always : .untilQuit))
        }
        for flow in same { firewall.link.resolve(flow.id, allow: action == .allow) }
        questions.removeAll { $0.app.key == app.key }
    }

    /// Drops questions the helper has already settled, for example after the hold time ran out.
    private func settleQuestions(_ reports: [Connection]) {
        let settled = Set(reports.filter { $0.decision != .unconfirmed }.map(\.id))
        if questions.contains(where: { settled.contains($0.id) }) { questions.removeAll { settled.contains($0.id) } }
    }
}

import AppKit
import NetWatchCore
import Observation
import os

enum TimeRange: String, CaseIterable, Identifiable {
    case hour = "Hour", day = "Day", week = "Week"

    var id: Self { self }
    var seconds: TimeInterval {
        switch self {
        case .hour: 3_600
        case .day: 86_400
        case .week: 604_800
        }
    }
    var label: String {
        switch self {
        case .hour: "Last hour"
        case .day: "Last 24 hours"
        case .week: "Last 7 days"
        }
    }
}

enum Selection: Hashable {
    case app(String)
    case place(String)
    case connection(String)
}

enum StateFilter: String, CaseIterable, Identifiable {
    case all = "All", allowed = "Allowed", blocked = "Blocked", ask = "Ask"
    var id: Self { self }
}

/// Which connections the map shows.
enum MapFilter: String, CaseIterable, Identifiable {
    case all = "All", allowed = "Allowed", blocked = "Blocked", incoming = "Incoming"
    var id: Self { self }

    func includes(_ connection: Connection) -> Bool {
        switch self {
        case .all: true
        case .allowed: connection.decision == .allowed
        case .blocked: connection.decision == .blocked
        case .incoming: connection.direction == .incoming
        }
    }
}

/// One line in the application list.
struct AppRow: Identifiable, Equatable {
    var app: AppIdentity
    var bytesIn: UInt64 = 0
    var bytesOut: UInt64 = 0
    var openConnections = 0
    var rate = Rate()
    /// The app-wide rule, if there is one.
    var rule: Rule?
    var id: String { app.key }
}

/// State for the whole interface. Work happens in `ActivityPipeline`; this only publishes results.
@Observable
final class AppModel {
    // MARK: Published state

    var preferences: Preferences {
        didSet { preferencesChanged(from: oldValue) }
    }
    private(set) var rules: [Rule] = []
    private(set) var connections: [Connection] = []
    private(set) var summary = TrafficSummary()
    private(set) var rows: [AppRow] = []
    private(set) var totalRate = Rate()
    /// Flows held by the filter until the user answers.
    private(set) var questions: [Connection] = [] {
        didSet { onQuestionsChanged?() }
    }
    private(set) var locator: GeoLocator?
    private(set) var errorMessage: String?

    var range = TimeRange.hour { didSet { refreshSoon() } }
    var selection: Selection?
    var search = ""
    var stateFilter = StateFilter.all
    var mapFilter = MapFilter.all

    let firewall = FirewallController()
    let isSample = SampleData.isRequested
    @ObservationIgnored var onQuestionsChanged: (() -> Void)?

    // MARK: Private

    @ObservationIgnored private let store: Store
    @ObservationIgnored private var pipeline: ActivityPipeline
    @ObservationIgnored private let hostNames = HostNameLookup()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?
    private static let log = Logger(subsystem: FilterIdentifiers.app, category: "model")
    private static let bars = 30
    static let dashboardID = "dashboard"

    init() {
        let preferences = Preferences.load()
        self.preferences = preferences
        let folder = URL.applicationSupportDirectory.appending(path: "NetWatch")
        var problem: String?
        if SampleData.isRequested {
            store = Self.temporaryStore()
        } else {
            do {
                store = try Store(url: folder.appending(path: "netwatch.sqlite"))
            } catch {
                problem = "History cannot be saved: \(error)"
                store = Self.temporaryStore()
            }
        }
        let locator = Self.makeLocator(cityDatabase: preferences.cityDatabase)
        self.locator = locator
        pipeline = ActivityPipeline(store: store, locator: locator)
        errorMessage = problem
    }

    private static func temporaryStore() -> Store {
        do { return try Store(url: nil) } catch { fatalError("SQLite is unavailable: \(error)") }
    }

    private static func makeLocator(cityDatabase: URL?) -> GeoLocator? {
        guard let countries = Bundle.main.url(forResource: "countries", withExtension: "json", subdirectory: "Geo"),
              let bundled = Bundle.main.url(forResource: "country", withExtension: "mmdb", subdirectory: "Geo") else { return nil }
        if let cityDatabase, let locator = try? GeoLocator(database: cityDatabase, countryPoints: countries) { return locator }
        return try? GeoLocator(database: bundled, countryPoints: countries)
    }

    // MARK: - Lifecycle

    func start() async {
        await attempt {
            if isSample {
                try await pipeline.ingest(reports: SampleData.load(into: store, locator: locator), isBaseline: true)
            }
            rules = try await store.rules()
            removeExpiredRules()
        }
        await pipeline.setPolicy(policy)
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshSoon() }
            }
        guard !isSample else { return }

        firewall.link?.onReport = { [weak self] reports in
            guard let self else { return }
            Task { await self.attempt { try await self.pipeline.ingest(reports: reports) }; self.settleQuestions(reports) }
        }
        firewall.link?.onAsk = { [weak self] in self?.questions.append($0) }
        firewall.link?.onDisconnect = { [weak self] in self?.reconnect() }
        firewall.onChange = { [weak self] in self?.chooseSource() }
        await firewall.refresh()
        chooseSource()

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
    }

    func stop() {
        monitorTask?.cancel()
        refreshTask?.cancel()
        maintenanceTask?.cancel()
        firewall.link?.disconnect()
    }

    /// The filter reports real decisions, so it replaces the monitor whenever it is running.
    private func chooseSource() {
        monitorTask?.cancel()
        monitorTask = nil
        Task {
            await pipeline.reset()
            if firewall.isRunning {
                firewall.link?.connect(policy: policy)
            } else {
                firewall.link?.disconnect()
                questions.removeAll()
                startMonitor()
            }
        }
    }

    private func startMonitor() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self, pipeline] in
            while !Task.isCancelled {
                await self?.attempt { try await pipeline.ingest(samples: NettopSource.sample()) }
                // Totals are cumulative, so sampling less often while hidden loses no traffic of open connections.
                try? await Task.sleep(for: .seconds(self?.isDashboardVisible == true ? 2 : 5))
            }
        }
    }

    private func reconnect() {
        questions.removeAll()
        Task {
            try? await Task.sleep(for: .seconds(2))
            await firewall.refresh()
            if firewall.isRunning { firewall.link?.connect(policy: policy) }
        }
    }

    // MARK: - Refresh

    /// History is only read while the dashboard is on screen, not merely open.
    private var isDashboardVisible: Bool {
        NSApp.windows.contains { $0.identifier?.rawValue == Self.dashboardID && $0.occlusionState.contains(.visible) }
    }

    private func refreshSoon() {
        Task { await refresh() }
    }

    func refresh() async {
        if !isSample {
            let rates = await pipeline.takeRates()
            totalRate = rates.values.reduce(into: Rate()) { $0.bytesIn += $1.bytesIn; $0.bytesOut += $1.bytesOut }
            appRates = rates
        }
        guard isDashboardVisible else { return }
        await attempt {
            let snapshot = try await pipeline.snapshot(since: .now.addingTimeInterval(-range.seconds), bars: Self.bars)
            if connections != snapshot.connections { connections = snapshot.connections }
            if summary != snapshot.summary { summary = snapshot.summary }
            rebuildRows()
        }
        if preferences.looksUpHostNames, !isSample { await lookUpNames() }
    }

    @ObservationIgnored private var appRates: [String: Rate] = [:]

    private func rebuildRows() {
        var byKey: [String: AppRow] = [:]
        for entry in summary.apps {
            guard let app = summary.identities[entry.key] else { continue }
            byKey[entry.key] = AppRow(app: app, bytesIn: entry.bytesIn, bytesOut: entry.bytesOut)
        }
        for connection in connections {
            var row = byKey[connection.app.key] ?? AppRow(app: connection.app)
            row.openConnections += connection.isOpen ? 1 : 0
            byKey[connection.app.key] = row
        }
        for rule in rules where rule.isAppWide && rule.isEnabled {
            guard let key = rule.appKey else { continue }
            let app = summary.identities[key] ?? AppIdentity(key: key, name: rule.appName ?? key, path: "")
            byKey[key, default: AppRow(app: app)].rule = rule
        }
        for (key, rate) in appRates { byKey[key]?.rate = rate }
        let sorted = byKey.values.sorted {
            let (a, b) = ($0.bytesIn + $0.bytesOut, $1.bytesIn + $1.bytesOut)
            return a != b ? a > b : ($0.app.name, $0.id) < ($1.app.name, $1.id)
        }
        if sorted != rows { rows = sorted }
    }

    private func lookUpNames() async {
        let unnamed = connections.filter { $0.remoteHost == nil && $0.isOpen }.compactMap(\.remoteAddress)
        for (address, name) in await hostNames.names(for: unnamed) { await pipeline.setHost(name, for: address) }
    }

    private func prune() async {
        let cutoff = Date.now.addingTimeInterval(-Double(preferences.retentionDays) * 86_400)
        await attempt { try await store.prune(olderThan: cutoff) }
    }

    /// Shows a failure instead of hiding it.
    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            Self.log.error("\(error)")
            errorMessage = "\(error)"
        }
    }

    // MARK: - Derived views of the data

    var visibleRows: [AppRow] {
        rows.filter { row in
            let matchesState = switch stateFilter {
            case .all: true
            case .allowed: row.rule?.action == .allow
            case .blocked: row.rule?.action == .block
            case .ask: row.rule == nil
            }
            return matchesState && matchesSearch(row)
        }
    }

    private func matchesSearch(_ row: AppRow) -> Bool {
        guard !search.isEmpty else { return true }
        return row.app.name.localizedCaseInsensitiveContains(search)
            || row.app.key.localizedCaseInsensitiveContains(search)
            || row.app.bundleID?.localizedCaseInsensitiveContains(search) == true
            || connections.contains { $0.app.key == row.id && $0.destination.localizedCaseInsensitiveContains(search) }
    }

    func connections(of appKey: String) -> [Connection] {
        connections.filter { $0.app.key == appKey }
    }

    func place(of connection: Connection) -> Place? {
        connection.remoteAddress.flatMap { locator?.place(for: $0) }
    }

    /// The connections the current selection is about; nil when nothing is selected.
    var selectedConnections: [Connection]? {
        switch selection {
        case nil: nil
        case .app(let key): connections(of: key)
        case .place(let id): connections.filter { place(of: $0)?.id == id }
        case .connection(let id): connections.filter { $0.id == id }
        }
    }

    /// Country-level position of this Mac, from the setting or the system region. Never looked up online.
    var origin: Place? {
        guard preferences.showsOrigin else { return nil }
        let code = preferences.originCountry ?? Locale.current.region?.identifier
        return code.flatMap { locator?.place(forCountry: $0) }
    }

    var policy: FirewallPolicy { preferences.policy(rules: rules) }

    // MARK: - Rules

    func setAppRule(_ app: AppIdentity, action: RuleAction?, lifetime: Rule.Lifetime = .always) {
        let existing = rules.first { $0.isAppWide && $0.appKey == app.key }
        guard let action else {
            if let existing { delete(existing) }
            return
        }
        var rule = existing ?? Rule(appKey: app.key, appName: app.name, action: action)
        rule.action = action
        rule.lifetime = lifetime
        rule.isEnabled = true
        save(rule)
    }

    func save(_ rule: Rule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.insert(rule, at: 0) }
        rulesChanged { try await $0.save(rule) }
    }

    func delete(_ rule: Rule) {
        rules.removeAll { $0.id == rule.id }
        rulesChanged { try await $0.deleteRule(rule.id) }
    }

    private func rulesChanged(_ persist: @escaping (Store) async throws -> Void) {
        rebuildRows()
        sendPolicy()
        Task { await attempt { try await persist(store) } }
    }

    private func sendPolicy() {
        let policy = policy
        firewall.link?.send(policy)
        Task { await pipeline.setPolicy(policy) }
    }

    /// "Until quit" rules end with their app, including apps that quit while NetWatch was closed.
    private func removeExpiredRules() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for rule in rules where rule.lifetime == .untilQuit {
            if !running.contains(where: { rule.appKey?.hasSuffix("/" + $0) == true }) { delete(rule) }
        }
    }

    private func appQuit(bundleID: String?) {
        guard let bundleID else { return }
        for rule in rules where rule.lifetime == .untilQuit && rule.appKey?.hasSuffix("/" + bundleID) == true { delete(rule) }
    }

    // MARK: - Questions

    enum Answer { case once, untilQuit, always }

    func answer(_ question: Connection, _ action: RuleAction, _ scope: Answer) {
        let same = questions.filter { $0.app.key == question.app.key }
        questions.removeAll { $0.app.key == question.app.key }
        switch scope {
        case .once: break
        case .untilQuit: setAppRule(question.app, action: action, lifetime: .untilQuit)
        case .always: setAppRule(question.app, action: action)
        }
        for flow in same { firewall.link?.resolve(flow.id, allow: action == .allow) }
    }

    /// Drops questions the filter has already settled, for example after the hold time ran out.
    private func settleQuestions(_ reports: [Connection]) {
        let settled = Set(reports.filter { $0.decision != .unconfirmed }.map(\.id))
        if questions.contains(where: { settled.contains($0.id) }) { questions.removeAll { settled.contains($0.id) } }
    }

    // MARK: - Settings and history

    private func preferencesChanged(from old: Preferences) {
        guard preferences != old else { return }
        if !isSample { preferences.save() }
        if policy != old.policy(rules: rules) { sendPolicy() }
        if preferences.retentionDays != old.retentionDays { Task { await prune() } }
        if preferences.cityDatabase != old.cityDatabase {
            let locator = Self.makeLocator(cityDatabase: preferences.cityDatabase)
            self.locator = locator
            pipeline = ActivityPipeline(store: store, locator: locator)
            Task { await pipeline.setPolicy(policy) }
            chooseSource()
        }
    }

    func clearHistory() {
        Task {
            await attempt { try await store.clearHistory() }
            await pipeline.reset()
            await refresh()
        }
    }

    func exportEvents(asJSON: Bool) async -> Data? {
        var data: Data?
        await attempt {
            let events = try await store.events(since: .now.addingTimeInterval(-range.seconds))
            data = asJSON ? try Exporter.json(events) : Data(Exporter.csv(events).utf8)
        }
        return data
    }

    func dismissError() { errorMessage = nil }
}

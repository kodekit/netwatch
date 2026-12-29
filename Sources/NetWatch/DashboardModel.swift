import AppKit
import NetWatchCore
import Observation
import ServiceManagement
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
    case all = "All", allowed = "Allowed", blocked = "Blocked", noRule = "No Rule"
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

/// State for the whole interface. The agent does the work; this holds its latest reply and what the user is looking at.
@Observable
final class DashboardModel {
    // MARK: From the agent

    /// Editing a value sends it to the agent.
    var preferences = Preferences() {
        didSet { if !isApplying && preferences != oldValue { preferencesChanged() } }
    }
    private(set) var rules: [Rule] = []
    private(set) var firewall = FirewallState.off
    private(set) var connections: [Connection] = []
    private(set) var summary = TrafficSummary()
    private(set) var errorMessage: String?
    /// False until the first reply, and while the agent is not running.
    private(set) var isConnected = false

    // MARK: Interface

    /// macOS opens this app, which starts the agent and ends again.
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var rows: [AppRow] = []
    private(set) var locator: GeoLocator?
    var range = TimeRange.hour { didSet { refreshSoon() } }
    var selection: Selection?
    var search = ""
    var stateFilter = StateFilter.all
    var mapFilter = MapFilter.all

    // MARK: Private

    @ObservationIgnored private let agent: any AgentClient
    @ObservationIgnored private var isApplying = false
    /// Counts changes made here, so that a reply from before the latest change cannot undo it on screen.
    @ObservationIgnored private var edits = 0
    /// The latest change on its way to the agent. Changes are sent one by one, in order.
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    @ObservationIgnored private var lastStart = Date.distantPast
    @ObservationIgnored private var rates: [String: Rate] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private static let log = Logger(subsystem: Identifiers.app, category: "model")
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    private static let bars = 30
    static let windowID = "dashboard"

    let isSample = SampleAgent.isRequested

    init() {
        agent = isSample ? SampleAgent() : SocketAgent()
        locator = GeoLocator.bundled(in: Bundle.main.resourceURL, cityDatabase: nil)
    }

    // MARK: - Lifecycle

    func start() {
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                if self?.isVisible == true { await self?.refresh() }
                try? await Task.sleep(for: self?.isConnected == true ? .seconds(2) : .milliseconds(300))
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.isVisible == true { self?.refreshSoon() } }
            }
    }

    /// Nothing is asked of the agent while the window is hidden or covered.
    private var isVisible: Bool {
        NSApp.windows.contains { $0.occlusionState.contains(.visible) && $0.styleMask.contains(.titled) }
    }

    private func refreshSoon() { Task { await refresh() } }

    private func refresh() async {
        // Otherwise the agent could answer with the state from before a change that is still on its way.
        await lastChange?.value
        await send(.observe(seconds: range.seconds, bars: Self.bars), edit: edits)
    }

    @discardableResult
    private func send(_ request: AgentRequest, edit: Int) async -> AgentReply? {
        do {
            let reply = try await agent.send(request)
            if reply.build != Self.build && !isSample { startAgent() }
            apply(reply, isCurrent: edit == edits)
            return reply
        } catch {
            Self.log.error("\(error)")
            isConnected = false
            startAgent()
            return nil
        }
    }

    private func startAgent() {
        // It needs a moment before it answers.
        guard Date.now.timeIntervalSince(lastStart) > 15 else { return }
        lastStart = .now
        agent.start()
    }

    private func apply(_ reply: AgentReply, isCurrent: Bool) {
        isApplying = true
        defer { isApplying = false }
        isConnected = true
        if isCurrent {
            if locator == nil || preferences.cityDatabase != reply.preferences.cityDatabase {
                locator = GeoLocator.bundled(in: Bundle.main.resourceURL, cityDatabase: reply.preferences.cityDatabase)
            }
            if preferences != reply.preferences { preferences = reply.preferences }
            if rules != reply.rules { rules = reply.rules }
        }
        if firewall != reply.firewall { firewall = reply.firewall }
        if errorMessage != reply.problem { errorMessage = reply.problem }
        if let activity = reply.activity {
            if connections != activity.connections { connections = activity.connections }
            if summary != activity.summary { summary = activity.summary }
            rates = reply.rates
        }
        rebuildRows()
    }

    /// Sends a change that is already visible here.
    private func change(_ request: AgentRequest) {
        edits += 1
        lastChange = Task { [edits, lastChange] in
            await lastChange?.value
            await send(request, edit: edits)
        }
    }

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
        for (key, rate) in rates { byKey[key]?.rate = rate }
        let sorted = byKey.values.sorted {
            let (a, b) = ($0.bytesIn + $0.bytesOut, $1.bytesIn + $1.bytesOut)
            return a != b ? a > b : ($0.app.name, $0.id) < ($1.app.name, $1.id)
        }
        if sorted != rows { rows = sorted }
    }

    // MARK: - Derived views of the data

    var visibleRows: [AppRow] {
        rows.filter { row in
            let matchesState = switch stateFilter {
            case .all: true
            case .allowed: row.rule?.action == .allow
            case .blocked: row.rule?.action == .block
            case .noRule: row.rule == nil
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

    /// The one connection to describe in full: the selected one, or the only one behind a selected place.
    var detailedConnection: Connection? {
        switch selection {
        case .connection, .place: selectedConnections.flatMap { $0.count == 1 ? $0[0] : nil }
        case .app, nil: nil
        }
    }

    /// Country-level position of this Mac, from the setting or the system region. Never looked up online.
    var origin: Place? {
        guard preferences.showsOrigin else { return nil }
        let code = preferences.originCountry ?? Locale.current.region?.identifier
        return code.flatMap { locator?.place(forCountry: $0) }
    }

    // MARK: - Rules

    func setAppRule(_ app: AppIdentity, action: RuleAction?, lifetime: Rule.Lifetime = .always) {
        if let action {
            save(rules.appRule(for: app, action: action, lifetime: lifetime))
        } else if let existing = rules.appRule(for: app.key) {
            delete(existing)
        }
    }

    func save(_ rule: Rule) {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.insert(rule, at: 0) }
        rebuildRows()
        change(.saveRule(rule))
    }

    func delete(_ rule: Rule) {
        rules.removeAll { $0.id == rule.id }
        rebuildRows()
        change(.deleteRule(rule.id))
    }

    // MARK: - Firewall and settings

    var mode: OperatingMode {
        get { OperatingMode(state: firewall, preferences: preferences) }
        set { change(.setMode(newValue)) }
    }

    var status: FirewallStatus {
        if isSample { return FirewallStatus(title: "Sample data", detail: "Invented traffic for a preview") }
        if !isConnected { return FirewallStatus(title: "Connecting…", detail: "Starting NetWatch in the background") }
        return FirewallStatus(state: firewall, preferences: preferences)
    }

    func removeHelper() { change(.removeHelper) }


    func setOpensAtLogin(_ opens: Bool) {
        do {
            if opens { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            errorMessage = "Could not change the login setting: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func preferencesChanged() { change(.setPreferences(preferences)) }

    // MARK: - History

    func clearHistory() {
        Task {
            await send(.clearHistory, edit: edits)
            await refresh()
        }
    }

    func exportEvents(asJSON: Bool) async -> Data? {
        guard let events = await send(.events(seconds: range.seconds), edit: edits)?.events else { return nil }
        return asJSON ? try? Exporter.json(events) : Data(Exporter.csv(events).utf8)
    }

    func dismissError() {
        errorMessage = nil
        change(.dismissProblem)
    }

    /// Ends the background part too. The helper keeps enforcing rules.
    func quitCompletely() {
        Task {
            _ = try? await agent.send(.quit)
            NSApp.terminate(nil)
        }
    }
}

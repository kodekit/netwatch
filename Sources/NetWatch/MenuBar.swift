import AppKit
import NetWatchCore

/// Current speed and firewall state in the menu bar, with the few commands that are needed without the dashboard.
final class MenuBar: NSObject, NSMenuDelegate {
    private let agent: Agent
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(agent: Agent) {
        self.agent = agent
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
        agent.onChange = { [weak self] in self?.update() }
        update()
    }

    private func update() {
        let rate = Rate.total(agent.rates.values)
        let title = "↓\(text(rate.bytesIn)) ↑\(text(rate.bytesOut))"
        let status = FirewallStatus(state: agent.firewall.state, preferences: agent.preferences)
        guard let button = item.button else { return }
        if button.title != title { button.title = title }
        let symbol = switch OperatingMode(state: agent.firewall.state, preferences: agent.preferences) {
        case .monitor: "network"
        case .paused: "pause.circle"
        case .firewall: status.isEnforcing ? "network.badge.shield.half.filled" : "exclamationmark.triangle"
        }
        if button.image?.name() != symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: status.title)
            button.image?.setName(symbol)
        }
        button.toolTip = "NetWatch: \(status.title)"
    }

    private func text(_ bytesPerSecond: Double) -> String {
        Int64(bytesPerSecond).formatted(.byteCount(style: .file, spellsOutZero: false)) + "/s"
    }

    /// Built when it opens, so it never needs updating.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = FirewallStatus(state: agent.firewall.state, preferences: agent.preferences)
        menu.addItem(withTitle: status.title, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        add("Open Dashboard", #selector(openDashboard), to: menu)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Mode"))
        let current = OperatingMode(state: agent.firewall.state, preferences: agent.preferences)
        for mode in OperatingMode.allCases where mode != .paused || agent.firewall.state != .off {
            let item = add(mode.title, #selector(chooseMode), to: menu)
            item.representedObject = mode.rawValue
            item.state = mode == current ? .on : .off
        }
        menu.addItem(.separator())
        add("Quit NetWatch", #selector(quit), to: menu)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openDashboard() { Dashboard.open() }
    @objc private func quit() { agent.quit() }
    @objc private func chooseMode(_ sender: NSMenuItem) {
        if let mode = (sender.representedObject as? String).flatMap(OperatingMode.init) { agent.setMode(mode) }
    }
}

import NetWatchCore
import SwiftUI

/// Left column: every app that used the network, with its rule and recent destinations.
struct AppListView: View {
    @Environment(DashboardModel.self) private var model
    @State private var expanded: Set<String> = []
    /// Positions while the pointer is over the list, so that a row cannot move away just before a click.
    @State private var heldOrder: [String: Int]?

    var body: some View {
        @Bindable var model = model
        let rows = arranged(model.visibleRows)
        List(selection: $model.selection) {
            ForEach(rows) { row in
                AppRowView(row: row, isExpanded: expanded.contains(row.id)) { toggle(row.id) }
                    .tag(Selection.app(row.id))
                if expanded.contains(row.id) {
                    ForEach(model.connections(of: row.id).prefix(8)) { connection in
                        DestinationRowView(connection: connection).tag(Selection.connection(connection.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onHover { isInside in
            guard isInside else { return heldOrder = nil }
            heldOrder = Dictionary(uniqueKeysWithValues: model.visibleRows.enumerated().map { ($1.id, $0) })
        }
        .environment(\.defaultMinListRowHeight, 34)
        .overlay {
            if rows.isEmpty {
                if model.rows.isEmpty {
                    ContentUnavailableView("Waiting for traffic", systemImage: "network",
                                           description: Text("Apps appear here as soon as they connect."))
                } else {
                    ContentUnavailableView("No matching apps", systemImage: "magnifyingglass",
                                           description: Text("Change the search or the filter."))
                }
            }
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "App, process or domain")
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Show", selection: $model.stateFilter) {
                ForEach(StateFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HistoryView().padding(12)
                Divider()
                StatusBar().padding(.horizontal, 12).padding(.vertical, 8)
            }
            .background(.bar)
        }
    }

    /// Busiest first, or the held order with new apps at the end.
    private func arranged(_ rows: [AppRow]) -> [AppRow] {
        guard let heldOrder else { return rows }
        return rows.enumerated().sorted {
            (heldOrder[$0.element.id] ?? .max, $0.offset) < (heldOrder[$1.element.id] ?? .max, $1.offset)
        }.map(\.element)
    }

    private func toggle(_ key: String) {
        if expanded.remove(key) == nil { expanded.insert(key) }
    }
}

private struct AppRowView: View {
    let row: AppRow
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(isExpanded ? "Hide connections" : "Show connections")

            AppIcon(app: row.app)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.app.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            ActivityMeter(rate: row.rate)
            RuleSwitch(app: row.app, rule: row.rule)
        }
        .help(row.app.path)
    }

    private var detail: String {
        let traffic = (row.bytesIn + row.bytesOut).byteText
        let count = row.openConnections == 0 ? "" : ", \(row.openConnections) open"
        return (row.app.isSystemService ? "System, " : "") + traffic + count
    }
}

/// Current speed on a logarithmic scale, so both a trickle and a download are visible.
private struct ActivityMeter: View {
    let rate: Rate

    var body: some View {
        VStack(spacing: 2) {
            bar(rate.bytesIn, Palette.received)
            bar(rate.bytesOut, Palette.sent)
        }
        .frame(width: 30)
        .accessibilityElement()
        .accessibilityLabel("Receiving \(rate.bytesIn.rateText), sending \(rate.bytesOut.rateText)")
    }

    private func bar(_ value: Double, _ color: Color) -> some View {
        // 100 B/s is empty, 10 MB/s is full.
        let level = value < 100 ? 0 : min(1, (log10(value) - 2) / 5)
        return Capsule().fill(.quaternary)
            .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 30 * level) }
            .frame(height: 3)
    }
}

/// Shows and changes the app-wide rule: block on the left, allow on the right, neither side lit without a rule.
/// Clicking the lit side removes the rule. The shortcut menu holds the less common choices.
struct RuleSwitch: View {
    @Environment(DashboardModel.self) private var model
    let app: AppIdentity
    let rule: Rule?

    var body: some View {
        HStack(spacing: 0) {
            side(.block, symbol: "xmark", color: Palette.blocked)
            side(.allow, symbol: "checkmark", color: Palette.allowed)
        }
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 6))
        .contextMenu {
            // Only apps with a bundle announce that they quit.
            if app.path.hasSuffix(".app") {
                Button("Allow Until Quit") { model.setAppRule(app, action: .allow, lifetime: .untilQuit) }
                Button("Block Until Quit") { model.setAppRule(app, action: .block, lifetime: .untilQuit) }
                Divider()
            }
            Button("Remove Rule") { model.setAppRule(app, action: nil) }.disabled(rule == nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rule for \(app.name)")
    }

    private func side(_ action: RuleAction, symbol: String, color: Color) -> some View {
        let isOn = rule?.action == action
        let name = action == .allow ? "Allow" : "Block"
        return Button { model.setAppRule(app, action: isOn ? nil : action) } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 20)
                .background(isOn ? color : .clear)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isOn ? "Remove this rule" : "\(name) \(app.name)")
        .accessibilityLabel("\(name) \(app.name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct DestinationRowView: View {
    let connection: Connection

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
                .accessibilityLabel(connection.decision.label)
            Text(connection.destination).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text((connection.bytesIn + connection.bytesOut).byteText).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
        .opacity(connection.isOpen ? 1 : 0.6)
        .padding(.leading, 26)
    }
}

/// Received above the line, sent below, over the selected time range.
private struct HistoryView: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Range", selection: $model.range) {
                    ForEach(TimeRange.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
                .fixedSize()
                Spacer()
                Label(model.summary.bytesIn.byteText, systemImage: "arrow.down").foregroundStyle(Palette.received)
                    .accessibilityLabel("Received \(model.summary.bytesIn.byteText)")
                Label(model.summary.bytesOut.byteText, systemImage: "arrow.up").foregroundStyle(Palette.sent)
                    .accessibilityLabel("Sent \(model.summary.bytesOut.byteText)")
            }
            .font(.callout.monospacedDigit())
            HistoryChart(bars: model.summary.history).frame(height: 54)
        }
    }
}

private struct HistoryChart: View {
    let bars: [TrafficSummary.Bar]

    var body: some View {
        Canvas { context, size in
            let peakIn = Double(bars.map(\.bytesIn).max() ?? 0), peakOut = Double(bars.map(\.bytesOut).max() ?? 0)
            let peak = max(peakIn + peakOut, 1)
            // The baseline sits where both directions fit at the same scale.
            let middle = size.height * (peakIn + peakOut > 0 ? peakIn / peak : 0.7)
            let step = size.width / Double(max(bars.count, 1))
            for (index, bar) in bars.enumerated() {
                let x = Double(index) * step + 1, width = step - 2
                let down = size.height * Double(bar.bytesIn) / peak, up = size.height * Double(bar.bytesOut) / peak
                if bar.bytesIn > 0 {
                    context.fill(Path(CGRect(x: x, y: middle - max(down, 1), width: width, height: max(down, 1))), with: .color(Palette.received))
                }
                if bar.bytesOut > 0 {
                    context.fill(Path(CGRect(x: x, y: middle + 1, width: width, height: max(up - 1, 1))), with: .color(Palette.sent))
                }
            }
            context.fill(Path(CGRect(x: 0, y: middle, width: size.width, height: 1)), with: .color(.secondary.opacity(0.4)))
        }
        .accessibilityLabel("Traffic history. Received above the line, sent below.")
    }
}

import NetWatchCore
import SwiftUI

/// Right column: totals for the time range, or details of the selection.
struct SummaryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if let selected = model.selectedConnections {
                SelectionSections(connections: selected)
            } else {
                overview
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var overview: some View {
        let summary = model.summary
        Section(model.range.label) {
            HStack {
                Total(title: "Received", value: summary.bytesIn, color: Palette.received)
                Total(title: "Sent", value: summary.bytesOut, color: Palette.sent)
            }
        }
        Section("Connections") {
            ForEach(Decision.allCases, id: \.self) { decision in
                CountRow(title: decision.label, symbol: decision.symbol, color: decision.color,
                         count: summary.decisions[decision, default: 0])
            }
            CountRow(title: "Incoming", symbol: "arrow.down.left.circle", color: .secondary, count: summary.incoming)
        }
        if !summary.apps.isEmpty {
            Section("Top apps") {
                ForEach(summary.apps.prefix(5)) { entry in
                    let app = summary.identities[entry.key]
                    TrafficRow(title: app?.name ?? entry.key, entry: entry) {
                        if let app { AppIcon(app: app, size: 18) }
                    } action: { model.selection = .app(entry.key) }
                }
            }
        }
        if !summary.destinations.isEmpty {
            Section("Top destinations") {
                ForEach(summary.destinations) { entry in
                    TrafficRow(title: entry.key, entry: entry) {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                    } action: {
                        if let match = model.connections.first(where: { $0.destination == entry.key }) {
                            model.selection = .connection(match.id)
                        }
                    }
                }
            }
        }
        if !summary.countries.isEmpty {
            Section("Top countries (estimated)") {
                ForEach(summary.countries) { entry in
                    TrafficRow(title: Place.countryName(entry.key), entry: entry) {
                        Text(flag(entry.key))
                    } action: { model.selection = .place(entry.key) }
                }
            }
        }
    }
}

private struct Total: View {
    let title: String
    let value: UInt64
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(color)
            Text(value.byteText).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct CountRow: View {
    let title: String
    let symbol: String
    let color: Color
    let count: Int

    var body: some View {
        HStack {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(color) }
            Spacer()
            Text(count, format: .number).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct TrafficRow<Icon: View>: View {
    let title: String
    let entry: TrafficSummary.Entry
    @ViewBuilder let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon.frame(width: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Text("↓ \(entry.bytesIn.byteText)  ↑ \(entry.bytesOut.byteText)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

/// Details for a selected app, place or connection.
private struct SelectionSections: View {
    @Environment(AppModel.self) private var model
    let connections: [Connection]

    var body: some View {
        Section {
            HStack {
                Text(title).font(.title3.weight(.semibold)).lineLimit(2)
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill") { model.selection = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        if case .app(let key)? = model.selection, let row = model.rows.first(where: { $0.id == key }) {
            AppSection(row: row)
        }
        if case .connection? = model.selection, let connection = connections.first {
            ConnectionSection(connection: connection)
        } else {
            Section(connections.count == 1 ? "1 connection" : "\(connections.count) connections") {
                ForEach(connections.prefix(50)) { connection in
                    Button { model.selection = .connection(connection.id) } label: {
                        HStack {
                            Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
                                .accessibilityLabel(connection.decision.label)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(connection.destination).lineLimit(1).truncationMode(.middle)
                                Text("\(connection.app.name), port \(connection.remotePort.formatted(.number.grouping(.never)))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var title: String {
        switch model.selection {
        case .app(let key): model.rows.first { $0.id == key }?.app.name ?? key
        case .place(let id): connections.first.flatMap(model.place)?.label ?? Place.countryName(id)
        case .connection: connections.first?.destination ?? "Connection ended"
        case nil: ""
        }
    }
}

private struct AppSection: View {
    @Environment(AppModel.self) private var model
    let row: AppRow

    var body: some View {
        Section("Application") {
            LabeledContent("Rule") { RuleSwitch(app: row.app, rule: row.rule) }
            LabeledContent("Received", value: row.bytesIn.byteText)
            LabeledContent("Sent", value: row.bytesOut.byteText)
            Detail(title: "Signed as", value: row.app.key)
        }
    }
}

private struct ConnectionSection: View {
    @Environment(AppModel.self) private var model
    let connection: Connection

    var body: some View {
        Section("Decision") {
            Label { Text(connection.decision.label) } icon: {
                Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
            }
            Detail(title: "Why", value: connection.reason)
            Menu("Add rule for this destination") {
                Button("Allow \(connection.destination)") { addRule(.allow) }
                Button("Block \(connection.destination)") { addRule(.block) }
            }
        }
        Section("Connection") {
            Detail(title: "App", value: "\(connection.app.name) (PID \(connection.pid))")
            if let host = connection.remoteHost { Detail(title: "Host", value: host) }
            Detail(title: "Address", value: connection.remoteAddress?.description ?? "Not reported")
            LabeledContent("Port", value: connection.remotePort.formatted(.number.grouping(.never)))
            LabeledContent("Protocol", value: connection.transport.label)
            LabeledContent("Direction", value: connection.direction.rawValue.capitalized)
            LabeledContent("Location", value: location)
            LabeledContent("Received", value: connection.bytesIn.byteText)
            LabeledContent("Sent", value: connection.bytesOut.byteText)
            LabeledContent("Last activity") { Text(connection.lastSeen, style: .time) }
        }
    }

    private var location: String {
        if let place = model.place(of: connection) { return "\(place.label) (approx.)" }
        return connection.remoteAddress?.isPublic == false ? "Local network" : "Unknown"
    }

    private func addRule(_ action: RuleAction) {
        guard let destination = Destination(userInput: connection.destination) else { return }
        model.save(Rule(appKey: connection.app.key, appName: connection.app.name, destination: destination, action: action))
    }
}

/// A label with a value that may be long, so it can wrap and be copied.
private struct Detail: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

import NetWatchCore
import SwiftUI

/// Right column: totals for the time range, or details of the selection.
struct SummaryView: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let selected = model.selectedConnections {
                    SelectionDetails(connections: selected)
                } else {
                    overview
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        // Every selection starts at its top, not at the scroll position of what was shown before.
        .id(model.selection)
    }

    @ViewBuilder private var overview: some View {
        let summary = model.summary
        Block(model.range.label) {
            HStack {
                Total(title: "Received", value: summary.bytesIn, color: Palette.received)
                Total(title: "Sent", value: summary.bytesOut, color: Palette.sent)
            }
        }
        Block("Connections") {
            ForEach(Decision.allCases, id: \.self) { decision in
                CountRow(title: decision.label, symbol: decision.symbol, color: decision.color,
                         count: summary.decisions[decision, default: 0])
            }
            CountRow(title: "Incoming", symbol: "arrow.down.left.circle", color: .secondary, count: summary.incoming)
        }
        if !summary.apps.isEmpty {
            Block("Top apps") {
                ForEach(summary.apps.prefix(5)) { entry in
                    let app = summary.identities[entry.key]
                    TrafficRow(title: app?.name ?? entry.key, entry: entry) {
                        if let app { AppIcon(app: app, size: 18) }
                    } action: { model.selection = .app(entry.key) }
                }
            }
        }
        if !summary.destinations.isEmpty {
            Block("Top destinations") {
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
            Block("Top countries (estimated)") {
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

/// A titled group in this column.
private struct Block<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Details for a selected app, place or connection.
private struct SelectionDetails: View {
    @Environment(DashboardModel.self) private var model
    let connections: [Connection]

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
            Spacer()
            Button("Close", systemImage: "xmark.circle.fill") { model.selection = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
        }
        if let connection = model.detailedConnection {
            ConnectionDetails(connection: connection)
        } else {
            if case .app(let key)? = model.selection, let row = model.rows.first(where: { $0.id == key }) {
                AppDetails(row: row)
            }
            list(.outgoing, title: "Going out from this Mac")
            list(.incoming, title: "Coming in to this Mac")
            if connections.isEmpty { Text("No recent connections").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func list(_ direction: FlowDirection, title: String) -> some View {
        let matching = connections.filter { $0.direction == direction }
        if !matching.isEmpty {
            Block("\(title) (\(matching.count))") {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(matching.prefix(50)) { connection in
                        Button { model.selection = .connection(connection.id) } label: { ConnectionRow(connection: connection) }
                            .buttonStyle(.plain)
                    }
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

private struct ConnectionRow: View {
    let connection: Connection

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(app: connection.app, size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(connection.app.name).lineLimit(1)
                Text("\(connection.direction == .outgoing ? "to" : "from") \(connection.destination)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
                .accessibilityLabel(connection.decision.label)
        }
        .contentShape(.rect)
        .help(connection.remoteAddress?.description ?? "")
    }
}

private struct AppDetails: View {
    let row: AppRow

    var body: some View {
        Block("Application") {
            Fact("Rule") { RuleSwitch(app: row.app, rule: row.rule) }
            Fact("Received", row.bytesIn.byteText)
            Fact("Sent", row.bytesOut.byteText)
            Detail(title: "Signed as", value: row.app.key)
        }
    }
}

private struct ConnectionDetails: View {
    @Environment(DashboardModel.self) private var model
    let connection: Connection

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(app: connection.app, size: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(connection.app.name).fontWeight(.medium)
                Text("Process \(String(connection.pid))").font(.caption).foregroundStyle(.secondary)
            }
        }
        Block(connection.direction == .outgoing ? "Outgoing connection" : "Incoming connection") {
            VStack(alignment: .leading, spacing: 0) {
                if connection.direction == .outgoing { thisMac("From") } else { remote("From") }
                Image(systemName: "arrow.down").foregroundStyle(connection.decision.color)
                    .frame(width: 24).padding(.vertical, 4).accessibilityHidden(true)
                if connection.direction == .outgoing { remote("To") } else { thisMac("To") }
            }
        }
        Block("Decision") {
            Label { Text(connection.decision.label) } icon: {
                Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
            }
            Detail(title: "Why", value: connection.reason)
            Menu("Add rule for this destination") {
                Button("Allow \(connection.destination)") { addRule(.allow) }
                Button("Block \(connection.destination)") { addRule(.block) }
            }
        }
        Block("Traffic") {
            Fact("Protocol", connection.transport.label)
            Fact("Received", connection.bytesIn.byteText)
            Fact("Sent", connection.bytesOut.byteText)
            Fact("Last activity") { Text(connection.lastSeen, style: .time) }
        }
    }

    private func thisMac(_ title: String) -> some View {
        End(title: title, name: "This Mac", symbol: "laptopcomputer",
            lines: connection.localPort > 0 ? ["Port \(String(connection.localPort))"] : [])
    }

    private func remote(_ title: String) -> some View {
        let address = connection.remoteAddress?.description ?? "Address not reported"
        return End(title: title, name: connection.remoteHost ?? address, symbol: "globe", lines: [
            connection.remoteHost == nil ? nil : address,
            connection.remotePort > 0 ? "Port \(String(connection.remotePort))" : nil, location,
        ].compactMap(\.self))
    }

    private var location: String {
        if let place = model.place(of: connection) { return "\(flag(place.countryCode)) \(place.label) (approx.)" }
        return connection.remoteAddress?.isPublic == false ? "Local network" : "Location unknown"
    }

    private func addRule(_ action: RuleAction) {
        guard let destination = Destination(userInput: connection.destination) else { return }
        model.save(Rule(appKey: connection.app.key, appName: connection.app.name, destination: destination, action: action))
    }
}

/// One end of a connection.
private struct End: View {
    let title: String
    let name: String
    let symbol: String
    let lines: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 24).padding(.top, 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(name).fontWeight(.medium)
                ForEach(lines, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A short value on the same line as its label.
private struct Fact<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value

    init(_ title: String, @ViewBuilder value: () -> Value) {
        self.title = title
        self.value = value()
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            value.foregroundStyle(.secondary)
        }
    }
}

extension Fact where Value == Text {
    init(_ title: String, _ value: String) { self.init(title) { Text(value) } }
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

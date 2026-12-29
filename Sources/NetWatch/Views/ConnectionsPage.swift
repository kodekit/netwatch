import NetWatchCore
import SwiftUI
import UniformTypeIdentifiers

/// The event list as a sortable table, with export.
struct ConnectionsPage: View {
    @Environment(DashboardModel.self) private var model
    @State private var order = [KeyPathComparator(\Connection.lastSeen, order: .reverse)]
    @State private var export: ExportFile?
    @State private var confirmsClear = false

    var body: some View {
        let connections = model.selectedAppConnections.sorted(using: order)
        Table(connections, selection: selection, sortOrder: $order) {
            TableColumn("App", value: \.app.name) { connection in
                HStack(spacing: 6) {
                    AppIcon(app: connection.app, size: 16)
                    Text(connection.app.name).lineLimit(1)
                }
            }
            .width(min: 100, ideal: 150)
            TableColumn("Destination", value: \.destination) { Text($0.destination).truncationMode(.middle).help($0.destination) }
                .width(min: 120, ideal: 200)
            TableColumn("Port", value: \.remotePort) { connection in
                Text(connection.remotePort.formatted(.number.grouping(.never))).monospacedDigit()
            }
            .width(50)
            TableColumn("Protocol") { Text(($0.direction == .incoming ? "↙ " : "↗ ") + $0.transport.label) }
                .width(65)
            TableColumn("Decision", value: \.decision.rawValue) { connection in
                Label { Text(connection.decision.label) } icon: {
                    Image(systemName: connection.decision.symbol).foregroundStyle(connection.decision.color)
                }
                .help(connection.reason)
            }
            .width(min: 115, ideal: 120)
            TableColumn("Received", value: \.bytesIn) { Text($0.bytesIn.byteText).monospacedDigit() }.width(75)
            TableColumn("Sent", value: \.bytesOut) { Text($0.bytesOut.byteText).monospacedDigit() }.width(75)
            TableColumn("Last activity", value: \.lastSeen) { Text($0.lastSeen, style: .time) }.width(75)
        }
        .overlay {
            if connections.isEmpty {
                ContentUnavailableView("No connections", systemImage: "network", description: Text(model.range.label))
            }
        }
        .toolbar {
            ToolbarItem {
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Export as CSV…") { prepare(asJSON: false) }
                    Button("Export as JSON…") { prepare(asJSON: true) }
                    Divider()
                    Button("Clear History…", role: .destructive) { confirmsClear = true }
                }
            }
        }
        .fileExporter(isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }), document: export,
                      contentType: export?.type ?? .json, defaultFilename: "NetWatch events") { _ in }
        .confirmationDialog("Clear all recorded connections and traffic history?", isPresented: $confirmsClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Rules are kept. This cannot be undone.")
        }
    }

    private var selection: Binding<String?> {
        Binding {
            if case .connection(let id)? = model.selection { id } else { nil }
        } set: { id in
            model.selection = id.map(Selection.connection)
        }
    }

    private func prepare(asJSON: Bool) {
        Task {
            guard let data = await model.exportEvents(asJSON: asJSON) else { return }
            export = ExportFile(data: data, type: asJSON ? .json : .commaSeparatedText)
        }
    }
}

extension DashboardModel {
    /// Limits the table to the selected app; any other selection keeps the full list.
    var selectedAppConnections: [Connection] {
        if case .app(let key)? = selection { connections(of: key) } else { connections }
    }
}

nonisolated struct ExportFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .commaSeparatedText]
    static let writableContentTypes: [UTType] = [.json, .commaSeparatedText]
    let data: Data
    let type: UTType

    init(data: Data, type: UTType) {
        self.data = data
        self.type = type
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        type = configuration.contentType
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

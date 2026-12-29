import NetWatchCore
import SwiftUI

/// Three columns: applications, the map (or connections, or rules), and a summary.
struct DashboardView: View {
    enum Page: String, CaseIterable, Identifiable {
        case map = "Map", connections = "Connections", rules = "Rules"
        var id: Self { self }
    }

    @Environment(DashboardModel.self) private var model
    @AppStorage("page") private var page = Page.map
    @AppStorage("showsSummary") private var showsSummary = true

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            AppListView()
                .navigationSplitViewColumnWidth(min: 270, ideal: 330, max: 440)
        } detail: {
            Group {
                switch page {
                case .map: MapPage()
                case .connections: ConnectionsPage()
                case .rules: RulesPage()
                }
            }
            // No minimum here: SwiftUI adds the inspector's width to it and overflows small windows.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) { ErrorBar() }
        }
        .inspector(isPresented: $showsSummary) {
            SummaryView().inspectorColumnWidth(min: 240, ideal: 290, max: 380)
        }
        // Clicking something on the map must show what it is, even if the column was hidden.
        .onChange(of: model.selection) { if model.selection != nil { showsSummary = true } }
        .navigationTitle("NetWatch")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Summary", systemImage: "sidebar.trailing") { showsSummary.toggle() }
                    .help(showsSummary ? "Hide the summary" : "Show the summary")
            }
        }
        .sheet(isPresented: Binding(get: { model.isConnected && !model.preferences.hasCompletedSetup && !model.isSample }, set: { _ in })) {
            SetupView()
        }
    }
}

private struct ErrorBar: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        if let message = model.errorMessage {
            HStack {
                Label(message, systemImage: "exclamationmark.triangle").lineLimit(2)
                Spacer()
                Button("Dismiss") { model.dismissError() }
            }
            .padding(10)
            .background(.yellow.opacity(0.2))
        }
    }
}

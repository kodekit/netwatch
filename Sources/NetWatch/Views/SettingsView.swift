import NetWatchCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Firewall", systemImage: "network.badge.shield.half.filled") { FirewallSettings() }
            Tab("Map", systemImage: "map") { MapSettings() }
            Tab("History", systemImage: "clock") { HistorySettings() }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 460)
    }
}

private struct FirewallSettings: View {
    @Environment(DashboardModel.self) private var model
    @State private var confirmsRemoval = false

    var body: some View {
        @Bindable var model = model
        let status = model.status
        Form {
            Section {
                LabeledContent(status.title) {
                    switch model.firewall {
                    case .working: ProgressView().controlSize(.small)
                    case .off: Button("Turn On") { model.mode = .firewall }
                    case .outdated, .failed:
                        Button("Reinstall") { model.mode = .firewall }
                        Button("Remove Helper…") { confirmsRemoval = true }
                    case .running: Button("Remove Helper…") { confirmsRemoval = true }
                    }
                }
                Text(status.detail).font(.callout).foregroundStyle(.secondary)
            }
            Section {
                ModePicker().disabled(!model.canChangeMode)
                Picker(selection: $model.preferences.defaultAction) {
                    Text("Allow").tag(FirewallPolicy.DefaultAction.allow)
                    Text("Ask").tag(FirewallPolicy.DefaultAction.ask)
                    Text("Block").tag(FirewallPolicy.DefaultAction.block)
                } label: {
                    Text("Apps without a rule")
                    switch model.preferences.defaultAction {
                    case .allow: Text("Every app can connect until you block it.")
                    case .ask: Text("While NetWatch is not running it cannot ask, so these apps are blocked.")
                    case .block: Text("Only apps you allow can connect.")
                    }
                }
                Toggle(isOn: $model.preferences.allowsAppleSoftware) {
                    Text("Allow Apple software without a rule")
                    Text("Keeps DNS, updates and sign-in working. Your own rules still come first.")
                }
            }
            Section {
                Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                    Text("Open NetWatch at login")
                    Text("Only the small background part opens. Your rules apply even while it is not running.")
                }
            }
        }
        .confirmationDialog("Remove the firewall helper?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { model.removeHelper() }
        } message: {
            Text("Connections will no longer be blocked. Rules and history are kept. Do this before deleting the app.")
        }
    }
}

private struct MapSettings: View {
    @Environment(DashboardModel.self) private var model
    @State private var choosesDatabase = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle(isOn: $model.preferences.usesOnlineMap) {
                    Text("Download map tiles")
                    Text("The tile service sees which area of the map you view, never your connections. Off uses a built-in outline map.")
                }
                TextField("Light style", text: $model.preferences.mapStyleLight).disabled(!model.preferences.usesOnlineMap)
                TextField("Dark style", text: $model.preferences.mapStyleDark).disabled(!model.preferences.usesOnlineMap)
            }
            Section {
                Toggle("Show this Mac on the map", isOn: $model.preferences.showsOrigin)
                Picker("This Mac is in", selection: $model.preferences.originCountry) {
                    Text("System region").tag(String?.none)
                    ForEach(countries, id: \.code) { Text($0.name).tag(Optional($0.code)) }
                }
                .disabled(!model.preferences.showsOrigin)
            }
            Section {
                LabeledContent {
                    Button("Choose…") { choosesDatabase = true }
                    if model.preferences.cityDatabase != nil { Button("Remove") { model.preferences.cityDatabase = nil } }
                } label: {
                    Text("City database")
                    Text(model.preferences.cityDatabase?.lastPathComponent ?? "Optional GeoLite2 City or DB-IP City .mmdb file")
                }
            }
        }
        .fileImporter(isPresented: $choosesDatabase, allowedContentTypes: [UTType(filenameExtension: "mmdb") ?? .data]) {
            if case .success(let url) = $0 { model.preferences.cityDatabase = url }
        }
    }

    private var countries: [(code: String, name: String)] {
        (model.locator?.countryCodes ?? []).map { ($0, Place.countryName($0)) }.sorted { $0.name < $1.name }
    }
}

private struct HistorySettings: View {
    @Environment(DashboardModel.self) private var model
    @State private var confirmsClear = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Keep history for", selection: $model.preferences.retentionDays) {
                    Text("1 day").tag(1)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                LabeledContent("Recorded connections and traffic") {
                    Button("Clear History…") { confirmsClear = true }
                }
            }
            Section {
                Toggle(isOn: $model.preferences.looksUpHostNames) {
                    Text("Look up host names")
                    Text("Asks your DNS server for the name behind each address. Off by default for privacy.")
                }
            }
        }
        .confirmationDialog("Clear all recorded connections and traffic history?", isPresented: $confirmsClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
        } message: {
            Text("Rules are kept. This cannot be undone.")
        }
    }
}

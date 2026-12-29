import NetWatchCore
import ServiceManagement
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
    @Environment(AppModel.self) private var model
    @State private var confirmsRemoval = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var model = model
        let status = FirewallStatus(model: model)
        Form {
            Section {
                LabeledContent(status.title) {
                    switch model.firewall.state {
                    case .working: ProgressView().controlSize(.small)
                    case .off: Button("Turn On") { model.turnOnFirewall() }
                    case .outdated, .failed:
                        Button("Reinstall") { model.turnOnFirewall() }
                        Button("Remove Helper…") { confirmsRemoval = true }
                    case .running: Button("Remove Helper…") { confirmsRemoval = true }
                    }
                }
                Text(status.detail).font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Picker("Mode", selection: $model.preferences.mode) {
                    Text("Monitor").tag(FirewallPolicy.Mode.monitor)
                    Text("Firewall").tag(FirewallPolicy.Mode.firewall)
                }
                Picker("Apps without a rule", selection: $model.preferences.defaultAction) {
                    Text("Ask").tag(FirewallPolicy.DefaultAction.ask)
                    Text("Allow").tag(FirewallPolicy.DefaultAction.allow)
                    Text("Block").tag(FirewallPolicy.DefaultAction.block)
                }
                Toggle(isOn: $model.preferences.allowsAppleSoftware) {
                    Text("Allow Apple software without a rule")
                    Text("Keeps DNS, updates and sign-in working. Your own rules still come first.")
                }
            }
            Section {
                Toggle(isOn: $opensAtLogin) {
                    Text("Open NetWatch at login")
                    Text("While NetWatch is closed it cannot ask, so apps without a rule are blocked.")
                }
                .onChange(of: opensAtLogin) { _, opens in
                    if opens { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    opensAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        }
        .confirmationDialog("Remove the firewall helper?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { Task { await model.firewall.remove() } }
        } message: {
            Text("Connections will no longer be blocked. Rules and history are kept. Do this before deleting the app.")
        }
    }
}

private struct MapSettings: View {
    @Environment(AppModel.self) private var model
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
    @Environment(AppModel.self) private var model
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

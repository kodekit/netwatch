import NetWatchCore
import SwiftUI

/// First run: says what NetWatch does and lets the user pick a mode.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var mode = FirewallPolicy.Mode.firewall

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to NetWatch").font(.title2.weight(.semibold))
                Text("See which apps use the network and where they connect. Everything stays on this Mac; only map tiles are downloaded.")
                    .foregroundStyle(.secondary)
            }
            Picker("Mode", selection: $mode) {
                choice("Monitor", "Record connections and never block. A good way to start.").tag(FirewallPolicy.Mode.monitor)
                choice("Firewall", "Enforce your rules and ask about apps that have none.").tag(FirewallPolicy.Mode.firewall)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(mode == .firewall
                 ? "Your Mac's password is needed once, to install a small helper that checks new connections. You can pause or remove it at any time."
                 : "Nothing is installed. You can turn on the firewall later.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(mode == .firewall ? "Turn On Firewall" : "Start Monitoring", action: finish).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 460)
    }

    private func choice(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading) {
            Text(title)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func finish() {
        model.preferences.mode = mode
        model.preferences.hasCompletedSetup = true
        if mode == .firewall { model.turnOnFirewall() }
    }
}

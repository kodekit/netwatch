import NetWatchCore
import SwiftUI

/// First run: says what NetWatch does and lets the user pick a mode.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var mode = FirewallPolicy.Mode.monitor

    var body: some View {
        let canBlock = model.firewall.link != nil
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
            .disabled(!canBlock)
            Text(canBlock
                 ? "macOS will ask you to allow a system extension and then network filtering. You can pause or remove it at any time in Settings."
                 : "This build has no firewall extension, so it monitors only. See README.md for how to build one that can block.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                if canBlock { Button("Not Now") { finish(install: false) } }
                Button(canBlock ? "Turn On" : "Start Monitoring") { finish(install: canBlock) }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { mode = model.preferences.mode }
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

    private func finish(install: Bool) {
        model.preferences.mode = mode
        model.preferences.hasCompletedSetup = true
        if install { model.firewall.install() }
    }
}

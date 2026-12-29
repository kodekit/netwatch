import SwiftUI

/// The one place that turns firewall state into words, shared by the window and the menu bar.
struct FirewallStatus {
    let model: AppModel

    var title: String {
        if model.isSample { return "Sample data" }
        switch model.firewall.state {
        case .off: return "Monitoring only"
        case .working: return "Working…"
        case .outdated: return "Firewall needs an update"
        case .failed: return "Firewall problem"
        case .running:
            if model.preferences.isPaused { return "Firewall paused" }
            return model.preferences.mode == .monitor ? "Monitor mode" : "Firewall active"
        }
    }

    var detail: String {
        if model.isSample { return "Invented traffic for a preview" }
        switch model.firewall.state {
        case .off: return "Turn on the firewall to enforce rules"
        case .working: return "Setting up the firewall helper"
        case .outdated: return "The helper belongs to another version of NetWatch"
        case .failed(let message): return message
        case .running:
            if model.preferences.isPaused { return "All connections are allowed" }
            return model.preferences.mode == .monitor ? "Recording, nothing is blocked" : "Your rules are enforced"
        }
    }

    var color: Color {
        switch model.firewall.state {
        case .failed: Palette.blocked
        case .outdated: .orange
        case .running where !model.preferences.isPaused && model.preferences.mode == .firewall: Palette.allowed
        default: .secondary
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = FirewallStatus(model: model)
        HStack(spacing: 8) {
            Circle().fill(status.color).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(status.title).fontWeight(.medium)
                Text(status.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .help(status.detail)
            Spacer(minLength: 4)
            action
        }
    }

    @ViewBuilder private var action: some View {
        switch model.firewall.state {
        case .working:
            ProgressView().controlSize(.small)
        case .outdated:
            Button("Update") { model.turnOnFirewall() }
        case .off, .failed:
            if !model.isSample { Button("Turn On") { model.turnOnFirewall() } }
        case .running where model.preferences.mode == .monitor:
            Button("Turn On") { model.preferences.mode = .firewall }
        case .running:
            Button(model.preferences.isPaused ? "Resume" : "Pause") { model.preferences.isPaused.toggle() }
        }
    }
}

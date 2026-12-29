import SwiftUI

/// The one place that turns firewall state into words, shared by the window and the menu bar.
struct FirewallStatus {
    let model: AppModel

    var title: String {
        if model.isSample { return "Sample data" }
        switch model.firewall.state {
        case .notIncluded, .off: return "Monitoring only"
        case .working: return "Working…"
        case .needsApproval: return "Approval needed"
        case .failed: return "Firewall problem"
        case .running:
            if model.preferences.isPaused { return "Firewall paused" }
            return model.preferences.mode == .monitor ? "Monitor mode" : "Firewall active"
        }
    }

    var detail: String {
        if model.isSample { return "Invented traffic for a preview" }
        switch model.firewall.state {
        case .notIncluded: return "This build cannot block connections"
        case .off: return "Firewall extension is not running"
        case .working: return "Waiting for macOS"
        case .needsApproval: return "Allow NetWatch in System Settings, General, Login Items & Extensions"
        case .failed(let message): return message
        case .running:
            if model.preferences.isPaused { return "All connections are allowed" }
            return model.preferences.mode == .monitor ? "Recording, nothing is blocked" : "Your rules are enforced"
        }
    }

    var color: Color {
        switch model.firewall.state {
        case .failed: Palette.blocked
        case .needsApproval: .orange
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
        case .notIncluded, .working:
            EmptyView()
        case .off, .failed, .needsApproval:
            Button("Turn On") { model.firewall.install() }
        case .running:
            Button(model.preferences.isPaused ? "Resume" : "Pause") { model.preferences.isPaused.toggle() }
        }
    }
}

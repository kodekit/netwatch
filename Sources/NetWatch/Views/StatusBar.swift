import NetWatchCore
import SwiftUI

/// What the firewall is doing, with the choice of mode behind its name and the likeliest next step as a button.
struct StatusBar: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        let status = model.status
        HStack(spacing: 8) {
            Circle().fill(status.color(for: model.firewall)).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if model.canChangeMode {
                    Menu {
                        ModePicker().pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 3) {
                            Text(status.title).fontWeight(.medium)
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        }
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Choose what NetWatch does")
                } else {
                    Text(status.title).fontWeight(.medium)
                }
                Text(status.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .help(status.detail)
            Spacer(minLength: 4)
            if model.firewall == .working || !model.isConnected {
                ProgressView().controlSize(.small)
            } else if model.canChangeMode {
                NextStepButton()
            }
        }
    }
}

/// Monitor only, firewall or pause. Choosing the firewall installs the helper if it is missing.
struct ModePicker: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("Mode", selection: $model.mode) {
            ForEach(OperatingMode.allCases.filter { $0 != .paused || model.firewall.isRunning }) { Text($0.title).tag($0) }
        }
    }
}

private struct NextStepButton: View {
    @Environment(DashboardModel.self) private var model

    var body: some View {
        switch (model.firewall, model.mode) {
        case (.outdated, _): Button("Update") { model.mode = .firewall }
        case (.running, .firewall): Button("Pause") { model.mode = .paused }
        case (.running, .paused): Button("Resume") { model.mode = .firewall }
        default: Button("Turn On") { model.mode = .firewall }.buttonStyle(.borderedProminent)
        }
    }
}

extension DashboardModel {
    var canChangeMode: Bool { isConnected && !isSample && firewall != .working }
}

extension FirewallStatus {
    func color(for state: FirewallState) -> Color {
        switch state {
        case .failed: Palette.blocked
        case .outdated: .orange
        default: isEnforcing ? Palette.allowed : .secondary
        }
    }
}

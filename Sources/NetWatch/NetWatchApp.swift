import AppKit
import SwiftUI
import os

@main
struct NetWatchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("NetWatch", id: AppModel.dashboardID) {
            DashboardView()
                .environment(delegate.model)
                .frame(minWidth: 980, minHeight: 600)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { Logger(subsystem: "io.github.kodekit.netwatch", category: "diag").error("content \($0.debugDescription, privacy: .public)") }
        }
        .defaultWindowPlacement { _, context in
            // Never larger than a small or scaled display.
            let screen = context.defaultDisplay.visibleRect.size
            Logger(subsystem: "io.github.kodekit.netwatch", category: "diag").error("screen \(screen.debugDescription, privacy: .public)")
            return WindowPlacement(size: CGSize(width: min(1_280, screen.width), height: min(780, screen.height)))
        }

        Settings {
            SettingsView().environment(delegate.model)
        }

        MenuBarExtra {
            MenuBarMenu().environment(delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var askPanel: AskPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        askPanel = AskPanelController(model: model)
        Task { await model.start() }
    }

    /// NetWatch keeps recording from the menu bar after its window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }
}

private struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        // Menu bar items show one image and one text.
        Image(systemName: symbol)
        Text("↓\(model.totalRate.bytesIn.rateText) ↑\(model.totalRate.bytesOut.rateText)").monospacedDigit()
    }

    private var symbol: String {
        guard model.firewall.isRunning else { return "network" }
        return model.preferences.isPaused ? "pause.circle" : "network.badge.shield.half.filled"
    }
}

private struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(FirewallStatus(model: model).title)
        Divider()
        Button("Open Dashboard") {
            openWindow(id: AppModel.dashboardID)
            NSApp.activate()
        }
        if model.firewall.isRunning {
            Button(model.preferences.isPaused ? "Resume Firewall" : "Pause Firewall") { model.preferences.isPaused.toggle() }
        }
        SettingsLink()
        Divider()
        Button("Quit NetWatch") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

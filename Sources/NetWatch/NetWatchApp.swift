import AppKit
import NetWatchCore
import SwiftUI

@main
struct NetWatchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("NetWatch", id: DashboardModel.windowID) {
            DashboardView()
                .environment(delegate.model)
                .frame(minWidth: 980, minHeight: 600)
        }
        .defaultWindowPlacement { _, context in
            // Never larger than a small or scaled display.
            let screen = context.defaultDisplay.visibleRect.size
            return WindowPlacement(size: CGSize(width: min(1_280, screen.width), height: min(780, screen.height)))
        }
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Close Dashboard") { NSApp.terminate(nil) }.keyboardShortcut("q")
                Button("Quit NetWatch Completely") { delegate.model.quitCompletely() }.keyboardShortcut("q", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView().environment(delegate.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = DashboardModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // At login only the agent is wanted.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            SocketAgent().start()
            return NSApp.terminate(nil)
        }
        // Up to version 0.2 the app did the agent's work itself, and may still be running.
        if !model.isSample {
            NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.app)
                .filter { $0 != .current }.forEach { $0.terminate() }
        }
        model.start()
    }

    /// The agent keeps recording. Ending this process returns its memory, and the map's, to macOS.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

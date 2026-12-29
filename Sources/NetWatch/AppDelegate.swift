import AppKit
import NetWatchCore

/// Connects the parts of the background app: agent, menu bar item, questions and the dashboard process.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent = Agent()
    private var menuBar: MenuBar?
    private var askPanel: AskPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened by the user, not by macOS at login.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        Task {
            guard await takeOver() else { return NSApp.terminate(nil) }
            menuBar = MenuBar(agent: agent)
            askPanel = AskPanel(agent: agent)
            await agent.start()
            if !isLogin { Dashboard.open() }
        }
    }

    /// Ends a copy left running by another version. False if this version is already running, and now shows its dashboard.
    private func takeOver() async -> Bool {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Identifiers.app).filter { $0 != .current }
        guard !others.isEmpty else { return true }
        let request = try? JSONEncoder().encode(AgentRequest.observe(seconds: 0, bars: 1))
        if let request, let data = try? await MessageClient(path: AgentAddress.path).request(request),
           let reply = try? JSONDecoder().decode(AgentReply.self, from: data), reply.build == Agent.build {
            Dashboard.open()
            return false
        }
        others.forEach { $0.terminate() }
        for _ in 0..<50 where others.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(100)) }
        return true
    }

    /// Opening NetWatch again from the Finder, Launchpad or Spotlight.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Dashboard.open()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { agent.stop() }
}

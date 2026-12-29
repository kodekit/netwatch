import AppKit
import NetWatchCore

/// Connects the parts of the agent: the work itself, the menu bar item and the questions.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent = Agent()
    private var menuBar: MenuBar?
    private var askPanel: AskPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            guard await takeOver() else { return NSApp.terminate(nil) }
            menuBar = MenuBar(agent: agent)
            askPanel = AskPanel(agent: agent)
            await agent.start()
        }
    }

    /// Ends an agent left running by another version. False if one of this version is already running.
    private func takeOver() async -> Bool {
        let client = MessageClient(path: AgentAddress.path)
        func send(_ request: AgentRequest) async -> AgentReply? {
            guard let message = try? JSONEncoder().encode(request), let reply = try? await client.request(message) else { return nil }
            return try? JSONDecoder().decode(AgentReply.self, from: reply)
        }
        guard let running = await send(.events(seconds: 0)) else { return true }
        if running.build == Agent.build { return false }
        _ = await send(.quit)
        for _ in 0..<50 where await send(.events(seconds: 0)) != nil { try? await Task.sleep(for: .milliseconds(100)) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { agent.stop() }
}

import AppKit
import NetWatchCore

/// Where the dashboard gets its data: the running agent, or invented traffic.
protocol AgentClient: Sendable {
    func send(_ request: AgentRequest) async throws -> AgentReply
    /// Starts the agent if it is not running.
    @MainActor func start()
}

/// Talks to the background agent. A newly started agent replaces one left running by an older version.
nonisolated final class SocketAgent: AgentClient {
    private let client = MessageClient(path: AgentAddress.path)
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    @concurrent func send(_ request: AgentRequest) async throws -> AgentReply {
        let reply = try JSONDecoder().decode(AgentReply.self, from: try await exchange(request))
        guard reply.build != Self.build, case .observe = request else { return reply }
        await start()
        return reply
    }

    private func exchange(_ request: AgentRequest) async throws -> Data {
        try await client.request(JSONEncoder().encode(request))
    }

    @MainActor func start() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: AppBundle.app, configuration: configuration)
    }
}

/// The dashboard is inside NetWatch.app and uses its resources.
nonisolated enum AppBundle {
    /// NetWatch.app/Contents/Helpers/NetWatch Dashboard.app
    static let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let resources = app.appending(path: "Contents/Resources")
}

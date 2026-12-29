import Foundation
import NetWatchCore
import os

/// Where the dashboard gets its data: the running agent, or invented traffic.
protocol AgentClient: Sendable {
    func send(_ request: AgentRequest) async throws -> AgentReply
    /// Starts the agent, or replaces one of another version.
    @MainActor func start()
}

/// Talks to the agent and starts it. A new agent replaces one left running by another version.
nonisolated final class SocketAgent: AgentClient {
    private let client = MessageClient(path: AgentAddress.path)
    private static let log = Logger(subsystem: Identifiers.app, category: "agent")

    @concurrent func send(_ request: AgentRequest) async throws -> AgentReply {
        try JSONDecoder().decode(AgentReply.self, from: try await client.request(JSONEncoder().encode(request)))
    }

    /// A child process, which outlives this one. Launch Services would have Gatekeeper ask about the agent separately.
    @MainActor func start() {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/NetWatch Agent.app/Contents/MacOS/NetWatchAgent")
        // Otherwise macOS takes the agent for this app.
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "__CFBundleIdentifier" }
        do { try process.run() } catch { Self.log.error("Could not start the agent: \(error)") }
    }
}

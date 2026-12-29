import Foundation
import NetWatchCore

/// XPC connection to the firewall helper.
final class HelperLink {
    var onReport: (([Connection]) -> Void)?
    var onAsk: ((Connection) -> Void)?
    var onProblem: ((String?) -> Void)?
    var onDisconnect: (() -> Void)?

    private var connection: NSXPCConnection?

    /// Connects and sends the current policy. False when there is no helper, or it belongs to another copy of the app.
    func connect(policy: FirewallPolicy) async -> Bool {
        disconnect()
        guard let data = try? JSONEncoder().encode(policy) else { return false }
        // Only root can register a system-wide service, so the name is enough to trust the other side.
        let connection = NSXPCConnection(machServiceName: Identifiers.helper, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: (any HelperService).self)
        connection.exportedInterface = NSXPCInterface(with: (any HelperClient).self)
        connection.exportedObject = Receiver { [weak self] event in
            Task { @MainActor in self?.receive(event) }
        }
        connection.resume()
        self.connection = connection

        let isAccepted = await withCheckedContinuation { continuation in
            // XPC calls exactly one of the two handlers, on its own queue. Without @Sendable the closure would belong
            // to the main actor, and Swift ends the process when such a closure runs elsewhere.
            let service = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in continuation.resume(returning: false) } as? any HelperService
            service?.attach(data) { continuation.resume(returning: $0) }
        }
        guard isAccepted, self.connection === connection else {
            if self.connection === connection { disconnect() }
            return false
        }
        let ended: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.lost() }
        }
        connection.interruptionHandler = ended
        connection.invalidationHandler = ended
        return true
    }

    func disconnect() {
        guard let connection else { return }
        self.connection = nil
        connection.invalidationHandler = nil
        connection.interruptionHandler = nil
        connection.invalidate()
    }

    /// Returns once the helper has the policy.
    func send(_ policy: FirewallPolicy) async {
        guard let connection, let data = try? JSONEncoder().encode(policy) else { return }
        await withCheckedContinuation { continuation in
            let service = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in continuation.resume() } as? any HelperService
            service?.setPolicy(data) { _ in continuation.resume() }
        }
    }

    func resolve(_ connectionID: String, allow: Bool) {
        let service = connection?.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? any HelperService
        service?.resolve(connectionID: connectionID, allow: allow)
    }

    private func lost() {
        guard connection != nil else { return }
        disconnect()
        onDisconnect?()
    }

    private func receive(_ event: Receiver.Event) {
        switch event {
        case .report(let connections): onReport?(connections)
        case .ask(let connection): onAsk?(connection)
        case .problem(let message): onProblem?(message)
        }
    }

    /// Decodes on the XPC queue, then hands plain values over.
    private nonisolated final class Receiver: NSObject, HelperClient {
        enum Event: Sendable { case report([Connection]), ask(Connection), problem(String?) }
        private let handler: @Sendable (Event) -> Void

        init(handler: @escaping @Sendable (Event) -> Void) { self.handler = handler }

        func report(_ connections: Data) {
            if let list = try? JSONDecoder().decode([Connection].self, from: connections) { handler(.report(list)) }
        }

        func ask(_ connection: Data) {
            if let connection = try? JSONDecoder().decode(Connection.self, from: connection) { handler(.ask(connection)) }
        }

        func problem(_ message: String?) { handler(.problem(message)) }
    }
}

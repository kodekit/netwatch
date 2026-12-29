import Foundation
import NetWatchCore

/// XPC connection to the filter extension.
final class FilterLink {
    var onReport: (([Connection]) -> Void)?
    var onAsk: ((Connection) -> Void)?
    var onDisconnect: (() -> Void)?

    private let serviceName: String
    private let requirement: String
    private var connection: NSXPCConnection?

    init(serviceName: String, team: String?) {
        self.serviceName = serviceName
        requirement = FilterIdentifiers.requirement(identifier: FilterIdentifiers.filterExtension, team: team)
    }

    /// Connects and sends the current policy.
    func connect(policy: FirewallPolicy) {
        disconnect()
        let connection = NSXPCConnection(machServiceName: serviceName)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: (any FilterService).self)
        connection.exportedInterface = NSXPCInterface(with: (any FilterClient).self)
        connection.exportedObject = Receiver { [weak self] event in
            Task { @MainActor in self?.receive(event) }
        }
        let ended: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.lost() }
        }
        connection.interruptionHandler = ended
        connection.invalidationHandler = ended
        connection.resume()
        self.connection = connection
        service?.attach { _ in }
        send(policy)
    }

    func disconnect() {
        guard let connection else { return }
        self.connection = nil
        connection.invalidationHandler = nil
        connection.interruptionHandler = nil
        connection.invalidate()
    }

    func send(_ policy: FirewallPolicy) {
        guard let data = try? JSONEncoder().encode(policy) else { return }
        service?.setPolicy(data) { _ in }
    }

    func resolve(_ flowID: String, allow: Bool) {
        service?.resolve(flowID: flowID, allow: allow)
    }

    private var service: (any FilterService)? {
        connection?.remoteObjectProxyWithErrorHandler { _ in } as? any FilterService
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
        }
    }

    /// Decodes on the XPC queue, then hands plain values over.
    private nonisolated final class Receiver: NSObject, FilterClient {
        enum Event: Sendable { case report([Connection]), ask(Connection) }
        private let handler: @Sendable (Event) -> Void

        init(handler: @escaping @Sendable (Event) -> Void) { self.handler = handler }

        func report(_ connections: Data) {
            if let list = try? JSONDecoder().decode([Connection].self, from: connections) { handler(.report(list)) }
        }

        func ask(_ connection: Data) {
            if let flow = try? JSONDecoder().decode(Connection.self, from: connection) { handler(.ask(flow)) }
        }
    }
}

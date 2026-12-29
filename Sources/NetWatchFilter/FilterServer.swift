import Foundation
import NetWatchCore
import os

/// XPC endpoint for the app. Only a process signed as NetWatch by the same team can connect.
final class FilterServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    static let shared = FilterServer()

    let hub = FlowHub(policyStore: PolicyStore())
    private var listener: NSXPCListener?
    private let log = Logger(subsystem: FilterIdentifiers.filterExtension, category: "xpc")

    func start() {
        guard let name = FilterIdentifiers.machServiceName(in: .main) else {
            log.fault("Info.plist has no NEMachServiceName")
            return
        }
        let listener = NSXPCListener(machServiceName: name)
        let team = Bundle.main.object(forInfoDictionaryKey: "NetWatchTeamID") as? String
        listener.setConnectionCodeSigningRequirement(
            FilterIdentifiers.requirement(identifier: FilterIdentifiers.app, team: team))
        listener.delegate = self
        listener.resume()
        self.listener = listener
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any FilterService).self)
        let session = FilterSession(hub: hub, connection: connection)
        let sessionID = ObjectIdentifier(session)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: (any FilterClient).self)
        connection.invalidationHandler = { [hub] in hub.detach(session: sessionID) }
        connection.interruptionHandler = { [hub] in hub.detach(session: sessionID) }
        connection.resume()
        return true
    }
}

/// One connected app.
private final class FilterSession: NSObject, FilterService, @unchecked Sendable {
    private let hub: FlowHub
    private weak var connection: NSXPCConnection?

    init(hub: FlowHub, connection: NSXPCConnection) {
        self.hub = hub
        self.connection = connection
    }

    func attach(reply: @escaping @Sendable (Data?) -> Void) {
        if let client = connection?.remoteObjectProxy as? any FilterClient { hub.attach(client, session: ObjectIdentifier(self)) }
        reply(try? JSONEncoder().encode(hub.policy))
    }

    func setPolicy(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void) {
        guard let policy = try? JSONDecoder().decode(FirewallPolicy.self, from: policy) else { return reply(false) }
        reply(hub.setPolicy(policy))
    }

    func resolve(flowID: String, allow: Bool) {
        hub.resolve(flowID: flowID, allow: allow, reason: allow ? "Allowed once by you" : "Blocked once by you")
    }
}

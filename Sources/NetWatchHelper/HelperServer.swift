import Foundation
import NetWatchCore

/// XPC endpoint for the app. Only the copy of NetWatch that installed the helper can connect.
final class HelperServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Written by Resources/helper.sh. Owned by root, so only an administrator can change what is in it.
    static let folder = URL(filePath: "/Library/Application Support/NetWatch")

    private let firewall: Firewall
    private let listener = NSXPCListener(machServiceName: Identifiers.helper)
    private var signals: [DispatchSourceSignal] = []

    init(folder: URL = HelperServer.folder) throws {
        let requirement = try String(contentsOf: folder.appending(path: "client-requirement"), encoding: .utf8)
        firewall = try Firewall(policyFile: folder.appending(path: "policy.json"))
        super.init()
        listener.setConnectionCodeSigningRequirement(requirement.trimmingCharacters(in: .whitespacesAndNewlines))
        listener.delegate = self
    }

    func start() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [firewall] in
                firewall.stop()
                exit(0)
            }
            source.resume()
            signals.append(source)
        }
        firewall.start()
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any HelperService).self)
        connection.remoteObjectInterface = NSXPCInterface(with: (any HelperClient).self)
        let session = Session(firewall: firewall, connection: connection)
        let sessionID = ObjectIdentifier(session)
        connection.exportedObject = session
        connection.invalidationHandler = { [firewall] in firewall.detach(session: sessionID) }
        connection.interruptionHandler = { [firewall] in firewall.detach(session: sessionID) }
        connection.resume()
        return true
    }
}

/// One connected app.
private final class Session: NSObject, HelperService, @unchecked Sendable {
    private let firewall: Firewall
    private weak var connection: NSXPCConnection?

    init(firewall: Firewall, connection: NSXPCConnection) {
        self.firewall = firewall
        self.connection = connection
    }

    func attach(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void) {
        if let client = connection?.remoteObjectProxy as? any HelperClient { firewall.attach(client, session: ObjectIdentifier(self)) }
        setPolicy(policy, reply: reply)
    }

    func setPolicy(_ policy: Data, reply: @escaping @Sendable (Bool) -> Void) {
        guard let policy = try? JSONDecoder().decode(FirewallPolicy.self, from: policy) else { return reply(false) }
        reply(firewall.setPolicy(policy))
    }

    func resolve(connectionID: String, allow: Bool) {
        firewall.resolve(connectionID: connectionID, allow: allow, reason: allow ? "Allowed once by you" : "Blocked once by you")
    }
}

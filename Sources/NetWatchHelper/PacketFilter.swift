import Foundation
import NetWatchCore

/// Turns the redirection of new connections on and off with pfctl(8). Use from one queue.
final class PacketFilter {
    private let tunnel: String
    private let pfctl = "/sbin/pfctl"
    private(set) var isOn = false
    private var ending: Set<ConnectionTuple> = []
    /// pf stays enabled while anyone holds a token. Kept in a file so that a crash does not leak it.
    private let tokenFile = URL(filePath: "/var/run/\(Identifiers.helper).token")

    init(tunnel: String) {
        self.tunnel = tunnel
        // Left behind if the previous helper was killed.
        clear()
    }

    func turnOn() throws {
        try load()
        if !isOn {
            let output = try Command.run(pfctl, ["-E"])
            if let token = output.firstMatch(of: /Token : (\d+)/)?.1 {
                try Data(token.utf8).write(to: tokenFile)
            }
        }
        isOn = true
    }

    func turnOff() {
        clear()
        isOn = false
        ending = []
    }

    /// Ends connections that are already open. The app gets a reset the next time it sends something.
    func end(_ connections: Set<ConnectionTuple>) throws {
        guard isOn, ending != connections else { return }
        ending = connections
        try load()
        for tuple in connections where tuple.transport == .udp {
            try Command.run(pfctl, ["-k", "\(tuple.local)", "-k", "\(tuple.remote)"])
        }
    }

    /// Other software can replace the main rules or switch pf off. Repairs what it can, throws otherwise.
    func verify() throws {
        guard isOn else { return }
        if !(try Command.run(pfctl, ["-s", "info"]).contains("Status: Enabled")) { isOn = false; try turnOn() }
        if !(try Command.run(pfctl, ["-a", PacketFilterRules.anchor, "-s", "rules"]).contains(tunnel)) { try load() }
        guard try Command.run(pfctl, ["-s", "rules"]).contains("anchor \"com.apple/*\"") else {
            throw Command.Failure(description: "Other software replaced the macOS packet filter rules, so nothing is being blocked. Restarting your Mac restores them.")
        }
    }

    private func load() throws {
        try Command.run(pfctl, ["-a", PacketFilterRules.anchor, "-f", "-"],
                        input: PacketFilterRules.text(tunnel: tunnel, ending: ending))
    }

    private func clear() {
        _ = try? Command.run(pfctl, ["-a", PacketFilterRules.anchor, "-F", "all"])
        if let token = try? String(contentsOf: tokenFile, encoding: .utf8) {
            _ = try? Command.run(pfctl, ["-X", token])
            try? FileManager.default.removeItem(at: tokenFile)
        }
    }
}

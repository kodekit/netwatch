import Foundation
import NetWatchCore

/// Installs and removes the firewall helper, keeps the connection to it, and reports its real state.
final class FirewallController {
    private(set) var state = FirewallState.off
    /// Called when the helper connects or disconnects.
    var onChange: (() -> Void)?
    /// The policy to send when connecting.
    var policy: () -> FirewallPolicy = { FirewallPolicy() }
    let link = HelperLink()

    private static let service = "/Library/LaunchDaemons/\(Identifiers.helper).plist"

    init() {
        link.onDisconnect = { [weak self] in Task { await self?.reconnect() } }
        link.onProblem = { [weak self] message in self?.update(message.map(FirewallState.failed) ?? .running) }
    }

    /// The helper is connected. It may still report a problem, in which case the state says so.
    private(set) var isConnected = false

    func connect() async {
        guard FileManager.default.fileExists(atPath: Self.service) else { return update(.off) }
        isConnected = await link.connect(policy: policy())
        update(isConnected ? .running : .outdated)
    }

    /// launchd restarts the helper within seconds if it ever stops.
    private func reconnect() async {
        isConnected = false
        update(.working)
        for delay in [1, 3, 5, 10] {
            try? await Task.sleep(for: .seconds(delay))
            await connect()
            if state != .outdated { return }
        }
        update(.failed("The firewall helper stopped. Turn it on again to reinstall it."))
    }

    /// macOS asks for an administrator's password.
    func install() async {
        await runScript(["install", Bundle.main.bundlePath], prompt: "NetWatch wants to install its firewall helper.")
    }

    /// Restores normal networking and deletes the helper.
    func remove() async {
        link.disconnect()
        isConnected = false
        await runScript(["remove"], prompt: "NetWatch wants to remove its firewall helper.")
    }

    private func runScript(_ arguments: [String], prompt: String) async {
        guard let script = Bundle.main.path(forResource: "helper", ofType: "sh") else { return }
        update(.working)
        let command = ([script] + arguments).map { "'" + $0.replacing("'", with: "'\\''") + "'" }.joined(separator: " ")
        do {
            try await Self.runAsAdministrator("/bin/sh " + command, prompt: prompt)
            await connect()
        } catch {
            await connect()
            if state != .running { update(.failed("\(error)")) }
        }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }

    @concurrent private static func runAsAdministrator(_ command: String, prompt: String) async throws {
        func quoted(_ text: String) -> String {
            "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
        }
        let process = Process(), errors = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \(quoted(command)) with prompt \(quoted(prompt)) with administrator privileges"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let text = String(decoding: try errors.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return }
        // -128 is Cancel in the password dialog.
        if text.contains("-128") { throw Failure(description: "The password was not entered, so nothing was changed.") }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure(description: message.isEmpty ? "The installation was interrupted. Turn on the firewall to try again." : message)
    }

    private func update(_ new: FirewallState) {
        guard new != state else { return }
        state = new
        onChange?()
    }
}

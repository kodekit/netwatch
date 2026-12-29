import Foundation
import NetWatchCore

/// Installs and removes the firewall helper, keeps the connection to it, and reports its real state.
final class FirewallController {
    private(set) var state = FirewallState.off
    /// Called when the state changes, and when the helper connects or disconnects.
    var onChange: (() -> Void)?
    /// The current policy.
    var policy: () -> FirewallPolicy = { FirewallPolicy() }
    let link = HelperLink()

    private static let service = "/Library/LaunchDaemons/\(Identifiers.helper).plist"

    init() {
        link.onDisconnect = { [weak self] in Task { await self?.reconnect() } }
        link.onProblem = { [weak self] message in self?.update(message.map(FirewallState.failed) ?? .running) }
    }

    /// The helper is connected. It may still report a problem, in which case the state says so.
    /// Not connected while `running` means the helper rests, because nothing is enforced.
    private(set) var isConnected = false {
        didSet { if isConnected != oldValue { onChange?() } }
    }
    private var isSynchronizing = false
    private var isStale = false
    private var needsNewConnection = false

    /// Connects, or connects again to receive all decisions once more.
    func connect() async {
        needsNewConnection = true
        await synchronize()
    }

    /// Call when the policy changed. Wakes the helper when it is resting.
    func sendPolicy() async {
        if isConnected || state == .running || isSynchronizing { await synchronize() }
    }

    /// Brings the helper up to date, one step at a time, and lets it end if there is nothing to enforce.
    private func synchronize() async {
        isStale = true
        guard !isSynchronizing else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        while isStale {
            isStale = false
            guard FileManager.default.fileExists(atPath: Self.service) else {
                isConnected = false
                update(.off)
                continue
            }
            if needsNewConnection || !isConnected {
                needsNewConnection = false
                isConnected = await link.connect(policy: policy())
                update(isConnected ? .running : .outdated)
            } else {
                await link.send(policy())
            }
            if isConnected && !isStale && !policy().isEnforced {
                link.disconnect()
                isConnected = false
            }
        }
    }

    /// Connecting makes launchd start the helper again if it ever stops.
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
        await runScript(["install", AppBundle.url.path(percentEncoded: false)], prompt: "NetWatch wants to install its firewall helper.")
    }

    /// Restores normal networking and deletes the helper.
    func remove() async {
        link.disconnect()
        isConnected = false
        await runScript(["remove"], prompt: "NetWatch wants to remove its firewall helper.")
    }

    private func runScript(_ arguments: [String], prompt: String) async {
        update(.working)
        let command = ([AppBundle.resources.appending(path: "helper.sh").path(percentEncoded: false)] + arguments).map { "'" + $0.replacing("'", with: "'\\''") + "'" }.joined(separator: " ")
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

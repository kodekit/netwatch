import Foundation
import NetWatchCore
import os

/// Per-connection traffic for every process, without the extension, administrator rights or entitlements.
///
/// Runs Apple's own `/usr/bin/nettop` in logging mode, one long-lived process. It can observe but not block.
nonisolated final class NettopSource: Sendable {
    private static let log = Logger(subsystem: FilterIdentifiers.app, category: "nettop")
    private let interval: Int

    init(interval: Int = 2) {
        self.interval = interval
    }

    /// Samples until the consuming task is cancelled.
    func samples() -> AsyncStream<[SocketSample]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            // nettop buffers output in blocks when writing to a pipe; a pseudo-terminal makes it write line by line.
            var primary: Int32 = -1, secondary: Int32 = -1
            guard openpty(&primary, &secondary, nil, nil, nil) == 0 else {
                Self.log.error("openpty failed: \(errno)")
                continuation.finish()
                return
            }
            let output = FileHandle(fileDescriptor: primary, closeOnDealloc: true)
            let terminal = FileHandle(fileDescriptor: secondary, closeOnDealloc: true)

            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/nettop")
            process.arguments = ["-L", "0", "-s", "\(interval)", "-x", "-n", "-J", "interface,state,bytes_in,bytes_out"]
            process.standardOutput = terminal
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            let parser = OSAllocatedUnfairLock(initialState: NettopParser())
            output.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                let text = String(decoding: data, as: UTF8.self)
                for sample in parser.withLock({ $0.consume(text) }) { continuation.yield(sample) }
            }
            process.terminationHandler = { _ in continuation.finish() }
            continuation.onTermination = { _ in
                output.readabilityHandler = nil
                if process.isRunning { process.terminate() }
            }
            do {
                try process.run()
                try terminal.close()
            } catch {
                Self.log.error("Could not start nettop: \(error)")
                continuation.finish()
            }
        }
    }
}

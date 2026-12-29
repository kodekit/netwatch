import Foundation
import NetWatchCore

/// Per-connection traffic for every process, without the extension, administrator rights or entitlements.
/// It can observe but not block.
///
/// Runs Apple's own `/usr/bin/nettop` once per sample. Measured on macOS 26.7.3, a run costs about 30 ms of
/// CPU time, the same as nettop's continuous mode, which buffers its output, spins at 100% CPU when its
/// standard input ends, and keeps running if NetWatch is killed.
nonisolated enum NettopSource {
    struct Failure: Error, CustomStringConvertible {
        let status: Int32
        var description: String { "nettop stopped with status \(status)" }
    }

    @concurrent static func sample() async throws -> [SocketSample] {
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/nettop")
        process.arguments = ["-L", "1", "-x", "-n", "-J", "interface,state,bytes_in,bytes_out"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(status: process.terminationStatus) }
        return NettopParser.parse(String(decoding: data, as: UTF8.self))
    }
}

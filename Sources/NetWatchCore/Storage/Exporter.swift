import Foundation

/// Writes the event log in formats other tools can read.
public enum Exporter {
    public static func csv(_ connections: [Connection]) -> String {
        let header = ["first_seen", "last_seen", "app", "app_id", "pid", "decision", "reason", "direction", "protocol",
                      "remote_host", "remote_address", "remote_port", "bytes_received", "bytes_sent"]
        let rows = connections.map { c in
            [c.firstSeen.ISO8601Format(), c.lastSeen.ISO8601Format(), c.app.name, c.app.key, "\(c.pid)",
             c.decision.rawValue, c.reason, c.direction.rawValue, c.transport.rawValue, c.remoteHost ?? "",
             c.remoteAddress?.description ?? "", "\(c.remotePort)", "\(c.bytesIn)", "\(c.bytesOut)"]
        }
        return ([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    public static func json(_ connections: [Connection]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(connections)
    }

    /// Quotes per RFC 4180, and prefixes text a spreadsheet would run as a formula:
    /// host and app names are chosen by others.
    private static func field(_ text: String) -> String {
        var text = text
        if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return text }
        return "\"" + text.replacing("\"", with: "\"\"") + "\""
    }
}

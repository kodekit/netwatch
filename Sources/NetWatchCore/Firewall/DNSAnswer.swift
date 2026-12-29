import Foundation

/// The name an app asked for and the addresses it was given, from one DNS answer (RFC 1035).
/// This is how the firewall knows the domain behind an address.
public struct DNSAnswer: Equatable, Sendable {
    public var name: String
    public var addresses: [IPAddress]

    /// Nil for questions, errors, and anything malformed or without addresses.
    public init?(_ message: [UInt8]) {
        guard message.count > 12, message[2] & 0x80 != 0, message[3] & 0x0f == 0,
              message[4] == 0, message[5] == 1 else { return nil }
        let records = Int(message[6]) << 8 | Int(message[7])

        var position = 12
        var labels: [String] = []
        while position < message.count, message[position] != 0 {
            let length = Int(message[position])
            guard length < 64, position + 1 + length <= message.count else { return nil }
            labels.append(String(decoding: message[(position + 1)..<(position + 1 + length)], as: UTF8.self))
            position += 1 + length
        }
        position += 5 // end of name, type, class
        name = labels.joined(separator: ".").lowercased()
        addresses = []

        for _ in 0..<records {
            // Record names do not matter: aliases lead back to the name that was asked for.
            while position < message.count, message[position] != 0, message[position] < 0xc0 { position += 1 + Int(message[position]) }
            guard position < message.count else { break }
            position += message[position] == 0 ? 1 : 2
            guard position + 10 <= message.count else { break }
            let type = Int(message[position]) << 8 | Int(message[position + 1])
            let length = Int(message[position + 8]) << 8 | Int(message[position + 9])
            position += 10
            guard position + length <= message.count else { break }
            if (type == 1 && length == 4) || (type == 28 && length == 16),
               let address = IPAddress(bytes: Array(message[position..<(position + length)])) {
                addresses.append(address)
            }
            position += length
        }
        if name.isEmpty || addresses.isEmpty { return nil }
    }
}

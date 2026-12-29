import NetWatchCore
import SwiftUI

extension UInt64 {
    var byteText: String { Int64(clamping: self).formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

extension Double {
    var rateText: String { Int64(self).formatted(.byteCount(style: .file, spellsOutZero: false)) + "/s" }
}

/// One colour per meaning, used by every view. Blue and amber stay distinct for colour-blind users.
enum Palette {
    static let received = Color.blue
    static let sent = Color.orange
    static let allowed = Color(light: .init(srgbRed: 0.07, green: 0.52, blue: 0.48, alpha: 1),
                               dark: .init(srgbRed: 0.22, green: 0.74, blue: 0.68, alpha: 1))
    static let blocked = Color.red
    static let unconfirmed = Color.secondary
}

extension Color {
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}

extension FlowDirection {
    var arrow: String { self == .outgoing ? "↗" : "↙" }
    var symbol: String { self == .outgoing ? "arrow.up.right" : "arrow.down.left" }
}

extension Decision {
    var label: String {
        switch self {
        case .allowed: "Allowed"
        case .blocked: "Blocked"
        case .unconfirmed: "Unconfirmed"
        }
    }

    var symbol: String {
        switch self {
        case .allowed: "checkmark.circle.fill"
        case .blocked: "xmark.circle.fill"
        case .unconfirmed: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .allowed: Palette.allowed
        case .blocked: Palette.blocked
        case .unconfirmed: Palette.unconfirmed
        }
    }
}

/// Flag emoji for an ISO country code.
func flag(_ code: String) -> String {
    String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1f1a5 + $0.value) }))
}

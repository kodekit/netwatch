import AppKit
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

/// The app's own Finder icon, or a system symbol for background services.
struct AppIcon: View {
    let app: AppIdentity
    var size: CGFloat = 20

    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        Group {
            if app.path.hasSuffix(".app"), let image = Self.image(for: app.path) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: app.isSystemService ? "gearshape" : "terminal")
                    .resizable().scaledToFit().padding(size * 0.12).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func image(for path: String) -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

/// Flag emoji for an ISO country code.
func flag(_ code: String) -> String {
    String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1f1a5 + $0.value) }))
}

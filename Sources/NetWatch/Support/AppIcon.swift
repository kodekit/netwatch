import AppKit
import NetWatchCore
import SwiftUI

/// The app's own Finder icon, or a system symbol for programs without a bundle.
struct AppIcon: View {
    let app: AppIdentity
    var size: CGFloat = 20
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? IconLoader.cached(app.path) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: symbol)
                    .resizable().scaledToFit().padding(size * 0.12).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: app.path) {
            image = app.path.hasSuffix(".app") ? await IconLoader.load(app.path) : nil
        }
    }

    private var symbol: String {
        if app.path.hasSuffix(".app") { return "app" }
        return app.isSystemService ? "gearshape" : "terminal"
    }
}

/// Fetches icons away from the main thread. macOS gets them from another process, which can take
/// seconds to answer, and the window must not wait for it. `NSWorkspace` returns an image that asks
/// for its pixels only when drawn, so they are requested here too, once and at one size.
private enum IconLoader {
    private static let cache = NSCache<NSString, NSImage>()
    /// A queue of its own, so that a slow answer never occupies Swift's shared threads.
    private static let queue = DispatchQueue(label: "io.github.kodekit.netwatch.icons", qos: .utility)

    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    static func load(_ path: String) async -> NSImage? {
        if let hit = cached(path) { return hit }
        let image: NSImage? = await withCheckedContinuation { continuation in
            queue.async {
                guard FileManager.default.fileExists(atPath: path) else { return continuation.resume(returning: nil) }
                var frame = CGRect(x: 0, y: 0, width: 64, height: 64)
                let pixels = NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &frame, context: nil, hints: nil)
                continuation.resume(returning: pixels.map { NSImage(cgImage: $0, size: NSSize(width: 32, height: 32)) })
            }
        }
        if let image { cache.setObject(image, forKey: path as NSString) }
        return image
    }
}

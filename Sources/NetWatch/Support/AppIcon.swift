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
/// seconds to answer, and the window must not wait for it.
private enum IconLoader {
    private static let cache = NSCache<NSString, NSImage>()
    /// A queue of its own, so that a slow answer never occupies Swift's shared threads.
    private static let queue = DispatchQueue(label: "io.github.kodekit.netwatch.icons", qos: .utility)

    static func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    static func load(_ path: String) async -> NSImage? {
        if let hit = cached(path) { return hit }
        let image: NSImage? = await withCheckedContinuation { continuation in
            queue.async {
                let exists = FileManager.default.fileExists(atPath: path)
                continuation.resume(returning: exists ? NSWorkspace.shared.icon(forFile: path) : nil)
            }
        }
        if let image { cache.setObject(image, forKey: path as NSString) }
        return image
    }
}

import Foundation
import NetworkExtension

// Entry point of the system extension. macOS starts it as root when the filter is enabled
// and keeps it running, whether or not the app is open.
autoreleasepool {
    NEProvider.startSystemExtensionMode()
    FilterServer.shared.start()
}
dispatchMain()

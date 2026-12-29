import AppKit

// Plain AppKit: this process runs all day, and SwiftUI and WebKit would multiply its memory.
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()

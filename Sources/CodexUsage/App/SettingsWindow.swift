import AppKit
import SwiftUI

@MainActor final class SettingsWindow: NSWindow {
    static func make<V: View>(title: String, view: V, available: NSSize) -> NSWindow {
        let maximum = NSSize(width: max(1, available.width - 80), height: max(1, available.height - 80))
        let width = min(600, maximum.width)
        let initial = NSSize(width: width, height: min(620, maximum.height))
        let host = NSHostingController(rootView: view)
        // Window owns the viewport; Form owns scrolling rather than intrinsic size.
        host.sizingOptions = []
        host.view.setFrameSize(initial)
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: initial),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: width, height: min(420, maximum.height))
        window.contentMaxSize = NSSize(width: width, height: maximum.height)
        window.setContentSize(initial)
        window.center()
        return window
    }
}

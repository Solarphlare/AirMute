import AppKit
import SwiftUI

private let debugWindowDelegate = WindowDelegate()
private var debugWindowController: NSWindowController?

private class DebugWindow: NSWindow {
    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return true }
    
    convenience init(viewController: NSViewController) {
        self.init(contentViewController: viewController)
        super.styleMask = [.titled, .closable, .fullSizeContentView]
        super.setContentSize(.init(width: 572, height: 458))
        super.title = String(localized: "Debug")
        super.center()
    }
}


func openDebugWindow() {
    if let window = debugWindowController?.window {
        bringToFront(window)
        return
    }
    
    let storyboard = NSStoryboard(name: "DebugWindow", bundle: nil)
    if let viewController = storyboard.instantiateController(withIdentifier: "DebugHostingController") as? NSHostingController<DebugViewContainer> {
        let window = DebugWindow(viewController: viewController)
        window.isReleasedWhenClosed = false
        window.delegate = debugWindowDelegate
        debugWindowDelegate.onClose = { debugWindowController = nil }
        
        debugWindowController = NSWindowController(window: window)
        bringToFront(window)
    }
}

import Foundation
import AppKit

class WindowDelegate: NSObject, NSWindowDelegate {
    var onClose: (() -> Void)?
    
    func windowWillClose(_ notification: Notification) {
        // The window is still in use at this point, so it can only be let go of afterwards.
        DispatchQueue.main.async { self.onClose?() }
    }
}

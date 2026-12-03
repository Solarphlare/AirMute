import AppKit

extension AppDelegate {
    func makeMenu() {
        let menu = NSMenu()
        statusItem = NSMenuItem(title: statusItemTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        updateMenuItem.isHidden = !UserDefaults.standard.bool(forKey: "update_available")
        updateMenuItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)!
        if #available(macOS 27.0, *) {
            updateMenuItem.preferredImageVisibility = .visible
        }
        
        menu.addItem(statusItem)
        menu.addItem(.separator())
        
        let systemMicMuteMenuItem = NSMenuItem(title: String(localized: "System-wide Mic Mute"), action: #selector(toggleSystemMicMute), keyEquivalent: "")
        systemMicMuteMenuItem.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)! 
        if #available(macOS 27.0, *) {
            systemMicMuteMenuItem.preferredImageVisibility = .visible
        }
        systemMicMuteMenuItem.state = UserDefaults.standard.bool(forKey: "system_wide_mic_mute") ? .on : .off
        self.systemMicMuteMenuItem = systemMicMuteMenuItem
        menu.addItem(systemMicMuteMenuItem)
        menu.delegate = self
        
        menu.addItem(updateMenuItem)
        
        let settingsMenuItem = NSMenuItem(title: String(localized: "Settings..."), action: #selector(launchPreferences), keyEquivalent: "")
        settingsMenuItem.image = NSImage(systemSymbolName: "gear", accessibilityDescription: nil)!
        menu.addItem(settingsMenuItem)
        
        let emptyView = NSView(frame: CGRect(x: 0, y: 0, width: 0, height: 1))
        let emptyItem = NSMenuItem(title: "Empty Item", action: nil, keyEquivalent: "")
        emptyItem.view = emptyView
        menu.addItem(emptyItem)
        
        let copyLogFileMenuItem = NSMenuItem(title: String(localized: "Save Log File to Desktop"), action: #selector(saveLogFileToDesktop), keyEquivalent: "")
        
        copyLogFileMenuItem.isAlternate = true
        copyLogFileMenuItem.keyEquivalentModifierMask = [.shift]
        copyLogFileMenuItem.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)!
        if #available(macOS 27.0, *) {
            copyLogFileMenuItem.preferredImageVisibility = .visible
        }
        
        menu.addItem(copyLogFileMenuItem)
        
        let quitMenuItem = NSMenuItem(title: String(localized: "Quit"), action: #selector(NSApplication.terminate), keyEquivalent: "")
        
        if #unavailable(macOS 26.1) { // macOS 26.1+ includes a default icon for the quit MenuItem
            quitMenuItem.image = NSImage(systemSymbolName: "xmark.rectangle", accessibilityDescription: nil)!
        }
        
        menu.addItem(quitMenuItem)
        
        
        statusBarMenuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusBarMenuItem.menu = menu
        
        let image = NSImage(systemSymbolName: "person.wave.2.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(
                .preferringHierarchical().applying(.init(textStyle: .body, scale: .medium).applying(.init(pointSize: 14, weight: .semibold)))
            )!
                
        image.size = NSSize(width: 24.0, height: 24.0)
        statusBarMenuItem.button!.image = image
        statusBarMenuItem.isVisible = true
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        systemMicMuteMenuItem?.state = UserDefaults.standard.bool(forKey: "system_wide_mic_mute") ? .on : .off
    }

    @objc func toggleSystemMicMute() {
        let current = UserDefaults.standard.bool(forKey: "system_wide_mic_mute")
        UserDefaults.standard.set(!current, forKey: "system_wide_mic_mute")
        systemMicMuteMenuItem?.state = !current ? .on : .off
        logger.info("[Menu] System-wide Mic Mute toggled to \(!current)")
    }
}

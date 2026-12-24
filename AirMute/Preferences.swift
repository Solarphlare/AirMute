import Foundation
import AppKit
import SwiftUI
import ServiceManagement

extension AppDelegate {
    func migrateToSMAppService() {
        guard !UserDefaults.standard.bool(forKey: "migrated_to_service_management") else { return }
                    
        logger.info("Startup task has not been migrated to SMAppService, performing migraiton now...")
        
        if UserDefaults.standard.bool(forKey: "launch_on_startup") {
            let launchAgentFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/AirMute.plist")
            
            do {
                if FileManager.default.fileExists(atPath: launchAgentFile.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: launchAgentFile)
                }
                
                try SMAppService.mainApp.register()
                UserDefaults.standard.set(true, forKey: "migrated_to_service_management")
                UserDefaults.standard.removeObject(forKey: "launch_on_startup")
                logger.info("Successfully migrated login task to SMAppService.")
            }
            catch {
                logger.info("Failed to migrate login task to SMAppService.")
                return
            }
        }
        else {
            UserDefaults.standard.set(true, forKey: "migrated_to_service_management")
        }
    }

    @objc func launchPreferences() {
        if let window = settingsWindowController?.window {
            bringToFront(window)
            return
        }
        
        let storyboard = NSStoryboard(name: "Main", bundle: nil)
        if let viewController = storyboard.instantiateController(withIdentifier: "PreferencesHostingController") as? NSHostingController<SettingsView> {
            let window = SettingsWindow(viewController: viewController)
            window.isReleasedWhenClosed = false
            window.delegate = windowDelegate
            windowDelegate.onClose = { [weak self] in self?.settingsWindowController = nil }
            
            settingsWindowController = NSWindowController(window: window)
            bringToFront(window)
        }
    }
}

/// AirMute has no Dock icon, so macOS may refuse to activate it. `orderFrontRegardless` puts the window in front anyway.
func bringToFront(_ window: NSWindow) {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
}

import AppKit
import AVFoundation

extension AppDelegate {
    func initObservers(_ rpc: RPC) {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil) { notif in
            if let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                if app.bundleIdentifier == "com.hnc.Discord" {
                    logger.info("Discord is open.")
                    self.restartDiscordConnection(rpc)
                }
            }
        }
        
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { notif in
            if let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                if app.bundleIdentifier == "com.hnc.Discord" {
                    self.statusItemTitle = String(localized: "Inactive — Discord Not Open")
                    self.microphoneSession.setActive(false)
                    rpc.closeSocket()
                }
            }
        }
        
        // Calls usually end when the Mac sleeps. Ask Discord instead of assuming, so that the microphone is neither
        // left open outside of a call nor closed during one.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            rpc.handlerWorker.asyncAfter(deadline: .now() + 5) {
                guard rpc.isConnected else { return }
                self.syncVoiceState(rpc)
            }
        }
    }
}

import AVFAudio

extension AppDelegate {
    func initMuteStateHandler(_ rpc: RPC) throws {
        logger.info("Registering input mute state change handler")
        
        try AVAudioApplication.shared.setInputMuteStateChangeHandler { isMuted in
            #if DEBUG
            logger.info("[MuteStateHandler] Got input mute state change \(self.clientInitiatedAction ? "from Discord" : "from audio device"): isMuted=\(isMuted)")
            #endif
            
            if self.clientInitiatedAction {
                self.clientInitiatedAction = false
                return true
            }
            
            // Suppresses re-entrant calls caused by our own CoreAudio mute
            // writes; must stay outside the queue since DispatchQueue.sync is
            // not reentrant. Serialized with the banner-press path below.
            if self.systemMuteReentryGuard {
                self.systemMuteReentryGuard = false
                return true
            }
            
            return self.muteStateQueue.sync {
                let systemWideMicMuteEnabled = UserDefaults.standard.bool(forKey: "system_wide_mic_mute")
                
                if systemWideMicMuteEnabled {
                    self.systemMuteReentryGuard = true
                    SystemMicMuteController.setMute(isMuted)
                    self.systemMuteReentryGuard = false
                }
                
                guard let voiceSettings = try? rpc.getVoiceSettings() else {
                    logger.error("[MuteStateHandler] Failed to get voice settings.")
                    return systemWideMicMuteEnabled
                }
                
                if voiceSettings.data.deaf {
                    if isMuted { return true }
                    
                    if UserDefaults.standard.bool(forKey: "click_to_undeafen") {
                        do {
                            try rpc.setMicMuted(isMuted)
                            return true
                        }
                        catch {
                            logger.error("[MuteStateHandler] Unable to change mute state for Discord client: \(String(describing: error))")
                            return systemWideMicMuteEnabled
                        }
                    }
                    else { return false }
                }
                
                do {
                    try rpc.setMicMuted(isMuted)
                    return true
                }
                catch {
                    logger.error("Unable to change mute state for Discord client: \(String(describing: error))")
                    return systemWideMicMuteEnabled
                }
            }
        }
    }
}

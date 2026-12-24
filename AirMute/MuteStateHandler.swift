import AVFAudio
import Dispatch

/// Tells mute changes that AirMute made itself (to mirror Discord) apart from clicks on the AirPods.
///
/// It remembers which value to expect, and not just that a change is coming: if the system doesn't report a change
/// back, a plain flag would stay set and swallow the next real click.
final class MuteEcho {
    private let lock = NSLock()
    private var expectedValue: Bool?
    private var ignoreDeadline = DispatchTime(uptimeNanoseconds: 0)
    
    /// Treats every change in the next `seconds` as not being a click. Replaces any earlier period.
    func ignoreChanges(for seconds: TimeInterval) {
        lock.withLock { ignoreDeadline = .now() + seconds }
    }
    
    func expect(_ isMuted: Bool) {
        lock.withLock { expectedValue = isMuted }
    }
    
    func cancel() {
        lock.withLock { expectedValue = nil }
    }
    
    /// Whether `isMuted` is a change that didn't come from a click. Either way, nothing is expected afterwards.
    func consume(_ isMuted: Bool) -> Bool {
        lock.withLock {
            defer { expectedValue = nil }
            return expectedValue == isMuted || DispatchTime.now() < ignoreDeadline
        }
    }
}

extension AppDelegate {
    /// Makes the AirPods match Discord.
    func mirrorDiscordMuteState(_ settings: ResponseGetVoiceSettingsData) {
        let isMuted = settings.deaf || settings.mute
        
        // Discord sends this event for any voice setting, such as the volume.
        guard AVAudioApplication.shared.isInputMuted != isMuted else { return }
        
        muteEcho.expect(isMuted)
        do {
            try AVAudioApplication.shared.setInputMuted(isMuted)
        }
        catch {
            muteEcho.cancel()
            logger.error("[MuteStateHandler] Couldn't mirror Discord's mute state: \(String(describing: error))")
        }
    }
    
    func initMuteStateHandler(_ rpc: RPC) throws {
        logger.info("Registering input mute state change handler")
        
        let muteEcho = self.muteEcho
        
        try AVAudioApplication.shared.setInputMuteStateChangeHandler { isMuted in
            let isNotClick = muteEcho.consume(isMuted)
            
            #if DEBUG
            logger.info("[MuteStateHandler] Got input mute state change \(isNotClick ? "from Discord or the system" : "from audio device"): isMuted=\(isMuted)")
            #endif
            
            if isNotClick { return true }
            
            guard let voiceSettings = try? rpc.getVoiceSettings() else {
                logger.error("[MuteStateHandler] Failed to get voice settings.")
                return false
            }
            
            if voiceSettings.data.deaf {
                if isMuted { return true }
                if !UserDefaults.standard.bool(forKey: "click_to_undeafen") { return false }
            }
            
            do {
                try rpc.setMicMuted(isMuted)
                return true
            }
            catch {
                logger.error("[MuteStateHandler] Unable to change mute state for Discord client: \(String(describing: error))")
                return false
            }
        }
    }
}

import Foundation
import AVFAudio
import AppKit
import SwiftUI

extension AppDelegate {
    // The RPC handlers run on a background queue, and the menu can only be changed on the main thread.
    private func updateStatus(_ title: String) {
        DispatchQueue.main.async { self.statusItemTitle = title }
    }
    
    private func setInVoice(_ isInVoice: Bool) {
        microphoneSession.setActive(isInVoice)
        updateStatus(isInVoice ? "Active — In Voice" : "Inactive — Not in Voice")
    }
    
    /// Asks Discord whether there's a call right now. Events only report changes, so without this a call that was
    /// already going on when the connection was made would be missed.
    ///
    /// This blocks while it waits for Discord, so it has to run on `handlerWorker`.
    func syncVoiceState(_ rpc: RPC) {
        do {
            setInVoice(try rpc.getSelectedVoiceChannel().data != nil)
        }
        catch {
            logger.error("[RPC] Couldn't get the current voice channel: \(String(describing: error))")
        }
    }
    
    /// For errors that need the user to do something. Trying again on its own would only repeat them.
    private func stopReconnecting(_ rpc: RPC, status: String) {
        DispatchQueue.main.async {
            self.isReconnectBlocked = true
            self.statusItemTitle = status
        }
        rpc.closeSocket()
    }
    
    func initRPCEvents(_ rpc: RPC) {
        // When an input starts, macOS reports it as unmuted, as if the user had just unmuted it. Passing that on would
        // unmute someone who joined the call (or switched channels) muted. So ignore what macOS reports around the
        // start, and then make the AirPods match Discord instead of the other way around.
        let muteEcho = self.muteEcho
        microphoneSession.onWillStart = {
            muteEcho.ignoreChanges(for: 10)
        }
        microphoneSession.onStart = { [weak self] in
            muteEcho.ignoreChanges(for: 1)
            
            rpc.handlerWorker.asyncAfter(deadline: .now() + 1) {
                guard let self, let settings = try? rpc.getVoiceSettings() else { return }
                self.mirrorDiscordMuteState(settings.data)
            }
        }
        
        rpc.onConnect { rpcParam, event in
            do {
                let authentication = try rpcParam.authenticateOverRPC()
                
                rpc.user = authentication.data.user
                logger.info("[RPC] Connected to @\(authentication.data.user.username)!")
                
                _ = try rpcParam.subscribe(event: .voiceConnectionStatus)
                logger.info("[RPC] Successfully registered subscription for event type \(EventType.voiceConnectionStatus.rawValue)")
                _ = try rpcParam.subscribe(event: .voiceSettingsUpdate)
                logger.info("[RPC] Successfully registered subscription for event type \(EventType.voiceSettingsUpdate.rawValue)")
                
                try self.initMuteStateHandler(rpcParam)
                
                self.cancellable = NotificationCenter.default.publisher(for: AVAudioApplication.inputMuteStateChangeNotification)
                    .sink { notification in
                        // pass
                    }
                
                DispatchQueue.main.async {
                    self.resetReconnectDelay()
                    withAnimation { self.connectedToDiscord = true }
                }
                
                // Start from a known state, in case the microphone was left open by an earlier connection.
                self.setInVoice(false)
                self.syncVoiceState(rpcParam)
            }
            catch HTTPError.failed(let code, _) where code == 401 {
                logger.error("[RPC] Failed to connect - client secret is invalid")
                self.stopReconnecting(rpcParam, status: "Error — Invalid Client Secret")
            }
            catch HTTPError.failed(let code, _) where code == 400 {
                // Discord rejected the authorization itself. The usual cause is a missing redirect URI. Trying again
                // would bring up the authorization prompt over and over.
                logger.error("[RPC] Failed to connect - Discord rejected the authorization. Check that http://localhost is in the application's redirect URIs")
                self.stopReconnecting(rpcParam, status: "Error — Couldn't Obtain Authorization")
            }
            catch CommandError.failed(let code, let errorMessage) {
                if code == .oAuth2Error {
                    logger.error("[RPC] Failed to connect - couldn't obtain authorization: \(errorMessage)")
                    self.stopReconnecting(rpcParam, status: "Error — Couldn't Obtain Authorization")
                }
                else {
                    logger.error("[RPC] Got command error \(String(describing: code)): \(errorMessage)")
                    self.stopReconnecting(rpcParam, status: "Error — Command Failed")
                }
            }
            catch {
                // Most likely temporary, such as no internet access. Closing the socket makes the disconnect handler
                // try again later.
                logger.error("[RPC] onConnect block error: \(String(describing: error))")
                rpcParam.closeSocket()
            }
        }
        
        rpc.onEvent { rpcParam, eventType, event in
            if eventType == .voiceSettingsUpdate {
                do {
                    self.mirrorDiscordMuteState(try ResponseGetVoiceSettings.from(data: event).data)
                }
                catch {
                    logger.error(String(describing: error))
                }
            }
            else if eventType == .voiceConnectionStatus {
                do {
                    let state = try EventVoiceConnectionStatus.from(data: event).data.state
                    self.setInVoice(state != .disconnected)
                }
                catch {
                    logger.error(String(describing: error))
                }
            }
        }
        
        rpc.onDisconnect { [weak self] rpcParam, event in
            DispatchQueue.main.async {
                // Ignore the end of an old connection if there's already a new one.
                guard let self, !rpcParam.isConnected else { return }
                
                // Discord can't report the end of the call anymore, so the microphone must not stay open.
                self.microphoneSession.setActive(false)
                rpcParam.user = nil
                withAnimation { self.connectedToDiscord = false }

                switch event.code {
                case .invalidClientID:
                    self.isReconnectBlocked = true
                    self.statusItemTitle = "Error — Invalid Client ID"
                    logger.error("[RPC] Failed to connect - Invalid Client ID: \(event.message)")
                case .invalidOrigin:
                    self.isReconnectBlocked = true
                    self.statusItemTitle = "Error — Invalid RPC Origin"
                    logger.error("[RPC] Failed to connect - Invalid RPC Origin: \(event.message)")
                case .invalidVersion, .invalidEncoding:
                    self.isReconnectBlocked = true
                    self.statusItemTitle = "Error — Unable to Connect"
                    logger.error("[RPC] Got disconnect OpCode: \(event.code.rawValue) \(event.message)")
                default:
                    guard self.shouldReconnectToDiscord, !self.isReconnectBlocked else { return }
                    
                    guard isDiscordRunning() else {
                        self.statusItemTitle = String(localized: "Inactive — Discord Not Open")
                        return
                    }
                    
                    let delay = self.nextReconnectDelay()
                    logger.warning("[RPC] Disconnected (\(event.code.rawValue): \(event.message)); reconnecting in \(Int(delay)) s")
                    self.connectToDiscord(rpcParam, after: delay)
                }
            }
        }
    }
}

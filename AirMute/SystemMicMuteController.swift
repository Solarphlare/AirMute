import CoreAudio

/// Reads and mutates the mute state of the system's default input (microphone)
/// device. The change applies system-wide: every capturing app (Discord,
/// Google Meet, Zoom, ...) sees it. The default input device is resolved on
/// every call.
enum SystemMicMuteController {
    private static func defaultInputDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID()
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard status == noErr, dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            logger.error("[SystemMicMuteController] Failed to get default input device: OSStatus \(status)")
            return nil
        }

        return deviceID
    }

    static func isMuted() -> Bool {
        guard let device = defaultInputDevice() else { return false }

        var muted: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(device, &propertyAddress, 0, nil, &dataSize, &muted)

        guard status == noErr else {
            logger.error("[SystemMicMuteController] Failed to read mic mute state: OSStatus \(status)")
            return false
        }

        return muted != 0
    }

    @discardableResult
    static func setMute(_ mute: Bool) -> Bool {
        guard let device = defaultInputDevice() else {
            logger.error("[SystemMicMuteController] No default input device to mute.")
            return false
        }

        var value: UInt32 = mute ? 1 : 0
        let dataSize = UInt32(MemoryLayout<UInt32>.size)

        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectSetPropertyData(device, &propertyAddress, 0, nil, dataSize, &value)

        guard status == noErr else {
            logger.error("[SystemMicMuteController] Failed to set mic mute state to \(mute): OSStatus \(status)")
            return false
        }

        logger.info("[SystemMicMuteController] System mic mute set to \(mute).")
        return true
    }
}

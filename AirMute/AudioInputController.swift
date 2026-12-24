import AVFoundation

/// Decides when the microphone input is open.
///
/// macOS only delivers AirPods mute gestures to an app that has a running audio input, so one has to be open during a
/// call. Keeping it open at any other time drains the battery (and can keep the Mac awake), so the audio unit only
/// exists while `setActive(true)` is in effect.
///
/// All audio work happens on a private serial queue: starting a Bluetooth input can take a while, and must not block
/// the main thread or the RPC queues.
final class MicrophoneSession {
    /// Called on the session's queue right before each attempt to start the input.
    var onWillStart: (() -> Void)?

    /// Called on the session's queue every time the input starts, including when it moves to another device.
    var onStart: (() -> Void)?

    private let queue = DispatchQueue(label: "airmute.microphone-session", qos: .userInitiated)
    private var controller: AudioInputController?
    private var wantsInput = false
    private var pendingWork: DispatchWorkItem?

    private static let maximumStartAttempts = 3

    init() {
        var address = defaultInputDeviceAddress
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue
        ) { [weak self] _, _ in
            self?.defaultInputDeviceChanged()
        }

        if status != noErr {
            logger.error("[Audio] Couldn't observe the default input device: \(status)")
        }
    }

    /// Opens or closes the microphone input. Calling this repeatedly with the same value does nothing.
    func setActive(_ active: Bool) {
        queue.async {
            guard active != self.wantsInput else { return }
            self.wantsInput = active

            if active {
                self.startInput(attempt: 1)
            }
            else {
                self.stopInput()
                logger.info("[Audio] Microphone input closed")
            }
        }
    }

    private func startInput(attempt: Int) {
        guard wantsInput, controller == nil else { return }

        onWillStart?()
        if let newController = AudioInputController(), newController.start() {
            controller = newController
            logger.info("[Audio] Microphone input open on device \(newController.deviceID)")
            onStart?()
            return
        }

        logger.warning("[Audio] Couldn't open the microphone input (attempt \(attempt) of \(Self.maximumStartAttempts))")

        // A Bluetooth device may not be ready right after it connects. Give up after a few attempts; a change of
        // the default input device starts over.
        guard attempt < Self.maximumStartAttempts else { return }
        schedule(after: 1) { [weak self] in
            self?.startInput(attempt: attempt + 1)
        }
    }

    private func stopInput() {
        pendingWork?.cancel()
        pendingWork = nil
        controller?.stop()
        controller = nil
    }

    private func defaultInputDeviceChanged() {
        guard wantsInput else { return }

        // Connecting AirPods can change the default device several times in a row, so wait for it to settle.
        schedule(after: 0.5) { [weak self] in
            guard let self, self.wantsInput else { return }
            guard self.controller == nil || self.controller?.deviceID != getDefaultInputDeviceID() else { return }

            logger.info("[Audio] Default input device changed")
            self.stopInput()
            self.startInput(attempt: 1)
        }
    }

    private func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        pendingWork?.cancel()
        let work = DispatchWorkItem(block: block)
        pendingWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// Configure an audio unit to have macOS allow AirPods to mute the mic.
/// No audio is recorded — the logic for it isn't in here, and permission is never requested.
internal final class AudioInputController {
    /// The device this unit is attached to. It doesn't follow the default device; `MicrophoneSession` handles that.
    let deviceID: AudioDeviceID

    private var auHAL: AudioComponentInstance?
    private var inputBufferList: UnsafeMutableAudioBufferListPointer?
    private var maximumFrames: UInt32 = 0

    /// The audio is thrown away, so ask for large buffers: fewer callbacks mean fewer CPU wake-ups.
    private static let preferredBufferFrames: UInt32 = 4096

    init?() {
        guard let audioDeviceID = getDefaultInputDeviceID() else {
            return nil
        }
        deviceID = audioDeviceID

        var osStatus: OSStatus = noErr

        // Create an AUHAL instance.
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else {
            logger.error("[Audio] No HAL output component available")
            return nil
        }

        osStatus = AudioComponentInstanceNew(component, &auHAL)

        guard osStatus == noErr, let auHAL else {
            logger.error("[Audio] Couldn't create the audio unit: \(osStatus)")
            return nil
        }

        // Enable the input bus, and disable the output bus.
        let kInputElement: UInt32 = 1
        let kOutputElement: UInt32 = 0
        var kInputData: UInt32 = 1
        var kOutputData: UInt32 = 0
        let ioDataSize: UInt32 = UInt32(MemoryLayout<UInt32>.size)

        osStatus = AudioUnitSetProperty(
            auHAL,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            kInputElement,
            &kInputData,
            ioDataSize
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't enable the input bus: \(osStatus)")
            return nil
        }

        osStatus = AudioUnitSetProperty(
            auHAL,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            kOutputElement,
            &kOutputData,
            ioDataSize
        )

        if osStatus != noErr {
            logger.warning("[Audio] Couldn't disable the output bus: \(osStatus)")
        }

        var inputDevice: AudioDeviceID = audioDeviceID
        let inputDeviceSize: UInt32 = UInt32(MemoryLayout<AudioDeviceID>.size)

        osStatus = AudioUnitSetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioOutputUnitProperty_CurrentDevice),
            AudioUnitScope(kAudioUnitScope_Global),
            0,
            &inputDevice,
            inputDeviceSize
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't select the input device: \(osStatus)")
            return nil
        }

        // Adopt the stream format.
        var deviceFormat = AudioStreamBasicDescription()
        var desiredFormat = AudioStreamBasicDescription()
        var ioFormatSize: UInt32 = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)

        osStatus = AudioUnitGetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioUnitProperty_StreamFormat),
            AudioUnitScope(kAudioUnitScope_Input),
            kInputElement,
            &deviceFormat,
            &ioFormatSize
        )

        guard osStatus == noErr, deviceFormat.mChannelsPerFrame > 0 else {
            logger.error("[Audio] Couldn't read the device format: \(osStatus)")
            return nil
        }

        osStatus = AudioUnitGetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioUnitProperty_StreamFormat),
            AudioUnitScope(kAudioUnitScope_Output),
            kInputElement,
            &desiredFormat,
            &ioFormatSize
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't read the client format: \(osStatus)")
            return nil
        }

        // Same sample rate, same number of channels.
        desiredFormat.mSampleRate = deviceFormat.mSampleRate
        desiredFormat.mChannelsPerFrame = deviceFormat.mChannelsPerFrame

        // Canonical audio format.
        desiredFormat.mFormatID = kAudioFormatLinearPCM
        desiredFormat
            .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved
        desiredFormat.mFramesPerPacket = 1
        desiredFormat.mBytesPerFrame = UInt32(MemoryLayout<Float32>.size)
        desiredFormat.mBytesPerPacket = UInt32(MemoryLayout<Float32>.size)
        desiredFormat.mBitsPerChannel = 8 * UInt32(MemoryLayout<Float32>.size)

        osStatus = AudioUnitSetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioUnitProperty_StreamFormat),
            AudioUnitScope(kAudioUnitScope_Output),
            kInputElement,
            &desiredFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't set the client format: \(osStatus)")
            return nil
        }

        // Ask for the large buffer size. This only affects this process, and the device may refuse it.
        var requestedFrames = Self.preferredBufferFrames
        osStatus = AudioUnitSetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioDevicePropertyBufferFrameSize),
            AudioUnitScope(kAudioUnitScope_Global),
            0,
            &requestedFrames,
            UInt32(MemoryLayout<UInt32>.size)
        )

        if osStatus != noErr {
            logger.warning("[Audio] The device kept its default buffer size: \(osStatus)")
        }

        // Get the buffer frame size that is actually in use.
        var bufferSizeFrames: UInt32 = 0
        var bufferSizeFramesSize = UInt32(MemoryLayout<UInt32>.size)

        osStatus = AudioUnitGetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioDevicePropertyBufferFrameSize),
            AudioUnitScope(kAudioUnitScope_Global),
            0,
            &bufferSizeFrames,
            &bufferSizeFramesSize
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't read the buffer size: \(osStatus)")
            return nil
        }

        // Leave room for the buffer size to change while the unit is running.
        maximumFrames = max(bufferSizeFrames, Self.preferredBufferFrames)
        var framesPerSlice = maximumFrames
        osStatus = AudioUnitSetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioUnitProperty_MaximumFramesPerSlice),
            AudioUnitScope(kAudioUnitScope_Global),
            0,
            &framesPerSlice,
            UInt32(MemoryLayout<UInt32>.size)
        )

        if osStatus != noErr {
            logger.warning("[Audio] Couldn't set the maximum frames per slice: \(osStatus)")
        }

        let bufferSizeBytes: UInt32 = maximumFrames * UInt32(MemoryLayout<Float32>.size)
        let channels = Int(deviceFormat.mChannelsPerFrame)

        // The format is non-interleaved: one buffer per channel, each of them holding a single channel.
        let bufferList = AudioBufferList.allocate(maximumBuffers: channels)
        for i in 0 ..< channels {
            bufferList[i] = AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: bufferSizeBytes,
                mData: malloc(Int(bufferSizeBytes))
            )
        }
        inputBufferList = bufferList

        var callbackStruct = AURenderCallbackStruct(
            inputProc: { (
                inRefCon: UnsafeMutableRawPointer,
                ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                inTimeStamp: UnsafePointer<AudioTimeStamp>,
                inBusNumber: UInt32,
                inNumberFrame: UInt32,
                _: UnsafeMutablePointer<AudioBufferList>?
            ) -> OSStatus in

                let owner = Unmanaged<AudioInputController>.fromOpaque(inRefCon).takeUnretainedValue()
                owner.inputCallback(
                    ioActionFlags: ioActionFlags,
                    inTimeStamp: inTimeStamp,
                    inBusNumber: inBusNumber,
                    inNumberFrame: inNumberFrame
                )
                return noErr
            },
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )

        osStatus = AudioUnitSetProperty(
            auHAL,
            AudioUnitPropertyID(kAudioOutputUnitProperty_SetInputCallback),
            AudioUnitScope(kAudioUnitScope_Global),
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't set the input callback: \(osStatus)")
            return nil
        }

        osStatus = AudioUnitInitialize(auHAL)

        guard osStatus == noErr else {
            logger.error("[Audio] Couldn't initialize the audio unit: \(osStatus)")
            return nil
        }
    }

    deinit {
        if let auHAL {
            AudioOutputUnitStop(auHAL)
            AudioUnitUninitialize(auHAL)
            AudioComponentInstanceDispose(auHAL)
        }
        if let inputBufferList {
            for buffer in inputBufferList {
                free(buffer.mData)
            }
            free(inputBufferList.unsafeMutablePointer)
        }
    }

    /// Runs on the realtime audio thread: no logging, locking or allocating in here.
    private func inputCallback(
        ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        inTimeStamp: UnsafePointer<AudioTimeStamp>,
        inBusNumber: UInt32,
        inNumberFrame: UInt32
    ) {
        guard let inputBufferList, let auHAL, inNumberFrame <= maximumFrames else { return }

        // AudioUnitRender overwrites the sizes with what it rendered, so they have to be set again every time.
        let byteCount = inNumberFrame * UInt32(MemoryLayout<Float32>.size)
        for i in 0 ..< inputBufferList.count {
            inputBufferList[i].mDataByteSize = byteCount
        }

        _ = AudioUnitRender(
            auHAL,
            ioActionFlags,
            inTimeStamp,
            inBusNumber,
            inNumberFrame,
            inputBufferList.unsafeMutablePointer
        )
    }

    func start() -> Bool {
        guard let auHAL else { return false }

        let status: OSStatus = AudioOutputUnitStart(auHAL)
        if status != noErr {
            logger.error("[Audio] Couldn't start the audio unit: \(status)")
        }
        return status == noErr
    }

    func stop() {
        guard let auHAL else { return }
        AudioOutputUnitStop(auHAL)
    }
}

private let defaultInputDeviceAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDefaultInputDevice,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
)

private func getDefaultInputDeviceID() -> AudioDeviceID? {
    var deviceID = AudioDeviceID(kAudioObjectUnknown)
    var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
    var propertyAddress = defaultInputDeviceAddress

    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &propertyAddress,
        0,
        nil,
        &dataSize,
        &deviceID
    )

    guard status == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
        return nil
    }

    return deviceID
}

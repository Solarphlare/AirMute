import IOBluetooth

enum AirPodsModel: UInt16 {
    case gen1 = 0x2002
    case gen2 = 0x200F
    case gen3 = 0x2013
    case gen4 = 0x201B
    case max1 = 0x200A
    case max1UsbC = 0x201F
    case max2 = 0x202D
    case pro1 = 0x200E
    case pro2 = 0x2014
    case pro2UsbC = 0x2024
    case pro3 = 0x202F
}

let unsupportedRegularAirPodsModels: Set<AirPodsModel> = [.gen1, .gen2]
fileprivate let regularAirPodsModels: Set<AirPodsModel> = [.gen3, .gen4]
fileprivate let airpodsMaxModels: Set<AirPodsModel> = [.max1, .max1UsbC, .max2]
fileprivate let airpodsProModels: Set<AirPodsModel> = [.pro1, .pro2, .pro2UsbC, .pro3]

enum AirPodsVariant: String {
    case unsupportedBase = "Unsupported Base" // Gen 1, Gen 2
    case base = "Base" // Gen 3, Gen 4
    case pro = "Pro"
    case max = "Max"
}

struct ConnectedAirPods {
    var variants = Set<AirPodsVariant>()
    var models = Set<AirPodsModel>()
}

// The continuation is the only mutable state, and the lock guards it.
private final class SDPQuery: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    func perform(on device: IOBluetoothDevice) async -> Bool {
        await withCheckedContinuation { continuation in
            lock.withLock { self.continuation = continuation }

            // Don't wait forever if the device goes away during the query.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                self.complete(success: false)
            }

            if device.performSDPQuery(self) != kIOReturnSuccess {
                complete(success: false)
            }
        }
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        complete(success: status == kIOReturnSuccess)
    }

    private func complete(success: Bool) {
        let continuation = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: success)
    }
}

/// The device's identification record. It's normally cached from when the device was paired, and is only requested over
/// Bluetooth if it's missing.
private func getIdentificationRecord(of device: IOBluetoothDevice) async -> IOBluetoothSDPServiceRecord? {
    let uuid = IOBluetoothSDPUUID(uuid16: 0x1200)
    if let record = device.getServiceRecord(for: uuid) { return record }
    
    guard await SDPQuery().perform(on: device) else { return nil }
    return device.getServiceRecord(for: uuid)
}

func getConnectedAirPods() async -> ConnectedAirPods {
    guard let pairedDevices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return ConnectedAirPods() }
    var connectedAirPods = ConnectedAirPods()
    
    var appleAudioDevices = [String]()

    // Only look at audio devices (major class 4), so that keyboards, mice and the like aren't bothered.
    for device in pairedDevices where device.isConnected()
        && device.deviceClassMajor == 0x04 {
        guard
            let record = await getIdentificationRecord(of: device),
            let vendorID = record.getAttributeDataElement(0x0201)?.getNumberValue()?.uint16Value,
            vendorID == 0x004C,
            device.isHandsFreeDevice,
            let productID = record.getAttributeDataElement(0x0202)?.getNumberValue()?.uint16Value
        else { continue }

        guard let model = AirPodsModel(rawValue: productID) else {
            appleAudioDevices.append("0x\(String(productID, radix: 16))")
            continue
        }
        
        appleAudioDevices.append("0x\(String(productID, radix: 16)) (\(String(describing: model)))")
        connectedAirPods.models.insert(model)
        
        if unsupportedRegularAirPodsModels.contains(model) { connectedAirPods.variants.insert(.unsupportedBase) }
        else if regularAirPodsModels.contains(model) { connectedAirPods.variants.insert(.base) }
        else if airpodsMaxModels.contains(model) { connectedAirPods.variants.insert(.max) }
        else if airpodsProModels.contains(model) { connectedAirPods.variants.insert(.pro) }
    }

    logger.info("[BluetoothController] Refreshed list of connected Apple audio devices: \(appleAudioDevices.joined(separator: ", "))")
    return connectedAirPods
}

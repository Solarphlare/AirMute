import Foundation

public enum RPCError: Error {
    case appSandboxed
    case socketCreation(error: Error?)
    case udsNotFound(path: String)
    case notConnected
    case receiveFailed(code: Int32)
    case invalidFrame(length: Int)
}
extension RPCError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .appSandboxed:
            return NSLocalizedString(
                "Can't connect using UDS RPC within a sandboxed app",
                comment: ""
            )
        case .socketCreation(let error):
            return NSLocalizedString(
                "Socket creation failed\(error != nil ? ": \(error!.localizedDescription)" : "")",
                comment: ""
            )
        case .udsNotFound(let path):
            return NSLocalizedString(
                "Discord Unix Domain Socket not found in path: \(path)",
                comment: ""
            )
        case .notConnected:
            return NSLocalizedString(
                "Not connected to Discord",
                comment: ""
            )
        case .receiveFailed(let code):
            return NSLocalizedString(
                "Reading from the socket failed (errno \(code))",
                comment: ""
            )
        case .invalidFrame(let length):
            return NSLocalizedString(
                "Received a frame with an invalid length (\(length) bytes)",
                comment: ""
            )
        }
    }
}

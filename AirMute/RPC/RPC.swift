import Foundation
import Socket

class RPC {
    /// Guards `socket` and `pendingRequests`.
    internal let lock = NSLock()
    internal let sendLock = NSLock()
    internal var socket: Socket?
    internal var pendingRequests = [String: PendingRequest]()
    let clientId: String
    let clientSecret: String
    var user: User? = nil
    
    internal let rpcWorker: DispatchQueue
    internal let handlerWorker: DispatchQueue
    
    internal let cmdTimeout = 1000
    
    internal var connectHandler: ((_ rpc: RPC, _ eventReady: EventReady) -> Void)?
    internal var eventHandler: ((_ rpc: RPC, _ eventType: EventType, _ event: Data) -> Void)?
    internal var disconnectHandler: ((_ rpc: RPC, _ closeError: EventClose) -> Void)?
    internal var responseHandler: ((_ rpc: RPC, _ nonce: String, _ commandType: CommandType, _ response: Data) -> Void)?
    internal var errorHandler:      ((_ rpc: RPC, _ nonce: String, _ eventError: EventError) -> Void)?
    
    init(clientId: String, clientSecret: String) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        
        self.rpcWorker = DispatchQueue(
            label: "discord.rpc.worker.\(ProcessInfo.processInfo.processIdentifier)",
            qos: .userInitiated
        )
        
        self.handlerWorker = DispatchQueue(
            label: "discord.handler.worker.\(ProcessInfo.processInfo.processIdentifier)",
            qos: .userInitiated
        )
    }
    
}

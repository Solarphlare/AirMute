import Foundation
import Darwin
import Socket

/// A command that was sent to Discord and is waiting for its response.
final class PendingRequest {
    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<Data, Error>?
}

/// Frames are a few kilobytes at most. Anything near this means that the stream is corrupted.
private let maximumFrameLength: UInt32 = 16 * 1024 * 1024

extension RPC {
    var isConnected: Bool {
        return lock.withLock { self.socket != nil }
    }

    /// Ends the connection. The receive loop notices, and calls the disconnect handler exactly once.
    ///
    /// This only shuts the socket down. The descriptor is closed when the last reference to the socket goes away, so
    /// it can't be reused by the system while another thread is still reading from it.
    func closeSocket() {
        let socket = lock.withLock { () -> Socket? in
            defer { self.socket = nil }
            return self.socket
        }

        if let socket {
            _ = Darwin.shutdown(socket.socketfd, Int32(SHUT_RDWR))
        }

        failPendingRequests()
    }

    public func connect() throws {
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil {
            throw RPCError.appSandboxed
        }

        let path = NSTemporaryDirectory()
        for suffix in udsSuffixRange {
            let socketPath = "\(path)discord-ipc-\(suffix)"
            guard FileManager.default.fileExists(atPath: socketPath) else { continue }

            let candidate: Socket
            do {
                candidate = try Socket.create(family: .unix, proto: .unix)
                try candidate.setBlocking(mode: true)
            } catch {
                throw RPCError.socketCreation(error: error)
            }

            try? candidate.connect(to: socketPath)
            guard candidate.isConnected else { continue }

            logger.info("[RPC] Connected to socket at \(socketPath)")
            lock.withLock { self.socket = candidate }

            do {
                try self.send(try RequestHandshake(clientID: self.clientId).jsonString(), .handshake)
            } catch {
                self.closeSocket()
                throw error
            }

            self.receive(on: candidate)
            return
        }

        throw RPCError.udsNotFound(path: path)
    }

    func send(_ msg: String, _ opCode: OPCode) throws {
        guard let socket = lock.withLock({ self.socket }) else {
            throw RPCError.notConnected
        }

        let payload = Data(msg.utf8)
        var frame = Data(capacity: 8 + payload.count)
        withUnsafeBytes(of: opCode.rawValue.littleEndian) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(payload)

        // Commands can be sent from several threads. Their frames must not get mixed up.
        try sendLock.withLock {
            _ = try socket.write(from: frame)
        }
    }

    /// Sends a command and blocks until its response arrives, the connection ends, or `timeout` milliseconds pass.
    func syncResponse(
        requestJSON: String,
        nonce: String,
        timeout: Int? = nil,
        disableTimeout: Bool = false
    ) throws -> Data {
        let request = PendingRequest()
        lock.withLock { self.pendingRequests[nonce] = request }
        defer { lock.withLock { self.pendingRequests[nonce] = nil } }

        try self.send(requestJSON, .frame)

        if disableTimeout {
            request.semaphore.wait()
        } else {
            let milliseconds = timeout ?? self.cmdTimeout
            if request.semaphore.wait(timeout: .now() + .milliseconds(milliseconds)) == .timedOut {
                throw CommandError.timeout(timeout: milliseconds)
            }
        }

        guard let result = lock.withLock({ request.result }) else {
            throw CommandError.responseMalformed
        }
        return try result.get()
    }

    private func completeRequest(nonce: String, with result: Result<Data, Error>) {
        lock.withLock {
            guard let request = self.pendingRequests.removeValue(forKey: nonce) else { return }
            request.result = result
            request.semaphore.signal()
        }
    }

    /// Without this, a thread waiting for a response (such as the authorization prompt, which has no timeout) would
    /// stay blocked forever once the connection is gone.
    private func failPendingRequests() {
        lock.withLock {
            for request in self.pendingRequests.values {
                request.result = .failure(RPCError.notConnected)
                request.semaphore.signal()
            }
            self.pendingRequests.removeAll()
        }
    }

    private func receive(on socket: Socket) {
        self.rpcWorker.async {
            var closeEvent = EventClose(code: .socketDisconnected, message: "Socket Disconnected")
            var isReceiving = true

            while isReceiving {
                // This block runs for as long as the connection lasts, so its autorelease pool has to be drained here.
                autoreleasepool { () -> Void in
                    do {
                        guard let (opCode, payload) = try self.readFrame(from: socket) else {
                            isReceiving = false
                            return
                        }

                        switch opCode {
                        case .close:
                            if let event = try? EventClose.from(data: payload) {
                                closeEvent = event
                            }
                            isReceiving = false
                        case .ping:
                            try? self.send(String(decoding: payload, as: UTF8.self), .pong)
                        case .frame:
                            self.handleFrame(payload)
                        default:
                            logger.warning("[RPC] Receive: ignored a frame with an unexpected opcode")
                        }
                    } catch {
                        logger.error("[RPC] Receive: failed with error: \(error.localizedDescription)")
                        isReceiving = false
                    }
                }
            }

            _ = Darwin.shutdown(socket.socketfd, Int32(SHUT_RDWR))
            self.lock.withLock {
                if self.socket === socket { self.socket = nil }
            }
            self.failPendingRequests()

            self.handlerWorker.async {
                self.disconnectHandler?(self, closeEvent)
            }
        }
    }

    /// Reads one whole frame. Returns `nil` when Discord has closed the connection.
    private func readFrame(from socket: Socket) throws -> (OPCode?, Data)? {
        guard let header = try readBytes(8, from: socket) else { return nil }

        let opValue = header.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        }
        let length = header.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        }

        guard length <= maximumFrameLength else {
            throw RPCError.invalidFrame(length: Int(length))
        }

        // The payload always has to be read, even if the opcode is unknown, or the next header would be misread.
        guard let payload = try readBytes(Int(length), from: socket) else { return nil }
        return (OPCode(rawValue: opValue), payload)
    }

    /// Reads exactly `count` bytes: a stream socket is free to deliver a message in several pieces.
    /// This blocks without using the CPU until there is data. Returns `nil` when the connection was closed.
    private func readBytes(_ count: Int, from socket: Socket) throws -> Data? {
        var data = Data(count: count)
        var received = 0

        while received < count {
            let offset = received
            let result = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int in
                return Darwin.recv(socket.socketfd, buffer.baseAddress! + offset, count - offset, 0)
            }

            if result > 0 {
                received += result
            } else if result == 0 {
                return nil
            } else {
                let code = errno
                if code == EINTR { continue }
                throw RPCError.receiveFailed(code: code)
            }
        }

        return data
    }

    // The payloads can hold access tokens, and people attach the log file to bug reports. Never log their contents.
    private func handleFrame(_ data: Data) {
        do {
            let frame = try Frame.from(data: data)

            if frame.evt == .error {
                try handleError(frame, data)
            } else if frame.cmd == .dispatch {
                try handleEvent(frame, data)
            } else if let nonce = frame.nonce {
                if try isNonceAsync(nonce: nonce) {
                    self.handlerWorker.async {
                        self.responseHandler?(self, nonce, frame.cmd, data)
                    }
                } else {
                    completeRequest(nonce: nonce, with: .success(data))
                }
            }
        } catch {
            logger.error("[RPC] Couldn't handle a frame of \(data.count) bytes: \(String(describing: error))")
        }
    }

    private func handleError(_ frame: Frame, _ data: Data) throws {
        guard let nonce = frame.nonce else {
            logger.error("[RPC] Discord reported an error that doesn't belong to any command")
            return
        }

        if try isNonceAsync(nonce: nonce) {
            let event = try EventError.from(data: data)
            self.handlerWorker.async {
                self.errorHandler?(self, nonce, event)
            }
        } else if let event = try? EventError.from(data: data) {
            completeRequest(
                nonce: nonce,
                with: .failure(CommandError.failed(code: event.data.code, message: event.data.message))
            )
        } else {
            completeRequest(nonce: nonce, with: .failure(CommandError.responseMalformed))
        }
    }

    private func handleEvent(_ frame: Frame, _ data: Data) throws {
        guard let eventType = frame.evt else {
            logger.warning("[RPC] Ignored an event of an unknown type")
            return
        }

        if eventType == .ready {
            let readyEvent = try EventReady.from(data: data)
            self.handlerWorker.async {
                self.connectHandler?(self, readyEvent)
            }
        } else {
            self.handlerWorker.async {
                self.eventHandler?(self, eventType, data)
            }
        }
    }
}

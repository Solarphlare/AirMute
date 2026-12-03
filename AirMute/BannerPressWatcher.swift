import Foundation

/// Headset mute presses that macOS routes to the app currently capturing the
/// mic (Google Chrome / Meet, Zoom, ...) are rejected with a banner and never
/// reach the AVAudioApplication mute handler. audioaccessoryd logs each of
/// them at the default level as "Mute Control: Show Banner ... mute action:
/// RejectChimeWithBanner", so they are picked up here with `log stream`:
/// invert the current system mic mute and sync the new state to Discord.
final class BannerPressWatcher {
    private static let bannerActionText = "RejectChimeWithBanner"
    private static let dedupWindow: TimeInterval = 0.25
    private static let restartDelays: [TimeInterval] = [1, 2, 5, 10, 20, 30]
    private static let backoffResetUptime: TimeInterval = 60
    private static let stopTimeout: TimeInterval = 2

    private weak var delegate: AppDelegate?

    private let lock = NSLock()
    private var process: Process?
    private var pendingBytes: [UInt8] = []
    private var processStartedAt: Date?
    private var restartAttempt = 0
    private var restartTask: Task<Void, Never>?
    private var stopped = false
    private var lastEventTime: Date?

    init(delegate: AppDelegate) {
        self.delegate = delegate
    }

    func start() {
        lock.lock()
        stopped = false
        lock.unlock()

        spawnLogStream()
    }

    func stop() {
        lock.lock()
        stopped = true
        let currentProcess = process
        process = nil
        let task = restartTask
        restartTask = nil
        lock.unlock()

        task?.cancel()

        guard let process = currentProcess else { return }

        process.terminationHandler = nil
        if let pipe = process.standardOutput as? Pipe {
            pipe.fileHandleForReading.readabilityHandler = nil
        }

        if process.isRunning {
            process.interrupt()

            let deadline = Date().addingTimeInterval(Self.stopTimeout)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }

            if process.isRunning {
                logger.warning("[BannerPressWatcher] log stream ignored SIGINT, sending SIGKILL")
                kill(process.processIdentifier, SIGKILL)
            }
        }

        process.waitUntilExit()
        logger.info("[BannerPressWatcher] log stream stopped")
    }

    private func spawnLogStream() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        pendingBytes.removeAll()
        processStartedAt = Date()
        lock.unlock()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = [
            "stream",
            "--style", "syslog",
            "--predicate", "process == \"audioaccessoryd\" AND eventMessage CONTAINS \"mute action\""
        ]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData

            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }

            self?.consume(data: data)
        }

        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            if let pipe = process.standardOutput as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            self.handleProcessExit()
        }

        do {
            try process.run()
            lock.lock()
            self.process = process
            lock.unlock()
            logger.info("[BannerPressWatcher] Unified log stream started (pid \(process.processIdentifier))")
        }
        catch {
            logger.error("[BannerPressWatcher] Failed to start log stream: \(String(describing: error))")
            scheduleRestart()
        }
    }

    private func handleProcessExit() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        let startedAt = processStartedAt
        lock.unlock()

        if let startedAt {
            let uptime = Date().timeIntervalSince(startedAt)

            if uptime >= Self.backoffResetUptime {
                lock.lock()
                restartAttempt = 0
                lock.unlock()
                logger.info("[BannerPressWatcher] log stream ran for \(Int(uptime))s, backoff reset")
            }
            else {
                logger.warning("[BannerPressWatcher] log stream exited after \(Int(uptime))s")
            }
        }

        scheduleRestart()
    }

    private func scheduleRestart() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        let delay = Self.restartDelays[min(restartAttempt, Self.restartDelays.count - 1)]
        restartAttempt += 1
        lock.unlock()

        logger.warning("[BannerPressWatcher] Restarting log stream in \(Int(delay))s")

        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))

            guard let self, !Task.isCancelled else { return }

            self.lock.lock()
            let shouldSpawn = !self.stopped
            self.lock.unlock()

            guard shouldSpawn else { return }
            self.spawnLogStream()
        }

        lock.lock()
        restartTask = task
        lock.unlock()
    }

    private func consume(data: Data) {
        lock.lock()
        pendingBytes.append(contentsOf: data)

        var lines: [String] = []
        while let index = pendingBytes.firstIndex(of: 0x0A) {
            let lineBytes = pendingBytes[..<index]
            pendingBytes.removeSubrange(...index)

            if let line = String(bytes: lineBytes, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        lock.unlock()

        for line in lines {
            handle(line: line)
        }
    }

    private func handle(line: String) {
        guard line.contains(Self.bannerActionText) else { return }

        lock.lock()
        let now = Date()

        // audioaccessoryd logs more than one line per press, so dedup is
        // purely time-based: any event within the window is the same press.
        if let lastEventTime,
           now.timeIntervalSince(lastEventTime) < Self.dedupWindow {
            lock.unlock()
            logger.info("[BannerPressWatcher] Event within \(Int(Self.dedupWindow * 1000))ms of the last one, treated as the same press")
            return
        }

        lastEventTime = now
        lock.unlock()

        logger.info("[BannerPressWatcher] Mute press was routed to a capturing app; inverting system mic mute")
        delegate?.applyBannerMuteInversion()
    }
}

extension AppDelegate {
    func startBannerPressWatcher() {
        bannerPressWatcher = BannerPressWatcher(delegate: self)
        bannerPressWatcher?.start()
    }

    // Runs on muteStateQueue, serialized with the mute state handler.
    func applyBannerMuteInversion() {
        muteStateQueue.sync {
            guard UserDefaults.standard.bool(forKey: "system_wide_mic_mute") else {
                logger.info("[BannerPressWatcher] Press ignored: system-wide mic mute is off")
                return
            }

            let newMuted = !SystemMicMuteController.isMuted()

            systemMuteReentryGuard = true
            SystemMicMuteController.setMute(newMuted)
            systemMuteReentryGuard = false

            guard connectedToDiscord, let rpc else {
                logger.info("[BannerPressWatcher] Discord not connected — system mute only")
                return
            }

            do {
                try rpc.setMicMuted(newMuted)
            }
            catch {
                logger.error("[BannerPressWatcher] Unable to sync mute state to Discord: \(String(describing: error))")
            }
        }
    }
}

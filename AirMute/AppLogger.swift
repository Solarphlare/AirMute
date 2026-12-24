import Foundation
import os
import AppKit

class AppLogger {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AirMute", category: "AirMute-UserLogs")
    static let logFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/AirMute.log", directoryHint: .notDirectory)
    
    private static let maximumFileSize: UInt64 = 5_000_000
    
    /// Messages come from several threads. Writing them on one queue keeps the file consistent, and callers don't
    /// have to wait for the disk.
    private let queue = DispatchQueue(label: "airmute.logger", qos: .utility)
    private var fileHandle: FileHandle?
    
    func info(_ message: String) {
        write(message, level: "INFO")
        logger.info("\(message)")
    }
    
    func warning(_ message: String) {
        write(message, level: "WARNING")
        logger.warning("\(message)")
    }
    
    func error(_ message: String) {
        write(message, level: "ERROR")
        logger.error("\(message)")
    }
    
    /// Waits until everything logged so far is in the file.
    func flush() {
        queue.sync {}
    }
    
    init() {
        createFile()
    }
    
    private func write(_ message: String, level: String) {
        let line = Data("\(Date.now) [\(level)] \(message)\n".utf8)
        
        queue.async {
            if !FileManager.default.fileExists(atPath: Self.logFile.path(percentEncoded: false)) {
                self.createFile()
            }
            
            guard let fileHandle = self.fileHandle else { return }
            
            do {
                if try fileHandle.seekToEnd() >= Self.maximumFileSize {
                    try fileHandle.truncate(atOffset: 0)
                }
                try fileHandle.write(contentsOf: line)
            }
            catch {
                self.logger.error("Failed to write to the log file")
            }
        }
    }
    
    /// Creates an empty log file, replacing the current one.
    private func createFile() {
        try? fileHandle?.close()
        FileManager.default.createFile(atPath: Self.logFile.path(percentEncoded: false), contents: nil, attributes: nil)
        fileHandle = try? FileHandle(forWritingTo: Self.logFile)
        
        if fileHandle == nil {
            logger.error("Failed to initialise FileHandle for log file, no subsequent logs will be written to disk")
        }
    }
}

extension AppDelegate {
    @objc func saveLogFileToDesktop() {
        let desktopDirectory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop")
        var destination = desktopDirectory.appending(path: "AirMute.log")
        if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            destination = desktopDirectory.appending(path: "AirMute-\(Int(Date.now.timeIntervalSince1970)).log")
        }
        
        logger.flush()
        do {
            try FileManager.default.copyItem(at: AppLogger.logFile, to: destination)
        }
        catch {
            let alert = NSAlert(error: error)
            alert.informativeText = error.localizedDescription
            alert.messageText = "Failed to Copy Log File"
            _ = alert.runModal()
        }
    }
}

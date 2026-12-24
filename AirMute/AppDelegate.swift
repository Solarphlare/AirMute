import AppKit
import SwiftUI
import AVFAudio
import Combine
import AVFoundation

@main
class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var connectedAirPodsVariants = Set<AirPodsVariant>()
    @Published var connectedAirPodsModels = Set<AirPodsModel>()
    @Published var connectedToDiscord = false
    @Published var isMicrophoneConnected = false {
        didSet {
            if !isMicrophoneConnected {
                self.statusItem.title = String(localized: "Inactive — No Microphone Connected")
            }
            else {
                self.statusItem.title = self.statusItemTitle
            }
        }
    }
    
    let microphoneSession = MicrophoneSession()
    let muteEcho = MuteEcho()
    var cancellable: AnyCancellable?
    var settingsWindowController: NSWindowController?
    
    var statusItemTitle = "Inactive — Discord Not Open" {
        didSet {
            if isMicrophoneConnected {
                self.statusItem.title = self.statusItemTitle
            }
        }
    }
    
    var statusBarMenuItem: NSStatusItem!
    var statusItem: NSMenuItem!
    var updateMenuItem = NSMenuItem(title: String(localized: "Install Update..."), action: #selector(openReleasesPage), keyEquivalent: "")
    
    var rpc: RPC?
    var discordConnectionTask: Task<Void, Never>?
    var shouldReconnectToDiscord = true
    /// Set after an error that trying again can't fix, such as wrong credentials.
    var isReconnectBlocked = false
    private var reconnectDelay: TimeInterval = 1
    private var connectionAttemptID = 0
    
    let windowDelegate = WindowDelegate()
    
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        if UserDefaults.standard.bool(forKey: "update_available") {
            if let installedVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                let installedVersionSplit = installedVersion.split(separator: ".").compactMap({ i in Int(i) })

                if let latestVersionSplit = UserDefaults.standard.array(forKey: "latest_version") as? [Int],
                   !UpdateChecker.isVersion(latestVersionSplit, newerThan: installedVersionSplit) {
                    logger.info("Installed version is up to date with or newer than the cached latest version")
                    UserDefaults.standard.set(false, forKey: "update_available")
                    UserDefaults.standard.removeObject(forKey: "latest_version")
                }
            }
        }
        
        // The same default that the settings window shows.
        UserDefaults.standard.register(defaults: ["click_to_undeafen": true])
        
        migrateToSMAppService()
        makeMenu()
        
        // The menu only shows the other statuses while there's a microphone, so this has to come first.
        isMicrophoneConnected = AVCaptureDevice.default(for: .audio) != nil
        
        let clientId = UserDefaults.standard.string(forKey: "client_id")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = UserDefaults.standard.string(forKey: "client_secret")?.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if clientId == nil || clientId!.isEmpty || clientSecret == nil || clientSecret!.isEmpty {
            statusItemTitle = String(localized: "Inactive — Missing Settings Values")
            logger.error("Missing settings values.")
            return
        }
        
        updateConnectedAirPods()
        
        let rpc = RPC(clientId: clientId!, clientSecret: clientSecret!)
        self.rpc = rpc

        initRPCEvents(rpc)
        initObservers(rpc)
        
        if isDiscordRunning() {
            connectToDiscord(rpc)
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(audioCaptureDeviceConnected), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        
        NotificationCenter.default.addObserver(self, selector: #selector(audioCaptureDeviceWasDisconnected), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        
        if !UserDefaults.standard.bool(forKey: "update_available") {
            let timer = Timer.scheduledTimer(withTimeInterval: 60 * 60 * 6, repeats: true) { _ in
                Task {
                    await UpdateChecker.checkForUpdates()
                }
            }
            
            timer.tolerance = 60 * 30
            timer.fire()
        }
    }
    
    /// Connects to Discord, retrying with increasing delays for as long as Discord is running.
    /// Must be called on the main thread.
    func connectToDiscord(_ rpc: RPC, after initialDelay: TimeInterval = 0) {
        guard discordConnectionTask == nil, !rpc.isConnected else { return }

        self.statusItemTitle = String(localized: "Trying to connect...")
        
        connectionAttemptID += 1
        let attemptID = connectionAttemptID
        
        discordConnectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                // A newer attempt may have replaced this one.
                if self.connectionAttemptID == attemptID { self.discordConnectionTask = nil }
            }

            var delay = initialDelay

            while !Task.isCancelled && self.shouldReconnectToDiscord {
                if delay > 0 {
                    do {
                        // The tolerance lets the system group this with other wake-ups.
                        try await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay / 4))
                    } catch {
                        return
                    }
                }

                guard isDiscordRunning() else {
                    self.statusItemTitle = String(localized: "Inactive — Discord Not Open")
                    return
                }

                do {
                    try rpc.connect()
                    return
                }
                catch {
                    logger.error("[RPC] Connection process threw an exception: \(String(describing: error))")
                    self.statusItemTitle = String(localized: "Can't Connect to Discord")
                }

                delay = self.nextReconnectDelay()
            }
        }
    }
    
    /// The delay only goes back to the start once Discord has accepted the connection (see `resetReconnectDelay`).
    /// Being able to open the socket isn't enough: Discord can accept it and close it right away, over and over.
    func nextReconnectDelay() -> TimeInterval {
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 60)
        return delay
    }
    
    func resetReconnectDelay() {
        reconnectDelay = 1
    }
    
    /// Starts over, forgetting any earlier failure. Used when Discord has just been opened.
    func restartDiscordConnection(_ rpc: RPC) {
        discordConnectionTask?.cancel()
        discordConnectionTask = nil
        isReconnectBlocked = false
        resetReconnectDelay()
        connectToDiscord(rpc)
    }
    
    // Which device the input is attached to is up to MicrophoneSession. These two only keep the UI up to date.
    @objc func audioCaptureDeviceConnected(notification: Notification) {
        guard let device = notification.object as? AVCaptureDevice, device.hasMediaType(.audio) else {
            return
        }
        
        DispatchQueue.main.async {
            self.updateConnectedAirPods()
            
            guard !self.isMicrophoneConnected else { return }
            logger.info("An audio capture device was connected.")
            withAnimation { self.isMicrophoneConnected = true }
        }
    }
    
    @objc func audioCaptureDeviceWasDisconnected(notification: Notification) {
        guard let device = notification.object as? AVCaptureDevice, device.hasMediaType(.audio) else {
            return
        }
        
        DispatchQueue.main.async {
            if AVCaptureDevice.default(for: .audio) == nil {
                logger.info("An audio capture device was disconnected, and none are left.")
                withAnimation { self.isMicrophoneConnected = false }
            }
            
            self.updateConnectedAirPods()
        }
    }
    
    @objc func openReleasesPage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/Solarphlare/AirMute/releases/latest")!)
    }
    
    
    @IBAction func menuItemClicked(_ sender: NSMenuItem) {
        if (sender.tag == 1) {
            NSWorkspace.shared.open(URL(string: "https://www.youtube.com/watch?v=FtutLA63Cp8")!)
        }
        else if (sender.tag == 2) {
            NSWorkspace.shared.open(URL(string: "https://www.youtube.com/watch?v=sqK-jh4TDXo")!)
        }
        else if (sender.tag == 3) {
            openDebugWindow()
        }
    }
    
    
    func applicationWillTerminate(_ aNotification: Notification) {
        shouldReconnectToDiscord = false
        discordConnectionTask?.cancel()
        microphoneSession.setActive(false)
        rpc?.closeSocket()
        logger.flush()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    func updateConnectedAirPods() {
        Task {
            let returnedAirPods = await getConnectedAirPods()
            DispatchQueue.main.async {
                withAnimation {
                    self.connectedAirPodsVariants = returnedAirPods.variants
                    self.connectedAirPodsModels = returnedAirPods.models
                }
            }
        }
    }
}

func isDiscordRunning() -> Bool {
    return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.hnc.Discord").isEmpty
}

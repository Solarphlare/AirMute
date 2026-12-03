# AirMute-Hybrid

A personal hybrid build of AirMute (Solarphlare/AirMute fork, Apple Silicon, macOS 14+). Pressing the mute button on the headphones (PowerBeats Pro) mutes the microphone **system-wide** (all apps: Discord, Google Meet in Chrome, Zoom) and at the same time syncs the mute state into Discord over RPC, so Discord's mute badge reflects it. State syncs in both directions.

## Changed files

| File | Changes |
|---|---|
| `AirMute/SystemMicMuteController.swift` | **New module.** Pure CoreAudio, no third-party dependencies: `defaultInputDevice()` (re-resolved on every call via `kAudioHardwarePropertyDefaultInputDevice`), `isMuted()` and `setMute(Bool)` via `kAudioDevicePropertyMute` in scope `kAudioObjectPropertyScopeInput`. |
| `AirMute/MuteStateHandler.swift` | The `AVAudioApplication.setInputMuteStateChangeHandler` handler (fires on headset mute-button presses macOS delivers to us): with "System-wide Mic Mute" enabled it first applies the requested state to the system mic via `SystemMicMuteController.setMute`, then, as before, sends the same state to Discord (`SET_VOICE_SETTINGS`). If Discord is disconnected / RPC fails, the system mute is still applied ("global mute" behavior) instead of being rejected as in the original. The `systemMuteReentryGuard` flag suppresses re-entrant invocations caused by our own CoreAudio mute writes (guard checks stay outside the shared queue: `DispatchQueue.sync` is not reentrant). The processing body runs on the serialized `muteStateQueue` shared with the BannerPressWatcher. |
| `AirMute/RPCEvents.swift` | Reverse sync: in the `voiceSettingsUpdate` event handler (mute changed from inside Discord) the same value is additionally applied to the system mic (`SystemMicMuteController.setMute`). |
| `AirMute/AppDelegate.swift` | 1) The `system_wide_mic_mute = true` default is registered at startup. 2) Automatic update checks (`UpdateChecker`, the `Timer.scheduledTimer` + `timer.fire()` timer) are fully disabled — this is a local build and must not offer updates to official releases. 3) New stored properties `systemMuteReentryGuard`, the serialized `muteStateQueue`, and `bannerPressWatcher`; the watcher starts at launch (before the Discord credentials check) and stops in `applicationWillTerminate`. |
| `AirMute/Settings Views/GeneralSettingsView.swift` | New **"System-wide Mic Mute"** toggle (default **on**). Off → behavior is exactly the original AirMute (Discord RPC only; a failed RPC blocks the change). |
| `AirMute/Menu.swift` | New **"System-wide Mic Mute"** item in the status-bar menu (first item after the status): one-click toggle, kept in sync with Settings → General (the same `system_wide_mic_mute` UserDefaults key), applies immediately without a relaunch; the checkmark refreshes via `NSMenuDelegate`. |
| `AirMute/BannerPressWatcher.swift` | **New component.** A `log stream` child process + line-by-line parsing: mute presses that macOS routed to the capturing app (`RejectChimeWithBanner`) invert the current system mute and sync the state to Discord. Time-based dedup (250 ms), watchdog restart (1 s → 30 s cap), clean shutdown without zombies. Details in the "Banner Press Watcher" section below. |
| `AirMute.xcodeproj/project.pbxproj` | `SystemMicMuteController.swift` and `BannerPressWatcher.swift` added to the target (PBXFileReference + PBXBuildFile + Sources). |

Untouched: bundle ID (`com.cominatyou.AirMute` — reuses the UserDefaults with the owner's OAuth credentials), version (`CFBundleShortVersionString` 2.5.0), App Sandbox (`AirMute.entitlements` explicitly sets `com.apple.security.app-sandbox = false`, so the RPC code doesn't fail).

## How the "press → system mute + Discord" flow works

1. The user presses the headset mute button → macOS calls the registered `setInputMuteStateChangeHandler` with the new state.
2. The handler (if `system_wide_mic_mute` is enabled, default on): `SystemMicMuteController.setMute(isMuted)` mutes the default input device at the CoreAudio level — **immediately visible to all apps** (Meet in Chrome, Zoom, etc.), whether or not Discord is connected.
3. The same `isMuted` is then sent to Discord via `rpc.setMicMuted` → `SET_VOICE_SETTINGS` — the red mute badge in Discord.
4. If Discord is disconnected or the RPC call fails, the system mute has already been applied (step 2) and the change is allowed (`return true`). Works as a plain global mute.
5. Reverse path: mute is toggled inside Discord → the `voiceSettingsUpdate` event → `AVAudioApplication.setInputMuted` plus the same mute applied to the system mic, so both sides always agree.
6. Original special cases preserved: while deafened in Discord, a repeated "mute" press changes nothing; "unmute" while deafened only works with Click to Undeafen enabled (otherwise the press is rejected and the system mute is not lifted).

Built app: `./AirMute-Hybrid.app` (Release, arm64, ad-hoc signature — `codesign -dv` shows `Signature=adhoc`, sandbox off). Build output: `build/Build/Products/Release/AirMute.app` (the build directory is not tracked in git).

Build command:

```sh
xcodebuild -project AirMute.xcodeproj -scheme AirMute -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" build
```

## Banner Press Watcher

Live testing surfaced a limitation of the handler path: when the mic is captured by a "voice" app (Google Chrome / Google Meet, Zoom, etc.), macOS routes the headset mute press to the capturing app, and the AVAudioApplication handler is **not** invoked. Instead, audioaccessoryd shows a rejection banner and writes a DEFAULT-level line to the unified log:

```
Mute Control: Show Banner for app name: Google Chrome Helper (Aperitif), appBundleID: com.google.Chrome.helper, mute action: RejectChimeWithBanner
```

Verified: 16 presses in a Meet call → exactly 16 such lines (1:1); when a press is accepted by our handler (the Discord case) there is no line. The paths are mutually exclusive per press.

### How it works

- The `BannerPressWatcher` component (`AirMute/BannerPressWatcher.swift`) spawns a child process
  `/usr/bin/log stream --style syslog --predicate 'process == "audioaccessoryd" AND eventMessage CONTAINS "mute action"'`
  and reads stdout line by line. Lines containing `RejectChimeWithBanner` are treated as mute presses the system rejected with a banner.
- The line carries no target state, so the new state = inversion of the current system mute of the default mic (`SystemMicMuteController`: read `kAudioDevicePropertyMute`, apply the inverse).
- After the inversion the new state is sent to Discord (`SET_VOICE_SETTINGS`) only when `connectedToDiscord`; Discord being unavailable never blocks the inversion. The inversion runs only when the "System-wide Mic Mute" toggle is on (`system_wide_mic_mute`).
- **Serialization:** both press channels — the AVAudioApplication handler (`MuteStateHandler`) and the banner path — process events on the same serialized `AppDelegate.muteStateQueue`, eliminating races like "the inversion read the old state before the handler applied its state". The reentry-guard checks are deliberately kept OUTSIDE the queue: a synchronous echo of our own CoreAudio mute write can re-invoke the handler on the same thread, and `DispatchQueue.sync` is not reentrant. Sync RPC responses arrive on the socket-reader thread (`rpcWorker` → `cmdNotifCenter`), not on the processing queue, so blocking the queue on an RPC call cannot deadlock.
- **Dedup:** audioaccessoryd writes more than one line per press with different texts ("Updating mute action…" + "Show Banner…"). Keying dedup on the event text let both lines through, inverting the mute twice (net effect: zero). Dedup is now purely time-based: any event lines within 250 ms of the last processed one count as a single press.
- **Watchdog:** if the child `log stream` dies it is restarted with 1 s → 2 s → 5 s → 10 s → 20 s → 30 s max pauses; if the stream lived ≥ 60 s the backoff counter resets. The watcher starts in `applicationDidFinishLaunching` BEFORE the Discord credentials check and lives for the whole app lifetime, regardless of Discord state. On app exit (`applicationWillTerminate`) the child process is terminated: SIGINT → wait up to 2 s → SIGKILL as a last resort, then `waitUntilExit()` — no zombies.

### Expected behavior and limitations

- **Latency of ~0.1–0.5 s** from the press to the mute being applied (log streaming + CoreAudio + RPC).
- **The system rejection banner/chime is still shown** — we do not suppress it; suppressing it from a userspace process is impossible, we only handle the consequence of the press.
- **A mute press with NO active call now also inverts the system mic mute** — intentional: the button works as a hardware mute toggle (and when "System-wide Mic Mute" is on and Discord is connected, the state is synced to Discord as well).
- Race window: the press and the inversion are separated by the log delivery delay; two very fast consecutive presses, one routed to the handler and one to the banner, are correctly ordered by the queue, but each press is handled as its own event (order matches the log line order).
- `log stream` depends on the system log daemon; if it restarts, the stream dies and the watchdog restarts it within up to 1 s.
- Log reading uses the default level only, no sudo and no `--debug` (verified by the owner); the process is not sandboxed and `/usr/bin/log` is accessible.
- Theoretical window at app quit: if `log stream` manages to spawn between the stop-flag check and exit, the child may stay alive until the session closes (a microsecond-scale window, only at app quit; the log stream itself dies when the parent session ends or on reboot).

## Known limitations

- **Device-level mute**: `kAudioDevicePropertyMute` mutes the default input device as a whole. The state is applied to whatever device is default *at the moment of the call* (as specified).
- Discord using a mic other than the system default will show its own mute synchronously (RPC) while actually capturing from another device — the hybrid only mutes the system default input.
- If the default mic changes mid-call, the "Discord → system" sync applies the mute to the new default device; AirMute does not observe `kAudioDevicePropertyDefaultInputDevice` changes (no listener).
- Mute presses routed by macOS to the capturing app (Google Meet in Chrome, Zoom, etc.) are handled by the BannerPressWatcher. In-app mute buttons (clicking the Meet/Zoom UI) are still not synced with the system mute — they generate neither an AVAudioApplication event nor an audioaccessoryd log line.
- Discord's own in-call software mute ↔ system mute are synced (`voiceSettingsUpdate` → `SystemMicMuteController`).
- Update checks are disabled permanently in this build; the "Install Update..." menu item could only appear from a stale cached `update_available` flag in UserDefaults — clear it with `defaults delete com.cominatyou.AirMute update_available` if it ever shows up.
- The reentry guard handles synchronous handler re-invocations; a hypothetical asynchronous "echo" invocation would just repeat idempotent operations (the same mute write, the same RPC payload) — harmless.

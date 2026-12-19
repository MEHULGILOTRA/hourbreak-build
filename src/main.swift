import Cocoa
import Carbon
import ServiceManagement

// HourBreak 1.2.1 - one dark minute after an hour of continuous use.
// Press Ctrl+Option+Cmd+B during the dark minute to come back early.
// The hotkey is registered ONLY while the screen is dark, so it never
// clashes with shortcuts in other apps.
//
// 1.2.0 changes:
//  - The app now registers its own login item, so a drag-and-drop install
//    still runs after a restart. Menu: Start at login.
//  - A sleep/lock/display notification that never gets its matching "wake"
//    notification no longer stops the timer forever. Real input after the
//    disruption clears the stale state.
//  - Every start, break and reset is written to a small log, and the menu
//    can copy the recent log for a one-message report.
//  - Menu: Test break now (10 s) proves the dark minute without waiting an hour.
//
// 1.2.1 fixes:
//  - Test break now really lasts 10 s (it ran the full 60 s).
//  - Start at login uses ServiceManagement (SMAppService). The 1.2.0
//    LaunchAgent was loaded with RunAtLoad from inside the running app, which
//    started a second HourBreak; unloading it to turn the option off killed
//    the app; and it was re-added on every launch after being turned off.
//  - A failed hotkey registration is logged; the log keeps one old file
//    (hourbreak.log.1) instead of deleting history.


// Pure timing logic, separate from the Mac UI so it can be tested deterministically.
struct ContinuousSession {
    let useLimit: TimeInterval = 60 * 60
    let idleReset: TimeInterval = 5 * 60
    private(set) var startedAt: TimeInterval?
    private(set) var elapsed: TimeInterval = 0
    private var waitingSince: TimeInterval?
    private var previousInputAt: TimeInterval?
    private var previousSampleAt: TimeInterval?

    var remaining: TimeInterval { max(0, useLimit - elapsed) }

    mutating func reset(now: TimeInterval) {
        startedAt = nil
        elapsed = 0
        waitingSince = now
        previousInputAt = nil
        previousSampleAt = now
    }

    mutating func update(now: TimeInterval, idle: TimeInterval, available: Bool = true) -> Bool {
        guard available, now.isFinite, idle.isFinite, idle >= 0 else {
            reset(now: now)
            return false
        }
        if let previous = previousSampleAt, now < previous || now - previous >= idleReset {
            // A suspended process must not bring an old near-due hour back.
            reset(now: now)
        }
        previousSampleAt = now
        let inputAt = now - idle
        if idle >= idleReset {
            reset(now: now)
            previousInputAt = inputAt
            return false
        }
        if waitingSince == nil {
            // Do not count time from before the app launched.
            waitingSince = now
            if idle <= 1 { startedAt = now }
        }
        if let previous = previousInputAt, inputAt - previous >= idleReset {
            // Also catch a full idle gap if the next sample is after new input.
            startedAt = max(inputAt, waitingSince ?? inputAt)
        }
        previousInputAt = max(previousInputAt ?? inputAt, inputAt)
        if startedAt == nil, inputAt >= (waitingSince ?? now) {
            startedAt = inputAt
        }
        if let start = startedAt {
            elapsed = max(0, now - start)
        } else {
            elapsed = 0
        }
        // If the hour becomes due while away, wait for activity. This gives
        // a real idle break time to reset instead of showing a blackout to nobody.
        return elapsed >= useLimit && idle < 2
    }
}

/// How long the dark minute lasts.
enum BreakLength {
    static let regular = 60
    static let test = 10
    static func seconds(isTest: Bool) -> Int { isTest ? test : regular }
}

/// At launch, register the login item unless the user turned it off from the
/// menu, or it is already registered. Turning it off is remembered.
enum LoginPolicy {
    static func shouldRegisterAtLaunch(userOptedOut: Bool, alreadyEnabled: Bool) -> Bool {
        !userOptedOut && !alreadyEnabled
    }
}

/// A small log next to the other laptop logs. It is how a report like "the
/// break did not happen" becomes answerable: start, tick, break and reset.
enum Log {
    static let fileURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directory = home.appendingPathComponent("laptop-monitor/data", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("hourbreak.log")
    }()

    private static let queue = DispatchQueue(label: "hourbreak.log")

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        queue.async {
            let url = fileURL
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? Int, size > 512_000 {
                // Keep one previous file so the history before a rotation survives.
                let old = url.appendingPathExtension("1")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: url, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8) ?? Data())
                try? handle.close()
            } else {
                try? line.data(using: .utf8)?.write(to: url)
            }
        }
    }

    static func tail(_ lineCount: Int) -> String {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return "no log yet at \(fileURL.path)"
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(lineCount).joined(separator: "\n")
    }
}

enum LoginItemResult {
    case ok
    case failed(String)
}

/// Start at login through ServiceManagement (macOS 13+): a real login item in
/// System Settings > General > Login Items. No launchctl, no second process.
enum LoginItem {
    static let label = "com.pranjul.hourbreak"
    private static let optOutKey = "loginItemTurnedOffByUser"

    /// The 1.2.0 LaunchAgent. Only its file is removed here: unloading it
    /// would kill this process if launchd started it.
    static var legacyPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static var userOptedOut: Bool {
        get { UserDefaults.standard.bool(forKey: optOutKey) }
        set { UserDefaults.standard.set(newValue, forKey: optOutKey) }
    }

    static func removeLegacyAgentFile() -> Bool {
        guard FileManager.default.fileExists(atPath: legacyPlistURL.path) else { return false }
        return (try? FileManager.default.removeItem(at: legacyPlistURL)) != nil
    }

    static func enable() -> LoginItemResult {
        do {
            try SMAppService.mainApp.register()
            userOptedOut = false
            return .ok
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func disable() -> LoginItemResult {
        do {
            try SMAppService.mainApp.unregister()
            userOptedOut = true
            return .ok
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// Sleep, display-sleep and lock notifications arrive in pairs. A missed
/// "wake" half used to latch the timer off for good: the app kept thinking the
/// Mac was away and never fired again. This keeps the state, and lets real
/// input after the disruption clear it.
struct AvailabilityLatch {
    private(set) var reasons: [String: TimeInterval] = [:]

    var isEmpty: Bool { reasons.isEmpty }

    mutating func set(_ reason: String, _ active: Bool, now: TimeInterval) {
        if active {
            if reasons[reason] == nil { reasons[reason] = now }
        } else {
            reasons.removeValue(forKey: reason)
        }
    }

    mutating func clear() { reasons.removeAll() }

    /// Clears stale state once the disruption is older than the grace period
    /// and there is real input again. Returns true when it cleared.
    mutating func expireStale(now: TimeInterval, idle: TimeInterval, grace: TimeInterval = 30) -> Bool {
        guard !reasons.isEmpty else { return false }
        guard let oldest = reasons.values.min() else { return false }
        guard now.isFinite, idle.isFinite, idle >= 0, idle < grace else { return false }
        guard now - oldest > grace else { return false }
        reasons.removeAll()
        return true
    }

    var summary: String {
        reasons.isEmpty ? "none" : reasons.keys.sorted().joined(separator: "+")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    static let version = "1.2.1"

    private var statusItem: NSStatusItem!
    private var nextBreakItem: NSMenuItem!
    private var overlays: [NSWindow] = []
    private var countdownLabels: [NSTextField] = []
    private var hotKeyRef: EventHotKeyRef?
    private var session = ContinuousSession()
    private var activityTimer: Timer?
    private var latch = AvailabilityLatch()
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var countdownTimer: Timer?
    private var dismissWork: DispatchWorkItem?
    private var loginItemMenuItem: NSMenuItem!
    private var lastHeartbeatMinute = -1
    private var breakIsTest = false

    private var breakDuration = BreakLength.regular
    private static let hotKeySignature: OSType = 0x4842524B // 'HBRK'
    // Carbon key codes: ANSI "B" = 0x0B; controlKey (0x1000) | optionKey (0x0800) | cmdKey (0x0100) = 0x1900.
    private static let hotKeyCode: UInt32 = 0x0B
    private static let hotKeyModifiers: UInt32 = 0x1900

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // menu-bar app, no Dock icon
        installHotKeyHandler()
        setupStatusItem()
        observeAvailability()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkActivity()
        }
        RunLoop.main.add(timer, forMode: .common)
        activityTimer = timer
        Log.write("HourBreak \(AppDelegate.version) started (pid \(getpid()), loginItem=\(LoginItem.isEnabled ? "on" : "off"))")
        offerLoginItemOnce()
        checkActivity()
    }

    /// A timer that does not start with the Mac is not a timer. Registers at
    /// launch unless the user turned it off from the menu.
    private func offerLoginItemOnce() {
        if LoginItem.removeLegacyAgentFile() {
            Log.write("removed the 1.2.0 LaunchAgent file; using a login item instead")
        }
        if LoginPolicy.shouldRegisterAtLaunch(userOptedOut: LoginItem.userOptedOut,
                                              alreadyEnabled: LoginItem.isEnabled) {
            switch LoginItem.enable() {
            case .ok:
                Log.write("login item registered (status \(SMAppService.mainApp.status.rawValue))")
            case .failed(let reason):
                Log.write("login item registration failed: \(reason)")
            }
        }
        refreshMenuState()
    }

    // MARK: - Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "\u{25D0}" // circle with left half black

        let menu = NSMenu()
        nextBreakItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        nextBreakItem.isEnabled = false
        menu.addItem(nextBreakItem)
        menu.addItem(.separator())

        let now = NSMenuItem(title: "Take a Break Now", action: #selector(startBreakNow), keyEquivalent: "")
        now.target = self
        menu.addItem(now)

        let test = NSMenuItem(title: "Test break now (10 s)", action: #selector(startTestBreak), keyEquivalent: "t")
        test.target = self
        menu.addItem(test)
        menu.addItem(.separator())

        let copy = NSMenuItem(title: "Copy diagnostics", action: #selector(copyDiagnostics), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)

        loginItemMenuItem = NSMenuItem(title: "Start at login", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItemMenuItem.target = self
        menu.addItem(loginItemMenuItem)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit HourBreak", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
        refreshNextBreakTitle()
        refreshMenuState()
    }

    private func refreshNextBreakTitle() {
        if !overlays.isEmpty {
            nextBreakItem.title = "Break in progress"
        } else if session.startedAt == nil {
            nextBreakItem.title = "Timer reset. Waiting for activity"
        } else {
            let minutes = Int(ceil(session.remaining / 60))
            nextBreakItem.title = "Next break in \(minutes) min of continuous use"
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func refreshMenuState() {
        loginItemMenuItem?.state = LoginItem.isEnabled ? .on : .off
        loginItemMenuItem?.title = LoginItem.needsApproval
            ? "Start at login (approve in System Settings > Login Items)" : "Start at login"
    }

    @objc private func toggleLoginItem() {
        if LoginItem.isEnabled {
            switch LoginItem.disable() {
            case .ok:
                Log.write("login item removed")
            case .failed(let reason):
                Log.write("login item removal failed: \(reason)")
                notify(title: "Could not remove the login item", text: reason)
            }
        } else {
            switch LoginItem.enable() {
            case .ok:
                Log.write("login item registered")
            case .failed(let reason):
                Log.write("login item registration failed: \(reason)")
                notify(title: "Could not add the login item", text: reason)
            }
        }
        refreshMenuState()
    }

    @objc private func copyDiagnostics() {
        var lines: [String] = []
        lines.append("HourBreak \(AppDelegate.version)")
        lines.append("uptime=\(Int(ProcessInfo.processInfo.systemUptime))s")
        lines.append("remaining=\(Int(session.remaining.rounded()))s started=\(session.startedAt.map { String(Int($0)) } ?? "nil")")
        lines.append("idle=\(Int(currentIdle()))s suspended=\(latch.summary) overlay=\(overlays.count)")
        lines.append("loginItem=\(LoginItem.isEnabled ? "on" : "off")")
        lines.append("log=\(Log.fileURL.path)")
        lines.append("")
        lines.append(Log.tail(60))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        notify(title: "Diagnostics copied", text: "Paste them into a message. Nothing leaves the Mac by itself.")
    }

    private func notify(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Continuous-use scheduling

    private func checkActivity() {
        let now = ProcessInfo.processInfo.systemUptime
        let idle = currentIdle()
        if latch.expireStale(now: now, idle: idle) {
            Log.write("stale availability state cleared by real input")
            session.reset(now: now)
        }
        let due = session.update(now: now, idle: idle,
                                 available: latch.isEmpty && overlays.isEmpty)
        if due { beginBreak() }
        refreshNextBreakTitle()
        heartbeat(now: now, idle: idle)
    }

    private func currentIdle() -> TimeInterval {
        let inputTypes: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .leftMouseDragged, .rightMouseDragged, .scrollWheel,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .tabletPointer, .tabletProximity
        ]
        let values = inputTypes.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.filter { $0.isFinite && $0 >= 0 }
        return values.min() ?? .infinity
    }

    private func heartbeat(now: TimeInterval, idle: TimeInterval) {
        let minute = Int(now / 60)
        guard minute != lastHeartbeatMinute else { return }
        lastHeartbeatMinute = minute
        let remaining = Int(session.remaining.rounded())
        Log.write("tick remaining=\(remaining)s idle=\(Int(idle))s suspended=\(latch.summary) overlay=\(overlays.count)")
    }

    private func setUnavailable(_ reason: String, _ unavailable: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let wasEmpty = latch.isEmpty
        latch.set(reason, unavailable, now: now)
        if wasEmpty != latch.isEmpty {
            Log.write("availability \(reason)=\(unavailable ? "off" : "on") suspended=\(latch.summary)")
        }
        session.reset(now: now)
        // Never leave stale black windows over the login/wake screen.
        if unavailable && !overlays.isEmpty { endBreak() }
        refreshNextBreakTitle()
    }

    private func observeAvailability() {
        let center = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "sleep"),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, "display"),
            (NSWorkspace.sessionDidResignActiveNotification,
             NSWorkspace.sessionDidBecomeActiveNotification, "session")
        ]
        for (off, on, reason) in pairs {
            observers.append(center.addObserver(forName: off, object: nil, queue: .main) { [weak self] _ in
                self?.setUnavailable(reason, true)
            })
            observers.append(center.addObserver(forName: on, object: nil, queue: .main) { [weak self] _ in
                self?.setUnavailable(reason, false)
            })
        }
        // Supplemental lock notifications. Sleep and idle checks still work
        // if a macOS release does not send these distributed notifications.
        let distributed = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true),
                               ("com.apple.screenIsUnlocked", false)] {
            distributedObservers.append(distributed.addObserver(
                forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                    self?.setUnavailable("lock", locked)
                })
        }
    }

    @objc private func startBreakNow() {
        breakIsTest = false
        breakDuration = BreakLength.seconds(isTest: false)
        beginBreak()
    }

    @objc private func startTestBreak() {
        breakIsTest = true
        breakDuration = BreakLength.seconds(isTest: true)
        beginBreak()
    }

    // MARK: - Break

    private func beginBreak() {
        guard overlays.isEmpty else { return }
        Log.write("break start (\(breakDuration)s)\(breakIsTest ? " test" : "")")
        showOverlays()
        registerHotKey()
        let work = DispatchWorkItem { [weak self] in self?.endBreak() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(breakDuration), execute: work)
        session.reset(now: ProcessInfo.processInfo.systemUptime)
        refreshNextBreakTitle()
    }

    @objc private func endBreakEarly() {
        endBreak()
    }

    private func endBreak() {
        if !overlays.isEmpty {
            Log.write("break end\(breakIsTest ? " (test)" : "")")
        }
        breakIsTest = false
        breakDuration = BreakLength.regular
        session.reset(now: ProcessInfo.processInfo.systemUptime)
        dismissWork?.cancel()
        dismissWork = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        unregisterHotKey()
        let windows = overlays
        overlays.removeAll()
        countdownLabels.removeAll()
        refreshNextBreakTitle()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.4
            windows.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            windows.forEach { $0.orderOut(nil); $0.close() }
        })
    }

    private func showOverlays() {
        countdownLabels.removeAll()
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame,
                                  styleMask: .borderless,
                                  backing: .buffered,
                                  defer: false)
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let content = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))

            let number = NSTextField(labelWithString: String(breakDuration))
            number.font = NSFont.monospacedDigitSystemFont(ofSize: 120, weight: .ultraLight)
            number.textColor = NSColor.white.withAlphaComponent(0.85)
            number.alignment = .center
            number.translatesAutoresizingMaskIntoConstraints = false

            let hint = NSTextField(labelWithString: "HourBreak: press \u{2303}\u{2325}\u{2318}B to return early")
            hint.font = NSFont.systemFont(ofSize: 16, weight: .light)
            hint.textColor = NSColor.white.withAlphaComponent(0.5)
            hint.alignment = .center
            hint.translatesAutoresizingMaskIntoConstraints = false

            content.addSubview(number)
            content.addSubview(hint)
            NSLayoutConstraint.activate([
                number.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                number.centerYAnchor.constraint(equalTo: content.centerYAnchor),
                hint.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                hint.topAnchor.constraint(equalTo: number.bottomAnchor, constant: 12),
            ])

            window.contentView = content
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                window.animator().alphaValue = 1
            }
            overlays.append(window)
            countdownLabels.append(number)
        }

        var remaining = breakDuration
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            remaining -= 1
            if remaining <= 0 {
                timer.invalidate()
                remaining = 0
            }
            let text = String(remaining)
            self.countdownLabels.forEach { $0.stringValue = text }
        }
    }

    // MARK: - Global hotkey (Carbon), registered only while the screen is dark

    private func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { (_, _, userInfo) -> OSStatus in
            guard let userInfo = userInfo else { return noErr }
            let app = Unmanaged<AppDelegate>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.async { app.endBreakEarly() }
            return noErr
        }, 1, &spec, selfPtr, nil)
    }

    private func registerHotKey() {
        unregisterHotKey()
        let hotKeyID = EventHotKeyID(signature: AppDelegate.hotKeySignature, id: 1)
        let status = RegisterEventHotKey(AppDelegate.hotKeyCode,
                                         AppDelegate.hotKeyModifiers,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &hotKeyRef)
        if status != noErr {
            Log.write("hotkey registration failed (status \(status)); the break ends on its own")
        }
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }
}

func runTimerTests() {
    // Deterministic regression tests. Run the built app with --test.
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }
    func use(_ timer: inout ContinuousSession, from: Int, through: Int) -> Bool {
        var due = false
        for t in from...through { due = timer.update(now: Double(t), idle: 0) }
        return due
    }
    
    var regular = ContinuousSession()
    expect(!use(&regular, from: 1000, through: 4599), "Must not fire before one hour")
    expect(regular.update(now: 4600, idle: 0), "Must fire at 60 continuous minutes")
    
    var idleBreak = ContinuousSession()
    _ = use(&idleBreak, from: 1000, through: 4540) // 59 minutes
    for t in 4541...4840 {
        expect(!idleBreak.update(now: Double(t), idle: Double(t - 4540)), "No blackout while away")
    }
    expect(idleBreak.startedAt == nil, "Five idle minutes must clear the old hour")
    expect(!idleBreak.update(now: 4841, idle: 0), "Return after a real break starts fresh")
    expect(!use(&idleBreak, from: 4842, through: 4901), "Must not fire one minute after return")
    expect(!use(&idleBreak, from: 4902, through: 8440), "Fresh hour must run in full")
    expect(idleBreak.update(now: 8441, idle: 0), "New hour must fire when complete")
    
    var shortPause = ContinuousSession()
    _ = use(&shortPause, from: 1000, through: 2800)
    for t in 2801...2920 { _ = shortPause.update(now: Double(t), idle: Double(t - 2800)) }
    expect(!shortPause.update(now: 2921, idle: 0), "Short pause must not fire early")
    expect(shortPause.startedAt == 1000, "Two-minute pause must not reset")
    expect(use(&shortPause, from: 2922, through: 4600), "Short pauses count in the continuous session")
    
    var locked = ContinuousSession()
    _ = use(&locked, from: 1000, through: 4540)
    expect(!locked.update(now: 4541, idle: 0, available: false), "Lock/sleep must not trigger")
    expect(!locked.update(now: 4550, idle: 0), "Even a short lock starts a fresh hour")
    expect(!use(&locked, from: 4551, through: 4610), "No break one minute after unlock")
    
    var suspended = ContinuousSession()
    _ = use(&suspended, from: 1000, through: 4540)
    expect(!suspended.update(now: 5000, idle: 0), "Suspension gap must discard the old hour")
    expect(suspended.startedAt == 5000, "Suspension resumes with a fresh session")
    
    var blackout = ContinuousSession()
    _ = use(&blackout, from: 1000, through: 4600)
    blackout.reset(now: 4600)
    for t in 4601...4660 { _ = blackout.update(now: Double(t), idle: 0, available: false) }
    expect(!blackout.update(now: 4661, idle: 0), "Blackout must not count toward next hour")
    expect(blackout.startedAt == 4661, "Fresh hour begins after blackout")
    
    var delayedLaunch = ContinuousSession()
    expect(!delayedLaunch.update(now: 1000, idle: 100), "Launch must not count prelaunch use")
    expect(delayedLaunch.startedAt == nil, "Wait for first activity on launch")
    expect(!delayedLaunch.update(now: 1001, idle: 0), "First activity starts new hour")
    expect(delayedLaunch.startedAt == 1001, "First activity timestamp")
    
    var latch = AvailabilityLatch()
    latch.set("sleep", true, now: 1000)
    expect(!latch.isEmpty, "A sleep notification must suspend the timer")
    expect(!latch.expireStale(now: 1005, idle: 1), "A fresh suspension must not be cleared")
    expect(!latch.expireStale(now: 1100, idle: 120), "No input means the Mac is still away")
    expect(latch.expireStale(now: 1100, idle: 1), "Real input after the grace period clears the stale state")
    expect(latch.isEmpty, "Cleared suspension must be empty")
    latch.set("lock", true, now: 2000)
    latch.set("lock", false, now: 2010)
    expect(latch.isEmpty, "The matching wake notification must clear the reason")

    var invalid = ContinuousSession()
    expect(!invalid.update(now: 1000, idle: .infinity), "Invalid idle must fail safely")
    expect(!invalid.update(now: 1001, idle: 0), "Recover safely after invalid idle")

    expect(BreakLength.seconds(isTest: true) == 10, "Test break lasts 10 seconds")
    expect(BreakLength.seconds(isTest: false) == 60, "Real break lasts 60 seconds")

    expect(LoginPolicy.shouldRegisterAtLaunch(userOptedOut: false, alreadyEnabled: false), "First launch registers the login item")
    expect(!LoginPolicy.shouldRegisterAtLaunch(userOptedOut: true, alreadyEnabled: false), "Turned off stays off after relaunch")
    expect(!LoginPolicy.shouldRegisterAtLaunch(userOptedOut: false, alreadyEnabled: true), "Already registered is left alone")
    print("HourBreak timer tests passed (11 scenarios).")
}

if CommandLine.arguments.contains("--test") {
    runTimerTests()
} else if CommandLine.arguments.contains("--unregister-login-item") {
    // Used by uninstall.sh before the app is deleted.
    try? SMAppService.mainApp.unregister()
    print("HourBreak login item removed.")
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // Keep a strong reference while NSApplication holds its weak delegate.
    withExtendedLifetime(delegate) {
        app.run()
    }
}

// Everything that happens when an external display is connected or disconnected.

import Cocoa

// MARK: - Natural scrolling
//
// macOS has one natural-scrolling setting for both trackpad and mouse. Mouse utilities that
// reverse the wheel confuse plugins that read this setting (FabFilter's knobs turn the wrong
// way), so Snap can switch the setting itself: off when docked, on when not.

enum NaturalScrolling {
    private static let key = "com.apple.swipescrolldirection" as CFString
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetDirection = @convention(c) (Int32, Bool) -> Void

    static var isOn: Bool {
        CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) as? Bool ?? true
    }

    static func set(_ on: Bool) {
        guard on != isOn else { return }
        // Private CoreGraphics calls (what System Settings uses), looked up at run time so a
        // future macOS without them just does nothing instead of crashing.
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let connSym = dlsym(everywhere, "_CGSDefaultConnection"),
              let setSym = dlsym(everywhere, "CGSSetSwipeScrollDirection") else { return }
        let connection = unsafeBitCast(connSym, to: DefaultConnection.self)()
        unsafeBitCast(setSym, to: SetDirection.self)(connection, on)

        // Save it too, so it sticks and System Settings shows the right state.
        CFPreferencesSetValue(key, on ? kCFBooleanTrue : kCFBooleanFalse,
                              kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("SwipeScrollDirectionDidChangeNotification"),
            object: nil, userInfo: nil, deliverImmediately: true)
    }
}

// MARK: - Window layout when docking
//
// While an external display is connected, Snap keeps a note of where every window is
// (your halves and quarters). When the display goes away, it makes the windows fill the
// laptop screen (not full-screen mode) and minimizes them to the Dock, so they open
// full-size when clicked. When the display comes back, it brings those windows back and
// puts every window where it was.

final class WindowLayout {
    private let enabledKey = "arrangeWindowsWhenDocking"

    private struct Saved {
        let window: AXUIElement
        let bundleID: String?
        let title: String?
        let frame: CGRect
    }
    private var dockedLayout: [Saved] = []
    /// Windows Snap minimized when undocking, to bring back when docking again.
    private var minimizedByUs: [AXUIElement] = []
    private var timer: Timer?
    /// Goes up with every dock/undock, so leftover delayed steps of the previous one are dropped.
    private var generation = 0
    /// Set while screens are changing or windows are being put back, so half-moved windows
    /// aren't recorded.
    var paused = false

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Note where windows are every few seconds while docked.
    func startRecording() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self = self, self.enabled, !self.paused, dockedApps.isDocked else { return }
            self.record()
        }
        timer.tolerance = 1
        self.timer = timer
        if enabled && dockedLayout.isEmpty { record() }
    }

    func stopRecording() {
        timer?.invalidate()
        timer = nil
    }

    func record() {
        let now = AX.ordinaryWindows().compactMap { window in
            AX.frame(of: window).map {
                Saved(window: window, bundleID: AX.app(of: window)?.bundleIdentifier,
                      title: AX.title(of: window), frame: $0)
            }
        }
        // Keep what we know about windows macOS doesn't list right now (on another Space,
        // minimized, or of an app that's busy) until they're really closed.
        let unlisted = dockedLayout.filter { old in
            !now.contains { CFEqual($0.window, old.window) } && !AX.isGone(old.window)
        }
        dockedLayout = now + unlisted
    }

    /// Display connected: put windows back where they were while docked, then call `done`.
    func restoreDocked(done: @escaping () -> Void) {
        generation += 1
        guard enabled else { return done() }
        // Bring back the windows Snap minimized, then give them a moment to finish animating.
        let toBringBack = minimizedByUs
        minimizedByUs = []
        toBringBack.forEach { AX.setMinimized($0, false) }

        after(toBringBack.isEmpty ? 0 : 0.7) { [self] in
            let targets = dockedTargets()
            targets.forEach { AX.setFrame($0.window, $0.frame) }
            after(0.5) { [self] in
                applyAgain(targets)
                done()
            }
        }
    }

    /// Display disconnected: make every window fill the screen it's on, then minimize it.
    func maximizeAndMinimizeAll() {
        generation += 1
        guard enabled else { return }
        let screens = Screens.current
        let targets = knownWindows().compactMap { window in
            AX.frame(of: window).map { (window: window, frame: screens.areas[screens.index(for: $0)]) }
        }
        targets.forEach { AX.setFrame($0.window, $0.frame) }

        // Many apps resize a moment later, and minimizing first would keep the old size.
        // Wait, set the size again for any window that didn't take it, wait, then minimize.
        after(0.5) { [self] in
            applyAgain(targets)
            after(0.5) { [self] in
                targets.forEach { AX.setMinimized($0.window, true) }
                minimizedByUs = targets.map { $0.window }
            }
        }
    }

    // MARK: Helpers

    /// Runs a step later, unless a new dock/undock has started by then.
    private func after(_ seconds: Double, _ step: @escaping () -> Void) {
        let started = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.generation == started { step() }
        }
    }

    private func applyAgain(_ targets: [(window: AXUIElement, frame: CGRect)]) {
        for t in targets {
            if let now = AX.frame(of: t.window), !Geometry.near(now, t.frame, within: 30) {
                AX.setFrame(t.window, t.frame)
            }
        }
    }

    /// The windows macOS lists, plus recorded ones on other Spaces.
    private func knownWindows() -> [AXUIElement] {
        let listed = AX.ordinaryWindows()
        return listed + dockedLayout.map { $0.window }.filter { window in
            !listed.contains { CFEqual($0, window) } && AX.isOrdinary(window)
        }
    }

    /// Which open window goes where.
    private func dockedTargets() -> [(window: AXUIElement, frame: CGRect)] {
        var unused = dockedLayout
        var targets: [(window: AXUIElement, frame: CGRect)] = []
        func claim(_ window: AXUIElement, where matches: (Saved) -> Bool) -> Bool {
            guard let i = unused.firstIndex(where: matches) else { return false }
            targets.append((window, unused.remove(at: i).frame))
            return true
        }
        // First the windows that are still open, so a reopened window with the same title
        // can't take their place. Then match reopened ones by app and title.
        let reopened = knownWindows().filter { window in
            !claim(window) { CFEqual($0.window, window) }
        }
        for window in reopened {
            guard let title = AX.title(of: window), !title.isEmpty else { continue }
            let bundleID = AX.app(of: window)?.bundleIdentifier
            _ = claim(window) { $0.bundleID == bundleID && $0.title == title }
        }
        // With a different display setup, some places may not exist any more.
        let screens = Screens.current.frames
        return targets.filter { Geometry.screenIndex(containing: $0.frame, screens: screens) != nil }
    }
}

let windowLayout = WindowLayout()

// MARK: - Docked apps
//
// Opens chosen apps (mouse/keyboard tools and the like) when an external display connects,
// and optionally quits them again when the last external display goes away.

final class DockedApps {
    private let appsKey = "dockedApps"
    private let quitKey = "quitDockedAppsWhenUndocked"
    private let scrollKey = "naturalScrollingOffWhenDocked"
    private var pendingCheck: DispatchWorkItem?
    private var earliestCheck = DispatchTime.now()
    private var wasDocked: Bool?

    /// The chosen apps, stored as paths to their .app bundles.
    var apps: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: appsKey) ?? []).map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue.map { $0.path }, forKey: appsKey) }
    }

    var quitWhenUndocked: Bool {
        get { UserDefaults.standard.object(forKey: quitKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: quitKey) }
    }

    /// Natural scrolling off while docked (for a mouse), on while not (for the trackpad).
    var switchNaturalScrolling: Bool {
        get { UserDefaults.standard.bool(forKey: scrollKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: scrollKey)
            if newValue { NaturalScrolling.set(!isDocked) }
        }
    }

    /// Docked = at least one screen that isn't the built-in display.
    var isDocked: Bool {
        NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return false }
            return CGDisplayIsBuiltin(id) == 0
        }
    }

    func start() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCheck()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.scheduleCheck(after: 5)
        }
        scheduleCheck()
    }

    func add(_ urls: [URL]) {
        let own = Bundle.main.bundleURL.standardizedFileURL
        let new = urls.map { $0.standardizedFileURL }.filter { $0 != own && !apps.contains($0) }
        apps += new
        if isDocked { launch(new) }
    }

    func remove(_ url: URL) {
        apps.removeAll { $0 == url }
    }

    func launchAll() { launch(apps) }

    // Screens change several times while a dock connects; act once things have settled.
    // After waking, displays can take a few seconds longer to come back.
    private func scheduleCheck(after seconds: Double = 2) {
        windowLayout.paused = true
        earliestCheck = max(earliestCheck, DispatchTime.now() + seconds)
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: earliestCheck, execute: work)
    }

    private func check() {
        pendingCheck = nil
        // No screens at all means they're asleep or still switching, not that we undocked.
        // Another change follows when they're back.
        guard !NSScreen.screens.isEmpty else { return }
        let docked = isDocked
        let before = wasDocked
        wasDocked = docked

        if docked && before == false {
            // Recording must wait until every window is back, or it would save the wrong places.
            windowLayout.restoreDocked { [weak self] in
                windowLayout.paused = self?.pendingCheck != nil
                windowLayout.startRecording()
            }
        } else if docked {
            windowLayout.paused = false
            windowLayout.startRecording()
        } else {
            windowLayout.stopRecording()
            if before == true { windowLayout.maximizeAndMinimizeAll() }
        }

        guard docked != before else { return }
        if switchNaturalScrolling { NaturalScrolling.set(!docked) }
        if docked {
            launch(apps)
        } else if before == true && quitWhenUndocked {
            // Only after actually undocking, so starting Snap on the laptop alone quits nothing.
            for url in apps { running(url).forEach { $0.terminate() } }
        }
    }

    private func launch(_ urls: [URL]) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        for url in urls where running(url).isEmpty {
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    private func running(_ url: URL) -> [NSRunningApplication] {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }
}

let dockedApps = DockedApps()

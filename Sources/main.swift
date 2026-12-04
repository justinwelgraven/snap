// Snap — Windows 11-style window snapping for macOS, on ⌥⌘ + arrows.
// The exact behaviour of each shortcut is described above the Snapper class.
//
// Needs permission to control other apps' windows:
//   macOS 27.3+: System Settings → Privacy & Security → System & App Protection Override
//   older macOS: System Settings → Privacy & Security → Accessibility

import Cocoa
import Carbon.HIToolbox
import ServiceManagement
import Sparkle
import UniformTypeIdentifiers

enum Action: UInt32 {
    case left = 1, right, up, down                      // ⌥⌘ + arrows: snap
    case moveLeft, moveRight, moveUp, moveDown          // ⌥⌘⇧ + arrows: move to another screen
}

// MARK: - Window handling (Accessibility API)
//
// Mirrors Windows 11's Win + arrow behaviour:
//
//   ⌥⌘←  normal/maximized → left half
//        left half        → right half of the next screen to the left (wrapping round to the
//                           rightmost screen; with one screen, the right half of this one)
//        right half       → back to the size and place it had before snapping
//        top-/bottom-right quarter → top-/bottom-left quarter
//        top-/bottom-left quarter  → top-/bottom-right quarter of the next screen to the left (wrapping)
//   ⌥⌘→  the mirror image of ⌥⌘←
//   ⌥⌘↑  left/right half → top quarter on that side
//        bottom quarter  → half on that side
//        top quarter or normal window → maximized (fills the screen, not full-screen mode)
//        maximized       → maximized on the screen above, if there is one
//
//   ⌥⌘⇧ + arrow  move the window to the next screen in that direction (like Win + Shift + arrow).
//        Snapped/maximized windows keep their position; others keep their relative size and place.
//        Left/right wrap round past the last screen; up/down only move if there is a screen there.
//   ⌥⌘↓  left/right half → bottom quarter on that side
//        top quarter     → half on that side
//        maximized       → back to its size before snapping
//        bottom quarter or normal window → minimized to the Dock

enum Slot: CaseIterable {
    case left, right, topLeft, topRight, bottomLeft, bottomRight, maximized
}

final class Snapper {

    /// Frames windows had before Snap first moved them, so they can be restored.
    private var savedFrames: [(window: AXUIElement, frame: CGRect)] = []

    func perform(_ action: Action) {
        // No AXIsProcessTrusted() check here: on newer macOS a per-app grant
        // may report false even though moving windows in that app works.
        guard let window = focusedWindow(), let current = frame(of: window),
              let screen = screen(containing: current) else {
            NSSound.beep()
            return
        }
        let slot = self.slot(of: current, on: screen)

        switch action {
        case .left:
            switch slot {
            case .right?:       restore(window)
            case .topRight?:    snap(window, to: .topLeft, on: screen, from: slot)
            case .bottomRight?: snap(window, to: .bottomLeft, on: screen, from: slot)
            case .left?:        snap(window, to: .right, on: nextScreen(after: screen, toTheLeft: true), from: slot)
            case .topLeft?:     snap(window, to: .topRight, on: nextScreen(after: screen, toTheLeft: true), from: slot)
            case .bottomLeft?:  snap(window, to: .bottomRight, on: nextScreen(after: screen, toTheLeft: true), from: slot)
            case .maximized?, nil: snap(window, to: .left, on: screen, from: slot)
            }

        case .right:
            switch slot {
            case .left?:        restore(window)
            case .topLeft?:     snap(window, to: .topRight, on: screen, from: slot)
            case .bottomLeft?:  snap(window, to: .bottomRight, on: screen, from: slot)
            case .right?:       snap(window, to: .left, on: nextScreen(after: screen, toTheLeft: false), from: slot)
            case .topRight?:    snap(window, to: .topLeft, on: nextScreen(after: screen, toTheLeft: false), from: slot)
            case .bottomRight?: snap(window, to: .bottomLeft, on: nextScreen(after: screen, toTheLeft: false), from: slot)
            case .maximized?, nil: snap(window, to: .right, on: screen, from: slot)
            }

        case .up:
            switch slot {
            case .left?:        snap(window, to: .topLeft, on: screen, from: slot)
            case .right?:       snap(window, to: .topRight, on: screen, from: slot)
            case .bottomLeft?:  snap(window, to: .left, on: screen, from: slot)
            case .bottomRight?: snap(window, to: .right, on: screen, from: slot)
            case .topLeft?, .topRight?, nil: snap(window, to: .maximized, on: screen, from: slot)
            case .maximized?:
                // Already maximized: move up to the screen above, if there is one.
                if let above = screenAbove(screen) {
                    snap(window, to: .maximized, on: above, from: slot)
                }
            }

        case .down:
            switch slot {
            case .left?:        snap(window, to: .bottomLeft, on: screen, from: slot)
            case .right?:       snap(window, to: .bottomRight, on: screen, from: slot)
            case .topLeft?:     snap(window, to: .left, on: screen, from: slot)
            case .topRight?:    snap(window, to: .right, on: screen, from: slot)
            case .maximized?:   restore(window)
            case .bottomLeft?, .bottomRight?, nil: minimize(window)
            }

        case .moveLeft:  move(window, from: screen, slot: slot, to: nextScreen(after: screen, toTheLeft: true))
        case .moveRight: move(window, from: screen, slot: slot, to: nextScreen(after: screen, toTheLeft: false))
        case .moveUp:    move(window, from: screen, slot: slot, to: screenAbove(screen))
        case .moveDown:  move(window, from: screen, slot: slot, to: screenBelow(screen))
        }
    }

    // MARK: Layout

    private func rect(for slot: Slot, on screen: NSScreen) -> CGRect {
        let a = axRect(of: screen.visibleFrame)   // excludes menu bar + Dock
        let halfW = (a.width / 2).rounded()
        let halfH = (a.height / 2).rounded()
        switch slot {
        case .left:        return CGRect(x: a.minX, y: a.minY, width: halfW, height: a.height)
        case .right:       return CGRect(x: a.minX + halfW, y: a.minY, width: a.width - halfW, height: a.height)
        case .topLeft:     return CGRect(x: a.minX, y: a.minY, width: halfW, height: halfH)
        case .topRight:    return CGRect(x: a.minX + halfW, y: a.minY, width: a.width - halfW, height: halfH)
        case .bottomLeft:  return CGRect(x: a.minX, y: a.minY + halfH, width: halfW, height: a.height - halfH)
        case .bottomRight: return CGRect(x: a.minX + halfW, y: a.minY + halfH, width: a.width - halfW, height: a.height - halfH)
        case .maximized:   return a
        }
    }

    /// Which snap position the window is in now, if any. Some apps (like Terminal) only
    /// resize in steps, so a little slack is allowed.
    private func slot(of frame: CGRect, on screen: NSScreen) -> Slot? {
        let tolerance: CGFloat = 30
        for slot in Slot.allCases {
            let r = rect(for: slot, on: screen)
            if abs(frame.minX - r.minX) <= tolerance, abs(frame.minY - r.minY) <= tolerance,
               abs(frame.maxX - r.maxX) <= tolerance, abs(frame.maxY - r.maxY) <= tolerance {
                return slot
            }
        }
        return nil
    }

    private func snap(_ window: AXUIElement, to slot: Slot, on screen: NSScreen, from current: Slot?) {
        // Moving a free-floating window: remember where it was, for restoring later.
        if current == nil, let f = frame(of: window) {
            forget(window)
            savedFrames.append((window, f))
            if savedFrames.count > 100 { savedFrames.removeFirst() }
        }
        setFrame(window, rect(for: slot, on: screen))
    }

    /// Moves a window to another screen, like Win + Shift + arrow. A snapped or maximized
    /// window keeps its snap position; any other window keeps its relative size and place.
    private func move(_ window: AXUIElement, from screen: NSScreen, slot: Slot?, to target: NSScreen?) {
        guard let target = target, target != screen, let f = frame(of: window) else { return }
        if let slot = slot {
            setFrame(window, rect(for: slot, on: target))
            return
        }
        let a = axRect(of: screen.visibleFrame), b = axRect(of: target.visibleFrame)
        let sx = b.width / a.width, sy = b.height / a.height
        let w = min((f.width * sx).rounded(), b.width)
        let h = min((f.height * sy).rounded(), b.height)
        var x = (b.minX + (f.minX - a.minX) * sx).rounded()
        var y = (b.minY + (f.minY - a.minY) * sy).rounded()
        x = min(max(x, b.minX), b.maxX - w)
        y = min(max(y, b.minY), b.maxY - h)
        setFrame(window, CGRect(x: x, y: y, width: w, height: h))
    }

    private func restore(_ window: AXUIElement) {
        if let i = savedFrames.firstIndex(where: { CFEqual($0.window, window) }) {
            let f = savedFrames[i].frame
            savedFrames.remove(at: i)
            setFrame(window, f)
        } else if let current = frame(of: window), let screen = screen(containing: current) {
            // Never snapped by Snap: fall back to a centred window, two-thirds of the screen.
            let a = axRect(of: screen.visibleFrame)
            let w = (a.width * 2 / 3).rounded(), h = (a.height * 2 / 3).rounded()
            setFrame(window, CGRect(x: a.midX - w / 2, y: a.midY - h / 2, width: w, height: h))
        }
    }

    private func forget(_ window: AXUIElement) {
        savedFrames.removeAll { CFEqual($0.window, window) }
    }

    private func minimize(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: Screens

    /// The next screen in that direction. Past the last screen it wraps around to the
    /// screen at the far other end, like Windows. With one screen, that's the same screen.
    private func nextScreen(after screen: NSScreen, toTheLeft: Bool) -> NSScreen {
        if let next = neighbour(of: screen, toTheLeft: toTheLeft) { return next }
        let byPosition = NSScreen.screens.sorted { axRect(of: $0.frame).minX < axRect(of: $1.frame).minX }
        return (toTheLeft ? byPosition.last : byPosition.first) ?? screen
    }

    /// The nearest screen above this one (for screens stacked vertically).
    private func screenAbove(_ screen: NSScreen) -> NSScreen? {
        let here = axRect(of: screen.frame)
        return NSScreen.screens
            .filter { axRect(of: $0.frame).maxY <= here.minY + 1 }
            .max { axRect(of: $0.frame).maxY < axRect(of: $1.frame).maxY }
    }

    /// The nearest screen below this one (for screens stacked vertically).
    private func screenBelow(_ screen: NSScreen) -> NSScreen? {
        let here = axRect(of: screen.frame)
        return NSScreen.screens
            .filter { axRect(of: $0.frame).minY >= here.maxY - 1 }
            .min { axRect(of: $0.frame).minY < axRect(of: $1.frame).minY }
    }

    /// The nearest screen to the left (or right) of this one.
    private func neighbour(of screen: NSScreen, toTheLeft: Bool) -> NSScreen? {
        let here = axRect(of: screen.frame)
        let candidates = NSScreen.screens.filter { other in
            let r = axRect(of: other.frame)
            return toTheLeft ? r.maxX <= here.minX + 1 : r.minX >= here.maxX - 1
        }
        return toTheLeft
            ? candidates.max { axRect(of: $0.frame).maxX < axRect(of: $1.frame).maxX }
            : candidates.min { axRect(of: $0.frame).minX < axRect(of: $1.frame).minX }
    }

    // Accessibility uses top-left origin; NSScreen uses bottom-left. Convert.
    func axRect(of r: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? r.height
        return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    // The screen that holds most of the window.
    private func screen(containing window: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = -1
        for screen in NSScreen.screens {
            let i = axRect(of: screen.frame).intersection(window)
            let area = i.isNull ? 0 : i.width * i.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        return best ?? NSScreen.main
    }

    // MARK: Accessibility plumbing

    private func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let v = value else { return nil }
        return (v as! AXUIElement)
    }

    func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = posRef, let s = sizeRef else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    func setFrame(_ window: AXUIElement, _ rect: CGRect) {
        var point = rect.origin
        var size = rect.size
        // Size → position → size: avoids windows getting clamped when they move between screens.
        if let s = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        }
        if let p = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        }
        if let s = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        }
    }
}

let snapper = Snapper()

// MARK: - Global hotkeys (Carbon)

var hotKeyRefs: [EventHotKeyRef?] = []

func registerHotKeys() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                             eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
        var id = EventHotKeyID()
        GetEventParameter(event,
                          EventParamName(kEventParamDirectObject),
                          EventParamType(typeEventHotKeyID),
                          nil,
                          MemoryLayout<EventHotKeyID>.size,
                          nil,
                          &id)
        if let action = Action(rawValue: id.id) {
            snapper.perform(action)
        }
        return noErr
    }, 1, &spec, nil, nil)

    let snapKeys = UInt32(cmdKey | optionKey)
    let moveKeys = UInt32(cmdKey | optionKey | shiftKey)
    let keys: [(Int, UInt32, Action)] = [
        (kVK_LeftArrow, snapKeys, .left),
        (kVK_RightArrow, snapKeys, .right),
        (kVK_UpArrow, snapKeys, .up),
        (kVK_DownArrow, snapKeys, .down),
        (kVK_LeftArrow, moveKeys, .moveLeft),
        (kVK_RightArrow, moveKeys, .moveRight),
        (kVK_UpArrow, moveKeys, .moveUp),
        (kVK_DownArrow, moveKeys, .moveDown),
    ]
    for (keyCode, modifiers, action) in keys {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4150), id: action.rawValue) // 'SNAP'
        RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        hotKeyRefs.append(ref)
    }
}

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
// (your halves and quarters). When the display goes away, it maximizes the windows on the
// laptop screen (filling it, not full-screen mode) and minimizes them to the Dock, so they
// open full-size when clicked. When the display comes back, it brings those windows back
// and puts every window where it was.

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
    /// Set while screens are changing, so half-moved windows aren't recorded.
    var paused = false

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Note where windows are every few seconds while docked.
    func startRecording() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self = self, self.enabled, !self.paused, dockedApps.isDocked else { return }
            self.record()
        }
        record()
    }

    func stopRecording() {
        timer?.invalidate()
        timer = nil
    }

    func record() {
        let now = allWindows().compactMap { w -> Saved? in
            guard let f = snapper.frame(of: w.window) else { return nil }
            return Saved(window: w.window, bundleID: w.bundleID, title: title(of: w.window), frame: f)
        }
        if !now.isEmpty { dockedLayout = now }
    }

    /// Display connected: put windows back where they were while docked.
    func restoreDocked() {
        guard enabled else { return }
        // Bring back the windows Snap minimized, then give them a moment to finish animating.
        let toUnminimize = minimizedByUs
        minimizedByUs = []
        for w in toUnminimize {
            AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if toUnminimize.isEmpty {
            putBack()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.putBack() }
        }
    }

    private func putBack() {
        var unused = dockedLayout
        for w in allWindows() {
            let t = title(of: w.window)
            // Same window if it's still open; otherwise a window of the same app with the same title.
            let sameWindow = unused.firstIndex(where: { CFEqual($0.window, w.window) })
            let sameTitle = unused.firstIndex(where: { $0.bundleID == w.bundleID && t != nil && $0.title == t })
            guard let i = sameWindow ?? sameTitle else { continue }
            snapper.setFrame(w.window, unused[i].frame)
            unused.remove(at: i)
        }
    }

    /// Display disconnected: make every window fill the screen it's on, then minimize it.
    func maximizeAndMinimizeAll() {
        guard enabled else { return }
        // 1. Make every window fill its screen.
        var targets: [(window: AXUIElement, frame: CGRect)] = []
        for w in allWindows() {
            guard let f = snapper.frame(of: w.window) else { continue }
            let screen = NSScreen.screens.max(by: { a, b in
                area(snapper.axRect(of: a.frame).intersection(f)) < area(snapper.axRect(of: b.frame).intersection(f))
            }) ?? NSScreen.main
            guard let screen = screen else { continue }
            let target = snapper.axRect(of: screen.visibleFrame)
            snapper.setFrame(w.window, target)
            targets.append((w.window, target))
        }
        // 2. Many apps resize a moment later, and minimizing first would keep the old size.
        //    Wait, set the size again for any window that didn't take it, wait, then minimize.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            for t in targets where !Self.close(snapper.frame(of: t.window), t.frame) {
                snapper.setFrame(t.window, t.frame)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                for t in targets {
                    AXUIElementSetAttributeValue(t.window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                    self?.minimizedByUs.append(t.window)
                }
            }
        }
    }

    private static func close(_ a: CGRect?, _ b: CGRect) -> Bool {
        guard let a = a else { return false }
        return abs(a.minX - b.minX) < 10 && abs(a.minY - b.minY) < 10
            && abs(a.width - b.width) < 30 && abs(a.height - b.height) < 30
    }

    // MARK: Helpers

    private func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    /// Ordinary windows of visible apps: no minimized, full-screen, panel or dialog windows.
    private func allWindows() -> [(window: AXUIElement, bundleID: String?)] {
        var result: [(AXUIElement, String?)] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isHidden && app.processIdentifier != getpid() {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            for w in windows where isOrdinary(w) {
                result.append((w, app.bundleIdentifier))
            }
        }
        return result
    }

    private func isOrdinary(_ w: AXUIElement) -> Bool {
        if (attribute(w, kAXSubroleAttribute) as? String) != (kAXStandardWindowSubrole as String) { return false }
        if (attribute(w, kAXMinimizedAttribute) as? Bool) == true { return false }
        if (attribute(w, "AXFullScreen") as? Bool) == true { return false }
        return true
    }

    private func title(of w: AXUIElement) -> String? {
        attribute(w, kAXTitleAttribute) as? String
    }

    private func attribute(_ w: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(w, name as CFString, &value) == .success ? value : nil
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
            self?.scheduleCheck()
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
    private func scheduleCheck() {
        windowLayout.paused = true
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func check() {
        let docked = isDocked
        windowLayout.paused = false
        if docked && wasDocked == false {
            windowLayout.restoreDocked()
        } else if !docked && wasDocked == true {
            windowLayout.maximizeAndMinimizeAll()
        }
        if docked { windowLayout.startRecording() } else { windowLayout.stopRecording() }
        if switchNaturalScrolling && docked != wasDocked {
            NaturalScrolling.set(!docked)
        }
        if docked && wasDocked != true {
            launch(apps)
        } else if !docked && wasDocked == true && quitWhenUndocked {
            // Only after actually undocking, so starting Snap on the laptop alone quits nothing.
            for url in apps { running(url).forEach { $0.terminate() } }
        }
        wasDocked = docked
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

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem?
    var loginItem: NSMenuItem?
    let dockedMenu = NSMenu()

    // Checks GitHub for new versions in the background (see SUFeedURL in Info.plist).
    let updater = SPUStandardUpdaterController(startingUpdater: true,
                                               updaterDelegate: nil,
                                               userDriverDelegate: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = menuBarIcon()

        let menu = NSMenu()
        menu.delegate = self

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        menu.addItem(NSMenuItem(title: "Snap \(version) — ⌥⌘ + arrows", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())

        let updates = NSMenuItem(title: "Check for Updates…",
                                 action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                                 keyEquivalent: "")
        updates.target = updater
        menu.addItem(updates)

        let docked = NSMenuItem(title: "Docked Apps", action: nil, keyEquivalent: "")
        docked.submenu = dockedMenu
        menu.addItem(docked)

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Snap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        item.menu = menu
        statusItem = item

        registerHotKeys()
        dockedApps.start()
    }

    // Same shape as the app icon: a left half and two right quarters.
    // A template image, so macOS tints it for light/dark menu bars.
    func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let gap: CGFloat = 1.5, r: CGFloat = 1.5
            let x0: CGFloat = 2, y0: CGFloat = 2.5, x1: CGFloat = 16, y1: CGFloat = 15.5
            let mx = (x0 + x1) / 2, my = (y0 + y1) / 2

            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: x0, y: y0, width: mx - gap / 2 - x0, height: y1 - y0),
                         xRadius: r, yRadius: r).fill()
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: NSRect(x: mx + gap / 2, y: y0, width: x1 - mx - gap / 2, height: my - gap / 2 - y0),
                         xRadius: r, yRadius: r).fill()
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: mx + gap / 2, y: my + gap / 2, width: x1 - mx - gap / 2, height: y1 - my - gap / 2),
                         xRadius: r, yRadius: r).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Snap"
        return image
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        rebuildDockedMenu()
    }

    // MARK: Docked Apps submenu

    func rebuildDockedMenu() {
        dockedMenu.removeAllItems()
        dockedMenu.addItem(NSMenuItem(title: "Open when an external display connects:", action: nil, keyEquivalent: ""))

        let apps = dockedApps.apps
        if apps.isEmpty {
            dockedMenu.addItem(NSMenuItem(title: "No apps yet", action: nil, keyEquivalent: ""))
        }
        for url in apps {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon

            let remove = NSMenuItem(title: "Remove", action: #selector(removeDockedApp(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = url
            item.submenu = NSMenu()
            item.submenu?.addItem(remove)
            dockedMenu.addItem(item)
        }

        dockedMenu.addItem(.separator())
        let add = NSMenuItem(title: "Add App…", action: #selector(addDockedApp), keyEquivalent: "")
        add.target = self
        dockedMenu.addItem(add)

        let openNow = NSMenuItem(title: "Open Them Now", action: #selector(openDockedAppsNow), keyEquivalent: "")
        openNow.target = self
        dockedMenu.addItem(openNow)

        let quit = NSMenuItem(title: "Quit Them When Undocked", action: #selector(toggleQuitWhenUndocked), keyEquivalent: "")
        quit.target = self
        quit.state = dockedApps.quitWhenUndocked ? .on : .off
        dockedMenu.addItem(quit)

        dockedMenu.addItem(.separator())
        let arrange = NSMenuItem(title: "Arrange Windows When Docking", action: #selector(toggleArrangeWindows), keyEquivalent: "")
        arrange.target = self
        arrange.state = windowLayout.enabled ? .on : .off
        dockedMenu.addItem(arrange)

        let scroll = NSMenuItem(title: "Natural Scrolling Off When Docked", action: #selector(toggleNaturalScrolling), keyEquivalent: "")
        scroll.target = self
        scroll.state = dockedApps.switchNaturalScrolling ? .on : .off
        dockedMenu.addItem(scroll)
    }

    @objc func toggleArrangeWindows() {
        windowLayout.enabled.toggle()
        if windowLayout.enabled && dockedApps.isDocked { windowLayout.record() }
    }

    @objc func toggleNaturalScrolling() {
        dockedApps.switchNaturalScrolling.toggle()
    }

    @objc func addDockedApp() {
        let panel = NSOpenPanel()
        panel.title = "Choose apps to open when docked"
        panel.prompt = "Add"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)   // menu bar apps need this to show the panel in front
        if panel.runModal() == .OK {
            dockedApps.add(panel.urls)
        }
    }

    @objc func removeDockedApp(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            dockedApps.remove(url)
        }
    }

    @objc func openDockedAppsNow() {
        dockedApps.launchAll()
    }

    @objc func toggleQuitWhenUndocked() {
        dockedApps.quitWhenUndocked.toggle()
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()

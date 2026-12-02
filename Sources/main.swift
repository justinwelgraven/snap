// Snap — a tiny window snapper for macOS.
//
//   ⌥⌘←  left half (full height)        ⌥⌘→  right half (full height)
//   ⌥⌘↑  top quarter on the side the window is on
//   ⌥⌘↓  bottom quarter on the side the window is on
//
// Needs permission to control other apps' windows:
//   macOS 27.3+: System Settings → Privacy & Security → System & App Protection Override
//   older macOS: System Settings → Privacy & Security → Accessibility

import Cocoa
import Carbon.HIToolbox
import ServiceManagement
import Sparkle

enum Action: UInt32 {
    case left = 1, right, up, down
}

// MARK: - Window handling (Accessibility API)

final class Snapper {

    func perform(_ action: Action) {
        // No AXIsProcessTrusted() check here: on newer macOS a per-app grant
        // may report false even though moving windows in that app works.
        guard let window = focusedWindow(), let current = frame(of: window) else {
            NSSound.beep()
            return
        }
        guard let screen = screen(containing: current) else { return }
        let area = axRect(of: screen.visibleFrame)   // excludes menu bar + Dock

        let halfW = (area.width / 2).rounded()
        let halfH = (area.height / 2).rounded()

        // Which side is the window on right now? Decided by its centre.
        let onLeft = current.midX <= area.midX
        let x = onLeft ? area.minX : area.minX + halfW
        let w = onLeft ? halfW : area.width - halfW

        let target: CGRect
        switch action {
        case .left:
            target = CGRect(x: area.minX, y: area.minY, width: halfW, height: area.height)
        case .right:
            target = CGRect(x: area.minX + halfW, y: area.minY, width: area.width - halfW, height: area.height)
        case .up:
            target = CGRect(x: x, y: area.minY, width: w, height: halfH)
        case .down:
            target = CGRect(x: x, y: area.minY + halfH, width: w, height: area.height - halfH)
        }
        setFrame(window, target)
    }

    private func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let v = value else { return nil }
        return (v as! AXUIElement)
    }

    private func frame(of window: AXUIElement) -> CGRect? {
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

    private func setFrame(_ window: AXUIElement, _ rect: CGRect) {
        var point = rect.origin
        var size = rect.size
        // Size → position → size: avoids windows getting clamped when they move.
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

    // Accessibility uses top-left origin; NSScreen uses bottom-left. Convert.
    private func axRect(of r: NSRect) -> CGRect {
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

    let modifiers = UInt32(cmdKey | optionKey)
    let keys: [(Int, Action)] = [
        (kVK_LeftArrow, .left),
        (kVK_RightArrow, .right),
        (kVK_UpArrow, .up),
        (kVK_DownArrow, .down),
    ]
    for (keyCode, action) in keys {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x534E_4150), id: action.rawValue) // 'SNAP'
        RegisterEventHotKey(UInt32(keyCode), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        hotKeyRefs.append(ref)
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem?
    var loginItem: NSMenuItem?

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

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)
        loginItem = login

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Snap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        item.menu = menu
        statusItem = item

        registerHotKeys()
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

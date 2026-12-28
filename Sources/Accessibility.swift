// Reading and changing other apps' windows through the Accessibility API.

import Cocoa

enum AX {

    /// By default a call to a hung app blocks for 6 seconds, and Snap with it. Give up sooner.
    static func limitWaiting() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let p = attribute(window, kAXPositionAttribute),
              let s = attribute(window, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func setFrame(_ window: AXUIElement, _ rect: CGRect) {
        var point = rect.origin
        var size = rect.size
        guard let p = AXValueCreate(.cgPoint, &point), let s = AXValueCreate(.cgSize, &size) else { return }
        // Size → position → size: avoids windows getting clamped when they move between screens.
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
    }

    static func setMinimized(_ window: AXUIElement, _ minimized: Bool) {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString,
                                     minimized ? kCFBooleanTrue : kCFBooleanFalse)
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        attribute(window, kAXMinimizedAttribute) as? Bool == true
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        attribute(window, "AXFullScreen") as? Bool == true
    }

    static func title(of window: AXUIElement) -> String? {
        attribute(window, kAXTitleAttribute) as? String
    }

    static func app(of window: AXUIElement) -> NSRunningApplication? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// Whether a window was closed or its app quit. An app that is merely slow doesn't count.
    static func isGone(_ window: AXUIElement) -> Bool {
        guard app(of: window) != nil else { return true }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &value) == .invalidUIElement
    }

    /// A normal window of a visible app: not minimized, full-screen, a panel or a dialog.
    static func isOrdinary(_ window: AXUIElement) -> Bool {
        attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole as String
            && !isMinimized(window) && !isFullScreen(window)
            && app(of: window)?.isHidden == false
    }

    /// All ordinary windows. macOS only lists the ones on the current Space.
    static func ordinaryWindows() -> [AXUIElement] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != getpid() }
            .flatMap { app -> [AXUIElement] in
                let element = AXUIElementCreateApplication(app.processIdentifier)
                return attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
            }
            .filter(isOrdinary)
    }
}

/// The screens, in the Accessibility API's top-left coordinates (NSScreen counts from the bottom).
struct Screens {
    /// Whole screens, and the parts not taken by the menu bar and Dock.
    let frames: [CGRect]
    let areas: [CGRect]

    static var current: Screens {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        func flip(_ r: NSRect) -> CGRect {
            CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }
        return Screens(frames: screens.map { flip($0.frame) }, areas: screens.map { flip($0.visibleFrame) })
    }

    /// The screen holding most of a window; the main one if it's off every screen.
    func index(for window: CGRect) -> Int {
        Geometry.screenIndex(containing: window, screens: frames) ?? 0
    }
}

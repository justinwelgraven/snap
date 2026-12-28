// Moves real TextEdit windows around and checks where they end up. Made for GitHub's Macs:
// it snaps, minimizes and closes windows, so don't run it on a Mac you're working on.

import Cocoa

var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    if !ok { failures += 1; print("::error::window test failed: \(what) \(detail)") }
    print((ok ? "ok    " : "FAIL  ") + what + " " + detail)
}
func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

@main struct WindowTests {
    @MainActor static func main() {
        guard AXIsProcessTrusted() else {
            print("::warning::Window tests skipped: no Accessibility permission here")
            return
        }
        _ = NSApplication.shared
        AX.limitWaiting()
        let files = ["one", "two"].map { FileManager.default.temporaryDirectory.appendingPathComponent("snap-\($0).txt") }
        for f in files { try? "x".write(to: f, atomically: true, encoding: .utf8) }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(files, withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: config)
        wait(6)

        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else {
            return check(false, "TextEdit opens")
        }
        func windows() -> [AXUIElement] {
            (AX.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement] ?? [])
        }
        guard windows().count == 2, NSWorkspace.shared.frontmostApplication == app else {
            check(false, "two TextEdit windows in front", "\(windows().count), front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
            exit(1)
        }
        let a = AX.attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute) as! AXUIElement
        let b = windows().first { !CFEqual($0, a) }!
        let area = Screens.current.areas[0]

        func expect(_ window: AXUIElement, _ target: CGRect, _ what: String) {
            let f = AX.frame(of: window) ?? .null
            check(Geometry.near(f, target, within: 30), what, "\(f) wanted \(target)")
        }
        func press(_ action: Action, _ slot: Slot, _ what: String) {
            snapper.perform(action); wait(1)
            expect(a, Geometry.rect(for: slot, in: area), what)
        }

        let free = CGRect(x: 140, y: 130, width: 520, height: 360)
        AX.setFrame(a, free); wait(0.5)
        press(.left, .left, "left half")
        press(.up, .topLeft, "top left quarter")
        press(.right, .topRight, "top right quarter")
        press(.down, .right, "right half")
        press(.right, .left, "one screen: wraps to left half")
        snapper.perform(.right); wait(1)
        expect(a, free, "opposite arrow restores")
        press(.up, .maximized, "maximized")
        snapper.perform(.down); wait(1)
        expect(a, free, "down from maximized restores")

        // Undock and dock again.
        let left = Geometry.rect(for: .left, in: area), right = Geometry.rect(for: .right, in: area)
        AX.setFrame(a, left); AX.setFrame(b, right); wait(1)
        windowLayout.record()
        windowLayout.maximizeAndMinimizeAll(); wait(3)
        check(AX.isMinimized(a) && AX.isMinimized(b), "undock minimizes")
        expect(a, area, "undock fills the screen (a)")
        expect(b, area, "undock fills the screen (b)")
        var finished = false
        windowLayout.restoreDocked { finished = true }; wait(4)
        check(finished, "dock finishes")
        check(!AX.isMinimized(a) && !AX.isMinimized(b), "dock brings windows back")
        expect(a, left, "dock puts a back")
        expect(b, right, "dock puts b back")

        app.forceTerminate()
        exit(failures == 0 ? 0 : 1)
    }
}

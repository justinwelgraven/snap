// Mirrors Windows 11's Win + arrow behaviour:
//
//   ⌥⌘←  normal/maximized → left half
//        left half        → right half of the next screen to the left (wrapping round;
//                           with one screen, the right half of this one)
//        right half       → back to the size it had before snapping
//        top-/bottom-right quarter → top-/bottom-left quarter
//        top-/bottom-left quarter  → top-/bottom-right quarter of the next screen to the left (wrapping)
//   ⌥⌘→  the mirror image of ⌥⌘←
//   ⌥⌘↑  left/right half → top quarter on that side
//        bottom quarter  → half on that side
//        top quarter or normal window → maximized (fills the screen, not full-screen mode)
//        maximized       → maximized on the screen above, if there is one
//   ⌥⌘↓  left/right half → bottom quarter on that side
//        top quarter     → half on that side
//        maximized       → back to its size before snapping
//        bottom quarter or normal window → minimized to the Dock
//
//   ⌥⌘⇧ + arrow  move the window to the next screen in that direction (like Win + Shift + arrow).
//        Snapped/maximized windows keep their position; others keep their relative size and place.
//        Left/right wrap round past the last screen; up/down only move if there is a screen there.

import Cocoa

enum Action: UInt32 {
    case left = 1, right, up, down                      // ⌥⌘ + arrows: snap
    case moveLeft, moveRight, moveUp, moveDown          // ⌥⌘⇧ + arrows: move to another screen
}

final class Snapper {

    /// Frames windows had before Snap first moved them, so they can be restored.
    private var savedFrames: [(window: AXUIElement, frame: CGRect)] = []

    /// Where Snap last put a window. Needed because a window that can't get as small as a half
    /// or quarter doesn't look snapped from its size alone.
    private struct Placement {
        let id: Int
        let window: AXUIElement
        let slot: Slot
        let screen: CGRect
        /// The frame the window really ended up with; nil while it's still resizing.
        var actual: CGRect?
    }
    private var placements: [Placement] = []
    private var lastPlacementID = 0

    /// True if macOS refused the last attempt because Snap lacks permission.
    private(set) var permissionDenied = false

    func perform(_ action: Action) {
        // No AXIsProcessTrusted() check here: on newer macOS a per-app grant
        // may report false even though moving windows in that app works.
        guard let window = focusedWindow(), !AX.isFullScreen(window),
              let frame = AX.frame(of: window) else {
            NSSound.beep()
            return
        }
        let screens = Screens.current
        guard !screens.frames.isEmpty else { return }
        let (slot, screen) = locate(window, frame: frame, screens: screens)

        func snap(_ target: Slot, on index: Int? = nil) {
            if slot == nil { remember(window, frame) }
            place(window, target, on: index ?? screen, screens: screens)
        }
        func restore() { self.restore(window, on: screen, screens: screens) }
        func move(to target: Int?) {
            guard let target = target, target != screen else { return }
            if let slot = slot {
                place(window, slot, on: target, screens: screens)
            } else {
                AX.setFrame(window, Geometry.rescale(frame, from: screens.areas[screen], to: screens.areas[target]))
            }
        }
        var leftScreen: Int { Geometry.horizontalNeighbour(of: screen, screens: screens.frames, toTheLeft: true) }
        var rightScreen: Int { Geometry.horizontalNeighbour(of: screen, screens: screens.frames, toTheLeft: false) }
        var screenAbove: Int? { Geometry.verticalNeighbour(of: screen, screens: screens.frames, above: true) }
        var screenBelow: Int? { Geometry.verticalNeighbour(of: screen, screens: screens.frames, above: false) }

        switch action {
        case .left:
            switch slot {
            case .right?:          restore()
            case .topRight?:       snap(.topLeft)
            case .bottomRight?:    snap(.bottomLeft)
            case .left?:           snap(.right, on: leftScreen)
            case .topLeft?:        snap(.topRight, on: leftScreen)
            case .bottomLeft?:     snap(.bottomRight, on: leftScreen)
            case .maximized?, nil: snap(.left)
            }

        case .right:
            switch slot {
            case .left?:           restore()
            case .topLeft?:        snap(.topRight)
            case .bottomLeft?:     snap(.bottomRight)
            case .right?:          snap(.left, on: rightScreen)
            case .topRight?:       snap(.topLeft, on: rightScreen)
            case .bottomRight?:    snap(.bottomLeft, on: rightScreen)
            case .maximized?, nil: snap(.right)
            }

        case .up:
            switch slot {
            case .left?:           snap(.topLeft)
            case .right?:          snap(.topRight)
            case .bottomLeft?:     snap(.left)
            case .bottomRight?:    snap(.right)
            case .topLeft?, .topRight?, nil: snap(.maximized)
            case .maximized?:      move(to: screenAbove)
            }

        case .down:
            switch slot {
            case .left?:           snap(.bottomLeft)
            case .right?:          snap(.bottomRight)
            case .topLeft?:        snap(.left)
            case .topRight?:       snap(.right)
            case .maximized?:      restore()
            case .bottomLeft?, .bottomRight?, nil: AX.setMinimized(window, true)
            }

        case .moveLeft:  move(to: leftScreen)
        case .moveRight: move(to: rightScreen)
        case .moveUp:    move(to: screenAbove)
        case .moveDown:  move(to: screenBelow)
        }
    }

    // MARK: Placing windows

    /// Which snap position a window is in (if any), and on which screen.
    private func locate(_ window: AXUIElement, frame: CGRect, screens: Screens) -> (Slot?, Int) {
        if let p = placements.first(where: { CFEqual($0.window, window) }),
           let screen = screens.frames.firstIndex(of: p.screen),
           p.actual.map({ Geometry.near($0, frame, within: 10) }) ?? true {
            return (p.slot, screen)
        }
        let screen = screens.index(for: frame)
        return (Geometry.slot(of: frame, in: screens.areas[screen]), screen)
    }

    private func place(_ window: AXUIElement, _ slot: Slot, on screen: Int, screens: Screens) {
        let area = screens.areas[screen]
        let target = Geometry.rect(for: slot, in: area)

        lastPlacementID += 1
        let id = lastPlacementID
        placements.removeAll { CFEqual($0.window, window) }
        placements.append(Placement(id: id, window: window, slot: slot, screen: screens.frames[screen], actual: nil))
        if placements.count > 100 { placements.removeFirst() }

        AX.setFrame(window, target)
        settle(id, target: target, area: area, retry: true)
    }

    /// Checks a moment later how the window ended up, as apps can take a while to resize.
    private func settle(_ id: Int, target: CGRect, area: CGRect, retry: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            // Skipped if the window has been snapped again or restored in the meantime.
            guard let self = self, let i = self.placements.firstIndex(where: { $0.id == id }),
                  let frame = AX.frame(of: self.placements[i].window) else { return }
            let window = self.placements[i].window

            if Geometry.near(frame, target, within: 30) {
                self.placements[i].actual = frame
            } else if retry {
                AX.setFrame(window, target)
                self.settle(id, target: target, area: area, retry: false)
            } else {
                // The window can't get this small: keep it from sticking out of the screen.
                let inside = Geometry.pullInside(frame, of: area)
                if inside != frame { AX.setFrame(window, inside) }
                self.placements[i].actual = inside
            }
        }
    }

    private func remember(_ window: AXUIElement, _ frame: CGRect) {
        savedFrames.removeAll { CFEqual($0.window, window) }
        savedFrames.append((window, frame))
        if savedFrames.count > 100 { savedFrames.removeFirst() }
    }

    /// Back to the size before snapping, on the screen the window is on now.
    private func restore(_ window: AXUIElement, on screen: Int, screens: Screens) {
        placements.removeAll { CFEqual($0.window, window) }
        let area = screens.areas[screen]

        var target: CGRect?
        if let i = savedFrames.firstIndex(where: { CFEqual($0.window, window) }) {
            let saved = savedFrames.remove(at: i).frame
            if let origin = Geometry.screenIndex(containing: saved, screens: screens.frames) {
                target = origin == screen ? saved : Geometry.rescale(saved, from: screens.areas[origin], to: area)
            }
        }
        // Never snapped by Snap, or its old screen is gone: centred, two-thirds of the screen.
        AX.setFrame(window, target ?? area.insetBy(dx: area.width / 6, dy: area.height / 6).integral)
    }

    private func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value)
        permissionDenied = result == .apiDisabled
        guard result == .success, let window = value else { return nil }
        return (window as! AXUIElement)
    }
}

let snapper = Snapper()

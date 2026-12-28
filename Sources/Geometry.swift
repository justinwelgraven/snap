// The arithmetic behind snapping, with no system calls, so it can be tested on its own
// (see Tests/GeometryTests.swift). All rectangles use a top-left origin, like the Accessibility API.

import CoreGraphics

enum Slot: CaseIterable {
    case left, right, topLeft, topRight, bottomLeft, bottomRight, maximized
}

enum Geometry {

    /// Where a snapped window goes within a screen's usable area.
    static func rect(for slot: Slot, in a: CGRect) -> CGRect {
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

    /// The snap position a frame is in, if any. Some apps (like Terminal) only resize in
    /// steps, so a little slack is allowed.
    static func slot(of frame: CGRect, in area: CGRect) -> Slot? {
        Slot.allCases.first { near(frame, rect(for: $0, in: area), within: 30) }
    }

    /// Whether all four edges of two rectangles are close together.
    static func near(_ a: CGRect, _ b: CGRect, within tolerance: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
    }

    /// The screen holding most of a window, or nil if the window isn't on any screen.
    static func screenIndex(containing window: CGRect, screens: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (i, screen) in screens.enumerated() {
            let overlap = screen.intersection(window)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (i, area) }
        }
        return best?.index
    }

    /// The screen that ← or → leads to.
    ///  1. the nearest screen that is entirely on that side
    ///  2. else the nearest one whose centre is on that side (screens stacked, but offset)
    ///  3. else wrap round to the one furthest the other way
    /// With one screen, that's the same screen.
    static func horizontalNeighbour(of i: Int, screens: [CGRect], toTheLeft: Bool) -> Int {
        let here = screens[i]
        let others = screens.indices.filter { $0 != i }
        let beside = others.filter {
            toTheLeft ? screens[$0].maxX <= here.minX + 1 : screens[$0].minX >= here.maxX - 1
        }
        let towards = others.filter {
            toTheLeft ? screens[$0].midX < here.midX : screens[$0].midX > here.midX
        }
        func distance(_ j: Int) -> CGFloat { abs(screens[j].midX - here.midX) }
        func isCloser(_ j: Int, _ k: Int) -> Bool { distance(j) < distance(k) }
        return beside.min(by: isCloser) ?? towards.min(by: isCloser) ?? others.max(by: isCloser) ?? i
    }

    /// The nearest screen above or below, if there is one.
    static func verticalNeighbour(of i: Int, screens: [CGRect], above: Bool) -> Int? {
        let here = screens[i]
        func distance(_ j: Int) -> CGFloat { abs(screens[j].midY - here.midY) }
        let candidates = screens.indices.filter { (j: Int) -> Bool in
            j != i && (above ? screens[j].maxY <= here.minY + 1 : screens[j].minY >= here.maxY - 1)
        }
        return candidates.min(by: { distance($0) < distance($1) })
    }

    /// Keeps a window's relative size and place when it goes from one screen area to another.
    static func rescale(_ f: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let sx = b.width / a.width, sy = b.height / a.height
        return pullInside(CGRect(x: (b.minX + (f.minX - a.minX) * sx).rounded(),
                                 y: (b.minY + (f.minY - a.minY) * sy).rounded(),
                                 width: min((f.width * sx).rounded(), b.width),
                                 height: min((f.height * sy).rounded(), b.height)), of: b)
    }

    /// Moves a window that sticks out of an area back in. If it doesn't fit, it keeps its size
    /// and lines up with the top left.
    static func pullInside(_ f: CGRect, of a: CGRect) -> CGRect {
        CGRect(x: max(a.minX, min(f.minX, a.maxX - f.width)),
               y: max(a.minY, min(f.minY, a.maxY - f.height)),
               width: f.width, height: f.height)
    }
}

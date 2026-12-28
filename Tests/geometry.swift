// Checks the arithmetic. Run with scripts/test.sh.

import CoreGraphics
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1 }
    print((ok ? "ok    " : "FAIL  ") + what)
}

@main struct GeometryTests {
    static func main() {
        let area = CGRect(x: 0, y: 25, width: 1511, height: 901)   // odd sizes on purpose
        for slot in Slot.allCases {
            check(Geometry.slot(of: Geometry.rect(for: slot, in: area), in: area) == slot, "recognises \(slot)")
        }
        let l = Geometry.rect(for: .left, in: area), r = Geometry.rect(for: .right, in: area)
        check(l.maxX == r.minX && r.maxX == area.maxX, "halves meet with no gap")
        check(Geometry.slot(of: CGRect(x: 200, y: 200, width: 600, height: 400), in: area) == nil, "free window isn't snapped")

        func h(_ i: Int, _ s: [CGRect], left: Bool) -> Int {
            Geometry.horizontalNeighbour(of: i, screens: s, toTheLeft: left)
        }
        let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
        check(h(0, [laptop], left: true) == 0, "one screen stays put")

        let beside = [laptop, CGRect(x: 1512, y: 0, width: 2560, height: 1440)]
        check(h(0, beside, left: false) == 1 && h(1, beside, left: true) == 0, "side by side: direct")
        check(h(0, beside, left: true) == 1 && h(1, beside, left: false) == 0, "side by side: wraps")

        let stacked = [laptop, CGRect(x: -300, y: -1440, width: 2560, height: 1440)]
        for left in [true, false] {
            check(h(0, stacked, left: left) == 1 && h(1, stacked, left: left) == 0, "stacked, off-centre: \(left ? "left" : "right") reaches the other")
        }
        check(Geometry.verticalNeighbour(of: 0, screens: stacked, above: true) == 1, "stacked: up")
        check(Geometry.verticalNeighbour(of: 0, screens: stacked, above: false) == nil, "stacked: nothing below")

        let three = [laptop, CGRect(x: -1200, y: -1440, width: 1956, height: 1440), CGRect(x: 756, y: -1440, width: 1956, height: 1440)]
        check(h(2, three, left: true) == 1 && h(1, three, left: false) == 2, "two above a laptop: beside wins")
        check(h(1, three, left: true) == 2, "two above a laptop: wraps to the far one")

        let big = CGRect(x: 1512, y: 0, width: 3024, height: 1802)
        check(Geometry.near(Geometry.rescale(l, from: area, to: big), Geometry.rect(for: .left, in: big), within: 2), "rescale keeps proportions")
        check(Geometry.pullInside(CGRect(x: 1000, y: 600, width: 900, height: 700), of: area) == CGRect(x: 611, y: 226, width: 900, height: 700), "pulls a window back in")
        check(Geometry.screenIndex(containing: CGRect(x: 9000, y: 0, width: 10, height: 10), screens: beside) == nil, "off every screen")

        exit(failures == 0 ? 0 : 1)
    }
}

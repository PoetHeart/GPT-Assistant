import AppKit

// Unit tests for Z-order window occlusion clipping, ledge snapping, and swept collision.
let area = NSRect(x: 0, y: 60, width: 1440, height: 860)
let ownPID: pid_t = 99999

// Front window covers x=400..800 at y=300..750; back window has top edge at y=600 across x=200..1000.
let front = WindowCandidate(windowID: 1, ownerPID: 100, ownerName: "FrontEditor", frame: NSRect(x: 400, y: 300, width: 400, height: 450))
let back = WindowCandidate(windowID: 2, ownerPID: 101, ownerName: "BackBrowser", frame: NSRect(x: 200, y: 100, width: 800, height: 500))
let selfWin = WindowCandidate(windowID: 3, ownerPID: ownPID, ownerName: "小龙娘", frame: NSRect(x: 220, y: 580, width: 164, height: 192))

let ledges = DesktopGeometry.visibleLedges(
    from: [selfWin, front, back],
    ownPID: ownPID,
    within: area,
    headroomRequired: 148,
    minSpanWidth: 52
)

precondition(ledges.count == 2, "Expected 2 visible ledges, got \(ledges.count)")
precondition(ledges[0].windowID == 1 && ledges[0].y == 750)
precondition(ledges[1].windowID == 2 && ledges[1].y == 600)
// Back window (x=220..980 after 20pt corner inset) should be split into [220...400] and [800...980] by front window!
precondition(ledges[1].visibleSpans.count == 2, "Expected occluded back ledge to split into 2 spans")
precondition(ledges[1].visibleSpans[0] == 220...400 && ledges[1].visibleSpans[1] == 800...980)

// Covered midpoint x=600 at y=600 must NOT snap to occluded back window!
precondition(DesktopGeometry.snapLedge(centerX: 600, seatY: 605, tolerance: 24, ledges: ledges) == nil)
// Exposed left span x=300 at y=605 MUST snap to back window!
precondition(DesktopGeometry.snapLedge(centerX: 300, seatY: 605, tolerance: 24, ledges: ledges)?.windowID == 2)
// Swept downward pass from 620 -> 590 at x=850 MUST catch back window ledge!
precondition(DesktopGeometry.crossedLedge(centerX: 850, prevSeatY: 620, nextSeatY: 590, ledges: ledges)?.windowID == 2)
// Swept downward pass at occluded x=600 must fall past back window!
precondition(DesktopGeometry.crossedLedge(centerX: 600, prevSeatY: 620, nextSeatY: 590, ledges: ledges) == nil)

print("Passed Z-order occlusion clipping, corner insets, snapLedge, and swept crossedLedge tests.")

// A released pet stays at its height, including on displays left of the primary.
let secondary = NSRect(x: -1440, y: 60, width: 1440, height: 860)
for scale: CGFloat in [0.75, 1] {
    let size = NSSize(width: 192 * scale, height: 208 * scale)
    for x in [secondary.minX, secondary.midX, secondary.maxX - size.width] {
        for y in [secondary.minY, secondary.midY, secondary.maxY - size.height] {
            let pet = NSRect(origin: NSPoint(x: x, y: y), size: size)
            precondition(DesktopGeometry.pinnedOrigin(for: pet, within: secondary) == pet.origin)
        }
    }
    let disconnected = NSRect(origin: NSPoint(x: -800, y: 400), size: size)
    precondition(DesktopGeometry.pinnedOrigin(for: disconnected, within: area) == NSPoint(x: 0, y: 400))
}
print("Passed free placement, both scales, edge clamping and disconnected-display geometry.")
